#Requires -Version 7.6
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param([Parameter(Mandatory)][guid]$ExpectedTenantId)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VerifiedId.psm1') -Force -DisableNameChecking
Import-VidAzdEnvironment

$tenantId = [guid](Get-VidEnvironmentValue -Name 'AZURE_TENANT_ID' -Required)
$subscriptionId = [guid](Get-VidEnvironmentValue -Name 'AZURE_SUBSCRIPTION_ID' -Required)
if ($tenantId -ne $ExpectedTenantId) { throw 'The expected tenant does not match the selected azd environment.' }

$null = Get-VidVerifiedSubscription -SubscriptionId $subscriptionId.Guid -TenantId $ExpectedTenantId.Guid

if ($PSCmdlet.ShouldProcess($tenantId.Guid, 'Remove recorded temporary Verified ID administration objects')) {
    Remove-VidOrphanedAdminApplication -TenantId $tenantId
}
