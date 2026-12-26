# The native client validates every operation and verdict. Bind its rows to
# the approved plan, executable images and exact process arguments here.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-anvil-kernel.exe'
$worker = '_build/bin/ouro-compiler-smith.exe'
$retained = '_build/bin/ouro-suite-retained.exe'
$seeds = 'quality/smith/seeds.json'
$log = '_build/results/anvil-kernel'
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Confirm-AnvilCapture($Row, [string] $Image) {
    if ($Row.argv[0].Replace('\','/') -cne $Image -or $Row.capture_status -cne 'ok' -or
        $Row.capture_message -cne '' -or $Row.status -cne 'ok' -or $Row.exit_code -ne 0 -or
        $Row.timeout_ms -ne 20000 -or $Row.memory_mib -ne 2048 -or $Row.cpu_count -ne 1 -or
        $Row.stdout_limit -ne 16777216 -or $Row.stderr_limit -ne 16777216 -or
        $Row.stderr -cne '' -or !$Row.stdout) { throw "Invalid Anvil capture for $Image" }
}

function Get-AnvilFingerprint {
    $root = "$log-generator"
    if (Test-Path -LiteralPath $root) { throw 'Stale generator output' }
    & $program --generator-hash --out $root 1> "$root.log" 2> "$root.err"
    if ($LASTEXITCODE -ne 0) { throw 'Native generator capture failed' }
    Confirm-Folder $root 1
    Lock-ClientFile $locks "$root/generator.bin"
    $full = (Get-FileHash -LiteralPath "$root/generator.bin").Hash.ToLowerInvariant()
    $digest = $full.Substring(0, 16)
    Confirm-Bytes "$root.log" "$digest`n"
    Confirm-Bytes "$root.err" ''
    if ($env:DEVELOPMENT -ceq 'success' -and ![object]::Equals($env:GENERATOR_HASH, $digest)) {
        throw 'Generator differs from the reference producer'
    }
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$root-invalid" -ExitCode 1 `
        -Words @('--generator-hash', '--out', '_build/../invalid') `
        -StderrText "NATIVE_ANVIL_KERNEL: FAIL invalid release output`n"
    return $full
}

function Confirm-AnvilRecipe([string] $FullHash, $Reference, [string] $Image) {
    $Digest = $FullHash.Substring(0, 16)
    if ($Digest -cnotmatch '\A[0-9a-f]{16}\z') { throw 'Missing generator identity' }
    $recipe = [ordered]@{
        kind = 'ouro.smith-native-recipe.v1'
        profile = 'pr'
        seed = [int]$pr.seed_base
        depth = [int]$pr.depth
        max_defs = [int]$pr.max_defs
        generator_hash = $Digest
    }
    foreach ($case in 'current','stale') {
        $root = "$log-replay-$case"
        $source = "$root.json"
        if ((Test-Path -LiteralPath $source) -or (Test-Path -LiteralPath $root)) { throw "Stale Anvil output $root" }
        if ($case -ceq 'stale') {
            $head = if ($Digest[0] -ceq '0') { '1' } else { '0' }
            $recipe.generator_hash = $head + $Digest.Substring(1)
        }
        [IO.File]::WriteAllText((Join-Path $PWD $source), ($recipe | ConvertTo-Json -Compress))
        Lock-ClientFile $locks $source
        $words = @('--replay-recipe', $source, '--out', $root)
        if ($case -ceq 'current') {
            & $program @words 1> "$root.log" 2> "$root.err"
            if ($LASTEXITCODE -ne 0 -or (Get-Item "$root.err").Length -or
                @(Get-Content "$root.log").Count -ne 1) { throw 'Native recipe replay failed' }
            $row = Get-Content "$root.log" -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
            if ($row -isnot [Collections.IDictionary] -or !$row.Contains('failure') -or
                $null -ne $row.failure -or $row.argv -isnot [array] -or
                $row.argv.Count -ne $Reference.argv.Count -or
                ![object]::Equals($row.generator_hash, $Digest) -or ![object]::Equals($row.profile, 'pr')) {
                throw 'Invalid replay observation'
            }
            Confirm-AnvilCapture $row $Image
            # Preserve JSON types and compare strings ordinally, including embedded NULs.
            foreach ($field in 'seed','stdout','stderr','capture_status','capture_message','status','exit_code',
                'timeout_ms','memory_mib','cpu_count','stdout_limit','stderr_limit') {
                if (![object]::Equals($row[$field], $Reference.$field)) {
                    throw "Replay differs from the original kernel observation at $field"
                }
            }
            for ($i = 0; $i -lt $Reference.argv.Count; $i++) {
                if (![object]::Equals($row.argv[$i], $Reference.argv[$i])) { throw "Replay argument mismatch at $i" }
            }
        } else {
            ./.github/scripts/native-streams.ps1 -Program $program -Log $root -Words $words -ExitCode 1 `
                -StderrText "NATIVE_ANVIL_KERNEL: FAIL cannot replay native recipe: generator hash differs; recover its exact generator sources`n"
        }
        Lock-ClientFile $locks "$root/generator.bin"
        $bytesHash = (Get-FileHash -LiteralPath "$root/generator.bin").Hash.ToLowerInvariant()
        if ($bytesHash -cne $FullHash) { throw "Wrong generator sources for $case" }
        if ($case -ceq 'current') { $original = $bytesHash }
        elseif ($bytesHash -cne $original -or
            (Get-FileHash -LiteralPath "$log-replay-current/generator.bin").Hash.ToLowerInvariant() -cne $original) {
            throw 'Generator changed between replays'
        }
    }
}

# A new saved recipe requires generator-bound replay. Require an exact
# directory listing even when a native directory looks empty.
function Get-AnvilCorpusLayout {
    $base = 'quality/smith/corpus'
    $parent = (Get-Item -LiteralPath $base -Force).FullName
    [string[]]$names = foreach ($dir in [IO.Directory]::GetFileSystemEntries($parent)) {
        $item = Get-Item -LiteralPath $dir -Force
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unexpected corpus entry $dir"
        }
        if ($item.Name -ceq 'native' -and [IO.Directory]::GetFileSystemEntries($dir).Length) {
            throw 'Saved Anvil recipes require replay'
        }
        $item.Name
    }
    if ($names.Count -eq 1 -and $names[0] -ceq 'kernel') { return 'absent' }
    if ($names.Count -eq 2 -and $names -ccontains 'kernel' -and $names -ccontains 'native') { return 'empty' }
    throw 'Unexpected Anvil corpus inventory'
}

try {
    Confirm-ClientInputs $locks @($program, $worker, $retained) $seeds
    # Keep the kernel inventory, its sources and its external owners
    # stable through the final comparison with the observed coverage.
    foreach ($path in @(
        'compiler/core.ouro'
        'compiler/file_check_model.ouro'
        'compiler/primitive_model.ouro'
        'tests/compiler_smith_negative.ouro'
        'quality/smith/strategies.json'
        'scripts/frontend_host_suite.py'
        'tests/compiler_file_read_status_binding_tests.ouro'
        'tests/compiler_http_binding_tests.ouro'
        'tests/compiler_module_tests.ouro'
        'tests/compiler_primitive_binding_tests.ouro'
        'tests/compiler_primitive_registry_tests.ouro'
        'tests/compiler_process_bounded_registry_tests.ouro'
        'tests/compiler_result_tests.ouro'
        'tests/compiler_string_auth_tests.ouro'
        'tests/compiler_string_nf_tests.ouro'
    )) { Lock-ClientFile $locks $path }
    $plan = Get-Content $seeds -Raw | ConvertFrom-Json
    $pr = $plan.profiles.pr
    if ($plan.kind -cne 'ouro.smith-seeds.v1' -or $pr.seeds -ne 40) { throw 'Unexpected Anvil PR profile' }
    foreach ($entry in @{ pr = 40; kernel = 60; nightly = 200 }.GetEnumerator()) {
        $limit = $plan.profiles.($entry.Key).shrink_budget
        if (($limit -isnot [long] -and $limit -isnot [int]) -or $limit -ne $entry.Value) {
            throw "Unexpected Anvil shrink budget for $($entry.Key)"
        }
    }
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "NATIVE_ANVIL_KERNEL: PASS`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-invalid" `
        -Words @('--profile', 'pr', '--seed', '1') -ExitCode 2 `
        -StderrText "usage: ouro-suite-anvil-kernel --self-test | --profile pr|kernel|nightly`n"
    & $program --profile pr 1> "$log.jsonl" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) {
        Get-Content "$log.err" -Tail 10
        throw 'Anvil kernel profile failed'
    }
    $lines = @(Get-Content "$log.jsonl" -Encoding utf8)
    if ($lines.Count -ne $pr.seeds + 1) { throw 'Missing or extra Anvil kernel observations' }
    $image = (Get-Item $worker).FullName.Replace('\','/')
    for ($i = 0; $i -lt $pr.seeds; $i++) {
        $seed = $pr.seed_base + $i
        $row = $lines[$i] | ConvertFrom-Json
        $argsExpected = @('--profile','pr','--seed',"$seed",'--count','1','--depth',"$($pr.depth)",'--max-defs',"$($pr.max_defs)")
        Confirm-AnvilCapture $row $image
        if ($row.profile -cne 'pr' -or $row.seed -ne $seed -or $row.argv.Count -ne 11 -or $null -ne $row.failure) {
            throw "Invalid Anvil observation for seed $seed"
        }
        for ($j = 0; $j -lt $argsExpected.Count; $j++) {
            if ($row.argv[$j+1] -cne $argsExpected[$j]) { throw "Anvil argument mismatch at seed $seed" }
        }
    }
    Confirm-AnvilRecipe (Get-AnvilFingerprint) ($lines[0] | ConvertFrom-Json) $image
    $summary = $lines[-1] | ConvertFrom-Json
    $count = $summary.coverage.definitions
    if ($summary.layer -cne 'kernel' -or $summary.cases -ne $pr.seeds -or $summary.findings -ne 0 -or
        $count -lt $pr.seeds -or $count -gt $pr.seeds * $pr.max_defs -or
        $summary.coverage.nonfirst_rel -le 0 -or $summary.coverage.earlier_references -le 0 -or
        $summary.positive_checks -ne 48 * $pr.seeds + $count -or
        $summary.negative_checks -ne 32 * $pr.seeds -or $summary.property_checks -ne 92 * $pr.seeds + 3 * $count) {
        throw 'Incomplete Anvil kernel coverage'
    }
    Write-Output "Anvil kernel passed $($summary.cases) seeds with $count definitions"

    $before = Get-AnvilCorpusLayout
    & $program --corpus 1> "$log-corpus.jsonl" 2> "$log-corpus.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log-corpus.err").Length -or (Get-AnvilCorpusLayout) -cne $before) {
        Get-Content "$log-corpus.err" -Tail 10
        throw 'Anvil retained corpus failed'
    }
    $lines = @(Get-Content "$log-corpus.jsonl" -Encoding utf8)
    if ($lines.Count -ne 2) { throw 'Incomplete Anvil corpus observations' }
    $row = $lines[0] | ConvertFrom-Json
    $summary = $lines[1] | ConvertFrom-Json -AsHashtable
    Confirm-AnvilCapture $row (Get-Item $retained).FullName.Replace('\','/')
    $ids = $summary.coverage.case_ids
    if ($row.layer -cne 'kernel-corpus' -or $row.argv.Count -ne 1 -or $row.failures.Count -ne 0 -or
        $summary.layer -cne 'kernel-corpus' -or $summary.findings -ne 0 -or $summary.cases -ne 55 -or
        $summary.positive_checks -ne 26 -or $summary.negative_checks -ne 29 -or $summary.property_checks -ne 55 -or
        $ids.Count -ne 55 -or $summary.coverage.recipes.Count -ne 0) { throw 'Invalid retained coverage' }
    foreach ($value in $ids.Values) {
        if ($value -ne 1) { throw 'Repeated or omitted retained law' }
    }
    Write-Output 'Anvil corpus passed 55 retained laws'
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
}
