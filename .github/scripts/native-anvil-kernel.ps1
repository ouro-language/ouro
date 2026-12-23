# The native client validates every operation and verdict. Bind its rows to
# the approved plan, executable pair and exact process arguments here.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-anvil-kernel.exe'
$worker = '_build/bin/ouro-compiler-smith.exe'
$seeds = 'quality/smith/seeds.json'
$log = '_build/results/anvil-kernel'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks @($program, $worker) $seeds
    $plan = Get-Content $seeds -Raw | ConvertFrom-Json
    $pr = $plan.profiles.pr
    if ($plan.kind -cne 'ouro.smith-seeds.v1' -or $pr.seeds -ne 40) { throw 'Unexpected Anvil PR profile' }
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
        if ($row.profile -cne 'pr' -or $row.seed -ne $seed -or $row.argv.Count -ne 11 -or
            $row.argv[0].Replace('\','/') -cne $image -or $row.capture_status -cne 'ok' -or
            $row.capture_message -cne '' -or $row.status -cne 'ok' -or $row.exit_code -ne 0 -or
            $row.timeout_ms -ne 20000 -or $row.memory_mib -ne 2048 -or $row.cpu_count -ne 1 -or
            $row.stdout_limit -ne 16777216 -or $row.stderr_limit -ne 16777216 -or
            $row.stderr -cne '' -or !$row.stdout -or $null -ne $row.failure) {
            throw "Invalid Anvil observation for seed $seed"
        }
        for ($j = 0; $j -lt $argsExpected.Count; $j++) {
            if ($row.argv[$j+1] -cne $argsExpected[$j]) { throw "Anvil argument mismatch at seed $seed" }
        }
    }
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
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
}
