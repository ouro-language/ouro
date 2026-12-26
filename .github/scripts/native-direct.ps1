# Test the installed programs directly. The public launcher's override checks
# must also hold when a client starts one of its companion images itself.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/native-client-inputs.ps1"
$streams = "$PSScriptRoot/native-streams.ps1"
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$images = @('test','pkg','lsp','lint','fmt','clippy-grade-firewall') |
    ForEach-Object { "_build/bin/ouro-$_.exe" }
$prefix = '_build/results/direct'
$sample = 'tests/native_cli/no_main.ouro'
$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT
$checker = 'OURO_TEST_CHECK','OURO_PKG_CHECK','OURO_HOSTED_COMPILER_WRAPPER'
$lint = 'OURO_LINT_STYLE_EXE','OURO_LINT_SEMANTIC_EXE','OURO_CI_LINT_STAGE','OURO_CI_LINT_SUBSHARD'
$cases = [ordered]@{
    test = @{ settings = $checker + 'OURO_TEST_BUILD'; words = @('--help') }
    pkg = @{ settings = $checker; words = @('--help') }
    lsp = @{ settings = $checker + 'OURO_HOSTED_FMT'; words = @() }
    lint = @{ settings = $lint; words = @('--changed','--list','--','std/io.ouro') }
}
try {
    Confirm-ClientInputs $locks $images 'quality/clippy_grade_rules.json'
    Lock-ClientFile $locks $sample
    Lock-ClientFile $locks 'std/io.ouro'
    $env:PATH = ''
    $env:OURO_ROOT = $PWD.Path
    $null = New-Item -ItemType Directory -Path $prefix
    $count = 0
    foreach ($name in $cases.Keys) {
        $message = if ($name -ceq 'lint') { 'LINT_FAIL: native lint refuses override' }
            else { "ouro-$($name): native $name refuses hosted override" }
        foreach ($key in $cases[$name].settings) {
            if (Test-Path "Env:$key") { throw "Unexpected inherited override $key" }
            Set-Item "Env:$key" 'worker'
            try {
                & $streams -Program "_build/bin/ouro-$name.exe" -Words $cases[$name].words -Log "$prefix/$name-$key" `
                    -ExitCode 1 -StderrText "$($message): $key`n"
                $count++
            } finally { Remove-Item "Env:$key" }
        }
    }
    if ($count -ne 15) { throw 'Incomplete direct override coverage' }
    & $streams -Program '_build/bin/ouro-fmt.exe' -Log "$prefix/plan" -ExitCode 2 `
        -Words @('--selftest-plan',"--out=$prefix/plan-output") `
        -StderrText "fmt: invalid arguments`nusage: ouro-fmt [--check | --write] PATH...`n"
    if (Test-Path -LiteralPath "$prefix/plan-output") { throw 'Unexpected formatter launcher output' }

    # Use renamed copies with real, extensionless PE files beside them. A
    # failed worker lookup must report the missing .exe before publication.
    $folder = (New-Item -ItemType Directory -Path '_build/direct workers 雪').FullName
    function Copy-DirectImage([string] $Name, [string] $Target) {
        $source = "_build/bin/ouro-$Name.exe"
        $copy = Join-Path $folder $Target
        [IO.File]::Copy($source, $copy, $false)
        Lock-ClientFile $locks $copy
        if ((Get-FileHash $copy).Hash -cne (Get-FileHash $source).Hash) { throw "Wrong copied image $copy" }
    }
    foreach ($name in 'test','lint','clippy-grade-firewall','fmt') { Copy-DirectImage $name "$name.exe" }
    foreach ($name in 'lint-style','clippy-grade-firewall','clippy-structural','fix-check') {
        Copy-DirectImage 'pkg' "ouro-$name"
    }
    # Missing compiler infrastructure cannot satisfy an expected rejection.
    Copy-DirectImage 'pkg' 'coil'
    $manifest = "$prefix/checker.tsv"
    [IO.File]::WriteAllText($manifest, "DIRECT.reject`t$sample`tcheck`tfail`t0`t`n")
    Lock-ClientFile $locks $manifest
    $missing = Join-Path $folder 'coil.exe'
    & $streams -Program "$folder/test.exe" -Log "$prefix/coil" -ExitCode 1 `
        -Words @('--manifest',$manifest,'--root','.','--prefix','DIRECT.','--out',"$prefix/missing-checker") `
        -StderrText ("MANIFEST_SUITE_FAIL DIRECT.reject TEST_PROCESS_ERROR $($missing): captured process OS error=2`n" +
            "MANIFEST_SUITE: FAIL rows=1 failures=1`n")

    $workers = @{ style = 'ouro-lint-style.exe'; semantic = 'ouro-clippy-grade-firewall.exe' }
    foreach ($family in 'style','semantic') {
        $missing = Join-Path $folder $workers[$family]
        & $streams -Program "$folder/lint.exe" -Words @('--family',$family,$sample) -Log "$prefix/$family" `
            -ExitCode 1 -StderrText "LINT_FAIL: $family companion unavailable: path not found: $missing`n"
    }
    $missing = Join-Path $folder 'ouro-clippy-structural.exe'
    $errorText = 'CLIPPY_GRADE_FIREWALL: FAIL missing or unsafe quality input: structural companion unavailable: '
    & $streams -Program "$folder/clippy-grade-firewall.exe" -Words @('--scope',$sample) -Log "$prefix/structural" `
        -ExitCode 1 -StderrText "$($errorText)path not found: $missing`n"
    $dirty = "$prefix/edit.ouro"
    [IO.File]::WriteAllText($dirty, "def value : Nat :=0;`n")
    $before = (Get-FileHash $dirty).Hash
    $missing = Join-Path $folder 'ouro-fix-check.exe'
    & $streams -Program "$folder/fmt.exe" -Words @('--write',$dirty) -Log "$prefix/fix-check" -ExitCode 1 `
        -StderrText "$($dirty): filesystem fix refused: compiler worker unavailable: path not found: $missing failed: $dirty`n"
    if ((Get-FileHash $dirty).Hash -cne $before) { throw 'Formatter wrote without its compiler worker' }

    & $streams -Program "$folder/lint.exe" -Words $cases.lint.words -Log "$prefix/list" `
        -ExitCode 0 -StdoutText "std/io.ouro`n" -StderrText ''
    & $streams -Program '_build/bin/ouro-pkg.exe' -Words $cases.pkg.words -Log "$prefix/help" `
        -ExitCode 0 -StderrText '' -StdoutText ('usage: ouro-pkg [--help] (init [--name N] [--registry D] | ' +
            "add NAME [--range R] | install [--sha256] | lock [--sha256] | remove NAME | update [--sha256] | list | verify [--sha256])`n")
    Write-Output 'NATIVE_DIRECT_OK overrides=15 plan=1 workers=5 controls=2'
} finally {
    $env:PATH, $env:OURO_ROOT = $oldPath, $oldRoot
    foreach ($lock in $locks) { $lock.Dispose() }
}
