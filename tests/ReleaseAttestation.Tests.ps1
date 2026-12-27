BeforeAll {
    $script:releaseWorkflow = Get-Content (Join-Path $PSScriptRoot '../.github/workflows/release-attestation.yml') -Raw
}

Describe 'Release attestation workflow boundaries' {
    It 'only schedules new version-tag pushes and scopes release permissions to the guarded job' {
        $script:releaseWorkflow | Should -Match '(?m)^on:\r?\n  push:\r?\n    tags:\r?\n      - ''v\*''\r?\n\r?\npermissions: \{\}$'
        $script:releaseWorkflow | Should -Match "github\.repository == 'nathanmcnulty/azd-verified-id' &&"
        $script:releaseWorkflow | Should -Match 'github\.event\.repository\.private == false &&'
        $script:releaseWorkflow | Should -Match "github\.event_name == 'push' && github\.event\.created == true &&"
        $script:releaseWorkflow | Should -Match "github\.ref_protected && startsWith\(github\.ref, 'refs/tags/v'\)"
        $script:releaseWorkflow | Should -Match "!contains\(github\.ref_name, '/'\)"
        $script:releaseWorkflow | Should -Match '(?m)^    permissions:\r?\n      contents: read\r?\n      id-token: write\r?\n      attestations: write\r?$'
        $script:releaseWorkflow | Should -Not -Match 'contents: write|secrets\.|gh release|workflow_dispatch|pull_request'
    }

    It 'uploads and attests the same archive using only full action pins' {
        $actions = [regex]::Matches($script:releaseWorkflow, '(?m)^\s+uses: (\S+)')
        $actions.Count | Should -Be 5
        foreach ($action in $actions) {
            $action.Groups[1].Value | Should -Match '^actions/(checkout|upload-artifact|attest)@[a-f0-9]{40}$'
        }
        $script:releaseWorkflow | Should -Match '(?m)^          path: \$\{\{ steps\.bundle\.outputs\.path \}\}'
        $script:releaseWorkflow | Should -Match '(?m)^          subject-path: \$\{\{ steps\.bundle\.outputs\.path \}\}'
        $script:releaseWorkflow.IndexOf('Generate SLSA provenance attestation') | Should -BeLessThan $script:releaseWorkflow.IndexOf('Verify source provenance')
        $script:releaseWorkflow.IndexOf('Verify source provenance') | Should -BeLessThan $script:releaseWorkflow.IndexOf('Upload verified source release bundle')
    }

    It 'attests and verifies a separate update notice without changing the source archive path' {
        $script:releaseWorkflow | Should -Match 'subject-path: \$\{\{ steps\.notice\.outputs\.path \}\}'
        $script:releaseWorkflow | Should -Match 'path: \$\{\{ steps\.notice\.outputs\.path \}\}'
        $script:releaseWorkflow | Should -Match 'ATTESTATION_BUNDLE: \$\{\{ steps\.attest_notice\.outputs\.bundle-path \}\}'
        $script:releaseWorkflow | Should -Match 'gh attestation verify "\$\{NOTICE\}" --bundle'
        $script:releaseWorkflow.IndexOf('Upload verified source release bundle') | Should -BeLessThan $script:releaseWorkflow.IndexOf('Prepare solution update notice')
        $script:releaseWorkflow.IndexOf('Verify solution update notice provenance') | Should -BeLessThan $script:releaseWorkflow.IndexOf('Upload verified solution update notice')
    }
}

Describe 'Release attestation output wiring' {
    It 'passes only the verified commit output to the archive step' {
        $verification = [regex]::Match($script:releaseWorkflow, '(?s)- name: Verify annotated tag.*?(?=\r?\n      - name:)').Value
        $bundle = [regex]::Match($script:releaseWorkflow, '(?s)- name: Create deterministic source release bundle.*?(?=\r?\n      - name:)').Value
        $verification | Should -Match '(?m)^        id: verify_tag$'
        $verification | Should -Match 'echo "commit=\$\{tag_commit\}" >> "\$\{GITHUB_OUTPUT\}"'
        $bundle | Should -Match 'VERIFIED_COMMIT: \$\{\{ steps\.verify_tag\.outputs\.commit \}\}'
        $bundle | Should -Match 'git archive .*"\$\{VERIFIED_COMMIT\}"'
        $bundle | Should -Not -Match 'git (rev-list|rev-parse)'
    }
}

# The producer runs on ubuntu-latest. Execute its actual Bash blocks there;
# Windows validation still checks the cross-step output wiring above.
Describe 'Release attestation producer offline execution' -Skip:(-not $IsLinux) {
    BeforeAll {
        $steps = @{}
        foreach ($step in @{
            'verify.sh' = 'Verify annotated tag'
            'bundle.sh' = 'Create deterministic source release bundle'
            'provenance.sh' = 'Verify source provenance'
        }.GetEnumerator()) {
            $pattern = '(?s)- name: ' + [regex]::Escape($step.Value) + '.*?run: \|\r?\n(?<code>.*?)(?=\r?\n      - name:|\z)'
            $match = [regex]::Match($script:releaseWorkflow, $pattern)
            if (-not $match.Success) { throw "Missing workflow step: $($step.Value)" }
            $steps[$step.Key] = $match.Groups['code'].Value -replace '(?m)^          ', ''
        }

        function Invoke-ReleaseProducerFixture {
            param(
                [hashtable] $Ref = @{},
                [hashtable] $Tag = @{},
                [string] $Case = 'valid'
            )

            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $root | Out-Null
            foreach ($step in $steps.GetEnumerator()) {
                Set-Content (Join-Path $root $step.Key) -Value ($step.Value -replace "`r`n", "`n") -Encoding utf8NoBOM
            }
            @{ ref = $Ref; tag = $Tag } | ConvertTo-Json -Depth 10 |
                Set-Content (Join-Path $root 'overrides.json') -Encoding utf8NoBOM
            $fixture = @'
set -euo pipefail
export FIXTURE_ROOT="$PWD"
# Isolate Git configuration and prohibit every transport except local files.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
export GIT_TERMINAL_PROMPT=0 GH_TOKEN='' GITHUB_TOKEN=''
export GIT_AUTHOR_NAME='release fixture' GIT_AUTHOR_EMAIL='release@example.invalid'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
git init --quiet --initial-branch=main origin
cd origin
printf 'base\n' > payload.txt
git add payload.txt
git commit --quiet -m base
base_commit="$(git rev-parse HEAD)"
printf 'reviewed release\n' > payload.txt
git commit --quiet -am release
release_commit="$(git rev-parse HEAD)"
tag='v1.2.3'
tag_sha='1111111111111111111111111111111111111111'
printf 'later main\n' > payload.txt
git commit --quiet -am later
cd "$FIXTURE_ROOT"
git clone --quiet --no-local origin checkout
cd checkout
git checkout --quiet --detach "$release_commit"

export GITHUB_REF="refs/tags/${tag}" GITHUB_SHA="$release_commit" GITHUB_REF_PROTECTED=true
export GITHUB_REPOSITORY='example/reference' GITHUB_OUTPUT="$FIXTURE_ROOT/verify.outputs"
export RUNNER_TEMP="$FIXTURE_ROOT"
printf '%s\n' "$release_commit" > "$FIXTURE_ROOT/expected-commit.txt"
printf '%s\n' "$tag_sha" > "$FIXTURE_ROOT/expected-tag-object.txt"

jq -n --arg ref "$GITHUB_REF" --arg sha "$tag_sha" --slurpfile overrides "$FIXTURE_ROOT/overrides.json" \
    '{ref:$ref,object:{type:"tag",sha:$sha}} * $overrides[0].ref' > "$FIXTURE_ROOT/ref.json"
jq -n --arg tag "$tag" --arg sha "$tag_sha" --arg commit "$release_commit" --slurpfile overrides "$FIXTURE_ROOT/overrides.json" \
    '{sha:$sha,tag:$tag,object:{type:"commit",sha:$commit},verification:{verified:false}} * $overrides[0].tag' > "$FIXTURE_ROOT/tag.json"

# A shell function shadows gh completely; unexpected requests fail instead of
# falling through to an installed CLI or contacting a service.
gh() {
    printf '%s\n' "$*" >> "$FIXTURE_ROOT/api.calls"
    if [[ "$#" == 2 && "$1" == api && "$2" == repos/example/reference/git/ref/tags/v1.2.3 ]]; then
        cat "$FIXTURE_ROOT/ref.json"
    elif [[ "$#" == 2 && "$1" == api && "$2" == "repos/example/reference/git/tags/$(cat "$FIXTURE_ROOT/expected-tag-object.txt")" ]]; then
        cat "$FIXTURE_ROOT/tag.json"
    elif [[ "$1 $2" == 'attestation verify' ]]; then
        expected=(attestation verify "$ARCHIVE" --bundle "$ATTESTATION_BUNDLE"
          --hostname github.com --repo "$GITHUB_REPOSITORY"
          --signer-workflow "$GITHUB_REPOSITORY/.github/workflows/release-attestation.yml"
          --signer-digest "$VERIFIED_COMMIT" --source-ref "$GITHUB_REF"
          --source-digest "$VERIFIED_COMMIT" --predicate-type https://slsa.dev/provenance/v1
          --cert-oidc-issuer https://token.actions.githubusercontent.com --deny-self-hosted-runners)
        if [[ "$*" != "${expected[*]}" || "$FIXTURE_CASE" == invalid-provenance ]]; then
            echo 'Fixture attestation verification refused.' >&2
            return 1
        fi
    elif [[ "$#" == 4 && "$1" == api && "$2" == repos/example/reference && "$3" == --jq && "$4" == .default_branch ]]; then
        printf 'main\n'
    else
        echo "Unexpected fixture API request: $*" >&2
        return 97
    fi
}
export -f gh

# Simulate tag resolution while keeping commit ancestry and archive operations real.
local_tag_sha="$tag_sha"
local_tag_commit="$release_commit"
git() {
    if [[ "$#" == 3 && "$1" == rev-parse && "$2" == --verify ]]; then
        case "$3" in
            "refs/tags/${tag}^{tag}")
                [[ -n "$local_tag_sha" ]] || return 1
                printf '%s\n' "$local_tag_sha"
                return
                ;;
            "refs/tags/${tag}^{commit}")
                printf '%s\n' "$local_tag_commit"
                return
                ;;
        esac
    fi
    command git "$@"
}
export tag local_tag_sha local_tag_commit
export -f git

case "$FIXTURE_CASE" in
    unprotected-tag) export GITHUB_REF_PROTECTED=false ;;
    branch-ref) export GITHUB_REF=refs/heads/main ;;
    non-release-tag) export GITHUB_REF=refs/tags/test ;;
    nested-tag) export GITHUB_REF=refs/tags/v1/test ;;
    local-tag-moved) local_tag_commit="$base_commit" ;;
    local-tag-object-changed) local_tag_sha='2222222222222222222222222222222222222222' ;;
    local-tag-lightweight) local_tag_sha='' ;;
    event-commit-mismatch) export GITHUB_SHA="$base_commit" ;;
    event-commit-short) export GITHUB_SHA="${release_commit:0:7}" ;;
    head-commit-mismatch) git checkout --quiet --detach "$base_commit" ;;
    remote-commit-mismatch)
        jq --arg sha "$base_commit" '.object.sha=$sha' "$FIXTURE_ROOT/tag.json" > "$FIXTURE_ROOT/changed.json"
        mv "$FIXTURE_ROOT/changed.json" "$FIXTURE_ROOT/tag.json"
        ;;
    outside-default-branch)
        git -C "$FIXTURE_ROOT/origin" update-ref refs/heads/main "$base_commit"
        git update-ref refs/remotes/origin/main "$base_commit"
        ;;
    malformed-ref-json) printf 'not json\n' > "$FIXTURE_ROOT/ref.json" ;;
    malformed-tag-json) printf 'not json\n' > "$FIXTURE_ROOT/tag.json" ;;
esac

bash --noprofile --norc "$FIXTURE_ROOT/verify.sh"
export VERIFIED_COMMIT="$(sed -n 's/^commit=//p' "$GITHUB_OUTPUT")"
if [[ "$FIXTURE_CASE" == moved-after-verification ]]; then
    local_tag_commit="$base_commit"
    git checkout --quiet --detach "$base_commit"
elif [[ "$FIXTURE_CASE" == missing-verified-output ]]; then
    export VERIFIED_COMMIT=''
fi
printf '%s\n' "$local_tag_commit" > "$FIXTURE_ROOT/tag-after.txt"
export GITHUB_OUTPUT="$FIXTURE_ROOT/bundle.outputs"
bash --noprofile --norc "$FIXTURE_ROOT/bundle.sh"
archive="$(sed -n 's/^path=//p' "$GITHUB_OUTPUT")"
gzip -dc "$archive" | git get-tar-commit-id > "$FIXTURE_ROOT/archived-commit.txt"
tar -xOf "$archive" reference-v1.2.3/payload.txt > "$FIXTURE_ROOT/bundled-payload.txt"
export ARCHIVE="$archive" ATTESTATION_BUNDLE="$FIXTURE_ROOT/synthetic-attestation.jsonl"
if [[ "$FIXTURE_CASE" != missing-attestation-bundle ]]; then printf '{}\n' > "$ATTESTATION_BUNDLE"; fi
bash --noprofile --norc "$FIXTURE_ROOT/provenance.sh"
touch "$FIXTURE_ROOT/provenance-accepted"
'@
            Set-Content (Join-Path $root 'fixture.sh') -Value ($fixture -replace "`r`n", "`n") -Encoding utf8NoBOM
            $start = [System.Diagnostics.ProcessStartInfo]::new('bash')
            $start.ArgumentList.Add('--noprofile')
            $start.ArgumentList.Add('--norc')
            $start.ArgumentList.Add('fixture.sh')
            $start.WorkingDirectory = $root
            $start.Environment['FIXTURE_CASE'] = $Case
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            $process = [System.Diagnostics.Process]::Start($start)
            try {
                $stdout = $process.StandardOutput.ReadToEndAsync()
                $stderr = $process.StandardError.ReadToEndAsync()
                $process.WaitForExit()
                [pscustomobject]@{
                    ExitCode = $process.ExitCode
                    Output = $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()
                    Root = $root
                }
            }
            finally { $process.Dispose() }
        }
    }

    It 'archives the exact verified commit after checking default-branch ancestry' {
        $result = Invoke-ReleaseProducerFixture
        $result.ExitCode | Should -Be 0 -Because $result.Output
        $commit = Get-Content (Join-Path $result.Root 'expected-commit.txt')
        Get-Content (Join-Path $result.Root 'verify.outputs') | Should -Be "commit=$commit"
        Get-Content (Join-Path $result.Root 'archived-commit.txt') | Should -Be $commit
        Get-Content (Join-Path $result.Root 'bundled-payload.txt') | Should -Be 'reviewed release'
        $calls = @(Get-Content (Join-Path $result.Root 'api.calls'))
        $calls.Count | Should -Be 4
        Test-Path (Join-Path $result.Root 'provenance-accepted') | Should -BeTrue
        @($calls | Where-Object { $_ -match '/git/tags/' }).Count | Should -Be 1
    }

    It 'rejects invalid GitHub ref metadata: <Name>' -ForEach @(
        @{ Name = 'different exact tag'; Ref = @{ ref = 'refs/tags/v1.2.30' } }
        @{ Name = 'branch ref'; Ref = @{ ref = 'refs/heads/v1.2.3' } }
        @{ Name = 'missing ref'; Ref = @{ ref = $null } }
        @{ Name = 'lightweight tag'; Ref = @{ object = @{ type = 'commit' } } }
        @{ Name = 'missing type'; Ref = @{ object = @{ type = $null } } }
        @{ Name = 'short object SHA'; Ref = @{ object = @{ sha = 'abcdef0' } } }
        @{ Name = 'nonhex object SHA'; Ref = @{ object = @{ sha = ('g' * 40) } } }
        @{ Name = 'numeric object SHA'; Ref = @{ object = @{ sha = 1 } } }
        @{ Name = 'missing object SHA'; Ref = @{ object = @{ sha = $null } } }
        @{ Name = 'newline object SHA'; Ref = @{ object = @{ sha = (('a' * 40) + "`n") } } }
    ) {
        $result = Invoke-ReleaseProducerFixture -Ref $Ref
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'not the exact annotated tag ref'
        Test-Path (Join-Path $result.Root 'verify.outputs') | Should -BeFalse
        @(Get-Content (Join-Path $result.Root 'api.calls')).Count | Should -Be 1
    }

    It 'rejects invalid GitHub annotated-tag metadata: <Name>' -ForEach @(
        @{ Name = 'different tag object'; Tag = @{ sha = ('a' * 40) } }
        @{ Name = 'different internal tag name'; Tag = @{ tag = 'v9.9.9' } }
        @{ Name = 'missing internal tag name'; Tag = @{ tag = $null } }
        @{ Name = 'nested tag'; Tag = @{ object = @{ type = 'tag' } } }
        @{ Name = 'tree target'; Tag = @{ object = @{ type = 'tree' } } }
        @{ Name = 'missing target type'; Tag = @{ object = @{ type = $null } } }
        @{ Name = 'short commit SHA'; Tag = @{ object = @{ sha = 'abcdef0' } } }
        @{ Name = 'nonhex commit SHA'; Tag = @{ object = @{ sha = ('g' * 40) } } }
        @{ Name = 'uppercase commit SHA'; Tag = @{ object = @{ sha = ('A' * 40) } } }
        @{ Name = 'numeric commit SHA'; Tag = @{ object = @{ sha = 1 } } }
        @{ Name = 'missing commit SHA'; Tag = @{ object = @{ sha = $null } } }
        @{ Name = 'newline commit SHA'; Tag = @{ object = @{ sha = (('a' * 40) + "`n") } } }
    ) {
        $result = Invoke-ReleaseProducerFixture -Tag $Tag
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'not a verified annotated tag for an exact commit'
        Test-Path (Join-Path $result.Root 'verify.outputs') | Should -BeFalse
        @(Get-Content (Join-Path $result.Root 'api.calls')).Count | Should -Be 2
    }

    It 'rejects mismatched local, event or remote identities: <_>' -ForEach @(
        'local-tag-moved', 'local-tag-object-changed', 'event-commit-mismatch',
        'event-commit-short', 'head-commit-mismatch', 'remote-commit-mismatch'
    ) {
        $result = Invoke-ReleaseProducerFixture -Case $_
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'does not match the checked-out tag and event commit'
        Test-Path (Join-Path $result.Root 'verify.outputs') | Should -BeFalse
    }

    It 'fails closed before publishing a commit output: <_>' -ForEach @(
        'unprotected-tag', 'branch-ref', 'non-release-tag', 'nested-tag', 'local-tag-lightweight', 'malformed-ref-json', 'malformed-tag-json'
    ) {
        $result = Invoke-ReleaseProducerFixture -Case $_
        $result.ExitCode | Should -Not -Be 0
        Test-Path (Join-Path $result.Root 'verify.outputs') | Should -BeFalse
        Test-Path (Join-Path $result.Root 'bundle.outputs') | Should -BeFalse
    }

    It 'rejects a verified matching commit outside the default branch' {
        $result = Invoke-ReleaseProducerFixture -Case 'outside-default-branch'
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match "does not point to a commit on 'main'"
        Test-Path (Join-Path $result.Root 'verify.outputs') | Should -BeFalse
    }

    It 'keeps the archive bound to the verified commit when the tag and HEAD move afterward' {
        $result = Invoke-ReleaseProducerFixture -Case 'moved-after-verification'
        $result.ExitCode | Should -Be 0 -Because $result.Output
        $commit = Get-Content (Join-Path $result.Root 'expected-commit.txt')
        Get-Content (Join-Path $result.Root 'tag-after.txt') | Should -Not -Be $commit
        Get-Content (Join-Path $result.Root 'archived-commit.txt') | Should -Be $commit
        Get-Content (Join-Path $result.Root 'bundled-payload.txt') | Should -Be 'reviewed release'
    }

    It 'requires the attestation bundle from the current run before verification' {
        $result = Invoke-ReleaseProducerFixture -Case 'missing-attestation-bundle'
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'generated attestation bundle are required'
        @(Get-Content (Join-Path $result.Root 'api.calls')).Count | Should -Be 3
        Test-Path (Join-Path $result.Root 'provenance-accepted') | Should -BeFalse
    }

    It 'fails the producer when artifact provenance verification fails' {
        $result = Invoke-ReleaseProducerFixture -Case 'invalid-provenance'
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'Fixture attestation verification refused'
        Test-Path (Join-Path $result.Root 'provenance-accepted') | Should -BeFalse
    }

    It 'does not build an archive without the verified commit output' {
        $result = Invoke-ReleaseProducerFixture -Case 'missing-verified-output'
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'requires the verified commit output'
        Test-Path (Join-Path $result.Root 'bundle.outputs') | Should -BeFalse
        @(Get-ChildItem $result.Root -Filter '*.tar.gz').Count | Should -Be 0
    }
}
