# The grade and policy runs use separate fresh outputs and the same locked
# Windows tools. The native supervisor validates the reports and streams.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$env:OURO_ROOT = $PWD.Path
$env:OURO_REPRODUCIBLE = '1'
$env:OURO_CLIPPY_JOBS = '1'
$program = '_build/bin/ouro-suite-clippy-grade.exe'
$out = '_build/clippy-grade'
$policy = '_build/clippy-policy'
$log = '_build/results/clippy-grade'
$manifest = 'quality/fixtures/clippy_grade/manifest.json'
$structural = 'quality/fixtures/clippy_grade/structural.json'
$rules = 'quality/clippy_grade_rules.json'
$receipt = '_build/receipts.json'
$images = @($program, '_build/bin/coil.exe', '_build/bin/ouro-tools.exe', '_build/bin/ouro-shed.exe',
    '_build/bin/ouro-clippy-grade-firewall.exe', '_build/bin/ouro-clippy-structural.exe')
# The original bad/good inventory copies all standard and runtime modules.
$sources = @(Get-ChildItem -LiteralPath 'std','runtime' -File -Filter '*.ouro' -Recurse -Force |
    ForEach-Object { [IO.Path]::GetRelativePath($PWD.Path, $_.FullName).Replace('\','/') })
foreach ($file in 'std/types.ouro','std/prelude.ouro','std/data.ouro','std/string_prims.ouro',
        'runtime/word_u64.ouro','runtime/native_types.ouro','std/fs.ouro') {
    if ($file -cnotin $sources) { throw "Missing policy source $file" }
}
$inputs = @($manifest, $structural, $rules, $receipt) + $images + $sources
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
$policyCases = @(
    foreach ($case in 'malformed-definition','malformed-token','unterminated-string','partial-unit-followed-by-error') {
        foreach ($profile in 'strict','release','project') { "frontend-policy/$case-$profile" }
    }
    foreach ($target in 'io','generated_demo','workflow') {
        foreach ($layer in 'std','tools/moved','compiler/kernel','samples') { "source-policy/$layer/${target}_probe" }
    }
    'source-policy/std/fs'
    'source-policy/tools/copied/std/fs'
    'source-policy/tools/local_fs_read'
)
$refusals = [ordered]@{
    'outside-source-root' = 'outside the declared source root'
    'missing.ouro' = 'native quality inventory failed'
    'empty' = 'native quality inventory failed'
}

function Test-GradeInputs {
    if ((Get-FileHash $receipt).Hash -cne $env:EXPECTED) { throw 'Clippy grade receipt changed' }
    $records = @(Get-Content $receipt -Raw | ConvertFrom-Json | ForEach-Object { $_ })
    foreach ($image in $images) {
        $row = @($records | Where-Object { $_.path.Replace('\','/') -ceq $image })
        if ($row.Count -ne 1 -or $row[0].hash -cne $hashes[$image]) { throw "Unbound grade image $image" }
    }
    foreach ($file in $inputs) {
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -cne $hashes[$file]) { throw "Changed grade input $file" }
    }
}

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

function Test-GradeReports([string] $Root, [string[]] $Names) {
    foreach ($case in $Names) {
        foreach ($ext in 'json', 'sarif', 'stdout', 'stderr') {
            $file = Get-Item -LiteralPath "$Root/$case.$ext"
            if ($file.PSIsContainer -or ($ext -eq 'stderr' -and $file.Length) -or
                ($ext -ne 'stderr' -and !$file.Length)) { throw "Invalid grade output $file" }
        }
    }
}

function Save-GradeReports([string] $Root, [string[]] $Names) {
    foreach ($case in $Names) {
        foreach ($ext in 'json', 'sarif', 'stdout', 'stderr') {
            $path = "$Root/$case.$ext"
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                Copy-Item -LiteralPath $path -Destination "$log/$($case.Replace('/','-')).$ext"
            }
        }
    }
}

if ((Test-Path $out) -or (Test-Path $policy) -or (Test-Path $log)) { throw 'Stale grade workspace' }
New-Item $log -ItemType Directory | Out-Null
try {
    foreach ($file in $inputs) {
        $item = Get-Item -LiteralPath $file -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe grade input $file"
        }
        $locks.Add([IO.File]::Open($item.FullName, 'Open', 'Read', 'Read'))
        $hashes[$file] = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    }
    Test-GradeInputs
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
    Test-GradeReports $out $cases
    Test-GradeInputs
    $digest = $hashes[$structural].ToLowerInvariant()
    $bad = $(if ($digest.StartsWith('0')) { '1' } else { '0' }) + $digest.Substring(1)
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log/policy-invalid" -ExitCode 2 `
        -Words @('--policy', '--out', '_build/../invalid', '--structural-sha256', $digest) `
        -StderrText "usage: native_clippy_grade --policy --out _build/NEW_DIR --structural-sha256 SHA256`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log/policy-digest" -ExitCode 1 `
        -Words @('--policy', '--out', $policy, '--structural-sha256', $bad) `
        -StderrText "NATIVE_CLIPPY_GRADE: FAIL incorrect grade manifest digest`n"
    if (Test-Path $policy) { throw 'Rejected request created a policy workspace' }
    $markers = @($policyCases | ForEach-Object { "NATIVE_GRADE_OK $policy/$_" })
    $markers += @($refusals.Keys | ForEach-Object { "NATIVE_GRADE_REJECT_OK $policy/$_" })
    $markers += 'NATIVE_CLIPPY_POLICY: PASS frontend=12 source=15 rejected=3'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    Test-GradeRun 'policy' @('--policy', '--out', $policy, '--structural-sha256', $digest) $markers
    Write-Host "Clippy policy took $([long]$timer.Elapsed.TotalMilliseconds) ms"
    Test-GradeReports $policy $policyCases
    foreach ($case in $refusals.Keys) {
        $base = "$policy/$case"
        if ((Test-Path "$base.json") -or (Test-Path "$base.sarif") -or
            (Get-Item "$base.stdout").Length -ne 0 -or
            ![IO.File]::ReadAllText("$base.stderr").Contains($refusals[$case])) {
            throw "Invalid policy refusal $case"
        }
    }
    Test-GradeInputs
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
    Save-GradeReports $out $cases
    Save-GradeReports $policy ($policyCases + @($refusals.Keys))
}
