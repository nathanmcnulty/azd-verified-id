BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\scripts\VerifiedId.psm1') -Force -DisableNameChecking
    $contract = [pscustomobject]@{
        id = 'contract-id'
        name = 'Verified employee'
        manifestUrl = 'https://verifiedid.did.msidentity.com/v1.0/tenants/tenant/verifiableCredentials/contracts/contract-id/manifest'
        rules = [pscustomobject]@{ vc = [pscustomobject]@{ type = @('VerifiedEmployee') } }
        displays = @([pscustomobject]@{ locale = 'en-US' })
    }
    $rules = $contract.rules
    $display = $contract.displays[0]
}

Describe 'VerifiedEmployee Admin API behavior' {
    It 'returns an existing contract without creating or updating it' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $invoker = {
            param($request)
            $requests.Add($request)
            [pscustomobject]@{ value = @([pscustomobject]@{
                id = 'contract-id'; name = 'Verified employee'
                manifestUrl = 'https://verifiedid.did.msidentity.com/v1.0/tenants/tenant/verifiableCredentials/contracts/contract-id/manifest'
                rules = [pscustomobject]@{ vc = [pscustomobject]@{ type = @('VerifiedEmployee') } }
            }) }
        }.GetNewClosure()

        $result = New-VidVerifiedEmployeeContract -AuthorityId 'authority-id' -Rules $rules -Display $display `
            -AccessToken 'token' -RequestInvoker $invoker

        $result.id | Should -Be 'contract-id'
        @($requests | Where-Object Method -EQ 'GET').Count | Should -Be 1
        @($requests | Where-Object Method -In @('POST', 'PATCH')).Count | Should -Be 0
    }

    It 'creates a missing contract once with rules and a display array' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $invoker = {
            param($request)
            $requests.Add($request)
            if ($request.Method -eq 'GET') { return [pscustomobject]@{ value = @() } }
            return [pscustomobject]@{
                id = 'contract-id'; name = 'Verified employee'
                manifestUrl = 'https://verifiedid.did.msidentity.com/v1.0/tenants/tenant/verifiableCredentials/contracts/contract-id/manifest'
                rules = [pscustomobject]@{ vc = [pscustomobject]@{ type = @('VerifiedEmployee') } }
            }
        }.GetNewClosure()

        $result = New-VidVerifiedEmployeeContract -AuthorityId 'authority-id' -Rules $rules -Display $display `
            -AccessToken 'token' -RequestInvoker $invoker

        $result.id | Should -Be 'contract-id'
        $post = @($requests | Where-Object Method -EQ 'POST')
        $post.Count | Should -Be 1
        $post[0].Path | Should -Be '/v1.0/verifiableCredentials/authorities/authority-id/contracts'
        $post[0].Body.rules | Should -Be $rules
        @($post[0].Body.displays).Count | Should -Be 1
        @($requests | Where-Object Method -EQ 'PATCH').Count | Should -Be 0
    }

    It 'recovers when contract creation succeeds but the POST response is lost' {
        $state = [pscustomobject]@{ GetCount = 0 }
        $invoker = {
            param($request)
            if ($request.Method -eq 'POST') { throw 'Connection closed after request.' }
            $state.GetCount++
            if ($state.GetCount -eq 1) { return [pscustomobject]@{ value = @() } }
            return [pscustomobject]@{ value = @([pscustomobject]@{
                id = 'contract-id'; name = 'Verified employee'
                manifestUrl = 'https://verifiedid.did.msidentity.com/v1.0/tenants/tenant/verifiableCredentials/contracts/contract-id/manifest'
                rules = [pscustomobject]@{ vc = [pscustomobject]@{ type = @('VerifiedEmployee') } }
            }) }
        }.GetNewClosure()

        $result = New-VidVerifiedEmployeeContract -AuthorityId 'authority-id' -Rules $rules -Display $display `
            -AccessToken 'token' -RequestInvoker $invoker

        $result.id | Should -Be 'contract-id'
    }

    It 'does not replace an existing My Account contract list' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $invoker = { param($request) $requests.Add($request); [pscustomobject]@{ contractIdsEnabled = @('existing-id', 'contract-id') } }.GetNewClosure()

        $result = Enable-VidMyAccountContract -ContractId 'contract-id' -AccessToken 'token' -RequestInvoker $invoker

        $result.Changed | Should -BeFalse
        @($requests | Where-Object Method -EQ 'GET').Count | Should -Be 1
        @($requests | Where-Object Method -EQ 'POST').Count | Should -Be 0
    }

    It 'additively enables My Account and verifies existing IDs remain' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $state = [pscustomobject]@{ GetCount = 0 }
        $invoker = {
            param($request)
            $requests.Add($request)
            if ($request.Method -eq 'POST') { return $null }
            $state.GetCount++
            if ($state.GetCount -eq 1) { return [pscustomobject]@{ contractIdsEnabled = @('existing-id') } }
            return [pscustomobject]@{ contractIdsEnabled = @('existing-id', 'contract-id') }
        }.GetNewClosure()

        $result = Enable-VidMyAccountContract -ContractId 'contract-id' -AccessToken 'token' -RequestInvoker $invoker

        $result.Changed | Should -BeTrue
        $result.ContractIdsEnabled | Should -Contain 'existing-id'
        $result.ContractIdsEnabled | Should -Contain 'contract-id'
        $post = @($requests | Where-Object Method -EQ 'POST')
        $post.Count | Should -Be 1
        $post[0].Body.contractIdsEnabled | Should -Contain 'existing-id'
        $post[0].Body.contractIdsEnabled | Should -Contain 'contract-id'
    }

    It 'fails when My Account drops a previously enabled contract' {
        $state = [pscustomobject]@{ GetCount = 0 }
        $invoker = {
            param($request)
            if ($request.Method -eq 'POST') { return $null }
            $state.GetCount++
            if ($state.GetCount -eq 1) { return [pscustomobject]@{ contractIdsEnabled = @('existing-id') } }
            return [pscustomobject]@{ contractIdsEnabled = @('contract-id') }
        }.GetNewClosure()

        { Enable-VidMyAccountContract -ContractId 'contract-id' -AccessToken 'token' -RequestInvoker $invoker } | Should -Throw
    }
}

Describe 'VerifiedEmployee manifest behavior' {
    It 'validates the contract, authority, issuance model, and logo' {
        $headerJson = '{"alg":"ES256","kid":"did:web:did.example.com#key-1"}'
        $payloadJson = '{"iss":"did:web:did.example.com","id":"contract-id","input":{"issuer":"did:web:did.example.com","attestations":{"accessTokens":[{"oboScope":"User.Read.All"}]}},"vcTypes":["VerifiableCredential","VerifiedEmployee"],"display":{"card":{"logo":{"uri":"https://example.com/logo.png"}}}}'
        $encode = {
            param([string]$Value)
            [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Value)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        }
        $token = "$(& $encode $headerJson).$(& $encode $payloadJson).signature"
        $fetcher = { param($uri) [pscustomobject]@{ token = $token } }.GetNewClosure()
        $manifestContract = [pscustomobject]@{
            id = 'contract-id'
            manifestUrl = 'https://verifiedid.did.msidentity.com/v1.0/tenants/tenant/verifiableCredentials/contracts/contract-id/manifest'
        }

        $result = Assert-VidVerifiedEmployeeManifest -Contract $manifestContract -ExpectedDid 'did:web:did.example.com' `
            -ExpectedLogoUri 'https://example.com/logo.png' -ManifestFetcher $fetcher

        $result.id | Should -Be 'contract-id'
    }
}

Describe 'Linked-domain verification behavior' {
    It 'does not refresh an authority whose persisted verification is ready' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $invoker = {
            param($request)
            $requests.Add($request)
            [pscustomobject]@{
                id = 'authority-id'; linkedDomainsVerified = $true
                didModel = [pscustomobject]@{ did = 'did:web:did.example.com'; didDocumentStatus = 'published' }
            }
        }.GetNewClosure()

        $result = Invoke-VidWellKnownValidation -AuthorityId 'authority-id' -ExpectedDid 'did:web:did.example.com' `
            -AccessToken 'token' -RequestInvoker $invoker -DelayInvoker {}

        $result.linkedDomainsVerified | Should -BeTrue
        @($requests | Where-Object Method -EQ 'GET').Count | Should -Be 1
        @($requests | Where-Object Method -EQ 'POST').Count | Should -Be 0
    }

    It 'polls until domain verification is persisted after refresh' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $state = [pscustomobject]@{ GetCount = 0 }
        $invoker = {
            param($request)
            $requests.Add($request)
            if ($request.Method -eq 'POST') { return $null }
            $state.GetCount++
            return [pscustomobject]@{
                id = 'authority-id'; linkedDomainsVerified = ($state.GetCount -ge 3)
                didModel = [pscustomobject]@{ did = 'did:web:did.example.com'; didDocumentStatus = 'published' }
            }
        }.GetNewClosure()

        $result = Invoke-VidWellKnownValidation -AuthorityId 'authority-id' -ExpectedDid 'did:web:did.example.com' `
            -AccessToken 'token' -RequestInvoker $invoker -DelayInvoker {}

        $result.linkedDomainsVerified | Should -BeTrue
        @($requests | Where-Object Method -EQ 'POST').Count | Should -Be 1
        @($requests | Where-Object Method -EQ 'GET').Count | Should -Be 3
    }

    It 'fails instead of reporting completion while verification remains unreplicated' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $invoker = {
            param($request)
            $requests.Add($request)
            if ($request.Method -eq 'GET') {
                [pscustomobject]@{
                    id = 'authority-id'; linkedDomainsVerified = $false
                    didModel = [pscustomobject]@{ did = 'did:web:did.example.com'; didDocumentStatus = 'published' }
                }
            }
        }.GetNewClosure()

        {
            Invoke-VidWellKnownValidation -AuthorityId 'authority-id' -ExpectedDid 'did:web:did.example.com' `
                -AccessToken 'token' -MaxValidationAttempts 2 -MaxPollAttempts 2 -RequestInvoker $invoker -DelayInvoker {}
        } | Should -Throw

        @($requests | Where-Object Method -EQ 'POST').Count | Should -Be 2
        @($requests | Where-Object Method -EQ 'GET').Count | Should -Be 5
    }
}

Describe 'Tenant opt-out behavior' {
    It 'polls until every authority is absent' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $state = [pscustomobject]@{ GetCount = 0 }
        $invoker = {
            param($request)
            $requests.Add($request)
            if ($request.Method -eq 'POST') { return $null }
            if ($request.Path -like '*/organizationSettings/myAccount') { return [pscustomobject]@{ contractIdsEnabled = @() } }
            $state.GetCount++
            if ($state.GetCount -lt 3) { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'authority-id' }) } }
            return [pscustomobject]@{ value = @() }
        }.GetNewClosure()

        Invoke-VidTenantOptOut -AccessToken 'token' -RequestInvoker $invoker -DelayInvoker {}

        @($requests | Where-Object Method -EQ 'POST').Count | Should -Be 2
        @($requests | Where-Object Method -EQ 'GET').Count | Should -Be 4
    }

    It 'fails instead of clearing state while authorities remain visible' {
        $invoker = {
            param($request)
            if ($request.Method -eq 'GET' -and $request.Path -like '*/organizationSettings/myAccount') {
                return [pscustomobject]@{ contractIdsEnabled = @() }
            }
            if ($request.Method -eq 'GET') { [pscustomobject]@{ value = @([pscustomobject]@{ id = 'authority-id' }) } }
        }

        { Invoke-VidTenantOptOut -AccessToken 'token' -MaxPollAttempts 2 -RequestInvoker $invoker -DelayInvoker {} } | Should -Throw
    }

    It 'fails before opt-out when My Account contract IDs cannot be cleared' {
        $requests = [Collections.Generic.List[hashtable]]::new()
        $invoker = {
            param($request)
            $requests.Add($request)
            if ($request.Method -eq 'GET') { [pscustomobject]@{ contractIdsEnabled = @('stale-contract') } }
        }.GetNewClosure()

        { Invoke-VidTenantOptOut -AccessToken 'token' -RequestInvoker $invoker -DelayInvoker {} } | Should -Throw

        @($requests | Where-Object Path -EQ '/v1.0/verifiableCredentials/optout').Count | Should -Be 0
    }
}

Describe 'Complete inventory required for absence' {
    It 'recognizes an existing scalar contract type on a complete page' {
        $invoker = {
            param($request)
            if ($request.Method -ne 'GET') { throw 'Unexpected write' }
            [pscustomobject]@{ value = @([pscustomobject]@{ id = 'existing'; rules = @{ vc = @{ type = 'VerifiedEmployee' } } }) }
        }
        (New-VidVerifiedEmployeeContract -AuthorityId authority -AccessToken fixture -Rules @{} -Display @{} -RequestInvoker $invoker).id |
            Should -Be 'existing'
    }
    It 'does not create a credential on an incomplete contract page' {
        $calls = [Collections.Generic.List[string]]::new()
        $invoker = {
            param($request)
            $calls.Add($request.Method)
            [pscustomobject]@{ value = @(); nextLink = 'next' }
        }.GetNewClosure()
        { New-VidVerifiedEmployeeContract -AuthorityId authority -AccessToken fixture -Rules @{} -Display @{} -RequestInvoker $invoker } | Should -Throw '*inventory*'
        ($calls -join ',') | Should -Be 'GET'
    }
    It 'does not confirm absence on <case>' -ForEach @(
        @{ case = 'empty first page'; response = [pscustomobject]@{ value = @(); '@odata.nextLink' = 'next' } }
        @{ case = 'null'; response = $null }
        @{ case = 'invalid shape'; response = [pscustomobject]@{ value = '' } }
        @{ case = 'error'; response = [pscustomobject]@{ value = @(); error = 'failed' } }
    ) {
        $invoker = {
            param($request)
            if ($request.Method -eq 'POST') { return }
            if ($request.Path -like '*/myAccount') { return [pscustomobject]@{ contractIdsEnabled = @() } }
            return $response
        }.GetNewClosure()
        { Invoke-VidTenantOptOut -AccessToken fixture -RequestInvoker $invoker -DelayInvoker {} -MaxPollAttempts 1 } | Should -Throw '*inventory*'
    }
    It 'does not convert a failed inventory GET into confirmation' {
        Mock Get-VidHttpStatusCode -ModuleName VerifiedIdAdmin { 404 }
        $invoker = {
            param($request)
            if ($request.Method -eq 'POST') { return }
            if ($request.Path -like '*/myAccount') { return [pscustomobject]@{ contractIdsEnabled = @() } }
            throw 'Inventory unavailable'
        }
        { Invoke-VidTenantOptOut -AccessToken fixture -RequestInvoker $invoker -DelayInvoker {} } | Should -Throw '*Inventory unavailable*'
    }
}
