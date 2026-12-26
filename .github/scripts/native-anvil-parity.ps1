# The direct and eval portions of compiler_parity. Neither the independent
# hosted wrapper nor a staged compiler is inferred from these observations.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$client = '_build/bin/ouro-suite-anvil-positive.exe'
$checker = '_build/bin/ouro-anvil-check.exe'
$launcher = '_build/bin/coil.exe'
$images = @($client, $checker, $launcher, '_build/bin/ouro-eval.exe')
$seeds = 'quality/smith/seeds.json'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$pinned = @{}
$root = $PWD.Path.Replace('\','/')
$out = "$root/_build/anvil_parity"
$log = '_build/results/anvil-parity'
$backend = "EVAL_BACKEND: lexer=ouro parser=ouro elab=ouro normalize=kernel runtime=native`n"
$switchFile = "$out/switch.ouro"
$firstSource = "$out/cases/expression/main.ouro"
$initial = "inductive Switch : Type := | Off : Switch | On : Switch -> Switch;`ndef off : Switch := Off;`n"
$homonym = "inductive Nat : Type := | Off : Nat | On : Nat;`n"
$search = 'tests/string_search_cases.ouro'

function Lock-ParityInput([string] $File) {
    Lock-ClientFile $locks $File
    $pinned[$File] = (Get-FileHash -LiteralPath $File).Hash
}

function Confirm-ParityInputs {
    foreach ($path in $pinned.Keys) {
        if ((Get-FileHash -LiteralPath $path).Hash -cne $pinned[$path]) { throw "Changed parity input $path" }
    }
}

function Invoke-ParityPhase([string] $Phase) {
    & $client --parity $Phase 1> "$log-$Phase.log" 2> "$log-$Phase.err"
    if ($LASTEXITCODE -ne 0) { throw "Parity $Phase failed with code $LASTEXITCODE" }
    Confirm-Bytes "$log-$Phase.log" "ANVIL_PARITY_OK $Phase`n"
    Confirm-Bytes "$log-$Phase.err" ''
    Confirm-ParityInputs
}

function Get-ParityObservation([string] $Label, [string] $Dir, [string[]] $Words, [int] $Code,
    [ValidateSet(20000,60000)][int] $TimeoutMs) {
    $record = "$out/results/$Label"
    $count = if ($Label.StartsWith('parallel-', [StringComparison]::Ordinal)) { 4 } else { 3 }
    Confirm-Folder $record $count
    foreach ($file in 'observation.json','stdout.bin','stderr.bin') { Lock-ClientFile $locks "$record/$file" }
    return Confirm-ObservationWithin $record $Dir $Label $Words $Code $count $TimeoutMs
}

function Confirm-ParityCheck($Item) {
    $name = $Item.name
    $dir = "$out/cases/$name"
    $path = "$dir/main.ouro"
    $snapshot = "$dir/main.checked"
    $words = @("$root/$checker", 'check', $path, '999999')
    foreach ($dependency in $Item.dependencies) { $words += @('--unit', "$dir/$($dependency[0])") }
    if ($Item.dependencies.Count -or ($Item.Contains('units_needed') -and $Item.units_needed)) {
        $words += @('--unit', $path)
    }
    # The native checker always requests a fresh snapshot, even for
    # refusals. Any artifact on a rejected input is an error.
    $words += @('--emit-checked-program', $snapshot)
    $reject = $Item.Contains('diagnostics')
    $record = Get-ParityObservation "check-$name" $dir $words ([int]$reject) 20000
    if ($reject) {
        Confirm-Folder $dir (1 + $Item.dependencies.Count)
        $marker = [regex]::Escape($Item.diagnostics[0]) + '(?![A-Za-z0-9_-])'
        if ((Test-Path -LiteralPath $snapshot) -or ($record.stdout + $record.stderr) -cnotmatch $marker) {
            throw "Unexpected parity rejection $name"
        }
    } else {
        Confirm-Folder $dir (2 + $Item.dependencies.Count)
        Lock-ParityInput $snapshot
        $text = [IO.File]::ReadAllText($snapshot, [Text.UTF8Encoding]::new($false,$true)).Replace("`r`n","`n").Replace("`r","`n")
        if (!$record.stdout.Contains('CHECK_OK') -or $text -cnotmatch '\Aouro\.checked-program\.v1\n(?>(?:(?:0|[1-9][0-9]*) )+)\n\z') {
            throw "Incomplete checked program $name"
        }
    }
}

function Confirm-ParityEval([string] $Label, [string] $Dir, [string[]] $Words, [string] $Output,
    [int] $Code = 0, [string] $Errors = $backend) {
    $row = Get-ParityObservation $Label $Dir (@("$root/$launcher",'eval') + $Words) $Code 60000
    if (![string]::Equals($row.stdout, $Output, [StringComparison]::Ordinal)) { throw "Wrong eval stdout $Label" }
    if ($Label -ceq 'missing-symbol') {
        if (!$row.stderr.StartsWith('EVAL_FAIL ', [StringComparison]::Ordinal) -or
            $row.stderr -cnotmatch 'CErr code=2(?![A-Za-z0-9_-])' -or
            !$row.stderr.EndsWith($backend, [StringComparison]::Ordinal)) { throw 'Wrong unknown symbol rejection' }
    } elseif (![string]::Equals($row.stderr, $Errors, [StringComparison]::Ordinal)) {
        throw "Wrong eval stderr $Label"
    }
    if ($Label.StartsWith('parallel-', [StringComparison]::Ordinal)) {
        $path = "$out/results/$Label/interval.json"
        Lock-ClientFile $locks $path
        $interval = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
        if ($interval.start_ms -isnot [long] -or $interval.stop_ms -isnot [long] -or
            $interval.start_ms -lt 0 -or $interval.stop_ms -le $interval.start_ms -or
            $interval.stop_ms - $interval.start_ms -ne $row.elapsed_ms) { throw "Wrong eval interval $Label" }
        return $interval
    }
}

function Confirm-ParityModes($Item, [bool] $Parallel) {
    $dir = "$out/cases/$($Item.name)"
    $path = "$dir/main.ouro"
    $name = $Item.name
    if ($Parallel) { $name = 'parallel'; $dir = $out }
    foreach ($mode in 'print','expr') {
        $value = $Item.expected
        $words = if ($mode -ceq 'print') { @($path,'--print','result') } else {
            $value++
            @($path,'--eval',"$($Item.successor) result")
        }
        $words += @('--type', $Item.type_name, '--fuel', '999999')
        $expected = if ($value -eq 0) { "Z : Nat`n" } else {
            'S ' + ('(S ' * ($value - 1)) + 'Z' + (')' * ($value - 1)) + " : Nat`n"
        }
        Confirm-ParityEval "$name-$mode" $dir $words $expected
    }
}

# Start both native supervisors before waiting for either. The intervals
# below measure their child captures on the same monotonic Windows clock.
function Invoke-ParityPair {
    $running = [Collections.Generic.List[object]]::new()
    try {
        foreach ($mode in 'print','expr') {
            $settings = [Diagnostics.ProcessStartInfo]::new()
            $settings.FileName = (Get-Item -LiteralPath $client).FullName
            $settings.WorkingDirectory = $PWD.Path
            $settings.UseShellExecute = $false
            $settings.RedirectStandardOutput = $true
            $settings.RedirectStandardError = $true
            $settings.ArgumentList.Add('--parity')
            $settings.ArgumentList.Add($mode)
            $child = [Diagnostics.Process]::Start($settings)
            $stdout = [IO.MemoryStream]::new()
            $stderr = [IO.MemoryStream]::new()
            $running.Add(@{ mode = $mode; child = $child; stdout = $stdout; stderr = $stderr
                output = $child.StandardOutput.BaseStream.CopyToAsync($stdout)
                errors = $child.StandardError.BaseStream.CopyToAsync($stderr) })
        }
        foreach ($job in $running) {
            $job.child.WaitForExit()
            [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($job.output, $job.errors))
            $mode = $job.mode
            [IO.File]::WriteAllBytes("$log-$mode.log", $job.stdout.ToArray())
            [IO.File]::WriteAllBytes("$log-$mode.err", $job.stderr.ToArray())
            if ($job.child.ExitCode -ne 0) { throw "Failed parallel eval $mode" }
            Confirm-Bytes "$log-$mode.log" "ANVIL_PARITY_OK $mode`n"
            Confirm-Bytes "$log-$mode.err" ''
        }
    } finally {
        foreach ($job in $running) {
            if (!$job.child.HasExited) { $job.child.Kill($true) }
            $job.stdout.Dispose()
            $job.stderr.Dispose()
            $job.child.Dispose()
        }
    }
}

$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT
try {
    Confirm-ClientInputs $locks $images $seeds
    foreach ($file in $seeds, 'quality/smith/strategies.json', 'quality/smith/diagnostic_contract.json',
        $search, 'std/types.ouro','std/prelude.ouro','std/data.ouro','std/natx.ouro','std/listx.ouro','std/string_prims.ouro') {
        Lock-ParityInput $file
    }
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil parity directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    Invoke-ParityPhase inputs
    Confirm-Folder $out 4
    Confirm-Folder "$out/results" 0
    Confirm-Folder "$out/cases" 19
    $inventory = "$out/inputs.json"
    Lock-ParityInput $inventory
    if ($pinned[$inventory] -cne 'A90E50E327994A7E4C7E33E93DB70FC9562E81B6B6CC574F829AB92DAB7A5578') {
        throw 'Parity inventory differs from the seed-one recipe'
    }
    $data = Get-Content -LiteralPath $inventory -Raw | ConvertFrom-Json -AsHashtable
    foreach ($item in $data.cases) {
        $dir = "$out/cases/$($item.name)"
        Confirm-Folder $dir (1 + $item.dependencies.Count)
        Lock-ParityInput "$dir/main.ouro"
        Confirm-Bytes "$dir/main.ouro" $item.source
        foreach ($dep in $item.dependencies) {
            Lock-ParityInput "$dir/$($dep[0])"
            Confirm-Bytes "$dir/$($dep[0])" $dep[1]
        }
    }
    $switchLocks = [Collections.Generic.List[IO.FileStream]]::new()
    try {
        Lock-ClientFile $switchLocks $switchFile
        Confirm-Bytes $switchFile $initial
        Invoke-ParityPhase direct
        foreach ($item in $data.cases) { Confirm-ParityCheck $item }
        Invoke-ParityPhase eval
        foreach ($item in $data.cases) {
            if ($item.Contains('expected')) { Confirm-ParityModes $item $false }
        }
        Confirm-ParityEval 'ctor-print' $out @($switchFile,'--type','Switch','--print','off') "{t:0,a:[]}`n"
        Confirm-ParityEval 'ctor-expr' $out @($switchFile,'--type','Switch','--eval','On off') "{t:1,a:[{t:0,a:[]}]}`n"
        Confirm-Bytes $switchFile $initial
    } finally { foreach ($stream in $switchLocks) { $stream.Dispose() } }
    Invoke-ParityPhase replace
    Lock-ParityInput $switchFile
    Confirm-Bytes $switchFile $homonym
    Invoke-ParityPhase extras
    Confirm-ParityEval 'homonym' $out @($switchFile,'--eval','Off') "{t:0,a:[]}`n"
    $issue = "EVAL_FAIL: require exactly one of --eval / --print`n"
    Confirm-ParityEval 'missing-mode' $out @($firstSource) '' 2 $issue
    Confirm-ParityEval 'both-modes' $out @($firstSource,'--print','result','--eval','result') '' 2 $issue
    Confirm-ParityEval 'missing-file' $out @("$out/missing.ouro",'--print','result') '' 2 "EVAL_FAIL: missing $out/missing.ouro`n"
    Confirm-ParityEval 'missing-symbol' $out @($firstSource,'--eval','missing_symbol','--fuel','999999') '' 1
    Confirm-ParityEval 'byte-search' $out @("$root/$search",'--eval','if string_search_runtime_cases then 1 else 0',
        '--type','Nat','--fuel','999999') "S Z : Nat`n"
    Invoke-ParityPair
    $pair = @(Confirm-ParityModes $data.cases[0] $true)
    if ($pair.Count -ne 2 -or $pair[0].stop_ms -le $pair[1].start_ms -or $pair[1].stop_ms -le $pair[0].start_ms) {
        throw 'Parallel eval captures did not overlap'
    }
    Confirm-Folder $out 4
    Confirm-Folder "$out/cases" 19
    Confirm-Folder "$out/results" 61
    Confirm-ParityInputs
    Confirm-ClientInputs $locks $images $seeds
    'ANVIL_PARITY: PASS scope=direct,eval checks=19 evaluations=42'
} finally {
    $env:PATH, $env:OURO_ROOT = $oldPath, $oldRoot
    foreach ($stream in $locks) { $stream.Dispose() }
}
