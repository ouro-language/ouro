# Invoke the checked Ouro supervisor and independently account for every
# result and stream. The enclosing job has already verified the PE receipts.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$env:OURO_ROOT = $PWD.Path
$env:OURO_REPRODUCIBLE = '1'
$program = '_build/bin/ouro-suite-clippy-precision.exe'
$worker = '_build/bin/ouro-clippy-structural.exe'
$manifest = 'tests/clippy_semantic/cases.json'
$registry = 'quality/clippy_grade_rules.json'
$receipt = '_build/receipts.json'
$inputs = $program, $worker, $manifest, $registry, $receipt
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = @{}
$log = '_build/results/clippy-precision'
$out = '_build/clippy-precision'

function Assert-PrecisionStream([string] $File, [string] $Expected) {
    $text = [Text.Encoding]::UTF8.GetBytes($Expected)
    if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($File)) -cne [Convert]::ToBase64String($text)) {
        throw "Unexpected precision output in $File"
    }
}

if ((Test-Path $out) -or (Test-Path $log)) { throw 'Stale precision workspace' }
New-Item $log -ItemType Directory | Out-Null
try {
    foreach ($path in $inputs) {
        $locks.Add([IO.File]::OpenRead($path))
        $hashes[$path] = (Get-FileHash $path -Algorithm SHA256).Hash
    }
    if ($hashes[$receipt] -cne $env:EXPECTED) { throw 'Clippy precision receipt changed' }
    $items = @(Get-Content $receipt -Raw | ConvertFrom-Json | ForEach-Object { $_ })
    foreach ($image in $program, $worker) {
        $row = @($items | Where-Object { $_.path.Replace('\','/') -ceq $image })
        if ($row.Count -ne 1 -or $hashes[$image] -cne $row[0].hash) {
            throw "Precision image missing or changed $image"
        }
    }
    $catalog = Get-Content -LiteralPath $manifest -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
    if ($catalog.kind -cne 'ouro.clippy-semantic-precision.v1' -or
        $catalog.cases -isnot [array] -or $catalog.cases.Count -ne 270) { throw 'Invalid precision inventory' }
    $batches = [ordered]@{
        'semantic-precision' = @($catalog.cases | ForEach-Object { $_.path })
        'alias-scope/semantic-precision' = @('qualified.ouro', 'selected.ouro', 'selected-hidden.ouro',
            'missing-member.ouro', 'transitive.ouro', 'unknown-alias.ouro')
        'runtime-imports/actual/semantic-precision' = @('runtime/managed.ouro', 'runtime/platform/windows_clock.ouro')
        'runtime-imports/fixtures/semantic-precision' = @('runtime/valid.ouro', 'runtime/unresolved.ouro', 'runtime/missing.ouro')
    }
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log/invalid" -ExitCode 2 `
        -Words @('--out', '_build/../invalid') `
        -StderrText "usage: native_clippy_precision --self-test | [--precision-only | --runtime-imports-only] --out _build/NEW_DIR`n"
    & $program --self-test 1> "$log/model.log" 2> "$log/model.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log/model.err").Length) { throw 'Precision model failed' }
    Assert-PrecisionStream "$log/model.log" "NATIVE_CLIPPY_PRECISION_SELFTEST: PASS cases=281`n"
    if (Test-Path $out) { throw 'Unexpected precision output before the live run' }
    & $program --out $out 1> "$log/live.log" 2> "$log/live.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log/live.err").Length) { throw 'Precision worker tests failed' }
    $lines = foreach ($group in $batches.Keys) {
        $files = $batches[$group]
        $dir = "$out/$group"
        $data = Get-Content -LiteralPath "$dir/results.json" -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        if ($data.pass -isnot [bool] -or !$data.pass -or $data.cases -isnot [array] -or
            $data.cases.Count -ne $files.Count -or @(Get-ChildItem -LiteralPath $dir -Force).Count -ne (1 + 2 * $files.Count)) {
            throw "Incomplete precision report $group"
        }
        for ($i = 0; $i -lt $files.Count; $i++) {
            $row = $data.cases[$i]
            $name = [IO.Path]::GetFileNameWithoutExtension($files[$i])
            if ($row.path -isnot [string] -or !$row.path.Equals($files[$i], [StringComparison]::Ordinal) -or
                $row.pass -isnot [bool] -or !$row.pass -or $row.failure -isnot [string] -or $row.failure.Length -or
                $row.codes -isnot [array]) { throw "Invalid precision row $name" }
            $expected = if ($group -ceq 'semantic-precision') { $catalog.cases[$i].codes }
            $want = @($expected | Where-Object { $null -ne $_ } | Sort-Object -CaseSensitive)
            $got = @($row.codes | Sort-Object -CaseSensitive)
            if ($want.Count -ne $got.Count) { throw "Wrong proof count for $name" }
            for ($n = 0; $n -lt $got.Count; $n++) {
                if ($got[$n] -isnot [string] -or !$got[$n].Equals($want[$n], [StringComparison]::Ordinal)) {
                    throw "Wrong proof for $name"
                }
            }
            $stdout = Get-Item -LiteralPath "$dir/$name.stdout"
            $stderr = Get-Item -LiteralPath "$dir/$name.stderr"
            if ($stdout.PSIsContainer -or !$stdout.Length -or $stderr.PSIsContainer -or $stderr.Length) {
                throw "Unexpected precision streams for $name"
            }
            "SEMANTIC_PRECISION ${name}: OK`n"
        }
    }
    if ($lines.Count -ne 281) { throw 'Incomplete precision marker inventory' }
    Assert-PrecisionStream "$log/live.log" ((-join $lines) + "NATIVE_CLIPPY_PRECISION: PASS cases=281`n")
    foreach ($path in $inputs) {
        if ((Get-FileHash $path -Algorithm SHA256).Hash -cne $hashes[$path]) { throw "Changed precision input $path" }
    }
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
    if (Test-Path -LiteralPath $out -PathType Container) {
        Copy-Item -LiteralPath $out -Destination "$log/cases" -Recurse
    }
}
