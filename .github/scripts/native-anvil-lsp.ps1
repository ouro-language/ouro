# Keep all three verified executables open until both wire streams have
# been checked. The native oracle also validates the full LSP session.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$server = '_build/bin/ouro-lsp.exe'
$out = '_build/anvil_lsp'
$log = '_build/results/anvil-lsp'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$encoding = [Text.UTF8Encoding]::new($false,$true)

function Read-Artifact([string] $File) {
    Lock-ClientFile $locks $File
    return $encoding.GetString([IO.File]::ReadAllBytes($File))
}

function Confirm-Artifact([string] $File, [string] $Text) {
    if (![string]::Equals((Read-Artifact $File), $Text, [StringComparison]::Ordinal)) {
        throw "Unexpected Anvil bytes in $File"
    }
}

function Confirm-Directory([string] $Path, [int] $Count) {
    $dir = Get-Item -LiteralPath $Path -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        @(Get-ChildItem -LiteralPath $Path -Force).Count -ne $Count) { throw "Unexpected contents of $Path" }
}

function Read-Frames([string] $Text, [int] $Count) {
    $raw = $encoding.GetBytes($Text)
    $start = 0
    for ($i = 0; $i -lt $Count; $i++) {
        $size = [Math]::Min(32,$raw.Length - $start)
        $prefix = [Text.Encoding]::ASCII.GetString($raw,$start,$size)
        if ($prefix -cnotmatch '^Content-Length: ([1-9][0-9]{0,7})\r\n\r\n') { throw "Invalid frame $i header" }
        $length = [int]$Matches[1]
        $start += $Matches[0].Length
        if ($length -gt ($raw.Length - $start)) { throw "Truncated frame $i" }
        $packet = $encoding.GetString($raw,$start,$length) | ConvertFrom-Json -AsHashtable -NoEnumerate
        if ($packet -isnot [Collections.IDictionary] -or $packet.jsonrpc -cne '2.0') { throw "Invalid frame $i" }
        $packet
        $start += $length
    }
    if ($start -ne $raw.Length) { throw 'Extra LSP bytes' }
}

try {
    Confirm-ClientInputs $locks @($client, $server, '_build/bin/ouro-native-build.exe') 'quality/smith/seeds.json'
    Lock-ClientFile $locks 'quality/smith/strategies.json'
    Lock-ClientFile $locks 'quality/smith/diagnostic_contract.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil LSP directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    & $client --lsp 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil LSP failed with code $LASTEXITCODE" }
    Confirm-Artifact "$log.log" "ANVIL_LSP: PASS cases=1 processes=1`n"
    Confirm-Artifact "$log.err" ''
    Confirm-Directory $out 2
    $case = Read-Artifact "$out/inputs.json" | ConvertFrom-Json -AsHashtable
    if ($env:DEVELOPMENT -ceq 'success' -and
        (Get-FileHash "$out/inputs.json").Hash.ToLowerInvariant() -cne $env:SURFACE_LSP) {
        throw 'Generated LSP fixture differs from the reference'
    }
    if ($case.Count -ne 3 -or $case.recipe -cne 'language_server' -or
        $case.seed -isnot [long] -or $case.seed -ne 1 -or $case.source -isnot [string]) { throw 'Invalid LSP fixture' }
    $dir = (Get-Item "$out/surface-1-language_server").FullName.Replace('\','/')
    $source = "$dir/symbols.ouro"
    $base = "$dir/lsp-session"
    Confirm-Directory $dir 2
    Confirm-Directory $base 4
    Confirm-Artifact $source $case.source
    $row = Read-Artifact "$base/observation.json" | ConvertFrom-Json -AsHashtable
    foreach ($field in 'exit_code','elapsed_ms','timeout_ms','memory_mib','cpu_count','stdout_limit','stderr_limit','peak_bytes') {
        if ($row[$field] -isnot [long]) { throw "Invalid $field for LSP" }
    }
    $exe = (Get-Item $server).FullName.Replace('\','/')
    if ($row.case -cne 'lsp-session' -or $row.cwd.Replace('\','/') -cne $dir -or
        $row.argv -isnot [array] -or $row.argv.Count -ne 1 -or $row.argv[0].Replace('\','/') -cne $exe -or
        $row.pass -isnot [bool] -or !$row.pass -or $row.failure -cne '' -or $row.status -cne 'ok' -or
        $row.capture_status -cne 'ok' -or $row.capture_message -cne '' -or $row.exit_code -ne 0 -or
        $row.stdout -isnot [string] -or $row.stderr -isnot [string] -or $row.stderr.Length -or
        $row.timeout_ms -ne 20000 -or $row.memory_mib -ne 2048 -or $row.cpu_count -ne 1 -or
        $row.stdout_limit -ne 16777216 -or $row.stderr_limit -ne 16777216 -or $row.elapsed_ms -lt 0 -or
        $row.peak_status -cne 'measured' -or $row.peak_bytes -le 0 -or $row.peak_bytes -gt 2GB) {
        throw 'Inconsistent Anvil LSP result'
    }
    Confirm-Artifact "$base/stdout.bin" $row.stdout
    Confirm-Artifact "$base/stderr.bin" ''
    $requests = @(Read-Frames (Read-Artifact "$base/stdin.bin") 8)
    $replies = @(Read-Frames $row.stdout 6)
    $methods = @('initialize','initialized','textDocument/didOpen','textDocument/hover',
                 'textDocument/definition','textDocument/documentSymbol','shutdown','exit')
    $ids = @(1,$null,$null,2,3,4,5,$null)
    for ($i = 0; $i -lt 8; $i++) {
        $request = $requests[$i]
        if ($request.method -cne $methods[$i] -or
            ($null -eq $ids[$i] -and $request.Contains('id')) -or
            ($null -ne $ids[$i] -and ($request.id -isnot [long] -or $request.id -ne $ids[$i]))) {
            throw "Unexpected LSP request $i"
        }
    }
    $uri = ([Uri]::new($source)).AbsoluteUri
    $document = $requests[2].params.textDocument
    if ($requests[0].params.rootUri -cne ([Uri]::new($dir)).AbsoluteUri -or
        $document.languageId -cne 'ouro' -or $document.version -ne 1 -or
        ![string]::Equals($document.text, $case.source, [StringComparison]::Ordinal)) { throw 'Wrong LSP document' }
    $lines = $case.source.TrimEnd("`n").Split("`n")
    $line = [array]::IndexOf($lines, 'def symbol1 (n : Nat)')
    foreach ($i in 2..5) {
        if ($requests[$i].params.textDocument.uri -cne $uri) { throw 'Wrong LSP URI' }
    }
    foreach ($i in 3,4) {
        $point = $requests[$i].params.position
        if ($point.line -ne ($lines.Count - 1) -or $point.character -ne (1 + $lines[-1].IndexOf('symbol1'))) {
            throw 'Wrong LSP request position'
        }
    }
    foreach ($i in 0,2,3,4,5) {
        $id = if ($i -eq 0) { 1 } else { $i }
        if ($replies[$i].id -isnot [long] -or $replies[$i].id -ne $id -or !$replies[$i].Contains('result') -or
            $replies[$i].Contains('error')) { throw "Wrong LSP reply $i" }
    }
    $publish = $replies[1]
    $hover = $replies[2].result.contents.value
    if ($publish.method -cne 'textDocument/publishDiagnostics' -or $publish.params.uri -cne $uri -or
        $publish.params.diagnostics -isnot [array] -or $publish.params.diagnostics.Count -ne 0 -or
        !$hover.Contains("def symbol1 (n : Nat)`n    : Nat") -or !$hover.Contains('Hover contract for symbol1.') -or
        $line -lt 0 -or $replies[3].result.uri -cne $uri -or $replies[3].result.range.start.line -ne $line -or
        $replies[4].result.name -cnotcontains 'symbol1' -or $null -ne $replies[5].result) {
        throw 'Wrong LSP reply content'
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
