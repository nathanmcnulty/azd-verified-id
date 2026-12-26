#Requires -Version 7.6
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VerifiedId.psm1') -Force -DisableNameChecking

Import-VidAzdEnvironment
Assert-VidNoPendingAuthorityCreate
Initialize-VidEnvironmentDefaults

$requiredCommands = @('az', 'azd', 'pwsh')
foreach ($command in $requiredCommands) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Required command '$command' is not installed or is not on PATH."
    }
}

$hostname = Normalize-VidHostname -Value (Get-VidEnvironmentValue -Name 'VERIFIED_ID_DOMAIN' -Required)
Set-VidEnvironmentValue -Name 'VERIFIED_ID_DOMAIN' -Value $hostname
Set-VidEnvironmentValue -Name 'VERIFIED_ID_ORIGIN' -Value "https://$hostname/"
Set-VidEnvironmentValue -Name 'VERIFIED_ID_DID' -Value "did:web:$hostname"

$sku = (Get-VidEnvironmentValue -Name 'VERIFIED_ID_KEY_VAULT_SKU' -Required).ToLowerInvariant()
if ($sku -notin @('standard', 'premium')) { throw "Unsupported Key Vault SKU '$sku'." }
if ($sku -eq 'premium' -and -not (ConvertTo-VidBoolean -Value $env:VERIFIED_ID_ALLOW_PREMIUM)) {
    throw "Premium Key Vault requires an explicit deployment opt-in: azd env set VERIFIED_ID_ALLOW_PREMIUM true"
}

foreach ($name in @('VERIFIED_ID_EMPLOYEE_CARD_BACKGROUND_COLOR', 'VERIFIED_ID_EMPLOYEE_CARD_TEXT_COLOR')) {
    $color = Get-VidEnvironmentValue -Name $name -Required
    if ($color -notmatch '^#[0-9A-Fa-f]{6}$') { throw "$name must be a six-digit hexadecimal color such as #000000." }
}
foreach ($name in @('VERIFIED_ID_ALLOW_PREMIUM', 'VERIFIED_ID_SKIP_TENANT_BOOTSTRAP', 'VERIFIED_ID_ENABLE_PURGE_PROTECTION')) {
    ConvertTo-VidBoolean -Value (Get-VidEnvironmentValue -Name $name -Required) | Out-Null
}
$skipTenantBootstrap = ConvertTo-VidBoolean -Value (Get-VidEnvironmentValue -Name 'VERIFIED_ID_SKIP_TENANT_BOOTSTRAP' -Required)
if (-not $skipTenantBootstrap) {
    if (@('VERIFIED_ID_TEMP_PERMISSION_GRANT_ID', 'VERIFIED_ID_TEMP_SERVICE_PRINCIPAL_ID', 'VERIFIED_ID_TEMP_APPLICATION_OBJECT_ID') |
        Where-Object { Get-VidEnvironmentValue -Name $_ }) {
        throw 'A previous run left temporary administration object IDs. Run the explicit orphan recovery command before tenant bootstrap.'
    }
    Assert-VidGraphBootstrapPermission -TenantId ([guid]$env:AZURE_TENANT_ID)
}

$account = Get-VidVerifiedSubscription
if ($env:VERIFIED_ID_ENVIRONMENT_INSTANCE -or $env:VERIFIED_ID_PROVISIONING_GENERATION -or $env:VERIFIED_ID_SITE_GENERATION -or $env:VERIFIED_ID_VAULT_GENERATION) {
    Import-Module (Join-Path $PSScriptRoot 'modules/VidCleanup.psm1') -Force
    Register-VidProvisioningAttempt
}
Write-VidStep 'Verified ID deployment preflight'
Write-VidInfo "Tenant: $($account.tenantId)"
Write-VidInfo "Subscription: $($account.name) ($($account.id))"
Write-VidInfo "Authority: $env:VERIFIED_ID_DISPLAY_NAME"
Write-VidInfo "DID: $env:VERIFIED_ID_DID"
Write-VidInfo "Key Vault SKU: $sku"
Write-VidSuccess 'Preprovision validation completed'
