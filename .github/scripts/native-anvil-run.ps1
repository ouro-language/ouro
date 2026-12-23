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
. ./.github/scripts/native-anvil-observation.ps1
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
    Lock-ClientFile $locks "$out/inputs.json"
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
    Confirm-Folder $out ($count + 1)
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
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
        if (!$names.Add($name) -or $name -cnotmatch '\Asurface-[12]-[a-z0-9-]+\z' -or
            $case.index -ne ($case.seed - 1) -or $case.tool -cne $Tool -or
            $case.dependencies -isnot [array] -or $case.diagnostics -isnot [array]) {
            throw "Unexpected Anvil input for $name"
        }
        $dir = "$out/$name"
        $root = (Get-Item -LiteralPath $dir).FullName.Replace('\','/')
        $entries = 4 + $case.dependencies.Count
        Confirm-Folder $dir $entries
        foreach ($file in 'observation.json','stdout.bin','stderr.bin','bad.ouro') {
            Lock-ClientFile $locks "$dir/$file"
        }
        Confirm-Bytes "$dir/bad.ouro" $case.source
        $expected = if ($Tool -ceq 'check') {
            @($exe, 'check', "$root/bad.ouro", [string]$case.fuel)
        } else { @($exe, "$root/bad.ouro") }
        foreach ($dep in $case.dependencies) {
            if ($dep -isnot [array] -or $dep.Count -ne 2 -or $dep[0] -cnotmatch '\A[a-z0-9_-]+\.ouro\z') {
                throw "Invalid dependency for $name"
            }
            $path = "$root/$($dep[0])"
            Lock-ClientFile $locks $path
            Confirm-Bytes $path $dep[1]
            if ($Tool -ceq 'check') { $expected += @('--unit', $path) }
        }
        if ($Tool -ceq 'check') {
            if ($case.dependencies.Count) { $expected += @('--unit', "$root/bad.ouro") }
            $expected += @('--emit-checked-program', "$root/bad.checked")
        }
        $row = Confirm-Observation $dir $root $name $expected 1 $entries
        $stderr = $row.stderr.Replace("`r`n", "`n")
        $stdout = $row.stdout.Replace("`r`n", "`n")
        $output = $stderr + $stdout
        if ($Tool -ceq 'lint') {
            if ($case.mutation -ceq 'lint-import-malformed') {
                $detail = "LINT_FAIL: $root/bad.ouro:18:26: malformed import declaration`n"
                if (!$stderr.Equals($detail)) { throw "Wrong lint failure for $name" }
                $output = $stdout
            } elseif ($stderr -cmatch 'LINT_FAIL:|CLIPPY_GRADE_FIREWALL: FAIL |RULE_INVENTORY_ISSUE |companion unavailable:') {
                throw "Failed lint companion for $name"
            }
        }
        $found = $false
        foreach ($marker in $case.diagnostics) {
            if ($marker -is [string] -and $marker.Length -and
                $output -cmatch ([Regex]::Escape($marker) + '(?![0-9A-Za-z_-])')) { $found = $true }
        }
        if (!$found) { throw "Missing Anvil diagnostic for $name" }
        if ($Regressions) {
            $diagnostic = [Regex]::Escape($case.diagnostics[0]) + '(?![A-Za-z0-9_-])'
            if ($row.argv.Count -ne 6 -or $row.argv[1] -cne 'check' -or
                $row.argv[2].Replace('\','/') -cne "$root/bad.ouro" -or $row.argv[3] -cne '999999' -or
                $row.argv[4] -cne '--emit-checked-program' -or
                $row.argv[5].Replace('\','/') -cne "$root/bad.checked" -or
                $row.stdout -cne '' -or $row.stderr -cnotmatch $diagnostic) {
                throw "Wrong Anvil invocation or diagnostic for $name"
            }
        }
        if ($lines[$i] -cne "ANVIL_NEGATIVE_OK $name" -or (Test-Path -LiteralPath "$dir/bad.checked")) {
            throw "Inconsistent Anvil observation for $name"
        }
    }
    Confirm-ClientInputs $locks $images 'quality/smith/strategies.json'
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
