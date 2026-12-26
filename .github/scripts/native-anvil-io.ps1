# Imported by native-anvil-runtime.ps1. The client owns the recipe, capture
# and verdict. Bind its independent seed-one inputs and raw process records.
#requires -Version 7.4

function Confirm-IOValues($Row, $Window, $Expected, [long] $Before, [long] $After) {
    if ($Window.start_ms -isnot [long] -or $Window.stop_ms -isnot [long] -or
        $Window.link_first -isnot [bool] -or $Window.start_ms -lt $Before -or
        $Window.stop_ms -gt $After -or $Window.stop_ms -lt $Window.start_ms -or
        ($Window.stop_ms - $Window.start_ms) -ne $Row.elapsed_ms -or $Row.stderr.Length) {
        throw 'Invalid runtime_io clock window or stderr'
    }
    $values = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $text = $Row.stdout.Replace("`r`n", "`n").Replace("`r", "`n")
    if ($text.EndsWith("`n")) { $text = $text.Substring(0,$text.Length - 1) }
    foreach ($line in $text.Split([char]10)) {
        $split = $line.IndexOf([char]'=')
        if ($split -lt 1 -or !$values.TryAdd($line.Substring(0,$split),$line.Substring($split + 1))) {
            throw 'Invalid or duplicate runtime_io field'
        }
    }
    if ($values.Count -ne 66 -or $Expected.Count -ne 66) { throw 'Incomplete runtime_io protocol' }
    foreach ($key in $Expected.Keys) {
        if (!$values.ContainsKey($key)) { throw "Missing runtime_io field $key" }
        $value = $values[$key]
        if ($key -ceq 'clock') {
            if ($value -cnotmatch '\A[0-9]+\z' -or [long]$value -lt $Window.start_ms -or [long]$value -gt $Window.stop_ms) {
                throw 'Clock outside runtime_io process lifetime'
            }
        } elseif (!$value.Equals($Expected[$key], [StringComparison]::Ordinal)) {
            throw "Wrong runtime_io field $key"
        }
    }
}

function Confirm-IOFiles([string] $Bin, $Expected, [bool] $LinkFirst) {
    Confirm-Folder $Bin 7
    Confirm-Folder "$Bin/workspace-outside" 1
    Confirm-Folder "$Bin/workspace-unsafe" ([int]$LinkFirst)
    Confirm-Bytes "$Bin/workspace-outside/sentinel.txt" 'preserved-1'
    if ($LinkFirst) { Confirm-Bytes "$Bin/workspace-unsafe/regular.txt" 'ordinary file' }
    Confirm-Folder "$Bin/data" 4
    Confirm-Folder "$Bin/data/copied" 1
    Confirm-Folder "$Bin/data/copied/nested" 1
    foreach ($leaf in 'a.txt','b.txt','empty.txt','copied/nested/leaf.txt') {
        $data = [IO.File]::ReadAllBytes("$Bin/data/$leaf")
        if ([Convert]::ToHexString($data).ToLowerInvariant() -cne $Expected[$leaf]) {
            throw "Wrong runtime_io data $leaf"
        }
    }
}

function Confirm-IOJunction([string] $Link, [string] $Outside) {
    $item = Get-Item -LiteralPath $Link -Force
    if (!$item.PSIsContainer -or $item.LinkType -cne 'Junction' -or
        !($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        ![string]::Equals($item.ResolveLinkTarget($false).FullName, $Outside, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Unexpected runtime_io junction'
    }
}

function Invoke-IOClient([string] $Phase, [string] $Marker) {
    # The two nested jobs have independent deadlines. Include the supervisor's
    # input/output verification without imposing the streams helper's 60s cap.
    $log = "_build/io-$Phase"
    & $runner "--$Phase-io" 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil runtime_io $Phase exited $LASTEXITCODE" }
    Confirm-Bytes "$log.log" "$Marker runtime_io`n"
    Confirm-Bytes "$log.err" ''
}

function Invoke-IOWorkspace([string] $Bin) {
    $oldValue = $env:OURO_SMITH_VALUE
    $oldAbsent = $env:OURO_SMITH_ABSENT
    $link = "$Bin/workspace-unsafe/link"
    $created = $false
    try {
        $env:OURO_SMITH_VALUE = 'env-1'
        Remove-Item -LiteralPath Env:OURO_SMITH_ABSENT -ErrorAction SilentlyContinue
        $unsafe = (New-Item -ItemType Directory -Path "$Bin/workspace-unsafe").FullName
        $outside = (New-Item -ItemType Directory -Path "$Bin/workspace-outside").FullName
        [IO.File]::WriteAllText("$unsafe/regular.txt",'ordinary file')
        [IO.File]::WriteAllText("$outside/sentinel.txt",'preserved-1')
        Confirm-Folder $unsafe 1
        Confirm-Folder $outside 1
        Confirm-Bytes "$unsafe/regular.txt" 'ordinary file'
        Confirm-Bytes "$outside/sentinel.txt" 'preserved-1'
        $null = New-Item -ItemType Junction -Path $link -Target $outside
        $created = $true
        Confirm-IOJunction $link $outside
        Invoke-IOClient run ANVIL_IO_OK
    } finally {
        $env:OURO_SMITH_VALUE = $oldValue
        $env:OURO_SMITH_ABSENT = $oldAbsent
        if ($created) {
            Confirm-IOJunction $link $outside
            [IO.Directory]::Delete([IO.Path]::GetFullPath($link),$false)
        }
    }
}

function Invoke-AnvilIO($Inventory) {
    $out = '_build/anvil_io'
    $bin = "$out/bin"
    $results = "$out/results"
    $rows = $Inventory.io
    if ($rows -isnot [array] -or $rows.Count -ne 2 -or (Test-Path -LiteralPath $out) -or
        $Inventory.io_inputs -cne '09ee12c2b54e7fb36aa4689c955768a6bc66dafed5f8e12c63b3f06da77e2123') {
        throw 'Incomplete, stale or unexpected Anvil runtime_io inputs'
    }
    Confirm-Folder "$bundle/io" 2
    Invoke-IOClient prepare ANVIL_IO_PREPARED
    Confirm-Folder $out 2
    Confirm-Folder "$out/src" 2
    Confirm-Source "$out/inputs.json" $Inventory.io_inputs
    Confirm-Source "$out/src/main.ouro" 'b71257f846cb27ebfa96b1d529ea12b2ccde9aa88039e089f8a7b194b4f75a89'
    Confirm-Source "$out/src/helper.ouro" 'e792227d0b28c90642f7d545f2b1a0c0e233cf68fa84789fd47255ed7d7a9ddc'
    $oracle = Get-Content -LiteralPath "$out/inputs.json" -Raw | ConvertFrom-Json -AsHashtable
    Move-Item -LiteralPath "$bundle/io" -Destination $bin
    $cases = @(@{name='main';seed=1;units=88}, @{name='helper';seed=1;units=71})
    foreach ($i in 0,1) { Confirm-Build $out $rows[$i] $cases[$i] }
    $echo = "$bin/process helper.exe"
    [IO.File]::Copy("$bin/helper.exe", $echo, $false)
    Confirm-Source $echo $rows[1].image.sha256
    Confirm-Folder $bin 3
    $before = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    Invoke-IOWorkspace $bin
    $after = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    Confirm-Folder $out 4
    Confirm-Folder "$out/src" 2
    Confirm-Folder $results 5
    foreach ($file in 'observation.json','stdout.bin','stderr.bin','window.json') {
        Lock-ClientFile $locks "$results/$file"
    }
    Confirm-Source "$results/stdin.bin" 'a77109e8e1c5c40c6e041418910bf5a2b67b7c91cc099a6516c1eff5cfa06b6a'
    Confirm-Source "$bin/stdin-expected.bin" '9f8db6f07d3c8dd4027ca04fcb9ac7ffac37340ae3cc1e20e03923b7151df4dd'
    $cwd = (Get-Item -LiteralPath $bin).FullName
    $words = @((Get-Item -LiteralPath "$bin/main.exe").FullName,'alpha','space arg','')
    $row = Confirm-Observation $results $cwd runtime_io $words 0 5
    $window = Get-Content -LiteralPath "$results/window.json" -Raw | ConvertFrom-Json -AsHashtable
    Confirm-IOValues $row $window $oracle.expected_values $before $after
    Confirm-IOFiles $bin $oracle.expected_files $window.link_first
    # The artifact transport can drop empty directories. Preserve this
    # observation separately, after the live directory check succeeds.
    if (!$window.link_first) {
        [IO.File]::WriteAllText("$results/workspace-empty.txt", "workspace-unsafe empty`n")
        Lock-ClientFile $locks "$results/workspace-empty.txt"
        Confirm-Bytes "$results/workspace-empty.txt" "workspace-unsafe empty`n"
    }
    foreach ($i in 0,1) { Confirm-Build $out $rows[$i] $cases[$i] }
    if ((Get-Digest $echo) -cne (Get-Digest "$bin/helper.exe")) { throw 'Changed runtime_io process helper' }
    Write-Host 'Verified Anvil runtime_io execution and all 66 named values'
}

function Invoke-AnvilIOCheck {
    $out = '_build/anvil_io'
    $src = (Get-Item -LiteralPath "$out/src").FullName
    $checker = (Get-Item -LiteralPath '_build/bin/coil.exe').FullName
    Invoke-IOClient check ANVIL_IO_CHECKED
    Confirm-Folder "$out/src" 2
    $words = @($checker, 'check', "$src/main.ouro", '999999')
    $row = Confirm-ObservationWithin "$out/check" $src io-check $words 0 3 900000
    if (!$row.stdout.Contains('CHECK_OK')) { throw 'Missing runtime_io CHECK_OK' }
    Write-Host 'Verified separate Anvil runtime_io typed check'
}
