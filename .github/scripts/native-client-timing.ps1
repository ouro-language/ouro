# Sample the existing child tree from the workflow shell, outside native Jobs.
# These observations are diagnostic only. Short-lived processes can be missed.
function Start-NativeClientTiming([ValidateSet('surface','syntax')] [string] $Suite) {
    $observe = {
        param($Root, $Suite, $OwnerId, $Stop)
        $ErrorActionPreference = 'Stop'
        $output = $null
        try {
            $build = [IO.Path]::Combine($Root, '_build')
            $results = [IO.Path]::Combine($build, 'results')
            foreach ($dir in $build, $results) {
                if ([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) { return }
            }
            $file = [IO.Path]::Combine($results, "$Suite-process-timing.jsonl")
            $output = [IO.File]::Open($file, 'CreateNew', 'Write', 'Read')
            function Write-TimingRow($Row) {
                $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -Compress -InputObject $Row) + "`n")
                if ($output.Position + $bytes.Length -gt (1MB - 64)) {
                    $bytes = [Text.Encoding]::UTF8.GetBytes('{"event":"limit"}' + "`n")
                    $output.Write($bytes)
                    $output.Flush()
                    throw 'Timing log full'
                }
                $output.Write($bytes)
                $output.Flush()
            }

            # Never log process arguments, exception text, paths or environment.
            $images = @{}
            $tools = if ($Suite -eq 'syntax') {
                'coil', 'ouro-ci-check', 'ouro-suite-syntax', 'ouro-strict-quality-firewall',
                'ouro-lint-style', 'ouro-quality-inputs', 'ouro-fix', 'ouro-fix-check'
            } else {
                $cases = 'anvil_user_runner/run/surface/recipes/6/cases/surface-1-user_test_runner'
                foreach ($name in 'success','failure','runner-bin/success_test','runner-bin/failure_test',
                                  '_build/ouro_test/success_test','_build/ouro_test/failure_test') {
                    $images[[IO.Path]::GetFullPath("$build/$cases/$name.exe")] = $name.Replace('/', '-')
                }
                'coil', 'ouro-test', 'ouro-native-build', 'ouro-suite-anvil-run'
            }
            foreach ($name in $tools) {
                $images[[IO.Path]::Combine($build, 'bin', "$name.exe")] = $name
            }
            function Test-TimingChild($Child) {
                for ($depth = 0; $depth -lt 12; $depth++) {
                    $parent = $Child.Parent
                    if (!$parent -or $parent.StartTime -gt $Child.StartTime) { return $false }
                    if ($parent.Id -eq $OwnerId) { return $true }
                    if (!$images.ContainsKey([string] $parent.Path)) { return $false }
                    $Child = $parent
                }
                return $false
            }

            $earliest = [Diagnostics.Process]::GetCurrentProcess().StartTime
            $previous = @{}
            $count = 0
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $next = 0
            Write-TimingRow @{event='begin'; suite=$Suite; min_poll_ms=1000; sampled=$true}
            while (!$Stop.IsSet -and $clock.Elapsed.TotalHours -lt 6) {
                $scan = $clock.ElapsedMilliseconds
                $current = @{}
                $periodic = $clock.ElapsedMilliseconds -ge $next
                if ($periodic) { $next = $clock.ElapsedMilliseconds + 30000 }
                foreach ($child in [Diagnostics.Process]::GetProcesses()) {
                    if ($Stop.IsSet) { break }
                    try {
                        if ($child.ProcessName -notmatch '^(ouro-|coil|success|failure)' -or
                            $child.StartTime -lt $earliest) { continue }
                        $role = $images[[string] $child.Path]
                        if (!$role -or !(Test-TimingChild $child)) { continue }
                        $started = $child.StartTime.ToUniversalTime()
                        $key = "$($child.Id)-$($started.Ticks)"
                        $mask = try { $child.ProcessorAffinity.ToInt64() } catch { $null }
                        $row = [ordered]@{
                            event='sample'; image=$role; pid=$child.Id; parent_pid=$child.Parent.Id
                            start_utc=$started.ToString('o'); wall_ms=[long] ([DateTime]::UtcNow - $started).TotalMilliseconds
                            cpu_ms=[long] $child.TotalProcessorTime.TotalMilliseconds
                            peak_working_set_bytes=$child.PeakWorkingSet64; affinity=$mask
                        }
                    } catch { continue } # Process disappeared between queries.
                    $current[$key] = $row
                    $count++
                    if ($periodic -or !$previous.ContainsKey($key)) { Write-TimingRow $row }
                }
                foreach ($key in $previous.Keys) {
                    if (!$current.ContainsKey($key)) {
                        $previous[$key].event = 'last'
                        Write-TimingRow $previous[$key]
                    }
                }
                $previous = $current
                # Back off on hosts where a process scan itself takes a long time.
                $pause = [Math]::Clamp(4L * ($clock.ElapsedMilliseconds - $scan), 1000L, 5000L)
                if ($Stop.Wait([int] $pause)) { break }
            }
            # Last sampled values are lower bounds, including on timeout.
            foreach ($row in $previous.Values) {
                $row.event = 'last'
                Write-TimingRow $row
            }
            if ($count) { Write-TimingRow @{event='end'; samples=$count} }
            else { Write-TimingRow @{event='empty'} }
            return $true
        } catch { return $false }
        finally { if ($output) { $output.Dispose() } }
    }
    try {
        $signal = [Threading.ManualResetEventSlim]::new($false)
        $worker = [PowerShell]::Create()
        $null = $worker.AddScript($observe.ToString()).AddArgument($PWD.Path).AddArgument($Suite)
        $null = $worker.AddArgument($PID).AddArgument($signal)
        return @{ Worker=$worker; Signal=$signal; Pending=$worker.BeginInvoke() }
    } catch { return $null }
}

function Stop-NativeClientTiming($Timing) {
    # Never join a busy observer indefinitely or replace the caller's exit status.
    try {
        if ($Timing) {
            $Timing.Signal.Set()
            if ($Timing.Pending.AsyncWaitHandle.WaitOne(1500)) {
                $ok = @($Timing.Worker.EndInvoke($Timing.Pending))
                $Timing.Worker.Dispose()
                $Timing.Signal.Dispose()
                if ($ok.Count -eq 1 -and $ok[0] -eq $true) { return }
            }
        }
        Write-Host 'Native process timing unavailable or incomplete'
    } catch { Write-Host 'Native process timing unavailable or incomplete' }
}
