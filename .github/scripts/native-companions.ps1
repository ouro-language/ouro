# Compile additional test programs directly, with N3's own source collector.
# The transfer check repeats the assignment and image checks on another host.
param([Parameter(Mandatory)][ValidateRange(1,7)][int]$Group)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/native-anvil-observation.ps1"
. "$PSScriptRoot/native-client-inputs.ps1"
$assigned = & "$PSScriptRoot/native-groups.ps1" -Family companion -Group $Group
$env:PATH = ''
$seed = '_build/p8/ouro-native-build.exe'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$rows = [ordered]@{}
try {
    Lock-ClientFile $locks $seed
    if ((Get-FileHash -LiteralPath $seed).Hash -ne $env:P7_COMPILER_SHA256) { throw 'Unexpected N3' }
    New-Item -ItemType Directory _build/images | Out-Null
    foreach ($name in $assigned.Keys) {
        $entry = $assigned[$name]
        $image = "_build/images/$name.exe"
        $dir = Split-Path -Parent $image
        if (!(Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory $dir | Out-Null }
        if (Test-Path -LiteralPath $image) { throw "Stale image for $name" }
        Write-Host "Compiling $entry"
        & $seed $entry $image 1> "$image.stdout" 2> "$image.stderr"
        if ($LASTEXITCODE -ne 0) { throw "Failed to compile $entry with N3" }
        Confirm-Bytes "$image.stdout" ($image + "`n")
        Confirm-Bytes "$image.stderr" ''
        Lock-ClientFile $locks $image
        $rows.Add($name, [ordered]@{
            revision = $env:GITHUB_SHA
            compiler = $env:P7_COMPILER_SHA256
            entry = $entry
            sha256 = (Get-FileHash -LiteralPath $image).Hash
        })
    }
    if ((Get-FileHash -LiteralPath $seed).Hash -ne $env:P7_COMPILER_SHA256) { throw 'N3 changed' }
    $rows | ConvertTo-Json | Set-Content _build/images/companions.json -Encoding utf8NoBOM
} finally {
    foreach ($file in $locks) { $file.Dispose() }
}
