# Independent byte oracle for the 23 payloads in fs_read_suite.stdin_cases
# and the four bytes fed by ungetc in the C observer.
function Get-SourceStdinCases {
    $reused = [byte[]](65,0,66,67,68,69,70,71,49,50,51,52,53,54,55,56)
    $cases = [ordered]@{
        'single-header' = [byte[]](0,13,10,255)
        'empty-eof' = [byte[]]::new(0)
        'short-eof' = [byte[]](0,65,255,13,10,26,90)
        'second-short-eof' = [byte[]](49,50,51,52,53,54,55,56,120,0,255)
        'deferred-reuse' = $reused
        'all-nul' = [byte[]]::new(16)
        'binary-controls' = [byte[]](0,255,128,13,10,26,0,65,66,0,67,255,13,10,128,90)
        'bounded-prefix' = [byte[]]($reused + @(0,101,120,99,101,115,115))
    }
    for ($i=0; $i -lt 16; $i++) {
        $cases[('byte-values-{0:D2}' -f $i)] = [byte[]](($i*16)..($i*16+15))
    }
    return $cases
}

function Confirm-StdinBytes([string]$File, [byte[]]$Expected) {
    $actual = [IO.File]::ReadAllBytes($File)
    if (![Linq.Enumerable]::SequenceEqual[byte]($actual,$Expected)) {
        throw "Unexpected stdin observer bytes in $File"
    }
}

function Confirm-SourceStdin([string]$Directory, [string]$ChildPath, [Collections.Generic.List[IO.FileStream]]$Handles) {
    Confirm-LawDirectory $Directory
    $work = "$Directory/unrelated cwd 雪"
    Confirm-LawDirectory $work
    $cwd = (Get-Item -LiteralPath $work).FullName.Replace('\','/')
    $image = (Get-Item -LiteralPath $ChildPath).FullName.Replace('\','/')
    $cases = Get-SourceStdinCases
    if ($cases.Count -ne 24 -or @(Get-ChildItem -LiteralPath $Directory -Force).Count -ne 97 -or
        @(Get-ChildItem -LiteralPath $work -Force).Count -ne 0) { throw 'Incorrect stdin inventory' }
    foreach ($case in $cases.Keys) {
        $prefix = "$Directory/$case"
        foreach ($suffix in 'in','out','err','json') { Lock-ClientFile $Handles "$prefix.$suffix" }
        $bytes = $cases[$case]
        Confirm-StdinBytes "$prefix.in" $bytes
        if ($bytes.Length -gt 16) { $bytes = [byte[]]$bytes[0..15] }
        Confirm-StdinBytes "$prefix.out" $bytes
        Confirm-StdinBytes "$prefix.err" ([byte[]]::new(0))
        $document = [Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText("$prefix.json",$encoding))
        try {
            $row = $document.RootElement
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($field in $row.EnumerateObject()) {
                if (!$seen.Add($field.Name)) { throw "Duplicate field in $prefix" }
            }
            $strings = @{ capture_status='ok'; capture_message=''; status='ok'; peak_status='measured' }
            foreach ($key in $strings.Keys) {
                if (!$strings[$key].Equals($row.GetProperty($key).GetString(),[StringComparison]::Ordinal)) {
                    throw "Incorrect $key in $prefix"
                }
            }
            $limits = @{ exit_code=0; timeout_ms=10000; memory_mib=3072; cpu_count=1; stdout_limit=16; stderr_limit=16 }
            foreach ($key in $limits.Keys) {
                if ($row.GetProperty($key).GetInt64() -ne $limits[$key]) { throw "Incorrect $key in $prefix" }
            }
            $peak = $row.GetProperty('peak_bytes').GetInt64()
            $arguments = $row.GetProperty('argv')
            $flag = if ($case -ceq 'single-header') { '--stdin-header' } else { '--stdin-bytes' }
            if ($seen.Count -ne 14 -or $peak -le 0 -or $peak -gt 3GB -or $row.GetProperty('elapsed_ms').GetInt64() -lt 0 -or
                !$row.GetProperty('cwd').GetString().Replace('\','/').Equals($cwd,[StringComparison]::OrdinalIgnoreCase) -or
                $arguments.GetArrayLength() -ne 2 -or
                !$arguments[0].GetString().Replace('\','/').Equals($image,[StringComparison]::OrdinalIgnoreCase) -or
                !$arguments[1].GetString().Equals($flag,[StringComparison]::Ordinal)) {
                throw "Incorrect stdin process observation in $prefix"
            }
        } finally { $document.Dispose() }
    }
}
