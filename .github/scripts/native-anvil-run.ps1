# Bind the generated inputs and observations to the verified Windows images.
param([Parameter(Mandatory)][ValidateSet('check','lint')][string] $Tool, [switch] $Regressions)
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-anvil-run.exe'
$checker = '_build/bin/ouro-anvil-check.exe'
$worker = if ($Tool -ceq 'check') { $checker } else { '_build/bin/ouro-lint.exe' }
$images = @($program, $worker)
if ($Tool -ceq 'lint') {
    $images += @('_build/bin/ouro-lint-style.exe', '_build/bin/ouro-clippy-grade-firewall.exe',
        '_build/bin/ouro-clippy-structural.exe')
}
if ($Regressions -and $Tool -cne 'check') { throw 'Saved rejections require the compiler worker' }
$id = if ($Regressions) { 'regressions_check' } else { $Tool }
$out = "_build/anvil_$id"
$log = "_build/results/anvil-$id"
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks $images 'quality/smith/strategies.json'
    Lock-ClientFile $locks 'quality/smith/diagnostic_contract.json'
    Lock-ClientFile $locks 'quality/smith/seeds.json'
    if ($Regressions) {
        $base = 'quality/smith/regressions'
        $all = @(Get-ChildItem -LiteralPath $base -Force)
        if ($all.Count -ne 13) { throw 'Unexpected regression inventory' }
        foreach ($file in $all) { Lock-ClientFile $locks $file.FullName }
        [string[]]$paths = @($all | Where-Object Name -CLike 'reject_*.json' | ForEach-Object FullName)
        if ($paths.Count -ne 9) { throw 'Missing rejection recipes' }
        [Array]::Sort($paths,[StringComparer]::Ordinal)
    }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_NEGATIVE_RUN_LAWS: PASS`n"
    if ($Tool -ceq 'check') {
        ./.github/scripts/native-streams.ps1 -Program $worker -Log "$log-worker" `
            -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_CHECK_LAWS: PASS`n"
    }
    if (Test-Path $out) { throw "Reused Anvil output directory $out" }
    [string[]]$words = if ($Regressions) { '--regressions-check' } else { '--tool', $Tool }
    & $program @words 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) {
        Get-Content "$log.err" -Tail 10
        throw "Anvil $Tool execution failed"
    }
    if ($Regressions) {
        $cases = @(Get-Content "$out/inputs.json" -Raw | ConvertFrom-Json)
        # The nine seed-1 checker rows in sorted recipe order, including the
        # implicit checker settings on the four original three-field recipes.
        if ((Get-FileHash "$out/inputs.json").Hash -cne '26B42137CACE15515FFD6E39986EDCA716428670DBCC7694C1133417A5FB59D3') {
            throw 'Unexpected saved Anvil inputs'
        }
        $count = 9
        $summary = 'ANVIL_REGRESSIONS_CHECK: PASS cases=9'
    } else {
        if ($env:DEVELOPMENT -ceq 'success' -and
            (Get-FileHash "$out/inputs.json").Hash.ToLowerInvariant() -cne $env:SURFACE_NEGATIVES) {
            throw 'Anvil surface inputs differ from the reference'
        }
        $cases = @(Get-Content "$out/inputs.json" -Raw | ConvertFrom-Json | Where-Object tool -CEQ $Tool)
        $count = if ($Tool -ceq 'check') { 170 } else { 46 }
        $summary = "ANVIL_NEGATIVE_RUN: PASS tool=$Tool cases=$count"
    }
    $lines = @(Get-Content "$log.log")
    if ($cases.Count -ne $count -or $lines.Count -ne ($count + 1) -or
        $lines[-1] -cne $summary -or
        @(Get-ChildItem $out -Directory -Force).Count -ne $count) { throw "Incomplete Anvil $Tool run" }
    $exe = (Get-Item $worker).FullName.Replace('\','/')
    for ($i = 0; $i -lt $count; $i++) {
        $case = $cases[$i]
        if ($Regressions) {
            $saved = Get-Content -LiteralPath $paths[$i] -Raw | ConvertFrom-Json
            $file = [IO.Path]::GetFileNameWithoutExtension($paths[$i])
            if ($saved.kind -cne 'ouro.smith-surface-regression.v1' -or $saved.name -cne $file -or
                $saved.seed -ne 1 -or $saved.profile -cne 'pr' -or $case.seed -ne 1 -or $case.index -ne 0 -or
                $case.mutation -cne $saved.property -or $case.mutation -cne $saved.input.mutation -or
                "reject_$($case.mutation.Replace('-','_'))" -cne $file -or
                $case.source -cne $saved.input.source -or $case.diagnostics.Count -ne 1 -or
                $saved.expected.Count -ne 1 -or $saved.input.diagnostics.Count -ne 1 -or
                $case.diagnostics[0] -cne $saved.input.diagnostics[0] -or
                $case.diagnostics[0] -cne $saved.expected[0]) { throw "Stale Anvil regression $file" }
            $fields = @($saved.input.PSObject.Properties.Name)
            $legacy = $case.mutation -cin 'constructor-pattern-arity','lambda-domain','non-inductive','termination'
            if ($legacy) {
                if ($fields.Count -ne 3) { throw "Unexpected legacy fields for $file" }
            } elseif ($fields.Count -ne 6 -or $saved.input.tool -cne $case.tool -or
                      $saved.input.fuel -ne $case.fuel -or $saved.input.dependencies.Count -ne 0) {
                throw "Unexpected compiler settings for $file"
            }
        }
        $name = "surface-$($case.seed)-$($case.mutation)"
        $dir = "$out/$name"
        $row = Get-Content "$dir/observation.json" -Raw | ConvertFrom-Json
        if ($Regressions) {
            $root = (Get-Item $dir).FullName.Replace('\','/')
            $diagnostic = [Regex]::Escape($case.diagnostics[0]) + '(?![A-Za-z0-9_-])'
            if ($row.argv.Count -ne 6 -or $row.argv[1] -cne 'check' -or
                $row.argv[2].Replace('\','/') -cne "$root/bad.ouro" -or $row.argv[3] -cne '999999' -or
                $row.argv[4] -cne '--emit-checked-program' -or
                $row.argv[5].Replace('\','/') -cne "$root/bad.checked" -or
                $row.stdout -cne '' -or $row.stderr -cnotmatch $diagnostic) {
                throw "Wrong Anvil invocation or diagnostic for $name"
            }
        }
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
