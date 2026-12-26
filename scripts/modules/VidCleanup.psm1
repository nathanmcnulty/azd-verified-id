#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'AzdEnvironment.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
$script:statusModule = Import-Module (Join-Path $PSScriptRoot 'VerifiedIdStatus.psm1') -PassThru
. (Join-Path $PSScriptRoot 'DomainLinkClaims.ps1')

$script:selectedKeys = @('AZURE_SUBSCRIPTION_ID','AZURE_TENANT_ID','AZURE_RESOURCE_GROUP_NAME','AZURE_RESOURCE_GROUP','AZURE_ENV_NAME') + @(
    'AUTHORITY_CREATE_PENDING','RESET_TENANT_ON_DOWN','AUTHORITY_ID','EMPLOYEE_CONTRACT_ID','EMPLOYEE_MANIFEST_URL',
    'ADMIN_SP_ID','SERVICE_SP_ID','REQUEST_SP_ID','TEMP_APPLICATION_OBJECT_ID','TEMP_SERVICE_PRINCIPAL_ID',
    'TEMP_PERMISSION_GRANT_ID','TEMP_TENANT_ID','SKIP_TENANT_BOOTSTRAP','PROVISIONING_STATUS','TENANT_STATUS',
    'DOMAIN_VALIDATION_STATUS','EMPLOYEE_STATUS','MY_ACCOUNT_STATUS','DEPLOYER_OBJECT_ID','STATIC_WEB_APP_NAME',
    'KEY_VAULT_NAME','DOMAIN','DID','ORIGIN','STATIC_WEB_APP_ID','KEY_VAULT_ID','STATIC_WEB_APP_HOSTNAME',
    'ENVIRONMENT_INSTANCE','PROVISIONING_GENERATION','SITE_GENERATION','VAULT_GENERATION','STATIC_WEB_APP_EXISTS','KEY_VAULT_EXISTS'
).ForEach({ "VERIFIED_ID_$_" })

function Read-StrictObject([string]$Json) {
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $document = [Text.Json.JsonDocument]::Parse($Json, $options)
    try {
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'Expected one evidence object.' }
        return ConvertFrom-Json -InputObject $Json -DateKind String -NoEnumerate -Depth 64
    } finally { $document.Dispose() }
}

function Assert-Text($Actual, [string]$Expected, [string]$Field) {
    if ($Actual -isnot [string] -or -not $Expected.Equals($Actual, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Missing or conflicting $Field."
    }
}

function Assert-Id($Value) {
    $id = [guid]::Empty
    if ($Value -isnot [string] -or $Value.Length -ne 36 -or
        -not [guid]::TryParseExact($Value, 'D', [ref]$id) -or $id -eq [guid]::Empty) {
        throw 'Missing or invalid scoped identifier.'
    }
}

function Assert-True($Value, $Name) {
    if ($Value -isnot [bool] -or -not $Value) { throw "Missing $Name evidence." }
}

function Resolve-SelectedScope([switch]$Before, [switch]$Attempt) {
    if (Get-VidEnvironmentValue VERIFIED_ID_AUTHORITY_CREATE_PENDING) {
        throw 'Reconcile the pending authority create before proceeding. Do not replay the request.'
    }
    if ((Get-VidEnvironmentValue VERIFIED_ID_RESET_TENANT_ON_DOWN -Default 'false') -cne 'false') {
        throw 'Legacy reset or malformed reset setting. Preserve the deployment.'
    }
    foreach ($key in 'AUTHORITY_ID','EMPLOYEE_CONTRACT_ID','EMPLOYEE_MANIFEST_URL','ADMIN_SP_ID','SERVICE_SP_ID',
        'REQUEST_SP_ID','TEMP_APPLICATION_OBJECT_ID','TEMP_SERVICE_PRINCIPAL_ID','TEMP_PERMISSION_GRANT_ID','TEMP_TENANT_ID') {
        if (Get-VidEnvironmentValue "VERIFIED_ID_$key") { throw "Recorded tenant history ($key). Preserve the deployment." }
    }
    if ((Get-VidEnvironmentValue VERIFIED_ID_SKIP_TENANT_BOOTSTRAP) -cne 'true') { throw 'Infrastructure-only history is required.' }
    foreach ($key in 'PROVISIONING','TENANT','DOMAIN_VALIDATION','EMPLOYEE','MY_ACCOUNT') {
        $expected = if ($Before) { '' } elseif ($key -eq 'PROVISIONING') { 'InfrastructureOnly' } else { 'NotReconciled' }
        Assert-Text (Get-VidEnvironmentValue "VERIFIED_ID_$($key)_STATUS") $expected 'bootstrap history'
    }
    $sub = Get-VidEnvironmentValue AZURE_SUBSCRIPTION_ID -Required
    $tenant = Get-VidEnvironmentValue AZURE_TENANT_ID -Required
    $operator = Get-VidEnvironmentValue VERIFIED_ID_DEPLOYER_OBJECT_ID -Required
    foreach ($id in $sub,$tenant,$operator) { Assert-Id $id }
    $name = Get-VidEnvironmentValue AZURE_ENV_NAME -Required
    $rg = Get-VidEnvironmentValue AZURE_RESOURCE_GROUP_NAME -Required
    $site = Get-VidEnvironmentValue VERIFIED_ID_STATIC_WEB_APP_NAME -Required
    $vault = Get-VidEnvironmentValue VERIFIED_ID_KEY_VAULT_NAME -Required
    $domain = Get-VidEnvironmentValue VERIFIED_ID_DOMAIN -Required
    if ($name -cnotmatch '\A[a-zA-Z0-9_-]{1,64}\z' -or $rg -cnotmatch '\A[a-zA-Z0-9_()-][a-zA-Z0-9_.()-]{0,89}\z' -or
        $rg.EndsWith('.') -or $site -cnotmatch '\A[a-zA-Z0-9-]{1,60}\z' -or
        $vault -cnotmatch '\A[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]\z' -or
        $domain -cne (Normalize-VidHostname $domain) -or $domain -cnotmatch '\A[a-z0-9.-]+\z') {
        throw 'Invalid environment, resource names or hostname.'
    }
    $group = "/subscriptions/$sub/resourceGroups/$rg"
    $scope = [ordered]@{
        environment = $name; subscription = $sub; tenant = $tenant; operator = $operator; domain = $domain
        group = $group; site = "$group/providers/Microsoft.Web/staticSites/$site"
        vault = "$group/providers/Microsoft.KeyVault/vaults/$vault"
    }
    if ($Before) {
        foreach ($key in 'ENVIRONMENT_INSTANCE','PROVISIONING_GENERATION','SITE_GENERATION','VAULT_GENERATION','KEY_VAULT_ID','STATIC_WEB_APP_ID','STATIC_WEB_APP_HOSTNAME') {
            if ($Attempt -and ($key.EndsWith('_GENERATION') -or $key -eq 'ENVIRONMENT_INSTANCE')) { continue }
            if (Get-VidEnvironmentValue "VERIFIED_ID_$key") { throw 'An existing deployment cannot acquire prospective ownership.' }
        }
    } else {
        Assert-Text $env:AZURE_RESOURCE_GROUP $rg 'group output'
        Assert-Text $env:VERIFIED_ID_STATIC_WEB_APP_ID $scope.site 'site output'
        Assert-Text $env:VERIFIED_ID_KEY_VAULT_ID $scope.vault 'vault output'
        Assert-Text $env:VERIFIED_ID_DID "did:web:$domain" 'DID'
        Assert-Text $env:VERIFIED_ID_ORIGIN "https://$domain/" 'origin'
        if ($env:VERIFIED_ID_STATIC_WEB_APP_HOSTNAME -cnotmatch '\A[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*\.azurestaticapps\.net\z') {
            throw 'Invalid site hostname.'
        }
    }
    return $scope
}

function Assert-Scope($Recorded, $Scope) {
    foreach ($key in $Scope.Keys) { Assert-Text $Recorded.$key $Scope[$key] $key }
    if ($Recorded.environment -cne $Scope.environment) { throw 'Wrong environment instance.' }
}

function Assert-ReadContext($Scope, [Security.SecureString]$Token, [switch]$Admin) {
    if (-not $Token) { throw 'Existing delegated read access is required.' }
    try {
        $claims = ConvertFrom-VidStatusJwt ([Net.NetworkCredential]::new('', $Token).Password)
        $tenant = $Scope.tenant
        Assert-Text $claims.tid $tenant 'token tenant'
        Assert-Text $claims.oid $Scope.operator 'token operator'
        $audiences = if ($Admin) { '6a8b4b39-c021-437c-b060-5a14a3fd65f3' } else { 'https://management.azure.com/','https://management.core.windows.net/' }
        if ($claims.aud -isnot [string] -or $claims.aud -cnotin $audiences -or
            $claims.iss -isnot [string] -or $claims.iss -notin @("https://sts.windows.net/$tenant/", "https://login.microsoftonline.com/$tenant/v2.0") -or
            $claims.scp -isnot [string] -or [string]::IsNullOrWhiteSpace($claims.scp) -or
            ($Admin -and 'full_access' -cnotin @($claims.scp -split ' ')) -or
            -not (Test-VidStatusTokenTime $claims.exp $claims.nbf ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()))) {
            throw 'Invalid claims.'
        }
    } catch { throw 'Missing or mismatched delegated read context. No access was requested.' }
}

function Read-Arm($Scope, [Security.SecureString]$Token, [string]$Id, [string]$Api, [string]$AbsentCode) {
    # Only locally constructed paths. Never forward a token to a continuation.
    if (-not $Id.StartsWith("/subscriptions/$($Scope.subscription)/", [StringComparison]::OrdinalIgnoreCase) -or
        $Id -match '[?#%\\]|\.\.|//' -or $Api -notmatch '\A\d{4}-\d\d-\d\d\z') { throw 'Invalid ARM read scope.' }
    Assert-ReadContext $Scope $Token
    $uri = "https://management.azure.com$($Id)?api-version=$Api"
    try {
        $read = Invoke-WebRequest -Uri $uri -Method Get -Authentication Bearer -Token $Token -MaximumRedirection 0 -TimeoutSec 30 -SkipHttpErrorCheck -ErrorAction Stop
        if (($read.StatusCode -isnot [int] -and $read.StatusCode -isnot [Net.HttpStatusCode]) -or
            $read.BaseResponse.RequestMessage.Method.Method -cne 'GET' -or
            $read.BaseResponse.RequestMessage.RequestUri.AbsoluteUri -cne $uri -or
            $null -eq $read.Headers -or @(@($read.Headers.psbase.Keys) -match '^(Content-Range|Link)$|continuation|next[-_]?(page|link|token)|partial|truncated|has[-_]?more').Count) {
            throw 'Incomplete response.'
        }
        $body = Read-StrictObject $read.Content
        if ($read.StatusCode -eq 404 -and $AbsentCode -and $body.error.code -is [string] -and
            $body.error.code -ceq $AbsentCode -and $body.error.target -is [string] -and
            $body.error.target -ieq $Id -and @($body.PSObject.Properties).Count -eq 1) {
            return $null
        }
        if ($read.StatusCode -ne 200 -or $body.PSObject.Properties['error'] -or
            @(@($body.PSObject.Properties.Name) -match 'continuation|next[-_]?(page|link|token)|partial|truncated|has[-_]?more').Count) { throw 'Not an authoritative read.' }
        return $body
    } catch { throw "Missing or incomplete ARM GET for $Id." }
}

function Read-Collection($Scope, $Token, $Id, $Api, $Prefix) {
    $page = Read-Arm $Scope $Token $Id $Api
    if ($page.value -isnot [array] -or @($page.PSObject.Properties.Name | Where-Object { $_ -cnotin 'value','count' }).Count -or
        ($page.PSObject.Properties['count'] -and (($page.count -isnot [long] -and $page.count -isnot [int]) -or $page.count -ne $page.value.Length))) {
        throw "Incomplete ARM inventory at $Id. Continuations are unsupported."
    }
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $page.value) {
        if ($item.id -isnot [string] -or -not $item.id.StartsWith("$Prefix/", [StringComparison]::OrdinalIgnoreCase) -or
            $item.id -match '[?#%\\]|\.\.|//|/$' -or $item.PSObject.Properties['error'] -or -not $ids.Add($item.id)) {
            throw "Invalid, duplicate or out-of-scope entry at $Id."
        }
    }
    return $page.value
}

function Read-Resource($Scope, $Token, $Kind, [switch]$Before) {
    $api = @{group='2024-03-01'; site='2024-11-01'; vault='2023-07-01'}
    $code = if ($Before) { if ($Kind -eq 'group') { 'ResourceGroupNotFound' } else { 'ResourceNotFound' } }
    $id = $Scope[$Kind]
    $item = Read-Arm $Scope $Token $id $api[$Kind] $code
    if ($null -eq $item -and $Before) { return $null }
    Assert-Text $item.id $id "$Kind resource"
    $types = @{group='Microsoft.Resources/resourceGroups'; site='Microsoft.Web/staticSites'; vault='Microsoft.KeyVault/vaults'}
    Assert-Text $item.type $types[$Kind] "$Kind type"
    Assert-Text $item.name $id.Split('/')[-1] "$Kind name"
    if ($Kind -eq 'vault') { Assert-Text $item.properties.tenantId $Scope.tenant 'vault tenant' }
    return $item
}

# Local, create-once receipts. An interrupted attempt cannot be overwritten by a rerun.
function Get-JournalPath($Scope) {
    return Join-Path $PSScriptRoot "../../.azure/$($Scope.environment)/verified-id-provenance"
}

function Assert-PrivateJournal([string]$Path, [switch]$Create) {
    $directory = [IO.DirectoryInfo]::new($Path)
    if ($IsWindows) {
        $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
        if ($Create) {
            $security = [Security.AccessControl.DirectorySecurity]::new()
            $security.SetAccessRuleProtection($true, $false)
            $security.SetOwner($owner)
            $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                $owner, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
            [IO.FileSystemAclExtensions]::Create($directory, $security)
        }
        $acl = [IO.FileSystemAclExtensions]::GetAccessControl($directory)
        $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
        if (-not $acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]) -ne $owner -or
            $rules.Count -ne 1 -or $rules[0].IdentityReference -ne $owner -or
            $rules[0].AccessControlType -ne 'Allow' -or -not $rules[0].InheritanceFlags.HasFlag([Security.AccessControl.InheritanceFlags]::ObjectInherit)) {
            throw 'The journal requires a private, owner-only directory.'
        }
    } else {
        $private = [IO.UnixFileMode]'UserRead, UserWrite, UserExecute'
        if ($Create) { $null = [IO.Directory]::CreateDirectory($Path, $private) }
        if ([IO.File]::GetUnixFileMode($Path) -ne $private) { throw 'The journal requires a private directory (0700).' }
    }
    if ($directory.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw 'Refusing a linked journal directory.' }
}

function Write-Receipt($Path, $Record, [switch]$PassThruHash) {
    # A post-write permissions change would briefly expose the identifiers.
    Assert-PrivateJournal ([IO.Path]::GetDirectoryName($Path))
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = [IO.FileMode]::CreateNew
    $options.Access = [IO.FileAccess]::Write
    $options.Share = [IO.FileShare]::None
    if (-not $IsWindows) { $options.UnixCreateMode = [IO.UnixFileMode]'UserRead, UserWrite' }
    $json = ConvertTo-Json -InputObject $Record -Depth 12 -Compress
    $file = [IO.File]::Open($Path, $options)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $file.Write($bytes, 0, $bytes.Length)
        $file.Flush($true)
    } finally { $file.Dispose() }
    if ($PassThruHash) { return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) }
}

function Read-Receipt($Path, [ref]$Hash) {
    if (-not [IO.File]::Exists($Path)) { throw 'Missing provenance or unresolved provisioning. Preserve all resources.' }
    if ($PSBoundParameters.ContainsKey('Hash')) {
        # Parse and hash the same snapshot of the original intent.
        $bytes = [IO.File]::ReadAllBytes($Path)
        $Hash.Value = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
        return Read-StrictObject ([Text.Encoding]::UTF8.GetString($bytes))
    }
    return Read-StrictObject ([IO.File]::ReadAllText($Path))
}

function Get-Epoch {
    return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}

function Assert-Window($Evidence, $Scope) {
    Assert-Scope $Evidence.scope $Scope
    Assert-Id $Evidence.windowId
    Assert-True $Evidence.exclusive 'exclusive window'
    $now = Get-Epoch
    if ($Evidence.start -isnot [long] -or $Evidence.end -isnot [long] -or
        $Evidence.start -gt $now -or $Evidence.end -le $now) { throw 'Stale or malformed evidence window.' }
}

function Assert-StagingState($Scope, $Expected) {
    Import-VidAzdEnvironment -SelectedKeys $script:selectedKeys -EnvironmentName $Scope.environment
    $current = Resolve-SelectedScope -Before -Attempt
    Assert-Scope $current $Scope
    foreach ($key in 'VERIFIED_ID_ENVIRONMENT_INSTANCE','VERIFIED_ID_SITE_GENERATION',
        'VERIFIED_ID_VAULT_GENERATION','VERIFIED_ID_PROVISIONING_GENERATION') {
        $actual = [Environment]::GetEnvironmentVariable($key)
        if ($Expected.ContainsKey($key)) {
            # A reused child requires an explicitly staged empty value.
            if ($null -eq $actual -or $actual -cne $Expected[$key]) { throw "Incomplete or conflicting staging for '$key'." }
        } elseif (-not [string]::IsNullOrEmpty($actual)) {
            throw "Unexpected provenance in the captured environment for '$key'."
        }
    }
}

function New-Provenance($Scope, $ArmAccessToken, $WindowPath) {
    $path = Get-JournalPath $Scope
    if (Test-Path -LiteralPath $path) { throw 'Preserve existing provenance. A second capture cannot replace it.' }
    $window = Read-Receipt $WindowPath
    Assert-Window $window $Scope
    $generation = [guid]::NewGuid().ToString()
    $intent = [ordered]@{
        schema = 'vid.intent.v1'; scope = $Scope; generation = $generation
        instance = [guid]::NewGuid().ToString(); exclusive = $window.exclusive
        windowId = $window.windowId; start = $window.start; end = $window.end; observed = Get-Epoch
        resources = [ordered]@{}; initialReads = [ordered]@{}
    }
    foreach ($kind in 'group','site','vault') {
        $classification = 'Unknown'
        try {
            $item = Read-Resource $Scope $ArmAccessToken $kind -Before
            $classification = if ($null -eq $item) { 'NewCandidate' } else { 'Reused' }
        } catch { Write-Warning "Unable to establish initial $kind state. Retaining an unresolved record." }
        $intent.resources[$kind] = $classification
        $initial = [ordered]@{ id = $Scope[$kind]; status = 0 }
        if ($classification -eq 'Reused') { $initial.status = 200 }
        if ($classification -eq 'NewCandidate') {
            $initial.status = 404
            $initial.code = if ($kind -eq 'group') { 'ResourceGroupNotFound' } else { 'ResourceNotFound' }
            if ($kind -ne 'group') { $initial.deploymentId = "$($Scope.group)/providers/Microsoft.Resources/deployments/vid-$kind-$generation" }
        }
        $intent.initialReads[$kind] = $initial
    }
    Assert-PrivateJournal $path -Create
    $intentHash = Write-Receipt "$path/intent.json" $intent -PassThruHash
    if ('Unknown' -in $intent.resources.Values) { throw 'Unknown initial state. No generation can be staged.' }
    # Keep the generation last. A failed or incomplete stage retains the
    # create-once intent and never switches to another environment or retries.
    $inputs = [ordered]@{ VERIFIED_ID_ENVIRONMENT_INSTANCE = $intent.instance }
    foreach ($kind in 'site','vault') {
        $inputs["VERIFIED_ID_$($kind.ToUpperInvariant())_GENERATION"] = if ($intent.resources[$kind] -eq 'NewCandidate') { $generation } else { '' }
    }
    $inputs.VERIFIED_ID_PROVISIONING_GENERATION = $generation
    $staged = @{}
    foreach ($key in $inputs.Keys) {
        Assert-StagingState $Scope $staged
        Assert-Window $window $Scope
        Set-VidProvenanceValue -EnvironmentName $Scope.environment -Name $key -Value $inputs[$key]
        $staged[$key] = $inputs[$key]
    }
    Assert-StagingState $Scope $staged
    Assert-Window $window $Scope
    if ((Get-FileHash -LiteralPath "$path/intent.json" -Algorithm SHA256).Hash -cne $intentHash) {
        throw 'Intent changed during staging. Preserve the journal for review.'
    }
    $verifiedAt = Get-Epoch
    if ($verifiedAt -lt $intent.observed -or $verifiedAt -ge $intent.end) { throw 'Invalid staging time.' }
    $receipt = [ordered]@{
        schema = 'vid.staging.v1'; scope = $Scope; instance = $intent.instance; generation = $generation
        windowId = $intent.windowId; intentSha256 = $intentHash; verifiedAt = $verifiedAt; verified = $true
    }
    # Publish only a flushed receipt. A partial file cannot permit registration.
    Write-Receipt "$path/staging.pending" $receipt
    [IO.File]::Move("$path/staging.pending", "$path/staging.json", $false)
    return $intent
}

function Read-VerifiedStaging($Path, $Scope, $Intent, $IntentHash) {
    $file = "$Path/staging.json"
    if (-not [IO.File]::Exists($file) -or [IO.File]::Exists("$Path/staging.pending") -or
        [IO.File]::GetAttributes($file).HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing or unresolved staging evidence. Stop provisioning and preserve the journal for review.'
    }
    $receipt = Read-Receipt $file
    Assert-Text $receipt.schema 'vid.staging.v1' 'staging version'
    Assert-True $receipt.verified 'verified staging'
    Assert-Scope $receipt.scope $Scope
    Assert-Text $receipt.instance $Intent.instance 'staging instance'
    Assert-Text $receipt.generation $Intent.generation 'staging generation'
    Assert-Text $receipt.windowId $Intent.windowId 'staging window'
    Assert-Text $receipt.intentSha256 $IntentHash 'staging intent digest'
    if ($receipt.verifiedAt -isnot [long] -or $receipt.verifiedAt -lt $Intent.observed -or
        $receipt.verifiedAt -ge $Intent.end -or $receipt.verifiedAt -gt (Get-Epoch)) {
        throw 'Invalid staging time.'
    }
    return $receipt.verifiedAt
}

function Read-Intent($Scope) {
    $path = Get-JournalPath $Scope
    $intentHash = $null
    $intent = Read-Receipt "$path/intent.json" -Hash ([ref]$intentHash)
    Assert-Text $intent.schema 'vid.intent.v1' 'intent version'
    Assert-Scope $intent.scope $Scope
    Assert-True $intent.exclusive 'exclusive provisioning'
    Assert-Id $intent.instance
    Assert-Text $intent.instance $env:VERIFIED_ID_ENVIRONMENT_INSTANCE 'environment instance'
    Assert-Id $intent.windowId
    Assert-Id $intent.generation
    Assert-Text $intent.generation $env:VERIFIED_ID_PROVISIONING_GENERATION 'environment generation'
    if ($intent.start -isnot [long] -or $intent.end -isnot [long] -or $intent.observed -isnot [long] -or
        $intent.observed -lt $intent.start -or $intent.observed -ge $intent.end) { throw 'Invalid initial window.' }
    foreach ($kind in 'group','site','vault') {
        $state = $intent.resources.$kind
        if ($state -isnot [string] -or $state -cnotin 'NewCandidate','Reused') { throw 'Unresolved initial observation.' }
        $initial = $intent.initialReads.$kind
        Assert-Text $initial.id $Scope[$kind] 'initial resource ID'
        $expectedStatus = if ($state -eq 'NewCandidate') { 404 } else { 200 }
        if ($initial.status -isnot [long] -or $initial.status -ne $expectedStatus) { throw 'Conflicting initial observation.' }
        if ($state -eq 'NewCandidate') {
            $code = if ($kind -eq 'group') { 'ResourceGroupNotFound' } else { 'ResourceNotFound' }
            Assert-Text $initial.code $code 'initial absence'
            if ($kind -ne 'group') {
                Assert-Text $initial.deploymentId "$($Scope.group)/providers/Microsoft.Resources/deployments/vid-$kind-$($intent.generation)" 'deployment intent'
            }
        }
        if ($kind -ne 'group') {
            $stamp = [Environment]::GetEnvironmentVariable("VERIFIED_ID_$($kind.ToUpperInvariant())_GENERATION")
            $expected = if ($state -eq 'NewCandidate') { $intent.generation } else { '' }
            Assert-Text $stamp $expected "$kind generation input"
        }
    }
    $verifiedAt = Read-VerifiedStaging $path $Scope $intent $intentHash
    Add-Member -InputObject $intent -NotePropertyName stagingVerifiedAt -NotePropertyValue $verifiedAt
    return $intent
}

function Register-VidProvisioningAttempt {
    param([hashtable]$ExpectedProvenance)

    # Discovery may refresh existence flags. The selected generation and phase
    # must still match the hook's original snapshot before recording an attempt.
    $selected = Import-VidAzdEnvironment -SelectedKeys $script:selectedKeys -PassThruProvenance
    if (-not $selected) { throw 'No selected provisioning generation.' }
    if ($ExpectedProvenance) {
        foreach ($key in @($ExpectedProvenance.Keys) + @($selected.Keys)) {
            if ($ExpectedProvenance[$key] -cne $selected[$key]) { throw 'Selected provisioning state changed during preflight.' }
        }
    }
    $repeat = [bool]$selected['VERIFIED_ID_PROVISIONING_STATUS']
    $scope = Resolve-SelectedScope -Before:(-not $repeat) -Attempt
    $intent = Read-Intent $scope
    $path = Get-JournalPath $scope
    if ($repeat) {
        $null = Read-Completion $scope $intent
    }
    foreach ($kind in 'site','vault') {
        $flag = if ($kind -eq 'site') { $env:VERIFIED_ID_STATIC_WEB_APP_EXISTS } else { $env:VERIFIED_ID_KEY_VAULT_EXISTS }
        $expected = if ($repeat -or $intent.resources.$kind -eq 'Reused') { 'true' } else { 'false' }
        Assert-Text $flag $expected "$kind discovery versus prior provenance"
    }
    if (-not $repeat) {
        $started = Get-Epoch
        if ($started -lt $intent.stagingVerifiedAt -or $started -ge $intent.end) { throw 'Provisioning window closed.' }
        Write-Receipt "$path/attempt.json" @{generation = $intent.generation; started = $started}
    }
}

function Read-Attempt($Scope, $Intent) {
    $attempt = Read-Receipt "$(Get-JournalPath $Scope)/attempt.json"
    Assert-Text $attempt.generation $Intent.generation 'provisioning attempt'
    if ($attempt.started -isnot [long] -or $attempt.started -lt $Intent.stagingVerifiedAt -or $attempt.started -ge $Intent.end) {
        throw 'Unresolved provisioning attempt.'
    }
    return $attempt
}

function Get-Creation($Scope, $Token, $Intent, $Kind, $Resource) {
    # A generic successful deployment or PUT is insufficient. Require a
    # successful Created operation on the exact target in this unique module.
    $deployment = $Intent.initialReads.$Kind.deploymentId
    $run = Read-Arm $Scope $Token $deployment '2022-09-01'
    Assert-Text $run.id $deployment 'deployment ID'
    Assert-Text $run.properties.provisioningState 'Succeeded' 'deployment outcome'
    Assert-Id $run.properties.correlationId
    $operations = @(Read-Collection $Scope $Token "$deployment/operations" '2022-09-01' "$deployment/operations")
    $matching = @($operations | Where-Object { $_.properties.targetResource.id -ieq $Scope[$Kind] })
    if ($matching.Count -ne 1) { throw 'Missing or ambiguous provider creation evidence.' }
    if ($matching[0].id.Substring($deployment.Length) -cnotmatch '\A/operations/[a-zA-Z0-9-]+\z') { throw 'Invalid creation operation ID.' }
    $event = $matching[0].properties
    Assert-Text $event.targetResource.id $Scope[$Kind] 'creation target'
    Assert-Text $event.provisioningOperation 'Create' 'creation operation'
    Assert-Text $event.provisioningState 'Succeeded' 'creation outcome'
    Assert-Text $event.statusCode 'Created' 'provider creation status'
    Assert-Text $Resource.tags.'vid-generation' $Intent.generation 'generation tag'
    Assert-Text $Resource.tags.'azd-env-name' $Scope.environment 'environment tag'
    Assert-Text $Resource.tags.solution 'azd-verified-id' 'solution tag'
    $attempt = Read-Attempt $Scope $Intent
    foreach ($stamp in $Resource.systemData.createdAt,$event.timestamp) {
        if ($stamp -isnot [string] -or $stamp -cnotmatch '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z\z') { throw 'Missing provider creation time.' }
        $time = ([DateTimeOffset]::Parse($stamp)).ToUnixTimeSeconds()
        if ($time -lt $attempt.started -or $time -ge $Intent.end -or $time -gt (Get-Epoch)) { throw 'Creation outside exclusive window.' }
    }
    return [ordered]@{
        resourceId = $Scope[$Kind]; createdAt = $Resource.systemData.createdAt
        deploymentId = $deployment; correlationId = $run.properties.correlationId
        operationId = $matching[0].id; timestamp = $event.timestamp
    }
}

function Complete-Provenance($Scope, $ArmAccessToken) {
    $intent = Read-Intent $Scope
    $null = Read-Attempt $Scope $intent
    $path = Get-JournalPath $Scope
    if ((Get-Epoch) -ge $intent.end) { throw 'Unresolved provisioning outside exclusive window.' }
    $receipt = [ordered]@{
        schema = 'vid.completion.v1'; instance = $intent.instance; generation = $intent.generation; windowId = $intent.windowId
        siteHost = $env:VERIFIED_ID_STATIC_WEB_APP_HOSTNAME; created = [ordered]@{}
    }
    foreach ($kind in 'group','site','vault') {
        $resource = Read-Resource $Scope $ArmAccessToken $kind
        if ($kind -eq 'site') { Assert-Text $resource.properties.defaultHostname $receipt.siteHost 'site host' }
        if ($kind -ne 'group' -and $intent.resources.$kind -eq 'NewCandidate') {
            $receipt.created[$kind] = Get-Creation $Scope $ArmAccessToken $intent $kind $resource
        }
    }
    $receipt.completed = Get-Epoch
    if ($receipt.completed -ge $intent.end) { throw 'Exclusive window expired during readback.' }
    Write-Receipt "$path/completion.json" $receipt
    return $receipt
}

function Read-Completion($Scope, $Intent) {
    $attempt = Read-Attempt $Scope $Intent
    $record = Read-Receipt "$(Get-JournalPath $Scope)/completion.json"
    Assert-Text $record.schema 'vid.completion.v1' 'completion version'
    Assert-Text $record.instance $Intent.instance 'completed instance'
    Assert-Text $record.generation $Intent.generation 'completed generation'
    Assert-Text $record.windowId $Intent.windowId 'creation window'
    Assert-Text $record.siteHost $env:VERIFIED_ID_STATIC_WEB_APP_HOSTNAME 'site identity'
    if ($record.completed -isnot [long] -or $record.completed -lt $attempt.started -or
        $record.completed -ge $Intent.end -or $record.completed -gt (Get-Epoch)) { throw 'Invalid completion time.' }
    return $record
}

function Save-VidProvisioningEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Before','After')][string]$Phase,
        [Security.SecureString]$ArmAccessToken, [string]$WindowPath)

    Invoke-InLocalEnvironment {
        Import-VidAzdEnvironment -SelectedKeys $script:selectedKeys
        $scope = Resolve-SelectedScope -Before:($Phase -eq 'Before')
        # Only the discovery read uses azd's selection. Verify that exact name
        # and scope explicitly before relying on it for any initial observation.
        if ($Phase -eq 'Before') { Assert-StagingState $scope @{} }
        $null = Get-VidVerifiedSubscription -SubscriptionId $scope.subscription -TenantId $scope.tenant
        Assert-ReadContext $scope $ArmAccessToken
        if ($Phase -eq 'Before') { return New-Provenance $scope $ArmAccessToken $WindowPath }
        return Complete-Provenance $scope $ArmAccessToken
    }
}

function Assert-NoAuthorityDependency($Scope, $Token, $SiteHost) {
    Assert-ReadContext $Scope $Token -Admin
    try {
        $all = @(& $script:statusModule {
            param($Access)
            $response = Invoke-VidStatusGet -Uri 'https://verifiedid.did.msidentity.com/v1.0/verifiableCredentials/authorities' -AdminAccessToken $Access
            Get-CompleteInventory -Response $response -Kind Authority
        } $Token)
    } catch { throw 'Complete delegated authority GET is unavailable. Retain all resources.' }
    foreach ($authority in $all) {
        $metadata = $authority.keyVaultMetadata
        Assert-Id $metadata.subscriptionId
        if ($metadata.resourceGroup -isnot [string] -or $metadata.resourceGroup -cnotmatch '\A[a-zA-Z0-9_().-]{1,90}\z' -or
            $metadata.resourceName -isnot [string] -or $metadata.resourceName -cnotmatch '\A[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]\z') {
            throw 'Incomplete authority vault binding.'
        }
        $vault = "/subscriptions/$($metadata.subscriptionId)/resourceGroups/$($metadata.resourceGroup)/providers/Microsoft.KeyVault/vaults/$($metadata.resourceName)"
        if ($vault -ieq $Scope.vault -or $metadata.resourceName -ieq $Scope.vault.Split('/')[-1]) { throw 'Authority vault dependency.' }
        $did = $authority.didModel.did
        if ($did -cnotmatch '\Adid:web:([a-zA-Z0-9.-]+)(?::.*)?\z') { throw 'Cannot exclude authority hostname dependency.' }
        $hosts = @($Matches[1].TrimEnd('.'))
        foreach ($url in $authority.didModel.linkedDomainUrls) {
            $hosts += ([uri]$url).IdnHost.TrimEnd('.')
        }
        if ($Scope.domain -in $hosts -or $SiteHost -in $hosts) { throw 'Authority DID or linked origin dependency.' }
    }
}

function Assert-CurrentCustody($Evidence, $Scope, $Intent, $Completion) {
    Assert-Window $Evidence $Scope
    Assert-Text $Evidence.instance $Intent.instance 'custody instance'
    Assert-Text $Evidence.generation $Intent.generation 'custody generation'
    Assert-Text $Evidence.siteHost $Completion.siteHost 'endpoint custody'
    if ($Evidence.start -lt $Completion.completed -or $Evidence.end - $Evidence.start -gt 900) {
        throw 'Require fresh custody evidence covering at most 15 minutes.'
    }
    Assert-True $Evidence.noSharedDependencies 'noSharedDependencies'
    if ($Intent.resources.site -eq 'NewCandidate') {
        foreach ($field in 'exclusiveEndpointCustody','noExternalRoutes','noExternalConsumers') {
            Assert-True $Evidence.$field $field
        }
    }
    if ($Intent.resources.vault -eq 'NewCandidate') {
        Assert-True $Evidence.noVaultConsumers 'noVaultConsumers'
    }
}

function Assert-DependencyInventory($Scope, $Token, [string[]]$Candidates) {
    $group = $Scope.group
    $listed = @(Read-Collection $Scope $Token "$group/resources" '2021-04-01' "$group/providers")
    $unrelated = [Collections.Generic.List[string]]::new()
    foreach ($id in $Scope.site,$Scope.vault) {
        if ($id -notin @($listed | ForEach-Object { $_.id })) { throw 'Incomplete group membership.' }
    }
    foreach ($entry in $listed) {
        if ($entry.id -in $Scope.site,$Scope.vault) { continue }
        foreach ($candidate in $Candidates) {
            if ($entry.id.StartsWith("$candidate/", [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Unexpected dependent child resource.'
            }
        }
        $unrelated.Add($entry.id)
    }
    foreach ($parent in @("/subscriptions/$($Scope.subscription)",$group) + $Candidates) {
        $locks = "$parent/providers/Microsoft.Authorization/locks"
        if (@(Read-Collection $Scope $Token $locks '2016-09-01' $locks).Count) { throw 'A management lock prevents a clean dependency assessment.' }
    }
    if ($Scope.site -in $Candidates) {
        foreach ($child in 'customDomains','linkedBackends','userProvidedFunctionApps','privateEndpointConnections') {
            $path = "$($Scope.site)/$child"
            if (@(Read-Collection $Scope $Token $path '2024-11-01' $path).Count) { throw "Site dependency in $child." }
        }
    }
    if ($Scope.vault -in $Candidates) {
        foreach ($child in 'privateEndpointConnections','keys') {
            $path = "$($Scope.vault)/$child"
            if (@(Read-Collection $Scope $Token $path '2023-07-01' $path).Count) { throw "Vault dependency in $child." }
        }
    }
    return $unrelated
}

function Read-PlanEvidence {
    [CmdletBinding()]
    param([Security.SecureString]$ArmAccessToken, [Security.SecureString]$AdminAccessToken, [string]$CustodyPath)

    Import-VidAzdEnvironment -SelectedKeys $script:selectedKeys
    $scope = Resolve-SelectedScope
    $intent = Read-Intent $scope
    $completion = Read-Completion $scope $intent
    $custody = Read-Receipt $CustodyPath
    Assert-CurrentCustody $custody $scope $intent $completion
    Assert-ReadContext $scope $ArmAccessToken
    Assert-ReadContext $scope $AdminAccessToken -Admin
    $null = Get-VidVerifiedSubscription -SubscriptionId $scope.subscription -TenantId $scope.tenant
    $eligible = [Collections.Generic.List[string]]::new()
    $excluded = [Collections.Generic.List[object]]::new()
    $excluded.Add(@{id=$scope.group; reason='Always retain the group'})
    foreach ($kind in 'group','site','vault') {
        $resource = Read-Resource $scope $ArmAccessToken $kind
        if ($kind -eq 'group') { continue }
        if ($kind -eq 'site') {
            Assert-Text $resource.properties.defaultHostname $completion.siteHost 'current site hostname'
        }
        # Both identities, cross-resource custody and every authority remain in
        # scope. Local dependencies of an excluded resource are not candidates.
        if ($intent.resources.$kind -eq 'Reused') {
            if ($completion.created.PSObject.Properties[$kind]) { throw 'Conflicting reused resource evidence.' }
            $excluded.Add(@{id=$scope[$kind]; reason='Reused'})
            continue
        }
        if ($kind -eq 'site') {
            foreach ($field in 'customDomains','linkedBackends','userProvidedFunctionApps','repositoryUrl') {
                if ($resource.properties.PSObject.Properties[$field] -and $resource.properties.$field) { throw "Configured site dependency in $field." }
            }
        }
        if ($resource.properties.PSObject.Properties['privateEndpointConnections'] -and $resource.properties.privateEndpointConnections) {
            throw 'Private endpoint dependency.'
        }
        $current = Get-Creation $scope $ArmAccessToken $intent $kind $resource
        foreach ($key in $current.Keys) { Assert-Text $completion.created.$kind.$key $current[$key] "creation receipt $key" }
        $eligible.Add($scope[$kind])
    }
    foreach ($id in @(Assert-DependencyInventory $scope $ArmAccessToken $eligible.ToArray())) {
        $excluded.Add(@{id=$id; reason='Outside recorded child set'})
    }
    Assert-NoAuthorityDependency $scope $AdminAccessToken $completion.siteHost
    Assert-CurrentCustody $custody $scope $intent $completion
    # Never stream a partial plan. A failure anywhere above emits no candidates.
    [ordered]@{
        schema='vid.review.v1'; authorized=$false; observedAt=Get-Epoch; expiresAt=$custody.end
        generation=$intent.generation; eligibleIds=$eligible.ToArray(); exclusions=$excluded.ToArray()
        retained=@('Resource group','DNS','Tenant configuration','Soft-deleted resources')
    }
}

function Get-VidCleanupPlan {
    [CmdletBinding()]
    param([Security.SecureString]$ArmAccessToken, [Security.SecureString]$AdminAccessToken, [string]$CustodyPath)

    Invoke-InLocalEnvironment {
        Read-PlanEvidence -ArmAccessToken $ArmAccessToken -AdminAccessToken $AdminAccessToken -CustodyPath $CustodyPath
    }
}

function Invoke-InLocalEnvironment([scriptblock]$Action) {
    # Staged azd values belong to their selected environment only.
    $saved = @{}
    foreach ($key in $script:selectedKeys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key) }
    try { & $Action }
    finally {
        foreach ($key in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($key, ($saved[$key] ?? [NullString]::Value))
        }
    }
}

Export-ModuleMember -Function Save-VidProvisioningEvidence, Register-VidProvisioningAttempt, Get-VidCleanupPlan
