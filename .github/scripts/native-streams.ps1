# PowerShell rewrites native stderr line endings when redirecting it with 2>.
# Compare the two original streams from the Windows executable instead.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Program,
    [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Words,
    [Parameter(Mandatory)][string]$Log,
    [Parameter(Mandatory)][int]$ExitCode,
    [Parameter(Mandatory)][AllowEmptyString()][string]$StderrText,
    [AllowEmptyString()][string]$StdoutText = ""
)
$ErrorActionPreference = 'Stop'
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = (Get-Item -LiteralPath $Program -ErrorAction Stop).FullName
$start.UseShellExecute = $false
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
foreach ($word in $Words) { $start.ArgumentList.Add($word) }
$child = [Diagnostics.Process]::new()
$child.StartInfo = $start
$out = [IO.MemoryStream]::new()
$err = [IO.MemoryStream]::new()
try {
    if (!$child.Start()) { throw "Cannot start $Program" }
    $stdout = $child.StandardOutput.BaseStream.CopyToAsync($out)
    $stderr = $child.StandardError.BaseStream.CopyToAsync($err)
    if (!$child.WaitForExit(60000)) {
        $child.Kill($true)
        throw "Timed out waiting for $Log"
    }
    [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout, $stderr))
    [IO.File]::WriteAllBytes("$Log.log", $out.ToArray())
    [IO.File]::WriteAllBytes("$Log.err", $err.ToArray())
    $expectedOutput = [Text.Encoding]::UTF8.GetBytes($StdoutText)
    $expectedError = [Text.Encoding]::UTF8.GetBytes($StderrText)
    if ($child.ExitCode -ne $ExitCode -or
        [Convert]::ToBase64String($out.ToArray()) -cne [Convert]::ToBase64String($expectedOutput) -or
        [Convert]::ToBase64String($err.ToArray()) -cne [Convert]::ToBase64String($expectedError)) {
        throw "Wrong output or status for $Log (exit $($child.ExitCode), stdout $($out.Length) bytes, stderr $($err.Length) bytes)"
    }
} finally {
    $out.Dispose()
    $err.Dispose()
    $child.Dispose()
}
