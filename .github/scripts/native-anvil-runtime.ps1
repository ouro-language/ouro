# The development producer emits the executables. The native clients
# independently regenerate the source bytes and observe each program.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
$client = '_build/bin/ouro-suite-anvil-positive.exe'
$runner = '_build/bin/ouro-suite-anvil-run.exe'
$checker = '_build/bin/ouro-anvil-check.exe'
$fmt = '_build/bin/ouro-fmt.exe'
$lint = '_build/bin/ouro-lint.exe'
$front = '_build/anvil_saved_frontend'
$formsFront = '_build/anvil_forms_frontend'
$depthFront = '_build/anvil_depth_frontend'
$fixer = '_build/bin/ouro-fix.exe'
$fixerFront = '_build/anvil_fixer_frontend'
$bundle = '_build/runtime-images'
$receipt = "$bundle/build.json"
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)

function Get-Digest([string] $File) {
    (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant()
}

. ./.github/scripts/native-anvil-observation.ps1
. ./.github/scripts/native-anvil-io.ps1

function Confirm-Source([string] $Path, [string] $Digest) {
    if (!$hashes.ContainsKey($Path)) {
        $current = $PWD.Path
        foreach ($part in $Path.Split('/')) {
            if (!$part -or $part -match '[\\:]|[. ]$') { throw "Invalid source path $Path" }
            $current = [IO.Path]::Combine($current, $part)
            if ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) {
                throw "Linked source $Path"
            }
        }
        Lock-ClientFile $locks $Path
        $hashes.Add($Path,(Get-Digest $Path))
    }
    if ($hashes[$Path] -cne $Digest) { throw "Changed runtime source $Path" }
}

function Confirm-Build([string] $Out, $Row, $Case) {
    $name = $Case.name
    $source = "$Out/src/$name.ouro"
    $image = "$Out/bin/$name.exe"
    $graph = $Row.graph
    $config = $graph.config
    $units = $graph.units
    $count = $Case.units
    $deadline = if ($count -eq 20) { 20 } else { 900 }
    foreach ($field in 'seed','exit_code','timeout_s','cpu_count','cpu_id','memory_mb','peak_rss_kib') {
        if ($Row[$field] -isnot [long]) { throw "Invalid $field for $name" }
    }
    if ($Row.case -cne $name -or $Row.seed -ne $Case.seed -or
        ($Row.elapsed_s -isnot [long] -and $Row.elapsed_s -isnot [double]) -or ![double]::IsFinite($Row.elapsed_s) -or
        $Row.exit_code -ne 0 -or $Row.stdout -cne "$image`n" -or $Row.stderr -cne '' -or
        $Row.timeout_s -ne $deadline -or $Row.elapsed_s -le 0 -or $Row.elapsed_s -gt $deadline -or
        $Row.cpu_count -ne 1 -or $Row.cpu_id -lt 0 -or $Row.memory_mb -ne 2048 -or
        $Row.peak_rss_kib -le 0 -or $Row.peak_rss_kib -gt 2097152 -or
        $graph.entry -cne $source -or $config.target -cne 'x86_64-windows' -or
        $config.entry -cne 'main' -or $config.fuel -ne 200000 -or $config.mir_limits -ne 16777216 -or
        $units -isnot [array] -or $units.Count -ne $count -or $units[-1] -cne $source -or
        $graph.sources.Count -ne $count -or $Row.argv -isnot [array] -or $Row.argv.Count -ne (3 + $count) -or
        $Row.argv[0] -cne '_build/dev/P' -or $Row.argv[1] -cne $source -or $Row.argv[2] -cne $image) {
        throw "Unexpected Anvil build for $name"
    }
    $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $prefix = if ($Out -ceq '_build/anvil_frontend') {
        $base = '(?:std|runtime(?:/platform)?)/[a-z0-9_]+'
        $other = switch -CaseSensitive ($name) {
            'analyzer_ast'   { 'compiler/(?:base|ast)|tools/(?:analyze/[a-z_]+|quality/order)' }
            'analyzer_lines' { 'compiler/[a-z_]+|tools/(?:analyze/[a-z_]+|quality/order|repo_gate/checker_boundary_paths)' }
            'parser_contract' { 'compiler/(?:[a-z_]+|native/nat_index)' }
            default { throw "Unknown frontend program $name" }
        }
        "^(?:$base|$other)\.ouro$"
    } elseif ($name -ceq 'extract_large_literal') {
        '^(?:(?:std|runtime|tools/analyze)/.+|compiler/(?:base|ast)|tools/quality/order)\.ouro$'
    } elseif ($name -ceq 'application') {
        '^(?:(?:std|runtime)/.+|tools/(?:app_surface_lib|quality/json_surface))\.ouro$'
    } else { '^(std|runtime)/.+\.ouro$' }
    for ($i = 0; $i -lt $count; $i++) {
        $unit = $units[$i]
        if ($unit -isnot [string] -or !$unique.Add($unit) -or $unit -cne $Row.argv[$i + 3] -or
            ($i -lt $count - 1 -and $unit -cnotmatch $prefix)) {
            throw "Unexpected input for $name at index $i"
        }
        Confirm-Source $unit $graph.sources[$unit]
    }
    $pe = $Row.image
    Confirm-Source $image $pe.sha256
    $libraries = if ($Out -ceq '_build/anvil_io' -and $name -ceq 'main') {
        'advapi32.dll','bcrypt.dll','kernel32.dll','shell32.dll'
    } elseif ($Out -ceq '_build/anvil_io' -and $name -ceq 'helper') {
        'kernel32.dll','shell32.dll'
    } else { ,@('kernel32.dll') }
    if ($pe.machine -cne 'x86_64' -or $pe.imports -isnot [array] -or $pe.imports.Count -ne $libraries.Count -or
        $pe.bytes -ne (Get-Item -LiteralPath $image).Length -or
        $pe.sha256 -cne (Get-Digest $image)) {
        throw "Wrong executable for $name"
    }
    for ($i = 0; $i -lt $libraries.Count; $i++) {
        $lib = $pe.imports[$i]
        if ($lib -isnot [string] -or !$lib.Equals($libraries[$i], [StringComparison]::Ordinal)) {
            throw "Wrong runtime import for $name at $i"
        }
    }
}

function Confirm-Frontend($Dir, [string] $Layout, [bool] $Form, [bool] $Unit, [switch] $Depth) {
    $cwd = (Get-Item -LiteralPath $dir).FullName
    # Match the native programs' argv, including the deliberately dirty formatter input.
    $steps = [ordered]@{ 'check' = 'main' }
    if ($Depth) {
        if ($Form -or $Unit) { throw 'Unexpected depth checker options' }
        Confirm-Folder $dir 3
        Lock-ClientFile $locks "$dir/main.ouro"
    } elseif ($Form) {
        $steps += [ordered]@{ 'form-format' = 'main'; 'form-format-core' = 'main'; 'form-format-idempotent' = 'main' }
        Confirm-Folder $dir 7
    } else {
        $steps += [ordered]@{
            'lint-clean' = 'main'; 'fmt-layout' = 'main'; 'fmt-check-clean' = 'main'
            'fmt-check-dirty' = 'messy'; 'fmt-roundtrip' = 'messy'; 'fmt-idempotent' = 'messy'
            'fmt-core-equality' = 'messy'; 'comment-core-equality' = 'commented'; 'alpha-core-equality' = 'renamed'
        }
        Confirm-Folder $dir 18
        Confirm-Bytes "$dir/messy.ouro" $Layout
    }
    Confirm-Bytes "$dir/main.ouro" $Layout
    $original = $null
    foreach ($step in $steps.Keys) {
        $stem = $steps[$step]
        $source = (Get-Item -LiteralPath "$dir/$stem.ouro").FullName
        $code = if ($step -ceq 'fmt-check-dirty') { 1 } else { 0 }
        if ($step -ceq 'check' -or $step -ceq 'form-format-core' -or $step -clike '*-core-equality') {
            $file = (Get-Item -LiteralPath "$dir/$stem.checked").FullName
            $words = @((Get-Item $checker).FullName, 'check', $source, '999999')
            if ($Unit) { $words += @('--unit', $source) }
            $words += @('--emit-checked-program', $file)
            $snapshot = if ($Form -and $step -ceq 'check') { "$dir/original.checked" } else { $file }
            Lock-ClientFile $locks $snapshot
            $core = [IO.File]::ReadAllText($snapshot).Replace("`r`n","`n").Replace("`r","`n")
            if ($step -ceq 'check') { $original = $core }
            if (!$core.StartsWith("ouro.checked-program.v1`n") -or $core -cne $original) {
                throw "Changed saved core for $step"
            }
        } elseif ($step -ceq 'lint-clean') {
            $words = @((Get-Item $lint).FullName, $source)
        } elseif ($step -clike 'fmt-check-*') {
            $words = @((Get-Item $fmt).FullName, '--check', $source)
        } else {
            $words = @((Get-Item $fmt).FullName, $source)
        }
        $info = Confirm-Observation "$dir/$step" $cwd $step $words $code
        if ($words[0] -ceq (Get-Item $checker).FullName -and !$info.stdout.Contains('CHECK_OK')) { throw "Missing checker output for $step" }
        if ($words.Count -eq 2 -and $step -cne 'lint-clean' -and
            $info.stdout.Replace("`r`n","`n") -cne $Layout) { throw "Wrong formatter output for $step" }
    }
}

function Confirm-FixerFrontend($Case) {
    $dir = (Get-Item -LiteralPath $fixerFront).FullName
    Confirm-Folder $dir 15
    $source = (Get-Item -LiteralPath "$dir/fixable.ouro").FullName
    $target = (Get-Item -LiteralPath "$dir/fixable.checked").FullName
    Confirm-Bytes $source $Case.source
    foreach ($core in "$dir/review.checked",$target) {
        Lock-ClientFile $locks $core
        $text = [IO.File]::ReadAllText($core).Replace("`r`n","`n").Replace("`r","`n")
        if ($text -cnotmatch '\Aouro\.checked-program\.v1\n(?:(?:0|[1-9][0-9]*) )+\n\z') {
            throw "Malformed fixer snapshot $core"
        }
    }
    $program = (Get-Item $fixer).FullName
    $check = @((Get-Item $checker).FullName,'check',$source,'999999','--emit-checked-program',$target)
    $steps = [ordered]@{
        'check-original' = $check
        'fix-check-dirty' = @($program,'--check',$source)
        'fix-output' = @($program,$source)
        'fix-review-write' = @($program,'--write',$source)
        'fix-review-retained' = @($program,'--check',$source)
        'fix-syntax-rejected' = $check
        'fix-syntax-dirty' = @($program,'--check',$source)
        'fix-certified-syntax' = @($program,$source)
        'check-fixed' = $check
        'fix-idempotent' = @($program,$source)
        'fix-check-clean' = @($program,'--check',$source)
        'fix-lint-clean' = @((Get-Item $lint).FullName,$source)
    }
    foreach ($step in $steps.Keys) {
        $code = if ($step -cin 'fix-check-dirty','fix-review-retained','fix-syntax-rejected','fix-syntax-dirty') { 1 } else { 0 }
        $info = Confirm-Observation "$dir/$step" $dir $step $steps[$step] $code
        $stdout = ''
        $stderr = $info.stderr.Replace("`r`n","`n")
        if ($step -clike 'check-*') {
            $stdout = "CHECK_OK`n"
            if ($stderr.Length) { throw "Checker diagnostics for $step" }
        } elseif ($step -cin 'fix-check-dirty','fix-output','fix-review-write','fix-review-retained') {
            if (!$stderr.Contains('review-required suggestions (not applied)') -or !$stderr.Contains('dead-let:')) {
                throw "Missing review-only proposal for $step"
            }
            if ($step -ceq 'fix-output') { $stdout = $Case.original }
        } elseif ($step -ceq 'fix-syntax-rejected') {
            if ($stderr -cnotmatch 'CErr code=10 det=102(?![A-Za-z0-9_-])') { throw 'Wrong syntax diagnostic' }
        } elseif ($step -ceq 'fix-syntax-dirty') {
            if (!$stderr.Contains('double-semi:')) { throw 'Wrong syntax edit' }
        } else {
            if ($step -cin 'fix-certified-syntax','fix-idempotent') { $stdout = $Case.source }
            if ($stderr.Length) { throw "Unexpected fixer diagnostics for $step" }
        }
        if (![string]::Equals($info.stdout, $stdout, [StringComparison]::Ordinal)) {
            throw "Unexpected fixer output for $step"
        }
    }
}

function Read-Case($Section, $Item, [int] $Index) {
    $units = 20
    if ($Section -ceq 'runtime') {
        $seed = $Index + 1
        $name = "surface-$seed"
        if ($Item.case -cne $name) { throw "Wrong Anvil case at index $Index" }
        $expected = $Item.runtime_output
    } elseif ($Section -ceq 'depth') {
        $name = 'backend_depth'
        $seed = 1
        $expected = 'S ' + ('(S ' * 10000) + 'Z' + (')' * 10000) + " : Nat`n"
        if ($Item.Count -ne 5 -or $Item.recipe -cne $name -or $Item.source -isnot [string] -or
            !$Item.source -or $Item.expected -isnot [long] -or $Item.expected -ne 10001 -or
            ![string]::Equals($Item.runtime_output, $expected, [StringComparison]::Ordinal)) {
            throw 'Wrong backend depth inputs'
        }
    } elseif ($Section -ceq 'frontend') {
        $name = @('analyzer_ast','analyzer_lines','parser_contract')[$Index]
        $units = @(76,111,83)[$Index]
        $seed = 1
        $expected = $Item.expected_stdout
        if ($Item.Count -ne 4 -or $Item.recipe -cne $name -or $Item.source -isnot [string] -or
            !$Item.source -or $expected -isnot [string] -or !$expected.EndsWith("`n") -or
            $expected.Split("`n").Length -ne @(184,11,41)[$Index]) {
            throw "Wrong frontend inputs at index $Index"
        }
    } elseif ($Section -ceq 'library') {
        $name = @('strings','paths','data','crypto','protocols','tables','helpers','workflow','application')[$Index]
        $units = @(69,66,69,70,80,74,66,96,98)[$Index]
        $seed = 1
        $expected = $Item.expected_stdout
        if ($Item.Count -ne 4 -or $Item.recipe -cne "stdlib_$name" -or $Item.source -isnot [string] -or
            !$Item.source -or $expected -isnot [string] -or !$expected.EndsWith("`n")) {
            throw "Wrong library inputs at index $Index"
        }
    } elseif ($Section -ceq 'forms') {
        $name = $Item.name
        $seed = 1
        $value = $Item.expected
        $unit = $name -cin 'if-let-effectful-once','coalesce-lazy-fallback','destructure-effectful-subject','handler','handler-two-ops'
        if ($Item.Count -ne 5 -or $name -isnot [string] -or $name -cnotmatch '^[a-z][a-z-]+$' -or
            $value -isnot [long] -or $value -lt 0 -or $value -gt 153 -or $Item.source -isnot [string] -or
            $Item.formatted -isnot [string] -or $Item.units_needed -isnot [bool] -or $Item.units_needed -ne $unit) {
            throw "Wrong form inputs at index $Index"
        }
        $layout = $Item.source
        if ($name -ceq 'named-call') {
            $layout = $layout.Replace('combine(back :=, front :=);','combine(back := , front := );')
            if ($layout -ceq $Item.source) { throw 'Missing named argument shorthand' }
        }
        if (![string]::Equals($Item.formatted, $layout, [StringComparison]::Ordinal)) { throw "Wrong layout for $name" }
        $expected = if ($value -eq 0) { "Z : Nat`n" } else {
            'S ' + ('(S ' * ($value - 1)) + 'Z' + (')' * ($value - 1)) + " : Nat`n"
        }
    } elseif ($Section -ceq 'fixer') {
        $name = 'fixer'
        $seed = 1
        $expected = "S Z : Nat`n"
        if ($Item.Count -ne 6 -or $Item.recipe -cne 'fixer' -or $Item.expected_stdout -cne $expected -or
            !$Item.original.EndsWith("def result : Nat := let unused : Nat := 1 in S Z;`n",[StringComparison]::Ordinal) -or
            !$Item.source.EndsWith("def result : Nat := S Z;`n",[StringComparison]::Ordinal) -or
            $Item.dirty -cne $Item.source.Insert($Item.source.Length - 1,';')) { throw 'Wrong fixer inputs' }
    } elseif ($Section -ceq 'saved') {
        $name = @('applied_lambda_match','do_case_binding')[$Index]
        $seed = @(100248,1)[$Index]
        $value = @(12,4)[$Index]
        $key = @('regression-applied_lambda_match','surface-1-form-do-case-binding')[$Index]
        $expected = 'S ' + ('(S ' * ($value - 1)) + 'Z' + (')' * ($value - 1)) + " : Nat`n"
        $profile = @('nightly','pr')[$Index]
        if ($Item.Count -ne 6 -or $Item.profile -cne $profile -or
            $Item.case -cne $key -or $Item.name -cne $name -or $Item.input.expected -ne $value -or
            $Item.runtime_output -cne $expected) { throw "Wrong saved Anvil case at index $Index" }
    } else {
        $name = @('extract_large_literal','json_array_trailing_comma')[$Index]
        $seed = 1
        $units = @(76,80)[$Index]
        $expected = @("1`n","false`n")[$Index]
        if ($Item.Count -ne 4 -or $Item.recipe -cne @('analyzer_ast','stdlib_protocols')[$Index] -or
            $Item.expected_stdout -cne $expected) {
            throw "Wrong Anvil recipe at index $Index"
        }
    }
    if (($Section -cne 'forms' -and ($Item.seed -isnot [long] -or $Item.seed -ne $seed)) -or
        $expected -isnot [string] -or !$expected) {
        throw "Unexpected inputs for $name"
    }
    if ($Section -cin 'saved','recipes') {
        $record = Get-Content -LiteralPath "$saved/$name.json" -Raw | ConvertFrom-Json -AsHashtable
        $source = if ($Section -ceq 'saved') { $Item.input.source } else { $Item.source }
        if ($record.kind -cne 'ouro.smith-surface-regression.v1' -or $record.name -cne $name -or
            $record.seed -ne $seed -or $source -isnot [string] -or
            ![string]::Equals($record.input.source, $source, [StringComparison]::Ordinal)) {
            throw "Stale Anvil regression $name"
        }
    }
    return @{ name = $name; seed = $seed; units = $units; expected = $expected }
}

function Invoke-Batch($Section, $Program, $Label, $Rows, $Digest, [int] $Count, [int] $Processes) {
    $out = "_build/anvil_$Section"
    $flag = $Label.ToLowerInvariant()
    $log = if ($Section -ceq 'runtime') { '_build/' } else { "_build/$Section-" }
    if ($Rows -isnot [array] -or $Rows.Count -ne $Count -or (Test-Path -LiteralPath $out)) {
        throw "Incomplete or stale Anvil batch $Section"
    }
    Confirm-Folder "$bundle/$Section" $Count
    ./.github/scripts/native-streams.ps1 -Program $Program -Log ($log + 'generate') -Words @("--$flag-inputs") `
        -ExitCode 0 -StderrText '' -StdoutText "ANVIL_$($Label)_INPUTS: PASS cases=$Count`n"
    Confirm-Folder $out 2
    Confirm-Folder "$out/src" $Count
    Confirm-Source "$out/inputs.json" $Digest
    $items = Get-Content -LiteralPath "$out/inputs.json" -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
    if ($items -isnot [array] -or $items.Count -ne $Count) { throw "Incomplete manifest for $Section" }
    Move-Item -LiteralPath "$bundle/$Section" -Destination "$out/bin"
    $cases = @(for ($i = 0; $i -lt $Count; $i++) {
        $case = Read-Case $Section $items[$i] $i
        Confirm-Build $out $Rows[$i] $case
        $case
    })
    $lines = @($cases | ForEach-Object { "ANVIL_RUNTIME_OK $($_.name)" })
    $text = ($lines -join "`n") + "`nANVIL_$($Label)_RUN: PASS cases=$Count processes=$Processes`n"
    if ($Section -ceq 'forms') {
        # The 205 child processes each have their own 20-second limit.
        & $Program --forms 1> "$($log)execute.log" 2> "$($log)execute.err"
        if ($LASTEXITCODE -ne 0) {
            Get-Content "$($log)execute.err" -Tail 10
            throw 'Anvil forms failed'
        }
        Confirm-Bytes "$($log)execute.log" $text
        Confirm-Bytes "$($log)execute.err" ''
    } else {
        ./.github/scripts/native-streams.ps1 -Program $Program -Log ($log + 'execute') -Words @("--$Section") `
            -ExitCode 0 -StderrText '' -StdoutText $text
    }
    Confirm-Folder $out 4
    Confirm-Folder "$out/results" $Count
    Confirm-Folder "$out/bin" $Count
    Confirm-Folder "$out/src" $Count
    for ($i = 0; $i -lt $Count; $i++) {
        $case = $cases[$i]
        Confirm-Build $out $Rows[$i] $case
        $name = $case.name
        $dir = "$out/results/$name"
        $exe = (Get-Item -LiteralPath "$out/bin/$name.exe").FullName
        $info = Confirm-Observation $dir (Get-Item -LiteralPath $dir).FullName $name @($exe) 0
        if (![string]::Equals($info.stdout, $case.expected, [StringComparison]::Ordinal) -or $info.stderr.Length) {
            throw "Unexpected runtime output for $name"
        }
    }
    if ($Section -ceq 'saved') {
        Confirm-Folder $front 2
        Confirm-Frontend "$front/$($items[0].case)" $items[0].input.source $false $false
        Confirm-Frontend "$front/$($items[1].case)" $items[1].input.source $true $false
    } elseif ($Section -ceq 'forms') {
        Confirm-Folder $formsFront $Count
        foreach ($item in $items) {
            Confirm-Frontend "$formsFront/surface-1-form-$($item.name)" $item.formatted $true $item.units_needed
        }
    } elseif ($Section -ceq 'fixer') {
        Confirm-FixerFrontend $items[0]
    } elseif ($Section -ceq 'depth') {
        Confirm-Frontend $depthFront $items[0].source $false $false -Depth
    }
}

try {
    $images = @('_build/bin/coil.exe','_build/bin/ouro-native-build.exe',
        $client, $runner, $fixer, '_build/bin/ouro-fix-check.exe', $checker, $fmt, $lint, '_build/bin/ouro-lint-style.exe',
        '_build/bin/ouro-clippy-grade-firewall.exe', '_build/bin/ouro-clippy-structural.exe')
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    Lock-ClientFile $locks 'quality/smith/strategies.json'
    Lock-ClientFile $locks 'quality/smith/diagnostic_contract.json'
    $saved = 'quality/smith/regressions'
    Confirm-Folder $saved 13
    foreach ($file in Get-ChildItem -LiteralPath $saved -Force) {
        Lock-ClientFile $locks $file.FullName
    }
    Confirm-Folder $bundle 10
    Lock-ClientFile $locks $receipt
    if ((Get-Digest $receipt) -cne $env:RUNTIME_DIGEST -or (Test-Path -LiteralPath $front) -or
        (Test-Path -LiteralPath $depthFront) -or (Test-Path -LiteralPath $fixerFront) -or (Test-Path -LiteralPath $formsFront)) {
        throw 'Changed Anvil runtime receipt or stale output'
    }
    $build = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json -AsHashtable
    if ($build.depth_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.frontend_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.library_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.form_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.fixer_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.saved_inputs -cnotmatch '^[0-9a-f]{64}$' -or $build.recipe_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.source_revision -cne $env:GITHUB_SHA -or $build.producer_sha256 -cne $env:PRODUCER_SHA -or
        $build.surface_positives -cne $env:SURFACE_POSITIVES) {
        throw 'Wrong Anvil runtime producer or inputs'
    }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    Invoke-Batch runtime $client RUNTIME $build.rows $env:SURFACE_POSITIVES 40 40
    Invoke-Batch saved $client SAVED $build.saved $build.saved_inputs 2 16
    Invoke-Batch recipes $runner RECIPE $build.recipes $build.recipe_inputs 2 2
    Invoke-Batch fixer $client FIXER $build.fixer $build.fixer_inputs 1 13
    Invoke-Batch forms $client FORMS $build.forms $build.form_inputs 41 205
    Invoke-Batch library $runner LIBRARY $build.library $build.library_inputs 9 9
    Invoke-Batch frontend $runner FRONTEND $build.frontend $build.frontend_inputs 3 3
    Invoke-Batch depth $client DEPTH $build.depth $build.depth_inputs 1 2
    Invoke-AnvilIO $build
    Invoke-AnvilIOCheck
    Confirm-Folder $bundle 1
    Confirm-Folder $saved 13
    foreach ($path in $hashes.Keys) {
        if ((Get-Digest $path) -cne $hashes[$path]) { throw "Input changed during execution $path" }
    }
    if ((Get-Digest $receipt) -cne $env:RUNTIME_DIGEST) { throw 'Anvil runtime receipt changed during execution' }
    Write-Host 'Verified 101 development builds, 100 Windows runtime observations and 192 frontend checks'
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
