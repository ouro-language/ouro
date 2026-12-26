# Observe the PR seed-1 --module driver. The two C stream digests come
# from the separate hosted compiler, with no C compilation or execution.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$worker = '_build/bin/ouro-anvil-module.exe'
$programs = @($client, $worker)
$out = '_build/anvil_module_suffixes'
$log = '_build/results/anvil-module-suffixes'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT
$oldJobs, $oldFrontend = $env:OURO_JOBS, $env:OURO_FRONTEND_JOBS

try {
    Confirm-ClientInputs $locks $programs 'quality/smith/seeds.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil suffix directory' }
    $workerPath = (Get-Item -LiteralPath $worker).FullName
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    $env:OURO_JOBS = $env:OURO_FRONTEND_JOBS = '1'
    & $client --module-suffixes 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil suffixes failed with code $LASTEXITCODE" }
    Confirm-Bytes "$log.log" "ANVIL_MODULE_SUFFIXES: PASS processes=10`n"
    Confirm-Bytes "$log.err" ''
    Confirm-Folder $out 12
    Confirm-Folder "$out/case" 1
    $caseDir = (Get-Item -LiteralPath "$out/case").FullName
    $source = "$caseDir/module.ouro"
    Lock-ClientFile $locks $source
    Confirm-Bytes $source "inductive Nat : Type := | Z : Nat | S : Nat -> Nat;`ndef result : Nat := Z;`n"
    Lock-ClientFile $locks "$out/inputs.json"
    $inputs = 'D0870D5674DFF48DECC7310D57BA9459032243CD6080EDA5A53E03A2E6C99FAD'
    if ((Get-FileHash -LiteralPath "$out/inputs.json").Hash -cne $inputs) { throw 'Anvil suffix inputs differ' }
    $suffixes = @('', '_valid1', '_', 'bad', '_bad suffix', '_bad/*x*/', '_bad#x', '_bad"x', '_bad;x', "_bad`nx")
    $hashes = @('38D3CF27E582FCCCC6CAE84D4CC8FF42D67ACBA4993BD5B73BCB64E5F0C0A624',
                '357683D9FCD64E7F701123124AB6D47584B24CFC0E50A93E4B51E61AAC4DC41C')
    for ($i = 0; $i -lt $suffixes.Count; $i++) {
        $name = "suffix-$($i + 1)"
        $dir = "$out/$name"
        Confirm-Folder $dir 4
        foreach ($file in 'observation.json','stdout.bin','stderr.bin','jobs.txt') {
            Lock-ClientFile $locks "$dir/$file"
        }
        Confirm-Bytes "$dir/jobs.txt" "1`n1`n"
        $words = @($workerPath, $source, '999999', '--module', $suffixes[$i])
        $code = if ($i -lt 2) { 0 } else { 2 }
        $row = Confirm-Observation $dir $caseDir $name $words $code 4
        if (![string]::Equals($row.argv[4], $suffixes[$i], [StringComparison]::Ordinal)) {
            throw "Wrong suffix in $name"
        }
        if ($code -eq 0) {
            if ((Get-FileHash -LiteralPath "$dir/stdout.bin").Hash -cne $hashes[$i]) { throw "C output differs in $name" }
            Confirm-Bytes "$dir/stderr.bin" ("ouro1: compiled ok`nouro1: walking cores`n" +
                "ouro1: walked cores n=1`nouro1: emit cores=1 names=4`n")
        } else {
            Confirm-Bytes "$dir/stdout.bin" ''
            Confirm-Bytes "$dir/stderr.bin" "ouro1: --module must be empty or match _[A-Za-z0-9_]+`n"
        }
    }
    Confirm-ClientInputs $locks $programs 'quality/smith/seeds.json'
    Write-Host 'Verified two module C streams and eight suffix errors'
} finally {
    $env:PATH = $oldPath
    $env:OURO_ROOT = $oldRoot
    $env:OURO_JOBS = $oldJobs
    $env:OURO_FRONTEND_JOBS = $oldFrontend
    foreach ($handle in $locks) { $handle.Dispose() }
}
