# Deploy Microsoft Entra Verified ID

This template sets up Microsoft Entra Verified ID for your organization and creates a **Verified Employee** credential for your users.

It automatically:

- Creates the Azure resources needed to protect signing keys and publish your organization's identity
- Connects Verified ID to a public domain that you control
- Creates the Verified Employee credential using information from Microsoft Entra ID
- Makes the credential available from [My Account](https://myaccount.microsoft.com/)

You do not need to build or host an application. The deployment guides you through the required sign-ins and tells you exactly which DNS records to create.

> [!WARNING]
> This deployment creates a Verified ID authority and credential configuration in the selected tenant and publishes a public identity domain. Review the tenant, subscription, domain, and removal guidance before proceeding.

## Before You Start

Install these free Microsoft tools on your computer:

- [Azure CLI](https://aka.ms/installazurecli)
- [Azure Developer CLI](https://aka.ms/azure-dev/install)
- [PowerShell 7.6+](https://aka.ms/powershell-release?tag=stable)

You also need:

- An Azure subscription where you are a **Contributor**
- An administrator account in the Microsoft Entra tenant
- Access to edit DNS records for your organization's public domain

For the simplest first deployment, use a **Global Administrator** account. Some environments already have the required Microsoft Graph permissions consented. If Graph consent has not been completed previously, the deployment may require a **Global Administrator or Privileged Role Administrator**. See [Advanced configuration](docs/advanced-configuration.md) for the exact permissions and the least-privilege, multi-authority option.

## Quick Start

Use existing authorized Azure CLI and azd sessions. In an empty folder, initialize the template, select the azd environment, and supply the approved subscription and its independently expected tenant before running the hooks. Replace the placeholders with your own IDs.

```powershell
azd init -t nathanmcnulty/azd-verified-id
azd env set AZURE_SUBSCRIPTION_ID "<subscription-guid>"
azd env set AZURE_TENANT_ID "<tenant-guid>"
azd up
```

Follow the instructions shown in the terminal. The deployment will:

1. Verify the selected Enabled AzureCloud subscription and tenant without changing the Azure CLI default.
2. Ask you to confirm the organization name shown on the credential.
3. Ask you to confirm the public Verified ID hostname.
4. Ask whether the signing Key Vault should be protected from permanent deletion.
5. Open a browser for administrator approval.
6. Create the Azure resources and Verified ID authority.

The default Verified ID address is `did.<your-primary-domain>`. For example, an organization using `contoso.com` gets `did.contoso.com`.

## Complete the DNS Step

The first run normally pauses and prints two DNS records:

- A **TXT** record that proves domain ownership
- A **CNAME** record that points the Verified ID domain to Azure

Create or replace those records with your DNS provider. Copy the names and values exactly as shown. If you use Cloudflare, set the CNAME to **DNS only**, not proxied.

After the records are saved, run:

```powershell
azd hooks run postprovision
```

The deployment waits for DNS, HTTPS, and Microsoft Entra replication. It then creates the Verified Employee credential and enables it in My Account.

Success looks like this:

```text
[OK] Verified ID persisted public DID and linked-domain verification
[OK] Managed VerifiedEmployee credential created
[OK] VerifiedEmployee credential enabled in My Account
[OK] Verified ID deployment is complete
```

## Confirm the Result

In the [Microsoft Entra admin center](https://entra.microsoft.com/):

1. Open **Verified ID**.
2. Confirm that domain ownership is verified.
3. Open **Credentials** and select **Verified Employee**.
4. Confirm that the credential is available in My Account.

Users can then visit [My Account](https://myaccount.microsoft.com/) to obtain their Verified Employee credential in Microsoft Authenticator.

## What Gets Created

The default deployment creates:

- One Azure resource group
- One Standard Azure Key Vault for Verified ID signing keys
- One Free Azure Static Web App for the public identity files
- One `did:web` Verified ID authority
- One Verified Employee credential enabled in My Account

Automated tenant setup uses a temporary delegated client for the separate Verified ID Admin API. Use [infrastructure-only deployment](docs/advanced-configuration.md#infrastructure-only-deployment) if you want to prepare Azure resources and administer Verified ID in the Entra admin center.

## Safe to Run Again

For read-only observations, use [setup status](docs/read-only-setup-status.md) with PowerShell 7.6+:

```powershell
./scripts/Get-VerifiedIdSetupStatus.ps1
```

If `VERIFIED_ID_AUTHORITY_CREATE_PENDING` is set, stop before retrying or tearing down. The hook records the intended DID before the single create request. An interrupted request can succeed before the authority appears in inventory. A matching DID alone cannot prove ownership. Keep the marker until an authorized operator reconciles the exact authority ID, domain, vault and signing material or establishes that creation failed. Preserve the verified ID before clearing the marker for an approved resume.

For a separately authorized mutating deployment resume, use:

```powershell
azd hooks run postprovision
```

The template verifies the existing authority and credential instead of replacing them. Existing Verified Employee settings are never overwritten.

## Common Issues

| Message or symptom | What to do |
| --- | --- |
| `DnsActionRequired` | Create the TXT and CNAME records printed by the deployment, then run `azd hooks run postprovision`. |
| Domain validation is still pending | Wait a few minutes for DNS propagation, then run the postprovision command again. |
| The wrong tenant or subscription is selected | Check the two azd target IDs and the existing signed-in sessions before retrying. |
| `AADSTS700016` references an unfamiliar application ID | Close that old browser tab. It belongs to a temporary application from an earlier timed-out run and has already been deleted. |
| Browser sign-in is unavailable | Resolve the normal operating-system or browser authentication requirement before retrying; this template does not use device-code authentication. |

## Removing the Deployment

**The template blocks every `azd down`, including infrastructure-only deployments.** The hook cannot verify exclusive ownership of the deletion scope or rule out an active authority, signing keys or DNS dependencies. The legacy `VERIFIED_ID_RESET_TENANT_ON_DOWN` option and hostname confirmations cannot authorize removal.

New infrastructure-only environments can opt in to [prospective ownership records and read-only cleanup planning](docs/cleanup-plan.md) before provisioning. A plan does not authorize removal.

Keep the vault, DID site, DNS records and environment state intact. Use [read-only setup status](docs/read-only-setup-status.md) for observations and arrange a separate ownership and dependency review. [Removal and tenant reset](docs/advanced-configuration.md#removal-and-tenant-reset) explains the limited recovery path for recorded temporary admin objects.

## More Information

- [Advanced configuration](docs/advanced-configuration.md)
- [Verified Employee details](credential/verified-employee.md)
- [Security guidance](SECURITY.md)

## Repository validation

Use PowerShell 7.6+ with Pester 6.2.0 and PSScriptAnalyzer 1.25.0. From the repository root, run:

~~~powershell
Install-Module Pester -RequiredVersion 6.2.0 -Scope CurrentUser -Force
Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope CurrentUser -Force
./scripts/Test-Repository.ps1
~~~

The validator records the selected runtime and test-module versions, checks syntax, builds Bicep and requires every registered test to pass. Missing Pester, empty suites, skipped, inconclusive or unexecuted cases fail validation. These offline checks do not prove deployment, DNS verification, issuance or presentation.

## Local template upgrades

From the initialized project's root, use the helper from a separate trusted
Git checkout of the approved target. The checkout must have both version tags.
Use versions that match the installed source and approved target.

```powershell
../upstream/scripts/Update-Solution.ps1 -Source ../upstream -From v0.1.0 -To v0.1.1
```

Review the preview and migration notes before repeating with `-Apply`.
The helper updates project source and preserves `.azure/`, local reports,
and GitHub workflows. Follow [Advanced configuration](docs/advanced-configuration.md) before
any deployment or recovery operation. An installation without a verified
source tag needs manual review.

See [Release integrity](docs/release.md) for the verified update notice.
