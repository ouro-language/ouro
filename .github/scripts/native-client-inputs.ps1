# Hold the read handles until the caller has checked the result. Both the
# policy and the worker images must stay unchanged during native execution.
function Lock-ClientFile([Collections.Generic.List[IO.FileStream]] $Locks, [string] $File) {
    $item = Get-Item -LiteralPath $File -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe client input $File"
    }
    $Locks.Add([IO.File]::OpenRead($item.FullName))
}

function Confirm-ClientInputs([Collections.Generic.List[IO.FileStream]] $Locks, [string[]] $Programs, [string] $Policy) {
    $receipt = '_build/receipts.json'
    foreach ($file in $Programs + @($Policy, $receipt)) { Lock-ClientFile $Locks $file }
    if ((Get-FileHash $receipt).Hash -cne $env:EXPECTED) { throw 'Assembly receipt changed' }
    $images = Get-Content $receipt -Raw | ConvertFrom-Json
    foreach ($file in $Programs) {
        $rows = @($images | Where-Object { $_.path.Replace('\','/') -ceq $file })
        if ($rows.Count -ne 1 -or $rows[0].hash -cne (Get-FileHash $file).Hash) {
            throw "Missing or changed client image $file"
        }
    }
}

# ConvertFrom-Json alone silently collapses duplicate property names.
function Assert-DistinctKeys([Text.Json.JsonElement] $Value) {
    if ($Value.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($property in $Value.EnumerateObject()) {
            if (!$names.Add($property.Name)) { throw 'Duplicate generated report property' }
            Assert-DistinctKeys $property.Value
        }
    } elseif ($Value.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Value.EnumerateArray()) { Assert-DistinctKeys $item }
    }
}

function ConvertFrom-ClientObject([string] $Text) {
    $json = [Text.Json.JsonDocument]::Parse($Text)
    try {
        if ($json.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object) { throw 'Expected a JSON object' }
        Assert-DistinctKeys $json.RootElement
    } finally { $json.Dispose() }
    $Text | ConvertFrom-Json -AsHashtable -NoEnumerate
}
