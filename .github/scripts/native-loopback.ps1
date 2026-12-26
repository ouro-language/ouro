# External Windows observer for tests/native_loopback_tests.ouro.
# Run the supplied native image directly with a fixed argv. No DNS or remote peers.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Image,
    [Parameter(Mandatory)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$exe = (Get-Item -LiteralPath $Image -ErrorAction Stop).FullName
if (-not [IO.File]::Exists($exe)) { throw "Missing native loopback image $Image" }
$root = [IO.Path]::GetFullPath($Out)
if (Test-Path -LiteralPath $root) { throw "Existing observation directory $root" }
$null = New-Item -ItemType Directory -Path $root -ErrorAction Stop
$digest = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
$loopback = [Net.IPAddress]::Loopback
$lf = [char]10
$config = @(
    'PRECISION_OK loopback/invalid-port'
    'PRECISION_OK loopback/no-connections'
    'PRECISION_OK loopback/too-many-connections'
    'PRECISION_SUITE native-loopback rows=3'
    ''
) -join $lf

function Read-AnnouncedPort([IO.Stream]$Source, [IO.Stream]$Capture) {
    $byte = [byte[]]::new(1)
    $digits = ''
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($digits.Length -le 5) {
        $read = $Source.ReadAsync($byte, 0, 1)
        $left = 10000 - $timer.ElapsedMilliseconds
        if ($left -le 0 -or -not $read.Wait([int]$left) -or $read.Result -ne 1) {
            throw 'Missing bound-port announcement'
        }
        $Capture.WriteByte($byte[0])
        if ($byte[0] -eq 10) {
            if ($digits -cnotmatch '^[1-9][0-9]{0,4}$' -or [int]$digits -gt 65535) {
                throw 'Expected an ephemeral port in 1..65535'
            }
            return [int]$digits
        }
        if ($byte[0] -lt 48 -or $byte[0] -gt 57) { throw 'Non-numeric port' }
        $digits += [char]$byte[0]
    }
    throw 'Port too long'
}

function Assert-Listener([int]$Port, [bool]$Active) {
    $network = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
    $listeners = @($network.GetActiveTcpListeners() | Where-Object { $_.Port -eq $Port })
    if ($Active) {
        if ($listeners.Count -ne 1 -or -not $loopback.Equals($listeners[0].Address)) {
            throw "Expected an exclusive IPv4 loopback listener on $Port"
        }
    } elseif ($listeners.Count -ne 0) {
        throw "Listener still active on $Port"
    }
}

function Invoke-Exchange([string]$Mode, [int]$Port, [int]$Index) {
    [byte[]]$payload = [byte[]]::new(1024)
    for ($i = 0; $i -lt $payload.Length; $i++) { $payload[$i] = $i -band 255 }
    if ($Index -eq 2) { $payload = @(65, 0, 66, 253, 254, 255) }
    if ($Mode -in 'eof', 'deadline') { $payload = @() }
    [byte[]]$expected = @()
    if ($Mode -in 'echo', 'twice') { $expected = $payload }
    if ($Mode -eq 'limit') { $expected = [Text.Encoding]::ASCII.GetBytes('x' * 16384) }
    $prefix = Join-Path $root "$Mode-$Index"
    [IO.File]::WriteAllBytes("$prefix.request", $payload)
    $client = [Net.Sockets.TcpClient]::new([Net.Sockets.AddressFamily]::InterNetwork)
    $received = [IO.MemoryStream]::new()
    try {
        $client.NoDelay = $true
        if (-not $client.ConnectAsync($loopback, $Port).Wait(3000)) { throw "Connect timeout in $Mode" }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $stream = $client.GetStream()
        $stream.WriteTimeout = 2000
        if ($Mode -eq 'eof') { $client.Client.Shutdown([Net.Sockets.SocketShutdown]::Send) }
        if ($payload.Length) { $stream.Write($payload, 0, $payload.Length) }
        $block = [byte[]]::new(4096)
        do {
            $left = 4500 - $timer.ElapsedMilliseconds
            if ($left -le 0) { throw "Read timeout in $Mode" }
            $stream.ReadTimeout = [int]$left
            $count = $stream.Read($block, 0, $block.Length)
            $received.Write($block, 0, $count)
            if ($received.Length -gt 16384) { throw 'Response exceeded 16384 bytes' }
        } while ($count -gt 0)
        $ms = $timer.ElapsedMilliseconds
        if (-not [Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($expected, $received.ToArray())) {
            throw "Wrong response bytes in $Mode exchange $Index"
        }
        if ($Mode -eq 'deadline' -and ($ms -lt 1800 -or $ms -gt 4200)) {
            throw "Expected a two-second connection deadline, got $ms ms"
        }
        return [ordered]@{ sent = $payload.Length; received = $received.Length; elapsed_ms = $ms }
    } finally {
        $client.Dispose()
        [IO.File]::WriteAllBytes("$prefix.response", $received.ToArray())
        $received.Dispose()
    }
}

function Invoke-Probe([string]$Mode) {
    $prefix = Join-Path $root $Mode
    $child = [Diagnostics.Process]::new()
    $child.StartInfo.FileName = $exe
    $child.StartInfo.UseShellExecute = $false
    $child.StartInfo.RedirectStandardOutput = $true
    $child.StartInfo.RedirectStandardError = $true
    if ($Mode -ne 'config') { $child.StartInfo.ArgumentList.Add($Mode) }
    $stdout = [IO.MemoryStream]::new()
    $stderr = [IO.MemoryStream]::new()
    $expected = ''
    $code = 0
    $port = 0
    $acceptMs = $null
    $exchanges = @()
    $started = $false
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        $started = $child.Start()
        if (-not $started) { throw "Cannot start $exe" }
        $errors = $child.StandardError.BaseStream.CopyToAsync($stderr)
        $source = $child.StandardOutput.BaseStream
        if ($Mode -eq 'config') { $expected = $config }
        elseif ($Mode -eq 'invalid') { $code = 2 }
        else {
            $port = Read-AnnouncedPort $source $stdout
            $accept = [Diagnostics.Stopwatch]::StartNew()
            $expected = "$port$lf"
            Assert-Listener $port $true
        }
        $output = $source.CopyToAsync($stdout)
        if ($port -and $Mode -ne 'timeout') {
            $exchanges += Invoke-Exchange $Mode $port 1
            if ($Mode -eq 'twice') { $exchanges += Invoke-Exchange $Mode $port 2 }
        }
        if (-not $child.WaitForExit(10000)) { throw "Process timeout in $Mode" }
        $elapsed = $timer.ElapsedMilliseconds
        if ($Mode -eq 'timeout') {
            $acceptMs = $accept.ElapsedMilliseconds
            if ($acceptMs -lt 4700 -or $acceptMs -gt 7500) {
                throw "Expected a five-second accept timeout, got $acceptMs ms"
            }
        }
        if (-not $output.Wait(2000) -or -not $errors.Wait(2000)) { throw "Unclosed streams in $Mode" }
        if ($child.ExitCode -ne $code -or $stderr.Length -ne 0 -or
            -not [Collections.StructuralComparisons]::StructuralEqualityComparer.Equals(
                [Text.Encoding]::ASCII.GetBytes($expected), $stdout.ToArray())) {
            throw "Unexpected exit $($child.ExitCode), stdout or stderr in $Mode"
        }
        if ($port) { Assert-Listener $port $false }
        if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -cne $digest) { throw 'Native image changed' }
        return [ordered]@{
            mode = $Mode; pid = $child.Id; argv = @($exe) + @($child.StartInfo.ArgumentList)
            port = $port; accept_timeout_ms = $acceptMs; exchanges = $exchanges
            exit_code = $child.ExitCode; elapsed_ms = $elapsed
        }
    } finally {
        if ($started -and -not $child.HasExited) { $child.Kill($true); $null = $child.WaitForExit(2000) }
        [IO.File]::WriteAllBytes("$prefix.stdout", $stdout.ToArray())
        [IO.File]::WriteAllBytes("$prefix.stderr", $stderr.ToArray())
        $stdout.Dispose()
        $stderr.Dispose()
        $child.Dispose()
    }
}

$observations = foreach ($mode in 'config', 'invalid', 'echo', 'twice', 'deadline', 'eof', 'limit', 'overflow', 'timeout') {
    Invoke-Probe $mode
}
[ordered]@{ image_sha256 = $digest; probes = $observations } |
    ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $root 'summary.json') -Encoding utf8NoBOM
Write-Output 'NATIVE_LOOPBACK_OK'
