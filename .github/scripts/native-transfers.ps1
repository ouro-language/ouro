# Validate every group and its original assignment before copying any file.
param([Parameter(Mandatory)][ValidateSet('tool','client','companion')][string]$Family)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/native-client-inputs.ps1"

function Read-TransferRows([string] $Text) {
    $rows = ConvertFrom-ClientObject $Text
    foreach ($name in $rows.psbase.Keys) {
        $row = $rows[$name]
        if ($row -isnot [Collections.IDictionary] -or $row.psbase.Count -ne 4) {
            throw "$Family transfer mismatch for $name"
        }
        foreach ($field in 'revision','compiler','entry','sha256') {
            if ($row.psbase.Keys -cnotcontains $field -or $row[$field] -isnot [string]) {
                throw "$Family transfer mismatch for $name"
            }
        }
    }
    return $rows
}

function Test-TransferRows {
    $valid = '{"tool":{"revision":"r","compiler":"c","entry":"src","sha256":"d"}}'
    $null = Read-TransferRows $valid
    $invalid = @(
        ('{"tool":{},' + $valid.Substring(1))
        $valid.Replace('"compiler":','"compiler":"bad","compiler":')
        $valid.Replace('"entry":','"entr\u0079":"bad","entry":')
        ('[' + $valid + ']')
        $valid.Replace('"entry":','"extra":"unused","entry":')
        $valid.Replace('"entry":','"ENTRY":')
        $valid.Replace('"d"','null')
    )
    foreach ($text in $invalid) {
        try { $null = Read-TransferRows $text } catch { continue }
        throw 'Accepted a malformed image transfer'
    }
}

Test-TransferRows
$count = if ($Family -eq 'client') { 20 } elseif ($Family -eq 'tool') { 8 } else { 7 }
$root = "_build/${Family}s"
$shards = @(Get-ChildItem -LiteralPath $root -Directory -Force)
if ($shards.Count -ne $count) { throw "Incomplete $Family transfer" }
$received = @{}
foreach ($group in 1..$count) {
    $dir = "$root/$Family-$group"
    $assigned = & "$PSScriptRoot/native-groups.ps1" -Family $Family -Group $group
    $receipt = "$dir/$($Family)s.json"
    $rows = Read-TransferRows ([Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($receipt)))
    $images = @(Get-ChildItem -LiteralPath $dir -File -Recurse -Filter *.exe -Force)
    if ($images.Count -ne $assigned.Count -or $rows -isnot [Collections.IDictionary] -or
        $rows.psbase.Count -ne $assigned.Count) {
        throw "Unexpected images in $Family group $group"
    }
    $base = (Get-Item -LiteralPath $dir).FullName
    $paths = @($images | ForEach-Object {
        [IO.Path]::GetRelativePath($base, $_.FullName).Replace('\','/')
    })
    foreach ($name in $assigned.Keys) {
        $file = "$dir/$name.exe"
        $row = $rows[$name]
        if ($paths -cnotcontains "$name.exe" -or $rows.psbase.Keys -cnotcontains $name -or
            $row.revision -cne $env:GITHUB_SHA -or $row.compiler -cne $env:P7_COMPILER_SHA256 -or
            $row.entry -cne $assigned[$name] -or $row.sha256 -cne (Get-FileHash -LiteralPath $file).Hash) {
            throw "$Family transfer mismatch for $name"
        }
        $received.Add($name, $file)
    }
}
return $received
