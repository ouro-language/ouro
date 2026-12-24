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
function Invoke-CoverageCase([string] $Name, [string] $File, [bool] $Pass) {
    $outFile = Join-Path $Out "$Name.out"
    $errFile = Join-Path $Out "$Name.err"
    & $Client --verify-plan-coverage $File $Outputs $TestedSHA 1> $outFile 2> $errFile
    $code = $LASTEXITCODE
    $stdout = [IO.File]::ReadAllText($outFile)
    $stderr = [IO.File]::ReadAllText($errFile)
    if ($Pass) {
        if ($code -ne 0 -or $stdout -cne $expected -or $stderr) { throw "Coverage failed for $Name" }
    } elseif ($code -ne 1 -or $stdout -or $stderr -cnotmatch '^CI_COVERAGE_FAIL [^\r\n]+\r?\n\z') {
        throw "Expected a coverage refusal for $Name"
    }
    Write-Output "COVERAGE_CASE_OK $Name"
}
$oldPath = $env:PATH
try {
    $env:PATH = ''
    Invoke-CoverageCase 'original' $Plan $true
    foreach ($case in 'order', 'shard', 'gate', 'owner', 'service') {
        $copy = $raw | ConvertFrom-Json -AsHashtable -Depth 64
        switch ($case) {
            'order' { [array]::Reverse($copy.jobs['compiler-1'].fixture_ids) }
            'shard' {
                $copy.jobs.Remove('compiler-16')
                $copy.required_jobs = @($copy.required_jobs | Where-Object { $_ -cne 'compiler-16' })
                $copy.selected_gate_ids = @($copy.selected_gate_ids | Where-Object { $_ -cne 'compiler-checking-16' })
                $copy.selected_fixture_ids = @($copy.selected_fixture_ids | Where-Object { $_ -cne 'tests/source_span_tests.ouro' })
            }
            'gate' { $copy.jobs['compiler-1'].gate_ids = @('compiler-checking-2') }
            'owner' { $copy.jobs['compiler-1'].workflow_job = 'fast-host' }
            'service' { $copy.jobs.paths.compiler_required = $true }
        }
        $file = Join-Path $Out "$case.json"
        [IO.File]::WriteAllText($file, ($copy | ConvertTo-Json -Depth 64 -Compress))
        Invoke-CoverageCase $case $file $false
    }
} finally {
    $env:PATH = $oldPath
}
$after = @($Client, $Plan, $Outputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (($hashes -join ',') -cne ($after -join ',')) { throw 'Coverage inputs changed' }
exit 0
