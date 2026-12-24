# Validate every group and its original assignment before copying any file.
param([Parameter(Mandatory)][ValidateSet('tool','client')][string]$Family)
$ErrorActionPreference = 'Stop'
$count = if ($Family -eq 'tool') { 7 } else { 20 }
$root = "_build/${Family}s"
$shards = @(Get-ChildItem -LiteralPath $root -Directory)
if ($shards.Count -ne $count) { throw "Incomplete $Family transfer" }
$received = @{}
foreach ($group in 1..$count) {
    $dir = "$root/$Family-$group"
    $assigned = & "$PSScriptRoot/native-groups.ps1" -Family $Family -Group $group
    $rows = Get-Content -LiteralPath "$dir/${Family}s.json" -Raw | ConvertFrom-Json -AsHashtable
    $images = @(Get-ChildItem -LiteralPath $dir -File -Recurse -Filter *.exe)
    if ($images.Count -ne $assigned.Count -or $rows -isnot [Collections.IDictionary] -or
        $rows.Count -ne $assigned.Count) {
        throw "Unexpected images in $Family group $group"
    }
    foreach ($name in $assigned.Keys) {
        $file = "$dir/$name.exe"
        $row = $rows[$name]
        if ($row -isnot [Collections.IDictionary] -or $row.revision -isnot [string] -or
            $row.compiler -isnot [string] -or $row.entry -isnot [string] -or $row.sha256 -isnot [string] -or
            $row.revision -cne $env:GITHUB_SHA -or $row.compiler -cne $env:P7_COMPILER_SHA256 -or
            $row.entry -cne $assigned[$name] -or $row.sha256 -cne (Get-FileHash -LiteralPath $file).Hash) {
            throw "$Family transfer mismatch for $name"
        }
        $received.Add($name, $file)
    }
}
return $received
