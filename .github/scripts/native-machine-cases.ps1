# Independent inventory for native_source_laws --machine. The five digests
# cover the complete compiler diagnostics, including source spans and LF.
$positive = 'source_boxed_words','source_checked_words','source_numeric_types','source_typed_literals',
            'source_operators','source_static_arrays','source_browser_u64','source_checked_erased_apply',
            'source_checked_erased_function','source_heap_observer_reused','source_immutable_views',
            'source_immutable_index','source_machine_word_edges','source_conversion_bits',
            'source_checked_usize','source_checked_usize_gc','source_raw_fn_deferred','source_raw_fn_stdio',
            'source_parallel_u32','source_binary64'
$negative = [ordered]@{
    reject_literal_nominal_type = '6F3258FDF690170C4E9516020CF13A87665E4ACB8A50212B81D857CCBC1258DA'
    reject_literal_signed_underflow = 'E283F15D1669E35E4B8EF30AFFACB19EB8E454297E2A98609B73C56BA1EA2B1B'
    reject_literal_unsigned_overflow = '1094D369653662CDD2DC793BC32BA3052C4500F085AD66DBD3963DD2169A23AE'
    reject_operator_unchecked_division = '435D25EB876333856C8F8B42EF08385B2D0C608286F4B390C63F07560837E0C8'
    reject_operator_width = '1272D3F522AEFFF9E4B79F4D37979E163AE998C36647A5978443BBC3637E8F7C'
}
$entries = $positive + @($negative.Keys)
$images = @('_build/bin/ouro-native-build.exe')
$sources = @(foreach ($name in $entries) { "tests/native_managed/$name.ouro" })
$labels = @(foreach ($name in $entries) {
    "build-$name"
    if ($name -cin $positive) { "run-$name" }
}) + @('wrong-sum','missing-operands')

function Confirm-MachineImage([string]$Path) {
    Lock-ClientFile $locks $Path
    $stream = $locks[$locks.Count - 1]
    if ($stream.Length -gt 16MB) { throw "Oversized image $Path" }
    $reader = [Reflection.PortableExecutable.PEReader]::new(
        $stream, [Reflection.PortableExecutable.PEStreamOptions]::LeaveOpen)
    try {
        $headers = $reader.PEHeaders
        if ($headers.CoffHeader.Machine -ne [Reflection.PortableExecutable.Machine]::Amd64 -or
            $headers.PEHeader.Magic -ne [Reflection.PortableExecutable.PEMagic]::PE32Plus -or
            !$headers.IsExe -or $headers.IsDll -or $reader.HasMetadata) {
            throw "Expected an x86-64 native executable at $Path"
        }
    } finally { $reader.Dispose() }
}

function Get-WorkerOutput([string]$Path) {
    Lock-ClientFile $locks $Path
    if ($locks[$locks.Count-1].Length -gt 96) { throw 'Oversized worker report' }
    $text = $encoding.GetString([IO.File]::ReadAllBytes($Path))
    $line = 'workers ([1-9][0-9]{0,9}) ([1-9][0-9]{0,9}) ([1-9][0-9]{0,9})\n'
    $match = [regex]::Match($text, '\A' + $line + $line + 'accept\n\z')
    if (!$match.Success -or $match.Groups[1].Value -cne $match.Groups[4].Value) {
        throw 'Missing thread observations or changed controller'
    }
    foreach ($offset in 1,4) {
        $ids = [Collections.Generic.HashSet[uint32]]::new()
        foreach ($index in $offset..($offset+2)) {
            if (!$ids.Add([uint32]$match.Groups[$index].Value)) { throw 'Overlapping thread IDs' }
        }
    }
    return $text
}

function Confirm-MachineRun([string]$Name, [string]$Target, [string[]]$Vectors) {
    $prefix = "$out/run-$Name"
    if ($Name -ceq 'source_parallel_u32') {
        $workers = Get-WorkerOutput "$prefix.out"
        Confirm-LawMeasurement $prefix $workers '' 0 30000 $repo @($Target)
    } elseif ($Name -ceq 'source_binary64') {
        $one = '3ff0000000000000'
        $wrong = "binary64: incorrect sum for $one + $one, expected $one$lf"
        $usage = "usage: source_binary64 LEFT_HEX RIGHT_HEX SUM_HEX [...]$lf"
        Confirm-LawMeasurement $prefix '' '' 0 30000 $repo (@($Target) + $Vectors)
        Confirm-LawMeasurement "$out/wrong-sum" '' $wrong 1 30000 $repo @($Target,$one,$one,$one)
        Confirm-LawMeasurement "$out/missing-operands" '' $usage 2 30000 $repo @($Target)
    } else {
        $expected = switch -CaseSensitive ($Name) {
            'source_checked_erased_function' { "ERASED_TELESCOPE$lf" }
            'source_heap_observer_reused' { "HEAP_OBSERVER_REUSED$lf" }
            'source_checked_usize_gc' { "CHECKED_USIZE_RETAINED$lf" }
            'source_raw_fn_stdio' { "B`nA`0Z`nC`0Z`nD`n" }
            default { '' }
        }
        Confirm-LawMeasurement $prefix $expected '' 42 300000 $repo @($Target)
    }
}

function Confirm-MachineCases {
    $vectorsFile = 'tests/native_stage/binary64.golden'
    Lock-ClientFile $locks $vectorsFile
    if ((Get-FileHash -LiteralPath $vectorsFile).Hash -cne '4C74661909045FE230DD695DE4C98A30C91F222B4D6DBEC7DE3358C7E3FD4482') {
        throw 'Binary64 vectors changed'
    }
    $vectors = [IO.File]::ReadAllText($vectorsFile,$encoding).TrimEnd($lf) -csplit '[ \n]'
    if ($vectors.Count -ne 57) { throw 'Expected 19 binary64 vectors' }
    $diagnostics = @{}
    foreach ($name in $negative.Keys) {
        $file = "tests/native_stage/$name.golden"
        Lock-ClientFile $locks $file
        if ((Get-FileHash -LiteralPath $file).Hash -cne $negative[$name]) {
            throw "Compiler diagnostic changed for $name"
        }
        $diagnostics[$name] = $encoding.GetString([IO.File]::ReadAllBytes($file))
    }
    $compileMs = 1800000
    # Binary64 and thread checks use the 30-second source-law budget.
    Invoke-LawSupervisor -BudgetMs ($entries.Count * $compileMs + ($positive.Count - 2) * 300000 + 4 * 30000)
    Confirm-LawDirectory $out
    if (@(Get-ChildItem -LiteralPath $out -Force).Count -ne 3 * $labels.Count + $positive.Count) {
        throw 'Unexpected machine law observation inventory'
    }
    $compiler = (Get-Item -LiteralPath $images[0]).FullName
    for ($i=0; $i -lt $entries.Count; $i++) {
        $name = $entries[$i]
        $path = "$out/$name.exe"
        $target = "$repo/$path".Replace('\','/')
        $build = @($compiler, $sources[$i], $target)
        if ($name -cin $positive) {
            Confirm-MachineImage $path
            Confirm-LawMeasurement "$out/build-$name" "$target$lf" '' 0 $compileMs $repo $build
            Confirm-MachineRun $name $target $vectors
        } else {
            if (Test-Path -LiteralPath $path) { throw "Unexpected image for $name" }
            Confirm-LawMeasurement "$out/build-$name" '' $diagnostics[$name] 1 $compileMs $repo $build
        }
    }
}
