# Compare the native generator with the independent checkout inventory, then
# exercise the installed toolchain against the exported tree.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/native-client-inputs.ps1"

$locks = [Collections.Generic.List[IO.FileStream]]::new()
$programs = @('coil', 'ouro-toolchain', 'ouro-native-build', 'ouro-ci-check',
    'ouro-hygiene', 'ouro-release', 'ouro-release-check', 'ouro-synthesize',
    'ouro-lint', 'ouro-lint-style', 'ouro-clippy-grade-firewall', 'ouro-clippy-structural',
    'ouro-analyze', 'ouro-analyze-base', 'ouro-analyze-drive', 'ouro-api-baseline') |
    ForEach-Object { "_build/bin/$_.exe" }
$coil = (Resolve-Path '_build/bin/coil.exe').Path
$git = (Get-Command git.exe -CommandType Application | Select-Object -First 1).Source
$prefix = '_build/results/sources'
$inventory = "$prefix/generated"
$clean = "$prefix/standalone"
$manifest = 'docs/native_source.tsv'
$catalog = 'tools/native_source_catalog.ouro'
$seed = 'seed/ouro-native-build.exe'
$encoding = [Text.UTF8Encoding]::new($false, $true)
$oldPath = $env:PATH

function Invoke-Source([string[]]$Words, [int]$Status = 0, [string]$Failure = '',
                       [string]$Working = '.', [string]$Program = $coil, [byte[]]$Body) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Program
    $start.WorkingDirectory = (Resolve-Path -LiteralPath $Working).Path
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $null -ne $Body
    if ($null -ne $Body) { $start.StandardInputEncoding = $encoding }
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $encoding
    $start.StandardErrorEncoding = $encoding
    $start.Environment['OURO_ROOT'] = $start.WorkingDirectory
    foreach ($word in $Words) { $start.ArgumentList.Add($word) }
    $child = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        if ($null -ne $Body) {
            $child.StandardInput.BaseStream.Write($Body, 0, $Body.Length)
            $child.StandardInput.Close()
        }
        if (!$child.WaitForExit(20 * 60 * 1000)) {
            $child.Kill($true)
            throw "Timeout for $Program $Words"
        }
        if ($child.ExitCode -ne $Status -or
            ($Status -eq 0 -and $stderr.Result.Length) -or
            ($Status -ne 0 -and ($stdout.Result.Length -or !$stderr.Result.Contains($Failure)))) {
            throw "Unexpected exit $($child.ExitCode) for $Program $Words. $($stdout.Result) $($stderr.Result)"
        }
        return $stdout.Result
    } finally { $child.Dispose() }
}

function Test-SynthesisWorker {
    $program = (Resolve-Path '_build/bin/ouro-synthesize.exe').Path
    $path = [IO.Path]::GetFullPath("$prefix/goal.ouro").Replace('\','/')
    [IO.File]::WriteAllText($path, 'def saved : Nat := Z;', $encoding)
    $before = "-- π`r`ndef keep (A : Type) (x : A) : A := "
    $first = $encoding.GetByteCount($before)
    $document = [ordered]@{ path = $path; text = $before + '_;' }
    $snapshot = [ordered]@{ kind = 'ouro.lsp-workspace.v1'; documents = @($document) }
    $bytes = $encoding.GetBytes(($snapshot | ConvertTo-Json -Compress -Depth 4))
    $argsList = @($path, $bytes.Length, '7', $first, ($first + 1))
    $result = Invoke-Source -Words $argsList -Program $program -Body $bytes
    if ($result -cne ('{"kind":"ouro.synthesis.v1","status":"unique","candidates":["x"]}' + "`n")) {
        throw "Unexpected synthesis result $result"
    }
    $argsList[1] = $bytes.Length - 1
    $null = Invoke-Source -Words $argsList -Program $program -Body $bytes -Status 2 `
        -Failure 'incomplete or excess workspace snapshot bytes'
}

function Assert-Identical([string]$Left, [string]$Right) {
    if (![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($Left), [IO.File]::ReadAllBytes($Right))) {
        throw "Different bytes in $Left and $Right"
    }
}

function Test-NativeReceipt {
    $out = "$prefix/receipt"
    $words = 'toolchain','release-check','--git',$git,'--out',$out
    $observed = Invoke-Source $words
    $files = [Collections.Generic.List[string]]::new()
    foreach ($line in [IO.File]::ReadAllLines($manifest, $encoding)) { $files.Add($line.Substring(66)) }
    $files.Add($manifest)
    $files.Sort([StringComparer]::Ordinal)
    $report = ConvertFrom-ClientObject ([IO.File]::ReadAllText("$out/release-package-report.json", $encoding))
    $name = "ouro-$($report.version)-release-manifest.json"
    $source = ConvertFrom-ClientObject ([IO.File]::ReadAllText("$out/$name", $encoding))
    if ($source.kind -cne 'ouro.native-release-source.v1' -or $source.git_commit -cne $env:GITHUB_SHA -or
        $source.dirty -ne $false -or $report.kind -cne $source.kind -or $report.pass -ne $true -or
        $report.file_count -ne $files.Count -or $source.file_count -ne $files.Count -or
        ($source.files -join "\n") -cne ($files -join "\n") -or $source.seed.path -cne $seed -or
        $source.seed.sha256 -cne $env:P7_COMPILER_SHA256 -or $source.source_manifest.path -cne $manifest -or
        $source.source_manifest.sha256 -cne (Get-FileHash $manifest).Hash.ToLowerInvariant() -or
        @(Get-ChildItem -LiteralPath $out -Force).Count -ne 3) { throw 'Incorrect native source receipt' }
    $expected = "RELEASE_PACKAGE: PASS version=$($report.version) files=$($files.Count) out=$out check_only=1 platform=-`n"
    $hashes = @(foreach ($file in $name,'release-package-report.json') {
        (Get-FileHash "$out/$file").Hash.ToLowerInvariant() + "  $file`n"
    })
    foreach ($line in $hashes) { $expected += "RELEASE_SHA256 $line" }
    if ($observed -cne $expected -or [IO.File]::ReadAllText("$out/SHA256SUMS") -cne ($hashes -join '')) {
        throw 'Release receipt hashes or protocol differ'
    }
    $verify = 'toolchain','release-check','--verify-source',$env:GITHUB_SHA,'--git',$git,'--out',$out
    if ((Invoke-Source $verify) -cne "NATIVE_RELEASE_SOURCE_OK revision=$env:GITHUB_SHA files=$($files.Count)`n") {
        throw 'Native source replay failed'
    }
    # Keep a well-formed JSON document with the exact original byte count.
    # A size check alone cannot distinguish this receipt from the original.
    $path = "$out/$name"
    $body = [IO.File]::ReadAllText($path, $encoding)
    $changed = $body.Replace($env:GITHUB_SHA, ('0' * 40))
    if ($changed -ceq $body) { throw 'Could not change the receipt revision' }
    try {
        [IO.File]::WriteAllText($path, $changed, $encoding)
        $null = Invoke-Source -Words $verify -Status 1 -Failure "release replay mismatch: $name"
        if ([IO.File]::ReadAllText($path, $encoding) -cne $changed) { throw 'Replay overwrote a changed receipt' }
    } finally { [IO.File]::WriteAllText($path, $body, $encoding) }
}

function Test-StandaloneAnalysis {
    # These workers must use policy data from the export even when a full
    # checkout is available in the parent directory.
    $near = '_build/near-miss.ouro'
    [IO.File]::WriteAllText("$clean/$near", "-- import `"missing.ouro`";`ndef ok : Type := Type;`n", $encoding)
    if ((Invoke-Source -Words @('lint','--deny',$near) -Working $clean) -cne '') {
        throw 'Unexpected lint output for a commented import'
    }
    $analysis = Invoke-Source -Words @('analyze','--strict','--scope=std/args.ouro') -Working $clean
    if (!$analysis.Contains('ANALYZE_OK profile=strict ') -or !$analysis.Contains(' api_surface=baseline ')) {
        throw "Missing strict API comparison in exported sources $analysis"
    }
    # Counts alone cannot detect missing API fingerprint fragments.
    $report = '_build/source-api.json'
    $words = 'toolchain','api','--check','--report',$report
    $checkout = Invoke-Source -Words $words
    $standalone = Invoke-Source -Words $words -Working $clean
    if (!$checkout.StartsWith('API_BASELINE: OK unchanged rows=') -or $checkout -cne $standalone) {
        throw "Different API results in checkout and export $checkout $standalone"
    }
    Assert-Identical $report "$clean/$report"
}

function Test-Standalone {
    $check = 'toolchain','release','check','--root',$clean
    if ((Invoke-Source $check) -cne "NATIVE_RELEASE_CHECK_OK`n") { throw 'Export failed native inspection' }
    foreach ($path in $manifest, $catalog, $seed) { Assert-Identical $path "$clean/$path" }

    $words = 'toolchain','check','--profile','source-native','--out','_build/check','--quiet','--echo-output'
    $result = Invoke-Source -Words $words -Working $clean
    if ([regex]::Matches($result, '(?m)^NATIVE_SOURCE_OK ').Count -ne 17 -or
        !$result.EndsWith("NATIVE_SOURCE_CHECK_OK`n", [StringComparison]::Ordinal)) {
        throw "Incomplete standalone checks $result"
    }
    Test-StandaloneAnalysis
    $sample = '_build/sample.ouro'
    $image = '_build/sample.exe'
    # These library modules are not needed by the installed tools themselves.
    $application = @'
import "../std/io.ouro", "../std/byte_view.ouro", "../std/csv.ouro";
def main : IO Unit :=
    match byte_view_from_list [255] with
    | Left _ => exit 1
    | Right view => println (csv_get (csv_parse "unused,source-only") Z (byte_view_length view))
    end;
'@
    [IO.File]::WriteAllText("$clean/$sample", $application + "`n", $encoding)
    foreach ($backend in 'c', 'legacy-c') {
        $null = Invoke-Source -Words @('build',$sample,'--backend',$backend,'--out',$image) -Working $clean `
            -Status 2 -Failure "unsupported backend: $backend"
        if (Test-Path "$clean/$image") { throw 'Retired backend produced an executable' }
    }
    $null = Invoke-Source -Words @('build',$sample,'--out',$image) -Working $clean
    $result = Invoke-Source -Words @() -Program (Resolve-Path "$clean/$image").Path -Working $clean
    if ($result -cne "source-only`n") { throw 'Native program failed in the standalone tree' }

    # A larger checkout can contain other project files. Newly discovered
    # std modules and API fragments must never disappear during export.
    $out = "$prefix/rejected"
    $export = 'toolchain','sources','--source',$clean,'--out',$out
    $extra = @{
        'quality/api_surface/unlisted.tsv' = 'unexpected API fragment inventory'
        'std/unlisted.ouro' = 'unexpected standard library inventory'
    }
    foreach ($item in $extra.GetEnumerator()) {
        $path = "$clean/$($item.Key)"
        [IO.File]::WriteAllText($path, "`n", $encoding)
        try {
            $null = Invoke-Source -Words $export -Status 1 -Failure $item.Value
            if (Test-Path $out) { throw "Published sources without $($item.Key)" }
        } finally { [IO.File]::Delete($path) }
    }

    # Even a junction whose destination is inside the tree changes the
    # physical parent of an otherwise permitted tool entry point.
    $target = "$clean/_build/moved-tools"
    [IO.Directory]::Move("$clean/tools", $target)
    try {
        $link = New-Item -ItemType Junction -Path "$clean/tools" -Target (Resolve-Path $target).Path
        try {
            $words = 'toolchain','sources','--inventory','--source',$clean,'--out',$out
            $null = Invoke-Source -Words $words -Status 1 -Failure 'indirect source parent'
            if (Test-Path $out) { throw 'Generated an inventory through a directory junction' }
        } finally { [IO.Directory]::Delete($link.FullName) }
    } finally { [IO.Directory]::Move($target, "$clean/tools") }

    $null = New-Item -ItemType Directory -Path "$clean/compiler/stage0"
    [IO.File]::WriteAllText("$clean/compiler/stage0/driver.c", 'extra')
    $null = Invoke-Source $check 1 'unexpected native source directory: compiler/stage0'
    [IO.File]::Delete("$clean/compiler/stage0/driver.c")
    [IO.Directory]::Delete("$clean/compiler/stage0")
    [IO.File]::AppendAllText("$clean/LICENSE", 'drift')
    $null = Invoke-Source $check 1 'LICENSE: SHA-256 mismatch'
    Copy-Item -LiteralPath LICENSE -Destination "$clean/LICENSE" -Force
    [IO.Directory]::Move("$clean/seed", "$prefix/other-seed")
    $null = New-Item -ItemType Junction -Path "$clean/seed" -Target (Resolve-Path "$prefix/other-seed").Path
    $null = Invoke-Source $check 1 'unsafe native source path'
    [IO.Directory]::Delete("$clean/seed")
    [IO.Directory]::Move("$prefix/other-seed", "$clean/seed")
    [IO.File]::AppendAllText("$clean/$seed", 'drift')
    $null = Invoke-Source $check 1 'native seed SHA-256 mismatch'
    Copy-Item -LiteralPath $seed -Destination "$clean/$seed" -Force
    Assert-Identical $seed "$clean/$seed"
}

try {
    Confirm-ClientInputs $locks $programs $manifest
    Lock-ClientFile $locks $catalog
    $env:PATH = ''
    $null = New-Item -ItemType Directory -Path $prefix
    & "$PSScriptRoot/native-streams.ps1" -Program '_build/bin/ouro-synthesize.exe' -Words @() `
        -Log "$prefix/worker" -ExitCode 2 `
        -StderrText "usage: ouro-synthesize.exe ROOT SNAPSHOT_BYTES VERSION START_BYTE PAST_BYTE`n"
    Test-SynthesisWorker
    $generate = 'toolchain','sources','--inventory','--source','.','--out',$inventory
    if ((Invoke-Source $generate) -cne "NATIVE_SOURCE_INVENTORY_OK`n") { throw 'Inventory generation failed' }
    if (@(Get-ChildItem $inventory -Recurse -File -Force).Count -ne 2) { throw 'Unexpected inventory files' }
    foreach ($path in $manifest, $catalog) { Assert-Identical $path "$inventory/$path" }

    $null = New-Item -ItemType Directory -Path 'seed'
    Copy-Item -LiteralPath '_build/bin/ouro-native-build.exe' -Destination $seed
    $export = 'toolchain','sources','--source','.','--out',$clean
    if ($env:DEVELOPMENT -ceq 'success') {
        if ((Get-FileHash $seed).Hash.ToLowerInvariant() -ceq $env:P7_COMPILER_SHA256) {
            [IO.File]::AppendAllText($seed, 'dev')
        }
        $null = Invoke-Source $export 1 'native seed SHA-256 mismatch'
        if (Test-Path $clean) { throw 'Exported an unverified development compiler' }
        Write-Host 'NATIVE_SOURCE_DEV_REJECTION_OK'
    } else {
        if ((Invoke-Source $export) -cne "NATIVE_SOURCES_OK`n") { throw 'Native export failed' }
        Test-NativeReceipt
        Test-Standalone
        Write-Host 'NATIVE_SOURCE_ACCEPTANCE_OK'
    }
} finally {
    $env:PATH = $oldPath
    foreach ($lock in $locks) { $lock.Dispose() }
}
