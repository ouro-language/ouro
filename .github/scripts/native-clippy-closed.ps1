# The checkout root is visible only to the argument tests. Registry tests
# run in the same working directory with a fresh, isolated OURO_ROOT.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$env:OURO_REPRODUCIBLE = '1'
$repo = $PWD.Path.Replace('\','/')
$env:OURO_ROOT = $repo
$program = '_build/bin/ouro-suite-clippy-closed.exe'
$out = '_build/clippy-closed'
$work = "$out/fail-closed"
$log = '_build/results/clippy-closed'
$manifest = 'quality/fixtures/clippy_grade/manifest.json'
$rules = 'quality/clippy_grade_rules.json'
$receipt = '_build/receipts.json'
$images = @($program, '_build/bin/ouro-clippy-grade-firewall.exe', '_build/bin/ouro-clippy-structural.exe')
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = @{}
$mutations = @(
    'invalid-json', 'wrong-root', 'dropped-row', 'duplicate-id', 'invalid-level', 'missing-level',
    'unknown-profile', 'empty-message', 'wrong-kind', 'missing-profiles', 'duplicate-profile',
    'invalid-vocabulary', 'release-weaker', 'frontend-not-fatal', 'duplicate-json-key', 'duplicate-level-key'
)
$arguments = @(0..7 | ForEach-Object { "arguments-$_" })
$registry = @(
    'registry-control-validate-rules'
    'registry-control-list-rules'
    'output-report'
    'output-sarif'
    foreach ($mutation in $mutations) {
        foreach ($index in 0..2) { "registry-$mutation-$index" }
    }
    'unregistered-emission'
)

function Assert-ClosedInputs {
    if ((Get-FileHash $receipt).Hash -cne $env:EXPECTED) { throw 'Clippy receipt changed' }
    $items = @(Get-Content $receipt -Raw | ConvertFrom-Json | ForEach-Object { $_ })
    foreach ($image in $images) {
        $row = @($items | Where-Object { $_.path.Replace('\','/') -ceq $image })
        if ($row.Count -ne 1 -or (Get-FileHash $image).Hash -cne $row[0].hash) {
            throw "Clippy image missing or changed $image"
        }
    }
    foreach ($file in $manifest, $rules) {
        if ((Get-FileHash $file).Hash -cne $hashes[$file]) { throw "Changed Clippy input $file" }
    }
}

function Assert-ClosedText([string] $File, [string] $Text) {
    if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($File)) -cne
        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))) {
        throw "Unexpected Clippy output in $File"
    }
}

function Test-ClosedRun([string] $Name, [string[]] $Words, [string[]] $Cases, [string] $Final) {
    $stdout = "$log/$Name.log"
    $stderr = "$log/$Name.err"
    & $program @Words 1> $stdout 2> $stderr
    $code = $LASTEXITCODE
    if ($code -ne 0) { throw "Clippy $Name failed (exit $code)" }
    $lines = @(foreach ($case in $Cases) { "NATIVE_CLOSED_OK $case" })
    $lines += $Final
    Assert-ClosedText $stdout (($lines -join "`n") + "`n")
    Assert-ClosedText $stderr ''
    foreach ($case in $Cases) {
        $status = if ($case.StartsWith('registry-control-')) { 0 }
                  elseif ($case.StartsWith('output-')) { 73 } else { 1 }
        Assert-ClosedText "$work/$case.status" "$status`n"
        foreach ($ext in 'stdout', 'stderr') {
            $item = Get-Item -LiteralPath "$work/$case.$ext"
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Invalid Clippy stream $item"
            }
        }
    }
    Assert-ClosedInputs
}

if ((Test-Path $out) -or (Test-Path $log)) { throw 'Stale Clippy workspace' }
New-Item $log -ItemType Directory | Out-Null
try {
    foreach ($file in @($receipt, $manifest, $rules) + $images) {
        $locks.Add([IO.File]::Open($file, 'Open', 'Read', 'Read'))
        $hashes[$file] = (Get-FileHash $file).Hash
    }
    Assert-ClosedInputs
    $bindings = @('--manifest-sha256', $hashes[$manifest].ToLowerInvariant(),
                  '--registry-sha256', $hashes[$rules].ToLowerInvariant())
    $usage = 'usage: native_clippy_closed --self-test | (--arguments|--registry) --out _build/NEW_DIR --manifest-sha256 SHA256 --registry-sha256 SHA256'
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log/invalid" -ExitCode 2 `
        -Words (@('--arguments', '--out', '_build/../invalid') + $bindings) -StderrText "$usage`n"
    Test-ClosedRun 'model' @('--self-test') @() 'NATIVE_CLIPPY_CLOSED_SELFTEST: PASS cases=61 registries=18'
    if (Test-Path $out) { throw 'Unexpected Clippy workspace' }
    Test-ClosedRun 'arguments' (@('--arguments', '--out', $out) + $bindings) $arguments `
        'NATIVE_CLIPPY_CLOSED: PASS arguments=8'
    $env:OURO_ROOT = "$repo/$work/registry-root"
    Test-ClosedRun 'registry' (@('--registry', '--out', $out) + $bindings) $registry `
        'NATIVE_CLIPPY_CLOSED: PASS registry=53 mutations=16'
    foreach ($mutation in @('control') + $mutations) {
        if (!(Test-Path -LiteralPath "$work/rules-$mutation.json" -PathType Leaf)) {
            throw "Missing registry input $mutation"
        }
    }
    if (!(Test-Path -LiteralPath "$work/registry-root/missing-rule.json" -PathType Leaf)) {
        throw 'Missing unregistered emission report'
    }
} finally {
    $env:OURO_ROOT = $repo
    foreach ($lock in $locks) { $lock.Dispose() }
    if (Test-Path -LiteralPath $work -PathType Container) {
        Copy-Item -LiteralPath $work -Destination "$log/fail-closed" -Recurse
    }
}
