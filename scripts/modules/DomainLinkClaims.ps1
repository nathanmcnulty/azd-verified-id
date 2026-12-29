#Requires -Version 7.6
function ConvertFrom-VidStatusJwt {
    param([Parameter(Mandatory)][string]$Value)
    $parts = $Value.Split('.')
    if ($parts.Count -ne 3 -or $parts[1].Length -gt 65536) { throw 'Invalid compact token.' }
    $part = $parts[1].Replace('-', '+').Replace('_', '/')
    $part = $part.PadRight($part.Length + ((4 - $part.Length % 4) % 4), '=')
    $json = [Text.UTF8Encoding]::new($false, $true).GetString([Convert]::FromBase64String($part))
    $options = [System.Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $document = [System.Text.Json.JsonDocument]::Parse($json, $options)
    try {
        if ($document.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { throw 'Invalid token payload.' }
        $json | ConvertFrom-Json -AsHashtable -NoEnumerate
    } finally { $document.Dispose() }
}

function Test-VidStatusTokenTime {
    param($Expires, $NotBefore, [long]$Now)
    return ($Expires -is [long] -or $Expires -is [int]) -and
        ($NotBefore -is [long] -or $NotBefore -is [int]) -and
        $Expires -gt $Now -and $NotBefore -le $Now
}

# This observes current claims only. Service verification is a separate gate.
function Test-DomainLinkClaims {
    param($Document, [string]$Did, [string]$Origin, [long]$NowSeconds)

    $contexts = @($Document.'@context')
    # Entra generates the legacy context documented by its admin API.
    $supportedContext = $contexts.Where({
        $_ -is [string] -and (
            [string]::Equals($_, 'https://identity.foundation/.well-known/did-configuration/v1', [StringComparison]::Ordinal) -or
            [string]::Equals($_, 'https://identity.foundation/.well-known/contexts/did-configuration-v0.0.jsonld', [StringComparison]::Ordinal))
    }, 'First').Count -gt 0
    if (-not $supportedContext -or $Document.linked_dids -isnot [array]) { return $false }
    foreach ($credential in $Document.linked_dids) {
        if ($credential -isnot [string]) { continue }
        try {
            $claims = ConvertFrom-VidStatusJwt $credential
            if ($claims.vc -isnot [System.Collections.IDictionary]) { continue }
            $subject = $claims.vc.credentialSubject
            if ($subject -isnot [System.Collections.IDictionary]) { continue }
            if ($claims.iss -is [string] -and [string]::Equals($claims.iss, $Did, [StringComparison]::Ordinal) -and
                $claims.sub -is [string] -and [string]::Equals($claims.sub, $Did, [StringComparison]::Ordinal) -and
                $subject.id -is [string] -and [string]::Equals($subject.id, $Did, [StringComparison]::Ordinal) -and
                $subject.origin -is [string] -and (
                    [string]::Equals($subject.origin, $Origin, [StringComparison]::OrdinalIgnoreCase) -or
                    [string]::Equals($subject.origin, "$Origin/", [StringComparison]::OrdinalIgnoreCase)) -and
                @($claims.vc.type).Where({
                    $_ -is [string] -and [string]::Equals($_, 'DomainLinkageCredential', [StringComparison]::Ordinal)
                }, 'First').Count -gt 0 -and
                (Test-VidStatusTokenTime $claims.exp $claims.nbf $NowSeconds)) {
                return $true
            }
        } catch { }
    }
    return $false
}
