# Replay the original per-case contract against the native observations.
# Each formatter call and each single-fixture selftest has a 20s deadline.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$formatter = '_build/bin/ouro-fmt.exe'
$fixer = '_build/bin/ouro-fix.exe'
$images = @($client, $formatter, $fixer)
$out = '_build/anvil_text'
$log = '_build/results/anvil-text'
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Confirm-TextStep([string] $Name, [string] $Cwd, [string[]] $Words, [int] $Code) {
    $record = "$out/observations/$Name"
    Confirm-Folder $record 3
    foreach ($file in 'observation.json','stdout.bin','stderr.bin') { Lock-ClientFile $locks "$record/$file" }
    return Confirm-Observation $record $Cwd $Name $Words $Code
}

function Confirm-TextField([string] $Path, [AllowEmptyString()][string] $Text) {
    Lock-ClientFile $locks $Path
    Confirm-Bytes $Path $Text
}

function Confirm-TextFix($Row, [string] $Dir, [string] $Prop) {
    Confirm-Folder $Dir (4 + $Row.dependencies.Count)
    foreach ($pair in $Row.dependencies) { Confirm-TextField "$Dir/$($pair[0])" $pair[1] }
    $fixtures = $Dir.Replace('/','\')
    $words = @($fixPath, '--selftest', "--fixtures=$fixtures", "--out=$fixtures\results")
    $step = Confirm-TextStep $Prop $Dir $words 0
    if (!$step.stdout.Contains('FIX_OK input') -or !$step.stdout.Contains('FIX_SUITE: PASS rows=1')) {
        throw "Missing selftest verdict for $Prop"
    }
    Confirm-TextField "$Dir/input.ouro" $Row.source
    Confirm-TextField "$Dir/input.in" $Row.source
    Confirm-TextField "$Dir/input.golden" $Row.expected_source
    Confirm-Folder "$Dir/results" 10
    Confirm-TextField "$Dir/results/input.out" $Row.expected_source
    Confirm-TextField "$Dir/results/input.again" $Row.expected_source
    Lock-ClientFile $locks "$Dir/results/input.report"
}

function Confirm-TextFormat($Row, [string] $Dir, [string] $Prop) {
    Confirm-Folder $Dir 1
    $path = "$Dir/input.ouro"
    $dirty = [int](!$Row.source.Equals($Row.expected_source, [StringComparison]::Ordinal))
    $preview = Confirm-TextStep $Prop $Dir @($fmtPath, $path) 0
    $null = Confirm-TextStep "$Prop-check" $Dir @($fmtPath, '--check', $path) $dirty
    $repeat = Confirm-TextStep "$Prop-idempotent" $Dir @($fmtPath, $path) 0
    $null = Confirm-TextStep "$Prop-clean" $Dir @($fmtPath, '--check', $path) 0
    foreach ($step in $preview, $repeat) {
        if (!$step.stdout.Replace("`r`n", "`n").Equals($Row.expected_source, [StringComparison]::Ordinal)) {
            throw "Unexpected formatted bytes for $Prop"
        }
    }
    Confirm-TextField $path $Row.expected_source
}

$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT
try {
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil text directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    $fmtPath = (Get-Item -LiteralPath $formatter).FullName
    $fixPath = (Get-Item -LiteralPath $fixer).FullName
    & $client --text-tools 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil text_tools exited $LASTEXITCODE" }
    Confirm-Bytes "$log.log" "ANVIL_TEXT_TOOLS: PASS cases=51 processes=63`n"
    Confirm-Bytes "$log.err" ''
    Confirm-Folder $out 53
    Confirm-Folder "$out/observations" 63
    $manifest = "$out/inputs.json"
    Lock-ClientFile $locks $manifest
    # Compact UTF-8 array of run.input records from text_contracts.run_checks at seed 1.
    if ((Get-FileHash -LiteralPath $manifest).Hash -cne 'CC1CFE9853C32B7E3C62DFB27AA5CBA4B7EA757B09E5ED2D8FD269FDC711613B') {
        throw 'Anvil text_tools inputs differ from the seed-one recipe'
    }
    $cases = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
    foreach ($row in $cases) {
        $dir = (Get-Item -LiteralPath "$out/$($row.case)").FullName
        $prop = "text-$($row.case)"
        if ($row.tool -ceq 'fix') { Confirm-TextFix $row $dir $prop }
        elseif ($row.tool -ceq 'fmt') { Confirm-TextFormat $row $dir $prop }
        else { throw "Unexpected tool for $prop" }
    }
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    Write-Host 'Verified 16 Anvil formatter calls and 47 isolated fixer selftests'
} finally {
    $env:PATH = $oldPath
    $env:OURO_ROOT = $oldRoot
    foreach ($handle in $locks) { $handle.Dispose() }
}
