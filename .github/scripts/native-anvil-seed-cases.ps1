# The native client validates the recorded processes. Keep their files
# read-only and independently check the producer and tool receipts.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
. ./.github/scripts/native-anvil-build.ps1
. ./.github/scripts/native-anvil-typed-replay.ps1
. ./.github/scripts/native-anvil-user-images.ps1
. ./.github/scripts/native-anvil-cache-receipts.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
$runner = '_build/bin/ouro-suite-anvil-run.exe'
$images = @($runner, '_build/bin/coil.exe', '_build/bin/ouro-native-build.exe',
    '_build/bin/ouro-suite-anvil-surface.exe', '_build/bin/ouro-suite-anvil-typed.exe',
    '_build/bin/ouro-anvil-module.exe', '_build/bin/ouro-anvil-cache.exe',
    '_build/bin/ouro-tools.exe',
    '_build/bin/ouro-suite-anvil-positive.exe', '_build/bin/ouro-anvil-check.exe',
    '_build/bin/ouro-lint.exe', '_build/bin/ouro-fmt.exe', '_build/bin/ouro-fix.exe', '_build/bin/ouro-lint-style.exe',
    '_build/bin/ouro-test.exe', '_build/bin/ouro-suite-anvil-status.exe',
    '_build/bin/ouro-eval.exe', '_build/bin/ouro-doc.exe', '_build/bin/ouro-lsp.exe', '_build/bin/ouro-fix-check.exe',
    '_build/bin/ouro-clippy-grade-firewall.exe', '_build/bin/ouro-clippy-structural.exe')
$root = $PWD.Path.Replace('\','/')
$receipt = '_build/seed-inputs/accepted-tools-surface/runtime-images/build.json'
$log = '_build/results/anvil-seed-cases'
$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT

function Protect-Tree([string] $Folder) {
    $dir = Get-Item -LiteralPath $Folder -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected directory $Folder"
    }
    foreach ($item in Get-ChildItem -LiteralPath $Folder -Force) {
        $path = "$Folder/$($item.Name)"
        if ($item.PSIsContainer) { Protect-Tree $path }
        elseif (!$hashes.ContainsKey($path)) {
            Lock-ClientFile $locks $path
            $hashes.Add($path, (Get-Digest $path))
        }
    }
}

function Import-AnvilGroup([string] $Archive, [string] $Group) {
    $dest = "_build/$Group"
    if (Test-Path -LiteralPath $dest) { throw "Reused Anvil group $Group" }
    Move-Item -LiteralPath "$Archive/$Group" -Destination $dest
    Protect-Tree $dest
}

function Confirm-IOReplay([string] $Base, $Build) {
    $rows = $Build.io
    if ($rows -isnot [array] -or $rows.Count -ne 2 -or
        $Build.io_inputs -cne '09ee12c2b54e7fb36aa4689c955768a6bc66dafed5f8e12c63b3f06da77e2123') {
        throw 'Unexpected runtime_io replay inventory'
    }
    Confirm-Source "$Base/inputs.json" $Build.io_inputs
    $cases = @(@{name='main';seed=1;units=88}, @{name='helper';seed=1;units=71})
    foreach ($i in 0,1) { Confirm-Build $Base $rows[$i] $cases[$i] }
    Confirm-Source "$Base/bin/process helper.exe" $rows[1].image.sha256
    Confirm-Source "$Base/results/stdin.bin" 'a77109e8e1c5c40c6e041418910bf5a2b67b7c91cc099a6516c1eff5cfa06b6a'
    Confirm-Source "$Base/bin/stdin-expected.bin" '9f8db6f07d3c8dd4027ca04fcb9ac7ffac37340ae3cc1e20e03923b7151df4dd'
}

function Confirm-ReplayPrograms([string[]] $Sections) {
    Confirm-Source $receipt $env:RUNTIME_DIGEST
    $build = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json -AsHashtable
    foreach ($section in $Sections) {
        $base = "_build/anvil_$section"
        if ($section -ceq 'io') {
            Confirm-IOReplay $base $build
            continue
        }
        $rows = $build[$section]
        $field = switch ($section) { forms { 'form_inputs' } recipes { 'recipe_inputs' } default { $section + '_inputs' } }
        $count = switch ($section) { forms { 41 } saved { 2 } recipes { 2 } library { 9 } frontend { 3 } parity_runtime { 16 } fixer { 1 }
            default { throw "Unknown replay section $section" } }
        if ($build[$field] -cnotmatch '^[0-9a-f]{64}$' -or $rows -isnot [array] -or $rows.Count -ne $count) {
            throw "Unexpected replay receipt for $section"
        }
        Confirm-Source "$base/inputs.json" $build[$field]
        $items = Get-Content -LiteralPath "$base/inputs.json" -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
        if ($items -isnot [array] -or $items.Count -ne $count) { throw "Wrong inputs for $section" }
        for ($i = 0; $i -lt $count; $i++) {
            $case = switch ($section) {
                forms {
                    $name = $items[$i].name
                    if ($name -isnot [string] -or $name -cnotmatch '^[a-z][a-z-]+$') { throw 'Invalid form name' }
                    @{ name = $name; seed = 1; units = 20 }
                }
                saved {
                    @{ name = @('applied_lambda_match','do_case_binding')[$i]; seed = @(100248,1)[$i]; units = 20 }
                }
                recipes {
                    @{ name = @('extract_large_literal','json_array_trailing_comma')[$i]; seed = 1; units = @(78,82)[$i] }
                }
                library {
                    $name = @('strings','paths','data','crypto','protocols','tables','helpers','workflow','application')[$i]
                    if ($items[$i].recipe -cne "stdlib_$name") { throw "Wrong library recipe at index $i" }
                    @{ name = $name; seed = 1; units = @(71,68,71,72,82,76,68,98,100)[$i] }
                }
                parity_runtime {
                    $name = $items[$i].name
                    if ($name -isnot [string] -or $name -cnotmatch '^[a-z][a-z-]+$') { throw 'Invalid parity name' }
                    $units = if ($name -ceq 'imports-selective-transitive') { 23 }
                        elseif ($name.StartsWith('imports',[StringComparison]::Ordinal)) { 22 } else { 20 }
                    @{ name = $name; seed = 1; units = $units }
                }
                fixer {
                    if ($items[$i].recipe -cne 'fixer' -or $items[$i].original -isnot [string]) {
                        throw 'Wrong fixer inputs'
                    }
                    Confirm-Bytes '_build/anvil_fixer_frontend/review-after.ouro' $items[$i].original
                    @{ name = 'fixer'; seed = 1; units = 20 }
                }
                frontend {
                    $name = @('analyzer_ast','analyzer_lines','parser_contract')[$i]
                    if ($items[$i].recipe -cne $name) { throw "Wrong frontend recipe at index $i" }
                    @{ name = $name; seed = 1; units = @(78,113,85)[$i] }
                }
            }
            Confirm-Build $base $rows[$i] $case
        }
    }
}

function Confirm-ReplayImages {
    Confirm-Folder 'quality/smith/regressions' 13
    Confirm-ReplayPrograms @('forms','saved','recipes')
    Confirm-Source '_build/anvil_regressions_check/inputs.json' $env:REPLAY_NEGATIVES
}

function Invoke-RecipeCoverage([ValidateSet('library','frontend','io')] [string] $Section, [string] $Expected) {
    Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' "anvil_$Section"
    Confirm-ReplayPrograms @($Section)
    $prefix = "_build/results/anvil-$Section-coverage"
    $group = if ($Section -ceq 'io') { 'runtime_io' } else { $Section }
    & $runner --recipe-coverage $root $group 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil $Section coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $Expected) { throw "Wrong Anvil $Section coverage" }
    Confirm-ReplayPrograms @($Section)
}

function Invoke-UserCoverage {
    Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' 'anvil_user_runner'
    $folder = '_build/anvil_user_runner'
    Confirm-Source "$folder/inputs.json" '0fedc93ee72865ea226c2fe9b62e2ffc2597ee633b06ed4d11bac9c1b890c81f'
    Confirm-Bytes "$folder/images.json" (Get-AnvilUserReceipt $folder $false)
    $prefix = '_build/results/anvil-user-coverage'
    & $runner --user-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil user coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:USER_COVERAGE) { throw 'Wrong Anvil user coverage' }
    Confirm-Bytes "$folder/images.json" (Get-AnvilUserReceipt $folder $false)
}

function Confirm-ModuleRecords {
    $suffix = '_build/anvil_module_suffixes'
    Confirm-Source "$suffix/inputs.json" 'd0870d5674dff48decc7310d57ba9459032243cd6080eda5a53e03a2e6c99fad'
    Confirm-Source "$suffix/suffix-1/stdout.bin" '38d3cf27e582fcccc6cae84d4cc8ff42d67acba4993bd5b73bcb64e5f0c0a624'
    Confirm-Source "$suffix/suffix-2/stdout.bin" '357683d9fcd64e7f701123124ab6d47584b24cfc0e50a93e4b51e61aac4dc41c'
    $folder = '_build/anvil_module_cache'
    $bank = "$folder/mc-1/selfhost-modules"
    $caseRoot = "$folder/case"
    $plan = "$folder/inputs.json"
    Confirm-Source $plan 'a081598474734ec69e1afda22d99bb6d7b2187219c5b652c49ba241b2e253e90'
    $manifest = Get-Content -LiteralPath $plan -Raw | ConvertFrom-Json -AsHashtable
    $scriptFile = 'scripts/selfhost_module_cache.py'
    Lock-ClientFile $locks $scriptFile
    $toolKey = Get-ToolKey
    Confirm-Folder "$bank/direct" 3
    Confirm-Folder "$bank/closure" 4
    $initial = $manifest.files[0][1]
    Confirm-CacheDocument cold $initial "$caseRoot/cold.json" 0 0
    Confirm-CacheDocument warm $initial "$caseRoot/warm.json" 2 2
    Confirm-CacheDocument disabled $initial "$caseRoot/disabled.json" 0 0
    Confirm-CacheDocument changed $manifest.changed "$caseRoot/changed.json" 1 0
}

function Invoke-ModuleCoverage {
    foreach ($section in 'module_suffixes','module_cache') {
        Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' "anvil_$section"
    }
    Confirm-ModuleRecords
    $prefix = '_build/results/anvil-module-coverage'
    & $runner --module-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil module coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:MODULE_COVERAGE) { throw 'Wrong Anvil module coverage' }
    Confirm-ModuleRecords
}

function Invoke-ImportCoverage {
    Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' 'anvil_import_modules'
    # Same seed-one source manifest as native-anvil-imports.ps1.
    Confirm-Source '_build/anvil_import_modules/inputs.json' '23145d6b69ec474100d037fb419616dc4a73544b9f62f599f4ea7b900687994d'
    $prefix = '_build/results/anvil-import-coverage'
    & $runner --import-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil import coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:IMPORT_COVERAGE) { throw 'Wrong Anvil import coverage' }
}

function Invoke-EditorCoverage {
    foreach ($section in 'text','lint_clean') {
        Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' "anvil_$section"
    }
    Confirm-Source '_build/anvil_text/inputs.json' $env:SURFACE_TEXT
    Confirm-Source '_build/anvil_lint_clean/inputs.json' $env:SURFACE_LINT_CLEAN
    $prefix = '_build/results/anvil-editor-coverage'
    & $runner --editor-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil editor coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:EDITOR_COVERAGE) { throw 'Wrong Anvil editor coverage' }
}

function Invoke-ToolCoverage {
    foreach ($section in 'fixer','fixer_frontend','documentation','lsp','missing_golden') {
        Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' "anvil_$section"
    }
    Confirm-Source '_build/anvil_documentation/inputs.json' $env:SURFACE_DOCUMENTATION
    Confirm-Source '_build/anvil_lsp/inputs.json' $env:SURFACE_LSP
    Confirm-ReplayPrograms @('fixer')
    $prefix = '_build/results/anvil-tool-coverage'
    & $runner --tool-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil tool coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:TOOL_COVERAGE) { throw 'Wrong Anvil tool coverage' }
    Confirm-ReplayPrograms @('fixer')
}

function Confirm-ContractPrograms {
    Confirm-Source $receipt $env:RUNTIME_DIGEST
    $build = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json -AsHashtable
    if ($build.depth_inputs -cnotmatch '^[0-9a-f]{64}$' -or
        $build.depth -isnot [array] -or $build.depth.Count -ne 1) {
        throw 'Unexpected depth replay receipt'
    }
    Confirm-Source '_build/anvil_depth/inputs.json' $build.depth_inputs
    Confirm-Build '_build/anvil_depth' $build.depth[0] @{ name = 'backend_depth'; seed = 1; units = 20 }
    # The three checker controls are copies of the helper. Normal manifest
    # captures continue to use ouro-test from the verified bin directory.
    $test = Get-Digest '_build/bin/ouro-test.exe'
    $helper = Get-Digest '_build/bin/ouro-suite-anvil-status.exe'
    foreach ($case in 'status-139','status-2','status-0') {
        $bin = "_build/anvil_manifest_status/$case"
        Confirm-Source "$bin/ouro-test.exe" $test
        Confirm-Source "$bin/coil.exe" $helper
    }
}

function Invoke-ContractCoverage {
    foreach ($section in 'manifest','manifest_status','depth','depth_frontend') {
        Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' "anvil_$section"
    }
    Confirm-Source '_build/anvil_manifest/inputs.json' $env:SURFACE_MANIFEST
    Confirm-ContractPrograms
    $prefix = '_build/results/anvil-contract-coverage'
    & $runner --contract-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil contract coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:CONTRACT_COVERAGE) { throw 'Wrong Anvil contract coverage' }
    Confirm-ContractPrograms
}

function Invoke-ParityCoverage {
    foreach ($section in 'parity','parity_runtime') {
        Import-AnvilGroup '_build/seed-inputs/accepted-tools-surface' "anvil_$section"
    }
    Confirm-Source '_build/anvil_parity/inputs.json' $env:SURFACE_PARITY
    # The byte-search command reads this checkout, outside the two groups.
    $sources = ''
    foreach ($file in 'std/types.ouro','std/prelude.ouro','std/data.ouro','std/natx.ouro',
        'std/listx.ouro','std/string_prims.ouro','tests/string_search_cases.ouro') {
        Confirm-Source $file (Get-Digest $file)
        $sources += "$($hashes[$file])  $file`n"
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes($sources)
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne
        $env:PARITY_SEARCH) { throw 'Changed byte-search sources' }
    Confirm-ReplayPrograms @('parity_runtime')
    $prefix = '_build/results/anvil-parity-coverage'
    & $runner --parity-coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil parity coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:PARITY_COVERAGE) { throw 'Wrong Anvil parity coverage' }
    Confirm-ReplayPrograms @('parity_runtime')
}

function Confirm-SurfaceCoverage {
    $expectedReports = [ordered]@{
        seed = $env:SEED_COVERAGE
        replay = $env:REPLAY_COVERAGE
        library = $env:LIBRARY_COVERAGE
        frontend = $env:FRONTEND_COVERAGE
        io = $env:IO_COVERAGE
        editor = $env:EDITOR_COVERAGE
        contract = $env:CONTRACT_COVERAGE
        user = $env:USER_COVERAGE
        import = $env:IMPORT_COVERAGE
        parity = $env:PARITY_COVERAGE
        tool = $env:TOOL_COVERAGE
        module = $env:MODULE_COVERAGE
        typed = $env:TYPED_COVERAGE
    }
    foreach ($section in $expectedReports.Keys) {
        Confirm-Source "_build/results/anvil-$section-coverage.json" $expectedReports[$section]
    }
    foreach ($file in 'compiler/ast.ouro','tools/analyze/ast.ouro','compiler/token.ouro',
        'runtime/frontend_link.c','tools/lint_host.ouro') {
        Lock-ClientFile $locks $file
    }
    $program = '_build/bin/ouro-suite-anvil-surface.exe'
    $prefix = '_build/results/anvil-surface-coverage'
    & $program --inventory 1> "$prefix.inventory" 2> "$prefix.inventory.err"
    if ($LASTEXITCODE -ne 0) { throw 'Anvil source inventory failed' }
    Confirm-Bytes "$prefix.inventory.err" ''
    Confirm-Source "$prefix.inventory" $env:SURFACE_INVENTORY
    & $program --coverage 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw 'Anvil PR surface coverage failed' }
    Confirm-Bytes "$prefix.err" ''
    Confirm-Source "$prefix.json" $env:SURFACE_COVERAGE
}

function Confirm-SeedImages {
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    Confirm-Source $receipt $env:RUNTIME_DIGEST
    $build = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json -AsHashtable
    if ($build.source_revision -cne $env:GITHUB_SHA -or $build.producer_sha256 -cne $env:PRODUCER_SHA -or
        $build.surface_positives -cne $env:SURFACE_POSITIVES -or $build.rows -isnot [array] -or
        $build.rows.Count -ne 40) { throw 'Wrong Anvil runtime provenance' }
    foreach ($seed in 1..40) {
        $case = @{ name = "surface-$seed"; seed = $seed; units = 20 }
        Confirm-Build '_build/anvil_runtime' $build.rows[$seed - 1] $case
    }
}

function Confirm-SeedReport {
    $report = Get-Content -LiteralPath "$log.json" -Raw | ConvertFrom-Json -AsHashtable
    if ($report.Count -ne 1 -or $report.seed_cases -isnot [Collections.IDictionary] -or
        $report.seed_cases.Count -ne 256) { throw 'Incomplete seed report' }
    foreach ($count in $report.seed_cases.Values) {
        if ($count -isnot [long] -or $count -ne 1) { throw 'Wrong seed count' }
    }
    $plan = ConvertTo-Json -InputObject @($report.seed_cases.Keys) -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes("$plan`n")
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne
        $env:SURFACE_PLAN) { throw 'Unexpected seed IDs or order' }
    Confirm-Bytes "$log.json" ((ConvertTo-Json -InputObject $report -Depth 4 -Compress) + "`n")
    Confirm-Bytes "$log.err" ''
}

try {
    foreach ($suite in 'anvil-check','anvil-lint','surface','typed-library','typed-frontend') {
        $base = "_build/seed-inputs/accepted-tools-$suite"
        $stamp = "$base/results/anvil-accepted.txt"
        $imagesFile = "$base/results/tool-images.json"
        Lock-ClientFile $locks $stamp
        Lock-ClientFile $locks $imagesFile
        Confirm-Bytes $stamp "$env:GITHUB_SHA`n$env:GITHUB_RUN_ID`n$suite`n$root`n"
        if ((Get-FileHash -LiteralPath $imagesFile).Hash -cne $env:EXPECTED) { throw "Wrong tools for $suite" }
        if ($suite -cin 'typed-library','typed-frontend') { continue }
        $groups = if ($suite -ceq 'surface') { 'anvil_positive','anvil_runtime' } else { $suite.Replace('-','_') }
        foreach ($group in $groups) {
            Import-AnvilGroup $base $group
            $digest = if ($suite -ceq 'surface') { $env:SURFACE_POSITIVES } else { $env:SURFACE_NEGATIVES }
            Confirm-Source "_build/$group/inputs.json" $digest
        }
    }
    foreach ($file in 'quality/smith/strategies.json','quality/smith/diagnostic_contract.json') {
        Lock-ClientFile $locks $file
    }
    Confirm-SeedImages
    $env:PATH = ''
    $env:OURO_ROOT = $PWD.Path
    & $runner --seed-cases $root 1> "$log.json" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil seed replay failed with code $LASTEXITCODE" }
    Confirm-SeedReport
    $detail = '_build/results/anvil-seed-coverage'
    & $runner --seed-coverage $root 1> "$detail.json" 2> "$detail.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil seed coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$detail.err" ''
    if ((Get-Digest "$detail.json") -cne $env:SEED_COVERAGE) { throw 'Wrong Anvil seed coverage' }
    $report = Get-Content -LiteralPath "$detail.json" -Raw | ConvertFrom-Json -AsHashtable
    $ids = [ordered]@{ seed_cases = $report.coverage.seed_cases }
    Confirm-Bytes "$log.json" ((ConvertTo-Json -InputObject $ids -Depth 4 -Compress) + "`n")
    # Replay the original captures with the same runner. The
    # frontend directories contain individual captures, not input plans.
    foreach ($group in 'forms','forms_frontend','saved','saved_frontend','recipes','regressions_check') {
        $suite = if ($group -ceq 'regressions_check') { 'anvil-check' } else { 'surface' }
        Import-AnvilGroup "_build/seed-inputs/accepted-tools-$suite" "anvil_$group"
    }
    Protect-Tree 'quality/smith/regressions'
    Confirm-ReplayImages
    $replay = '_build/results/anvil-replay-coverage'
    & $runner --replay-coverage $root 1> "$replay.json" 2> "$replay.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil replay coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$replay.err" ''
    if ((Get-Digest "$replay.json") -cne $env:REPLAY_COVERAGE) { throw 'Wrong Anvil replay coverage' }
    Confirm-ReplayImages
    Invoke-RecipeCoverage library $env:LIBRARY_COVERAGE
    Invoke-RecipeCoverage frontend $env:FRONTEND_COVERAGE
    Invoke-TypedCoverage
    Invoke-RecipeCoverage io $env:IO_COVERAGE
    Invoke-UserCoverage
    Invoke-ModuleCoverage
    Invoke-ImportCoverage
    Invoke-EditorCoverage
    Invoke-ToolCoverage
    Invoke-ContractCoverage
    Invoke-ParityCoverage
    Confirm-SurfaceCoverage
    foreach ($file in $hashes.Keys) {
        if ((Get-Digest $file) -cne $hashes[$file]) { throw "Changed Anvil input $file" }
    }
    Confirm-SeedImages
} finally {
    $env:PATH, $env:OURO_ROOT = $oldPath, $oldRoot
    foreach ($stream in $locks) { $stream.Dispose() }
}
