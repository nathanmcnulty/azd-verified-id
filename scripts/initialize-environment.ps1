#Requires -Version 7.6
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VerifiedId.psm1') -Force -DisableNameChecking

Import-VidAzdEnvironment
Assert-VidNoPendingAuthorityCreate
Initialize-VidEnvironmentDefaults
Initialize-VidInteractiveConfiguration
