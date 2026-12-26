# Start one slice of each quarter on distinct inherited CPUs. The native
# worker owns package installation, process budgets and the lint verdict.
function Invoke-ProductionBatch([string] $Program, [string] $Prefix, [int] $First) {
    $owner = [Diagnostics.Process]::GetCurrentProcess()
    $saved = $owner.ProcessorAffinity
    $available = @(foreach ($bit in 0..63) {
        $mask = [long]1 -shl $bit
        if ($saved.ToInt64() -band $mask) { [IntPtr]$mask }
    })
    $batch = @()
    try {
        if ($available.Count -lt 4) { throw 'Four CPUs required for production lint' }
        foreach ($offset in 0..3) {
            $number = $First + $offset
            $out = "$Prefix-$number"
            if (Test-Path -LiteralPath $out) { throw "Reused production output $out" }
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = (Get-Item -LiteralPath $Program).FullName
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            foreach ($word in '--production-slice',"$number/128",'--out',$out) {
                $start.ArgumentList.Add($word)
            }
            $cpu = $available[$offset]
            try {
                $owner.ProcessorAffinity = $cpu
                $child = [Diagnostics.Process]::Start($start)
            } finally {
                $owner.ProcessorAffinity = $saved
            }
            $item = @{ Child = $child; Number = $number; Streams = @(); Writes = @() }
            $batch += $item
            if (!$child.HasExited -and $child.ProcessorAffinity -ne $cpu) {
                throw "Wrong inherited CPU mask for $out"
            }
            foreach ($extension in 'log','err') {
                $file = [IO.File]::Open("$out.$extension", [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
                $item.Streams += $file
                $reader = if ($extension -eq 'log') { $child.StandardOutput } else { $child.StandardError }
                $item.Writes += $reader.BaseStream.CopyToAsync($file)
            }
        }
        foreach ($item in $batch) {
            $number = $item.Number
            while (!$item.Child.WaitForExit(60000)) { Write-Host "Running production lint $number/128" }
            [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$item.Writes)
            foreach ($file in $item.Streams) { $file.Dispose() }
            if ($item.Child.ExitCode -ne 0) { throw "Production lint failed for $number/128" }
            Confirm-Bytes "$Prefix-$number.log" "NATIVE_LINT_PRODUCTION_OK $number/128`n"
            Confirm-Bytes "$Prefix-$number.err" ''
        }
    } finally {
        foreach ($item in $batch) {
            if (!$item.Child.HasExited) { $item.Child.Kill($true); $item.Child.WaitForExit() }
            foreach ($file in $item.Streams) { $file.Dispose() }
            $item.Child.Dispose()
        }
        $owner.Dispose()
    }
}
