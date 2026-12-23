# Lock the manifest, registry and five Windows images for the eleven scans.
# The native supervisor checks each public CLI response, report and SARIF.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$env:OURO_ROOT = $PWD.Path
$env:OURO_REPRODUCIBLE = '1'
$env:OURO_CLIPPY_JOBS = '1'
$program = '_build/bin/ouro-suite-clippy-grade.exe'
$out = '_build/clippy-grade'
$log = '_build/results/clippy-grade'
$manifest = 'quality/fixtures/clippy_grade/manifest.json'
$rules = 'quality/clippy_grade_rules.json'
$inputs = @($manifest, $rules, $program, '_build/bin/coil.exe', '_build/bin/ouro-shed.exe',
    '_build/bin/ouro-clippy-grade-firewall.exe', '_build/bin/ouro-clippy-structural.exe')
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = @{}
$cases = @(
    foreach ($case in 'reasonless', 'unknown', 'ordinary', 'empty-reason') {
        foreach ($profile in 'strict', 'release') { "suppression-policy/$case-$profile" }
    }
    'bad'
    'good'
    'warn_only_smoke'
)

function Test-GradeRun([string] $Label, [string[]] $Words, [string[]] $Lines) {
    $stdout = "$log/$Label.log"
    $stderr = "$log/$Label.err"
    & $program @Words 1> $stdout 2> $stderr
    $code = $LASTEXITCODE
    $expected = [Text.Encoding]::UTF8.GetBytes(($Lines -join "`n") + "`n")
    if ($code -ne 0 -or (Get-Item $stderr).Length -ne 0 -or
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($stdout)) -cne [Convert]::ToBase64String($expected)) {
        throw "Unexpected Clippy grade result for $Label (exit $code)"
    }
}

if ((Test-Path $out) -or (Test-Path $log)) { throw 'Stale grade workspace' }
New-Item $log -ItemType Directory | Out-Null
try {
    foreach ($file in $inputs) {
        $locks.Add([IO.File]::Open($file, 'Open', 'Read', 'Read'))
        $hashes[$file] = (Get-FileHash $file -Algorithm SHA256).Hash
    }
    $digest = $hashes[$manifest].ToLowerInvariant()
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log/invalid" -ExitCode 2 `
        -Words @('--out', '_build/../invalid', '--manifest-sha256', $digest) `
        -StderrText "usage: native_clippy_grade --self-test | --out _build/NEW_DIR --manifest-sha256 SHA256`n"
    if (Test-Path $out) { throw 'Rejected request created a grade workspace' }
    $models = @($cases | ForEach-Object { "GRADE_SCAN_OK _build/grade/$_" })
    Test-GradeRun 'model' @('--self-test') $models
    $markers = @($cases | ForEach-Object { "NATIVE_GRADE_OK $out/$_" })
    $markers += 'NATIVE_CLIPPY_GRADE: PASS scans=11 bad=114 good=153 support=7'
    Test-GradeRun 'live' @('--out', $out, '--manifest-sha256', $digest) $markers
    foreach ($case in $cases) {
        foreach ($ext in 'json', 'sarif', 'stdout', 'stderr') {
            $file = Get-Item -LiteralPath "$out/$case.$ext"
            if ($file.PSIsContainer -or ($ext -eq 'stderr' -and $file.Length) -or
                ($ext -ne 'stderr' -and !$file.Length)) { throw "Invalid grade output $file" }
        }
    }
    foreach ($file in $inputs) {
        if ((Get-FileHash $file -Algorithm SHA256).Hash -cne $hashes[$file]) { throw "Changed grade input $file" }
    }
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
    foreach ($case in $cases) {
        foreach ($ext in 'json', 'sarif', 'stdout', 'stderr') {
            $path = "$out/$case.$ext"
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                Copy-Item -LiteralPath $path -Destination "$log/$($case.Replace('/','-')).$ext"
            }
        }
    }
}
