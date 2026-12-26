BeforeAll {
    $module = Import-Module "$PSScriptRoot/../scripts/modules/VidCleanup.psm1" -Force -PassThru
    $environmentModule = & $module { Get-Module AzdEnvironment }
    $status = & $module { $script:statusModule }

    function New-ReadToken($Audience, $Operator, $Permission) {
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $json = @{
            tid=$tenant; oid=$Operator; aud=$Audience; scp=$Permission
            iss="https://sts.windows.net/$tenant/"; exp=$now+900; nbf=$now-5
        } | ConvertTo-Json -Compress
        $body = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)).TrimEnd('=').Replace('+','-').Replace('/','_')
        return ConvertTo-SecureString "synthetic.$body.fixture" -AsPlainText -Force
    }

    function Use-SwitchingAzd([int]$SwitchAfter, [string]$Fault = '') {
        $f.active = 'test'
        $f.alternate = @{AZURE_ENV_NAME='alternate'}
        $f.switchAfter = $SwitchAfter
        $f.stageFault = $Fault
        $f.routes = [Collections.Generic.List[string]]::new()
        $f.writes = [Collections.Generic.List[string]]::new()
        & $environmentModule {
            function script:azd {
                $f = $script:fixture
                $global:LASTEXITCODE = 0
                $selector = [array]::IndexOf($args,'--environment')
                $target = if ($selector -lt 0) { $f.active } else { $args[$selector+1] }
                $map = if ($target -ceq 'test') { $f.values } else { $f.alternate }
                $route = if ($selector -lt 0) { 'default' } else { $target }
                $f.routes.Add("$($args[1]) $route")
                if ($args[0] -cne 'env') { throw 'Unexpected azd operation.' }
                if ($args[1] -ceq 'get-values') {
                    if ($f.stageFault -eq 'final read failed' -and $f.writes.Count -eq 4) {
                        $global:LASTEXITCODE = 1
                        return
                    }
                    if ($selector -ge 0 -and $f.writes.Count -eq 0) {
                        switch ($f.stageFault) {
                            'missing selection' { $global:LASTEXITCODE = 1; return }
                            'case mismatch' { $map.AZURE_ENV_NAME = 'Test' }
                            'missing name' { $map.Remove('AZURE_ENV_NAME') }
                            'pending' { $map.VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'pending' }
                        }
                    }
                    foreach ($key in $map.Keys) { "$key=$($map[$key])" }
                    if ($f.switchAfter -eq 0) { $f.active = 'alternate' }
                    return
                }
                if ($args[1] -cne 'set') { throw 'Unexpected environment operation.' }
                $f.writes.Add($args[2])
                if ($f.writes.Count -eq $f.switchAfter) { $f.active = 'alternate' }
                if ($f.stageFault -eq 'write failure' -and $f.writes.Count -eq 2) { $global:LASTEXITCODE = 1; return }
                if ($f.stageFault -eq 'lost empty stamp' -and $f.writes.Count -eq 3) { return }
                $map[$args[2]] = $args[-1]
                if ($f.stageFault -eq 'write persisted then failed' -and $f.writes.Count -eq 4) {
                    $global:LASTEXITCODE = 1
                    return
                }
                if ($f.writes.Count -eq 4) {
                    switch ($f.stageFault) {
                        'changed intent' { [IO.File]::AppendAllText("$($f.path)/intent.json", " ") }
                        'existing staging file' { [IO.File]::WriteAllText("$($f.path)/staging.json", 'existing') }
                    }
                }
                if ($f.writes.Count -eq 2) {
                    switch ($f.stageFault) {
                        'pending during staging' { $map.VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'pending' }
                        'scope drift' { $map.VERIFIED_ID_DOMAIN = 'changed.example.test' }
                        'marker drift' { $map.VERIFIED_ID_ENVIRONMENT_INSTANCE = 'changed' }
                        'unexpected generation' { $map.VERIFIED_ID_PROVISIONING_GENERATION = 'foreign' }
                    }
                }
                if ($f.stageFault -eq 'wrong last value' -and $f.writes.Count -eq 4) { $map[$args[2]] = 'wrong' }
            }
        }
    }

    function Invoke-FixturePreprovision {
        function Import-Module {}
        function Import-VidAzdEnvironment {
            param([switch]$PassThruProvenance)
            & $environmentModule { param($pass) Import-VidAzdEnvironment -PassThruProvenance:$pass } $PassThruProvenance
        }
        function Assert-VidNoPendingAuthorityCreate {}
        function Initialize-VidEnvironmentDefaults {}
        function Get-VidVerifiedSubscription { [pscustomobject]@{ id=$sub; tenantId=$tenant; name='fixture' } }
        function azd { throw 'Unexpected script-scope CLI call' }
        function Normalize-VidHostname { param($Value) $Value }
        function Set-VidEnvironmentValue {}
        function ConvertTo-VidBoolean { param($Value) $Value -eq 'true' }
        function Write-VidStep {}
        function Write-VidInfo {}
        function Write-VidSuccess {}
        function Get-VidEnvironmentValue {
            param($Name,$Default,[switch]$Required)
            switch ($Name) {
                VERIFIED_ID_DOMAIN { 'did.example.test' }
                VERIFIED_ID_KEY_VAULT_SKU { 'standard' }
                VERIFIED_ID_EMPLOYEE_CARD_BACKGROUND_COLOR { '#000000' }
                VERIFIED_ID_EMPLOYEE_CARD_TEXT_COLOR { '#FFFFFF' }
                VERIFIED_ID_SKIP_TENANT_BOOTSTRAP { 'true' }
                default { 'false' }
            }
        }
        & "$PSScriptRoot/../scripts/preprovision.ps1"
    }

    function Start-Fixture {
        $f.window | ConvertTo-Json -Depth 8 | Set-Content $f.windowPath
        $f.intent = Save-VidProvisioningEvidence -Phase Before -ArmAccessToken $arm -WindowPath $f.windowPath
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = ([string]('site' -in $f.reused)).ToLowerInvariant()
        $f.values.VERIFIED_ID_KEY_VAULT_EXISTS = ([string]('vault' -in $f.reused)).ToLowerInvariant()
    }

    function Set-FixtureOutputs {
        Register-VidProvisioningAttempt
        $f.provisioned = $true
        $f.createdAt = [DateTimeOffset]::UtcNow.UtcDateTime.ToString('o')
        $f.values.AZURE_RESOURCE_GROUP = 'rg'
        $f.values.VERIFIED_ID_STATIC_WEB_APP_ID = $site
        $f.values.VERIFIED_ID_KEY_VAULT_ID = $vault
        $f.values.VERIFIED_ID_STATIC_WEB_APP_HOSTNAME = 'sample.azurestaticapps.net'
        $f.values.VERIFIED_ID_DID = 'did:web:did.example.test'
        $f.values.VERIFIED_ID_ORIGIN = 'https://did.example.test/'
        $f.values.VERIFIED_ID_PROVISIONING_STATUS = 'InfrastructureOnly'
        foreach ($name in 'EMPLOYEE','MY_ACCOUNT','DOMAIN_VALIDATION','TENANT') {
            $f.values["VERIFIED_ID_$($name)_STATUS"] = 'NotReconciled'
        }
    }

    function Complete-Fixture {
        Start-Fixture
        Set-FixtureOutputs
        $f.receipt = Save-VidProvisioningEvidence -Phase After -ArmAccessToken $arm
        $f.custody = $f.window.Clone()
        $f.custody.start = $f.receipt.completed
        $f.custody.siteHost = $f.receipt.siteHost
        $f.custody.instance = $f.intent.instance
        $f.custody.generation = $f.intent.generation
        foreach ($key in 'exclusiveEndpointCustody','noExternalRoutes','noExternalConsumers','noSharedDependencies','noVaultConsumers') {
            $f.custody[$key] = $true
        }
        $f.calls.Clear()
    }

    function Read-Plan {
        $f.custody | ConvertTo-Json -Depth 8 | Set-Content $f.custodyPath
        Get-VidCleanupPlan -ArmAccessToken $arm -AdminAccessToken $admin -CustodyPath $f.custodyPath
    }
}

Describe 'Prospective infrastructure-only ownership and read-only planning' {
    BeforeEach {
        $tenant = '11111111-1111-1111-1111-111111111111'
        $sub = '22222222-2222-2222-2222-222222222222'
        $operator = '33333333-3333-3333-3333-333333333333'
        $group = "/subscriptions/$sub/resourceGroups/rg"
        $site = "$group/providers/Microsoft.Web/staticSites/site"
        $vault = "$group/providers/Microsoft.KeyVault/vaults/vault"
        $other = "$group/providers/Microsoft.Network/dnsZones/example.test"
        $arm = New-ReadToken 'https://management.azure.com/' $operator 'user_impersonation'
        $admin = New-ReadToken '6a8b4b39-c021-437c-b060-5a14a3fd65f3' $operator 'full_access'
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $scope = @{tenant=$tenant; subscription=$sub; operator=$operator; environment='test'; group=$group; vault=$vault; site=$site; domain='did.example.test'}
        $f = @{
            path = "$TestDrive/$([guid]::NewGuid())"; windowPath = "$TestDrive/window.json"; custodyPath = "$TestDrive/custody.json"
            window = @{scope=$scope; start=$now-60; end=$now+600; windowId=[guid]::NewGuid().ToString(); exclusive=$true}
            calls = [Collections.Generic.List[string]]::new()
            createdAt=$null; breakAt=''; denyAdmin=$false
            reused = @('group'); statusCode = 'Created'; provisioned = $false; correlation = [guid]::NewGuid().ToString()
            values = @{
                AZURE_TENANT_ID=$tenant; AZURE_SUBSCRIPTION_ID=$sub; AZURE_RESOURCE_GROUP_NAME='rg'; AZURE_ENV_NAME='test'
                VERIFIED_ID_DEPLOYER_OBJECT_ID=$operator; VERIFIED_ID_DOMAIN='did.example.test'
                VERIFIED_ID_STATIC_WEB_APP_NAME='site'; VERIFIED_ID_KEY_VAULT_NAME='vault'; VERIFIED_ID_SKIP_TENANT_BOOTSTRAP='true'
            }
            subscription = @{subscriptionId=$sub;tenantId=$tenant;state='Enabled'}
            authorities = @{value=@()}
            unrelated = $other
        }
        $prior = @{}
        $priorExit = $global:LASTEXITCODE
        foreach ($envKey in [Environment]::GetEnvironmentVariables().Keys) {
            if ($envKey -match '^(VERIFIED_ID_|AZURE_)') { $prior[$envKey] = [Environment]::GetEnvironmentVariable($envKey) }
        }
        & $environmentModule {
            param($fixture)
            $script:fixture = $fixture
            function script:azd {
                $f = $script:fixture
                $global:LASTEXITCODE = 0
                $f.calls.Add("azd $($args[0]) $($args[1])")
                if ("$($args[0]) $($args[1])" -eq 'env get-values') {
                    foreach ($key in $f.values.Keys) { "$key=$($f.values[$key])" }
                } elseif ($args[1] -eq 'set') {
                    $f.values[$args[2]] = $args[-1]
                } else { throw 'Unexpected environment call.' }
            }
            function script:az {
                $f = $script:fixture
                $scope = $f.window.scope
                $global:LASTEXITCODE = 0
                if ($args[[array]::IndexOf($args,'--subscription')+1] -ne $scope.subscription) { throw 'Wrong subscription.' }
                if ($args[0] -eq 'account' -and $args[1] -eq 'show') {
                    $f.calls.Add('account')
                    return (@{id=$scope.subscription;tenantId=$scope.tenant;state='Enabled';environmentName='AzureCloud'} | ConvertTo-Json)
                }
                if ($args[0] -ne 'rest' -or $args[2] -ne 'get' -or
                    $args[[array]::IndexOf($args,'--url')+1] -ne "https://management.azure.com/subscriptions/$($scope.subscription)?api-version=2022-12-01") {
                    throw 'Unexpected ARM call.'
                }
                $f.calls.Add('subscription')
                $f.subscription | ConvertTo-Json
            }
        } $f
        & $status {
            param($fixture)
            $script:fixture = $fixture
            function script:Invoke-RestMethod {
                param($Method, $Uri, $StatusCodeVariable, $ResponseHeadersVariable, $MaximumRedirection)
                $f = $script:fixture
                if ($Method -ne 'Get' -or $MaximumRedirection -ne 0 -or
                    $Uri -ne 'https://verifiedid.did.msidentity.com/v1.0/verifiableCredentials/authorities') { throw 'Unexpected tenant route.' }
                $f.calls.Add('authorities')
                if ($f.denyAdmin) { throw '403 synthetic' }
                Set-Variable -Name $StatusCodeVariable -Scope 1 -Value 200
                Set-Variable -Name $ResponseHeadersVariable -Scope 1 -Value @{}
                return ($f.authorities | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
            }
        } $f
        & $module {
            param($fixture)
            $script:fixture = $fixture
            function script:Get-JournalPath { $script:fixture.path }
            function script:Invoke-WebRequest {
                param([uri]$Uri, $Method, $MaximumRedirection, [switch]$SkipHttpErrorCheck)
                $f = $script:fixture
                $s = $f.window.scope
                $id = $Uri.AbsolutePath
                $f.calls.Add($id)
                if ($Uri.Host -ne 'management.azure.com' -or $Method -ne 'GET' -or $MaximumRedirection -ne 0 -or
                    -not $id.StartsWith("/subscriptions/$($s.subscription)/")) { throw 'Unexpected provider call.' }
                $statusCode = 200
                $headers = @{}
                $body = @{value=@()}
                $generation = $f.values['VERIFIED_ID_PROVISIONING_GENERATION']
                if ($id -in $s.site,$s.vault,$s.group) {
                    $kind = if ($id -eq $s.site) { 'site' } elseif ($id -eq $s.vault) { 'vault' } else { 'group' }
                    if (-not $f.provisioned -and $kind -notin $f.reused) {
                        $statusCode = 404
                        $code = if ($kind -eq 'group') { 'ResourceGroupNotFound' } else { 'ResourceNotFound' }
                        $body = @{error=@{code=$code; target=$id}}
                    } else {
                        $body = @{
                            type=@{group='Microsoft.Resources/resourceGroups';site='Microsoft.Web/staticSites';vault='Microsoft.KeyVault/vaults'}[$kind]
                            id=$id; name=$id.Split('/')[-1]
                            properties=@{tenantId=$s.tenant; defaultHostname='sample.azurestaticapps.net'}
                            tags=@{'azd-env-name'='test';solution='azd-verified-id'}
                            systemData=@{createdAt=$f.createdAt}
                        }
                        if ($kind -notin $f.reused) { $body.tags['vid-generation'] = $generation }
                    }
                } elseif ($id -eq "$($s.group)/resources") {
                    $body.value = @(@{id=$s.site},@{id=$s.vault},@{id=$f.unrelated})
                } elseif ($id -like '*/deployments/*/operations') {
                    $target = if ($id -like '*/vid-site-*') { $s.site } else { $s.vault }
                    $body.value = @(@{id="$id/1"; properties=@{
                        targetResource=@{id=$target};provisioningOperation='Create';provisioningState='Succeeded'
                        statusCode=$f.statusCode; timestamp=$f.createdAt
                    }})
                } elseif ($id -like '*/deployments/*') {
                    $body = @{id=$id;properties=@{provisioningState='Succeeded';correlationId=$f.correlation}}
                }
                if ($id -eq $f.breakAt) {
                    switch ($f.fault) {
                        'denied' { $statusCode = 403 }
                        'transport' { throw 'Unreachable' }
                        'wrong target' { $body.error.target = $s.group }
                        'parent missing' { $body.error.code = 'ResourceGroupNotFound' }
                        'generation' { $body.tags['vid-generation'] = [guid]::NewGuid().ToString() }
                        'replaced' { $body.systemData.createdAt = '2001-01-01T00:00:00Z' }
                        'duplicate' { $body.value += $body.value[0] }
                        'count' { $body.count = 9 }
                        'wrong read' { $Uri = [uri]'https://management.azure.com/subscriptions/other' }
                        'partial' { $body.nextLink = 'https://foreign.invalid/' }
                        'header' { $headers.Link = 'next' }
                        'foreign' { $body.value += @{id='/subscriptions/foreign/providers/other'} }
                        'missing' { $body.value = @() }
                        'dependency' { $body.value = @(@{id="$id/child"}) }
                        'route' { $body.properties.repositoryUrl = 'https://example.test' }
                    }
                }
                return @{
                    StatusCode=$statusCode; Content=($body | ConvertTo-Json -Depth 10 -Compress); Headers=$headers
                    BaseResponse=@{RequestMessage=[Net.Http.HttpRequestMessage]::new('GET',$Uri)}
                }
            }
        } $f
    }
    AfterEach {
        foreach ($envKey in [Environment]::GetEnvironmentVariables().Keys) {
            if ($envKey -match '^(VERIFIED_ID_|AZURE_)' -and -not $prior.ContainsKey($envKey)) {
                [Environment]::SetEnvironmentVariable($envKey,$null)
            }
        }
        foreach ($key in $prior.Keys) { [Environment]::SetEnvironmentVariable($key,$prior[$key]) }
        $global:LASTEXITCODE = $priorExit
    }

    It 'uses selected provenance for the preprovision hook with opt-in = <optIn>' -ForEach @(
        @{optIn=$false}, @{optIn=$true}
    ) {
        if ($optIn) { Start-Fixture }
        $env:VERIFIED_ID_PROVISIONING_GENERATION = 'inherited'
        $env:VERIFIED_ID_ENVIRONMENT_INSTANCE = 'inherited'
        $env:VERIFIED_ID_SITE_GENERATION = 'inherited'
        $env:VERIFIED_ID_VAULT_GENERATION = 'inherited'
        $env:VERIFIED_ID_PROVISIONING_STATUS = 'InfrastructureOnly'
        $f.calls.Clear()
        Invoke-FixturePreprovision
        (Test-Path "$($f.path)/attempt.json") | Should -Be $optIn
        if ($optIn) {
            $env:VERIFIED_ID_PROVISIONING_GENERATION | Should -Be $f.intent.generation
        } else {
            $env:VERIFIED_ID_PROVISIONING_GENERATION | Should -BeNullOrEmpty
            $f.calls | Should -Be @('azd env get-values')
        }
        $env:VERIFIED_ID_PROVISIONING_STATUS | Should -BeNullOrEmpty
    }

    It 'pins every staging read and write across a default switch after <count> writes' -ForEach @(
        @{count=0}, @{count=1}, @{count=2}, @{count=3}
    ) {
        Use-SwitchingAzd $count
        $f.reused = @('group','vault')
        Start-Fixture
        $f.active | Should -BeExactly 'alternate'
        $f.alternate.Count | Should -Be 1
        $f.routes[0] | Should -BeExactly 'get-values default'
        @($f.routes -like '* default').Count | Should -Be 1
        @($f.routes -notlike '* test').Count | Should -Be 1
        $f.routes[-1] | Should -BeExactly 'get-values test'
        $f.writes | Should -Be @('VERIFIED_ID_ENVIRONMENT_INSTANCE','VERIFIED_ID_SITE_GENERATION',
            'VERIFIED_ID_VAULT_GENERATION','VERIFIED_ID_PROVISIONING_GENERATION')
        $f.values.VERIFIED_ID_ENVIRONMENT_INSTANCE | Should -BeExactly $f.intent.instance
        $f.values.VERIFIED_ID_PROVISIONING_GENERATION | Should -BeExactly $f.intent.generation
        $f.values.VERIFIED_ID_SITE_GENERATION | Should -BeExactly $f.intent.generation
        $f.values.ContainsKey('VERIFIED_ID_VAULT_GENERATION') | Should -BeTrue
        $f.values.VERIFIED_ID_VAULT_GENERATION | Should -BeExactly ''
    }

    It 'refuses <fault> on the named read before any provider observation or staging' -ForEach @(
        @{fault='missing selection'}, @{fault='case mismatch'}, @{fault='missing name'}, @{fault='pending'}
    ) {
        Use-SwitchingAzd 0 $fault
        { Start-Fixture } | Should -Throw
        $f.routes | Should -Be @('get-values default','get-values test')
        $f.calls.Count | Should -Be 0
        Test-Path $f.path | Should -BeFalse
        $f.alternate.Count | Should -Be 1
        if ($fault -eq 'pending') { $f.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -BeExactly 'pending' }
    }

    It 'retains the intent and stops without fallback after <fault>' -ForEach @(
        @{fault='write failure'; count=2}, @{fault='pending during staging'; count=2},
        @{fault='scope drift'; count=2}, @{fault='marker drift'; count=2},
        @{fault='unexpected generation'; count=2}, @{fault='lost empty stamp'; count=3},
        @{fault='wrong last value'; count=4}
    ) {
        Use-SwitchingAzd 1 $fault
        $f.reused = @('group','vault')
        $env:AZURE_ENV_NAME = 'caller'
        $env:VERIFIED_ID_SITE_GENERATION = 'caller-stamp'
        $out = [Collections.Generic.List[object]]::new()
        $f.window | ConvertTo-Json -Depth 8 | Set-Content $f.windowPath
        { Save-VidProvisioningEvidence Before -ArmAccessToken $arm -WindowPath $f.windowPath |
            ForEach-Object { $out.Add($_) } } | Should -Throw
        $out.Count | Should -Be 0
        $f.writes.Count | Should -Be $count
        $f.alternate.Count | Should -Be 1
        @($f.routes -notlike '* test').Count | Should -Be 1
        Test-Path "$($f.path)/intent.json" | Should -BeTrue
        Test-Path "$($f.path)/staging.json" | Should -BeFalse
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
        $env:AZURE_ENV_NAME | Should -BeExactly 'caller'
        $env:VERIFIED_ID_SITE_GENERATION | Should -BeExactly 'caller-stamp'
        if ($fault -eq 'pending during staging') { $f.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -BeExactly 'pending' }
        if ($fault -eq 'unexpected generation') { $f.values.VERIFIED_ID_PROVISIONING_GENERATION | Should -BeExactly 'foreign' }
    }

    It 'refuses the later hook after all four values persisted with <fault>' -ForEach @(
        @{fault='write persisted then failed'}, @{fault='final read failed'}
    ) {
        Use-SwitchingAzd 0 $fault
        $f.reused = @('group','vault')
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'false'
        $f.values.VERIFIED_ID_KEY_VAULT_EXISTS = 'true'
        { Start-Fixture } | Should -Throw
        $f.writes.Count | Should -Be 4
        $f.values.VERIFIED_ID_PROVISIONING_GENERATION | Should -Not -BeNullOrEmpty
        $hash = (Get-FileHash "$($f.path)/intent.json").Hash
        Test-Path "$($f.path)/staging.json" | Should -BeFalse
        $f.stageFault = ''
        $f.active = 'test'
        $f.switchAfter = -1
        { Invoke-FixturePreprovision } | Should -Throw '*unresolved staging*'
        { Register-VidProvisioningAttempt } | Should -Throw '*unresolved staging*'
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
        Test-Path "$($f.path)/staging.json" | Should -BeFalse
        (Get-FileHash "$($f.path)/intent.json").Hash | Should -BeExactly $hash
        $f.writes.Count | Should -Be 4
    }

    It 'leaves only intent if the window expires at the final named read' {
        Use-SwitchingAzd 0
        Mock Get-Epoch -ModuleName VidCleanup {
            if ($f.writes.Count -eq 4) { return $f.window.end }
            return $now
        }
        { Start-Fixture } | Should -Throw '*evidence window*'
        $f.writes.Count | Should -Be 4
        Test-Path "$($f.path)/intent.json" | Should -BeTrue
        Test-Path "$($f.path)/staging.pending" | Should -BeFalse
        Test-Path "$($f.path)/staging.json" | Should -BeFalse
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'publishes staging evidence for the exact intent once before the first attempt' {
        Start-Fixture
        $path = "$($f.path)/staging.json"
        $receipt = Get-Content $path -Raw | ConvertFrom-Json
        $receipt.schema | Should -BeExactly 'vid.staging.v1'
        $receipt.verified | Should -BeTrue
        $receipt.intentSha256 | Should -BeExactly (Get-FileHash "$($f.path)/intent.json").Hash
        $receipt.instance | Should -BeExactly $f.intent.instance
        $receipt.generation | Should -BeExactly $f.intent.generation
        $receipt.windowId | Should -BeExactly $f.intent.windowId
        $receipt.scope.environment | Should -BeExactly 'test'
        $receipt.verifiedAt | Should -BeGreaterOrEqual $f.intent.observed
        $receipt.verifiedAt | Should -BeLessThan $f.intent.end
        Test-Path "$($f.path)/staging.pending" | Should -BeFalse
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
        $hash = (Get-FileHash $path).Hash
        Register-VidProvisioningAttempt
        { Register-VidProvisioningAttempt } | Should -Throw
        (Get-FileHash $path).Hash | Should -BeExactly $hash
    }

    It 'fails closed if the intent changes or publication collides during staging with <fault>' -ForEach @(
        @{fault='changed intent'}, @{fault='existing staging file'}
    ) {
        Use-SwitchingAzd 0 $fault
        { Start-Fixture } | Should -Throw
        if ($fault -eq 'existing staging file') {
            [IO.File]::ReadAllText("$($f.path)/staging.json") | Should -BeExactly 'existing'
            Test-Path "$($f.path)/staging.pending" | Should -BeTrue
        } else {
            Test-Path "$($f.path)/staging.json" | Should -BeFalse
        }
        $f.active = 'test'
        $f.switchAfter = -1
        { Register-VidProvisioningAttempt } | Should -Throw '*unresolved staging*'
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'rejects <fault> before creating an attempt with otherwise matching markers' -ForEach @(
        @{fault='edited intent bytes'}, @{fault='altered scope'}, @{fault='other environment'},
        @{fault='foreign generation'}, @{fault='foreign instance'}, @{fault='wrong window'},
        @{fault='wrong version'}, @{fault='unverified'}, @{fault='text true'},
        @{fault='before observation'}, @{fault='window end'}, @{fault='future verification'},
        @{fault='truncated receipt'}, @{fault='missing digest'}, @{fault='pending publication'}
    ) {
        Start-Fixture
        $file = "$($f.path)/staging.json"
        $receipt = Get-Content $file -Raw | ConvertFrom-Json
        switch ($fault) {
            'edited intent bytes' { [IO.File]::AppendAllText("$($f.path)/intent.json"," ") }
            'altered scope' { $receipt.scope.vault = "$vault-other" }
            'other environment' { $receipt.scope.environment = 'Test' }
            'foreign generation' { $receipt.generation = [guid]::NewGuid().ToString() }
            'foreign instance' { $receipt.instance = [guid]::NewGuid().ToString() }
            'wrong window' { $receipt.windowId = [guid]::NewGuid().ToString() }
            'wrong version' { $receipt.schema = 'vid.staging.v2' }
            'unverified' { $receipt.verified = $false }
            'text true' { $receipt.verified = 'true' }
            'before observation' { $receipt.verifiedAt = $f.intent.observed - 1 }
            'window end' { $receipt.verifiedAt = $f.intent.end }
            'future verification' { $receipt.verifiedAt = $f.intent.end - 1 }
            'missing digest' { $receipt.PSObject.Properties.Remove('intentSha256') }
            'pending publication' { [IO.File]::WriteAllText("$($f.path)/staging.pending", 'partial') }
        }
        if ($fault -eq 'truncated receipt') { [IO.File]::WriteAllText($file, '{') }
        else { $receipt | ConvertTo-Json -Depth 8 | Set-Content $file }
        { Register-VidProvisioningAttempt } | Should -Throw
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'requires verified staging throughout completion, repeat registration and planning' {
        Complete-Fixture
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'true'
        $f.values.VERIFIED_ID_KEY_VAULT_EXISTS = 'true'
        [IO.File]::Move("$($f.path)/staging.json","$($f.path)/withheld.json")
        { Register-VidProvisioningAttempt } | Should -Throw '*unresolved staging*'
        { Save-VidProvisioningEvidence After -ArmAccessToken $arm } | Should -Throw '*unresolved staging*'
        $f.calls.Clear()
        { Read-Plan } | Should -Throw '*unresolved staging*'
        $f.calls | Should -Be @('azd env get-values')
    }

    It 'does not substitute absence for an explicitly staged empty reuse stamp' {
        $f.reused = @('group','vault')
        Start-Fixture
        $f.values.Remove('VERIFIED_ID_VAULT_GENERATION')
        { Register-VidProvisioningAttempt } | Should -Throw '*vault generation input*'
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'captures into the selected environment without leaking generation into the caller' {
        $env:VERIFIED_ID_PROVISIONING_GENERATION = 'ambient'
        $env:VERIFIED_ID_SITE_GENERATION = $null
        $env:VERIFIED_ID_VAULT_GENERATION = ''
        Start-Fixture
        Test-Path Env:VERIFIED_ID_SITE_GENERATION | Should -BeFalse
        Test-Path Env:VERIFIED_ID_VAULT_GENERATION | Should -BeTrue
        $env:VERIFIED_ID_VAULT_GENERATION | Should -BeExactly ''
        $env:VERIFIED_ID_PROVISIONING_GENERATION | Should -Be 'ambient'
        $f.values.VERIFIED_ID_PROVISIONING_GENERATION | Should -Be $f.intent.generation
    }

    It 'chooses the first attempt from one selected snapshot despite ambient completion' {
        Start-Fixture
        $env:VERIFIED_ID_PROVISIONING_STATUS = 'InfrastructureOnly'
        $f.calls.Clear()
        Register-VidProvisioningAttempt
        $f.calls | Should -Be @('azd env get-values')
        Test-Path "$($f.path)/attempt.json" | Should -BeTrue
    }

    It 'validates a selected repeat even when the caller has no history' {
        Complete-Fixture
        $env:VERIFIED_ID_PROVISIONING_STATUS = $null
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'true'
        $f.values.VERIFIED_ID_KEY_VAULT_EXISTS = 'true'
        Register-VidProvisioningAttempt
        $f.calls | Should -Be @('azd env get-values')
    }

    It 'stops before writing on a mid-preflight change to <field>' -ForEach @(
        @{field='VERIFIED_ID_PROVISIONING_STATUS'}, @{field='VERIFIED_ID_SITE_GENERATION'}, @{field='AZURE_ENV_NAME'}
    ) {
        Start-Fixture
        $snapshot = & $environmentModule { Import-VidAzdEnvironment -PassThruProvenance }
        $f.values[$field] = 'changed'
        { Register-VidProvisioningAttempt -ExpectedProvenance $snapshot } | Should -Throw '*changed during preflight*'
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'refuses an inherited substitute for a missing selected <field>' -ForEach @(
        @{field='VERIFIED_ID_ENVIRONMENT_INSTANCE'}, @{field='VERIFIED_ID_PROVISIONING_GENERATION'},
        @{field='VERIFIED_ID_SITE_GENERATION'}, @{field='VERIFIED_ID_VAULT_GENERATION'}
    ) {
        Start-Fixture
        [Environment]::SetEnvironmentVariable($field,$f.values[$field])
        $f.values.Remove($field)
        { Register-VidProvisioningAttempt } | Should -Throw
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'refuses a new capture with a preexisting selected instance and no generation' {
        $f.values.VERIFIED_ID_ENVIRONMENT_INSTANCE = [guid]::NewGuid().ToString()
        { Start-Fixture } | Should -Throw '*existing deployment*'
        $f.calls | Should -Be @('azd env get-values')
        Test-Path $f.path | Should -BeFalse
    }

    It 'creates an owner-only journal for every receipt' {
        Complete-Fixture
        if ($IsWindows) {
            $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
            foreach ($item in @($f.path,"$($f.path)/intent.json","$($f.path)/staging.json","$($f.path)/attempt.json","$($f.path)/completion.json")) {
                $rules = (Get-Acl -LiteralPath $item).GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
                $rules.Count | Should -Be 1
                $rules[0].IdentityReference | Should -Be $user
            }
        } else {
            [int][IO.File]::GetUnixFileMode($f.path) | Should -Be 0x1c0 # 0700
            foreach ($name in 'intent','staging','attempt','completion') {
                [int][IO.File]::GetUnixFileMode("$($f.path)/$name.json") | Should -Be 0x180 # 0600
            }
        }
        { Save-VidProvisioningEvidence After -ArmAccessToken $arm } | Should -Throw
    }

    It 'excludes reused vault keys from site planning even if visible in group inventory' {
        $f.reused = @('group','vault')
        Complete-Fixture
        $f.breakAt = "$vault/keys"
        $f.fault = 'dependency'
        $f.unrelated = "$vault/keys/unrelated"
        $f.custody.noVaultConsumers = $false
        $plan = Read-Plan
        $plan.authorized | Should -BeFalse
        $plan.eligibleIds | Should -Be @($site)
        $plan.exclusions.id | Should -Contain $vault
        $f.calls | Should -Contain $vault
        $f.calls | Should -Not -Contain "$vault/keys"
        $f.calls | Should -Contain "$site/customDomains"
        $f.calls[-1] | Should -Be 'authorities'
    }

    It 'retains shared checks in a mixed group with <case>' -ForEach @(
        @{case='vault authority'}, @{case='site linked origin'}, @{case='missing group member'},
        @{case='group lock'}, @{case='site lock'}, @{case='incomplete site inventory'},
        @{case='partial authority inventory'}, @{case='shared dependency'}, @{case='vault read refused'}
    ) {
        $f.reused = @('group','vault')
        Complete-Fixture
        $authority = @{
            id='foreign'; didModel=@{did='did:web:external.test';linkedDomainUrls=@('https://external.test/')}
            keyVaultMetadata=@{subscriptionId=$sub;resourceGroup='other';resourceName='other-vault'}
        }
        $f.authorities.value = @($authority)
        switch ($case) {
            'vault authority' { $authority.keyVaultMetadata.resourceName = 'vault'; $authority.keyVaultMetadata.resourceGroup = 'rg' }
            'site linked origin' { $authority.didModel.linkedDomainUrls += 'https://sample.azurestaticapps.net/' }
            'missing group member' { $f.breakAt = "$group/resources"; $f.fault = 'missing' }
            'group lock' { $f.breakAt = "$group/providers/Microsoft.Authorization/locks"; $f.fault = 'dependency' }
            'site lock' { $f.breakAt = "$site/providers/Microsoft.Authorization/locks"; $f.fault = 'dependency' }
            'incomplete site inventory' { $f.breakAt = "$site/customDomains"; $f.fault = 'partial' }
            'partial authority inventory' { $f.authorities.nextLink = 'https://foreign.invalid/' }
            'shared dependency' { $f.custody.noSharedDependencies = $false }
            'vault read refused' { $f.breakAt = $vault; $f.fault = 'denied' }
        }
        $out = [Collections.Generic.List[object]]::new()
        { Read-Plan | ForEach-Object { $out.Add($_) } } | Should -Throw
        $out.Count | Should -Be 0
        $f.calls | Should -Not -Contain 'azd env set'
    }

    It 'still requires key inventory for an eligible vault in a mixed group' {
        $f.reused = @('group','site')
        Complete-Fixture
        (Read-Plan).eligibleIds | Should -Be @($vault)
        $f.calls | Should -Contain "$vault/keys"
        $f.calls | Should -Not -Contain "$site/customDomains"
        $f.breakAt = "$vault/keys"
        $f.fault = 'dependency'
        { Read-Plan } | Should -Throw '*Vault dependency*'
    }

    It 'plans the two new children after independent creation and scoped complete readback' {
        Complete-Fixture
        $env:VERIFIED_ID_DOMAIN = 'ambient.example.test'
        $plan = Read-Plan
        $env:VERIFIED_ID_DOMAIN | Should -Be 'ambient.example.test'
        $plan.authorized | Should -BeFalse
        $plan.eligibleIds | Should -Be @($site,$vault)
        $plan.exclusions.id | Should -Be @($group,$other)
        $f.calls[0..2] | Should -Be @('azd env get-values','account','subscription')
        $f.calls[-1] | Should -Be 'authorities'
        $f.calls | Should -Not -Contain 'azd env set'
        $f.calls | Should -Contain "$site/customDomains"
        $f.calls | Should -Contain "$vault/privateEndpointConnections"
        ($plan | ConvertTo-Json -Depth 8) | Should -Not -Match 'synthetic|Bearer|AccessToken'
    }

    It 'never offers a newly observed group, including through the JSON entry point' {
        $f.reused = @()
        Complete-Fixture
        $f.intent.resources.group | Should -Be 'NewCandidate'
        $f.custody | ConvertTo-Json -Depth 8 | Set-Content $f.custodyPath
        $result = & {
            function Import-Module {}
            & "$PSScriptRoot/../scripts/Get-VerifiedIdCleanupPlan.ps1" -ArmAccessToken $arm -AdminAccessToken $admin -CustodyPath $f.custodyPath
        } | ConvertFrom-Json
        $result.authorized | Should -BeFalse
        $result.eligibleIds | Should -Be @($site,$vault)
        $result.exclusions.id | Should -Contain $group
        $f.calls[0] | Should -Be 'azd env get-values'
    }

    It 'allows only a new site with a reused group, vault and unrelated DNS' {
        $f.reused = @('group','vault')
        Complete-Fixture
        $f.intent.resources.vault | Should -Be 'Reused'
        $f.values.VERIFIED_ID_VAULT_GENERATION | Should -BeNullOrEmpty
        $f.values.VERIFIED_ID_SITE_GENERATION | Should -Be $f.intent.generation
        $plan = Read-Plan
        $plan.eligibleIds | Should -Be @($site)
        $plan.exclusions.id | Should -Be @($group,$vault,$other)
        $f.calls -like '*/deployments/vid-vault-*' | Should -BeNullOrEmpty
        $f.custody.noSharedDependencies = $false
        { Read-Plan } | Should -Throw '*noSharedDependencies*'
    }

    It 'retains both reused children regardless of tags or rediscovery flags' {
        $f.reused = @('group','site','vault')
        Complete-Fixture
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'false'
        $f.values.VERIFIED_ID_KEY_VAULT_EXISTS = 'false'
        $plan = Read-Plan
        $plan.eligibleIds.Count | Should -Be 0
        $plan.exclusions.id | Should -Be @($group,$site,$vault,$other)
    }

    It 'rejects a journal with conflicting recorded absence and a misleading generation' {
        Complete-Fixture
        $f.intent.initialReads.site.status = 200
        $f.intent | ConvertTo-Json -Depth 8 | Set-Content "$($f.path)/intent.json"
        { Read-Plan } | Should -Throw '*Conflicting initial*'
        $f.calls | Should -Be @('azd env get-values')
    }

    It 'preserves generation and prior evidence when the initializer later sees both resources' {
        Complete-Fixture
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'true'
        $f.values.VERIFIED_ID_KEY_VAULT_EXISTS = 'true'
        $hash = (Get-FileHash "$($f.path)/intent.json").Hash
        Register-VidProvisioningAttempt
        (Read-Plan).generation | Should -Be $f.intent.generation
        (Get-FileHash "$($f.path)/intent.json").Hash | Should -Be $hash
        { Save-VidProvisioningEvidence Before -ArmAccessToken $arm -WindowPath $f.windowPath } | Should -Throw
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'false'
        { Register-VidProvisioningAttempt } | Should -Throw '*discovery*'
    }

    It 'blocks a pre-existing site discovered after the initial absent read' {
        Start-Fixture
        $f.values.VERIFIED_ID_STATIC_WEB_APP_EXISTS = 'true'
        { Register-VidProvisioningAttempt } | Should -Throw '*discovery*'
        Test-Path "$($f.path)/attempt.json" | Should -BeFalse
    }

    It 'keeps a non-replayable unresolved record after <fault> on initial read' -ForEach @(
        @{fault='denied'}, @{fault='transport'}, @{fault='wrong target'}, @{fault='parent missing'}, @{fault='header'}
    ) {
        $f.breakAt = $site
        $f.fault = $fault
        { Start-Fixture } | Should -Throw '*Unknown initial*'
        (Get-Content "$($f.path)/intent.json" -Raw | ConvertFrom-Json).resources.site | Should -Be 'Unknown'
        $f.calls | Should -Not -Contain 'azd env set'
        $f.breakAt = ''
        { Start-Fixture } | Should -Throw '*existing provenance*'
    }

    It 'requires an exclusive window and cannot import completed legacy history as new' {
        $f.window.exclusive = 'true'
        { Start-Fixture } | Should -Throw '*exclusive*'
        $f.window.exclusive = $true
        $f.values.VERIFIED_ID_PROVISIONING_STATUS = 'InfrastructureOnly'
        { Start-Fixture } | Should -Throw '*history*'
        $f.calls | Should -Not -Contain $site
    }

    It 'refuses generic success instead of Created and never infers completion' {
        Start-Fixture
        Set-FixtureOutputs
        $f.statusCode = 'OK'
        { Save-VidProvisioningEvidence After -ArmAccessToken $arm } | Should -Throw '*creation status*'
        $f.calls.Clear()
        { Get-VidCleanupPlan } | Should -Throw '*unresolved*'
        $f.calls | Should -Be @('azd env get-values')
    }

    It 'refuses <field> during local import before subscription or authority reads' -ForEach @(
        @{field='AUTHORITY_CREATE_PENDING'; value='pending'}
        @{field='AUTHORITY_ID'; value='recorded'}
        @{field='RESET_TENANT_ON_DOWN'; value='true'}
        @{field='RESET_TENANT_ON_DOWN'; value='unknown'}
        @{field='MY_ACCOUNT_STATUS'; value='Enabled'}
        @{field='PROVISIONING_STATUS'; value='Failed'}
        @{field='SKIP_TENANT_BOOTSTRAP'; value='false'}
        @{field='EMPLOYEE_CONTRACT_ID'; value='recorded'}
        @{field='STATIC_WEB_APP_ID'; value='foreign'}
        @{field='ENVIRONMENT_INSTANCE'; value='different-instance'}
        @{field='SITE_GENERATION'; value='old'}
    ) {
        Complete-Fixture
        $env:VERIFIED_ID_DOMAIN = 'unrelated.test'
        $f.values["VERIFIED_ID_$field"] = $value
        { Read-Plan } | Should -Throw
        $f.calls | Should -Be @('azd env get-values')
        $f.values["VERIFIED_ID_$field"] | Should -Be $value
        $env:VERIFIED_ID_DOMAIN | Should -Be 'unrelated.test'
    }

    It 'refuses legacy outputs without a journal and ignores ambient generation' {
        Complete-Fixture
        $f.path = "$TestDrive/missing"
        { Read-Plan } | Should -Throw '*Missing provenance*'
        $f.values.Remove('VERIFIED_ID_PROVISIONING_GENERATION')
        $f.path = "$TestDrive/absent"
        $f.values.Remove('AZURE_SUBSCRIPTION_ID')
        $env:AZURE_SUBSCRIPTION_ID = $sub
        { Read-Plan } | Should -Throw '*AZURE_SUBSCRIPTION_ID*'
        $f.calls | Should -Not -Contain 'account'
    }

    It 'refuses a fresh ARM subscription with conflicting <key>' -ForEach @(
        @{key='tenantId'}, @{key='subscriptionId'}, @{key='state'}
    ) {
        Complete-Fixture
        $f.subscription[$key] = 'different'
        { Read-Plan } | Should -Throw '*ARM*'
        $f.calls | Should -Be @('azd env get-values','account','subscription')
    }

    It 'blocks <fault> at <path> without emitting any partial plan' -ForEach @(
        @{fault='partial'; path='group/resources'}
        @{fault='count'; path='group/resources'}
        @{fault='duplicate'; path='group/resources'}
        @{fault='wrong read'; path='site'}
        @{fault='foreign'; path='group/resources'}
        @{fault='missing'; path='group/resources'}
        @{fault='dependency'; path='site/customDomains'}
        @{fault='dependency'; path='site/linkedBackends'}
        @{fault='dependency'; path='vault/privateEndpointConnections'}
        @{fault='dependency'; path='vault/keys'}
        @{fault='dependency'; path='group/providers/Microsoft.Authorization/locks'}
        @{fault='denied'; path='vault'}
        @{fault='header'; path='site/privateEndpointConnections'}
        @{fault='partial'; path='vault/keys'}
        @{fault='route'; path='site'}
        @{fault='generation'; path='site'}
        @{fault='replaced'; path='vault'}
    ) {
        Complete-Fixture
        $pair = $path -split '/',2
        $f.breakAt = $scope[$pair[0]]
        if ($pair.Count -eq 2) { $f.breakAt += '/' + $pair[1] }
        $f.fault = $fault
        $output = [Collections.Generic.List[object]]::new()
        { Read-Plan | ForEach-Object { $output.Add($_) } } | Should -Throw
        $output.Count | Should -Be 0
        $f.calls | Should -Contain $f.breakAt
        $f.calls | Should -Not -Contain 'authorities'
    }

    It 'rejects a partial deployment operations page before recording ownership' {
        Start-Fixture
        Set-FixtureOutputs
        $f.breakAt = "$($f.intent.initialReads.site.deploymentId)/operations"
        $f.fault = 'partial'
        { Save-VidProvisioningEvidence After -ArmAccessToken $arm } | Should -Throw '*ARM GET*'
        Test-Path "$($f.path)/completion.json" | Should -BeFalse
    }

    It 'requires the historical creation correlation even for an identical resource ID and tag' {
        Complete-Fixture
        $f.correlation = [guid]::NewGuid().ToString()
        { Read-Plan } | Should -Throw '*correlationId*'
    }

    It 'requires fresh independent custody, including <key>' -ForEach @(
        @{key='exclusiveEndpointCustody'; value='true'}
        @{key='noExternalConsumers'; value=$false}
        @{key='noVaultConsumers'; value=$false}
        @{key='noExternalRoutes'; value=$false}
        @{key='end'; value=1}
        @{key='generation'; value='another-generation'}
    ) {
        Complete-Fixture
        $f.custody[$key] = $value
        { Read-Plan } | Should -Throw
        $f.calls | Should -Be @('azd env get-values')
    }

    It 'refuses missing or mismatched delegated context before contact' {
        Complete-Fixture
        foreach ($admin in @($null, (New-ReadToken 'wrong' $operator 'full_access'),
            (New-ReadToken '6a8b4b39-c021-437c-b060-5a14a3fd65f3' $tenant 'full_access'),
            (New-ReadToken '6a8b4b39-c021-437c-b060-5a14a3fd65f3' $operator 'other'))) {
            { Read-Plan } | Should -Throw '*delegated*'
        }
        $f.calls | Should -Not -Contain 'account'
    }

    It 'accepts a complete unrelated inventory without returning authority data' {
        Complete-Fixture
        $f.authorities.value = @(@{
            id='unrelated'; didModel=@{did='did:web:external.test';linkedDomainUrls=@('https://external.test/')}
            keyVaultMetadata=@{subscriptionId=$sub;resourceGroup='other';resourceName='other-vault'}
        })
        $plan = Read-Plan
        $plan.eligibleIds.Count | Should -Be 2
        ($plan | ConvertTo-Json -Depth 8) | Should -Not -Match 'external.test|other-vault'
    }
    It 'checks every authority and refuses <scenario>' -ForEach @(
        @{scenario='foreign authority on vault'}
        @{scenario='mapped DID'}
        @{scenario='linked site'}
        @{scenario='linked domain'}
        @{scenario='missing vault metadata'}
        @{scenario='missing link metadata'}
        @{scenario='continuation'}
        @{scenario='denied'}
    ) {
        Complete-Fixture
        $first = @{id='unrelated'; didModel=@{did='did:web:other.example.test';linkedDomainUrls=@('https://other.example.test')};
            keyVaultMetadata=@{subscriptionId=$sub;resourceGroup='external';resourceName='external-vault'}}
        $last = @{id='another'; didModel=@{did='did:web:another.example.test';linkedDomainUrls=@('https://another.example.test')};
            keyVaultMetadata=@{subscriptionId=$sub;resourceGroup='another';resourceName='another-vault'}}
        $f.authorities.value = @($first,$last)
        switch ($scenario) {
            'foreign authority on vault' { $last.keyVaultMetadata = @{subscriptionId=$sub;resourceGroup='rg';resourceName='vault'} }
            'mapped DID' { $last.didModel.did = 'did:web:did.example.test' }
            'linked site' { $last.didModel.linkedDomainUrls += 'https://sample.azurestaticapps.net/' }
            'linked domain' { $last.didModel.linkedDomainUrls += 'https://did.example.test' }
            'missing vault metadata' { $last.Remove('keyVaultMetadata') }
            'missing link metadata' { $last.didModel.Remove('linkedDomainUrls') }
            'continuation' { $f.authorities.nextLink = 'https://foreign.invalid' }
            'denied' { $f.denyAdmin = $true }
        }
        { Read-Plan } | Should -Throw
        $f.calls[-1] | Should -Be 'authorities'
        @($f.calls -eq 'authorities').Count | Should -Be 1
    }
}

AfterAll {
    & $environmentModule { Remove-Item Function:script:az, Function:script:azd; Remove-Variable fixture -Scope Script }
    & $status { Remove-Item Function:script:Invoke-RestMethod; Remove-Variable fixture -Scope Script }
    Remove-Module VidCleanup
}
