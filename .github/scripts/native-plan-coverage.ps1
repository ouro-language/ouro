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
}
$oldPath = $env:PATH
try {
    $env:PATH = ''
    Invoke-CoverageCase 'original' $Plan $Outputs ''
    foreach ($case in 'order', 'shard', 'gate', 'owner', 'service', 'stale', 'uppercase', 'workflow') {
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
} finally {
    $env:PATH = $oldPath
}
$after = @($Client, $Plan, $Outputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (($hashes -join ',') -cne ($after -join ',')) { throw 'Coverage inputs changed' }
exit 0
