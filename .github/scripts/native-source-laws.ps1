#requires -Version 7.4
# The Ouro supervisor owns the bounded jobs and the fixture checks. Bind
# the observations to the assembled images, source order and exact bytes.
param([Parameter(Mandatory)][ValidateSet('toolchain','release-stage','pure','machine',IgnoreCase=$false)][string]$Section)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
$repo = (Get-Item -LiteralPath .).FullName
$parent = '_build/results/source-laws'
$out = "$parent/$Section"
$other = "$out/unrelated cwd 雪"
$fixture = "$out/io inputs 雪"
$program = '_build/bin/ouro-suite-source-laws.exe'
$child = '_build/bin/ouro-suite-toolchain-child.exe'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$encoding = [Text.UTF8Encoding]::new($false,$true)
$lf = [char]10
$transport = $Section -ceq 'toolchain'

$pure = $Section -ceq 'pure'
$machine = $Section -ceq 'machine'

# SHA-256 covers the entire expected byte stream, including the final LF.
if ($machine) {
    . ./.github/scripts/native-machine-cases.ps1
} elseif ($pure) {
    $labels = 'native-cli-args','process-capture','fs-bounded','fs-bounded-order',
              'close-failure','release-failure','close-payload-failure'
    $images = '_build/bin/ouro-suite-cli-args.exe','_build/bin/ouro-suite-capture-laws.exe',
              '_build/bin/ouro-suite-fs-bounded.exe','_build/bin/ouro-suite-fs-order.exe'
    $sources = 'tests/native_cli_args_tests.ouro','tests/process_capture_bounded_tests.ouro',
               'tests/fs_bounded_tests.ouro','tests/native_fs_bounded_order_tests.ouro','tests/native_cli_fast_args.ouro'
    $counts = 149,53,10,6,1,1,1
    $digests = 'A1972480CF44609458C2829A7602352DB195660FD2A02F334811037F9AFF1BC6',
               '99270B76E4CCEA921B7B890106631709720FBD4D0F350FC860917879EF1EE3B1',
               '0143788592EAA4CBEEBE634990E148923E4F787D949FC598B4E972CDC6EC048C',
               '1590B8E7CD314CF920F0FDA4582DB480B88E7A246FFC7CFF84539412758F4BB7',
               'B337BC34607E626E895882FDBCC899AD459A6D6664F7E7AF203B300AA2368474',
               '8A34FA7C1D42C99CE0335C40E5D1C8DBDC145C9CA722A3719725C9193EA277AA',
               '713851E80B6FC231E94066635F665AA5C1A1463B50343BAE2F6EBABE8C48420C'
} elseif ($transport) {
    $labels = 'native-toolchain-reader','native-toolchain-io'
    $images = '_build/bin/ouro-suite-toolchain-reader.exe','_build/bin/ouro-suite-toolchain-io.exe'
    $sources = 'tests/native_toolchain_reader_tests.ouro','tests/native_toolchain_io_tests.ouro'
    $counts = 18,19
    $digests = '7D0774C3E260C1AAAF7C0AE03C5634D615593AC94334782D04A827E0CD8A358E',
               '1FE0D22A941A2148F576E4EC1C7BB43589BA633CF0E3B0E2A718BCC456E29ED7'
} else {
    $labels = 'native-release-model','native-release-stage'
    $images = '_build/bin/ouro-suite-release-model.exe','_build/bin/ouro-suite-release-stage.exe'
    $sources = 'tests/native_release_tests.ouro','tests/native_managed/release_stage.ouro'
    $counts = 71,12
    $digests = '619D96356EB45F46502825D64F43BD07A7FD21892D0096ACE89CFC7C2BD43406',
               '3B92DA03127A273049CE4035FB3BDE9E8CD977AED9E7FBA0D94A9E6348FA6BCF'
}

function Confirm-LawDirectory([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe law directory $Path"
    }
}

function Get-PureLawOutput([string]$Label) {
    # Independent order from frontend_native_process.API_CASES. The two
    # identical "capture cap" records cover stdout and stderr separately.
    $cases = @(
        'child exit 0', 'child exit 42'
        'child exit 73', 'child exit 259'
        'child exit 4294967295', 'OS code 259 stays OS error'
        'timeout is not child status', 'cleanup timeout is not execution timeout'
        'invalid limits are explicit', 'process memory event cannot pass expected73'
        'job memory event cannot pass expected73', 'stdout overflow is not truncated success'
        'stderr overflow is not truncated success', 'unknown outcome fails closed'
        'invalid exit width fails closed', 'zero timeout'
        'INFINITE rejected', 'zero memory'
        'memory scale overflow', 'zero CPU'
        'multiple CPUs unsupported', 'stdout allocation overflow'
        'stderr allocation overflow', 'zero stream caps are valid'
        'capture cap', 'capture cap'
        'binary stdin request remains exact', 'default empty stdin request'
        '3GiB oneCPU policy remains explicit', 'cwd drive backslash absolute'
        'cwd drive slash absolute', 'cwd UNC absolute'
        'cwd Unicode and spaces literal', 'cwd four-byte scalar literal'
        'cwd short path rejected', 'cwd relative path rejected'
        'cwd drive-relative path rejected', 'cwd root-relative path rejected'
        'cwd NUL rejected', 'cwd stray continuation rejected'
        'cwd overlong UTF8 rejected', 'cwd truncated UTF8 rejected'
        'cwd UTF8 surrogate rejected', 'cwd scalar beyond Unicode rejected'
        'cwd invalid UTF8 lead rejected', 'cwd OS error wrapper'
        'cwd timeout wrapper', 'cwd cleanup wrapper'
        'cwd invalid limits wrapper', 'cwd resource wrapper'
        'cwd output cap wrapper', 'cwd protocol wrapper'
        'cwd child binary and full exit retained'
    )
    if ($Label -ceq 'process-capture') { return -join ($cases | ForEach-Object { "ok $_$lf" }) }
    switch -CaseSensitive ($Label) {
        'fs-bounded' {
            $names = 'empty-with-zero-cap','nonempty-with-zero-cap','exact-cap','cap-plus-one',
                     'cap-above-usize','large-error-not-truncated','empty-path','nul-path','path-capacity','path-too-long'
        }
        'fs-bounded-order' {
            $names = 'cap-before-allocation-and-read','large-cap-and-close-before-release',
                     'empty-growth-never-allocates-payload','positive-partials-preserve-all-binary-bytes',
                     'eof-zero-final-size-change-refuses-prefix','usize-size-high-limb-before-allocation'
        }
        'close-failure'         { return "FS_BOUNDED_CLEANUP_REACHED close$lf" }
        'release-failure'       { return "FS_BOUNDED_CLEANUP_REACHED release$lf" }
        'close-payload-failure' { return "FS_BOUNDED_CLEANUP_REACHED close-payload$lf" }
        default { throw "Unknown pure law $Label" }
    }
    $lines = -join ($names | ForEach-Object { "PRECISION_OK fs-bounded/$_$lf" })
    return $lines + "PRECISION_SUITE $Label rows=$($names.Count)$lf"
}

function Get-LawOutput([int]$Index) {
    $label = $labels[$Index]
    if ($pure -and $Index -gt 0) { return Get-PureLawOutput $label }
    $prefix = if ($label -ceq 'native-release-model') { 'native-release' } else { $label }
    $source = [IO.File]::ReadAllText($sources[$Index],$encoding)
    $pattern = 'MkPair String Bool "(' + [regex]::Escape($prefix) + '/[^"\n]+)"'
    $names = @([regex]::Matches($source, $pattern) | ForEach-Object { $_.Groups[1].Value })
    if ($names.Count -ne $counts[$Index] -or ($names | Sort-Object -Unique -CaseSensitive).Count -ne $counts[$Index]) {
        throw "Incomplete law list for $label"
    }
    $expected = (-join ($names | ForEach-Object { "PRECISION_OK $_$lf" })) + "PRECISION_SUITE $label rows=$($names.Count)$lf"
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoding.GetBytes($expected))) -cne $digests[$Index]) {
        throw "Ordered law inventory changed for $label"
    }
    return $expected
}

function Invoke-LawSupervisor([string]$Mode=$Section, [int]$Rows=$labels.Count, [int]$BudgetMs=($Rows * 30000)) {
    $dest = "$parent/$Mode"
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Item -LiteralPath $program).FullName
    $start.WorkingDirectory = $repo
    $start.ArgumentList.Add("--$Mode")
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.Environment['PATH'] = ''
    $start.Environment['OURO_ROOT'] = $repo
    foreach ($key in 'OURO_TEST_CHECK','OURO_TEST_BUILD','OURO_PKG_CHECK','OURO_HOSTED_COMPILER_WRAPPER',
                     'OURO_HOSTED_FMT','OURO_TOOLCHAIN_PROTOCOL') { [void]$start.Environment.Remove($key) }
    if ($Mode -ceq 'toolchain') {
        $start.ArgumentList.Add('--startup')
        $start.Environment['OURO_TOOLCHAIN_PROTOCOL'] = 'owned 雪'
        $start.Environment['OURO_STARTUP_TEST_ПУТЬ'] = 'owned 雪 😀'
        $start.Environment['OURO_STARTUP_TEST_EMPTY'] = ''
        [void]$start.Environment.Remove('OURO_STARTUP_TEST_MISSING')
    }
    foreach ($key in 'OURO_JOBS','OURO_FRONTEND_JOBS') { $start.Environment[$key] = '1' }
    foreach ($key in 'OURO_CACHE','OURO_MEM_TRACE') { $start.Environment[$key] = '0' }
    $start.Environment['OURO_CCACHE'] = 'disabled'
    $temp = (New-Item -ItemType Directory -Path "$parent/$Mode-tmp").FullName
    foreach ($key in 'TMP','TEMP','TMPDIR') { $start.Environment[$key] = $temp }
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $start
    $stdout = [IO.MemoryStream]::new()
    $stderr = [IO.MemoryStream]::new()
    try {
        if (!$proc.Start()) { throw "Cannot start $program" }
        $proc.StandardInput.Close()
        $jobs = [Threading.Tasks.Task[]]@($proc.StandardOutput.BaseStream.CopyToAsync($stdout),
                                         $proc.StandardError.BaseStream.CopyToAsync($stderr))
        # Allow each child its own deadline and another 30 for setup and reporting.
        $deadline = $BudgetMs + 30000
        if (!$proc.WaitForExit($deadline)) { $proc.Kill($true); throw "Supervisor timed out for $Mode" }
        if (![Threading.Tasks.Task]::WaitAll($jobs,10000)) { throw "Incomplete supervisor streams for $Mode" }
        [IO.File]::WriteAllBytes("$dest.log",$stdout.ToArray())
        [IO.File]::WriteAllBytes("$dest.err",$stderr.ToArray())
        if ($proc.ExitCode -ne 0 -or $stderr.Length -ne 0 -or
            !$encoding.GetString($stdout.ToArray()).Equals("SOURCE_LAWS_OK $Mode rows=$Rows$lf",[StringComparison]::Ordinal)) {
            throw "Unexpected supervisor status or streams for $Mode"
        }
    } finally {
        $stdout.Dispose()
        $stderr.Dispose()
        $proc.Dispose()
    }
}

function Confirm-LawCapture([int]$Index, [string]$Expected) {
    $prefix = "$out/$($labels[$Index])"
    $fault = $pure -and $Index -ge 4
    $code = if ($fault) { 73 } else { 0 }
    $wd = if ($pure -or ($Index -eq 0 -and $transport)) { $repo } else { (Get-Item -LiteralPath $other).FullName }
    $slot = if ($fault) { 3 } else { $Index }
    $words = @((Get-Item -LiteralPath $images[$slot]).FullName)
    if ($fault) {
        $words += $labels[$Index]
    } elseif (!$pure -and $Index -eq 1) {
        if ($transport) { $words += (Get-Item -LiteralPath $child).FullName }
        $words += (Get-Item -LiteralPath $fixture).FullName
    }
    Confirm-LawMeasurement $prefix $Expected '' $code 30000 $wd $words $fault
    if ((Get-FileHash -LiteralPath "$prefix.out").Hash -cne $digests[$Index]) {
        throw "Wrong child stream digest for $prefix"
    }
}

function Confirm-LawMeasurement([string]$prefix, [string]$Expected, [string]$Errors, [int]$code,
                                [int]$TimeoutMs, [string]$wd, [string[]]$words, [bool]$fault=$false) {
    foreach ($suffix in 'out','err','json') { Lock-ClientFile $locks "$prefix.$suffix" }
    if (!$encoding.GetString([IO.File]::ReadAllBytes("$prefix.out")).Equals($Expected,[StringComparison]::Ordinal) -or
        !$encoding.GetString([IO.File]::ReadAllBytes("$prefix.err")).Equals($Errors,[StringComparison]::Ordinal)) {
        throw "Wrong raw child streams for $prefix"
    }
    $json = $encoding.GetString([IO.File]::ReadAllBytes("$prefix.json"))
    $doc = [Text.Json.JsonDocument]::Parse($json,[Text.Json.JsonDocumentOptions]::new())
    try {
        $row = $doc.RootElement
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($field in $row.EnumerateObject()) {
            if (!$seen.Add($field.Name)) { throw "Duplicate field in $prefix" }
        }
        $strings = @{ capture_status='ok'; capture_message=''; status='ok'; peak_status='measured'; stdout=$Expected; stderr=$Errors }
        foreach ($key in $strings.Keys) {
            $value = $row.GetProperty($key)
            if ($value.ValueKind -ne [Text.Json.JsonValueKind]::String -or
                !$strings[$key].Equals($value.GetString(),[StringComparison]::Ordinal)) {
                throw "Incorrect $key in $prefix"
            }
        }
        $limits = @{ exit_code=$code; timeout_ms=$TimeoutMs; memory_mib=3072; cpu_count=1; stdout_limit=16777216; stderr_limit=16777216 }
        foreach ($key in $limits.Keys) {
            if ($row.GetProperty($key).GetInt64() -ne $limits[$key]) { throw "Incorrect $key in $prefix" }
        }
        $peak = $row.GetProperty('peak_bytes').GetInt64()
        if ($peak -le 0 -or $peak -gt 3GB -or $row.GetProperty('elapsed_ms').GetInt64() -lt 0) {
            throw "Invalid resource observation in $prefix"
        }
        $arguments = $row.GetProperty('argv')
        $cwd = $row.GetProperty('cwd').GetString().Replace('\','/')
        if ($arguments.GetArrayLength() -ne $words.Count -or
            !$cwd.Equals($wd.Replace('\','/'),[StringComparison]::OrdinalIgnoreCase)) {
            throw "Incorrect cwd or arity in $prefix"
        }
        $i = 0
        foreach ($arg in $arguments.EnumerateArray()) {
            $actual = $arg.GetString()
            $same = if (($fault -and $i -eq 1) -or ($machine -and $i -gt 0)) {
                $actual.Equals($words[$i],[StringComparison]::Ordinal)
            } else {
                $actual.Replace('\','/').Equals($words[$i].Replace('\','/'),[StringComparison]::OrdinalIgnoreCase)
            }
            if (!$same) {
                throw "Incorrect argv[$i] in $prefix"
            }
            $i++
        }
    } finally { $doc.Dispose() }
}

try {
    foreach ($dir in '_build','_build/bin','_build/results') { Confirm-LawDirectory $dir }
    if (!(Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }
    Confirm-LawDirectory $parent
    foreach ($path in $out,"$out.log","$out.err","$out-tmp") {
        if (Test-Path -LiteralPath $path) { throw "Stale workspace $path" }
    }
    $programs = @($program) + $images
    if ($transport) { $programs += $child }
    Confirm-ClientInputs $locks $programs $sources[0]
    foreach ($sourceFile in $sources[1..($sources.Count-1)]) { Lock-ClientFile $locks $sourceFile }
    if ($machine) {
        Confirm-MachineCases
        Write-Host "Verified $Section source laws, $($labels.Count) processes"
        return
    }
    if ($transport) {
        Lock-ClientFile $locks 'tests/native_managed/toolchain_protocol_child.ouro'
        Lock-ClientFile $locks 'tests/native_build_import_lib.ouro'
        $collection = 'tests/native_build_collection'
        foreach ($path in 'positive path/main.ouro','positive path/shared/leaf.ouro','positive path/nested lib.ouro',
                          'missing/main.ouro','cycle/main.ouro','cycle/loop.ouro','bad_import/main.ouro','bad_import/bad.ouro') {
            Lock-ClientFile $locks "$collection/$path"
        }
        if (Test-Path -LiteralPath "$collection/missing/absent.ouro") { throw 'Unexpected missing-file fixture' }
    }
    $expectedOutput = @(for ($n=0; $n -lt $labels.Count; $n++) { Get-LawOutput $n })
    Invoke-LawSupervisor
    Confirm-LawDirectory $out
    if ($pure) {
        if (@(Get-ChildItem -LiteralPath $out -Force).Count -ne 3 * $labels.Count) {
            throw 'Unexpected pure law observation inventory'
        }
    } else {
        Confirm-LawDirectory $other
        Confirm-LawDirectory $fixture
    }
    for ($n=0; $n -lt $labels.Count; $n++) { Confirm-LawCapture $n $expectedOutput[$n] }
    if ($transport -and (Test-Path -LiteralPath "$collection/missing/absent.ouro")) { throw 'Missing-file fixture appeared' }
    Write-Host "Verified $Section source laws, $($labels.Count) processes"
    if ($transport) {
        . ./.github/scripts/native-stdin-cases.ps1
        foreach ($name in 'stdin','stdin.log','stdin.err','stdin-tmp') {
            if (Test-Path -LiteralPath "$parent/$name") { throw "Stale stdin observation $name" }
        }
        Invoke-LawSupervisor -Mode stdin -Rows 24 -BudgetMs (24 * 10000)
        Confirm-SourceStdin "$parent/stdin" $child $locks
        Write-Host 'Verified 23 stdin payloads and the one-byte header'
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
