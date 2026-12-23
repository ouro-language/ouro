# Run the seed-one user_test_runner recipe with the original working
# directories, output overrides and per-command timeouts.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
. ./.github/scripts/native-anvil-user-images.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$coil = '_build/bin/coil.exe'
$test = '_build/bin/ouro-test.exe'
$images = @($client, $coil, $test, '_build/bin/ouro-native-build.exe')
$out = '_build/anvil_user_runner'
$log = '_build/results/anvil-user'
$root = $PWD.Path.Replace('\','/')
$dir = "$root/$out/run/surface/recipes/6/cases/surface-1-user_test_runner"
$literal = 'literal [case] 雪.ouro'
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Invoke-UserStage([string] $Part, [int] $Processes, [int] $Entries) {
    if ($Part -in 'runner','golden') { $env:OURO_TEST_OUT = "$dir/runner-bin" }
    else { Remove-Item -LiteralPath Env:OURO_TEST_OUT -ErrorAction SilentlyContinue }
    & $client --user-runner $Part 1> "$log-$Part.log" 2> "$log-$Part.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil user $Part failed with code $LASTEXITCODE" }
    Confirm-Bytes "$log-$Part.log" "ANVIL_USER: PASS phase=$Part processes=$Processes`n"
    Confirm-Bytes "$log-$Part.err" ''
    Confirm-Folder $out $Entries
    Lock-ClientFile $locks "$out/$Part.ok"
    Confirm-Bytes "$out/$Part.ok" "ok`n"
}

function Confirm-UserStep($Name, $Cwd, [string[]] $Words, [int] $Code, [int] $TimeoutMs) {
    $record = "$out/test-$Name"
    Confirm-Folder $record 3
    foreach ($file in 'observation.json','stdout.bin','stderr.bin') { Lock-ClientFile $locks "$record/$file" }
    $row = Confirm-ObservationWithin $record $Cwd "test-$Name" $Words $Code 3 $TimeoutMs
    if ($row.stderr.Contains('TEST_PROCESS_ERROR ')) { throw "Nested process error in $Name" }
    $row.stdout = $row.stdout.Replace("`r`n","`n")
    $row.stderr = $row.stderr.Replace("`r`n","`n")
    return $row
}

$oldPath, $oldRoot, $oldOut = $env:PATH, $env:OURO_ROOT, $env:OURO_TEST_OUT
try {
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil user directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    $launcher = (Get-Item -LiteralPath $coil).FullName
    $runner = (Get-Item -LiteralPath $test).FullName
    $success = "$dir/success_test.ouro"
    $failure = "$dir/failure_test.ouro"

    Invoke-UserStage programs 4 7
    $path = $out
    foreach ($name in 'run','surface','recipes','6','cases') {
        $path = "$path/$name"
        Confirm-Folder $path 1
    }
    Confirm-Folder $dir 5
    $manifest = "$out/inputs.json"
    Lock-ClientFile $locks $manifest
    if ((Get-FileHash $manifest).Hash -cne '0FEDC93EE72865EA226C2FE9B62E2FFC2597EE633B06ED4D11BAC9C1B890C81F') {
        throw 'User test inputs differ from the seed-one recipe'
    }
    $inputs = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -AsHashtable
    $passing = $inputs.files['success_test.golden']
    Confirm-Bytes "$dir/success_test.golden" $passing
    foreach ($name in 'success','failure') {
        $source = "$dir/$($name)_test.ouro"
        $image = "$dir/$name.exe"
        Lock-ClientFile $locks $source
        Lock-ClientFile $locks $image
        Confirm-Bytes $source $inputs.files["$($name)_test.ouro"]
        $null = Confirm-UserStep "program-build-$name" $root @($launcher,'build',$source,'--out',$image) 0 120000
        $code = [int]($name -eq 'failure')
        $row = Confirm-UserStep "program-run-$name" $dir @($image) $code 20000
        $expected = if ($code) { $passing + "FAIL broken intentional`n" } else { $passing }
        if (!$row.stdout.Equals($expected)) { throw "Wrong test output from $name" }
    }

    Invoke-UserStage runner 2 10
    Confirm-Folder $dir 6
    Confirm-Folder "$dir/runner-bin" 2
    Confirm-Bytes "$dir/success_test.golden" $passing
    $pass = Confirm-UserStep runner-pass $dir @($runner,$success) 0 180000
    $fail = Confirm-UserStep runner-fail $dir @($runner,$success,$failure) 1 180000
    if (!($pass.stdout + $pass.stderr).Contains('test: ok') -or
        !($fail.stdout + $fail.stderr).Contains('test: failed')) { throw 'Wrong test runner summaries' }

    Invoke-UserStage discovery 3 14
    Confirm-Folder $dir 9
    Confirm-Folder "$dir/empty" 0
    Confirm-Folder "$dir/_build" 1
    Confirm-Folder "$dir/_build/ouro_test" 2
    Lock-ClientFile $locks "$dir/$literal"
    Confirm-Bytes "$dir/$literal" $inputs.files[$literal]
    Confirm-Bytes "$dir/success_test.golden" $passing
    $all = Confirm-UserStep runner-discovery $dir @($launcher,'test') 1 180000
    $empty = Confirm-UserStep runner-empty $dir @($launcher,'test','empty') 1 180000
    $single = Confirm-UserStep runner-literal $dir @($launcher,'test',$literal) 0 180000
    if (!$all.stdout.Equals("ok run ./success_test.ouro`n") -or
        !$all.stderr.Equals("FAIL run ./failure_test.ouro`ntest: failed`n") -or
        $empty.stdout -or !$empty.stderr.Equals("test: no tests found`n") -or
        !$single.stdout.Equals("ok check $literal`ntest: ok`n") -or $single.stderr) {
        throw 'Anvil user discovery output changed'
    }

    Invoke-UserStage golden 1 16
    Confirm-Folder $dir 10
    foreach ($name in $inputs.golden.Keys) {
        Lock-ClientFile $locks "$dir/$name"
        Confirm-Bytes "$dir/$name" $inputs.golden[$name]
    }
    $last = Confirm-UserStep runner-golden $dir @($runner,$success,$literal) 1 120000
    $lines = $last.stderr -split '\r|\n'
    if (!$last.stderr.Contains('FAIL golden') -or
        ("FAIL build $literal" -cnotin $lines -and "FAIL run $literal" -cnotin $lines)) {
        throw 'Missing user test golden or entry-point failure'
    }
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    # Record the checked empty directory before artifact transport and
    # bind the final two standalone and four runner images to this run.
    $receipt = Get-AnvilUserReceipt $out $true
    [IO.File]::WriteAllText("$out/images.json", $receipt)
    Lock-ClientFile $locks "$out/images.json"
    Confirm-Bytes "$out/images.json" $receipt
    Confirm-Folder $out 17
    Write-Host 'Verified four Anvil user test phases and ten process observations'
} finally {
    $env:PATH = $oldPath
    $env:OURO_ROOT = $oldRoot
    $env:OURO_TEST_OUT = $oldOut
    foreach ($handle in $locks) { $handle.Dispose() }
}
