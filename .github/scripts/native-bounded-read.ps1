#requires -Version 7.4
param([ValidateSet("bounded","status","native-raw","drive")][string] $Section = "bounded")
# Windows creates the two external filesystem conditions. The Ouro runner
# controls the children, validates their results and writes the observations.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
$repo = (Get-Item -LiteralPath .).FullName
$parent = '_build/results/source-laws'
$out = "$parent/$Section"
$readDriver = '_build/bin/ouro-suite-fs-status.exe'
$readDigest = '7d212b9c884f5c77896de960ae17cc341cda43b14d6a971f34ca29ebd4badf7f'
$readLength = 8MB
$firstReads = 'empty-file','complete-file','missing-file','empty-directory','empty-path'
$lastReads = 'locked-file','read-after-refusal'
$readNames = $firstReads + $lastReads
if ($Section -eq 'drive') {
    $readDriver = '_build/bin/ouro-analyze-drive.exe'
    $readDigest = 'dc32fdb5cca3e657332dab93b2ca78f002e5d6ed8ced20943e576f8cc5cd8b20'
    $readLength = 66
} elseif ($Section -eq 'native-raw') {
    $readDriver = '_build/bin/ouro-suite-fs-raw.exe'
    $readNames = $firstReads + @(
        'nul-path','host-arguments','unicode-path','malformed-utf8-path',
        'unicode-file-info','unicode-directory-info','unicode-missing-info',
        'nul-path-info','malformed-utf8-info','nul-directory-info','malformed-utf8-directory-info'
    ) + $lastReads
} elseif ($Section -eq 'status') {
    $readNames = $firstReads + @(
        'nul-path','unicode-path','malformed-utf8-path','deferred-removal','checked-missing-file',
        'locked-file','checked-locked-file','read-after-refusal','reused-action'
    )
}
$files = "$out/files"
$exe = '_build/bin/ouro-suite-fs-run.exe'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$encoding = [Text.UTF8Encoding]::new($false,$true)
$lf = [char]10
$names = @(
    'empty-zero','binary-exact','binary-high-cap','binary-zero-cap','binary-short-cap',
    'chunk-exact','chunk-short-cap','unicode-path','missing-file','directory',
    'final-reparse','locked-file','empty-path','nul-path','malformed-utf8-path',
    'deferred-action','reused-action','recovery','read-after-refusal',
    'invalid-cap','extra-argument','unknown-source-mode'
)
$large = 'large-short-cap','large-exact'
$size = 32505857
$payload = '464d9d10a98149688041d85b213a1976b6cb7b612afe21316d1ae3d17039371e'
$siblings = [ordered]@{
    pure = '_build/bin/ouro-suite-fs-bounded.exe'
    order = '_build/bin/ouro-suite-fs-order.exe'
    probe = '_build/bin/ouro-suite-fs-probe.exe'
    calls = '_build/bin/ouro-suite-fs-calls.exe'
}

function Confirm-Directory([string]$Path) {
    $dir = Get-Item -LiteralPath $Path -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe directory $Path"
    }
}

function Get-Digest([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function New-InputRecord {
    $images = [ordered]@{}
    foreach ($key in $siblings.Keys) {
        $path = $siblings[$key]
        $images[$key] = [ordered]@{ path = (Get-Item -LiteralPath $path).FullName; sha256 = Get-Digest $path }
    }
    $sources = [ordered]@{}
    foreach ($path in 'tests/fs_bounded_tests.ouro','tests/native_fs_bounded_order_tests.ouro',
                     'tests/native_fs_bounded_probe.ouro','tests/native_fs_bounded_calls.ouro',
                     'tests/native_fs_bounded_run.ouro','tests/native_fs_bounded_large.ouro',
                     'tests/native_fs_bounded_small.ouro','tests/native_fs_bounded_observation.ouro') {
        Lock-ClientFile $locks $path
        $sources[$path] = Get-Digest $path
    }
    $owners = [ordered]@{}
    foreach ($path in 'scripts/fs_read_suite.py','scripts/fs_read_suite_test.py') {
        Lock-ClientFile $locks $path
        $owners[$path] = Get-Digest $path
    }
    $build = [ordered]@{
        source_revision = $env:GITHUB_SHA
        run_id = $env:GITHUB_RUN_ID
        run_attempt = $env:GITHUB_RUN_ATTEMPT
        receipt_sha256 = $env:EXPECTED.ToLowerInvariant()
        supervisor_sha256 = Get-Digest $exe
    }
    if ($build.source_revision -cnotmatch '^[0-9a-f]{40}$' -or
        $build.run_id -cnotmatch '^[1-9][0-9]*$' -or $build.run_attempt -cnotmatch '^[1-9][0-9]*$') {
        throw 'Missing assembly identity'
    }
    [ordered]@{
        kind = 'ouro.fs-bounded-assembly-inputs.v1'
        images = $images
        sources = $sources
        producer = $build
        large_contract = [ordered]@{
            kind = 'ouro.fs-bounded-large-contract.v1'
            bytes = $size
            cases = $large
            owners = $owners
        }
    }
}

function Confirm-Link([string]$Phase) {
    Confirm-Directory $files
    $link = Get-Item -LiteralPath "$files/reparse.bin" -Force
    $target = Get-Item -LiteralPath "$files/reparse-target.bin" -Force
    if ($target.PSIsContainer -or ($target.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $link.PSIsContainer -or $link.LinkType -cne 'SymbolicLink' -or $link.LinkTarget -cne $target.FullName -or
        [Convert]::ToHexString([IO.File]::ReadAllBytes($target.FullName)) -cne '4100FF') {
        throw 'Final symbolic link or target changed'
    }
    $linkInfo = [ordered]@{
        path = $link.FullName
        type = $link.LinkType
        target = $link.LinkTarget
        target_sha256 = Get-Digest $target.FullName
    }
    $text = ($linkInfo | ConvertTo-Json -Compress) + $lf
    [IO.File]::WriteAllText("$out/reparse-$Phase.json",$text,$encoding)
}

function Confirm-LockedInput([IO.FileStream]$Stream) {
    $Stream.Position = 0
    if ($Section -ne 'bounded') {
        $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Stream)).ToLowerInvariant()
        if ($Stream.Length -ne $readLength -or $digest -cne $readDigest) { throw 'Unexpected locked file contents' }
        return
    }
    $bytes = [byte[]]::new(3)
    $Stream.ReadExactly($bytes,0,3)
    if ($Stream.Length -ne 3 -or [Convert]::ToHexString($bytes) -cne '4100FF') { throw 'Unexpected locked file bytes' }
}

function Invoke-Supervisor {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Item -LiteralPath $exe).FullName
    $start.WorkingDirectory = $repo
    $start.ArgumentList.Add("--$Section")
    $start.Environment['PATH'] = ''
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $start
    $stdout = [IO.MemoryStream]::new()
    $stderr = [IO.MemoryStream]::new()
    $state = 0
    $handle = $null
    $started = $false
    $tasks = $null
    try {
        $time = [Diagnostics.Stopwatch]::StartNew()
        $started = $proc.Start()
        if (!$started) { throw 'Failed to launch bounded read supervisor' }
        $proc.StandardInput.Close()
        $tasks = [Threading.Tasks.Task[]]@($proc.StandardOutput.BaseStream.CopyToAsync($stdout),
                                          $proc.StandardError.BaseStream.CopyToAsync($stderr))
        while (!$proc.WaitForExit(20)) {
            if ($time.ElapsedMilliseconds -gt 300000) { throw 'Bounded read supervisor timeout' }
            if ($state -eq 0 -and (Test-Path -LiteralPath "$out/lock-ready")) {
                Confirm-Directory "$out/lock-ready"
                foreach ($id in 'held','done','closed') {
                    if (Test-Path -LiteralPath "$out/lock-$id") { throw "Early lock-$id" }
                }
                Confirm-Directory $files
                $inputFile = if ($Section -ne 'bounded') { 'input.ouro' } else { 'binary.bin' }
                $binary = Get-Item -LiteralPath "$files/$inputFile" -Force
                if ($binary.PSIsContainer -or ($binary.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'Unsafe locked file'
                }
                $handle = [IO.File]::Open($binary.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
                Confirm-LockedInput $handle
                New-Item -ItemType Directory -Path "$out/lock-held" | Out-Null
                $state = 1
            } elseif ($state -eq 1 -and (Test-Path -LiteralPath "$out/lock-done")) {
                Confirm-Directory "$out/lock-done"
                Confirm-Directory "$out/lock-held"
                if (Test-Path -LiteralPath "$out/lock-closed") { throw 'Early lock-closed' }
                Confirm-LockedInput $handle
                $handle.Dispose()
                $handle = $null
                New-Item -ItemType Directory -Path "$out/lock-closed" | Out-Null
                $state = 2
            }
        }
        if (![Threading.Tasks.Task]::WaitAll($tasks,10000)) { throw 'Incomplete bounded read streams' }
        $expected = (-join ($names | ForEach-Object { "FS_BOUNDED_OK $_$lf" })) + "FS_BOUNDED_SUITE: PASS checks=22$lf"
        if ($Section -ne 'bounded') {
            $expected = (-join ($readNames | ForEach-Object { "FS_READ_OK $_$lf" })) + "FS_READ_SUITE: PASS checks=$($readNames.Count)$lf"
        }
        if ($proc.ExitCode -ne 0 -or $state -ne 2 -or $stderr.Length -ne 0 -or
            $time.ElapsedMilliseconds -gt 300000 -or
            !$encoding.GetString($stdout.ToArray()).Equals($expected,[StringComparison]::Ordinal)) {
            throw "Bounded read supervisor failed at lock state $state (exit $($proc.ExitCode))"
        }
    } finally {
        try {
            if ($handle) { $handle.Dispose() }
            if ($started -and !$proc.HasExited) { $proc.Kill($true); $proc.WaitForExit() }
            if ($null -ne $tasks -and ![Threading.Tasks.Task]::WaitAll($tasks,10000)) {
                throw 'Failed to drain bounded worker output'
            }
        } finally {
            [IO.File]::WriteAllBytes("$out.log",$stdout.ToArray())
            [IO.File]::WriteAllBytes("$out.err",$stderr.ToArray())
            $stdout.Dispose()
            $stderr.Dispose()
            $proc.Dispose()
        }
    }
}

function Read-Record([string]$Path) {
    Lock-ClientFile $locks $Path
    $text = $encoding.GetString([IO.File]::ReadAllBytes($Path))
    $text | ConvertFrom-Json -AsHashtable
}

# SHA-256 of the 24 ordered rows in fs_read_suite.bounded_{,large_}case_specs.
# Each UTF-8 row is NUL-separated with one LF. Preserve empty arguments,
# distinguish literal strings from paths, and pin the three digest fields.
function Confirm-CaseInputs($Rows, [string]$FilesPath) {
    $root = (Get-Item -LiteralPath .).FullName
    $sep = [IO.Path]::DirectorySeparatorChar
    $dir = [IO.Path]::GetFullPath($FilesPath,$root) + $sep
    $bin = [IO.Path]::GetFullPath('_build/bin',$root) + $sep
    $ordinal = [StringComparison]::Ordinal
    $lines = [Collections.Generic.List[string]]::new()
    if ($Rows.Count -ne 24) { throw 'Wrong bounded input count' }
    foreach ($row in $Rows) {
        if ($row.name -isnot [string] -or $row.cwd -isnot [string] -or !$row.cwd.Equals($root,$ordinal) -or
            $row.argv -isnot [array] -or $row.argv.Count -lt 1 -or $row.argv[0] -isnot [string] -or
            !$row.argv[0].StartsWith($bin,$ordinal)) { throw 'Invalid bounded argv or cwd' }
        $parts = [Collections.Generic.List[string]]::new()
        $parts.Add($row.name)
        $parts.Add([string]$row.argv.Count)
        $parts.Add($row.argv[0].Substring($bin.Length))
        for ($i=1; $i -lt $row.argv.Count; $i++) {
            $word = $row.argv[$i]
            if ($word -isnot [string]) { throw 'Non-string bounded argument' }
            if ($word.StartsWith($dir,$ordinal)) {
                $parts.Add('p:' + $word.Substring($dir.Length).Replace($sep,[char]'/'))
            } else { $parts.Add('s:' + $word) }
        }
        foreach ($key in 'input_path','input_sha256_before','input_sha256_after','expected_input_sha256_after') {
            if (!$row.Contains($key)) { throw "Missing $key" }
            $field = $row[$key]
            if ($null -eq $field) { $parts.Add('null') }
            elseif ($field -isnot [string]) { throw "Invalid $key" }
            elseif ($key -ceq 'input_path') {
                if (!$field.StartsWith($dir,$ordinal)) { throw "Unexpected bounded input $field" }
                $parts.Add('p:' + $field.Substring($dir.Length).Replace($sep,[char]'/'))
            } else {
                if ($field -cnotmatch '\A[0-9a-f]{64}\z') { throw "Invalid digest for $key" }
                $parts.Add($field)
            }
        }
        if ($parts -match '[\x00\r\n]') { throw 'Invalid bounded field separator' }
        $lines.Add(($parts -join [char]0) + [char]10)
    }
    $bytes = [Text.UTF8Encoding]::new($false,$true).GetBytes((-join $lines))
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne
        '822FB28F41FB8AF0ABEA369ACA80786D7C07E617B252CA831A66C41987149B98') {
        throw 'Unexpected bounded arguments, input paths or input hashes'
    }
    # Open only the pinned paths. For final-reparse this is the regular target.
    foreach ($row in $Rows) {
        if ($null -ne $row.input_path) {
            Lock-ClientFile $locks $row.input_path
            if ((Get-Digest $row.input_path) -cne $row.input_sha256_after) { throw "Changed input for $($row.name)" }
        }
    }
}

function Confirm-Supervisor {
    $tree = Read-Record "$out/supervisor.job.json"
    $app = (Get-Item -LiteralPath $exe).FullName
    foreach ($field in 'exit_code','peak_bytes','elapsed_ms','timeout_ms','memory_mib','cpu_count','stdout_limit','stderr_limit') {
        if ($tree[$field] -isnot [long]) { throw "Invalid supervisor $field" }
    }
    if ($tree.cwd -cne $repo -or $tree.argv.Count -ne 2 -or $tree.argv[0] -cne $app -or
        $tree.argv[1] -cne "--$Section-worker" -or $tree.exit_code -ne 0 -or
        $tree.capture_status -cne 'ok' -or $tree.capture_message -cne '' -or $tree.status -cne 'ok' -or
        $tree.peak_status -cne 'measured' -or $tree.peak_bytes -le 0 -or $tree.peak_bytes -gt 3GB -or
        $tree.elapsed_ms -lt 0 -or $tree.elapsed_ms -gt 300000 -or $tree.timeout_ms -ne 300000 -or
        $tree.memory_mib -ne 3072 -or $tree.cpu_count -ne 1 -or
        $tree.stdout_limit -ne 16777216 -or $tree.stderr_limit -ne 16777216) {
        throw 'Unexpected supervisor Job observation'
    }
    Confirm-Directory "$out/supervisor"
    foreach ($stream in 'stdout','stderr') {
        $raw = "$out/supervisor/$stream.bin"
        Lock-ClientFile $locks $raw
        $copy = if ($stream -eq 'stdout') { "$out.log" } else { "$out.err" }
        if ($tree["${stream}_path"] -cne (Get-Item -LiteralPath $raw).FullName -or
            (Get-Digest $raw) -cne (Get-Digest $copy)) { throw "Supervisor $stream differs" }
    }
}

function Confirm-Results($Receipt) {
    $record = Read-Record "$out/report.json"
    if ($record.kind -cne 'ouro.fs-bounded-runtime.v1' -or $record.complete -isnot [bool] -or !$record.complete -or
        $record.checks.Count -ne 22 -or $record.large_checks.Count -ne 2 -or
        ($record.inputs | ConvertTo-Json -Depth 12 -Compress) -cne ($Receipt | ConvertTo-Json -Depth 12 -Compress)) {
        throw 'Incomplete bounded read report or changed inputs'
    }
    $inventory = ''
    $rows = $record.checks + $record.large_checks
    Confirm-CaseInputs $rows $files
    $order = $names + $large
    foreach ($index in 0..23) {
        $name = $order[$index]
        $row = $rows[$index]
        $job = Read-Record "$out/$name.job.json"
        $big = $index -ge 22
        $folder = if ($big) { "$out/large-raw/$name" } else { "$out/raw/$name" }
        $stdoutLimit = if ($big) { $size } else { 16777216 }
        $driver = if ($name -cin 'nul-path','malformed-utf8-path','deferred-action','reused-action','recovery','unknown-source-mode') {
            'calls'
        } else { 'probe' }
        $words = $row.argv | ConvertTo-Json -Compress -AsArray
        if ($row.name -cne $name -or $row.status -cne 'pass' -or $row.exit -isnot [long] -or
            $row.expected_exit -isnot [long] -or $row.expected_exit -ne $row.exit -or
            $row.argv[0] -cne $Receipt.images[$driver].path -or $row.cwd -cne $repo -or
            $job.cwd.Replace('\','/') -cne $repo.Replace('\','/') -or
            ($job.argv | ConvertTo-Json -Compress -AsArray) -cne $words -or
            $job.exit_code -ne $row.exit -or $job.capture_status -cne 'ok' -or $job.capture_message -cne '' -or
            $job.status -cne 'ok' -or $job.peak_status -cne 'measured' -or
            $job.peak_bytes -le 0 -or $job.peak_bytes -gt 3GB -or $job.elapsed_ms -lt 0 -or
            $job.timeout_ms -ne 30000 -or $job.memory_mib -ne 3072 -or $job.cpu_count -ne 1 -or
            $job.stdout_limit -ne $stdoutLimit -or $job.stderr_limit -ne 16777216) {
            throw "Unexpected process observation for $name"
        }
        foreach ($field in 'exit_code','peak_bytes','elapsed_ms','timeout_ms','memory_mib','cpu_count','stdout_limit','stderr_limit') {
            if ($job[$field] -isnot [long]) { throw "Invalid $field for $name" }
        }
        Confirm-Directory $folder
        $inventory += "$name $driver $($row.exit)"
        foreach ($stream in 'stdout','stderr') {
            $raw = "$folder/$stream.bin"
            Lock-ClientFile $locks $raw
            $file = Get-Item -LiteralPath $raw
            $digest = Get-Digest $raw
            $inventory += " $digest"
            if ($job["${stream}_path"].Replace('\','/') -cne $file.FullName.Replace('\','/')) {
                throw "Wrong $name $stream path"
            }
            if ($big) {
                if ($row["${stream}_path"] -cne $file.FullName -or $row["${stream}_bytes"] -ne $file.Length -or
                    $row["expected_${stream}_bytes"] -ne $file.Length -or
                    $row["${stream}_sha256"] -cne $digest -or $row["expected_${stream}_sha256"] -cne $digest) {
                    throw "Wrong $name $stream commitment"
                }
            } else {
                $hex = [Convert]::ToHexString([IO.File]::ReadAllBytes($file.FullName)).ToLowerInvariant()
                if ($row["${stream}_hex"] -cne $hex -or $row["expected_${stream}_hex"] -cne $hex) {
                    throw "Wrong $name $stream bytes"
                }
            }
        }
        $inventory += $lf
    }
    # For each ordered case in fs_read_suite, hash one LF-terminated row of
    # name, driver, decimal exit code and the SHA-256 of both byte streams.
    $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoding.GetBytes($inventory)))
    if ($actual -cne 'BE27EF3E9D9E404AA1568D2FF3F813BC562F531DC0FB702C8B7DE91C328A0C25' -or
        (Get-Digest "$files/large-binary.bin") -cne $payload) {
        throw 'Unexpected binary read inventory or final large fixture'
    }
}

function Confirm-ReadChild([string] $Name, [string[]] $Words, [int] $Timeout, [int] $Code) {
    $job = Read-Record "$out/$Name.job.json"
    foreach ($field in 'exit_code','peak_bytes','elapsed_ms','timeout_ms','memory_mib','cpu_count','stdout_limit','stderr_limit') {
        if ($job[$field] -isnot [long]) { throw "Invalid $field for $Name" }
    }
    if ($job.cwd -cne $repo -or $job.argv -isnot [array] -or $job.argv.Count -ne $Words.Count + 1 -or
        $job.argv[0] -cne $driver -or $job.exit_code -ne $Code -or $job.capture_status -cne 'ok' -or
        $job.capture_message -cne '' -or $job.status -cne 'ok' -or $job.peak_status -cne 'measured' -or
        $job.peak_bytes -le 0 -or $job.peak_bytes -gt 3GB -or $job.elapsed_ms -lt 0 -or
        $job.timeout_ms -ne $Timeout -or $job.memory_mib -ne 3072 -or $job.cpu_count -ne 1 -or
        $job.stdout_limit -ne 16777216 -or $job.stderr_limit -ne 16777216) {
        throw "Unexpected file read process for $Name"
    }
    for ($i = 0; $i -lt $Words.Count; $i++) {
        if ($job.argv[$i + 1] -isnot [string] -or !$job.argv[$i + 1].Equals($Words[$i],[StringComparison]::Ordinal)) {
            throw "Wrong argument $i for $Name"
        }
    }
    $folder = "$out/raw/$Name"
    Confirm-Directory $folder
    foreach ($stream in 'stdout','stderr') {
        $raw = "$folder/$stream.bin"
        Lock-ClientFile $locks $raw
        $file = Get-Item -LiteralPath $raw
        if ($file.Length -gt 16MB -or $job["${stream}_path"] -cne $file.FullName) { throw "Unexpected $Name $stream" }
    }
}

function Confirm-LiveReads {
    $record = Read-Record "$out/report.json"
    $driver = (Get-Item -LiteralPath $readDriver).FullName
    $drive = $Section -eq 'drive'
    $kind = if ($drive) { 'ouro.fs-read.v1' } else { 'ouro.native-fs-read.v1' }
    if ($record.kind -cne $kind -or $record.complete -isnot [bool] -or !$record.complete -or
        $record.mode -cne $Section -or $record.driver_sha256 -cne (Get-Digest $driver) -or
        $record.checks.Count -ne $readNames.Count) { throw "Incomplete $Section report" }
    Confirm-Directory "$out/raw"
    Confirm-Directory $files
    Confirm-Directory "$files/empty"
    $dir = (Get-Item -LiteralPath "$files/empty").FullName
    $source = (Get-Item -LiteralPath "$files/input.ouro").FullName
    $missing = [IO.Path]::GetFullPath("$files/missing.ouro",$repo)
    Lock-ClientFile $locks $source
    if ((Test-Path -LiteralPath $missing) -or (Get-Digest $source) -cne $readDigest) { throw 'Changed read input' }
    if ($drive) {
        Confirm-ReadChild 'families' @('--strict','--enable-all','--print-families') 30000 0
        $text = $encoding.GetString([IO.File]::ReadAllBytes("$out/raw/families/stdout.bin"))
        if ((Get-Item "$out/raw/families/stderr.bin").Length -or
            $text -cnotmatch '\AANALYZE_FAMILIES families=([a-z_]+(?:,[a-z_]+)*)\r?\n\z') {
            throw 'Invalid analyzer family inventory'
        }
        $families = $Matches[1]
        $list = $families.Split(',')
        if (@($list | Sort-Object -Unique).Count -ne $list.Count) { throw 'Repeated analyzer family' }
        $banner = "ANALYZE_DRIVE files=1 findings=0 rejected=0 families=$families`n"
    } else {
        $words = @('','plain','two words','quote"inside','back\slash','ends\','путь 漢字 🧪')
        $unicodeDir = "$files/каталог 漢字 🧪"
        Confirm-Directory $unicodeDir
        $parentPath = (Get-Item -LiteralPath $unicodeDir).FullName
        $unicode = (Get-Item -LiteralPath "$unicodeDir/путь с пробелами.ouro").FullName
        $absent = [IO.Path]::Combine($parentPath,'absent')
        Lock-ClientFile $locks $unicode
        $utf8 = '756E69636F646520736F75726365006279746573FF0A'
        if ((Test-Path -LiteralPath $absent) -or [Convert]::ToHexString([IO.File]::ReadAllBytes($unicode)) -cne $utf8) {
            throw 'Unexpected Unicode read fixtures'
        }
    }
    for ($index = 0; $index -lt $readNames.Count; $index++) {
        $name = $readNames[$index]
        $row = $record.checks[$index]
        if ($row.name -cne $name -or $row.status -cne 'pass' -or $row.exit -isnot [long]) {
            throw "Unexpected read result for $name"
        }
        $path = $source
        $mode = '--read-file'
        $expected = ''
        $line = ''
        $code = 0
        switch ($name) {
            'empty-file' {}
            'complete-file' { $expected = $readDigest }
            'missing-file' { $path = $missing; $code = 73 }
            'empty-directory' { $path = $dir; $code = 73 }
            'empty-path' { $path = ''; $code = 73 }
            'nul-path' { $mode = '--read-nul-path'; $code = 73 }
            'host-arguments' {
                $mode = '--host-arguments'
                $expected = [Convert]::ToHexString($encoding.GetBytes(($words -join [char]0) + [char]0))
            }
            'unicode-path' { $path = $unicode; $expected = $utf8 }
            'malformed-utf8-path' { $mode = '--read-invalid-utf8-path'; $path = $unicode; $code = 73 }
            'unicode-file-info' { $mode = '--path-info'; $path = $unicode; $line = "exists=1 directory=0`n" }
            'unicode-directory-info' { $mode = '--path-info'; $path = $parentPath; $line = "exists=1 directory=1`n" }
            'unicode-missing-info' { $mode = '--path-info'; $path = $absent; $line = "exists=0 directory=0`n" }
            'nul-path-info' { $mode = '--path-info-nul'; $path = $unicode; $code = 73 }
            'malformed-utf8-info' { $mode = '--path-info-invalid-utf8'; $path = $unicode; $code = 73 }
            'nul-directory-info' { $mode = '--directory-info-nul'; $path = $unicode; $code = 73 }
            'malformed-utf8-directory-info' { $mode = '--directory-info-invalid-utf8'; $path = $unicode; $code = 73 }
            'locked-file' { $code = 73 }
            'read-after-refusal' { $expected = $readDigest }
            default { throw "Unknown case $name" }
        }
        $arguments = @($mode,$path)
        $timeout = if ($mode.StartsWith('--read-',[StringComparison]::Ordinal)) { 90000 } else { 30000 }
        if ($drive) {
            $arguments = @('--strict','--enable-all','--scope',$path)
            if ($code -eq 0) { $line = $banner }
            elseif ($row.exit -le 0) { throw "Analyzer accepted invalid scope $name" }
            else { $code = $row.exit }
        } elseif ($mode -eq '--host-arguments') { $arguments = @($mode) + $words }
        if ($row.exit -ne $code) { throw "Wrong exit for $name" }
        Confirm-ReadChild $name $arguments $timeout $code
        $output = "$out/raw/$name/stdout.bin"
        $errors = (Get-Item -LiteralPath "$out/raw/$name/stderr.bin").Length
        if ($drive -and $code -ne 0) {
            if (!$errors -or [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($output)).Contains('ANALYZE_DRIVE ')) {
                throw "False completion for $name"
            }
        } elseif ($errors) { throw "Unexpected stderr for $name" }
        elseif ($line) {
            $actual = $encoding.GetString([IO.File]::ReadAllBytes($output)).Replace("`r`n","`n")
            if (!$actual.Equals($line,[StringComparison]::Ordinal)) { throw "Wrong result for $name" }
        } elseif ($expected -ceq $readDigest) {
            if ((Get-Item $output).Length -ne 8MB -or (Get-Digest $output) -cne $expected) {
                throw "Wrong binary contents for $name"
            }
        } elseif ([Convert]::ToHexString([IO.File]::ReadAllBytes($output)) -cne $expected) {
            throw "Wrong raw stream for $name"
        }
    }
}

function Confirm-ReadStatus {
    $record = Read-Record "$out/report.json"
    $driver = (Get-Item -LiteralPath $readDriver).FullName
    if ($record.kind -cne 'ouro.fs-read.v1' -or $record.complete -isnot [bool] -or !$record.complete -or
        $record.mode -cne 'status' -or $record.driver_sha256 -cne (Get-Digest $driver) -or
        $record.checks.Count -ne 14) { throw 'Incomplete file status report' }
    Confirm-Directory "$out/raw"
    Confirm-Directory $files
    $source = (Get-Item -LiteralPath "$files/input.ouro").FullName
    $unicode = (Get-Item -LiteralPath "$files/каталог 漢字 🧪/путь пробелы.ouro").FullName
    $missing = [IO.Path]::GetFullPath("$files/missing.ouro",$repo)
    $deferred = [IO.Path]::GetFullPath("$files/deferred.bin",$repo)
    Confirm-Directory "$files/empty"
    $dir = (Get-Item -LiteralPath "$files/empty").FullName
    if ((Test-Path -LiteralPath $deferred) -or (Test-Path -LiteralPath $missing)) { throw 'Unexpected file after refusal' }
    $utf8 = '756E69636F646520736F75726365006279746573FF0A'
    $reuse = '4100FF800A0D5A'
    Lock-ClientFile $locks $source
    Lock-ClientFile $locks $unicode
    if ([Convert]::ToHexString([IO.File]::ReadAllBytes($source)) -cne $reuse -or
        [Convert]::ToHexString([IO.File]::ReadAllBytes($unicode)) -cne $utf8) { throw 'Changed file status input' }
    for ($i=0; $i -lt 14; $i++) {
        $row = $record.checks[$i]
        $name = $readNames[$i]
        $mode = '--read-status'
        $path = $source
        $code = 1
        $expected = ''
        $diagnostic = ''
        switch ($name) {
            'empty-file' { $code = 0 }
            'complete-file' { $code = 0; $expected = $readDigest }
            'missing-file' { $path = $missing }
            'empty-directory' { $path = $dir }
            'empty-path' { $code = 73; $path = '' }
            'nul-path' { $code = 73; $mode = '--read-status-nul-path' }
            'unicode-path' { $code = 0; $path = $unicode; $expected = $utf8 }
            'malformed-utf8-path' { $code = 73; $mode = '--read-status-invalid-utf8-path'; $path = $unicode }
            'deferred-removal' { $path = $deferred; $mode = '--read-deferred-status' }
            'checked-missing-file' { $path = $missing; $mode = '--read-checked'; $diagnostic = "path not found: $missing" }
            'locked-file' {}
            'checked-locked-file' { $mode = '--read-checked'; $diagnostic = "filesystem read OS status=32 failed: $source" }
            'read-after-refusal' { $code = 0; $expected = $readDigest }
            'reused-action' { $code = 0; $mode = '--read-reuse-status'; $expected = $reuse }
            default { throw "Unknown case $name" }
        }
        $timeout = if ($mode.StartsWith('--read-status',[StringComparison]::Ordinal)) { 90000 } else { 30000 }
        if ($row.name -cne $name -or $row.status -cne 'pass' -or $row.exit -isnot [long] -or $row.exit -ne $code) {
            throw "Unexpected file read process for $name"
        }
        Confirm-ReadChild $name @($mode,$path) $timeout $code
        $folder = "$out/raw/$name"
        $output = "$folder/stdout.bin"
        if ($expected -ceq $readDigest) {
            if ((Get-Item -LiteralPath $output).Length -ne 8MB -or (Get-Digest $output) -cne $readDigest) {
                throw "Incorrect file contents for $name"
            }
        } elseif ([Convert]::ToHexString([IO.File]::ReadAllBytes($output)) -cne $expected) {
            throw "Wrong file status output for $name"
        }
        $errors = [IO.File]::ReadAllBytes("$folder/stderr.bin")
        if ($code -eq 0 -and $errors.Length) { throw "Unexpected file status stderr for $name" }
        if ($code -eq 1) {
            $body = if ($diagnostic) { [Regex]::Escape($diagnostic) } else { 'read OS status=[1-9][0-9]*' }
            if ($encoding.GetString($errors) -cnotmatch ('\A' + $body + '\r?\n\z')) {
                throw "Unexpected file status diagnostic for $name"
            }
        }
    }
}

try {
    foreach ($dir in '_build','_build/results','_build/bin') { Confirm-Directory $dir }
    if (!(Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }
    Confirm-Directory $parent
    foreach ($path in $out,"$out.log","$out.err") {
        if (Test-Path -LiteralPath $path) { throw "Stale workspace $path" }
    }
    $programs = if ($Section -ne 'bounded') { $exe,$readDriver } else { @($exe) + @($siblings.Values) }
    Confirm-ClientInputs $locks $programs 'tests/native_anvil_process.ouro'
    if ($Section -ne 'bounded') {
        $owners = 'tests/native_fs_bounded_run.ouro','tests/native_fs_read.ouro','scripts/fs_read_suite.py'
        $owners += switch ($Section) {
            'status' { 'tests/native_fs_status.ouro','tests/native_managed/source_file_read_status.ouro' }
            'native-raw' { 'tests/native_fs_live.ouro','tests/native_managed/source_file_read_raw.ouro' }
            'drive' { 'tests/native_fs_live.ouro','tools/analyze/drive_main.ouro' }
        }
        foreach ($owner in $owners) { Lock-ClientFile $locks $owner }
        New-Item -ItemType Directory -Path $out | Out-Null
        Invoke-Supervisor
        foreach ($phase in 'ready','held','done','closed') { Confirm-Directory "$out/lock-$phase" }
        Confirm-ClientInputs $locks $programs 'tests/native_anvil_process.ouro'
        Confirm-Supervisor
        if ($Section -eq 'status') { Confirm-ReadStatus } else { Confirm-LiveReads }
        Write-Host "Verified $($readNames.Count) Windows $Section observations"
        return
    }
    $receipt = New-InputRecord
    New-Item -ItemType Directory -Path $out | Out-Null
    New-Item -ItemType Directory -Path $files | Out-Null
    [IO.File]::WriteAllText("$out/inputs.json",($receipt | ConvertTo-Json -Depth 12 -Compress) + $lf,$encoding)
    Lock-ClientFile $locks "$out/inputs.json"
    $before = Get-Digest "$out/inputs.json"
    $target = [IO.Path]::GetFullPath("$files/reparse-target.bin",$repo)
    [IO.File]::WriteAllBytes($target,[byte[]]@(65,0,255))
    New-Item -ItemType SymbolicLink -Path "$files/reparse.bin" -Target $target | Out-Null
    Confirm-Link 'before'
    try { Invoke-Supervisor } finally { Confirm-Link 'after' }
    if ((Get-Digest "$out/reparse-before.json") -cne (Get-Digest "$out/reparse-after.json")) {
        throw 'Link changed during supervisor run'
    }
    foreach ($phase in 'ready','held','done','closed') { Confirm-Directory "$out/lock-$phase" }
    Confirm-ClientInputs $locks $programs 'tests/native_anvil_process.ouro'
    if ((Get-Digest "$out/inputs.json") -cne $before) { throw 'Input binding changed' }
    Confirm-Supervisor
    Confirm-Results $receipt
    Write-Host 'Verified 22 bounded reads and two large binary cases'
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
