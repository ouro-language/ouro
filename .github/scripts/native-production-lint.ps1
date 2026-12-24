# Independently verify the four production selections. --list runs no lint workers.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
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
    foreach ($file in $program,'_build/bin/ouro-pkg.exe',$bench) { Lock-ClientFile $locks $file }
    $sources = @(foreach ($dir in 'std','compiler','tools','samples') { Get-ProductionSources $dir })
    $copies = @{ 'app/src/main.ouro' = 'app/src/main.ouro' }
    foreach ($lib in 'greet','hello') {
        $source = "registry/$lib/src/lib.ouro"
        $copies[$source] = $source
        $copies["app/_ouro_pkgs/$lib/src/lib.ouro"] = $source
    }
    foreach ($source in $copies.Values | Select-Object -Unique) { Lock-ClientFile $locks "samples/pkg/$source" }

    $usage = "usage: native-lint-suite --production N/4 --out _build/NEW_DIR [--list]`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$prefix-invalid" -ExitCode 2 -StderrText $usage `
        -Words @('--production','01/4','--out',"$prefix-1",'--list')
    foreach ($n in 1..4) {
        $out = "$prefix-$n"
        if (Test-Path -LiteralPath $out) { throw "Reused production output $out" }
        $pkg = "$out/production/samples/pkg"
        [string[]] $files = $sources + $bench + @(foreach ($name in $copies.Keys) { "$pkg/$name" })
        [Array]::Sort($files, [StringComparer]::Ordinal)
        $part = @(for ($i = $n - 1; $i -lt $files.Count; $i += 4) { $files[$i] })
        $selection = ($part -join "`n") + "`n"
        $words = '--production',"$n/4",'--out',$out,'--list'
        ./.github/scripts/native-streams.ps1 -Program $program -Log $out -Words $words `
            -ExitCode 0 -StderrText '' -StdoutText $selection
        if ($n -eq 1) {
            ./.github/scripts/native-streams.ps1 -Program $program -Log "$prefix-reuse" -Words $words -ExitCode 1 `
                -StderrText "NATIVE_LINT_FAIL exclusive directory creation: CreateDirectoryW failed, including an existing target`n"
        }
        Confirm-Folder $out 6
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
        Write-Host "Verified production lint selection $n/4 ($($part.Count) of $($files.Count) paths)"
    }
} finally {
    $env:PATH = $oldPath
    foreach ($handle in $locks) { $handle.Dispose() }
}
