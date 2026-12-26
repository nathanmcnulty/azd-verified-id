# Review-only cleanup plan for infrastructure-only environments

**Every ordinary `azd down` stays blocked.** This optional workflow records evidence for a future review. It grants no rights and runs no cleanup. It cannot adopt an existing deployment from names, outputs, tags or the current skip and existence flags. Preserve legacy deployments, pending markers, signing material, DNS, groups and tenant settings.

## Trust boundary

Use PowerShell 7.6 or later. A custodian must independently establish an exclusive provisioning window and later review endpoint custody and external consumers. Keep their dated evidence and the original provider receipts privately. The local files are create-once records, not tamper-proof attestations. If a record is missing, edited, copied from another instance or no longer trustworthy, stop. Never manufacture a missing receipt or reset a generation.

The commands require the selected azd environment, an existing AzureCloud CLI session and caller-supplied SecureString tokens. They do not log in or obtain consent. ARM GETs require an existing delegated ARM token for the selected tenant and deployer. The plan additionally requires that same operator's existing Verified ID admin token for audience `6a8b4b39-c021-437c-b060-5a14a3fd65f3` and delegated `full_access`. This scope is write-capable. The planner only calls the authority collection GET through the status module. Local claim checks constrain routing. Each service must authenticate the request. Never put tokens, signing keys, raw responses or account details in the journal, source control or a public report.

## Provisioning boundary

1. Select and initialize a new environment with infrastructure-only bootstrap, explicit resource names, domain, tenant, subscription and operator. Before provisioning, supply an independently established window record. Use absolute paths to private JSON files. The variables below represent existing in-memory inputs.
2. Capture the initial observations once.

```powershell
./scripts/Save-VerifiedIdProvisioningEvidence.ps1 -Phase Before -WindowPath $windowPath -ArmAccessToken $arm
```

This step writes a local intent under `.azure/<environment>/verified-id-provenance/` and stages the environment instance, provisioning generation and per-child generation inputs in the selected azd environment. Only a 404 on the exact GET with a matching full target and resource-specific error code qualifies as initial absence. Denial, a missing parent, transport failure or an unsupported response records an unresolved state. A successful read means reuse. No stamp is staged for a reused child.

3. During a separately approved provisioning run, preprovision checks the selected scope, window and refreshed discovery against the saved intent and records the attempt. Bicep uses generation-specific nested deployment names and tags only on new candidate branches. The group never receives a generation tag. An intervening creator cannot be excluded by tags or by a generic PUT. Exclusive custody is essential. The evidence commands never initiate provisioning.
4. After successful infrastructure-only provisioning, while the original window is still active, capture the outcome.

```powershell
./scripts/Save-VerifiedIdProvisioningEvidence.ps1 -Phase After -ArmAccessToken $arm
```

Completion requires the generation-specific deployment, successful provider `Create` operation with status `Created`, exact target, correlation and operation IDs, and provider creation time within the window. The journal stores selected fields only. An incomplete attempt stays unresolved. Reruns cannot replace the initial classification or re-create a missing child under the old generation.

## Evidence inputs

Both JSON objects require the following fields. Times are integer Unix seconds. Boolean values must be JSON booleans.

| Field | Meaning |
| --- | --- |
| `windowId`, `start`, `end`, `exclusive` | Independent window GUID, inclusive start, exclusive end and confirmed exclusive custody |
| `scope.environment`, `scope.domain` | Exact selected environment name and normalized DID domain |
| `scope.tenant`, `scope.subscription`, `scope.operator` | Selected GUIDs |
| `scope.group`, `scope.site`, `scope.vault` | Full ARM IDs of the group, Static Web App and Key Vault |

The planning custody record needs a fresh window starting at or after completion, lasting at most 15 minutes. This is a local review limit. Include `instance`, `generation` and `siteHost` from the completed receipt. Supply independently established, affirmative `exclusiveEndpointCustody`, `noExternalRoutes`, `noExternalConsumers`, `noSharedDependencies` and `noVaultConsumers`. They cover dependencies that ARM cannot conclusively discover, including external DNS, client traffic, access by other systems and use of vault contents. A boolean alone cannot establish those facts.

## Read-only review

```powershell
./scripts/Get-VerifiedIdCleanupPlan.ps1 -CustodyPath $custodyPath -ArmAccessToken $arm -AdminAccessToken $admin
```

The planner imports the selected environment and checks pending intent and tenant history first. It requires fresh subscription and tenant verification, exact resource and deployment readbacks, group membership, locks, custom domains, backends, site function links, private endpoints, vault key inventory and a complete authority collection. One complete response per collection is required. Any continuation, incomplete result or missing read capability blocks the review. Every authority is checked, including unrelated DIDs that might share an origin or vault.

A terminating error returns no plan. A successful result contains `authorized: false`, an expiry, exact `eligibleIds` and exclusions. A mixed group can yield one child. Reused children and unrelated resources remain excluded. An empty list gives no candidates. The result proves neither delete rights nor freedom from subsequent changes. Do not feed it to a teardown command. Any future action needs separate approval and fresh evidence.

Only synthetic offline tests qualify this source. Native provider shapes and permissions remain unverified. Missing 404 targets, creation timestamps, operation details or unsupported inventory routes can prevent a plan even for a new deployment.
