# Security

## Reporting a vulnerability

Use [GitHub's private vulnerability reporting form](https://github.com/nathanmcnulty/azd-verified-id/security/advisories/new). If the form is unavailable, ask the repository owner to arrange a private channel. If you use a GitHub issue to ask how to make contact, share no vulnerability details. Do not include credentials, tokens, tenant identifiers, callback URLs, connection strings, deployment output, or private signing material in a report.

## Supported versions

| Version | Security support |
| --- | --- |
| `main` | Supported. Security fixes are developed on the default branch. |
| Published releases | None have been published yet. When releases are published, the latest stable release will be supported while it remains latest; older releases will be unsupported unless listed here. |

## Response targets

The sole maintainer aims to acknowledge a private report within 7 calendar days and provide an initial triage or next-steps decision within 14 calendar days. These are targets, not a guarantee of emergency staffing or remediation time.

## Safe disclosure

Keep vulnerability details private until impact has been assessed and a fix, mitigation, or coordinated disclosure decision is available. Always redact credentials, tenant-specific values, bearer tokens, authorization codes, deployment tokens, and private signing material from any public disclosure, including after coordinated disclosure.

## Deployment boundaries

This template performs privileged tenant administration. Review the printed authority, tenant, subscription, resource group, Key Vault, and hostname before approving bootstrap or teardown. The tenant-wide `Verified ID optout` operation is irreversible and is disabled by default.

## Secret handling

Never commit bearer tokens, refresh tokens, authorization codes, deployment tokens, or private signing material. Treat `.azure` state and local evidence as sensitive administrative data.
