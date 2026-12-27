# Advanced Configuration

The default configuration is designed for a guided `azd init` and `azd up` deployment. Change these values only when the organization requires different names, regions, branding, or automation behavior.

The guided command prompts for the issuer display name, Verified ID hostname, and purge protection. Standard azd prompts select the environment, subscription, and Azure location. A GUI can set these values before deployment to suppress the corresponding questions.

Set an option before deployment with:

```powershell
azd env set <NAME> <VALUE>
```

## Core Options

| Name | Default | Purpose |
| --- | --- | --- |
| `AZURE_LOCATION` | `westus2` | Azure region for the Key Vault and resource group |
| `VERIFIED_ID_STATIC_WEB_APP_LOCATION` | `eastus2` | Azure region for the public DID website |
| `VERIFIED_ID_DISPLAY_NAME` | Tenant organization name | Name shown as the authority and credential issuer |
| `VERIFIED_ID_DOMAIN` | `did.<primary-domain>` | Public hostname used by `did:web` |
| `VERIFIED_ID_KEY_VAULT_SKU` | `standard` | Key Vault SKU |
| `VERIFIED_ID_ENABLE_PURGE_PROTECTION` | `false` | Protect a production signing vault from permanent deletion |
| `VERIFIED_ID_EMPLOYEE_LOGO_URI` | Microsoft logo URL | Anonymous HTTPS logo used when the credential is created |

Purge protection must be selected before the first deployment. The template does not modify this setting on an existing signing vault.

Premium Key Vault requires both settings:

```powershell
azd env set VERIFIED_ID_KEY_VAULT_SKU premium
azd env set VERIFIED_ID_ALLOW_PREMIUM true
```

## Resource Names

Names are stable and generated automatically from the azd environment and subscription. They can be overridden before the first deployment.

| Name | Generated default |
| --- | --- |
| `AZURE_RESOURCE_GROUP_NAME` | `rg-verified-id-<environment>` |
| `VERIFIED_ID_KEY_VAULT_NAME` | Globally unique `kvvid...` name |
| `VERIFIED_ID_STATIC_WEB_APP_NAME` | Globally unique `swa-vid...` name |

## Credential Appearance

These values are used only when a missing Verified Employee credential is created. The template never restyles an existing credential.

| Name | Default |
| --- | --- |
| `VERIFIED_ID_EMPLOYEE_LOCALE` | `en-US` |
| `VERIFIED_ID_EMPLOYEE_CARD_TITLE` | `Verified Employee` |
| `VERIFIED_ID_EMPLOYEE_CARD_BACKGROUND_COLOR` | `#000000` |
| `VERIFIED_ID_EMPLOYEE_CARD_TEXT_COLOR` | `#FFFFFF` |
| `VERIFIED_ID_EMPLOYEE_CARD_DESCRIPTION` | `This verifiable credential is issued to all members of the {displayName} org.` |
| `VERIFIED_ID_EMPLOYEE_LOGO_DESCRIPTION` | `Default verified employee logo` |
| `VERIFIED_ID_EMPLOYEE_CONSENT_TITLE` | `Do you want to accept the verified employee credential from {displayName}.` |
| `VERIFIED_ID_EMPLOYEE_CONSENT_INSTRUCTIONS` | `Verify your identity and workplace the easy way. Add this ID for online and in-person use.` |

`{displayName}` is replaced with `VERIFIED_ID_DISPLAY_NAME` during creation. Color values must use the `#RRGGBB` format. Logo URLs must use HTTPS and allow anonymous access.

## Authentication Options

Tenant bootstrap, postprovision resume, and the optional tenant reset use the [Verified ID Admin API](https://learn.microsoft.com/en-us/entra/verified-id/admin-api#authentication) at `verifiedid.did.msidentity.com`. Microsoft documents a delegated token for the Verifiable Credentials Service Admin resource with scope `6a8b4b39-c021-437c-b060-5a14a3fd65f3/full_access` and an administrator with the Authentication Policy Administrator role. The stock Azure CLI, azd, and Microsoft Graph PowerShell sign-ins do not provide a documented path to acquire that permission for their default application identities. The Graph token used for directory operations has a different audience.

The template creates a temporary delegated client for that operation, opens the system browser with the signed-in administrator as the login hint, and attempts to remove the temporary grant and objects when the operation ends. The separate [Verified ID Request Service](https://learn.microsoft.com/en-us/entra/verified-id/get-started-request-api) has its own permissions for workloads that issue or verify credentials.

If the local browser callback is unavailable, resolve the normal operating-system or browser authentication issue before retrying. This template does not use device-code authentication.

Authorization URLs from timed-out operations stop working because their temporary applications are deleted. Close old tabs and rerun the command to start a new authorization.

For least privilege, separate the authorities: the feature operator needs Authentication Policy Administrator plus permission to create temporary application registrations and principal-specific delegated permission grants, while a **Global Administrator or Privileged Role Administrator** approves the Microsoft Graph API permissions needed by the bootstrap client. The required delegated Graph scopes are `Application.ReadWrite.All` and `DelegatedPermissionGrant.ReadWrite.All`; they must be present in the signed-in Graph context before tenant bootstrap. The same person need not hold every role, but a Graph consent administrator and the feature operator must both participate. Infrastructure-only preprovision does not require these write scopes.

## Infrastructure-Only Deployment

To prepare the Azure resources without creating the temporary client or running Verified ID tenant setup:

```powershell
azd env set VERIFIED_ID_SKIP_TENANT_BOOTSTRAP true
azd up
```

For manual administration, follow Microsoft’s [advanced setup in the Entra admin center](https://learn.microsoft.com/en-us/entra/verified-id/verifiable-credentials-configure-tenant). The infrastructure-only run does not onboard the tenant, create an authority or credential, or enable My Account. Set the value back to `false` only when you intend to run the template’s automated tenant setup.

If a prior interrupted bootstrap left temporary administration object IDs, preprovision stops before starting another tenant bootstrap. Review the selected tenant and run `./scripts/Remove-OrphanedAdminApplication.ps1 -ExpectedTenantId <tenant-guid>` as a separate confirmed recovery action. The cleanup uses only recorded exact IDs and requires the tenant recorded with those IDs to match the selected azd and Azure CLI tenant. Older records without a tenant binding require manual exact-ID review and removal; the script will refuse to guess their tenant.

## Unattended Deployment

Interactive approval is the safer default. For controlled automation, provide an exact DID confirmation in the process environment:

```powershell
$env:AZD_VERIFIED_ID_NON_INTERACTIVE = 'true'
$env:AZD_VERIFIED_ID_CONFIRM_BOOTSTRAP_DID = 'did:web:did.contoso.com'
azd up --no-prompt
```

Do not persist confirmation variables in the azd environment. Normal browser or operating-system administrator authorization is still required because the template does not retain an application credential or refresh token.

## Resume and Status

Use [read-only setup status](read-only-setup-status.md) with PowerShell 7.6+ for fresh independent gates. Stored azd status values describe a previous run; they are not fresh proof. The status command performs no bootstrap, signing-secret access or writes.

For a separately authorized mutating resume after DNS changes, run:

```powershell
azd hooks run postprovision
```

The hook verifies persisted authority and contract IDs, Key Vault metadata, public DID files, domain ownership, the credential manifest, and My Account settings. It does not use display names as identity and does not update an existing credential.

Useful status values are stored in the azd environment:

| Status | Meaning |
| --- | --- |
| `Complete` | Deployment and tenant configuration are ready |
| `DnsActionRequired` | DNS records must be created or corrected |
| `AwaitingHttps` | DNS is correct and Azure HTTPS configuration is still propagating |
| `Failed` | The last reconciliation did not complete; review the terminal error |

## Removal and Tenant Reset

Normal `azd down` removes Azure resources but does not reset the Verified ID tenant. Removing those resources while an authority remains configured breaks that authority, so the command requires confirmation.

Tenant-wide opt-out is appropriate only for a dedicated test tenant or an intentional permanent reset. It invalidates every issued credential and removes all authorities and contracts.

```powershell
azd env set VERIFIED_ID_RESET_TENANT_ON_DOWN true
azd down --purge
```

The teardown hook clears My Account settings, waits for every authority to disappear, deletes Azure resources, and purges the Key Vault. Interactive confirmation requires typing the configured hostname.

For noninteractive reset, set `AZD_VERIFIED_ID_CONFIRM_TENANT_RESET_DOMAIN` in the process environment to the exact hostname. Noninteractive resource deletion without tenant reset similarly requires `AZD_VERIFIED_ID_CONFIRM_RESOURCE_DELETE_DOMAIN`.

## Wizard Integration

User-facing inputs are mapped in [`infra/main.parameters.json`](../infra/main.parameters.json) and described by Bicep parameter metadata. Early initialization hooks calculate tenant-derived defaults before azd resolves infrastructure inputs.

A GUI should present normal user inputs such as subscription, region, domain, branding, SKU, and purge protection. It should hide computed IDs, existence flags, status values, DNS tokens, and temporary object IDs. Safety confirmations should be requested at execution time and passed only to the child process.
