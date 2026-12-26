# The client uses the native executor with deterministic worker responses.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-analyze-aggregation.exe'
$out = '_build/analyze_aggregation'
$log = '_build/results/analyze-aggregation'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks @($program) 'tools/analyze/native_drive_executor.ouro'
    $env:PATH = ''
    if (Test-Path $out) { throw 'Reused aggregation output directory' }
    & $program --out $out 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) {
        Get-Content "$log.err" -Tail 10
        throw 'Native analyzer aggregation failed'
    }
    $lines = @(Get-Content "$log.log")
    $files = @(Get-ChildItem $out -Filter '*.calls' -File)
    if ($lines.Count -ne 43 -or $lines[-1] -cne 'NATIVE_ANALYZE_AGGREGATION: PASS rows=42' -or
        $files.Count -ne 42 -or @($lines | Sort-Object -Unique).Count -ne 43) {
        throw 'Incomplete aggregation results'
    }
    $total = 0
    foreach ($file in $files) {
        $calls = @(Get-Content -LiteralPath $file.FullName)
        if ($calls.Count -lt 1 -or $calls.Count -gt 3 -or
            $lines -cnotcontains "NATIVE_ANALYZE_AGGREGATION_OK $($file.BaseName)") {
            throw "Missing or unexpected analyzer trace $file"
        }
        $total += $calls.Count
    }
    if ($total -ne 86) { throw 'Unexpected analyzer call count' }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
