# Observe the same rename before and after releasing a read-only sharing lock.
# The probe claims its own fixed leaf in the existing results directory.
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
$program = "$root/_build/bin/ouro-suite-platform.exe"
$work = "$root/_build/results"
$folder = "$work/rename-locked"
$source = "$folder/stage 雪.bin"
$target = "$folder/installed 😀.bin"
$utf8 = [Text.UTF8Encoding]::new($false, $true)

function Assert-RenamePath([string]$Path, [bool]$Directory) {
    $attributes = [IO.File]::GetAttributes($Path)
    if ($attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or
        $attributes.HasFlag([IO.FileAttributes]::Directory) -ne $Directory) {
        throw "Unexpected rename probe path $Path"
    }
}

function Assert-RenameBytes([string]$Path, [string]$Text) {
    Assert-RenamePath $Path $false
    $expected = $utf8.GetBytes($Text)
    if ([IO.FileInfo]::new($Path).Length -ne $expected.Length -or
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path)) -cne [Convert]::ToBase64String($expected)) {
        throw "Unexpected rename probe bytes at $Path"
    }
}

function Assert-RenameFiles([bool]$Published) {
    Assert-RenamePath $folder $true
    $count = if ($Published) { 1 } else { 2 }
    if ([IO.Directory]::GetFileSystemEntries($folder).Length -ne $count) { throw 'Wrong rename file inventory' }
    if ($Published) {
        Assert-RenameBytes $target 'new source'
    } else {
        Assert-RenameBytes $source 'new source'
        Assert-RenameBytes $target 'old target'
    }
}

function Get-RenameTimeLeft {
    $remaining = 30000 - $clock.ElapsedMilliseconds
    if ($remaining -le 0) { throw 'Rename probe timed out' }
    return [int]$remaining
}

function Assert-RenameText([IO.Stream]$Pipe, [string]$Text) {
    $expected = $utf8.GetBytes($Text)
    $bytes = [byte[]]::new($expected.Length)
    $read = $Pipe.ReadExactlyAsync($bytes, 0, $bytes.Length).AsTask()
    if (!$read.Wait((Get-RenameTimeLeft)) -or
        [Convert]::ToBase64String($bytes) -cne [Convert]::ToBase64String($expected)) {
        throw "Missing or unexpected rename output, expected $Text"
    }
}

function Send-RenameToken([IO.Stream]$Pipe, [string]$Token) {
    if (!$Pipe.WriteAsync($utf8.GetBytes($Token), 0, 1).Wait((Get-RenameTimeLeft)) -or
        !$Pipe.FlushAsync().Wait((Get-RenameTimeLeft))) { throw 'Rename handshake timed out' }
}

function Invoke-RenameProbe([string[]]$Words, [switch]$Usage) {
    if ([IO.Directory]::GetFileSystemEntries($work, 'rename-locked').Length) { throw 'Rename output already exists' }
    $start = [Diagnostics.ProcessStartInfo]::new($program)
    $start.WorkingDirectory = $work
    $start.UseShellExecute = $false
    $start.Environment['PATH'] = ''
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($word in $Words) { $start.ArgumentList.Add($word) }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $child = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $child.StandardOutput.BaseStream
        $stderr = $child.StandardError.BaseStream
        $exit = if ($Usage) { 2 } else { 0 }
        if ($Usage) {
            Assert-RenameText $stderr "usage: native-platform-suite --out NEW_DIR`n"
        } else {
            $stdin = $child.StandardInput.BaseStream
            Assert-RenameText $stdout "NATIVE_RENAME_LOCK_READY`n"
            Assert-RenameFiles $false
            $lock = [IO.File]::Open($target, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            try {
                Send-RenameToken $stdin 'L'
                Assert-RenameText $stdout "NATIVE_RENAME_LOCK_REFUSED`n"
                Assert-RenameFiles $false
            } finally {
                $lock.Dispose()
            }
            Send-RenameToken $stdin 'U'
            Assert-RenameText $stdout "NATIVE_RENAME_LOCK_RECOVERED`n"
        }
        if (!$child.WaitForExit((Get-RenameTimeLeft)) -or $child.ExitCode -ne $exit) {
            throw 'Unexpected rename exit or timeout'
        }
        foreach ($pipe in $stdout, $stderr) {
            $tail = $pipe.ReadAsync([byte[]]::new(1), 0, 1)
            if (!$tail.Wait((Get-RenameTimeLeft)) -or $tail.Result -ne 0) { throw 'Extra rename stream output' }
        }
        if (!$Usage) { Assert-RenameFiles $true }
    } finally {
        try {
            if (!$child.HasExited) {
                $child.Kill($true)
                if (!$child.WaitForExit(5000)) { throw 'Cannot stop the rename probe' }
            }
        } finally {
            $child.Dispose()
        }
    }
}

foreach ($path in "$root/_build", "$root/_build/bin", $work) { Assert-RenamePath $path $true }
Assert-RenamePath $program $false
$digest = (Get-FileHash -LiteralPath $program).Hash
$words = '--rename-guard', 'rename-locked', 'target', 'locked'
Invoke-RenameProbe -Words $words[0..2] -Usage
Invoke-RenameProbe -Words ($words + 'extra') -Usage
Invoke-RenameProbe -Words @('--rename-guard', 'other', 'target', 'locked') -Usage
Invoke-RenameProbe -Words $words
if ((Get-FileHash -LiteralPath $program).Hash -cne $digest) { throw 'Rename image changed' }
Write-Host 'NATIVE_RENAME_LOCK_OK'
