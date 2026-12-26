#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Import-VidAzdEnvironment {
    param(
        [string[]]$SelectedKeys,
        [switch]$PassThruProvenance,
        [ValidatePattern('\A[a-zA-Z0-9_-]{1,64}\z')][string]$EnvironmentName
    )
    if ($PSBoundParameters.ContainsKey('EnvironmentName')) {
        $values = & azd env get-values --environment $EnvironmentName --no-prompt 2>$null
        $env:AZURE_ENV_NAME = $null
    } else {
        $values = & azd env get-values 2>$null
    }
    if ($LASTEXITCODE -ne 0) {
        throw 'Unable to read the selected azd environment.'
    }

    # Snapshot only the selected environment's markers and phase. Missing
    # values must not survive a previous capture in this process. Use a
    # null string because PowerShell converts $null to an empty string here.
    $markers = @('VERIFIED_ID_ENVIRONMENT_INSTANCE','VERIFIED_ID_PROVISIONING_GENERATION',
        'VERIFIED_ID_SITE_GENERATION','VERIFIED_ID_VAULT_GENERATION')
    if ($PassThruProvenance) {
        $snapshot = @{}
        $snapshotKeys = $markers + @('VERIFIED_ID_PROVISIONING_STATUS',
            'AZURE_ENV_NAME','AZURE_SUBSCRIPTION_ID','AZURE_TENANT_ID')
        foreach ($key in $markers + 'VERIFIED_ID_PROVISIONING_STATUS') {
            [Environment]::SetEnvironmentVariable($key, [NullString]::Value)
        }
    }
    if ($SelectedKeys) {
        # Cleanup cannot inherit successful history or IDs from a different environment.
        foreach ($key in $SelectedKeys) { [Environment]::SetEnvironmentVariable($key, [NullString]::Value) }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    }
    # Never borrow target IDs left in the process by a different environment.
    $env:AZURE_SUBSCRIPTION_ID = $null
    $env:AZURE_TENANT_ID = $null
    foreach ($line in @($values)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line -notmatch '=') { continue }
        $parts = $line -split '=', 2
        $name = $parts[0].Trim()
        if ($SelectedKeys) {
            if ($name -notin $SelectedKeys) { continue }
            if ($name -cnotin $SelectedKeys) { throw 'Invalid selected environment key casing.' }
            if (-not $seen.Add($name)) { throw 'Ambiguous selected environment.' }
        }
        $value = $parts[1].Trim()
        if ($value.Length -ge 2 -and $value.StartsWith('"') -and $value.EndsWith('"')) {
            $value = $value.Substring(1, $value.Length - 2).Replace('\"', '"')
        }
        if ($PassThruProvenance -and $name -in $snapshotKeys) {
            if ($name -cne $name.ToUpperInvariant() -or $snapshot.ContainsKey($name)) {
                throw 'Ambiguous selected provisioning state.'
            }
            $snapshot[$name] = $value
        }
        Set-Item -Path "Env:$name" -Value $value
    }
    if ($PSBoundParameters.ContainsKey('EnvironmentName') -and $env:AZURE_ENV_NAME -cne $EnvironmentName) {
        throw 'Selected azd environment does not match the requested environment.'
    }
    if ($PassThruProvenance) {
        foreach ($key in $markers) {
            if ($snapshot[$key]) { return $snapshot }
        }
    }
}

function Get-VidEnvironmentValue {
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][string]$Default = '',
        [switch]$Required
    )

    $value = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($value)) {
        if ($Required) { throw "Required azd environment value '$Name' is missing." }
        return $Default
    }
    return $value
}

function Set-VidProvenanceValue {
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[a-zA-Z0-9_-]{1,64}\z')][string]$EnvironmentName,
        [Parameter(Mandatory)][ValidateSet('VERIFIED_ID_ENVIRONMENT_INSTANCE','VERIFIED_ID_SITE_GENERATION',
            'VERIFIED_ID_VAULT_GENERATION','VERIFIED_ID_PROVISIONING_GENERATION')][string]$Name,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )

    # Never use the mutable default or take an ambient value as proof of a write.
    $null = & azd env set $Name --environment $EnvironmentName --no-prompt -- $Value 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Unable to stage '$Name' in the captured azd environment." }
}

function Set-VidEnvironmentValue {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [switch]$Force
    )

    $current = [Environment]::GetEnvironmentVariable($Name)
    if (-not $Force -and $current -ceq $Value) { return }

    $output = & azd env set $Name -- $Value 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Unable to set azd environment value '$Name': $($output -join [Environment]::NewLine)"
    }
    Set-Item -Path "Env:$Name" -Value $Value
}

function ConvertFrom-SubscriptionResponse {
    param([object[]]$Lines, [int]$ExitCode, [string[]]$RequiredFields)

    $failure = 'Cannot verify the selected subscription. Check the azd subscription, tenant and existing Azure CLI session.'
    if ($ExitCode -ne 0 -or -not $Lines) { throw $failure }
    $json = $Lines -join "`n"
    try {
        $options = [System.Text.Json.JsonDocumentOptions]::new()
        $options.AllowDuplicateProperties = $false
        $document = [System.Text.Json.JsonDocument]::Parse($json, $options)
        try {
            if ($document.RootElement.ValueKind -ne 'Object') { throw $failure }
            $result = $json | ConvertFrom-Json -NoEnumerate
            if ($null -ne $result.PSObject.Properties['error']) { throw $failure }
        } finally { $document.Dispose() }
    } catch { throw $failure }
    foreach ($name in $RequiredFields) {
        $field = $result.PSObject.Properties[$name]
        if ($null -eq $field -or $field.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($field.Value)) {
            throw 'Missing or invalid subscription metadata. Verify the selected subscription, tenant, state and Azure cloud.'
        }
    }
    return $result
}

function Get-VidVerifiedSubscription {
    param([string]$SubscriptionId, [string]$TenantId)

    $selected = Get-VidEnvironmentValue -Name 'AZURE_SUBSCRIPTION_ID' -Required
    $expected = Get-VidEnvironmentValue -Name 'AZURE_TENANT_ID' -Required
    foreach ($id in @($selected, $expected)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParseExact($id, 'D', [ref]$parsed) -or $parsed -eq [guid]::Empty -or $id.Length -ne 36) {
            throw 'Set AZURE_SUBSCRIPTION_ID and AZURE_TENANT_ID to the approved IDs in the selected azd environment.'
        }
    }
    if (($PSBoundParameters.ContainsKey('SubscriptionId') -and -not [string]::Equals($SubscriptionId, $selected, [StringComparison]::OrdinalIgnoreCase)) -or
        ($PSBoundParameters.ContainsKey('TenantId') -and -not [string]::Equals($TenantId, $expected, [StringComparison]::OrdinalIgnoreCase))) {
        throw 'The operation target differs from the selected azd subscription or tenant.'
    }

    $lines = & az account show --subscription $selected --output json --only-show-errors 2>$null
    $account = ConvertFrom-SubscriptionResponse -Lines $lines -ExitCode $LASTEXITCODE -RequiredFields id,tenantId,state,environmentName
    if (-not [string]::Equals($account.id, $selected, [StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($account.tenantId, $expected, [StringComparison]::OrdinalIgnoreCase) -or -not $account.environmentName.Equals('AzureCloud')) {
        throw 'Azure CLI must identify the selected subscription in the expected AzureCloud tenant.'
    }
    if (-not $account.state.Equals('Enabled')) { throw 'Azure CLI subscription state must be Enabled.' }

    # The CLI account list is cached. Require a separate live ARM read for every check.
    $uri = "https://management.azure.com/subscriptions/${selected}?api-version=2022-12-01"
    $lines = & az rest --method get --subscription $selected --url $uri --output json --only-show-errors 2>$null
    $arm = ConvertFrom-SubscriptionResponse -Lines $lines -ExitCode $LASTEXITCODE -RequiredFields subscriptionId,tenantId,state
    if (-not [string]::Equals($arm.subscriptionId, $selected, [StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($arm.tenantId, $expected, [StringComparison]::OrdinalIgnoreCase) -or
        ($null -ne $arm.PSObject.Properties['id'] -and ($arm.id -isnot [string] -or -not [string]::Equals($arm.id, "/subscriptions/$selected", [StringComparison]::OrdinalIgnoreCase)))) {
        throw 'ARM did not confirm the selected subscription and expected tenant.'
    }
    if (-not $arm.state.Equals('Enabled')) { throw 'ARM subscription state must be Enabled.' }
    return $account
}

function Initialize-VidEnvironmentDefaults {
    $domainWasSpecified = -not [string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable('VERIFIED_ID_DOMAIN'))
    $account = Get-VidVerifiedSubscription
    $graphToken = Get-VidGraphAccessToken -TenantId $account.tenantId
    $claims = Get-VidJwtPayload -Token $graphToken
    $operatorId = [guid]::Empty
    if (-not [guid]::TryParseExact($claims.oid, 'D', [ref]$operatorId) -or $operatorId -eq [guid]::Empty) {
        throw 'Microsoft Graph requires a delegated operator ID.'
    }
    $organizations = Invoke-VidGraphRequest -Method GET -Path '/organization?$select=id,displayName,verifiedDomains' -AccessToken $graphToken
    if ($null -eq $organizations -or $organizations -is [array] -or $null -eq $organizations.PSObject.Properties['value'] -or
        $organizations.value -isnot [array] -or $organizations.value.Length -ne 1 -or
        $null -ne $organizations.PSObject.Properties['@odata.nextLink'] -or $null -ne $organizations.PSObject.Properties['error']) {
        throw 'Microsoft Graph did not return the tenant organization as a single complete result.'
    }
    $organization = $organizations.value[0]
    if ($null -eq $organization -or $null -eq $organization.PSObject.Properties['id'] -or
        $organization.id -isnot [string] -or -not [string]::Equals($organization.id, $account.tenantId, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Microsoft Graph organization does not match the expected tenant.'
    }
    $me = Invoke-VidGraphRequest -Method GET -Path '/me?$select=id' -AccessToken $graphToken
    if ($null -eq $me -or $null -eq $me.PSObject.Properties['id'] -or
        $me.id -isnot [string] -or -not [string]::Equals($me.id, $claims.oid, [StringComparison]::OrdinalIgnoreCase) -or $null -ne $me.PSObject.Properties['error']) {
        throw 'Microsoft Graph operator does not match the delegated identity.'
    }
    $verifiedDomains = @($organization.verifiedDomains)
    $primaryDomain = $verifiedDomains | Where-Object { $_.isDefault -and -not $_.isInitial } | Select-Object -First 1
    if ($null -eq $primaryDomain) { $primaryDomain = $verifiedDomains | Where-Object { -not $_.isInitial } | Select-Object -First 1 }
    if ($null -eq $primaryDomain) { $primaryDomain = $verifiedDomains | Where-Object { $_.isDefault } | Select-Object -First 1 }
    if ($null -eq $primaryDomain -or [string]::IsNullOrWhiteSpace($primaryDomain.name)) {
        throw 'The tenant does not expose a verified primary domain for the did:web default.'
    }
    $defaultDisplayName = if ([string]::IsNullOrWhiteSpace($organization.displayName)) { $primaryDomain.name } else { $organization.displayName }
    $defaultDidHostname = "did.$($primaryDomain.name.ToLowerInvariant())"
    if (-not $domainWasSpecified -and $primaryDomain.isInitial) {
        throw "The tenant only exposes the initial domain '$($primaryDomain.name)'. Set VERIFIED_ID_DOMAIN to a hostname in a public DNS zone you control."
    }

    $environmentName = Get-VidEnvironmentValue -Name 'AZURE_ENV_NAME' -Default 'dev'
    $safeEnvironmentName = ($environmentName.ToLowerInvariant() -replace '[^a-z0-9-]', '').Trim('-')
    if ([string]::IsNullOrWhiteSpace($safeEnvironmentName)) { $safeEnvironmentName = 'dev' }
    if ($safeEnvironmentName.Length -gt 24) { $safeEnvironmentName = $safeEnvironmentName.Substring(0, 24).TrimEnd('-') }

    $token = (Get-VidSha256Hex -Value "$($account.id):$safeEnvironmentName").Substring(0, 8)
    $defaults = [ordered]@{
        AZURE_LOCATION = 'westus2'
        AZURE_RESOURCE_GROUP_NAME = "rg-verified-id-$safeEnvironmentName"
        VERIFIED_ID_DISPLAY_NAME = $defaultDisplayName
        VERIFIED_ID_DOMAIN = $defaultDidHostname
        VERIFIED_ID_EMPLOYEE_LOGO_URI = 'https://uhf.microsoft.com/images/microsoft/RE1Mu3b.png'
        VERIFIED_ID_EMPLOYEE_LOCALE = 'en-US'
        VERIFIED_ID_EMPLOYEE_CARD_TITLE = 'Verified Employee'
        VERIFIED_ID_EMPLOYEE_CARD_BACKGROUND_COLOR = '#000000'
        VERIFIED_ID_EMPLOYEE_CARD_TEXT_COLOR = '#FFFFFF'
        VERIFIED_ID_EMPLOYEE_CARD_DESCRIPTION = 'This verifiable credential is issued to all members of the {displayName} org.'
        VERIFIED_ID_EMPLOYEE_LOGO_DESCRIPTION = 'Default verified employee logo'
        VERIFIED_ID_EMPLOYEE_CONSENT_TITLE = 'Do you want to accept the verified employee credential from {displayName}.'
        VERIFIED_ID_EMPLOYEE_CONSENT_INSTRUCTIONS = 'Verify your identity and workplace the easy way. Add this ID for online and in-person use.'
        VERIFIED_ID_KEY_VAULT_NAME = "kvvid$token"
        VERIFIED_ID_KEY_VAULT_SKU = 'standard'
        VERIFIED_ID_STATIC_WEB_APP_NAME = "swa-vid-$safeEnvironmentName-$token"
        VERIFIED_ID_STATIC_WEB_APP_LOCATION = 'eastus2'
        VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'false'
        VERIFIED_ID_ENABLE_PURGE_PROTECTION = 'false'
        VERIFIED_ID_KEY_VAULT_EXISTS = 'false'
        VERIFIED_ID_ADMIN_SP_ID = ''
        VERIFIED_ID_SERVICE_SP_ID = ''
        VERIFIED_ID_REQUEST_SP_ID = ''
        VERIFIED_ID_ALLOW_PREMIUM = 'false'
        VERIFIED_ID_SKIP_TENANT_BOOTSTRAP = 'false'
    }

    foreach ($entry in $defaults.GetEnumerator()) {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($entry.Key))) {
            Set-VidEnvironmentValue -Name $entry.Key -Value $entry.Value
        }
    }

    Set-VidEnvironmentValue -Name 'VERIFIED_ID_TENANT_PRIMARY_DOMAIN' -Value $primaryDomain.name

    Set-VidEnvironmentValue -Name 'VERIFIED_ID_DEPLOYER_OBJECT_ID' -Value $me.id

    $vaultName = Get-VidEnvironmentValue -Name 'VERIFIED_ID_KEY_VAULT_NAME' -Required
    $resourceGroupName = Get-VidEnvironmentValue -Name 'AZURE_RESOURCE_GROUP_NAME' -Required
    $vaultJson = & az keyvault show --subscription $account.id --resource-group $resourceGroupName --name $vaultName --output json 2>$null
    if ($LASTEXITCODE -eq 0) {
        $vault = $vaultJson | ConvertFrom-Json
        if ($vault.tags.'azd-env-name' -ne $environmentName -or $vault.tags.solution -ne 'azd-verified-id') {
            throw "Existing Key Vault '$vaultName' is not owned by azd environment '$environmentName'."
        }
        if ($vault.properties.tenantId -ne $account.tenantId) {
            throw "Existing Key Vault '$vaultName' belongs to a different tenant."
        }
        if ($vault.properties.enableRbacAuthorization -eq $true) {
            throw "Existing Key Vault '$vaultName' uses Azure RBAC, which is incompatible with Verified ID advanced setup."
        }
        $requestedSku = (Get-VidEnvironmentValue -Name 'VERIFIED_ID_KEY_VAULT_SKU' -Required).ToLowerInvariant()
        if ($vault.properties.sku.name -ne $requestedSku) {
            throw "Existing Key Vault '$vaultName' uses SKU '$($vault.properties.sku.name)', not requested SKU '$requestedSku'."
        }
        if ((ConvertTo-VidBoolean -Value (Get-VidEnvironmentValue -Name 'VERIFIED_ID_ENABLE_PURGE_PROTECTION')) -and
            $vault.properties.enablePurgeProtection -ne $true) {
            throw 'Purge protection must be selected before the first provision. Existing vaults are not modified by Bicep.'
        }
        Set-VidEnvironmentValue -Name 'VERIFIED_ID_KEY_VAULT_EXISTS' -Value 'true'
    } else {
        Set-VidEnvironmentValue -Name 'VERIFIED_ID_KEY_VAULT_EXISTS' -Value 'false'
    }

    $staticWebAppName = Get-VidEnvironmentValue -Name 'VERIFIED_ID_STATIC_WEB_APP_NAME' -Required
    $staticWebAppJson = & az resource show --subscription $account.id --resource-group $resourceGroupName `
        --resource-type Microsoft.Web/staticSites --name $staticWebAppName --api-version 2024-11-01 --output json 2>$null
    if ($LASTEXITCODE -eq 0) {
        $staticWebApp = $staticWebAppJson | ConvertFrom-Json
        if ($staticWebApp.tags.'azd-env-name' -ne $environmentName -or $staticWebApp.tags.solution -ne 'azd-verified-id') {
            throw "Existing Static Web App '$staticWebAppName' is not owned by azd environment '$environmentName'."
        }
        $actualLocation = ([string]$staticWebApp.location -replace '\s', '').ToLowerInvariant()
        $requestedLocation = ((Get-VidEnvironmentValue -Name 'VERIFIED_ID_STATIC_WEB_APP_LOCATION' -Required) -replace '\s', '').ToLowerInvariant()
        if ($actualLocation -ne $requestedLocation) {
            throw "Existing Static Web App '$staticWebAppName' is in '$($staticWebApp.location)', not the requested location."
        }
        Set-VidEnvironmentValue -Name 'VERIFIED_ID_STATIC_WEB_APP_EXISTS' -Value 'true'
    } else {
        Set-VidEnvironmentValue -Name 'VERIFIED_ID_STATIC_WEB_APP_EXISTS' -Value 'false'
    }
}

function Initialize-VidInteractiveConfiguration {
    if ((ConvertTo-VidBoolean -Value $env:AZD_VERIFIED_ID_NON_INTERACTIVE) -or
        (ConvertTo-VidBoolean -Value $env:AZD_NON_INTERACTIVE) -or
        (ConvertTo-VidBoolean -Value (Get-VidEnvironmentValue -Name 'VERIFIED_ID_CONFIGURATION_CONFIRMED' -Default 'false'))) {
        return
    }

    Write-VidStep 'Verified ID options'
    Write-Host 'Press Enter to accept each recommended value.'

    $displayName = Get-VidEnvironmentValue -Name 'VERIFIED_ID_DISPLAY_NAME' -Required
    $answer = Read-Host "Organization name shown on the credential [$displayName]"
    if (-not [string]::IsNullOrWhiteSpace($answer)) { $displayName = $answer.Trim() }
    Set-VidEnvironmentValue -Name 'VERIFIED_ID_DISPLAY_NAME' -Value $displayName

    $hostname = Get-VidEnvironmentValue -Name 'VERIFIED_ID_DOMAIN' -Required
    $answer = Read-Host "Public Verified ID hostname [$hostname]"
    if (-not [string]::IsNullOrWhiteSpace($answer)) { $hostname = Normalize-VidHostname -Value $answer }
    Set-VidEnvironmentValue -Name 'VERIFIED_ID_DOMAIN' -Value $hostname

    $purgeProtection = ConvertTo-VidBoolean -Value (Get-VidEnvironmentValue -Name 'VERIFIED_ID_ENABLE_PURGE_PROTECTION' -Default 'false')
    $recommendedAnswer = if ($purgeProtection) { 'Y/n' } else { 'y/N' }
    while ($true) {
        $answer = (Read-Host "Protect the signing Key Vault from permanent deletion? [$recommendedAnswer]").Trim()
        if ([string]::IsNullOrWhiteSpace($answer)) { break }
        if ($answer -match '^y(es)?$') { $purgeProtection = $true; break }
        if ($answer -match '^n(o)?$') { $purgeProtection = $false; break }
        Write-Warning 'Enter Y or N.'
    }
    Set-VidEnvironmentValue -Name 'VERIFIED_ID_ENABLE_PURGE_PROTECTION' -Value $purgeProtection.ToString().ToLowerInvariant()
    Set-VidEnvironmentValue -Name 'VERIFIED_ID_CONFIGURATION_CONFIRMED' -Value 'true'

    Write-VidInfo "Credential issuer: $displayName"
    Write-VidInfo "Verified ID address: did:web:$hostname"
    Write-VidInfo "Key Vault purge protection: $($purgeProtection.ToString().ToLowerInvariant())"
}

Export-ModuleMember -Function *-Vid*
