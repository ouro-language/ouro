# Feed a small, independent compiler shard through the public CLI on both
# Windows routes. This is a fixture, never evidence for a real GitHub run.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$coil = '_build/bin/coil.exe'
$out = '_build/results/check-plan'
$root = "$out/reports"
$dir = "$root/ci-result-2-compiler-16"
New-Item -ItemType Directory -Path $dir | Out-Null
$sha = $env:GITHUB_SHA
$fixture = 'tests/source_span_tests.ouro'
$gate = 'compiler-checking-16'
$routes = @(
    'fast', 'direct', 'stage_fixpoint', 'prepared_smith', 'prepared_nightly', 'prepared_production_lint',
    'prepared_lint', 'prepared_lint_collector', 'prepared_analyzer_drive', 'prepared_analyzer_drive_collector',
    'prepared_analyzer_drive_repo_gate', 'prepared_analyzer_drive_collector_repo_gate', 'prepared_language_tools',
    'prepared_collector', 'prepared_repo_gate', 'prepared_test_collector', 'prepared_collector_repo_gate', 'prepared_all'
)
$workers = 'analyzer-drive', 'collector', 'lint', 'production-lint', 'repo-gate', 'smith', 'test'
$workflows = @(
    'paths', 'docs', 'kernel-validation', 'dependency-review', 'editor', 'site',
    'portable-kernel-smoke', 'windows-validation', 'host-compiler', 'fast-host', 'quick-firewall'
    foreach ($worker in $workers) { "prepare-$worker" }
    foreach ($route in $routes) { if ($route -cnotin 'fast', 'direct') { $route.Replace('_', '-') } }
)
$keys = [string[]]@(
    'compiler_matrix_required', 'core', 'dependency_manifests', 'docs', 'docs_text', 'editor', 'full',
    'host_compiler', 'kernel', 'portable', 'prepared_required', 'python_lint', 'shell_lint', 'site', 'windows'
    foreach ($worker in $workers) { 'prepare_' + $worker.Replace('-', '_') }
    foreach ($route in $routes) { $route + '_required' }
)
# The verifier computes a digest over compact JSON with sorted object keys.
[Array]::Sort($keys, [StringComparer]::Ordinal)
$flags = [ordered]@{}
foreach ($key in $keys) { $flags[$key] = $key -cin 'core', 'host_compiler', 'compiler_matrix_required', 'direct_required' }
$consumers = [ordered]@{}
$row = @{ group = 'compiler-16'; gates = @($gate); prepared_tools_mode = 'with-smith' }
foreach ($worker in $workers) {
    $consumers[$worker] = @()
    $row[$worker.Replace('-', '_')] = $false
}
$jobs = [ordered]@{}
$jobs['compiler-16'] = [ordered]@{
    compiler_required = $true; fixture_ids = @($fixture); gate_ids = @($gate); workflow_job = 'quick-firewall'
}
foreach ($name in 'host-compiler', 'paths') {
    $jobs[$name] = [ordered]@{ compiler_required = $false; fixture_ids = @(); gate_ids = @(); workflow_job = $name }
}
$plan = [ordered]@{
    base_sha = $null; changed_paths = @(); compiler_input_key = 'a' * 64; inventory_digest = 'b' * 64
    jobs = $jobs; not_applicable_gates = @{}; not_applicable_jobs = @{}; policy_digest = 'c' * 64
    prepared_consumers = $consumers; prepared_tools_mode = 'with-smith'; profile = 'targeted'
    required_jobs = @($jobs.Keys); schema_version = 1; selected_fixture_ids = @($fixture); selected_gate_ids = @($gate)
    selection_flags = $flags; selection_key = 'd' * 64; selection_reason = 'Single compiler shard'
    tested_sha = $sha; workflow_jobs = $workflows
}
$file = "$out/plan.json"
[IO.File]::WriteAllText($file, ($plan | ConvertTo-Json -Depth 16 -Compress))
$fields = [ordered]@{
    compiler_input_key = $plan.compiler_input_key; changed_paths = '[]'; selection_key = $plan.selection_key
    plan_digest = (Get-FileHash $file).Hash.ToLowerInvariant()
}
foreach ($key in $keys) { $fields[$key] = $flags[$key].ToString().ToLowerInvariant() }
foreach ($route in $routes) { $fields[$route + '_matrix'] = '{"include":[]}' }
$fields.direct_matrix = @{ include = @($row) } | ConvertTo-Json -Depth 8 -Compress
$paths = "$out/paths.txt"
$lines = @("mode=targeted", "matrix=$($fields.direct_matrix)") + @(foreach ($key in $fields.Keys) { "$key=$($fields[$key])" })
[IO.File]::WriteAllLines($paths, [string[]]$lines)
$needs = @{}
foreach ($name in $workflows) {
    $result = if ($name -cin 'paths', 'host-compiler', 'quick-firewall') { 'success' } else { 'skipped' }
    $needs[$name] = @{ result = $result; outputs = @{} }
}
$needs.paths.outputs = $fields
$needs['host-compiler'].outputs = @{ key = $plan.compiler_input_key; sha256 = 'f' * 64 }
$results = "$out/needs.json"
[IO.File]::WriteAllText($results, ($needs | ConvertTo-Json -Depth 16 -Compress))
$report = @{
    kind = 'ouro.ci-gate-report.v1'; job_id = 'compiler-16'; workflow_job = 'quick-firewall'
    profile = 'pr'; group = 'compiler-16'; tested_sha = $sha; plan_digest = $fields.plan_digest
    build_identity = @{ run_id = '123'; run_attempt = '2'; compiler_sha256 = 'f' * 64 }
    gates = @(@{ name = $gate; blocking = $true; status = 'pass'; returncode = 0; fixture_ids = @($fixture) })
    pass = $true; preparation = @(); not_run = @(); blocking_failures = @(); informational_skips = @()
}
$summary = "$dir/ci-summary.json"
[IO.File]::WriteAllText($summary, ($report | ConvertTo-Json -Depth 16 -Compress))

function Test-PlanCommand([string]$Name, [string[]]$Words, [int]$Code, [string]$Output, [string]$ErrorText) {
    $arguments = @('toolchain', 'check') + $Words
    & "$PSScriptRoot/native-streams.ps1" -Program $coil -Words $arguments -Log "$out/$Name" `
        -ExitCode $Code -StdoutText $Output -StderrText $ErrorText
}

$inputs = $coil, '_build/bin/ouro-ci-check.exe', '_build/bin/ouro-test.exe', $file, $paths, $results, $summary
$before = @($inputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
Test-PlanCommand 'plan' @('--verify-plan-coverage', $file, $paths, $sha) 0 `
    "CI_COVERAGE_OK jobs=3 gates=1 fixtures=1`n" ''
Test-PlanCommand 'workflow' @('--verify-workflow-results', $file, $results, $sha) 0 `
    "CI_WORKFLOW_RESULTS_OK jobs=3 gates=1 fixtures=1`n" ''
$check = '--verify-report-coverage', $file, $results, $root, $sha, '123'
Test-PlanCommand 'reports' ($check + '2') 0 "CI_REPORT_COVERAGE_OK reports=1 gates=1 fixtures=1`n" ''
Test-PlanCommand 'list' @('--run-plan-group', 'compiler-16', $file, $paths, $sha, '--list') 0 "$fixture`n" ''
Test-PlanCommand 'future' ($check + '1') 1 '' "CI_REPORT_COVERAGE_FAIL future report attempt: compiler-16`n"
Test-PlanCommand 'attempt' ($check + '02') 1 '' "CI_REPORT_COVERAGE_FAIL invalid run ID or attempt`n"
Test-PlanCommand 'missing' $check 2 '' `
    "usage: ouro-ci-check --verify-report-coverage PLAN NEEDS_JSON REPORTS TESTED_SHA RUN_ID ATTEMPT`n"
Test-PlanCommand 'escape' @('--verify-plan-coverage', '../plan.json', $paths, $sha) 2 '' `
    "usage: ouro-ci-check --verify-plan-coverage PLAN OUTPUTS TESTED_SHA`n"
Test-PlanCommand 'extra' @('--verify-workflow-results', $file, $results, $sha, '--list') 2 '' `
    "usage: ouro-ci-check --verify-workflow-results PLAN NEEDS_JSON TESTED_SHA`n"
$other = if ($sha -ceq ('0' * 40)) { '1' * 40 } else { '0' * 40 }
Test-PlanCommand 'stale' @('--verify-plan-coverage', $file, $paths, $other) 1 '' `
    "CI_COVERAGE_FAIL wrong version or tested SHA`n"
$needs['quick-firewall'].result = 'skipped'
$bad = "$out/skipped.json"
[IO.File]::WriteAllText($bad, ($needs | ConvertTo-Json -Depth 16 -Compress))
Test-PlanCommand 'skipped' @('--verify-workflow-results', $file, $bad, $sha) 1 '' `
    "CI_WORKFLOW_RESULTS_FAIL workflow result differs: quick-firewall`n"
$large = "$out/oversized.json"
$stream = [IO.File]::Open($large, [IO.FileMode]::CreateNew)
try { $stream.SetLength(4194305) } finally { $stream.Dispose() }
Test-PlanCommand 'oversized' @('--verify-workflow-results', $file, $large, $sha) 1 '' `
    "CI_WORKFLOW_RESULTS_FAIL $($large): bounded file read: size 4194305 exceeds byte cap 4194304`n"
$wrongRoot = "$out/wrong"
$wrongDir = "$wrongRoot/ci-result-2-compiler-16"
New-Item -ItemType Directory -Path $wrongDir | Out-Null
$report.gates[0].fixture_ids = @()
[IO.File]::WriteAllText("$wrongDir/ci-summary.json", ($report | ConvertTo-Json -Depth 16 -Compress))
Test-PlanCommand 'fixture' @('--verify-report-coverage', $file, $results, $wrongRoot, $sha, '123', '2') 1 '' `
    "CI_REPORT_COVERAGE_FAIL ordered fixtures differ: compiler-16`n"
$after = @($inputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (($before -join ',') -cne ($after -join ',')) { throw 'Coverage client or inputs changed' }
