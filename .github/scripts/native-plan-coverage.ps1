[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Client,
    [Parameter(Mandatory)] [string] $Plan,
    [Parameter(Mandatory)] [string] $Outputs,
    [Parameter(Mandatory)] [string] $TestedSHA,
    [Parameter(Mandatory)] [string] $Out
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if (Test-Path -LiteralPath $Out) { throw 'Coverage output directory already exists' }
New-Item -ItemType Directory -Path $Out | Out-Null
$raw = [IO.File]::ReadAllText($Plan)
$reference = $raw | ConvertFrom-Json -AsHashtable -Depth 64
$hashes = @($Client, $Plan, $Outputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
$shards = @($reference.jobs.Keys | Where-Object { $_ -cmatch '^compiler-[0-9]+$' })
if ($shards.Count -ne 16 -or $reference.selected_fixture_ids.Count -ne 174) {
    throw 'Use an expanded or full plan with all compiler shards'
}
$expected = "CI_COVERAGE_OK jobs=$($reference.required_jobs.Count) gates=$($reference.selected_gate_ids.Count) fixtures=$($reference.selected_fixture_ids.Count)`n"
$paths = [IO.File]::ReadAllText($Outputs)
$originalDigest = [regex]::Matches($paths, '(?m)^plan_digest=([0-9a-f]{64})\r?$')
if ($originalDigest.Count -ne 1) { throw 'Missing or repeated reference digest' }
$expectedDigest = $originalDigest[0].Groups[1].Value
# The planner sorts every object. These mutations retain its order and only
# replace values or remove keys. Check the compact representation first.
function Write-CompactPlan([string] $File, $Data) {
    $text = $Data | ConvertTo-Json -Depth 64 -Compress
    [IO.File]::WriteAllText($File, $text)
    return (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
}
$compact = Join-Path $Out 'compact.json'
if ((Write-CompactPlan $compact $reference) -cne $expectedDigest) {
    throw 'PowerShell did not reproduce the canonical reference bytes'
}
function Invoke-CoverageCase([string] $Name, [string] $File, [string] $Fields, [string] $Reason) {
    $outFile = Join-Path $Out "$Name.out"
    $errFile = Join-Path $Out "$Name.err"
    & $Client --verify-plan-coverage $File $Fields $TestedSHA 1> $outFile 2> $errFile
    $code = $LASTEXITCODE
    $stdout = [IO.File]::ReadAllText($outFile)
    $stderr = [IO.File]::ReadAllText($errFile)
    if (!$Reason) {
        if ($code -ne 0 -or $stdout -cne $expected -or $stderr) { throw "Coverage failed for $Name" }
    } elseif ($code -ne 1 -or $stdout -or $stderr -cnotmatch (
        '\ACI_COVERAGE_FAIL ' + [regex]::Escape($Reason) + '\r?\n\z')) {
        throw "Wrong coverage refusal for $Name ($code) $stderr"
    }
    Write-Output "COVERAGE_CASE_OK $Name"
}
# The Windows client has a real planner run but no Kernel job dependencies.
# Construct synthetic results with exactly the outputs exported by ouro-pr.yml.
function New-SyntheticNeeds {
    $exported = [ordered]@{}
    foreach ($line in $paths -split '\r?\n') {
        if (!$line) { continue }
        $parts = $line -split '=', 2
        if ($parts.Count -ne 2) { throw 'Malformed Paths record' }
        if ($parts[0] -cin 'mode', 'matrix', 'compiler_groups', 'prepared_matrix', 'compiler_matrix') { continue }
        $exported.Add($parts[0], $parts[1])
    }
    $exported.Add('plan_artifact', 'ci-plan-123-1')
    $exported.Add('suite_cache_digest', ('a' * 64))
    $needs = [ordered]@{}
    $owners = @($reference.jobs.Values | ForEach-Object { $_.workflow_job })
    foreach ($name in $reference.workflow_jobs) {
        $job = [ordered]@{ result = 'skipped'; outputs = [ordered]@{} }
        if ($name -cin $owners) {
            $job.result = 'success'
            if ($name -ceq 'paths') {
                $job.outputs = $exported
            } elseif ($name -ceq 'host-compiler') {
                $job.outputs = @{ key = $reference.compiler_input_key; sha256 = 'b' * 64; artifact = 'host-compiler-123-1' }
            } elseif ($name -cmatch '^prepare-(.+)$') {
                $job.outputs = @{ sha256 = 'c' * 64; artifact = "prepared-$($Matches[1])-123-1" }
            } elseif ($name -ceq 'stage-fixpoint') {
                $job.outputs = @{ sha256 = 'd' * 64; artifact = 'ci-fixpoint-123-1' }
            }
        }
        $needs.Add($name, $job)
    }
    return $needs
}
function Invoke-ResultsCase([string] $Name, [string] $File, [string] $Json, [string] $Reason) {
    $fields = Join-Path $Out "needs-$Name.json"
    $outFile = Join-Path $Out "needs-$Name.out"
    $errFile = Join-Path $Out "needs-$Name.err"
    [IO.File]::WriteAllText($fields, $Json)
    & $Client --verify-workflow-results $File $fields $TestedSHA 1> $outFile 2> $errFile
    $code = $LASTEXITCODE
    $stdout = [IO.File]::ReadAllText($outFile)
    $stderr = [IO.File]::ReadAllText($errFile)
    if (!$Reason) {
        if ($code -ne 0 -or $stdout -cne $expected.Replace('CI_COVERAGE', 'CI_WORKFLOW_RESULTS') -or $stderr) {
            throw "Workflow results failed for $Name ($code) $stderr"
        }
    } elseif ($code -ne 1 -or $stdout -or $stderr -cnotmatch (
        '\ACI_WORKFLOW_RESULTS_FAIL ' + [regex]::Escape($Reason) + '\r?\n\z')) {
        throw "Wrong workflow refusal for $Name ($code) $stderr"
    }
    Write-Output "WORKFLOW_RESULTS_CASE_OK synthetic-$Name"
}
function Test-SyntheticNeeds {
    $json = New-SyntheticNeeds | ConvertTo-Json -Depth 64 -Compress
    Invoke-ResultsCase 'original' $Plan $json ''
    Invoke-ResultsCase 'duplicate' $Plan ('{"paths":{},' + $json.Substring(1)) 'invalid needs JSON'
    foreach ($case in 'missing', 'extra', 'failure', 'cancelled', 'skipped', 'unexpected', 'paths', 'output', 'flag',
        'matrix', 'key', 'digest', 'sha256', 'compiler', 'docs-text') {
        $needs = $json | ConvertFrom-Json -AsHashtable -Depth 64
        $file = $Plan
        $fields = $needs.paths.outputs
        $reason = 'needs job inventory differs'
        switch ($case) {
            'missing' { $needs.Remove('paths') }
            'extra' { $needs.Add('extra', @{ result = 'skipped' }) }
            'failure' { $needs.paths.result = 'failure'; $reason = 'workflow result differs: paths' }
            'cancelled' { $needs.'host-compiler'.result = 'cancelled'; $reason = 'workflow result differs: host-compiler' }
            'skipped' {
                $owner = $reference.jobs['compiler-1'].workflow_job
                $needs[$owner].result = 'skipped'
                $reason = "workflow result differs: $owner"
            }
            'unexpected' {
                $unused = @($needs.Keys | Where-Object { $needs[$_].result -ceq 'skipped' })[0]
                if (!$unused) { throw 'No skipped workflow in smoke fixture' }
                $needs[$unused].result = 'success'
                $reason = "workflow result differs: $unused"
            }
            'paths' { $fields.Add('matrix', '{}'); $reason = 'Paths outputs differ' }
            'output' { $needs.'host-compiler'.outputs.Add('extra', 'value'); $reason = 'workflow outputs differ: host-compiler' }
            'flag' { $fields.docs_text = $false; $reason = 'Paths outputs differ' }
            'matrix' { $fields.Remove('fast_matrix'); $reason = 'invalid Paths matrix: fast' }
            'key' { $fields.compiler_input_key = '0' * 64; $reason = 'host compiler outputs differ' }
            'digest' { $fields.plan_digest = '0' * 64; $reason = 'plan digest differs' }
            'sha256' { $needs.'host-compiler'.outputs.sha256 = 'F' * 64; $reason = 'workflow outputs differ: host-compiler' }
            'compiler' { $needs.'host-compiler'.outputs.key = '0' * 64; $reason = 'host compiler outputs differ' }
            'docs-text' {
                $copy = $raw | ConvertFrom-Json -AsHashtable -Depth 64
                $copy.selection_flags.docs_text = $true
                $fields.docs_text = 'true'
                $file = Join-Path $Out 'docs-text.json'
                $fields.plan_digest = Write-CompactPlan $file $copy
                if ($fields.plan_digest -ceq $expectedDigest) { throw 'Expected a changed docs_text plan' }
                $reason = 'inconsistent selection flags'
            }
        }
        Invoke-ResultsCase $case $file ($needs | ConvertTo-Json -Depth 64 -Compress) $reason
    }
    # Reordering IDs preserves the worker's sorted case digest. Recompute
    # the plan digest so that only the profile inventory distinguishes it.
    foreach ($case in 'smith-order', 'smith-missing', 'smith-extra') {
        $copy = $raw | ConvertFrom-Json -AsHashtable -Depth 64
        $seeds = $copy.smith_surface_seed_cases
        if ($seeds['ouro-smith'].Count -lt 2) { throw 'Expected the PR surface inventory' }
        switch ($case) {
            'smith-order' {
                $ids = $seeds['ouro-smith']
                $ids[0], $ids[1] = $ids[1], $ids[0]
            }
            'smith-missing' { $copy.Remove('smith_surface_seed_cases') }
            'smith-extra' { $seeds.Add('unexpected', @()) }
        }
        $file = Join-Path $Out "$case.json"
        $needs = $json | ConvertFrom-Json -AsHashtable -Depth 64
        $needs.paths.outputs.plan_digest = Write-CompactPlan $file $copy
        if ($needs.paths.outputs.plan_digest -ceq $expectedDigest) { throw "Mutation did not change $case" }
        Invoke-ResultsCase $case $file ($needs | ConvertTo-Json -Depth 64 -Compress) 'Anvil seed cases differ'
    }
}
# Use the small, valid matrix below to isolate both omission maps. A
# selected logical job can have a different name from its workflow.
function Test-SyntheticOmissions([string] $File, [string] $Results) {
    $original = [IO.File]::ReadAllText($File)
    $exported = [IO.File]::ReadAllText($Results)
    foreach ($group in 'jobs', 'gates') {
        $field = "not_applicable_$group"
        $selected = if ($group -ceq 'jobs') { 'compiler-16' } else { 'compiler-checking-16' }
        foreach ($case in 'missing', 'shape', 'selected', 'blank', 'value') {
            $name = "omitted-$group-$case"
            $copy = $original | ConvertFrom-Json -AsHashtable -Depth 64
            switch ($case) {
                'missing' { $copy.Remove($field) }
                'shape' { $copy[$field] = @() }
                'selected' { $copy[$field].Add($selected, 'Outside scope') }
                'blank' { $copy[$field].Add('unused', " `t`r`n") }
                'value' { $copy[$field].Add('unused', $true) }
            }
            $changed = Join-Path $Out "$name.json"
            $needs = $exported | ConvertFrom-Json -AsHashtable -Depth 64
            $digest = Write-CompactPlan $changed $copy
            if ($digest -ceq $needs.paths.outputs.plan_digest) { throw "Mutation did not change $name" }
            $needs.paths.outputs.plan_digest = $digest
            Invoke-ResultsCase $name $changed ($needs | ConvertTo-Json -Depth 64 -Compress) `
                "invalid not-applicable $group or missing selection reason"
        }
    }
}
# A small synthetic matrix keeps the SHA check cheap. Reuse an actual
# compiler shard. The latest attempts differ between jobs after a rerun.
function Test-SyntheticReports {
    $jobs = [ordered]@{}
    foreach ($name in 'compiler-16', 'fast-host', 'host-compiler', 'paths') {
        $jobs.Add($name, [ordered]@{
            compiler_required = $false
            fixture_ids = @()
            gate_ids = @()
            workflow_job = $name
        })
    }
    $compiler = $jobs['compiler-16']
    $compiler.compiler_required = $true
    $compiler.fixture_ids = $reference.jobs['compiler-16'].fixture_ids
    $compiler.gate_ids = @('compiler-checking-16')
    $compiler.workflow_job = 'quick-firewall'
    $jobs['fast-host'].gate_ids = @('ci-runner-selftest', 'python-syntax')
    $copy = $raw | ConvertFrom-Json -AsHashtable -Depth 64
    $flags = $copy.selection_flags
    foreach ($key in @($flags.Keys)) {
        $flags[$key] = $key -cin 'core', 'host_compiler', 'fast_required', 'direct_required', 'compiler_matrix_required'
    }
    $consumers = $copy.prepared_consumers
    foreach ($family in @($consumers.Keys)) { $consumers[$family] = @() }
    $small = [ordered]@{
        base_sha = $null
        changed_paths = @()
        compiler_input_key = $reference.compiler_input_key
        inventory_digest = $reference.inventory_digest
        jobs = $jobs
        not_applicable_gates = @{}
        not_applicable_jobs = @{}
        policy_digest = $reference.policy_digest
        prepared_consumers = $consumers
        prepared_tools_mode = 'with-smith'
        profile = 'targeted'
        required_jobs = @($jobs.Keys)
        schema_version = 1
        selected_fixture_ids = $compiler.fixture_ids
        selected_gate_ids = @('ci-runner-selftest', 'compiler-checking-16', 'python-syntax')
        selection_flags = $flags
        selection_key = 'e' * 64
        selection_reason = 'Scoped command check'
        tested_sha = $TestedSHA
        workflow_jobs = $reference.workflow_jobs
    }
    $file = Join-Path $Out 'report-plan.json'
    $needs = New-SyntheticNeeds
    foreach ($name in $needs.Keys) {
        if ($name -cin 'paths', 'host-compiler') { continue }
        $needs[$name].result = if ($name -cin 'fast-host', 'quick-firewall') { 'success' } else { 'skipped' }
        $needs[$name].outputs = @{}
    }
    $fields = $needs.paths.outputs
    $fields.plan_digest = Write-CompactPlan $file $small
    $fields.changed_paths = '[]'
    $fields.selection_key = $small.selection_key
    foreach ($key in $flags.Keys) { $fields[$key] = $flags[$key].ToString().ToLowerInvariant() }
    foreach ($key in @($fields.Keys)) {
        if ($key.EndsWith('_matrix')) { $fields[$key] = '{"include":[]}' }
    }
    foreach ($name in 'compiler-16', 'fast-host') {
        $key = if ($name -ceq 'fast-host') { 'fast_matrix' } else { 'direct_matrix' }
        $row = @{ group = $name; gates = $jobs[$name].gate_ids; prepared_tools_mode = $small.prepared_tools_mode }
        foreach ($family in $consumers.Keys) { $row.Add($family.Replace('-', '_'), $false) }
        $fields[$key] = @{ include = @($row) } | ConvertTo-Json -Depth 64 -Compress
    }
    $results = Join-Path $Out 'report-needs.json'
    [IO.File]::WriteAllText($results, ($needs | ConvertTo-Json -Depth 64 -Compress))
    Test-SyntheticOmissions $file $results
    $root = Join-Path $Out 'reports'
    foreach ($attempt in '2', '9', '10') {
        $name = if ($attempt -ceq '9') { 'fast-host' } else { 'compiler-16' }
        $job = $jobs[$name]
        $build = @{ run_id = '123'; run_attempt = $attempt; compiler_sha256 = $null }
        if ($job.compiler_required) { $build.compiler_sha256 = $needs['host-compiler'].outputs.sha256 }
        $gates = @($job.gate_ids | ForEach-Object {
            @{ name = $_; blocking = $true; status = 'pass'; returncode = 0; fixture_ids = $job.fixture_ids }
        })
        [array]::Reverse($gates) # fast-host reports registry order, not sorted plan IDs.
        $report = @{
            kind = 'ouro.ci-gate-report.v1'; job_id = $name; workflow_job = $job.workflow_job
            profile = 'pr'; group = $name; tested_sha = $TestedSHA; plan_digest = $fields.plan_digest
            build_identity = $build; pass = $true; gates = $gates; preparation = @()
            not_run = @(); blocking_failures = @(); informational_skips = @()
        }
        $dir = New-Item -ItemType Directory -Path (Join-Path $root "ci-result-$attempt-$name")
        [IO.File]::WriteAllText((Join-Path $dir.FullName 'ci-summary.json'), ($report | ConvertTo-Json -Depth 64 -Compress))
    }
    foreach ($case in 'original', 'future', 'order', 'attempt', 'digest', 'failed', 'fixture', 'duplicate') {
        $leaf = if ($case -ceq 'order') { 'ci-result-9-fast-host' } else { 'ci-result-10-compiler-16' }
        $path = Join-Path $root "$leaf/ci-summary.json"
        $text = [IO.File]::ReadAllText($path)
        $row = $text | ConvertFrom-Json -AsHashtable -Depth 64
        $current = '10'
        $reason = ''
        switch ($case) {
            'future' { $current = '9'; $reason = 'future report attempt: compiler-16' }
            'order' { [array]::Reverse($row.gates); $reason = 'gate coverage or order differs: fast-host' }
            'attempt' { $row.build_identity.run_attempt = '2'; $reason = 'build identity differs: compiler-16' }
            'digest' { $row.build_identity.compiler_sha256 = 'f' * 64; $reason = 'build identity differs: compiler-16' }
            'failed' { $row.gates[0].returncode = 1; $reason = 'failed or incomplete report: compiler-16' }
            'fixture' { $row.gates[0].fixture_ids = @(); $reason = 'ordered fixtures differ: compiler-16' }
            'duplicate' { $reason = 'invalid report JSON: compiler-16' }
        }
        $json = $row | ConvertTo-Json -Depth 64 -Compress
        if ($case -ceq 'duplicate') { $json = '{"pass":true,' + $json.Substring(1) }
        Invoke-ReportCase $case $file $results $root $path $text $json $current $reason 'reports=2 gates=3 fixtures=1'
    }
    Test-SyntheticEvidence $small $needs
}
function Invoke-ReportCase($case, $file, $results, $root, $path, $text, $json, $current, $reason, $counts) {
    $outFile = Join-Path $Out "report-$case.out"
    $errFile = Join-Path $Out "report-$case.err"
    [IO.File]::WriteAllText($path, $json)
    try {
        & $Client --verify-report-coverage $file $results $root $TestedSHA 123 $current 1> $outFile 2> $errFile
        $code = $LASTEXITCODE
    } finally {
        [IO.File]::WriteAllText($path, $text)
    }
    $stdout = [IO.File]::ReadAllText($outFile)
    $stderr = [IO.File]::ReadAllText($errFile)
    if (!$reason) {
        if ($code -ne 0 -or $stdout -cne "CI_REPORT_COVERAGE_OK $counts`n" -or $stderr) {
            throw "Synthetic reports failed ($code) $stdout $stderr"
        }
    } elseif ($code -ne 1 -or $stdout -or $stderr -cnotmatch (
        '\ACI_REPORT_COVERAGE_FAIL ' + [regex]::Escape($reason) + '\r?\n\z')) {
        throw "Wrong report refusal for $case ($code) $stderr"
    }
    Write-Output "REPORT_COVERAGE_CASE_OK synthetic-$case"
}
function New-QualityEvidence([string] $Suite, [string] $Profile, [string[]] $Good, [string[]] $Bad) {
    $cases = @{}
    foreach ($name in ($Good + $Bad)) {
        $code = if ($name -cin $Good) { 0 } else { 1 }
        $cases.Add($name, @{
            status = 'passed'; expected_exit_code = $code; actual_exit_code = $code; elapsed_ms = 0
        })
    }
    return @{
        kind = 'ouro.quality-shadow.v1'; suite = $Suite; profile = $Profile
        github_sha = $TestedSHA; status = 'passed'; cases = $cases
    }
}
# Derive a second synthetic plan only after the original checks. One job
# carries all four types of evidence, so it has no shared tool consumers.
function Test-SyntheticEvidence($Small, $Needs) {
    $analyzer = @('sh', 'scripts/analyze_precision_suite.sh', '--profile=contracts', '--family=effects', '--core=host')
    $ids = @('analyze-precision-affected', 'compiler-scale', 'github-workflow-gate', 'host-bound-inventory', 'lint-clippy')
    $Small.Insert(0, 'analyzer_families', @('effects'))
    $Small.Insert(0, 'analyzer_cores', @('host'))
    $Small.jobs = [ordered]@{
        checks = [ordered]@{
            compiler_required = $true; fixture_ids = @(); gate_ids = $ids
            planned_commands = [ordered]@{ 'analyze-precision-affected' = $analyzer }
            workflow_job = 'quick-firewall'
        }
        'host-compiler' = $Small.jobs['host-compiler']
        paths = $Small.jobs.paths
    }
    $Small.required_jobs = @($Small.jobs.Keys)
    $Small.selected_fixture_ids = @()
    $Small.selected_gate_ids = $ids
    $Small.selection_flags.fast_required = $false
    $file = Join-Path $Out 'evidence-plan.json'
    $results = Join-Path $Out 'evidence-needs.json'
    $Needs['fast-host'].result = 'skipped'
    $fields = $Needs.paths.outputs
    $fields.plan_digest = Write-CompactPlan $file $Small
    $fields.fast_required = 'false'
    $fields.fast_matrix = '{"include":[]}'
    $matrix = $fields.direct_matrix | ConvertFrom-Json -AsHashtable
    $matrix.include[0].group = 'checks'
    $matrix.include[0].gates = $ids
    $fields.direct_matrix = $matrix | ConvertTo-Json -Depth 64 -Compress
    [IO.File]::WriteAllText($results, ($Needs | ConvertTo-Json -Depth 64 -Compress))

    $python = 'C:\tools\python.exe'
    $digest = 'c' * 64
    $parent = '_build/ci/host-bound/inventory-validation/repo-gate.json'
    $scale = @{
        kind = 'ouro.kernel-scale-report.v1'; profile = 'scale'; scope = 'full'
        report_sha256 = 'f' * 64; cases = @(); contract_cases = @()
    }
    foreach ($op in 'let-chain', 'lam-chain', 'app-spine', 'nested-app', 'domain-deep-pi', 'const-chain') {
        $scale.cases += ,@($op, 20000)
        $scale.contract_cases += ,@($op, 2)
    }
    $scale.contract_cases += ,@('lam-chain', 0)
    $gates = @(
        @{
            name = 'github-workflow-gate'
            command = @($python, 'scripts/ci_policy_receipt.py', '--gate', 'github-workflow-gate', '--report', $parent,
                '--sha256', $digest, '--plan-digest', $fields.plan_digest, '--out', '_build/github_workflow_gate/native-workflow')
            native_policy_source = @{
                gate = 'host-bound-inventory'; profile = 'control-plane-native'; report = $parent
                report_sha256 = $digest; tool_sha256 = 'd' * 64; plan_digest = $fields.plan_digest
                tested_sha = $TestedSHA; run_id = '123'; run_attempt = '9'
            }
        }
        @{
            name = 'host-bound-inventory'; native_policy_sha256 = $digest
            command = @('sh', 'scripts/ouro_ci_gate.sh', '--profile', 'host-bound', '--out', '_build/ci/host-bound')
        }
        @{
            name = 'compiler-scale'; kernel_scale_scope = $scale
            command = @($python, 'scripts/kernel_scale.py', '--profile', 'scale', '--out', '_build/kernel_scale/scale')
        }
        @{
            name = 'lint-clippy'; command = @('sh', 'scripts/lint_suite.sh', '--phase=shed')
            quality_cases = New-QualityEvidence 'lint' 'clippy' @('lsp-declarations-distinct', 'pure-parse-match') @(
                'lsp-declarations-ambiguous', 'pure-parse-nat-discard', 'unresolved-callee')
        }
        @{
            name = 'analyze-precision-affected'; command = $analyzer
            quality_cases = New-QualityEvidence 'analyze-precision' 'contracts' @(
                'facts_dump_ok', 'precision_run_host', 'contracts_good', 'trust_good', 'effects_good', 'runtime_effects_good'
            ) @('native_incomplete_facts', 'contracts_bad', 'trust_bad', 'effects_bad', 'runtime_effects_bad')
        }
    )
    foreach ($gate in $gates) { $gate.blocking = $true; $gate.status = 'pass'; $gate.returncode = 0 }
    $root = Join-Path $Out 'evidence'
    $dir = New-Item -ItemType Directory -Path (Join-Path $root 'ci-result-9-checks')
    $path = Join-Path $dir.FullName 'ci-summary.json'
    $text = @{
        kind = 'ouro.ci-gate-report.v1'; job_id = 'checks'; workflow_job = 'quick-firewall'; profile = 'pr'; group = 'checks'
        tested_sha = $TestedSHA; plan_digest = $fields.plan_digest; runner_python = $python
        build_identity = @{ run_id = '123'; run_attempt = '9'; compiler_sha256 = $Needs['host-compiler'].outputs.sha256 }
        pass = $true; gates = $gates; preparation = @(); not_run = @(); blocking_failures = @(); informational_skips = @()
    } | ConvertTo-Json -Depth 64 -Compress
    foreach ($case in 'valid', 'attempt', 'parent', 'order', 'depth', 'phase', 'exit', 'missing', 'elapsed') {
        $row = $text | ConvertFrom-Json -AsHashtable -Depth 64
        $reason = ''
        switch ($case) {
            'attempt' { $row.gates[0].native_policy_source.run_attempt = '10'; $reason = 'policy receipt differs: github-workflow-gate' }
            'parent' { $row.gates[1].native_policy_sha256 = '0' * 64; $reason = 'policy receipt differs: github-workflow-gate' }
            'order' { [array]::Reverse($row.gates[2].kernel_scale_scope.cases); $reason = 'kernel probe evidence differs: compiler-scale' }
            'depth' { $row.gates[2].kernel_scale_scope.contract_cases[-1][1] = $false; $reason = 'kernel probe evidence differs: compiler-scale' }
            'phase' { $row.gates[3].command[-1] = '--phase=contracts'; $reason = 'registered command differs: lint-clippy' }
            'exit' { $row.gates[3].quality_cases.cases.'pure-parse-match'.actual_exit_code = 1; $reason = 'quality cases differ: lint-clippy' }
            'missing' { $row.gates[4].quality_cases.cases.Remove('runtime_effects_bad'); $reason = 'quality cases differ: analyze-precision-affected' }
            'elapsed' { $row.gates[4].quality_cases.cases.precision_run_host.elapsed_ms = -1; $reason = 'quality cases differ: analyze-precision-affected' }
        }
        $json = $row | ConvertTo-Json -Depth 64 -Compress
        Invoke-ReportCase "evidence-$case" $file $results $root $path $text $json '10' $reason 'reports=1 gates=5 fixtures=0'
    }
}
$oldPath = $env:PATH
try {
    $env:PATH = ''
    Invoke-CoverageCase 'original' $Plan $Outputs ''
    foreach ($case in 'order', 'shard', 'gate', 'owner', 'service', 'stale', 'uppercase', 'workflow',
                         'policy-format', 'inventory-missing', 'base-missing', 'base-format', 'reason-blank') {
        $copy = $raw | ConvertFrom-Json -AsHashtable -Depth 64
        $reason = 'gate owner or ordered fixtures differ'
        $fields = $paths
        switch ($case) {
            'order' { [array]::Reverse($copy.jobs['compiler-1'].fixture_ids) }
            'shard' {
                $reason = 'job inventory differs'
                $copy.jobs.Remove('compiler-16')
                $copy.required_jobs = @($copy.required_jobs | Where-Object { $_ -cne 'compiler-16' })
                $copy.selected_gate_ids = @($copy.selected_gate_ids | Where-Object { $_ -cne 'compiler-checking-16' })
                $copy.selected_fixture_ids = @($copy.selected_fixture_ids | Where-Object { $_ -cne 'tests/source_span_tests.ouro' })
            }
            'gate' { $copy.jobs['compiler-1'].gate_ids = @('compiler-checking-2') }
            'owner' { $copy.jobs['compiler-1'].workflow_job = 'fast-host' }
            'service' { $copy.jobs.paths.compiler_required = $true }
            'workflow' {
                $copy.workflow_jobs = @($copy.workflow_jobs | Where-Object { $_ -cne 'prepared-all' })
                $reason = 'workflow job inventory differs'
            }
            'policy-format' { $copy.policy_digest = 'A' * 64; $reason = 'plan provenance differs' }
            'inventory-missing' { $copy.Remove('inventory_digest'); $reason = 'plan provenance differs' }
            'base-missing' { $copy.Remove('base_sha'); $reason = 'plan provenance differs' }
            'base-format' { $copy.base_sha = 'g' * 40; $reason = 'plan provenance differs' }
            'reason-blank' { $copy.selection_reason = " `t`r`n"; $reason = 'plan provenance differs' }
            'stale' {
                $copy.selection_reason += ' (changed)'
                $reason = 'plan digest differs'
            }
            'uppercase' {
                $key = $copy.selection_key
                $copy.selection_key = $key.ToUpperInvariant()
                $fields = $fields.Replace("selection_key=$key", "selection_key=$($copy.selection_key)")
                $reason = 'Paths outputs differ'
            }
        }
        $file = Join-Path $Out "$case.json"
        $digest = Write-CompactPlan $file $copy
        if ($digest -ceq $expectedDigest) { throw "Mutation did not change $case" }
        $inputFile = $Outputs
        if ($case -cne 'stale') {
            $inputFile = Join-Path $Out "$case.paths"
            [IO.File]::WriteAllText($inputFile, $fields.Replace("plan_digest=$expectedDigest", "plan_digest=$digest"))
        }
        Invoke-CoverageCase $case $file $inputFile $reason
    }
    Test-SyntheticNeeds
    Test-SyntheticReports
} finally {
    $env:PATH = $oldPath
}
$after = @($Client, $Plan, $Outputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (($hashes -join ',') -cne ($after -join ',')) { throw 'Coverage inputs changed' }
exit 0
