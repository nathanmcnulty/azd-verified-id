BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/VerifiedId.psm1') -Force -DisableNameChecking
    $modules = (Get-Module VerifiedId).NestedModules
    $scriptRoot = Join-Path $PSScriptRoot '../scripts'
    function Invoke-FixtureHook {
        param($Name, [hashtable]$Parameters = @{})
        # Keep the same instrumented modules when executing each real hook.
        function Import-Module {}
        function az { throw 'Unexpected unscoped az command' }
        function azd { throw 'Unexpected unscoped azd command' }
        & (Join-Path $scriptRoot "$Name.ps1") @Parameters
    }
}

Describe 'Selected Azure target and delegated discovery' {
    BeforeEach {
        $sub = '11111111-1111-1111-1111-111111111111'
        $tenant = '22222222-2222-2222-2222-222222222222'
        $operator = '33333333-3333-3333-3333-333333333333'
        $other = '44444444-4444-4444-4444-444444444444'
        $priorExit = $global:LASTEXITCODE
        $f = @{
            sub = $sub; ambient = $other
            account = @{ id = $sub; tenantId = $tenant; state = 'Enabled'; environmentName = 'AzureCloud'; name = 'Fixture' }
            arm = @{ subscriptionId = $sub; id = "/subscriptions/$sub"; tenantId = $tenant; state = 'Enabled' }
            claims = @{ tid = $tenant; oid = $operator; scp = 'User.Read' }
            org = $tenant; user = $operator
            values = @{
                AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant; AZURE_ENV_NAME = 'fixture'
                VERIFIED_ID_SKIP_TENANT_BOOTSTRAP = 'true'; VERIFIED_ID_CONFIGURATION_CONFIRMED = 'true'
                VERIFIED_ID_AUTHORITY_CREATE_PENDING = ''; VERIFIED_ID_AUTHORITY_ID = ''
                VERIFIED_ID_RESET_TENANT_ON_DOWN = 'false'; VERIFIED_ID_DOMAIN = ''
                AZD_VERIFIED_ID_CONFIRM_TENANT_RESET_DOMAIN = ''; AZD_VERIFIED_ID_CONFIRM_RESOURCE_DELETE_DOMAIN = ''
                VERIFIED_ID_TEMP_TENANT_ID = ''; VERIFIED_ID_TEMP_PERMISSION_GRANT_ID = ''; VERIFIED_ID_TEMP_SERVICE_PRINCIPAL_ID = ''; VERIFIED_ID_TEMP_APPLICATION_OBJECT_ID = ''
            }
            calls = [Collections.Generic.List[string]]::new()
            previous = @{}; writes = @{}; accountExit = 0; armExit = 0
        }
        foreach ($name in $f.values.Keys) {
            $f.previous[$name] = [Environment]::GetEnvironmentVariable($name)
            [Environment]::SetEnvironmentVariable($name, $f.values[$name])
        }
        foreach ($module in $modules) {
            & $module {
                param($fixture)
                $script:scopeFixture = $fixture
                function script:azd {
                    $global:LASTEXITCODE = 0
                    $f = $script:scopeFixture
                    switch ("$($args[0]) $($args[1])") {
                        'env get-values' {
                            $f.calls.Add('import')
                            foreach ($entry in $f.values.GetEnumerator()) { "$($entry.Key)=$($entry.Value)" }
                        }
                        'env set' {
                            $name = $args[2]
                            if (-not $f.previous.ContainsKey($name)) { $f.previous[$name] = [Environment]::GetEnvironmentVariable($name) }
                            $f.writes[$name] = $args[-1]
                        }
                        'auth token' {
                            $f.calls.Add('token')
                            $json = $f.claims | ConvertTo-Json -Compress
                            $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)).TrimEnd('=').Replace('+','-').Replace('/','_')
                            $f.token = "fixture.$encoded.fixture"
                            @{ token = $f.token } | ConvertTo-Json -Compress
                        }
                        default { throw 'Unexpected azd command' }
                    }
                }
                function script:az {
                    $global:LASTEXITCODE = 0
                    $f = $script:scopeFixture
                    $index = [array]::IndexOf($args, '--subscription')
                    if ($index -lt 0 -or $args[$index+1] -ne $f.sub) {
                        $f.calls.Add('unscoped')
                        if ($args[0] -eq 'account' -and $args[1] -eq 'show') {
                            $ambient = $f.account.Clone()
                            $ambient.id = $f.ambient
                            return ($ambient | ConvertTo-Json -Compress)
                        }
                        throw 'Unexpected CLI target'
                    }
                    switch ("$($args[0]) $($args[1])") {
                        'account show' {
                            $f.calls.Add('account')
                            $global:LASTEXITCODE = $f.accountExit
                            if ($f.ContainsKey('rawAccount')) { return $f.rawAccount }
                            return ($f.account | ConvertTo-Json -Compress)
                        }
                        'rest --method' {
                            $uri = $args[[array]::IndexOf($args, '--url')+1]
                            if ($uri -eq "https://management.azure.com/subscriptions/$($f.sub)?api-version=2022-12-01" -and $args[2] -eq 'get') {
                                $f.calls.Add('arm')
                                $global:LASTEXITCODE = $f.armExit
                                if ($f.ContainsKey('rawArm')) { return $f.rawArm }
                                return ($f.arm | ConvertTo-Json -Compress)
                            }
                            if ($uri -notlike "https://management.azure.com/subscriptions/$($f.sub)/resourceGroups/rg/*") { throw 'Unexpected ARM URL' }
                            $f.calls.Add("resource-$($args[2])")
                            if ($uri -like '*/listSecrets?*') { return '{"properties":{"apiKey":"fixture"}}' }
                            if ($args[2] -eq 'get') { return '{"properties":{"status":"Ready"}}' }
                        }
                        'keyvault show' { $f.calls.Add('vault'); $global:LASTEXITCODE = 1 }
                        'resource show' { $f.calls.Add('site'); $global:LASTEXITCODE = 1 }
                        default { throw 'Unexpected az command' }
                    }
                }
                function script:Invoke-RestMethod {
                    param($Uri, $Method, $Headers)
                    $f = $script:scopeFixture
                    if ($Method -ne 'GET') { $f.calls.Add("http-$Method"); return }
                    if ($Headers.Authorization -cne "Bearer $($f.token)") { throw 'Unexpected delegated identity' }
                    switch ($Uri) {
                        'https://graph.microsoft.com/v1.0/organization?$select=id,displayName,verifiedDomains' {
                            $f.calls.Add('org')
                            return [pscustomobject]@{ value = @([pscustomobject]@{
                                id = $f.org; displayName = 'Fixture'
                                verifiedDomains = @(@{ name = 'example.test'; isDefault = $true; isInitial = $false })
                            }) }
                        }
                        'https://graph.microsoft.com/v1.0/me?$select=id' {
                            $f.calls.Add('me')
                            return [pscustomobject]@{ id = $f.user }
                        }
                        default { throw 'Unexpected HTTP request' }
                    }
                }
            } $f
        }
    }
    AfterEach {
        foreach ($module in $modules) {
            & $module {
                Remove-Item Function:script:az, Function:script:azd, Function:script:Invoke-RestMethod
                Remove-Variable scopeFixture -Scope Script
            }
        }
        foreach ($entry in $f.previous.GetEnumerator()) { [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value) }
        $global:LASTEXITCODE = $priorExit
    }

    Context 'Exported tenant initializer' {
        BeforeEach {
            $target = @{
                TenantId = $tenant; SubscriptionId = $sub; ResourceGroupName = 'rg'
                VaultName = 'vault'; Hostname = 'did.example.test'; DisplayName = 'Fixture'; AccessToken = 'fixture'
            }
            Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin {
                $f.calls.Add("$Method $Path")
                if ($Method -eq 'GET' -and $Path -eq '/v1.0/verifiableCredentials/authorities') {
                    return [pscustomobject]@{ value = @() }
                }
                if ($Method -eq 'POST' -and $Path -eq '/v1.0/verifiableCredentials/onboard') {
                    throw 'Fixture reached onboarding'
                }
                throw 'Unexpected Admin API request'
            }
        }
        It 'refuses mismatched <field> before any CLI or API call' -ForEach @(
            @{ field = 'SubscriptionId' }, @{ field = 'TenantId' }
        ) {
            $target[$field] = $other
            $failure = { Initialize-VidTenant @target } | Should -Throw -PassThru
            ($f.calls -join ',') | Should -Be ''
            Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -Exactly -Times 0
            $f.writes.Count | Should -Be 0
            $failure.Exception.Message | Should -BeLike '*operation target differs*'
        }
        It 'gives pending intent precedence over a mismatched target' {
            $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'did:web:did.example.test'
            $target.TenantId = $other
            { Initialize-VidTenant @target } | Should -Throw '*Reconcile the pending authority create*'
            $f.calls.Count | Should -Be 0
            $f.writes.Count | Should -Be 0
            $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Be 'did:web:did.example.test'
        }
        It 'rejects a disabled ARM subscription before inventory even when both IDs match' {
            $f.arm.state = 'Disabled'
            { Initialize-VidTenant @target } | Should -Throw '*ARM subscription state must be Enabled*'
            ($f.calls -join ',') | Should -Be 'account,arm'
            $f.writes.Count | Should -Be 0
        }
        It 'verifies a matching target before one inventory read and one onboarding request' {
            { Initialize-VidTenant @target } | Should -Throw '*Fixture reached onboarding*'
            ($f.calls -join ',') | Should -Be 'account,arm,GET /v1.0/verifiableCredentials/authorities,POST /v1.0/verifiableCredentials/onboard'
            $f.writes.Count | Should -Be 0
        }
    }

    It 'uses selected A with ambient <ambient> and delegated read access only' -ForEach @(
        @{ ambient = 'A' }, @{ ambient = 'B' }
    ) {
        if ($ambient -eq 'A') { $f.ambient = $sub }
        Invoke-FixtureHook initialize-environment
        ($f.calls -join ',') | Should -Be 'import,account,arm,token,org,me,vault,site'
        $f.writes.VERIFIED_ID_DEPLOYER_OBJECT_ID | Should -Be $operator
        $f.writes.VERIFIED_ID_DOMAIN | Should -Be 'did.example.test'
        $f.writes.ContainsKey('AZURE_SUBSCRIPTION_ID') | Should -BeFalse
    }
    It 'rechecks the scoped ARM target at infrastructure-only preflight' {
        Invoke-FixtureHook preprovision
        ($f.calls -join ',') | Should -Be 'import,account,arm,token,org,me,vault,site,account,arm'
    }
    It 'stops <case> before Graph, resource reads or defaults' -ForEach @(
        @{ case = 'missing selected subscription'; message = '*AZURE_SUBSCRIPTION_ID*' }
        @{ case = 'missing expected tenant'; message = '*AZURE_TENANT_ID*' }
        @{ case = 'invalid selector'; message = '*approved IDs*' }
        @{ case = 'wrong subscription'; message = '*AzureCloud tenant*' }
        @{ case = 'wrong tenant'; message = '*AzureCloud tenant*' }
        @{ case = 'other cloud'; message = '*AzureCloud tenant*' }
        @{ case = 'Disabled with full metadata'; message = '*CLI subscription state must be Enabled*' }
        @{ case = 'missing state'; message = '*invalid subscription metadata*' }
        @{ case = 'missing cloud'; message = '*invalid subscription metadata*' }
        @{ case = 'array tenant'; message = '*invalid subscription metadata*' }
        @{ case = 'malformed'; message = '*Cannot verify*' }
        @{ case = 'singleton array'; message = '*Cannot verify*' }
        @{ case = 'nonzero exit'; message = '*Cannot verify*' }
        @{ case = 'ARM disabled'; message = '*ARM subscription state must be Enabled*' }
        @{ case = 'ARM wrong subscription'; message = '*ARM did not confirm*' }
        @{ case = 'ARM wrong tenant'; message = '*ARM did not confirm*' }
        @{ case = 'ARM missing tenant'; message = '*invalid subscription metadata*' }
        @{ case = 'ARM nonzero exit'; message = '*Cannot verify*' }
        @{ case = 'ARM malformed'; message = '*Cannot verify*' }
    ) {
        switch ($case) {
            'missing selected subscription' { $f.values.Remove('AZURE_SUBSCRIPTION_ID') }
            'missing expected tenant' { $f.values.Remove('AZURE_TENANT_ID') }
            'invalid selector' { $f.values.AZURE_SUBSCRIPTION_ID = 'default' }
            'wrong subscription' { $f.account.id = $other }
            'wrong tenant' { $f.account.tenantId = $other }
            'other cloud' { $f.account.environmentName = 'AzureUSGovernment' }
            'Disabled with full metadata' { $f.account.state = 'Disabled' }
            'missing state' { $f.account.Remove('state') }
            'missing cloud' { $f.account.Remove('environmentName') }
            'array tenant' { $f.account.tenantId = @($tenant) }
            'malformed' { $f.rawAccount = 'DO-NOT-REPORT' }
            'singleton array' { $f.rawAccount = ConvertTo-Json -InputObject @($f.account) -Compress }
            'nonzero exit' { $f.accountExit = 1 }
            'ARM disabled' { $f.arm.state = 'Disabled' }
            'ARM wrong subscription' { $f.arm.subscriptionId = $other }
            'ARM wrong tenant' { $f.arm.tenantId = $other }
            'ARM missing tenant' { $f.arm.Remove('tenantId') }
            'ARM nonzero exit' { $f.armExit = 1 }
            'ARM malformed' { $f.rawArm = '{"state":"Enabled","state":"Disabled"}' }
        }
        $failure = { Invoke-FixtureHook initialize-environment } | Should -Throw $message -PassThru
        $failure.Exception.Message | Should -Not -Match 'DO-NOT-REPORT|property .*cannot be found'
        ($f.calls -join ',') | Should -Match '^import(,account(,arm)?)?$'
        $f.writes.Count | Should -Be 0
    }
    It 'rejects <case> before writing defaults' -ForEach @(
        @{ case = 'foreign delegated identity' }, @{ case = 'app only' },
        @{ case = 'wrong organization' }, @{ case = 'wrong user' }
    ) {
        switch ($case) {
            'foreign delegated identity' { $f.claims.tid = $other }
            'app only' { $f.claims.Remove('scp'); $f.claims.roles = @('User.Read.All') }
            'wrong organization' { $f.org = $other }
            'wrong user' { $f.user = $other }
        }
        { Invoke-FixtureHook postprovision } | Should -Throw '*Graph*'
        ($f.calls -join ',') | Should -Match '^import,account,arm,token(,org(,me)?)?$'
        $f.writes.Count | Should -Be 0
    }
    It 'checks each Key Vault and site mutation against fresh ARM state' {
        $site = @{ SubscriptionId = $sub; ResourceGroupName = 'rg'; StaticWebAppName = 'site' }
        Add-VidKeyVaultAccessPolicy -SubscriptionId $sub -TenantId $tenant -ResourceGroupName rg -VaultName vault -ObjectId $operator -KeyPermissions get
        Get-VidStaticWebAppDeploymentToken @site | Should -Be 'fixture'
        Request-VidStaticWebAppCustomDomain @site -Hostname 'did.example.test' | Out-Null
        Invoke-VidStaticWebAppCustomDomainValidation @site -Hostname 'did.example.test'
        ($f.calls -join ',') | Should -Be 'account,arm,resource-put,account,arm,resource-post,account,arm,resource-put,account,arm,resource-get,account,arm,resource-post'

        $f.calls.Clear()
        $f.arm.state = 'Disabled'
        { Get-VidStaticWebAppDeploymentToken @site } | Should -Throw '*ARM subscription state*'
        { Request-VidStaticWebAppCustomDomain @site -Hostname 'did.example.test' } | Should -Throw '*ARM subscription state*'
        { Invoke-VidStaticWebAppCustomDomainValidation @site -Hostname 'did.example.test' } | Should -Throw '*ARM subscription state*'
        { Add-VidKeyVaultAccessPolicy -SubscriptionId $sub -TenantId $tenant -ResourceGroupName rg -VaultName vault -ObjectId $operator -KeyPermissions get } |
            Should -Throw '*ARM subscription state*'
        ($f.calls -join ',') | Should -Be 'account,arm,account,arm,account,arm,account,arm'
    }
    It 'rejects an operation targeting a different subscription or tenant before CLI access' {
        { Get-VidStaticWebAppDeploymentToken -SubscriptionId $other -ResourceGroupName rg -StaticWebAppName site } |
            Should -Throw '*operation target*'
        { Add-VidKeyVaultAccessPolicy -SubscriptionId $sub -TenantId $other -ResourceGroupName rg -VaultName vault -ObjectId $operator -KeyPermissions get } |
            Should -Throw '*operation target*'
        $f.calls.Count | Should -Be 0
    }
    It 'does not reuse a successful check after ARM state changes' {
        Invoke-VidAdminRequest -Method POST -Path '/v1.0/verifiableCredentials/onboard' -AccessToken fixture
        $f.arm.tenantId = $other
        { Invoke-VidAdminRequest -Method POST -Path '/v1.0/verifiableCredentials/onboard' -AccessToken fixture } |
            Should -Throw '*ARM did not confirm*'
        { Invoke-VidGraphRequest -Method DELETE -Path '/applications/fixture' -AccessToken fixture } |
            Should -Throw '*ARM did not confirm*'
        ($f.calls -join ',') | Should -Be 'account,arm,http-POST,account,arm,account,arm'
    }
    It 'checks the target before publishing content without running the client on a mismatch' {
        Mock Get-VidStaticSitesClient -ModuleName StaticWebApp { throw 'Unexpected client acquisition' }
        { Publish-VidStaticWebAppContent -SubscriptionId $other -ContentRoot fixture -DeploymentToken fixture } |
            Should -Throw '*operation target*'
        Should -Invoke Get-VidStaticSitesClient -ModuleName StaticWebApp -Times 0 -Exactly
    }
    It 'keeps orphan recovery separate and preserves pending intent' {
        $f.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'did:web:did.example.test'
        Invoke-FixtureHook Remove-OrphanedAdminApplication @{ ExpectedTenantId = $tenant; Confirm = $false }
        ($f.calls -join ',') | Should -Be 'import,account,arm'
        $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Be 'did:web:did.example.test'
        $f.writes.Count | Should -Be 0
        $f.calls.Clear()
        $f.arm.state = 'Disabled'
        { Invoke-FixtureHook Remove-OrphanedAdminApplication @{ ExpectedTenantId = $tenant; Confirm = $false } } |
            Should -Throw '*ARM subscription state*'
        ($f.calls -join ',') | Should -Be 'import,account,arm'
        $f.writes.Count | Should -Be 0
    }
    It 'limits separately confirmed orphan recovery to recorded objects in the expected tenant' {
        $f.values.VERIFIED_ID_TEMP_TENANT_ID = $other
        $f.values.VERIFIED_ID_TEMP_APPLICATION_OBJECT_ID = $operator
        $f.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'did:web:did.example.test'
        Mock Remove-VidTemporaryAdminApplication -ModuleName GraphBootstrap {}
        { Invoke-FixtureHook Remove-OrphanedAdminApplication @{ ExpectedTenantId = $tenant; Confirm = $false } } |
            Should -Throw '*recorded temporary object tenant*'
        Should -Invoke Remove-VidTemporaryAdminApplication -ModuleName GraphBootstrap -Exactly -Times 0
        $f.values.VERIFIED_ID_TEMP_TENANT_ID = $tenant
        Invoke-FixtureHook Remove-OrphanedAdminApplication @{ ExpectedTenantId = $tenant; Confirm = $false }
        Should -Invoke Remove-VidTemporaryAdminApplication -ModuleName GraphBootstrap -Exactly -Times 1 -ParameterFilter {
            $TenantId.Guid -eq $tenant -and $TemporaryApplication.ApplicationObjectId -eq $operator -and
                -not $TemporaryApplication.ServicePrincipalId -and -not $TemporaryApplication.PermissionGrantId
        }
        $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Be 'did:web:did.example.test'
        $f.writes.Count | Should -Be 0
    }
    It 'does not permit production tenant opt-out' {
        { Invoke-VidTenantOptOut -AccessToken fixture } | Should -Throw '*opt-out is disabled*'
        $f.calls.Count | Should -Be 0
    }
    It 'denies teardown after local import only for <case>' -ForEach @(
        @{ case = 'legacy reset with unrelated authority'; message = '*retired*' }
        @{ case = 'invalid legacy flag'; message = '*Invalid VERIFIED_ID_RESET*' }
        @{ case = 'recorded authority'; message = '*authority is recorded*' }
        @{ case = 'stale ID'; message = '*authority is recorded*' }
        @{ case = 'no ID'; message = '*Cannot prove authority absence*' }
        @{ case = 'infrastructure only'; message = '*exclusive resource ownership*' }
        @{ case = 'pending plus reset'; message = '*pending authority create*' }
    ) {
        $f.values.AZD_VERIFIED_ID_CONFIRM_TENANT_RESET_DOMAIN = 'did.example.test'
        $f.values.AZD_VERIFIED_ID_CONFIRM_RESOURCE_DELETE_DOMAIN = 'did.example.test'
        $f.values.VERIFIED_ID_DOMAIN = 'did.example.test'
        $f.values.VERIFIED_ID_SKIP_TENANT_BOOTSTRAP = 'false'
        switch ($case) {
            'legacy reset with unrelated authority' {
                $f.values.VERIFIED_ID_RESET_TENANT_ON_DOWN = 'true'
                $f.values.VERIFIED_ID_AUTHORITY_ID = 'recorded'
            }
            'invalid legacy flag' { $f.values.VERIFIED_ID_RESET_TENANT_ON_DOWN = 'unexpected' }
            'recorded authority' { $f.values.VERIFIED_ID_AUTHORITY_ID = 'recorded' }
            'stale ID' { $f.values.VERIFIED_ID_AUTHORITY_ID = 'stale' }
            'infrastructure only' { $f.values.VERIFIED_ID_SKIP_TENANT_BOOTSTRAP = 'true' }
            'pending plus reset' {
                $f.values.VERIFIED_ID_RESET_TENANT_ON_DOWN = 'true'
                $f.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'did:web:did.example.test'
            }
        }
        { Invoke-FixtureHook predown } | Should -Throw $message
        ($f.calls -join ',') | Should -Be 'import'
        $f.writes.Count | Should -Be 0
        $env:VERIFIED_ID_AUTHORITY_ID | Should -Be $f.values.VERIFIED_ID_AUTHORITY_ID
        $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Be $f.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING
    }
}
