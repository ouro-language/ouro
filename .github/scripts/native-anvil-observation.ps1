# Validate each captured process against its expected command and raw streams.
function Confirm-Folder([string] $Folder, [int] $Count) {
    $dir = Get-Item -LiteralPath $Folder -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        @(Get-ChildItem -LiteralPath $Folder -Force).Count -ne $Count) {
        throw "Unexpected directory contents in $Folder"
    }
    foreach ($item in Get-ChildItem -LiteralPath $Folder -Force) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked item in $Folder" }
    }
}

function Confirm-Bytes([string] $File, [AllowEmptyString()][string] $Text) {
    $raw = [IO.File]::ReadAllBytes($File)
    if ([Convert]::ToBase64String($raw) -cne [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))) {
        throw "Unexpected bytes in $File"
    }
}

function Confirm-Observation($Dir, $Cwd, $Name, [string[]] $Words, [int] $Code, [int] $Entries = 3) {
    return Confirm-ObservationWithin $Dir $Cwd $Name $Words $Code $Entries 20000
}

function Confirm-ObservationWithin($Dir, $Cwd, $Name, [string[]] $Words, [int] $Code,
    [int] $Entries, [ValidateSet(20000,60000,120000,180000,900000)][int] $TimeoutMs) {
    Confirm-Folder $Dir $Entries
    $info = Get-Content -LiteralPath "$Dir/observation.json" -Raw | ConvertFrom-Json -AsHashtable
    foreach ($field in 'exit_code','elapsed_ms','timeout_ms','memory_mib','cpu_count','stdout_limit','stderr_limit','peak_bytes') {
        if ($info[$field] -isnot [long]) { throw "Invalid $field for $Name" }
    }
    if ($info.case -cne $Name -or $info.pass -isnot [bool] -or !$info.pass -or $info.failure -cne '' -or
        $info.argv -isnot [array] -or $info.argv.Count -ne $Words.Count -or
        $info.cwd.Replace('\','/') -ine $Cwd.Replace('\','/') -or $info.exit_code -ne $Code -or
        $info.status -cne 'ok' -or $info.capture_status -cne 'ok' -or $info.capture_message -cne '' -or
        $info.timeout_ms -ne $TimeoutMs -or $info.memory_mib -ne 2048 -or $info.cpu_count -ne 1 -or
        $info.stdout_limit -ne 16777216 -or $info.stderr_limit -ne 16777216 -or
        $info.elapsed_ms -lt 0 -or $info.peak_status -cne 'measured' -or
        $info.peak_bytes -le 0 -or $info.peak_bytes -gt 2GB -or
        $info.stdout -isnot [string] -or $info.stderr -isnot [string]) {
        throw "Unexpected process observation for $Name"
    }
    for ($i = 0; $i -lt $Words.Count; $i++) {
        $word = $info.argv[$i]
        if ($word -isnot [string]) { throw "Invalid argument $i for $Name" }
        if ([IO.Path]::IsPathFullyQualified($Words[$i])) {
            if (![string]::Equals($word.Replace('\','/'), $Words[$i].Replace('\','/'), [StringComparison]::OrdinalIgnoreCase)) {
                throw "Wrong argument path $i for $Name"
            }
        } elseif ($word -cne $Words[$i]) { throw "Wrong argument $i for $Name" }
    }
    Confirm-Bytes "$Dir/stdout.bin" $info.stdout
    Confirm-Bytes "$Dir/stderr.bin" $info.stderr
    return $info
}
