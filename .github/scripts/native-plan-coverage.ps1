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
} finally {
    $env:PATH = $oldPath
}
$after = @($Client, $Plan, $Outputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (($hashes -join ',') -cne ($after -join ',')) { throw 'Coverage inputs changed' }
exit 0
