#requires -Version 7.4
# External Windows observer. Only the supplied native compiler builds the probes.
param(
    [Parameter(Mandatory)][string]$Compiler,
    [Parameter(Mandatory)][string]$Out,
    [Parameter(Mandatory, ParameterSetName = 'Run')][ValidateSet('http', 'sleep')][string]$Suite,
    [Parameter(Mandatory, ParameterSetName = 'Build')][string]$BuildHttpCase
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'The native platform probes require Windows x64.'
}
$root = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
$compilerPath = (Get-Item -LiteralPath $Compiler -Force).FullName
$outputDir = (New-Item -ItemType Directory -Path $Out).FullName
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$observations = [Collections.Generic.List[object]]::new()
. "$PSScriptRoot/native-client-inputs.ps1"
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Assert-Bytes([byte[]]$Actual, [byte[]]$Expected, [string]$Label) {
    if ([Convert]::ToBase64String($Actual) -cne [Convert]::ToBase64String($Expected)) {
        throw "$Label bytes differ, expected $($Expected.Length) bytes, got $($Actual.Length)"
    }
}

# Read only to the end of one expected line. Counting process duration alone
# would allow a delay while constructing an action instead of executing it.
function Read-Marker($Pipe, $Capture, $Clock, [string]$Line) {
    $expected = $utf8.GetBytes("$Line`n")
    $buffer = [byte[]]::new($expected.Length)
    $offset = 0
    while ($offset -lt $buffer.Length) {
        $read = $Pipe.ReadAsync($buffer, $offset, $buffer.Length - $offset)
        $left = 15000 - [int]$Clock.ElapsedMilliseconds
        if ($left -le 0 -or -not $read.Wait($left)) { throw "Timeout waiting for $Line" }
        $count = $read.GetAwaiter().GetResult()
        if ($count -eq 0) { throw "Unexpected EOF waiting for $Line" }
        $Capture.Write($buffer, $offset, $count)
        $offset += $count
    }
    $when = $Clock.Elapsed.TotalSeconds
    Assert-Bytes $buffer $expected $Line
    return $when
}

function Read-Post($Stream, [int]$Port, [byte[]]$Body, [bool]$RequireHeader) {
    $Stream.ReadTimeout = 5000
    $Stream.WriteTimeout = 5000
    $header = [Text.StringBuilder]::new()
    do {
        $byte = $Stream.ReadByte()
        if ($byte -lt 0 -or $byte -gt 127 -or $header.Length -ge 8192) { throw 'Invalid HTTP header' }
        [void]$header.Append([char]$byte)
    } until ($byte -eq 10 -and $header.ToString().EndsWith("`r`n`r`n"))
    $lines = $header.ToString().Split("`r`n", [StringSplitOptions]::RemoveEmptyEntries)
    if ($lines[0] -cne 'POST /echo HTTP/1.1') { throw "Expected POST /echo, got $($lines[0])" }
    $fields = @{}
    foreach ($line in $lines[1..($lines.Length - 1)]) {
        $pair = $line.Split(':', 2)
        if ($pair.Length -ne 2 -or $fields.ContainsKey($pair[0])) { throw 'Invalid or duplicate HTTP field' }
        $fields[$pair[0]] = $pair[1].Trim()
    }
    if ($fields['Host'] -cne "127.0.0.1:$Port" -or $fields['Content-Length'] -cne [string]$Body.Length -or
        $fields.ContainsKey('Transfer-Encoding') -or $fields.ContainsKey('Injected')) {
        throw 'HTTP host, framing or header validation failed'
    }
    if ($RequireHeader -and $fields['X-Ouro'] -cne 'native') { throw 'Missing X-Ouro: native' }
    $data = [byte[]]::new($Body.Length)
    $Stream.ReadExactly($data, 0, $data.Length)
    Assert-Bytes $data $Body 'POST body'
    return ,$data
}

function Observe-Http($Child, $Listener, [string]$Scenario) {
    $count = switch ($Scenario) { 'roundtrip' { 3 } 'status' { 1 } 'timeout' { 1 } 'timeout-delayed' { 1 } default { 0 } }
    $body = [byte[]]@(65, 0, 255, 128, 10, 13, 90)
    if ($Scenario -eq 'roundtrip') { $body = [byte[]]($body * 4096) }
    if ($Scenario -in 'timeout','timeout-delayed') { $body = $utf8.GetBytes('body') }
    for ($index = 1; $index -le $count; $index++) {
        $accept = $Listener.AcceptTcpClientAsync()
        if (-not $accept.Wait(12000)) { throw "Missing $Scenario request $index" }
        $connection = $accept.GetAwaiter().GetResult()
        try {
            $stream = $connection.GetStream()
            $data = Read-Post $stream $Listener.LocalEndpoint.Port $body ($Scenario -eq 'roundtrip')
            [IO.File]::WriteAllBytes("$outputDir/$Scenario-$index.post", $data)
            if ($Scenario -eq 'timeout') {
                if (-not $Child.WaitForExit(20000)) { throw 'WinHTTP deadline not enforced' }
            } elseif ($Scenario -eq 'timeout-delayed') {
                # A valid response arriving after the five-second deadline must
                # yield error 12002. Some OS versions finish the blocking phase
                # before they check the deadline, so neither fake a peer close
                # nor assume hard wall-clock cancellation.
                if (-not $Child.WaitForExit(6000)) {
                    $late = $utf8.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: 4`r`nConnection: close`r`n`r`nbody")
                    $stream.Write($late, 0, $late.Length)
                    if (-not $Child.WaitForExit(10000)) { throw 'WinHTTP deadline not enforced' }
                }
            } else {
                $status = if ($Scenario -eq 'roundtrip') { '207 Multi-Status' } else { '418 Error' }
                $reply = "HTTP/1.1 $status`r`nContent-Length: $($data.Length)`r`nConnection: close`r`n`r`n"
                $header = $utf8.GetBytes($reply)
                $stream.Write($header, 0, $header.Length)
                $stream.Write($data, 0, $data.Length)
            }
        } finally {
            $connection.Dispose()
        }
    }
    return $count
}

function Invoke-Probe {
    param(
        [string]$Name, [string]$Image, [string[]]$Words = @(), [int]$ExitCode = 0,
        [string]$Stdout = '', [string]$Stderr = '', [int]$TimeoutMs = 15000,
        [string[]]$Markers = @(), [switch]$Hold, $Listener = $null,
        [Collections.Generic.List[object]]$Records = $observations
    )
    $before = (Get-FileHash -LiteralPath $Image -Algorithm SHA256).Hash
    $info = [Diagnostics.ProcessStartInfo]::new($Image)
    $info.UseShellExecute = $false
    if ($Image -ceq $compilerPath) {
        $info.WorkingDirectory = $root
    } else {
        $info.WorkingDirectory = (New-Item -ItemType Directory -Path "$outputDir/run-$Name").FullName
        $info.Environment.Clear()
        $info.Environment['SystemRoot'] = $env:SystemRoot
        $info.Environment['WINDIR'] = $env:WINDIR
    }
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment['PATH'] = ''
    foreach ($word in $Words) { $info.ArgumentList.Add($word) }
    $stdoutBytes = [IO.MemoryStream]::new()
    $stderrBytes = [IO.MemoryStream]::new()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $child = [Diagnostics.Process]::Start($info)
    try {
        $errTask = $child.StandardError.BaseStream.CopyToAsync($stderrBytes)
        $pipe = $child.StandardOutput.BaseStream
        $times = [ordered]@{}
        foreach ($marker in $Markers) {
            $times[$marker] = Read-Marker $pipe $stdoutBytes $clock $marker
            $Stdout += "$marker`n"
        }
        $outTask = $pipe.CopyToAsync($stdoutBytes)
        $requests = 0
        if ($null -ne $Listener) { $requests = Observe-Http $child $Listener $Name }
        if ($Hold) {
            if ($child.WaitForExit(1350)) { throw "$Name returned early" }
            $child.Kill($true)
        }
        $left = $TimeoutMs - [int]$clock.ElapsedMilliseconds
        if ($left -le 0 -or -not $child.WaitForExit($left)) { throw "$Name timed out" }
        $clock.Stop()
        if (-not $errTask.Wait(5000) -or -not $outTask.Wait(5000)) { throw "$Name streams did not close" }
        $actualOut = $stdoutBytes.ToArray()
        $actualErr = $stderrBytes.ToArray()
        [IO.File]::WriteAllBytes("$outputDir/$Name.stdout", $actualOut)
        [IO.File]::WriteAllBytes("$outputDir/$Name.stderr", $actualErr)
        if (-not $Hold -and $child.ExitCode -ne $ExitCode) {
            throw "$Name exit $($child.ExitCode), expected $ExitCode. $($utf8.GetString($actualErr))"
        }
        Assert-Bytes $actualOut $utf8.GetBytes($Stdout) "$Name stdout"
        Assert-Bytes $actualErr $utf8.GetBytes($Stderr) "$Name stderr"
        if ($null -ne $Listener -and $Listener.Pending()) { throw "$Name sent an extra request" }
        if ($Name -in 'timeout','timeout-delayed' -and $clock.Elapsed.TotalSeconds -lt 4.2) { throw 'Premature HTTP timeout' }
        if ($Markers.Length -gt 0) {
            if ($times.ASYNC_CONSTRUCTED - $times.ASYNC_BEFORE -gt 0.80) { throw "$Name construction waited" }
            if ($Name -eq 'zero' -and $times.ASYNC_AFTER - $times.ASYNC_CONSTRUCTED -gt 0.80) {
                throw 'Zero sleep waited'
            }
            $minimum = if ($Name -eq 'two') { 1.85 } else { 0.85 }
            $previous = $times.ASYNC_CONSTRUCTED
            foreach ($target in $(switch ($Name) {
                'short' { 'ASYNC_AFTER' }
                'two' { 'ASYNC_AFTER' }
                'delay' { 'ASYNC_ACTION' }
                'reused' { 'ASYNC_FIRST'; 'ASYNC_AFTER' }
            })) {
                $interval = $times[$target] - $previous
                if ($interval -lt $minimum -or $interval -gt 12) { throw "$Name interval $interval outside limits" }
                $previous = $times[$target]
            }
        }
        if ((Get-FileHash -LiteralPath $Image -Algorithm SHA256).Hash -cne $before) {
            throw "$Name image changed"
        }
        if ($Image -cne $compilerPath -and [IO.Directory]::GetFileSystemEntries($info.WorkingDirectory).Length) {
            throw "$Name wrote to its clean working directory"
        }
        $row = [ordered]@{
            case = $Name; image_sha256 = $before; argv = @($Image) + $Words; cwd = $info.WorkingDirectory
            exit = $child.ExitCode; cancelled_by_observer = $Hold.IsPresent
            seconds = $clock.Elapsed.TotalSeconds; markers = $times; posts = $requests
        }
        $Records.Add($row)
        Write-Host "NATIVE_PLATFORM_OK $Name exit=$($child.ExitCode) seconds=$($row.seconds) posts=$requests"
    } finally {
        if (-not $child.HasExited) { $child.Kill($true); $child.WaitForExit() }
        $child.Dispose()
        $stdoutBytes.Dispose()
        $stderrBytes.Dispose()
    }
}

function Build-Probe([string]$Name, [string]$Entry) {
    $image = "$outputDir/$Name.exe".Replace('\', '/')
    Invoke-Probe -Name "build-$Name" -Image $compilerPath -Words @($Entry, $image) -Stdout "$image`n" -TimeoutMs 1800000
    return (Get-Item -LiteralPath $image).FullName
}

# Keep the inspector build receipt separate from the fixed service inventories.
function New-ImportInspector {
    $rows = [Collections.Generic.List[object]]::new()
    $path = "$outputDir/imports.exe".Replace('\', '/')
    Invoke-Probe -Name 'build-imports' -Image $compilerPath -Records $rows -TimeoutMs 1800000 `
        -Words @('tests/native_platform_imports.ouro', $path) -Stdout "$path`n"
    if ($rows.Count -ne 1 -or $rows[0].image_sha256 -cne $initialCompiler) { throw 'Wrong inspector producer' }
    Lock-ClientFile $locks $path
    $rows[0].output_sha256 = (Get-FileHash -LiteralPath $path).Hash
    $rows[0] | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath "$outputDir/imports.json" -Encoding utf8NoBOM
    return $path
}

function Confirm-ProbeImports([string] $Name, [string] $Image, [string] $Hash) {
    Lock-ClientFile $locks $Image
    if ((Get-FileHash -LiteralPath $Image).Hash -cne $Hash) { throw "Probe changed before inspection: $Name" }
    $streams = "$PSScriptRoot/native-streams.ps1"
    & $streams -Program $inspector -Words @($Name, $Image) -Log "$outputDir/imports-$Name" `
        -ExitCode 0 -StdoutText "NATIVE_PLATFORM_IMPORTS: PASS $Name`n" -StderrText ''
    $other = if ($Name -ceq 'sleep') { 'roundtrip' } else { 'sleep' }
    & $streams -Program $inspector -Words @($other, $Image) -Log "$outputDir/imports-$Name-wrong" `
        -ExitCode 1 -StderrText "NATIVE_PLATFORM_IMPORTS: FAIL $other unexpected import table`n"
}

function Assert-SleepInventory([string]$Image, [string]$Digest) {
    # Cross-check the ordered observations independently of the invocation loop.
    $start = 'ASYNC_BEFORE', 'ASYNC_CONSTRUCTED'
    $finish = $start + 'ASYNC_AFTER'
    $markers = [ordered]@{
        'build-sleep' = @()
        zero = $finish
        short = $finish
        two = $finish
        delay = $start + 'ASYNC_ACTION' + 'ASYNC_AFTER'
        reused = $start + 'ASYNC_FIRST' + 'ASYNC_AFTER'
        wide32 = $start
        wide64 = $start
        values = @()
        usage = @()
    }
    $expected = @($markers.Keys)
    if ($observations.Count -ne $expected.Count) { throw 'Incomplete sleep observations' }
    if ((Get-FileHash -LiteralPath $Image -Algorithm SHA256).Hash -cne $Digest) { throw 'Sleep image changed' }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        $name = $expected[$i]
        $row = $observations[$i]
        $hash = if ($i -eq 0) { $initialCompiler } else { $Digest }
        $held = $name -in 'wide32', 'wide64'
        $code = if ($name -eq 'usage') { 64 } else { 0 }
        [string[]]$words = switch ($name) {
            'build-sleep' { $compilerPath; 'tests/native_async_sleep_probe.ouro'; $Image.Replace('\', '/') }
            'usage' { $Image }
            default { $Image; $name }
        }
        $cwd = if ($i -eq 0) { $root } else { [IO.Path]::Combine($outputDir, "run-$name") }
        if ($row.case -cne $name -or $row.image_sha256 -cne $hash -or $row.cwd -cne $cwd -or
            $row.posts -ne 0 -or $row.cancelled_by_observer -ne $held -or (!$held -and $row.exit -ne $code) -or
            ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals(
                [string[]]$row.markers.Keys, [string[]]$markers[$name]) -or
            ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals([string[]]$row.argv, $words)) {
            throw "Unexpected sleep observation at index $i for $name"
        }
    }
}

function Invoke-SleepSuite {
    $image = Build-Probe 'sleep' 'tests/native_async_sleep_probe.ouro'
    $digest = (Get-FileHash -LiteralPath $image -Algorithm SHA256).Hash
    Confirm-ProbeImports 'sleep' $image $digest
    $begin = @('ASYNC_BEFORE', 'ASYNC_CONSTRUCTED')
    foreach ($mode in @('zero', 'short', 'two', 'delay', 'reused', 'wide32', 'wide64')) {
        $markers = $begin
        if ($mode -eq 'delay') { $markers += 'ASYNC_ACTION' }
        if ($mode -eq 'reused') { $markers += 'ASYNC_FIRST' }
        $wide = $mode.StartsWith('wide')
        if (-not $wide) { $markers += 'ASYNC_AFTER' }
        Invoke-Probe -Name $mode -Image $image -Words $mode -Markers $markers -Hold:$wide
    }
    $values = @(
        'millisecond-constant', 'loop-flag-constant', 'last-finite-word', 'infinite-word-recognized-not-called',
        'over-u32-conversion-rejected', 'over-u64-conversion-rejected', 'wide32-seconds-preserved', 'wide64-seconds-preserved'
    )
    $text = ''
    foreach ($value in $values) { $text += "PRECISION_OK async-sleep/$value`n" }
    Invoke-Probe -Name 'values' -Image $image -Words 'values' -Stdout "${text}PRECISION_SUITE async-sleep rows=8`n"
    $usage = "usage: native-async-sleep zero|short|two|delay|reused|wide32|wide64|values`n"
    Invoke-Probe -Name 'usage' -Image $image -ExitCode 64 -Stderr $usage
    Assert-SleepInventory $image $digest
}

$httpCases = @('declared', 'invalid_utf8', 'deferred', 'injection', 'roundtrip', 'status', 'timeout', 'failure')
if ($PSCmdlet.ParameterSetName -eq 'Build') {
    if ($BuildHttpCase -cnotin $httpCases) { throw 'Unknown HTTP build case' }
    $image = Build-Probe $BuildHttpCase "tests/native_managed/http_$BuildHttpCase.ouro"
    if ($observations.Count -ne 1) { throw 'Missing build observation' }
    return [PSCustomObject]@{
        name = $BuildHttpCase; build = $observations[0]; digest = (Get-FileHash -LiteralPath $image).Hash
    }
}

function Invoke-HttpSuite {
    # Give each compiler invocation a fresh output directory. Wait for all
    # compilers before observing request timeouts and keep the original order.
    $observer = $PSCommandPath
    $builds = @($httpCases | ForEach-Object -ThrottleLimit 4 -Parallel {
        $ErrorActionPreference = 'Stop'
        $script = $using:observer
        & $script -Compiler $using:compilerPath -Out "$using:outputDir/$_" -BuildHttpCase $_
    })
    if ($builds.Count -ne $httpCases.Count) { throw 'Incomplete HTTP builds' }
    foreach ($scenario in $httpCases) {
        $matchesForCase = @($builds | Where-Object { $_.name -ceq $scenario })
        if ($matchesForCase.Count -ne 1) { throw "Missing or duplicate build for $scenario" }
        $result = $matchesForCase[0]
        $image = (Get-Item -LiteralPath "$outputDir/$scenario/$scenario.exe").FullName
        if ($result.build.case -cne "build-$scenario" -or $result.build.image_sha256 -cne $initialCompiler -or
            (Get-FileHash -LiteralPath $image).Hash -cne $result.digest) {
            throw "Mismatched HTTP build for $scenario"
        }
        Confirm-ProbeImports $scenario $image $result.digest
        $observations.Add($result.build)
        if ($scenario -in @('declared', 'invalid_utf8')) {
            $code = if ($scenario -eq 'declared') { 42 } else { 73 }
            Invoke-Probe -Name $scenario -Image $image -ExitCode $code
            continue
        }
        # The no-proxy WinHTTP adapter gets only literal loopback URLs.
        # Keep the refused endpoint bound but never put it in listening state.
        if ($scenario -eq 'failure') {
            $endpoint = [Net.Sockets.Socket]::new(
                [Net.Sockets.AddressFamily]::InterNetwork, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Tcp)
            try {
                $endpoint.ExclusiveAddressUse = $true
                $endpoint.Bind([Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 0))
                $port = $endpoint.LocalEndPoint.Port
                Invoke-Probe -Name $scenario -Image $image -ExitCode 42 -Words "http://127.0.0.1:$port/echo" -TimeoutMs 30000
            } finally {
                $endpoint.Dispose()
            }
            continue
        }
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        $listener.ExclusiveAddressUse = $true
        try {
            $listener.Start()
            $port = $listener.LocalEndpoint.Port
            Invoke-Probe -Name $scenario -Image $image -ExitCode 42 -Words "http://127.0.0.1:$port/echo" `
                -Listener $listener -TimeoutMs 30000
            if ($scenario -eq 'timeout') {
                Invoke-Probe -Name 'timeout-delayed' -Image $image -ExitCode 42 -Words "http://127.0.0.1:$port/echo" `
                    -Listener $listener -TimeoutMs 30000
            }
        } finally {
            $listener.Stop()
        }
    }
}

$initialCompiler = (Get-FileHash -LiteralPath $compilerPath -Algorithm SHA256).Hash
try {
    Lock-ClientFile $locks $compilerPath
    $inspector = New-ImportInspector
    if ($Suite -eq 'sleep') { Invoke-SleepSuite } else { Invoke-HttpSuite }
    if ((Get-FileHash -LiteralPath $compilerPath -Algorithm SHA256).Hash -cne $initialCompiler) {
        throw 'Compiler changed during the platform probes'
    }
    if ($Suite -eq 'http' -and $observations.Count -ne 17) { throw 'Incomplete HTTP observations' }
    $observations | ConvertTo-Json -Depth 6 -AsArray | Set-Content -LiteralPath "$outputDir/observations.json" -Encoding utf8NoBOM
    Write-Host "NATIVE_PLATFORM_SUITE $Suite rows=$($observations.Count)"
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
