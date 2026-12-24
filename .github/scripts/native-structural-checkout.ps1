# Read the entire checkout with the assembled tools and compare both
# observations with the report that the native verifier accepted.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
$coil = '_build/bin/coil.exe'
$images = @($coil, '_build/bin/ouro-ci-check.exe')
$file = '_build/results/structural.json'
$reference = '_build/reference/structural.json'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$oldPath = $env:PATH
try {
    $env:PATH = ''
    Confirm-ClientInputs $locks $images 'Ouro.seal'
    if ($env:DEVELOPMENT -ceq 'success') { Lock-ClientFile $locks $reference }
    if (Test-Path -LiteralPath $file) { throw 'Stale structural report' }
    & $coil toolchain check --structural --report $file --git $git 1> "$file.out" 2> "$file.err"
    if ($LASTEXITCODE -ne 0) { throw "Structural scan exited with $LASTEXITCODE" }
    Confirm-Bytes "$file.err" ''
    Lock-ClientFile $locks $file
    $report = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
    if ($report.kind -cne 'ouro.structural-quality.v1' -or !$report.complete -or !$report.pass -or
        $report.actionable_findings -ne 0 -or $report.files_scanned -le 0 -or
        $report.files_scanned -ne $report.files.Count -or $report.symbols_scanned -le 0) {
        throw 'Incomplete structural checkout report'
    }
    $summary = "STRUCTURAL_QUALITY PASS blocking=0 intentional=$($report.intentional_cases) "
    $summary += "candidates=$($report.informational_candidates) report="
    $lines = [IO.File]::ReadAllLines("$file.out")
    if ($lines.Count -ne 1 -or !$lines[0].StartsWith($summary, [StringComparison]::Ordinal) -or
        [IO.Path]::GetFullPath($lines[0].Substring($summary.Length)) -cne (Get-Item $file).FullName) {
        throw 'Wrong structural checkout summary'
    }
    $digest = (Get-FileHash -LiteralPath $file).Hash
    & $coil toolchain check --verify-structural --report $file --git $git 1> "$file.verify.out" 2> "$file.verify.err"
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $file).Hash -cne $digest) {
        throw 'Structural checkout recheck failed'
    }
    Confirm-Bytes "$file.verify.err" ''
    Confirm-Bytes "$file.verify.out" "NATIVE_STRUCTURAL_REPORT_OK`n"
    Confirm-ClientInputs $locks $images 'Ouro.seal'
    if ($env:DEVELOPMENT -ceq 'success' -and (Get-FileHash -LiteralPath $reference).Hash -cne $digest) {
        throw 'Native and hosted structural reports differ'
    }
    Write-Host "$($report.files_scanned) files, $($report.symbols_scanned) symbols, SHA256 $digest"
} finally {
    $env:PATH = $oldPath
    foreach ($handle in $locks) { $handle.Dispose() }
}
