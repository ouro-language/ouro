# The development producer emits the executables. The native client
# independently regenerates the source bytes and observes each program.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
$client = '_build/bin/ouro-suite-anvil-positive.exe'
$out = '_build/anvil_runtime'
$bundle = '_build/runtime-images'
$receipt = "$bundle/build.json"
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$hashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
$names = 1..40 | ForEach-Object { "surface-$_" }

function Get-Digest([string] $File) {
    (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant()
}

function Confirm-Folder([string] $Folder, [int] $Count) {
    $dir = Get-Item -LiteralPath $Folder -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        @(Get-ChildItem -LiteralPath $Folder -Force).Count -ne $Count) {
        throw "Unexpected directory contents in $Folder"
    }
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

function Confirm-Build($Row, $Case) {
    $name = $Case.case
    $source = "$out/src/$name.ouro"
    $image = "$out/bin/$name.exe"
    $graph = $Row.graph
    $config = $graph.config
    $units = $graph.units
    if ($Row.case -cne $name -or $Row.seed -ne $Case.seed -or
        $Row.exit_code -ne 0 -or $Row.stdout -cne "$image`n" -or $Row.stderr -cne '' -or
        $Row.timeout_s -ne 20 -or $Row.elapsed_s -le 0 -or $Row.elapsed_s -gt 20 -or
        $Row.cpu_count -ne 1 -or $Row.cpu_id -lt 0 -or $Row.memory_mb -ne 2048 -or
        $Row.peak_rss_kib -le 0 -or $Row.peak_rss_kib -gt 2097152 -or
        $graph.entry -cne $source -or $config.target -cne 'x86_64-windows' -or
        $config.entry -cne 'main' -or $config.fuel -ne 200000 -or $config.mir_limits -ne 16777216 -or
        $units -isnot [array] -or $units.Count -ne 20 -or $units[-1] -cne $source -or
        $graph.sources.Count -ne 20 -or $Row.argv -isnot [array] -or $Row.argv.Count -ne 23 -or
        $Row.argv[0] -cne '_build/dev/P' -or $Row.argv[1] -cne $source -or $Row.argv[2] -cne $image) {
        throw "Unexpected Anvil build for $name"
    }
    $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt 20; $i++) {
        $unit = $units[$i]
        if ($unit -isnot [string] -or !$unique.Add($unit) -or $unit -cne $Row.argv[$i + 3] -or
            ($i -lt 19 -and $unit -cnotmatch '^(std|runtime)/.+\.ouro$')) {
            throw "Unexpected input for $name at index $i"
        }
        Confirm-Source $unit $graph.sources[$unit]
    }
    Lock-ClientFile $locks $image
    $pe = $Row.image
    if ($pe.machine -cne 'x86_64' -or $pe.imports.Count -ne 1 -or $pe.imports[0] -cne 'kernel32.dll' -or
        $pe.bytes -ne (Get-Item -LiteralPath $image).Length -or $pe.sha256 -cne (Get-Digest $image)) {
        throw "Wrong executable for $name"
    }
}

function Confirm-Run($Case) {
    $name = $Case.case
    $dir = "$out/results/$name"
    Confirm-Folder $dir 3
    $info = Get-Content -LiteralPath "$dir/observation.json" -Raw | ConvertFrom-Json -AsHashtable
    $exe = (Get-Item -LiteralPath "$out/bin/$name.exe").FullName.Replace('\','/')
    $cwd = (Get-Item -LiteralPath $dir).FullName.Replace('\','/')
    $raw = [IO.File]::ReadAllBytes("$dir/stdout.bin")
    $expected = [Text.Encoding]::UTF8.GetBytes($Case.runtime_output)
    if ($info.case -cne $name -or $info.pass -isnot [bool] -or !$info.pass -or $info.failure -cne '' -or
        $info.argv -isnot [array] -or $info.argv.Count -ne 1 -or $info.argv[0].Replace('\','/') -ine $exe -or
        $info.cwd.Replace('\','/') -ine $cwd -or $info.exit_code -ne 0 -or $info.status -cne 'ok' -or
        $info.capture_status -cne 'ok' -or $info.timeout_ms -ne 20000 -or $info.memory_mib -ne 2048 -or
        $info.cpu_count -ne 1 -or $info.stdout_limit -ne 16777216 -or $info.stderr_limit -ne 16777216 -or
        $null -eq $info.elapsed_ms -or $info.elapsed_ms -lt 0 -or $info.peak_status -cne 'measured' -or
        $info.peak_bytes -le 0 -or $info.peak_bytes -gt 2GB -or $info.stdout -cne $Case.runtime_output -or
        $info.stderr -cne '' -or (Get-Item -LiteralPath "$dir/stderr.bin").Length -ne 0 -or
        [Convert]::ToBase64String($raw) -cne [Convert]::ToBase64String($expected)) {
        throw "Unexpected process observation for $name"
    }
}

try {
    Confirm-ClientInputs $locks @($client) 'quality/smith/seeds.json'
    Lock-ClientFile $locks 'quality/smith/strategies.json'
    Confirm-Folder $bundle 2
    Confirm-Folder "$bundle/bin" 40
    Lock-ClientFile $locks $receipt
    if ((Get-Digest $receipt) -cne $env:RUNTIME_DIGEST -or (Test-Path -LiteralPath $out)) {
        throw 'Changed Anvil runtime receipt or stale output'
    }
    $build = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json -AsHashtable
    if ($build.source_revision -cne $env:GITHUB_SHA -or $build.producer_sha256 -cne $env:PRODUCER_SHA -or
        $build.surface_positives -cne $env:SURFACE_POSITIVES -or $build.rows.Count -ne 40) {
        throw 'Wrong Anvil runtime producer or inputs'
    }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $client -Log '_build/generate' -Words @('--runtime-inputs') `
        -ExitCode 0 -StderrText '' -StdoutText "ANVIL_RUNTIME_INPUTS: PASS cases=40`n"
    Confirm-Folder $out 2
    Confirm-Folder "$out/src" 40
    Confirm-Source "$out/inputs.json" $env:SURFACE_POSITIVES
    $cases = Get-Content -LiteralPath "$out/inputs.json" -Raw | ConvertFrom-Json -AsHashtable
    if ($cases.Count -ne 40) { throw 'Incomplete runtime cases' }
    Move-Item -LiteralPath "$bundle/bin" -Destination "$out/bin"
    for ($i = 0; $i -lt 40; $i++) {
        if ($cases[$i].case -cne $names[$i]) { throw "Wrong Anvil case at index $i" }
        Confirm-Build $build.rows[$i] $cases[$i]
    }
    $lines = @($names | ForEach-Object { "ANVIL_RUNTIME_OK $_" })
    $text = ($lines -join "`n") + "`nANVIL_RUNTIME_RUN: PASS cases=40 processes=40`n"
    ./.github/scripts/native-streams.ps1 -Program $client -Log '_build/execute' -Words @('--runtime') `
        -ExitCode 0 -StderrText '' -StdoutText $text
    Confirm-Folder "$out/results" 40
    Confirm-Folder "$out/bin" 40
    Confirm-Folder "$out/src" 40
    for ($i = 0; $i -lt 40; $i++) {
        Confirm-Build $build.rows[$i] $cases[$i]
        Confirm-Run $cases[$i]
    }
    foreach ($path in $hashes.Keys) {
        if ((Get-Digest $path) -cne $hashes[$path]) { throw "Input changed during execution $path" }
    }
    Write-Host 'Verified 40 development builds and 40 Windows runtime observations'
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
