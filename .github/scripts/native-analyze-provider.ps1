# The Ouro client owns the cases, child limits and provider response checks.
# Bind its two executables to the assembly and compare the selected paths.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-analyze-provider.exe'
$worker = '_build/bin/ouro-analyze-report.exe'
$out = '_build/analyze_provider'
$log = '_build/results/analyze-provider'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks @($program, $worker) 'tools/analyze/bounded_report_main.ouro'
    $digest = (Get-FileHash $worker).Hash.ToLowerInvariant()
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "NATIVE_ANALYZE_PROVIDER_SELFTEST: PASS rows=15`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-mismatch" `
        -Words @('--out', $out, '--provider-sha256', ('0' * 64)) -ExitCode 1 `
        -StderrText "NATIVE_ANALYZE_PROVIDER: FAIL provider digest mismatch`n"
    if (Test-Path $out) { throw 'Output created before binding the provider' }

    $labels = @('empty-object','duplicate-exit','string-bool','leading-zero','negative','positive-sign',
                'spaces','decimal','empty-count','unicode-count','numeric-count','short','excess','excess-nul','aggregate')
    & $program --out $out --provider-sha256 $digest 1> "$log.log" 2> "$log.err"
    $expected = -join $(foreach ($name in $labels) { "NATIVE_ANALYZE_PROVIDER_OK $name`n" })
    $expected += "NATIVE_ANALYZE_PROVIDER: PASS rows=15`n"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length -or
        ![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes("$log.log"), [Text.Encoding]::UTF8.GetBytes($expected))) {
        Get-Content "$log.err" -Tail 10
        throw 'Analyzer provider client failed'
    }
    $inputs = "$out/inputs.txt"
    if ((Get-Item $inputs).Length -eq 0 -or
        ($env:DEVELOPMENT -ceq 'success' -and (Get-FileHash $inputs).Hash.ToLowerInvariant() -cne $env:PROVIDER_INPUTS)) {
        throw 'Unexpected provider input selection'
    }
    foreach ($name in $labels) {
        $row = Get-Content "$out/$name.json" -Raw | ConvertFrom-Json
        $code = if ($name -ceq 'aggregate') { 0 } else { 2 }
        if ($row.label -cne $name -or $row.provider_sha256 -cne $digest -or $row.status -cne 'ok' -or
            $row.pass -isnot [bool] -or !$row.pass -or $row.exit_code -ne $code -or $row.timeout_ms -ne 30000 -or
            $row.memory_mib -ne 3072 -or $row.cpu_count -ne 1 -or $row.stdin_bytes -ne (Get-Item "$out/$name.in").Length -or
            !(Test-Path "$out/$name.out" -PathType Leaf) -or !(Test-Path "$out/$name.err" -PathType Leaf)) {
            throw "Incomplete provider observation for $name"
        }
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
