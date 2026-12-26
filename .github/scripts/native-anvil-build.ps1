# Share the full producer checks between runtime execution and the seed report.
function Get-Digest([string] $File) {
    (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant()
}

function Confirm-Source([string] $Path, [string] $Digest) {
    if (!$hashes.ContainsKey($Path)) {
        $current = $PWD.Path
        foreach ($part in $Path.Split('/')) {
            if (!$part -or $part -match '[\\:]|[. ]$') { throw "Invalid source path $Path" }
            $current = [IO.Path]::Combine($current, $part)
            if ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) {
                throw "Linked source $Path"
            }
        }
        Lock-ClientFile $locks $Path
        $hashes.Add($Path,(Get-Digest $Path))
    }
    if ($hashes[$Path] -cne $Digest) { throw "Changed runtime source $Path" }
}

function Confirm-Build([string] $Out, $Row, $Case) {
    $name = $Case.name
    $source = "$Out/src/$name.ouro"
    $image = "$Out/bin/$name.exe"
    $graph = $Row.graph
    $config = $graph.config
    $units = $graph.units
    $count = $Case.units
    $deadline = if ($count -eq 20) { 20 } else { 900 }
    foreach ($field in 'seed','exit_code','timeout_s','cpu_count','cpu_id','memory_mb','peak_rss_kib') {
        if ($Row[$field] -isnot [long]) { throw "Invalid $field for $name" }
    }
    if ($Row.case -cne $name -or $Row.seed -ne $Case.seed -or
        ($Row.elapsed_s -isnot [long] -and $Row.elapsed_s -isnot [double]) -or ![double]::IsFinite($Row.elapsed_s) -or
        $Row.exit_code -ne 0 -or $Row.stdout -cne "$image`n" -or $Row.stderr -cne '' -or
        $Row.timeout_s -ne $deadline -or $Row.elapsed_s -le 0 -or $Row.elapsed_s -gt $deadline -or
        $Row.cpu_count -ne 1 -or $Row.cpu_id -lt 0 -or $Row.memory_mb -ne 2048 -or
        $Row.peak_rss_kib -le 0 -or $Row.peak_rss_kib -gt 2097152 -or
        $graph.entry -cne $source -or $config.target -cne 'x86_64-windows' -or
        $config.entry -cne 'main' -or $config.fuel -ne 200000 -or $config.mir_limits -ne 16777216 -or
        $units -isnot [array] -or $units.Count -ne $count -or $units[-1] -cne $source -or
        $graph.sources.Count -ne $count -or $Row.argv -isnot [array] -or $Row.argv.Count -ne (3 + $count) -or
        $Row.argv[0] -cne '_build/dev/P' -or $Row.argv[1] -cne $source -or $Row.argv[2] -cne $image) {
        throw "Unexpected Anvil build for $name"
    }
    $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $prefix = if ($Out -ceq '_build/anvil_frontend') {
        $base = '(?:std|runtime(?:/platform)?)/[a-z0-9_]+'
        $other = switch -CaseSensitive ($name) {
            'analyzer_ast'   { 'compiler/(?:base|ast)|tools/(?:analyze/[a-z_]+|quality/order)' }
            'analyzer_lines' { 'compiler/[a-z_]+|tools/(?:analyze/[a-z_]+|quality/order|repo_gate/checker_boundary_paths)' }
            'parser_contract' { 'compiler/(?:[a-z_]+|native/nat_index)' }
            default { throw "Unknown frontend program $name" }
        }
        "^(?:$base|$other)\.ouro$"
    } elseif ($name -ceq 'extract_large_literal') {
        '^(?:(?:std|runtime|tools/analyze)/.+|compiler/(?:base|ast)|tools/quality/order)\.ouro$'
    } elseif ($name -ceq 'application') {
        '^(?:(?:std|runtime)/.+|tools/(?:app_surface_lib|quality/json_surface))\.ouro$'
    } else { '^(std|runtime)/.+\.ouro$' }
    $parityFiles = @()
    if ($Out -ceq '_build/anvil_parity_runtime' -and $count -gt 20) {
        $parityFiles += 'leaf.ouro'
        if ($name -ceq 'imports-selective-transitive') { $parityFiles += 'middle.ouro' }
        $parityFiles += 'main.ouro'
        if ($count -ne (20 + $parityFiles.Count)) { throw "Wrong parity graph for $name" }
        Confirm-Folder "$Out/deps/$name" $parityFiles.Count
    }
    for ($i = 0; $i -lt $count; $i++) {
        $unit = $units[$i]
        $dependency = $parityFiles.Count -gt 0 -and $i -ge 19 -and $i -lt $count - 1
        if ($dependency -and $unit -cne "$Out/deps/$name/$($parityFiles[$i - 19])") {
            throw "Unexpected parity dependency for $name at index $i"
        }
        if ($unit -isnot [string] -or !$unique.Add($unit) -or $unit -cne $Row.argv[$i + 3] -or
            ($i -lt $count - 1 -and !$dependency -and $unit -cnotmatch $prefix)) {
            throw "Unexpected input for $name at index $i"
        }
        Confirm-Source $unit $graph.sources[$unit]
    }
    $pe = $Row.image
    Confirm-Source $image $pe.sha256
    $libraries = if ($Out -ceq '_build/anvil_io' -and $name -ceq 'main') {
        'advapi32.dll','bcrypt.dll','kernel32.dll','shell32.dll'
    } elseif ($Out -ceq '_build/anvil_io' -and $name -ceq 'helper') {
        'kernel32.dll','shell32.dll'
    } else { ,@('kernel32.dll') }
    if ($pe.machine -cne 'x86_64' -or $pe.imports -isnot [array] -or $pe.imports.Count -ne $libraries.Count -or
        $pe.bytes -ne (Get-Item -LiteralPath $image).Length -or
        $pe.sha256 -cne (Get-Digest $image)) {
        throw "Wrong executable for $name"
    }
    for ($i = 0; $i -lt $libraries.Count; $i++) {
        $lib = $pe.imports[$i]
        if ($lib -isnot [string] -or !$lib.Equals($libraries[$i], [StringComparison]::Ordinal)) {
            throw "Wrong runtime import for $name at $i"
        }
    }
}
