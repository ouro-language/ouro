# Give each Windows driver a separate directory and CPU before it starts a
# bounded descendant. The compiler still runs inside the driver's Job.
param(
    [Parameter(Mandatory)][ValidateSet('tool','client')][string]$Family,
    [Parameter(Mandatory)][string]$Group,
    [ValidatePattern('^[a-fA-F0-9]{64}$')][string]$DevelopmentCompiler
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/native-anvil-observation.ps1"
if ($Group -ceq 'fmt' -and $Family -eq 'tool') {
    $tools = & "$PSScriptRoot/native-groups.ps1" -Family tool
    $assigned = [ordered]@{ 'ouro-fmt' = $tools['ouro-fmt'] }
} else {
    if ($Group -cnotmatch '^([1-9]|1[0-9]|20)$') { throw "Invalid group $Group" }
    $assigned = & "$PSScriptRoot/native-groups.ps1" -Family $Family -Group $Group
}

$env:PATH = ''
$bin = '_build/p8'
$source = if ($Family -eq 'tool') { 'retirement/source' } else { '.' }
$compilerHash = $env:P7_COMPILER_SHA256
if ($PSBoundParameters.ContainsKey('DevelopmentCompiler')) {
    if ($Family -cne 'tool' -or $Group -cne 'fmt') { throw 'Development replay requires the formatter' }
    $bin = '_build/bin'
    $source = '.'
    $compilerHash = $DevelopmentCompiler
}
$seed = (Get-Item "$bin/ouro-native-build.exe").FullName
$driver = (Get-Item "$bin/ouro-tools.exe").FullName
$hashes = @{ $seed = $compilerHash; $driver = (Get-FileHash $driver).Hash }
$prefix = @()
if ($Family -eq 'tool') {
    $driver = (Get-Item "$bin/coil.exe").FullName
    $hashes.Add($driver, (Get-FileHash $driver).Hash)
    $prefix = @('toolchain', 'tools')
}

function Test-Producers {
    foreach ($path in $hashes.Keys) {
        if ((Get-FileHash -LiteralPath $path).Hash -ne $hashes[$path]) { throw "Unexpected producer $path" }
    }
}

function Test-Snapshot([string]$out, [string]$tool, [string]$entry, [string]$image) {
    $base = "$out/_work/$tool"
    $receipt = Read-SnapshotReceipt $base
    $units = $receipt.units
    $words = $receipt.words
    if (!$units.Count -or $units[-1] -cne $entry -or $words.Count -ne (3 + $units.Count) -or
        [IO.Path]::GetFullPath($words[0]) -ine $seed -or $words[1] -cne $entry -or
        [IO.Path]::GetFullPath($words[2]) -ine (Get-Item -LiteralPath $image).FullName) {
        throw "Unexpected snapshot or compiler command for $tool"
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $units.Count; $i++) {
        $unit = $units[$i]
        if ($unit -cnotmatch '^([a-zA-Z0-9_-]+/)*[a-zA-Z0-9_-]+\.ouro$' -or
            !$seen.Add($unit) -or $words[3 + $i] -cne $unit) {
            throw "Unexpected input for $tool at index $i"
        }
    }
    foreach ($unit in @('Ouro.seal') + $units) {
        if ((Get-FileHash -LiteralPath "$base/$unit").Hash -cne (Get-FileHash -LiteralPath "$source/$unit").Hash) {
            throw "Snapshot changed for $tool at $unit"
        }
    }
}

function Read-SnapshotReceipt([string]$base) {
    $units = @(Get-Content -LiteralPath "$base.sources")
    $words = [IO.File]::ReadAllText("$base.argv").Split([char]0)
    if ($words.Count -lt 3) { throw "Truncated command for $base" }
    foreach ($stream in 'stdout','stderr') {
        if (!(Test-Path -LiteralPath "$base.$stream" -PathType Leaf)) { throw "Missing $stream for $base" }
    }
    # Get-Content and ReadAllText discard line endings and encoding markers.
    Confirm-Bytes "$base.sources" ($units -join "`n")
    Confirm-Bytes "$base.argv" ($words -join [char]0)
    Confirm-Bytes "$base.stdout" ($words[2] + "`n")
    Confirm-Bytes "$base.stderr" ''
    return @{ units = $units; words = $words }
}

function Test-ReceiptRefusals([string]$base) {
    # Keep the original compiler evidence intact, including on failure.
    $probe = '_build/receipt-probe/fmt'
    New-Item -ItemType Directory _build/receipt-probe | Out-Null
    $fields = 'sources','argv','stdout','stderr'
    foreach ($field in $fields) { Copy-Item -LiteralPath "$base.$field" -Destination "$probe.$field" }
    $null = Read-SnapshotReceipt $probe
    foreach ($field in $fields) {
        $file = "$probe.$field"
        $bytes = [IO.File]::ReadAllBytes($file)
        if ($field -eq 'argv') { $bad = [byte[]](239,187,191) + $bytes }
        else { $bad = $bytes + [byte]10 }
        [IO.File]::WriteAllBytes($file, $bad)
        try {
            $null = Read-SnapshotReceipt $probe
            throw "Accepted changed $field"
        } catch {
            if ($_.Exception.Message -cne "Unexpected bytes in $file") { throw }
        } finally {
            [IO.File]::WriteAllBytes($file, $bytes)
        }
    }
}

$owner = [Diagnostics.Process]::GetCurrentProcess()
$saved = $owner.ProcessorAffinity
$allowed = @(foreach ($bit in 0..63) {
    $mask = [long]1 -shl $bit
    if ($saved.ToInt64() -band $mask) { [IntPtr]$mask }
})
if ($allowed.Count -lt $assigned.Count) { throw 'Insufficient CPUs for native snapshots' }
New-Item -ItemType Directory _build/images | Out-Null
$children = [ordered]@{}
$rows = [ordered]@{}
try {
    foreach ($name in $assigned.Keys) {
        Test-Producers
        $tool = $name.Substring(5)
        $out = "_build/$name"
        if (Test-Path -LiteralPath $out) { throw "Stale output for $name" }
        if ($Family -eq 'tool') {
            & $driver @prefix --source $source --out _build/rejected --only ../invalid
            if ($LASTEXITCODE -ne 2 -or (Test-Path _build/rejected)) { throw "Unsafe tool selector" }
        }
        $start = [Diagnostics.ProcessStartInfo]::new($driver)
        $start.UseShellExecute = $false
        $start.WorkingDirectory = $PWD.Path
        foreach ($word in $prefix + @('--source', $source, '--out', $out, '--only', $tool)) {
            $start.ArgumentList.Add($word)
        }
        $target = $allowed[$children.Count]
        try {
            $owner.ProcessorAffinity = $target
            $child = [Diagnostics.Process]::Start($start)
            $children.Add($name, $child)
        } finally {
            $owner.ProcessorAffinity = $saved
        }
        if ($child.HasExited) { throw "$name exited during launch with status $($child.ExitCode)" }
        if ($child.ProcessorAffinity -ne $target) {
            throw "$name expected CPU mask $target and inherited $($child.ProcessorAffinity)"
        }
        Write-Host "Building $name on CPU mask $target with PID $($child.Id)"
    }
    foreach ($child in $children.Values) {
        while (!$child.WaitForExit(60000)) {
            $active = @($children.Keys | Where-Object { !$children[$_].HasExited })
            Write-Host "Building $($active -join ', ')"
        }
    }
    foreach ($name in $assigned.Keys) {
        $status = $children[$name].ExitCode
        if ($status -ne 0) { throw "Provisioning failed for $name with exit $status" }
        $tool = $name.Substring(5)
        $out = "_build/$name"
        $image = "$out/$name.exe"
        $entry = $assigned[$name]
        Test-Producers
        Test-Snapshot $out $tool $entry $image
        $digest = (Get-FileHash -LiteralPath $image).Hash
        if ($Family -eq 'tool') {
            & $driver @prefix --source $source --out $out --only $tool
            if ($LASTEXITCODE -ne 1 -or (Get-FileHash $image).Hash -cne $digest) { throw "Output reuse for $name" }
            if ($tool -ceq 'fmt') {
                Test-ReceiptRefusals "$out/_work/$tool"
                $fixtures = if ($source -ceq '.') { '.' } else { $PSScriptRoot }
                & $image --check "$fixtures/tests/analyze/format_good/lf.ouro"
                if ($LASTEXITCODE -ne 0) { throw "Valid formatting rejected" }
                & $image --check "$fixtures/tests/analyze/format_bad/crlf.ouro"
                if ($LASTEXITCODE -ne 1) { throw "Formatting drift accepted" }
            }
        }
        Test-Producers
        $rows.Add($name, [ordered]@{
            revision = $env:GITHUB_SHA
            compiler = $compilerHash
            entry = $entry
            sha256 = $digest
        })
        Copy-Item -LiteralPath $image -Destination _build/images
    }
    $rows | ConvertTo-Json | Set-Content "_build/images/${Family}s.json" -Encoding utf8NoBOM
} finally {
    foreach ($child in $children.Values) {
        if (!$child.HasExited) { $child.Kill($true); $child.WaitForExit() }
        $child.Dispose()
    }
    $owner.Dispose()
}
