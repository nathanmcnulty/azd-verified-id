#Requires -Version 7.6
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VerifiedId.psm1') -Force -DisableNameChecking

Import-VidAzdEnvironment
Assert-VidNoPendingAuthorityCreate

$legacyReset = Get-VidEnvironmentValue -Name 'VERIFIED_ID_RESET_TENANT_ON_DOWN' -Default 'false'
if ($legacyReset -notin @('true', 'false')) {
    throw 'Invalid VERIFIED_ID_RESET_TENANT_ON_DOWN. Tenant reset is unsupported.'
}
if ($legacyReset -eq 'true') {
    throw 'VERIFIED_ID_RESET_TENANT_ON_DOWN is retired. Tenant-wide reset is never authorized by this hook.'
}
if (Get-VidEnvironmentValue -Name 'VERIFIED_ID_AUTHORITY_ID') {
    throw 'An authority is recorded. Preserve the signing vault and DID site until ownership and dependencies are reconciled.'
}

# Returning success lets azd delete resources. No current output proves that
# the whole deletion scope is exclusive or that no authority depends on it.
throw 'Cannot prove authority absence or exclusive resource ownership. Keep the resource group, signing vault, DID site and DNS records intact pending separate review.'
