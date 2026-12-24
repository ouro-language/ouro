# Verify the native PR module-cache protocol against the original artifact bytes.
# Only the reference script's length and digest enter the v1 tool identity.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
. ./.github/scripts/native-anvil-cache-receipts.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$worker = '_build/bin/ouro-anvil-cache.exe'
$checker = '_build/bin/ouro-anvil-check.exe'
$programs = @($client, $worker, $checker)
$scriptFile = 'scripts/selfhost_module_cache.py'
$out = '_build/anvil_module_cache'
$log = '_build/results/anvil-module-cache'
$bank = "$out/mc-1/selfhost-modules"
$caseRoot = "$out/case"
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$editable = [Collections.Generic.List[IO.FileStream]]::new()

function Invoke-CachePhase([string] $Label, [int] $Jobs, [int] $Count) {
    $env:OURO_JOBS = $env:OURO_FRONTEND_JOBS = [string]$Jobs
    & $client --module-cache $Label 1> "$log-$Label.log" 2> "$log-$Label.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil cache $Label failed with code $LASTEXITCODE" }
    Confirm-Bytes "$log-$Label.log" "ANVIL_MODULE_CACHE: PASS phase=$Label processes=$Count`n"
    Confirm-Bytes "$log-$Label.err" ''
}

function Confirm-CacheRecord([string] $Name, [string[]] $Words, [int] $Jobs, [bool] $Check) {
    $dir = "$out/$Name"
    Confirm-Folder $dir (4 + [int]$Check)
    foreach ($file in 'observation.json','stdout.bin','stderr.bin','jobs.txt') {
        Lock-ClientFile $locks "$dir/$file"
    }
    Confirm-Bytes "$dir/jobs.txt" "$Jobs`n$Jobs`n"
    return Confirm-Observation $dir $caseDir $Name $Words 0 (4 + [int]$Check)
}

function Confirm-CacheCheck([string] $Name) {
    $entry = "$caseDir/root.ouro"
    $words = @($checkerPath, 'check', $entry, '999999', '--unit', "$caseDir/leaf.ouro",
        '--unit', $entry, '--emit-checked-program', "$caseDir/root.checked")
    $row = Confirm-CacheRecord $Name $words 4 $true
    if (!$row.stdout.Contains('CHECK_OK')) { throw "Missing CHECK_OK from $Name" }
    $file = "$out/$Name/program.checked"
    Lock-ClientFile $locks $file
    $raw = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($file))
    $text = $raw.Replace("`r`n","`n").Replace("`r","`n")
    $grammar = '\Aouro\.checked-program\.v1\n(?:(?:0|[1-9][0-9]*) )+\n\z'
    if (![regex]::IsMatch($text, $grammar, [Text.RegularExpressions.RegexOptions]::NonBacktracking)) {
        throw "Invalid checked program for $Name"
    }
    return $text
}

function Confirm-CachePhase([string] $Label, [int] $Jobs, [int] $Index, [int] $DirectHits, [int] $ClosureHits) {
    $changed = $Label -eq 'changed'
    $expectedRoot = if ($changed) { 9 } else { 4 + $Index }
    Confirm-Folder $out $expectedRoot
    Confirm-Folder $caseRoot (6 + $Index)
    foreach ($work in 'cold','warm','disabled') { Confirm-Folder "$caseRoot/$work" 0 }
    Confirm-Folder "$out/mc-1" 1
    Confirm-Folder $bank 2
    Confirm-Folder "$bank/direct" (2 + [int]$changed)
    Confirm-Folder "$bank/closure" (2 + 2 * [int]$changed)
    $workspace = if ($changed) { 'warm' } else { $Label }
    $report = "$caseDir/$Label.json"
    $words = @($workerPath, '--root', "$caseDir/root.ouro", '--work', "$caseDir/$workspace",
        '--cache-root', $cachePath, '--report', $report)
    if (!$changed) {
        $words += if ($Label -eq 'disabled') { '--no-cache' } else { '--cache' }
    }
    $row = Confirm-CacheRecord $Label $words $Jobs $false
    if (!$row.stdout.Equals("ANVIL_CACHE_OK $Label`n") -or $row.stderr.Length) { throw "Bad worker output $Label" }
    $leaf = if ($changed) { $manifest.changed } else { $manifest.files[0][1] }
    Confirm-Bytes "$caseRoot/leaf.ouro" $leaf
    Confirm-Bytes "$caseRoot/root.ouro" $manifest.files[1][1]
    Confirm-CacheDocument $Label $leaf $report $DirectHits $ClosureHits
}

$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT
$oldJobs, $oldFrontend = $env:OURO_JOBS, $env:OURO_FRONTEND_JOBS
$oldFuel, $oldCache = $env:OURO1_CHECK_FUEL, $env:OURO_CACHE
try {
    Confirm-ClientInputs $locks $programs 'quality/smith/seeds.json'
    Lock-ClientFile $locks $scriptFile
    $toolKey = Get-ToolKey
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil cache directory' }
    $workerPath = (Get-Item -LiteralPath $worker).FullName
    $checkerPath = (Get-Item -LiteralPath $checker).FullName
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    $env:OURO1_CHECK_FUEL = $env:OURO_CACHE = $null

    Invoke-CachePhase cold 1 1
    Confirm-Folder $out 4
    Confirm-Folder $caseRoot 6
    $caseDir = (Get-Item -LiteralPath $caseRoot).FullName.Replace('\','/')
    $cachePath = (Get-Item -LiteralPath "$out/mc-1").FullName.Replace('\','/')
    $plan = "$out/inputs.json"
    Lock-ClientFile $locks $plan
    # Compact seed-one UTF-8 recipe from scripts/ourosmith/surface/tools.py.
    if ((Get-FileHash -LiteralPath $plan).Hash -cne 'A081598474734EC69E1AFDA22D99BB6D7B2187219C5B652C49BA241B2E253E90') {
        throw 'Cache inputs differ from the seed-one recipe'
    }
    $manifest = Get-Content -LiteralPath $plan -Raw | ConvertFrom-Json -AsHashtable
    Lock-ClientFile $locks "$caseRoot/root.ouro"
    Lock-ClientFile $editable "$caseRoot/leaf.ouro"
    Confirm-CachePhase cold 1 0 0 0
    Invoke-CachePhase warm 4 1
    Confirm-CachePhase warm 4 1 2 2
    Invoke-CachePhase disabled 1 1
    Confirm-CachePhase disabled 1 2 0 0

    # Release only the leaf for the one deliberate edit.
    foreach ($handle in $editable) { $handle.Dispose() }
    $editable.Clear()
    Invoke-CachePhase changed 4 3
    Lock-ClientFile $locks "$caseRoot/leaf.ouro"
    Confirm-CachePhase changed 4 3 1 0
    $first = Confirm-CacheCheck before
    $second = Confirm-CacheCheck after
    if ($first.Equals($second)) { throw 'Anvil cache edit left the checked artifact unchanged' }
    if ($toolKey -cne (Get-ToolKey)) { throw 'Module cache tool bytes changed' }
    Confirm-ClientInputs $locks $programs 'quality/smith/seeds.json'
    Write-Host 'Verified four Anvil cache reports, seven artifacts and two complete checked programs'
} finally {
    $env:PATH = $oldPath
    $env:OURO_ROOT = $oldRoot
    $env:OURO_JOBS = $oldJobs
    $env:OURO_FRONTEND_JOBS = $oldFrontend
    $env:OURO1_CHECK_FUEL = $oldFuel
    $env:OURO_CACHE = $oldCache
    foreach ($handle in $editable) { $handle.Dispose() }
    foreach ($handle in $locks) { $handle.Dispose() }
}
