# Release integrity

The [release workflow](../.github/workflows/release-attestation.yml) prepares
one source archive from the exact commit selected by a verified signed
annotated version tag. It generates and verifies provenance for that archive
before uploading it as a workflow artifact. It cannot create GitHub Releases.

Before the first public release, a maintainer must review the intended
default-branch commit, its complete validation, repository visibility, and the
authorized signer. Confirm that the active ruleset covers the version tag and
blocks updates and deletion. The workflow requires a protected tag ref, and
its tag verification binds the GitHub tag object to the local tag, commit,
and triggering commit. The protected-ref check does not identify the
individual rules or approve a signer.

After the approved tag run succeeds, download its original archive and verify
it with the approved tag and full commit SHA:

```bash
gh attestation verify ./azd-verified-id-vX.Y.Z.tar.gz \
  --repo nathanmcnulty/azd-verified-id \
  --signer-workflow nathanmcnulty/azd-verified-id/.github/workflows/release-attestation.yml \
  --source-ref refs/tags/vX.Y.Z --source-digest FULL_REVIEWED_COMMIT_SHA \
  --deny-self-hosted-runners
```

Recheck that the tag still selects the reviewed commit at release time.
If a maintainer approves a GitHub Release, attach the same verified archive
without rebuilding or renaming its contents. Every additional published
artifact needs its own provenance and verification for its exact bytes.
Keep deployment output, tenant configuration, credentials, and signing keys
out of release assets.
