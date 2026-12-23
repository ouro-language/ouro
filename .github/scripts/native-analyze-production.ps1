# The native client owns worker limits, gate semantics and sweep reuse.
# The workflow supplies the assembly receipt and a development-only reference
# digest over the hosted selector's ordered paths and exact source bytes.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-analyze-production.exe'
$drive = '_build/bin/ouro-analyze-drive.exe'
$policy = 'quality/analyze_production.json'
$receipt = '_build/receipts.json'
$out = '_build/analyze_production'
$log = '_build/results/analyze-production'
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Lock-AnalysisFile([string] $File) {
    $item = Get-Item -LiteralPath $File -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe production input $File"
    }
    $locks.Add([IO.File]::OpenRead($item.FullName))
}

try {
    foreach ($file in $program, $drive, $policy, $receipt) { Lock-AnalysisFile $file }
    if ((Get-FileHash $receipt).Hash -cne $env:EXPECTED) { throw 'Assembly receipt changed' }
    $images = Get-Content $receipt -Raw | ConvertFrom-Json
    foreach ($file in $program, $drive) {
        $rows = @($images | Where-Object { $_.path.Replace('\','/') -ceq $file })
        if ($rows.Count -ne 1 -or $rows[0].hash -cne (Get-FileHash $file).Hash) {
            throw "Missing or changed production image $file"
        }
    }
    $policyHash = (Get-FileHash $policy).Hash.ToLowerInvariant()
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "NATIVE_ANALYZE_PRODUCTION_SELFTEST: PASS`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-invalid" `
        -Words @('--out', $out, '--policy-sha256', ('0' * 64)) -ExitCode 1 `
        -StderrText "ANALYZE_PRODUCTION_FAIL incorrect production policy digest`n"
    if (Test-Path $out) { throw 'Unexpected production output before sweep' }

    $files = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($scope in (Get-Content $policy -Raw | ConvertFrom-Json).scopes) {
        foreach ($source in Get-ChildItem -LiteralPath $scope -Recurse -Force -File -Filter '*.ouro') {
            $name = [IO.Path]::GetRelativePath($PWD.Path, $source.FullName).Replace('\','/')
            if ($files.ContainsKey($name)) { continue }
            Lock-AnalysisFile $source.FullName
            $files.Add($name, (Get-FileHash -LiteralPath $source.FullName).Hash.ToLowerInvariant())
        }
    }
    & $program --out $out --policy-sha256 $policyHash 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length) {
        Get-Content "$log.err" -Tail 16
        throw 'Production analysis failed'
    }
    $paths = @(Get-Content "$out/inputs.txt" -Encoding utf8)
    $snapshot = [Text.StringBuilder]::new()
    [void]$snapshot.Append("$policyHash  $policy`n")
    $previous = ''
    foreach ($name in $paths) {
        if (!$files.ContainsKey($name) -or [StringComparer]::Ordinal.Compare($previous, $name) -ge 0) {
            throw "Missing, duplicate or out of order production input $name"
        }
        [void]$snapshot.Append("$($files[$name])  $name`n")
        $previous = $name
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes($snapshot.ToString())
    [IO.File]::WriteAllBytes("$log.sha256", $bytes)
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    if ($env:DEVELOPMENT -ceq 'success' -and $digest -cne $env:ANALYSIS) {
        throw 'Analysis sources differ from the hosted reference'
    }

    $report = Get-Content "$out/report.json" -Raw | ConvertFrom-Json
    $answer = "ANALYZE_PRODUCTION_OK files=$($paths.Count) strict_findings=0 rejected=$($report.sweeps.strict.rejected) sweeps=strict,all report=$out/report.json"
    if (!$paths.Count -or $report.kind -cne 'ouro.analyze-production-report.v1' -or
        $report.pass -ne $true -or $report.problems.Count -or $report.sweeps.strict.findings -ne 0 -or
        $report.sweeps.strict.files -ne $paths.Count -or $report.sweeps.all.files -ne $paths.Count -or
        $report.policy -cne $policy -or $report.binary -cne $drive -or
        (Get-Content "$log.log" -Tail 1) -cne $answer) { throw 'Incomplete production report' }
    if ($report.sweeps.all.reused_from -ceq 'strict') {
        foreach ($ext in 'out', 'err') {
            if ((Get-FileHash "$out/strict.$ext").Hash -cne (Get-FileHash "$out/all.$ext").Hash) {
                throw 'Reused production streams disagree'
            }
        }
    }
    Write-Output $answer
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
}
