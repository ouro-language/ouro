# Bind the generated inputs and observations to the verified Windows images.
param([Parameter(Mandatory)][ValidateSet('check','lint')][string] $Tool)
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-anvil-run.exe'
$checker = '_build/bin/ouro-anvil-check.exe'
$worker = if ($Tool -ceq 'check') { $checker } else { '_build/bin/ouro-lint.exe' }
$images = @($program, $worker)
if ($Tool -ceq 'lint') {
    $images += @('_build/bin/ouro-lint-style.exe', '_build/bin/ouro-clippy-grade-firewall.exe',
        '_build/bin/ouro-clippy-structural.exe')
}
$out = "_build/anvil_$Tool"
$log = "_build/results/anvil-$Tool"
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks $images 'quality/smith/strategies.json'
    Lock-ClientFile $locks 'quality/smith/diagnostic_contract.json'
    Lock-ClientFile $locks 'quality/smith/seeds.json'
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_NEGATIVE_RUN_LAWS: PASS`n"
    if ($Tool -ceq 'check') {
        ./.github/scripts/native-streams.ps1 -Program $worker -Log "$log-worker" `
            -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_CHECK_LAWS: PASS`n"
    }
    if (Test-Path $out) { throw "Reused Anvil output directory $out" }
    & $program --tool $Tool 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) {
        Get-Content "$log.err" -Tail 10
        throw "Anvil $Tool execution failed"
    }
    if ($env:DEVELOPMENT -ceq 'success' -and
        (Get-FileHash "$out/inputs.json").Hash.ToLowerInvariant() -cne $env:SURFACE_NEGATIVES) {
        throw 'Anvil surface inputs differ from the reference'
    }
    $cases = @(Get-Content "$out/inputs.json" -Raw | ConvertFrom-Json | Where-Object tool -CEQ $Tool)
    $count = if ($Tool -ceq 'check') { 170 } else { 46 }
    $lines = @(Get-Content "$log.log")
    if ($cases.Count -ne $count -or $lines.Count -ne ($count + 1) -or
        $lines[-1] -cne "ANVIL_NEGATIVE_RUN: PASS tool=$Tool cases=$count" -or
        @(Get-ChildItem $out -Directory -Force).Count -ne $count) { throw "Incomplete Anvil $Tool run" }
    $exe = (Get-Item $worker).FullName.Replace('\','/')
    for ($i = 0; $i -lt $count; $i++) {
        $case = $cases[$i]
        $name = "surface-$($case.seed)-$($case.mutation)"
        $dir = "$out/$name"
        $row = Get-Content "$dir/observation.json" -Raw | ConvertFrom-Json
        if ($lines[$i] -cne "ANVIL_NEGATIVE_OK $name" -or $row.case -cne $name -or
            $row.cwd.Replace('\','/') -ine (Get-Item $dir).FullName.Replace('\','/') -or
            $row.argv[0].Replace('\','/') -ine $exe -or $row.pass -isnot [bool] -or !$row.pass -or
            $row.failure -cne '' -or $row.exit_code -ne 1 -or $row.status -cne 'ok' -or
            $row.capture_status -cne 'ok' -or $row.capture_message -cne '' -or
            $row.timeout_ms -ne 20000 -or $row.memory_mib -ne 2048 -or $row.cpu_count -ne 1 -or
            $row.stdout_limit -ne 16777216 -or $row.stderr_limit -ne 16777216 -or
            $null -eq $row.elapsed_ms -or $row.elapsed_ms -lt 0 -or
            $row.peak_status -cne 'measured' -or $row.peak_bytes -le 0 -or $row.peak_bytes -gt 2GB -or
            (Test-Path "$dir/bad.checked") -or [IO.File]::ReadAllText("$dir/bad.ouro") -cne $case.source -or
            [IO.File]::ReadAllText("$dir/stdout.bin") -cne $row.stdout -or
            [IO.File]::ReadAllText("$dir/stderr.bin") -cne $row.stderr) {
            throw "Inconsistent Anvil observation for $name"
        }
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
