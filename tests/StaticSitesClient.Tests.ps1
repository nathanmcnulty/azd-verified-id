BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/modules/StaticWebApp.psm1') -Force
}

Describe 'Pinned StaticSitesClient acquisition' {
    It 'selects the reviewed build and hash for each supported platform' {
        $expected = @{
            'win-x64' = '0f48b9c6a238ee166eafe7dd9afec603a2b236f41625f4dd2b5a3e4117b6e602'
            'linux-x64' = '38108a93c2f2386114379516cfd798a5498e7390a523e52e5affb566dfe16446'
            'osx-x64' = '33996116208d0e39cec5ba559fcc63273b4f6463fd163265abd1b173767876b9'
        }
        foreach ($platform in $expected.Keys) {
            $release = Get-VidStaticSitesClientRelease -Platform $platform
            $release.buildId | Should -BeExactly '9c31012ec256eea5bd193b0ce58ab25c1d469209'
            $release.sha | Should -BeExactly $expected[$platform]
            $release.url | Should -Match "/downloads/$($release.buildId)/"
        }
    }

    It 'rejects an unsupported platform before attempting a download' {
        Mock Invoke-WebRequest { throw 'Network must not be used.' } -ModuleName StaticWebApp
        { Get-VidStaticSitesClient -Platform 'linux-arm64' -CacheRoot (Join-Path $TestDrive 'unsupported') } |
            Should -Throw "*No pinned StaticSitesClient binary for 'linux-arm64'*"
        Should -Invoke Invoke-WebRequest -ModuleName StaticWebApp -Times 0
    }

    It 'uses a cached binary only when its hash matches the lock' {
        $release = Get-VidStaticSitesClientRelease -Platform 'win-x64'
        $cacheRoot = Join-Path $TestDrive 'valid-cache'
        $releaseRoot = Join-Path $cacheRoot $release.buildId
        [IO.Directory]::CreateDirectory($releaseRoot) | Out-Null
        $binaryPath = Join-Path $releaseRoot 'StaticSitesClient.exe'
        'test cache bytes' | Set-Content -LiteralPath $binaryPath
        Mock Get-FileHash { [pscustomobject]@{ Hash = '0f48b9c6a238ee166eafe7dd9afec603a2b236f41625f4dd2b5a3e4117b6e602' } } -ModuleName StaticWebApp
        Mock Invoke-WebRequest { throw 'Network must not be used for a matching cache entry.' } -ModuleName StaticWebApp

        (Get-VidStaticSitesClient -Platform 'win-x64' -CacheRoot $cacheRoot) | Should -BeExactly $binaryPath
        Should -Invoke Invoke-WebRequest -ModuleName StaticWebApp -Times 0
    }

    It 'rejects a corrupt cached binary and a corrupt replacement without returning an executable' {
        $release = Get-VidStaticSitesClientRelease -Platform 'win-x64'
        $cacheRoot = Join-Path $TestDrive 'corrupt-cache'
        $releaseRoot = Join-Path $cacheRoot $release.buildId
        [IO.Directory]::CreateDirectory($releaseRoot) | Out-Null
        $binaryPath = Join-Path $releaseRoot 'StaticSitesClient.exe'
        'old bytes' | Set-Content -LiteralPath $binaryPath
        Mock Invoke-WebRequest {
            param($Uri, $OutFile)
            'new untrusted bytes' | Set-Content -LiteralPath $OutFile
        } -ModuleName StaticWebApp

        { Get-VidStaticSitesClient -Platform 'win-x64' -CacheRoot $cacheRoot } | Should -Throw '*checksum validation failed*'
        Should -Invoke Invoke-WebRequest -ModuleName StaticWebApp -Times 1
        Test-Path -LiteralPath $binaryPath | Should -BeFalse
    }
}
