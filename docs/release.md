# Release integrity

The [release workflow](../.github/workflows/release-attestation.yml) prepares
one source archive from the exact commit selected by a protected
annotated version tag. It generates and verifies provenance for that archive
before uploading it as a workflow artifact. It cannot create GitHub Releases.

Before the first public release, a maintainer must review the intended
default-branch commit, its complete validation, repository visibility, and the
authorized tag creator. Confirm that the active ruleset covers the version tag and
restricts creation to authorized release actors and blocks updates and deletion.
Review the combined rules and bypass actors before creating the tag. A tag push
runs the workflow from the tagged commit, so the creation restriction must be
effective before the workflow starts. The workflow requires a protected tag ref.
Its tag verification binds the GitHub tag object to the local tag, commit,
and triggering commit. The protected-ref check does not identify the
individual rules or identify the tag creator.

After the approved tag run succeeds, download its original archive and verify
it with the approved tag and full commit SHA:

```bash
gh attestation verify ./azd-verified-id-vX.Y.Z.tar.gz \
  --hostname github.com --repo nathanmcnulty/azd-verified-id \
  --signer-workflow nathanmcnulty/azd-verified-id/.github/workflows/release-attestation.yml \
  --signer-digest FULL_REVIEWED_COMMIT_SHA \
  --source-ref refs/tags/vX.Y.Z --source-digest FULL_REVIEWED_COMMIT_SHA \
  --predicate-type https://slsa.dev/provenance/v1 \
  --cert-oidc-issuer https://token.actions.githubusercontent.com --deny-self-hosted-runners
```

Recheck that the tag still selects the reviewed commit at release time.
If a maintainer approves a GitHub Release, attach the same verified archive
without rebuilding or renaming its contents. Download the published Release
asset and run the same verification against those downloaded bytes. Every
additional published artifact needs provenance for its exact bytes.
Keep deployment output, tenant configuration, credentials, and signing keys
out of release assets.

For a stable tag matching `azure.yaml` and containing release notes, the same
workflow uploads a separate verified `azd-solution-update.json` artifact. Put the upgrade and migration
notes in the approved tag annotation. If the maintainer approves attaching
the notice, verify its exact bytes using the command above with
`./azd-solution-update.json` as the subject. Use the same tag and source commit
as the archive.
