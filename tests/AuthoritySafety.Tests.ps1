BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/VerifiedId.psm1') -Force -DisableNameChecking
}

Describe 'Organization defaults under strict mode' {
    BeforeEach {
        $savedDomain = $env:VERIFIED_ID_DOMAIN
        $env:VERIFIED_ID_DOMAIN = $null
        $initial = @{ name = 'tenant.onmicrosoft.com'; isDefault = $true; isInitial = $true }
        $custom = @{ name = 'example.test'; isDefault = $false; isInitial = $false }
        $fixture = @{ organizations = @(); values = @{} }
        Mock Set-VidEnvironmentValue -ModuleName AzdEnvironment { $fixture.values[$Name] = $Value }
        Mock Get-VidEnvironmentValue -ModuleName AzdEnvironment {
            if ($Name -eq 'AZURE_SUBSCRIPTION_ID') { return 'sub' }
            if ($fixture.values.ContainsKey($Name)) { return $fixture.values[$Name] }
            return $Default
        }
        Mock Get-VidVerifiedSubscription -ModuleName AzdEnvironment { [pscustomobject]@{ id = 'sub'; tenantId = '22222222-2222-2222-2222-222222222222' } }
        Mock Get-VidGraphAccessToken -ModuleName AzdEnvironment { 'fixture' }
        Mock Get-VidJwtPayload -ModuleName AzdEnvironment { [pscustomobject]@{ oid = '33333333-3333-3333-3333-333333333333' } }
        Mock Invoke-VidGraphRequest -ModuleName AzdEnvironment {
            if ($Path -like '/me?*') { return [pscustomobject]@{ id = '33333333-3333-3333-3333-333333333333' } }
            foreach ($org in $fixture.organizations) { $org.id = '22222222-2222-2222-2222-222222222222' }
            @{ value = $fixture.organizations } | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        }
        $previousExit = $global:LASTEXITCODE
        & (Get-Module AzdEnvironment -All | Select-Object -First 1) {
            param($fixture)
            $script:graphFixture = $fixture
            function script:az {
                $global:LASTEXITCODE = 0
                switch ($args[0]) {
                    keyvault { $global:LASTEXITCODE = 1 }
                    resource { $global:LASTEXITCODE = 1 }
                    default { throw 'Unexpected CLI request' }
                }
            }
        } $fixture
    }
    AfterEach {
        & (Get-Module AzdEnvironment -All | Select-Object -First 1) {
            Remove-Item Function:script:az
            Remove-Variable graphFixture -Scope Script
        }
        $global:LASTEXITCODE = $previousExit
        $env:VERIFIED_ID_DOMAIN = $savedDomain
    }
    It 'prefers a custom default over the first custom domain' {
        $fixture.organizations = @(@{ displayName = 'Fixture'; verifiedDomains = @($custom, @{ name = 'default.test'; isDefault = $true; isInitial = $false }) })
        Initialize-VidEnvironmentDefaults
        $fixture.values.VERIFIED_ID_TENANT_PRIMARY_DOMAIN | Should -Be 'default.test'
    }
    It 'falls back from an initial default to a custom domain' {
        $fixture.organizations = @(@{ displayName = 'Fixture'; verifiedDomains = @($initial, $custom) })
        Initialize-VidEnvironmentDefaults
        $fixture.values.VERIFIED_ID_DOMAIN | Should -Be 'did.example.test'
    }
    It 'retains an explicit hostname on an initial-only tenant' {
        $env:VERIFIED_ID_DOMAIN = 'owned.example.test'
        $fixture.organizations = @(@{ displayName = 'Fixture'; verifiedDomains = @($initial) })
        Initialize-VidEnvironmentDefaults
        $fixture.values.ContainsKey('VERIFIED_ID_DOMAIN') | Should -BeFalse
        $fixture.values.VERIFIED_ID_TENANT_PRIMARY_DOMAIN | Should -Be $initial.name
    }
    It 'requires an explicit hostname for initial-only tenants' {
        $fixture.organizations = @(@{ displayName = 'Fixture'; verifiedDomains = @($initial) })
        { Initialize-VidEnvironmentDefaults } | Should -Throw '*Set VERIFIED_ID_DOMAIN*'
    }
    It 'reports an empty organization list' {
        { Initialize-VidEnvironmentDefaults } | Should -Throw '*did not return the tenant organization*'
    }
    It 'reports an empty verified domain list' {
        $fixture.organizations = @(@{ displayName = 'Fixture'; verifiedDomains = @() })
        { Initialize-VidEnvironmentDefaults } | Should -Throw '*verified primary domain*'
    }
}

Describe 'Authority creation and reconciliation' {
    BeforeEach {
        $target = @{
            AccessToken = 'fixture'; TenantId = 'tenant'; SubscriptionId = 'sub'; ResourceGroupName = 'rg'
            VaultName = 'vault'; Hostname = 'did.example.test'; DisplayName = 'Fixture'
        }
        $candidate = [pscustomobject]@{
            id = 'authority'
            didModel = @{ did = 'did:web:did.example.test'; linkedDomainUrls = @('https://did.example.test/') }
            keyVaultMetadata = @{ subscriptionId = 'sub'; resourceGroup = 'rg'; resourceName = 'vault' }
        }
        $state = @{ reads = 0; creates = 0; visible = 3; lost = $false; values = @{}; inventory = @($candidate) }
        Mock Get-VidVerifiedSubscription -ModuleName VerifiedIdAdmin {
            if ($SubscriptionId -ne 'sub' -or $TenantId -ne 'tenant') { throw 'Unexpected inventory fixture target' }
        }
        Mock Start-Sleep -ModuleName VerifiedIdAdmin {}
        Mock Set-VidServicePolicies -ModuleName VerifiedIdAdmin {}
        Mock Set-VidEnvironmentValue -ModuleName VerifiedIdAdmin { $state.values[$Name] = $Value }
        Mock Get-VidEnvironmentValue -ModuleName VerifiedIdAdmin { $state.values[$Name] }
        Mock Get-VidDocuments -ModuleName VerifiedIdAdmin { throw 'Stop at document generation' }
        Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin {
            if ($Method -eq 'POST' -and $Path -like '*/onboard') { return @{} }
            if ($Path -ne '/v1.0/verifiableCredentials/authorities') { throw 'Unexpected route' }
            if ($Method -eq 'GET') {
                $state.reads++
                if ($state.reads -lt $state.visible) { return [pscustomobject]@{ value = @() } }
                return [pscustomobject]@{ value = $state.inventory }
            }
            if ($Method -ne 'POST' -or -not $NoRetry) { throw 'Unexpected method or retry' }
            $state.creates++
            $state.pendingAtCreate = $state.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING
            if ($state.lost) { throw 'keyVaultOperationForbidden' }
            return [pscustomobject]@{ id = 'authority' }
        }
    }
    It 'blocks <case> before onboarding, intent or create' -ForEach @(
        @{ case = 'empty first page'; json = '{"value":[],"@odata.nextLink":"https://inventory.example.test/page2"}' }
        @{ case = 'nextLink'; json = '{"value":[],"nextLink":"next"}' }
        @{ case = 'token'; json = '{"value":[],"continuationToken":"next"}' }
        @{ case = 'partial'; json = '{"value":[],"isPartial":true}' }
        @{ case = 'truncation'; json = '{"value":[],"truncated":true}' }
        @{ case = 'error alongside value'; json = '{"value":[],"error":{"code":"unavailable"}}' }
        @{ case = 'failed response'; json = '{"value":[],"status":403}' }
        @{ case = 'inconsistent count'; json = '{"value":[],"@odata.count":1}' }
        @{ case = 'coerced count'; json = '{"value":[],"count":"0"}' }
        @{ case = 'non-array'; json = '{"value":{}}' }
        @{ case = 'null entry'; json = '{"value":[null]}' }
        @{ case = 'nested page'; json = '[{"value":[],"nextLink":"next"}]' }
        @{ case = 'missing ID'; json = '{"value":[{"didModel":{"did":"did:web:other.test","linkedDomainUrls":[]}}]}' }
        @{ case = 'blank DID'; json = '{"value":[{"id":"other","didModel":{"did":" ","linkedDomainUrls":[]}}]}' }
        @{ case = 'malformed origins'; json = '{"value":[{"id":"other","didModel":{"did":"did:web:other.test","linkedDomainUrls":[null]}}]}' }
    ) {
        $state.response = ConvertFrom-Json -InputObject $json -NoEnumerate
        Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin { return ,$state.response } -ParameterFilter { $Method -eq 'GET' }
        { Initialize-VidTenant @target } | Should -Throw '*inventory*'
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -Exactly -Times 1
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -ParameterFilter { $Method -eq 'POST' } -Exactly -Times 0
        Should -Invoke Set-VidEnvironmentValue -ModuleName VerifiedIdAdmin -Exactly -Times 0
        Should -Invoke Set-VidServicePolicies -ModuleName VerifiedIdAdmin -Exactly -Times 0
    }
    It 'checks the whole page even with an exact persisted match' {
        $state.inventory += [pscustomobject]@{ id = 'bad' }
        $state.visible = 1
        { Initialize-VidTenant @target -PersistedAuthorityId 'authority' } | Should -Throw '*inventory*'
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -ParameterFilter { $Method -eq 'POST' } -Exactly -Times 0
    }
    It 'retains intent when the readback contains the new ID on a partial page' {
        Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin {
            $state.reads++
            if ($state.reads -eq 1) { return [pscustomobject]@{ value = @() } }
            [pscustomobject]@{ value = $state.inventory; '@odata.nextLink' = 'https://inventory.example.test/page2' }
        } -ParameterFilter { $Method -eq 'GET' }
        { Initialize-VidTenant @target } | Should -Throw '*inventory*'
        $state.creates | Should -Be 1
        $state.reads | Should -Be 2
        $state.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Be 'did:web:did.example.test'
        $state.values.VERIFIED_ID_AUTHORITY_ID | Should -BeNullOrEmpty
        Should -Invoke Get-VidDocuments -ModuleName VerifiedIdAdmin -Exactly -Times 0
    }
    It 'supports complete <shape> empty and singleton inventories' -ForEach @(
        @{ shape = 'array' }, @{ shape = 'value' }, @{ shape = 'counted' }
    ) {
        $state.shape = $shape
        Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin {
            $state.reads++
            $items = @()
            if ($state.reads -gt 1) { $items = $state.inventory }
            switch ($state.shape) {
                array { return ,$items }
                value { return [pscustomobject]@{ value = $items } }
                counted { return [pscustomobject]@{ value = $items; '@odata.count' = $items.Length; '@odata.context' = 'https://inventory.example.test/$metadata' } }
            }
        } -ParameterFilter { $Method -eq 'GET' }
        { Initialize-VidTenant @target } | Should -Throw '*Stop at document generation*'
        $state.creates | Should -Be 1
        $state.values.VERIFIED_ID_AUTHORITY_ID | Should -Be 'authority'
    }
    It 'polls past empty inventory and saves a verified ID before generating documents' {
        { Initialize-VidTenant @target } | Should -Throw '*Stop at document generation*'
        $state.reads | Should -Be 3
        $state.creates | Should -Be 1
        $state.pendingAtCreate | Should -Be 'did:web:did.example.test'
        $state.values.VERIFIED_ID_AUTHORITY_ID | Should -Be 'authority'
        $state.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -BeNullOrEmpty
        $state.values.VERIFIED_ID_TENANT_STATUS | Should -BeNullOrEmpty
    }
    It 'only reads after losing the response, even across delayed visibility' {
        $state.lost = $true
        { Initialize-VidTenant @target } | Should -Throw '*Matching authority observed*'
        $state.creates | Should -Be 1
        $state.reads | Should -Be 3
        $state.values.VERIFIED_ID_AUTHORITY_ID | Should -BeNullOrEmpty
        $state.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Be 'did:web:did.example.test'
        Should -Invoke Get-VidDocuments -ModuleName VerifiedIdAdmin -Exactly -Times 0
    }
    It 'blocks another create on timeout and re-entry with an empty inventory' {
        $state.lost = $true
        $state.visible = 100
        { Initialize-VidTenant @target } | Should -Throw '*reconcile*'
        $state.reads | Should -Be 19
        $state.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Not -BeNullOrEmpty
        { Initialize-VidTenant @target } | Should -Throw '*reconcile*'
        $state.creates | Should -Be 1
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -ParameterFilter { $Path -like '*/onboard' } -Exactly -Times 1
        Should -Invoke Get-VidDocuments -ModuleName VerifiedIdAdmin -Exactly -Times 0
    }
    It 'does not interpret a malformed inventory as permission to create' {
        Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin { [pscustomobject]@{ value = $null } } -ParameterFilter { $Method -eq 'GET' }
        { Initialize-VidTenant @target } | Should -Throw '*inventory*'
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -ParameterFilter { $Method -eq 'POST' } -Exactly -Times 0
    }
    It 'refuses a second create when the DID exists without the expected origin' {
        $state.visible = 1
        $candidate.didModel.linkedDomainUrls = @('https://other.test')
        { Initialize-VidTenant @target } | Should -Throw '*conflicting authority inventory*'
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -ParameterFilter { $Method -eq 'POST' } -Exactly -Times 0
    }
    It 'stops before sending a create if recording intent fails' {
        Mock Set-VidEnvironmentValue -ModuleName VerifiedIdAdmin { throw 'Intent failed' } -ParameterFilter { $Name -eq 'VERIFIED_ID_AUTHORITY_CREATE_PENDING' }
        { Initialize-VidTenant @target } | Should -Throw '*Intent failed*'
        $state.creates | Should -Be 0
    }
    It 'resumes with the persisted binding without creating a replacement' {
        $state.visible = 1
        { Initialize-VidTenant @target -PersistedAuthorityId 'authority' } | Should -Throw '*Stop at document generation*'
        $state.creates | Should -Be 0
        $state.reads | Should -Be 1
    }
    It 'waits for the requested ID across an empty read' {
        $state.visible = 2
        (Wait-VidAuthority -AuthorityId authority -AccessToken fixture).id | Should -Be 'authority'
        $state.reads | Should -Be 2
        Should -Invoke Start-Sleep -ModuleName VerifiedIdAdmin -Times 1 -Exactly
    }
    It 'stops after a successful POST with no returned ID' {
        $state.visible = 2
        Mock Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin { [pscustomobject]@{} } -ParameterFilter {
            $Method -eq 'POST' -and $Path -like '*/authorities'
        }
        { Initialize-VidTenant @target } | Should -Throw '*Matching authority observed*'
        Should -Invoke Invoke-VidAdminRequest -ModuleName VerifiedIdAdmin -ParameterFilter {
            $Method -eq 'POST' -and $Path -like '*/authorities' -and $NoRetry
        } -Exactly -Times 1
        $state.values.VERIFIED_ID_AUTHORITY_ID | Should -BeNullOrEmpty
        $state.values.VERIFIED_ID_AUTHORITY_CREATE_PENDING | Should -Not -BeNullOrEmpty
    }
    It 'refuses <scenario> before binding or document generation' -ForEach (@('DID','origin','vault','duplicates') | ForEach-Object { @{ scenario = $_ } }) {
        switch ($scenario) {
            DID { $candidate.didModel.did = 'did:web:other.test' }
            origin { $candidate.didModel.linkedDomainUrls = @('https://did.example.test/other') }
            vault { $candidate.keyVaultMetadata.resourceName = 'other' }
            duplicates { $state.inventory = @($candidate, $candidate) }
        }
        { Initialize-VidTenant @target } | Should -Throw
        $state.creates | Should -Be 1
        $state.values.VERIFIED_ID_AUTHORITY_ID | Should -BeNullOrEmpty
        Should -Invoke Get-VidDocuments -ModuleName VerifiedIdAdmin -Exactly -Times 0
    }
}

Describe 'Interrupted creation hook boundaries' {
    It 'blocks <hook> before setup or teardown when intent remains' -ForEach @(
        @{ hook = 'initialize-environment' }, @{ hook = 'preprovision' }, @{ hook = 'postprovision' }, @{ hook = 'predown' }
    ) {
        $path = Join-Path $PSScriptRoot "../scripts/$hook.ps1"
        $previous = $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING
        try {
            $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING = 'did:web:did.example.test'
            function Import-Module {}
            function Import-VidAzdEnvironment {}
            function Initialize-VidEnvironmentDefaults { throw 'Unexpected initialization' }
            { & $path } | Should -Throw '*Reconcile the pending authority create*'
        } finally {
            $env:VERIFIED_ID_AUTHORITY_CREATE_PENDING = $previous
        }
    }
}

Describe 'Public DID publication precheck' {
    BeforeEach {
        $did = 'did:web:did.example.test'
        $uri = 'https://did.example.test/.well-known/did-configuration.json'
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $claims = @{
            iss = $did; sub = $did; nbf = $now - 30; exp = $now + 600
            vc = @{ type = @('DomainLinkageCredential'); credentialSubject = @{ id = $did; origin = 'https://did.example.test/' } }
        }
        $doc = @{ '@context' = 'https://identity.foundation/.well-known/did-configuration/v1' }
        Mock Invoke-WebRequest -ModuleName StaticWebApp {
            [pscustomobject]@{ StatusCode = 200; Content = ($doc | ConvertTo-Json -Depth 8 -Compress) }
        }
        function New-LinkFixture {
            $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($claims | ConvertTo-Json -Depth 8 -Compress))).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            "e30.$payload.fixture"
        }
    }
    It 'recognizes current matching <scenario> linkage among unrelated entries' -ForEach (@('legacy','v1') | ForEach-Object { @{ scenario = $_ } }) {
        if ($scenario -eq 'legacy') {
            $doc['@context'] = 'https://identity.foundation/.well-known/contexts/did-configuration-v0.0.jsonld'
            $claims.vc.credentialSubject.origin = 'https://did.example.test'
        }
        $doc.linked_dids = @('invalid', (New-LinkFixture))
        Test-VidHttpsJsonDocument $uri configuration $did | Should -BeTrue
    }
    It 'rejects matching claims retrieved at another hostname' {
        $doc.linked_dids = @((New-LinkFixture))
        Test-VidHttpsJsonDocument 'https://foreign.test/.well-known/did-configuration.json' configuration $did | Should -BeFalse
    }
    It 'rejects <scenario> linkage' -ForEach (@('null','empty','scalar','malformed','issuer','subject','id','origin','expired','future','type','context') | ForEach-Object { @{ scenario = $_ } }) {
        switch ($scenario) {
            issuer { $claims.iss = 'did:web:other.test' }
            subject { $claims.sub = 'did:web:other.test' }
            id { $claims.vc.credentialSubject.id = 'did:web:other.test' }
            origin { $claims.vc.credentialSubject.origin = 'https://did.example.test.evil.test/' }
            expired { $claims.exp = $now - 1 }
            future { $claims.nbf = $now + 60 }
            type { $claims.vc.type = @('OtherCredential') }
            context { $doc['@context'] = 'unsupported' }
        }
        $doc.linked_dids = @((New-LinkFixture))
        switch ($scenario) {
            null { $doc.linked_dids = $null }
            empty { $doc.linked_dids = @() }
            scalar { $doc.linked_dids = New-LinkFixture }
            malformed { $doc.linked_dids = @('unrelated') }
        }
        Test-VidHttpsJsonDocument $uri configuration $did | Should -BeFalse
    }
}

Describe 'Persisted validation types' {
    It 'rejects <label> on the initial and post-validation reads' -ForEach @(
        @{ label = 'string'; flag = 'True' }
        @{ label = 'number'; flag = 1 }
        @{ label = 'array'; flag = @($true) }
        @{ label = 'null'; flag = $null }
    ) {
        $requests = [Collections.Generic.List[string]]::new()
        $response = [pscustomobject]@{
            id = 'authority'; linkedDomainsVerified = $flag
            didModel = [pscustomobject]@{ did = 'did:web:did.example.test'; didDocumentStatus = 'published' }
        }
        $invoke = { param($request) $requests.Add($request.Method); $response }.GetNewClosure()
        {
            Invoke-VidWellKnownValidation -AuthorityId authority -ExpectedDid 'did:web:did.example.test' -AccessToken fixture -MaxValidationAttempts 1 -MaxPollAttempts 1 -RequestInvoker $invoke
        } | Should -Throw '*did not persist*'
        ($requests -join ',') | Should -Be 'GET,POST,GET'
    }
}

Describe 'Collection GET transport' {
    BeforeEach {
        $common = (Get-Module VerifiedId).NestedModules | Where-Object Name -eq Common
        $http = @{ status = 200; headers = @{}; body = @(); calls = 0 }
        & $common {
            param($fixture)
            $script:inventoryFixture = $fixture
            function script:Invoke-RestMethod {
                param($Method, $Uri, $Headers, $MaximumRedirection, $StatusCodeVariable, $ResponseHeadersVariable)
                $script:inventoryFixture.calls++
                if ($Method -ne 'GET' -or $MaximumRedirection -ne 0 -or
                    $Uri -ne 'https://verifiedid.did.msidentity.com/v1.0/verifiableCredentials/authorities') {
                    throw 'Unexpected request'
                }
                Set-Variable -Scope 1 -Name $StatusCodeVariable -Value $script:inventoryFixture.status
                Set-Variable -Scope 1 -Name $ResponseHeadersVariable -Value $script:inventoryFixture.headers
                return ,$script:inventoryFixture.body
            }
        } $http
    }
    AfterEach {
        & $common {
            Remove-Item Function:script:Invoke-RestMethod
            Remove-Variable inventoryFixture -Scope Script
        }
    }
    It 'preserves complete empty and singleton arrays through the request helpers' {
        @(Get-VidAuthorities -AccessToken fixture).Count | Should -Be 0
        $http.body = @([pscustomobject]@{
            id = 'one'; didModel = @{ did = 'did:web:did.example.test'; linkedDomainUrls = @('https://did.example.test') }
        })
        (Get-VidAuthorities -AccessToken fixture).id | Should -Be 'one'
        $http.calls | Should -Be 2
    }
    It 'stops on <case> without reading another page' -ForEach @(
        @{ case = 'partial content'; code = 206; metadata = @{} }
        @{ case = 'content range'; code = 200; metadata = @{ 'Content-Range' = 'items 0-1/3' } }
        @{ case = 'continuation header'; code = 200; metadata = @{ 'x-ms-continuation' = 'next' } }
        @{ case = 'link header'; code = 200; metadata = @{ Link = '<https://inventory.example.test/page2>; rel="next"' } }
    ) {
        $http.status = $code
        $http.headers = $metadata
        { Get-VidAuthorities -AccessToken fixture } | Should -Throw '*inventory HTTP response*'
        $http.calls | Should -Be 1
    }
}
