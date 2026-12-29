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

This step writes a local intent under `.azure/<environment>/verified-id-provenance/` and stages the environment instance, provisioning generation and per-child generation inputs in the selected azd environment. Only a 404 on the exact GET with a matching full target and resource-specific error code qualifies as initial absence. Denial, a missing parent, transport failure or an unsupported response records an unresolved state. A successful read means reuse. A reused child gets an explicitly empty generation value.

Before capture reads the selection once, then uses the exact environment name with `--environment` for all staging reads and writes. It checks scope, holds and previously staged values before each write, writes the provisioning generation last and verifies all four values before reporting success. Changing the azd default cannot redirect a write. Keep exclusive control of the named environment throughout capture. The CLI can create a missing environment on write, and the read and write are separate operations. If a check or write fails, preserve the journal and any partial values for review. The command never retries against the default.

Only after all four setters succeed, the final named read confirms every value and the window checks pass does Before publish `staging.json`. This create-once receipt records the selected scope, instance, generation, window ID, verification time and SHA-256 of the exact `intent.json` bytes. The hash detects a mismatch under trusted custody. Anyone who can replace the journal could replace both files. See [interrupted staging](#interrupted-staging) if Before fails or its outcome is uncertain.

The journal directory and receipts are private at creation. Unix uses directory mode `0700` and file mode `0600`, subject to tighter process restrictions. Windows uses a protected directory ACL with an inheritable rule for the current user. Each write requires a private journal directory and a new file. Evidence capture restores the caller’s process variables on exit.

3. During a separately approved provisioning run, preprovision requires the matching staging receipt, checks the selected scope, window and refreshed discovery against the saved intent and records the attempt. Only markers from the selected azd environment opt in. The hook compares the selected environment, tenant, subscription, markers and provisioning status across discovery. A change blocks registration. The same refreshed snapshot determines whether this is the first attempt or a repeat. Bicep uses generation-specific nested deployment names and tags only on new candidate branches. The group never receives a generation tag. An intervening creator cannot be excluded by tags or by a generic PUT. Exclusive custody is essential. The evidence commands never initiate provisioning.
4. After successful infrastructure-only provisioning, while the original window is still active, capture the outcome.

```powershell
./scripts/Save-VerifiedIdProvisioningEvidence.ps1 -Phase After -ArmAccessToken $arm
```

Completion requires the generation-specific deployment, successful provider `Create` operation with status `Created`, exact target, correlation and operation IDs, and provider creation time within the window. The journal stores selected fields only. An incomplete attempt stays unresolved. Reruns cannot replace the initial classification or re-create a missing child under the old generation.

## Interrupted staging

Stop provisioning if Before throws, loses its response or leaves conflicting evidence. Even a failed final setter can persist its value. Reselecting the environment and seeing all four markers cannot establish that verification finished.

1. Preserve the original named environment, all markers and the complete private journal, including any `staging.pending` file. Keep the original window evidence and failure details private. Do not rerun Before, reset the generation, clear holds, edit receipts or promote a pending file.
2. Ask the custodian to compare the original intent, exact selected scope, window, named environment values and any staging, attempt or completion receipts. Independently determine whether provisioning began. Keep all resources and existing pending markers intact during review.
3. A missing, incomplete or mismatched staging receipt blocks registration, repeat validation, completion and planning for this generation. This includes older journals without the receipt. There is no automatic recovery or backfill. Resume only after separate review and approval with intact verified evidence. If that evidence cannot be established, keep the generation on hold. Any fresh deployment needs its own approved environment and window.

## Evidence inputs

Both JSON objects require the following fields. Times are integer Unix seconds. Boolean values must be JSON booleans.

| Field | Meaning |
| --- | --- |
| `windowId`, `start`, `end`, `exclusive` | Independent window GUID, inclusive start, exclusive end and confirmed exclusive custody |
| `scope.environment`, `scope.domain` | Exact selected environment name and normalized DID domain |
| `scope.tenant`, `scope.subscription`, `scope.operator` | Selected GUIDs |
| `scope.group`, `scope.site`, `scope.vault` | Full ARM IDs of the group, Static Web App and Key Vault |

The planning custody record needs a fresh window starting at or after completion, lasting at most 15 minutes. This is a local review limit. Include `instance`, `generation` and `siteHost` from the completed receipt. Always establish `noSharedDependencies` independently. A candidate site also requires `exclusiveEndpointCustody`, `noExternalRoutes` and `noExternalConsumers`. A candidate vault requires `noVaultConsumers`. Set each required field to true only after verifying the underlying facts, including external DNS, client traffic and use by other systems. ARM inventory alone cannot establish these facts.

## Read-only review

```powershell
./scripts/Get-VerifiedIdCleanupPlan.ps1 -CustodyPath $custodyPath -ArmAccessToken $arm -AdminAccessToken $admin
```

The planner imports the selected environment and checks pending intent and tenant history first. Every plan requires fresh subscription and tenant verification, exact readback of the group and both children, complete group membership, ancestor lock checks and a complete authority collection. Each candidate also needs deployment evidence, lock checks and private endpoint inventory. Site candidates require custom domain, backend and function link checks. Vault candidates require key inventory. Keys in a reused vault stay excluded and do not block an independent site. Shared dependencies and references to either child from any authority still block the entire plan. One complete response per collection is required. Any continuation, incomplete result or missing read capability blocks the review. Every authority is checked, including unrelated DIDs that might share an origin or vault.

A terminating error returns no plan. A successful result contains `authorized: false`, an expiry, exact `eligibleIds` and exclusions. A mixed group can yield one child. Reused children and unrelated resources remain excluded. An empty list gives no candidates. The result proves neither delete rights nor freedom from subsequent changes. Do not feed it to a teardown command. Any future action needs separate approval and fresh evidence.

Only synthetic offline tests qualify this source. Native provider shapes and permissions remain unverified. Missing 404 targets, creation timestamps, operation details or unsupported inventory routes can prevent a plan even for a new deployment.
