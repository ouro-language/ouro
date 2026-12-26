# Keep the public strict command and its own per-worker limits intact.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-analyze-project.exe'
$analyzer = '_build/bin/ouro-analyze.exe'
$images = @($program, $analyzer, '_build/bin/ouro-analyze-base.exe', '_build/bin/ouro-analyze-drive.exe')
$out = '_build/analyze_project'
$log = '_build/results/analyze-project'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks $images 'quality/api_surface.tsv'
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "NATIVE_ANALYZE_PROJECT_SELFTEST: PASS`n"
    & $program --out $out 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) {
        Get-Content "$log.err" -Tail 10
        throw 'Public strict analyzer check failed'
    }
    $files = @(Get-Content "$out/inputs.txt" -Encoding utf8).Count
    if (!$files -or ($env:DEVELOPMENT -ceq 'success' -and
        (Get-FileHash "$out/inputs.txt").Hash.ToLowerInvariant() -cne $env:PROVIDER_INPUTS)) {
        throw 'Unexpected strict analyzer source selection'
    }
    $row = Get-Content "$out/project_no_fp.json" -Raw | ConvertFrom-Json
    if ($row.label -cne 'project_no_fp' -or $row.files -ne $files -or $row.argv.Count -ne 2 -or
        $row.argv[0].Replace('\','/') -ine (Get-Item $analyzer).FullName.Replace('\','/') -or
        $row.argv[1] -cne '--strict' -or $row.status -cne 'ok' -or $row.pass -isnot [bool] -or !$row.pass -or
        $row.exit_code -ne 0 -or $row.cpu_count -ne 1 -or $row.base_timeout_ms -ne 120000 -or
        $row.base_memory_mib -ne 500 -or $row.reason -cne '' -or
        $row.timeout_ms -ne 21600000 -or $row.memory_mib -ne 4096 -or
        $row.stdout_limit -ne 16777216 -or $row.stderr_limit -ne 16777216 -or
        $null -eq $row.elapsed_ms -or $row.elapsed_ms -lt 0 -or $row.elapsed_ms -gt $row.timeout_ms -or
        $row.peak_bytes -le 0 -or $row.peak_bytes -gt 4GB -or
        (Get-Item "$out/project_no_fp.err").Length -or !(Get-Item "$out/project_no_fp.out").Length -or
        !(Get-Item "$out/images.sha256").Length -or
        [IO.File]::ReadAllText("$log.log") -cne "NATIVE_ANALYZE_PROJECT: PASS files=$files`n") {
        throw 'Incomplete strict analyzer observation'
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
