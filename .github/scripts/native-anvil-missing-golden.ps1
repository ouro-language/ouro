# A failed golden read must stop the self-test before it can report success.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$out = '_build/anvil_missing_golden'
$log = '_build/results/anvil-missing-golden'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$cases = [ordered]@{
    fmt = @('clean.in','clean.golden','--selftest-worker=clean')
    fix = @('read_failure.in','read_failure.golden','--selftest')
    doc = @('sample.ouro','sample.golden','--selftest')
}
try {
    $images = @($client) + @($cases.Keys | ForEach-Object { "_build/bin/ouro-$_.exe" })
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused missing golden directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    & $client --missing-golden 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil self-tests failed with code $LASTEXITCODE" }
    Confirm-Bytes "$log.log" "ANVIL_MISSING_GOLDEN: PASS cases=1 processes=3`n"
    Confirm-Bytes "$log.err" ''
    Confirm-Folder $out 2
    Confirm-Bytes "$out/inputs.json" ('{"recipe":"selftest_missing_golden","seed":1}' + "`n")
    $base = "$out/surface-1-selftest_missing_golden"
    Confirm-Folder $base 3
    foreach ($tool in $cases.Keys) {
        $file, $golden, $mode = $cases[$tool]
        $dir = "$base/$tool"
        $cwd = (Get-Item -LiteralPath $dir).FullName
        $exe = (Get-Item -LiteralPath "_build/bin/ouro-$tool.exe").FullName
        $words = @($exe, $mode, '--out=result', '--fixtures=fixtures')
        $info = Confirm-Observation $dir $cwd "selftest-missing-golden-$tool" $words 1 5
        Confirm-Folder "$dir/fixtures" 1
        Confirm-Bytes "$dir/fixtures/$file" "def value : Type := Type;`n"
        if (!(Test-Path -LiteralPath "$dir/result" -PathType Container)) { throw "Missing $tool results" }
        $text = $info.stdout + $info.stderr
        if (!$text.Contains($golden) -or !$text.Contains('path not found:') -or
            !$text.Contains($tool.ToUpperInvariant() + '_SUITE: FAIL') -or $text.Contains('SUITE: PASS')) {
            throw "Wrong missing golden diagnostic for $tool"
        }
    }
    Write-Host 'Verified three missing golden diagnostics'
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
