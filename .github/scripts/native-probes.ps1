# Both the self-hosted and development producers must run the same suites.
function Get-NativeProbeCounts {
    return [ordered]@{
        native_tools = 10
        native_check = 125
        native_config = 24
        native_shard_summary = 72
        native_release_cli = 30
        native_toolchain_model = 74
        native_analyze_executor = 40
    }
}

function Invoke-NativeProbe([string]$Suite, [string]$Program, [string]$Log, [string]$ErrorLog) {
    $count = (Get-NativeProbeCounts)[$Suite]
    if (!$count) { throw "Unknown test suite $Suite" }
    $label = $Suite.Replace('_','-') -replace '-model$', ''
    $before = (Get-FileHash $Program).Hash
    & $Program 1> $Log 2> $ErrorLog
    if ($LASTEXITCODE -ne 0 -or (Get-Item $ErrorLog).Length) { throw "Failed $Suite" }
    $lines = @(Get-Content $Log)
    $rows = @($lines | Where-Object { $_ -cmatch '^PRECISION_OK [^ ]+$' } | Sort-Object -Unique)
    if ($rows.Count -ne $count -or $lines.Count -ne ($count + 1) -or
        $lines[-1] -cne "PRECISION_SUITE $label rows=$count") { throw "Incomplete suite $Suite" }
    if ((Get-FileHash $Program).Hash -cne $before) { throw "Test changed" }
    return $lines
}
