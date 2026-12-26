# Independent of the execution batch. Read-only checkout sources and fresh
# generated entries are held until every typed check has been inspected.
#requires -Version 7.4
param([Parameter(Mandatory)][ValidateSet('typed-library','typed-frontend')][string] $Suite)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
. ./.github/scripts/native-anvil-build.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
$program = '_build/bin/ouro-suite-anvil-typed.exe'
$coil = '_build/bin/coil.exe'
$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT

function Invoke-TypedGroup([string] $Group, [string[]] $Names) {
    $out = "_build/anvil_$Group"
    $logs = "_build/anvil_typed_$Group"
    $count = $Names.Count
    if ((Test-Path -LiteralPath $out) -or (Test-Path -LiteralPath $logs)) { throw "Stale typed group $Group" }
    $prefix = "_build/results/typed-$Group"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$prefix-prepare" -Words @('--prepare',$Group) `
        -ExitCode 0 -StderrText '' -StdoutText "ANVIL_TYPED_INPUTS $Group $count`n"
    Confirm-Folder $out 2
    Confirm-Folder "$out/src" $count
    Confirm-Source "$out/inputs.json" (Get-Digest "$out/inputs.json")
    $src = (Get-Item -LiteralPath "$out/src").FullName
    foreach ($name in $Names) {
        $file = "$out/src/$name.ouro"
        Confirm-Source $file (Get-Digest $file)
    }
    # The client bounds each compiler process to 900 seconds, one CPU
    # and 2 GiB. Never apply the short stream helper timeout to the batch.
    & $program --check $Group 1> "$prefix.log" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) {
        Get-Content -LiteralPath "$prefix.err" -Tail 10
        throw "Typed Anvil batch failed for $Group"
    }
    $lines = foreach ($name in $Names) { "ANVIL_TYPED_OK typed-$Group-$name" }
    Confirm-Bytes "$prefix.log" (($lines -join "`n") + "`nANVIL_TYPED_CHECKED $Group $count`n")
    Confirm-Bytes "$prefix.err" ''
    Confirm-Folder $out 2
    Confirm-Folder "$out/src" $count
    Confirm-Folder $logs $count
    $checker = (Get-Item -LiteralPath $coil).FullName
    foreach ($name in $Names) {
        $words = @($checker, 'check', "$src/$name.ouro", '999999')
        $row = Confirm-ObservationWithin "$logs/$name" $src "typed-$Group-$name" $words 0 3 900000
        if ($row.stdout -cne "CHECK_OK`n" -or $row.stderr.Length) { throw "Invalid typed check for $name" }
    }
}

try {
    Confirm-ClientInputs $locks @($program,$coil,'_build/bin/ouro-native-build.exe') 'quality/smith/seeds.json'
    Confirm-Folder 'quality/smith/regressions' 13
    foreach ($file in 'quality/smith/strategies.json','quality/smith/diagnostic_contract.json','Ouro.seal') {
        Lock-ClientFile $locks $file
    }
    foreach ($file in Get-ChildItem -LiteralPath 'quality/smith/regressions' -Force) {
        Lock-ClientFile $locks $file.FullName
    }
    foreach ($file in Get-ChildItem -LiteralPath 'compiler','runtime','std','tools' -Recurse -File -Filter '*.ouro' -Force) {
        $relative = [IO.Path]::GetRelativePath($PWD.Path, $file.FullName).Replace('\','/')
        Confirm-Source $relative (Get-Digest $relative)
    }
    $env:PATH = ''
    $env:OURO_ROOT = $PWD.Path
    ./.github/scripts/native-streams.ps1 -Program $program -Log '_build/results/typed-laws' -Words @('--self-test') `
        -ExitCode 0 -StderrText '' -StdoutText "ANVIL_TYPED_LAWS: PASS`n"
    if ($Suite -ceq 'typed-library') {
        Invoke-TypedGroup library @('strings','paths','data','crypto','protocols','tables','helpers','workflow','application')
    } elseif ($Suite -ceq 'typed-frontend') {
        Invoke-TypedGroup recipes @('extract_large_literal','json_array_trailing_comma')
        Invoke-TypedGroup frontend @('analyzer_ast','analyzer_lines','parser_contract')
    } else { throw 'Unexpected typed suite' }
    foreach ($file in $hashes.Keys) {
        if ((Get-Digest $file) -cne $hashes[$file]) { throw "Changed typed input $file" }
    }
} finally {
    $env:PATH, $env:OURO_ROOT = $oldPath, $oldRoot
    foreach ($stream in $locks) { $stream.Dispose() }
}
