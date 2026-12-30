# The CI observer and stage images stay outside the source directory.
# Each Windows job receives only the declared sources, predecessor and pins.
param([Parameter(Mandatory)][ValidateSet("Inputs", "N2", "N3")][string]$Stage)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Join-Path $PSScriptRoot 'source'
$seed = Join-Path $PSScriptRoot 'N1.exe'
$previous = if ($Stage -ceq 'N3') { Join-Path $PSScriptRoot 'N2.exe' } else { $seed }
$target = Join-Path $PSScriptRoot "$Stage.exe"
$receipt = Join-Path $PSScriptRoot "$Stage.json"
$manifest = Join-Path $root 'docs/native_source.tsv'
$order = Join-Path $PSScriptRoot 'compiler.units'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$env:PATH = ''

function Assert-Digest([string]$File, [string]$Digest) {
    $item = Get-Item -LiteralPath $File -Force
    if ($item.PSIsContainer -or $item.LinkType -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $Digest -cnotmatch '^[a-f0-9]{64}$' -or
        (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Digest) {
        throw "Unverified rebuild input $File"
    }
}

function Assert-Inputs([switch]$Built) {
    # Guard the directory the Windows loader searches beside the compiler.
    # The source subtree has its own exhaustive inventory below.
    $files = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in 'source', 'observe.ps1', 'compiler.units', 'N1.exe') { [void]$files.Add($name) }
    if ($Stage -ceq 'N3') {
        [void]$files.Add('N2.exe')
        [void]$files.Add('N2.json')
    }
    if ($Built) { [void]$files.Add("$Stage.exe") }
    foreach ($item in Get-ChildItem -LiteralPath $PSScriptRoot -Force) {
        if (!$files.Remove($item.Name) -or $item.LinkType -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $item.PSIsContainer -ne ($item.Name -ceq 'source')) {
            throw "Unexpected rebuild entry $($item.Name)"
        }
    }
    if ($files.Count) { throw 'Incomplete rebuild inputs' }
    Assert-Digest $PSCommandPath $env:OBSERVER_SHA256
    Assert-Digest $order $env:UNITS_SHA256
    Assert-Digest $manifest $env:MANIFEST_SHA256
    Assert-Digest $seed $env:P7_COMPILER_SHA256
    Assert-Digest $previous $env:P7_COMPILER_SHA256
    if ($Stage -ceq 'N3') {
        Assert-Digest (Join-Path $PSScriptRoot 'N2.json') $env:PREDECESSOR_RECEIPT_SHA256
    }
    $wanted = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $wanted.Add('docs/native_source.tsv', $env:MANIFEST_SHA256)
    $dirs = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $metadata = @(
        'LICENSE', 'Ouro.seal', 'docs/native_seed.json', 'docs/tcb.md',
        'quality/api_surface.tsv', 'quality/clippy_grade_rules.json', 'quality/diagnostics.json',
        'quality/api_surface/practical-capability.tsv', 'quality/api_surface/practical-workflow-config-data.tsv',
        'quality/api_surface/practical-workflow-lines.tsv', 'quality/api_surface/practical-workflow-process-report.tsv',
        'quality/api_surface/practical-workflow-tables-validation.tsv', 'quality/api_surface/practical-workflow-workspace.tsv',
        'runtime/windows_atomics.c', 'runtime/windows_d3d12.c', 'runtime/windows_simd.c'
    )
    $metadataPattern = ($metadata | ForEach-Object { [Regex]::Escape($_) }) -join '|'
    $unit = '(?:compiler|runtime|std|tools)/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.ouro'
    $rowPattern = "^([a-f0-9]{64})  ($unit|$metadataPattern)$"
    $retired = @('compiler/backend.ouro', 'compiler/checked_program_c.ouro', 'compiler/extract.ouro',
                 'compiler/jsir.ouro', 'compiler/pipeline.ouro', 'compiler/print_c.ouro')
    foreach ($row in [IO.File]::ReadAllLines($manifest, $utf8)) {
        if ($row -cnotmatch $rowPattern) {
            throw "Malformed source manifest row"
        }
        $name = $Matches[2]
        if ($name -in $retired -or $name -ilike 'compiler/stage0/*' -or $name -ilike 'compiler/bootstrap/*' -or
            $name -ilike 'runtime/hosted/*' -or $name -ilike 'tools/hosted/*') {
            throw "Retired native source $name"
        }
        $wanted.Add($name, $Matches[1])
        for ($i = $name.IndexOf('/'); $i -ge 0; $i = $name.IndexOf('/', $i + 1)) {
            [void]$dirs.Add($name.Substring(0, $i))
        }
    }
    foreach ($name in $metadata) {
        if (!$wanted.ContainsKey($name)) { throw "Missing required metadata $name" }
    }
    foreach ($name in 'runtime/platform/windows_atomics.ouro', 'runtime/platform/windows_d3d12.ouro',
                      'runtime/platform/windows_simd.ouro', 'runtime/platform/windows_threads.ouro', 'runtime/win64_value.ouro') {
        if (!$wanted.ContainsKey($name)) { throw "Missing runtime module $name" }
    }
    foreach ($unit in $units) {
        if (!$wanted.ContainsKey($unit) -or !$unit.EndsWith('.ouro', [StringComparison]::Ordinal)) {
            throw "Compiler unit missing from shipping closure $unit"
        }
    }
    $count = $wanted.Count
    if ((Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Indirect source root'
    }
    foreach ($file in Get-ChildItem -LiteralPath $root -Force -Recurse) {
        $path = [IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Indirect input $path" }
        if ($file.PSIsContainer) {
            if (!$dirs.Remove($path)) { throw "Unexpected directory $path" }
        } else {
            if (!$wanted.ContainsKey($path)) { throw "Unexpected input $path" }
            Assert-Digest $file.FullName $wanted[$path]
            [void]$wanted.Remove($path)
        }
    }
    if ($dirs.Count -or $wanted.Count) { throw "Incomplete standalone source tree" }
    return $count
}

Assert-Digest $order $env:UNITS_SHA256
$units = [IO.File]::ReadAllLines($order, $utf8)
$entry = 'tools/native_build.ouro'
if (!$units.Count -or $units[-1] -cne $entry -or
    [Collections.Generic.HashSet[string]]::new($units, [StringComparer]::OrdinalIgnoreCase).Count -ne $units.Count) {
    throw 'Invalid compiler unit list'
}
foreach ($file in $target, $receipt) {
    if (Test-Path -LiteralPath $file) { throw "Stale output $file" }
}
$sourceCount = Assert-Inputs
if ($Stage -ceq 'Inputs') {
    Write-Host "NATIVE_INPUTS_OK files=$sourceCount"
    return
}
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = $previous
$start.WorkingDirectory = $root
$start.UseShellExecute = $false
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$start.Environment.Clear()
$start.Environment['SystemRoot'] = $env:SystemRoot
$start.Environment['PATH'] = ''
foreach ($word in @($entry, $target) + $units) { $start.ArgumentList.Add($word) }

$watch = [Diagnostics.Stopwatch]::StartNew()
$child = [Diagnostics.Process]::Start($start)
try {
    $out = $child.StandardOutput.ReadToEndAsync()
    $err = $child.StandardError.ReadToEndAsync()
    if (!$child.WaitForExit(345 * 60 * 1000)) {
        $child.Kill($true)
        throw "$Stage exceeded its deadline"
    }
    if ($child.ExitCode -ne 0 -or $out.Result -cne "$target`n" -or $err.Result.Length) {
        throw "$Stage failed ($($child.ExitCode)) $($err.Result)"
    }
} finally {
    $child.Dispose()
}
if ((Assert-Inputs -Built) -ne $sourceCount) { throw 'Source inventory changed during rebuild' }
Assert-Digest $target $env:P7_COMPILER_SHA256
if (![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($previous), [IO.File]::ReadAllBytes($target))) {
    throw "Unsigned images differ at $Stage"
}
[ordered]@{
    stage = $Stage
    revision = $env:GITHUB_SHA
    source_manifest_sha256 = $env:MANIFEST_SHA256
    ordered_inputs_sha256 = $env:UNITS_SHA256
    source_count = $sourceCount
    compiler_units = $units.Count
    predecessor_sha256 = $env:P7_COMPILER_SHA256
    image_sha256 = (Get-FileHash -LiteralPath $target).Hash.ToLowerInvariant()
    bytes = (Get-Item -LiteralPath $target).Length
    elapsed_ms = $watch.ElapsedMilliseconds
} | ConvertTo-Json | Set-Content -LiteralPath $receipt -Encoding utf8NoBOM
Write-Host "NATIVE_REBUILD_OK $Stage units=$($units.Count)"
