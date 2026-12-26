#Requires -Version 7.6
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Before','After')][string]$Phase,
    [Security.SecureString]$ArmAccessToken,
    [string]$WindowPath
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'modules/VidCleanup.psm1') -Force
Save-VidProvisioningEvidence @PSBoundParameters | ConvertTo-Json -Depth 8
