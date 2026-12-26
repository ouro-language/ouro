# Group zero checks the four original selections. Groups 1..8 run all 128
# slices and check the recorded inventory and results independently.
[CmdletBinding()]
param([ValidateRange(0,8)][int] $Group = 0)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
. ./.github/scripts/native-production-batch.ps1
$program = '_build/bin/ouro-suite-lint.exe'
$prefix = '_build/results/production-lint'
$locks = [Collections.Generic.List[IO.FileStream]]::new()

# The shell chooses samples/* directories as explicit roots. Only descendants
# of a root are filtered by the quality walker and the lint fixture rules.
function Get-ProductionSources([string] $Dir, [switch] $Installed) {
    $root = Get-Item -LiteralPath $Dir -Force
    if (!$root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe production root $Dir"
    }
    foreach ($item in Get-ChildItem -LiteralPath $Dir -Force) {
        $name = $item.Name
        if ($Dir -ceq 'samples' -and $name.StartsWith('.')) { continue }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked input $Dir/$name" }
        if ($Dir -ceq 'samples') {
            if (!$item.PSIsContainer -or $name -cin 'pkg','bench') { continue }
        } elseif (!$Installed) {
            if ($item.PSIsContainer -and $name -cin '_build','_cache','_opam','_tools','.git','node_modules',
                    'test','tests','fixtures','bench','future') { continue }
            if (!$item.PSIsContainer -and $name -cin 'bad_undeclared_perform.ouro','04_holes.ouro') { continue }
        }
        if ($item.PSIsContainer) { Get-ProductionSources "$Dir/$name" -Installed:$Installed }
        elseif ($name.EndsWith('.ouro', [StringComparison]::Ordinal)) { "$Dir/$name" }
    }
}

$oldPath = $env:PATH
try {
    $env:PATH = ''
    $bench = 'samples/bench/core_suite.ouro'
    $programs = @($program, '_build/bin/ouro-pkg.exe')
    if ($Group) {
        foreach ($name in 'coil','ouro-lint','ouro-lint-style','ouro-clippy-grade-firewall','ouro-clippy-structural') {
            $programs += "_build/bin/$name.exe"
        }
    }
    Confirm-ClientInputs $locks $programs 'Ouro.seal'
    Lock-ClientFile $locks $bench
    $sources = @(foreach ($dir in 'std','compiler','tools','samples') { Get-ProductionSources $dir })
    foreach ($path in $sources) { Lock-ClientFile $locks $path }
    $copies = @{ 'app/src/main.ouro' = 'app/src/main.ouro' }
    foreach ($lib in 'greet','hello') {
        $source = "registry/$lib/src/lib.ouro"
        $copies[$source] = $source
        $copies["app/_ouro_pkgs/$lib/src/lib.ouro"] = $source
    }
    foreach ($source in $copies.Values | Select-Object -Unique) { Lock-ClientFile $locks "samples/pkg/$source" }

    if (!$Group) {
        $usage = "usage: native-lint-suite --production N/4 --out _build/NEW_DIR [--list]`n"
        ./.github/scripts/native-streams.ps1 -Program $program -Log "$prefix-invalid" -ExitCode 2 -StderrText $usage `
            -Words @('--production','01/4','--out',"$prefix-1",'--list')
        $usage = "usage: native-lint-suite --production-slice N/128 --out _build/NEW_DIR`n"
        foreach ($bad in '0','01','129','1') {
            $words = @('--production-slice',"$bad/128",'--out',"$prefix-1")
            if ($bad -ceq '1') { $words += '--list' }
            ./.github/scripts/native-streams.ps1 -Program $program -Log "$prefix-invalid-$bad" -ExitCode 2 `
                -StderrText $usage -Words $words
        }
        $indices = 1..4
        $count = 4
    } else {
        $first = 1 + ($Group - 1) * 16
        $indices = $first..($first + 15)
        $count = 128
    }
    foreach ($n in $indices) {
        $out = "$prefix-$n"
        $pkg = "$out/production/samples/pkg"
        [string[]] $files = $sources + $bench + @(foreach ($name in $copies.Keys) { "$pkg/$name" })
        [Array]::Sort($files, [StringComparer]::Ordinal)
        $quarter = @(for ($i = ($n - 1) % 4; $i -lt $files.Count; $i += 4) { $files[$i] })
        $part = @(for ($i = [Math]::Floor(($n - 1) / 4); $i -lt $quarter.Count; $i += $count / 4) { $quarter[$i] })
        if (!$part.Count) { throw "Empty production lint selection $n/$count" }
        $selection = ($part -join "`n") + "`n"
        if ($Group) {
            if ($n % 4 -eq 1) { Invoke-ProductionBatch $program $prefix $n }
            $children = [Math]::Min(128, $part.Count)
            Confirm-Folder $out (6 + 4 * $children)
            for ($child = 1; $child -le $children; $child++) {
                $base = "$out/production-lint-$child"
                $expected = @(for ($i = $child - 1; $i -lt $part.Count; $i += $children) { $part[$i] })
                Confirm-Bytes "$base.txt" (($expected -join "`n") + "`n")
                Confirm-Bytes "$base.out" ''
                Confirm-Bytes "$base.err" ''
                Confirm-Bytes "$base.status" '0'
            }
        } else {
            if (Test-Path -LiteralPath $out) { throw "Reused production output $out" }
            $words = '--production',"$n/4",'--out',$out,'--list'
            ./.github/scripts/native-streams.ps1 -Program $program -Log $out -Words $words `
                -ExitCode 0 -StderrText '' -StdoutText $selection
            if ($n -eq 1) {
                ./.github/scripts/native-streams.ps1 -Program $program -Log "$prefix-reuse" -Words $words -ExitCode 1 `
                    -StderrText "NATIVE_LINT_FAIL exclusive directory creation: CreateDirectoryW failed, including an existing target`n"
            }
            Confirm-Folder $out 6
        }
        Confirm-Folder "$out/production/samples" 1
        Confirm-Bytes "$out/inventory.txt" (($files -join "`n") + "`n")
        Confirm-Bytes "$out/selection.txt" $selection
        $installed = @(Get-ProductionSources $pkg -Installed)
        if ($installed.Count -ne 5) { throw "Wrong production package inventory in $pkg" }
        foreach ($name in $copies.Keys) {
            if ("$pkg/$name" -cnotin $installed -or
                (Get-FileHash -LiteralPath "$pkg/$name").Hash -cne
                (Get-FileHash -LiteralPath "samples/pkg/$($copies[$name])").Hash) {
                throw "Wrong production package copy $pkg/$name"
            }
        }
        Write-Host "Verified production lint selection $n/$count ($($part.Count) of $($files.Count) paths)"
    }
    Confirm-ClientInputs $locks $programs 'Ouro.seal'
} finally {
    $env:PATH = $oldPath
    foreach ($handle in $locks) { $handle.Dispose() }
}
