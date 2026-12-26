#Requires -Version 7.6

# A collection must arrive in one complete response. Never follow a continuation
# with the caller's credentials or infer absence from an incomplete page.
function Invoke-InventoryGet {
    param([hashtable]$Parameters)

    $status = $headers = $null
    $body = Invoke-RestMethod @Parameters -StatusCodeVariable status -ResponseHeadersVariable headers
    $incomplete = '^(Content-Range|Link)$|continuation|next[-_]?(page|link|token)|partial|truncated|has[-_]?more'
    if ($status -ne 200 -or $null -eq $headers -or @($headers.Keys -match $incomplete).Count) {
        throw 'Incomplete inventory HTTP response. Reconcile before proceeding.'
    }
    # Preserve a bare JSON array, including the empty and singleton cases.
    return ,$body
}

function Get-CompleteInventory {
    param(
        [AllowNull()][object]$Response,
        [ValidateSet('Authority', 'Contract', 'Presence')][string]$Kind
    )

    $failure = "Incomplete or malformed $Kind inventory. Reconcile before proceeding."
    if ($Response -is [array]) {
        $items = $Response
    } elseif ($Response -is [pscustomobject] -and $null -ne $Response.PSObject.Properties['value'] -and
        $Response.value -is [array]) {
        $items = $Response.value
        # Accept only known collection metadata. This also rejects errors and
        # continuation fields even when a page contains a plausible match.
        foreach ($property in $Response.PSObject.Properties) {
            switch -CaseSensitive ($property.Name) {
                'value' { }
                '@odata.context' {
                    if ($property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($property.Value)) { throw $failure }
                }
                { $_ -cin @('count', '@odata.count', 'totalCount') } {
                    if (($property.Value -isnot [int] -and $property.Value -isnot [long]) -or
                        $property.Value -ne $items.Length) { throw $failure }
                }
                default { throw $failure }
            }
        }
    } else { throw $failure }

    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $items) {
        if ($item -isnot [pscustomobject] -or $null -eq $item.PSObject.Properties['id'] -or
            $item.id -isnot [string] -or $item.id -cnotmatch '\A[a-zA-Z0-9-]{1,128}\z' -or
            -not $ids.Add($item.id) -or $null -ne $item.PSObject.Properties['error']) { throw $failure }

        # ID-only results suffice to prove that something remains during opt-out.
        if ($Kind -eq 'Presence') { continue }
        if ($Kind -eq 'Contract') {
            if ($null -eq $item.PSObject.Properties['rules']) { throw $failure }
            $types = @($item.rules.vc.type)
            if ($types.Count -eq 0) { throw $failure }
            foreach ($type in $types) {
                if ($type -isnot [string] -or [string]::IsNullOrWhiteSpace($type)) { throw $failure }
            }
            continue
        }

        if ($null -eq $item.PSObject.Properties['didModel']) { throw $failure }
        $model = $item.didModel
        if (($model -isnot [pscustomobject] -and $model -isnot [Collections.IDictionary]) -or
            $model.did -isnot [string] -or $model.did -cnotmatch '\Adid:[a-z0-9]+:\S+\z' -or
            $model.linkedDomainUrls -isnot [array]) { throw $failure }
        foreach ($url in $model.linkedDomainUrls) {
            $origin = $null
            if ($url -isnot [string] -or -not [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$origin) -or
                $origin.Scheme -ne 'https' -or $origin.UserInfo -or $origin.PathAndQuery -ne '/' -or $origin.Fragment) {
                throw $failure
            }
        }
    }
    # Validate every item before emitting anything to a pipeline.
    return $items
}
