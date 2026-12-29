#Requires -Version 7.6
[CmdletBinding()]
param(
    [Security.SecureString]$ArmAccessToken,
    [Security.SecureString]$AdminAccessToken,
    [string]$CustodyPath
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'modules/VidCleanup.psm1') -Force
Get-VidCleanupPlan @PSBoundParameters | ConvertTo-Json -Depth 8
