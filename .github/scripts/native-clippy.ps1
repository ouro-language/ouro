# Windows development job. Compare the native runner's inventory and saved
# streams against the checkout while all four verified images are read-locked.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$env:OURO_REPRODUCIBLE = '1'
$env:OURO_ROOT = $PWD.Path
$dir = '_build/dev-pe/dev-pe-clippy'
$suite = "$dir/native_clippy_probes.exe"
$out = '_build/clippy-probes'
$log = '_build/results/clippy-probes'
$names = 'native_clippy_probes', 'ouro-clippy-laws', 'ouro-clippy-laws-process_status', 'ouro-clippy-grade-invariants'
$manifest = 'quality/fixtures/clippy_grade/structural.json'
$receipts = '_build/receipts.json'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
function Assert-ClippyBytes([string] $File, [string] $Text) {
    if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($File)) -cne
        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))) {
        throw "Unexpected Clippy output in $File"
    }
}
function Test-ClippyInputs {
    if ((Get-FileHash $receipts).Hash -cne $env:EXPECTED) { throw 'Clippy receipt changed' }
    $items = @(Get-Content $receipts -Raw | ConvertFrom-Json | ForEach-Object { $_ } |
        Where-Object { $_.path.Replace('\','/').StartsWith("$dir/",[StringComparison]::Ordinal) })
    if ($items.Count -ne 4 -or @(Get-ChildItem $dir -File -Filter '*.exe').Count -ne 4) {
        throw 'Incomplete Clippy inventory'
    }
    foreach ($name in $names) {
        $path = "$dir/$name.exe"
        $record = @($items | Where-Object { $_.path.Replace('\','/') -ceq $path })
        if ($record.Count -ne 1 -or (Get-FileHash $path).Hash -cne $record[0].hash) {
            throw "Clippy image missing or changed $path"
        }
    }
    if ((Get-FileHash $manifest).Hash -cne $before) { throw 'Clippy fixtures changed' }
}
try {
    foreach ($file in @($manifest, $receipts) + @($names | ForEach-Object { "$dir/$_.exe" })) {
        $locks.Add([IO.File]::OpenRead($file))
    }
    $before = (Get-FileHash $manifest).Hash
    Test-ClippyInputs
    if (Test-Path $out) { throw 'Clippy output already exists' }
    ./.github/scripts/native-streams.ps1 -Program $suite -Words @('--bad') -Log "$log.bad" -ExitCode 2 -StderrText "usage: native-clippy-probes --self-test | --out _build/NEW_DIR`n"
    ./.github/scripts/native-streams.ps1 -Program $suite -Words @('--self-test') -Log "$log.self" -ExitCode 0 -StderrText '' -StdoutText "NATIVE_CLIPPY_PROBES_SELFTEST: PASS checks=20 fixtures=44`n"
    $groups = 'base','pure-parse','quality','expansion','result','collection','checked-exits','nat-paths',
        'premises-0','premises-1','premises-2','premises-3'
    $labels = @('structural-facts','grade-invariants','proofs-groups') +
        @($groups | ForEach-Object { "proofs-$_-laws" }) +
        @('contracts-laws','resources-laws','lifetime-laws','precision-laws','process_status-laws')
    & $suite --out $out 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) { throw 'Clippy probes failed' }
    $expected = -join ($labels | ForEach-Object { "NATIVE_CLIPPY_OK $_`n" })
    Assert-ClippyBytes "$log.log" ($expected + "NATIVE_CLIPPY_PROBES: PASS checks=20 fixtures=44`n")
    Assert-ClippyBytes "$out/proofs-groups.out" (($groups -join "`n") + "`n")
    foreach ($name in $labels) {
        $prefix = if ($name -in 'structural-facts','grade-invariants') { 'std' } else { '' }
        if (!(Get-Item "$out/$name.$($prefix)out").Length -or (Get-Item "$out/$name.$($prefix)err").Length) {
            throw "Missing or unexpected stream for $name"
        }
    }
    $report = Get-Content "$out/semantic-laws.json" -Raw | ConvertFrom-Json -AsHashtable
    if ($report.pass -isnot [bool] -or !$report.pass -or $report.cases -isnot [array] -or $report.cases.Count -ne 17) {
        throw 'Incomplete Clippy semantic results'
    }
    for ($i = 0; $i -lt 17; $i++) {
        $row = $report.cases[$i]
        $label = $labels[$i + 3]
        $group = if ($i -lt 12) { $groups[$i] } else { '' }
        $entry = if ($group) { 'proofs' } else { $label.Substring(0, $label.Length - 5) }
        $image = if ($i -eq 16) { $names[2] } else { $names[1] }
        $words = @((Get-Item "$dir/$image.exe").FullName)
        if ($group) { $words += '--group',$group } elseif ($i -ne 16) { $words += '--suite',$entry }
        if ($row.label -cne $label -or $row.entry -cne "tests/clippy_semantic/$entry.ouro" -or
            $row.group -isnot [string] -or $row.group -cne $group -or $row.pass -isnot [bool] -or !$row.pass -or
            $row.status -cne 'ok' -or $row.stdout_path -cne "$out/$label.out" -or $row.stderr_path -cne "$out/$label.err" -or
            $row.argv -isnot [array] -or $row.argv.Count -ne $words.Count) { throw "Invalid Clippy result $label" }
        foreach ($field in 'exit_code','elapsed_ms','peak_bytes','timeout_s','memory_mb') {
            if ($row[$field] -isnot [long] -or $row[$field] -lt 0) { throw "Invalid Clippy metric $field" }
        }
        if ($row.exit_code -ne 0 -or $row.timeout_s -ne 180 -or $row.memory_mb -ne 2048 -or $row.elapsed_ms -gt 180000 -or $row.peak_bytes -gt 2GB) {
            throw "Wrong Clippy process limits or status for $label"
        }
        for ($j = 0; $j -lt $words.Count; $j++) {
            if ($row.argv[$j] -isnot [string] -or $row.argv[$j].Replace('\','/') -cne $words[$j].Replace('\','/')) {
                throw "Wrong Clippy arguments for $label"
            }
        }
    }
    $work = "$out/structural-facts-cases"
    $cases = (Get-Content $manifest -Raw | ConvertFrom-Json).cases
    if ($cases.Count -ne 44 -or @(Get-ChildItem $work -File).Count -ne 45) { throw 'Incomplete Clippy fixtures' }
    $inventory = foreach ($case in $cases) {
        Assert-ClippyBytes "$work/$($case.name).ouro" $case.source
        "$($case.name)`t$($case.kind)`t$($case.expect -join ',')`n"
    }
    Assert-ClippyBytes "$work/inventory.txt" (-join $inventory)
    Test-ClippyInputs
} finally {
    foreach ($stream in $locks) { $stream.Dispose() }
}
