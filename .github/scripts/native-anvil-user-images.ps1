# The live job exports only hashes of known files. The replay job opens
# these same fixed paths and reconstructs the complete receipt.
function Get-AnvilUserReceipt([string] $Folder, [bool] $Live) {
    $dir = "$Folder/run/surface/recipes/6/cases/surface-1-user_test_runner"
    if ($Live) { Confirm-Folder "$dir/empty" 0 }
    Confirm-Folder "$dir/runner-bin" 2
    Confirm-Folder "$dir/_build" 1
    Confirm-Folder "$dir/_build/ouro_test" 2
    $images = [ordered]@{}
    foreach ($name in 'success.exe','failure.exe','runner-bin/success_test.exe','runner-bin/failure_test.exe',
                      '_build/ouro_test/success_test.exe','_build/ouro_test/failure_test.exe') {
        $path = "$dir/$name"
        if ($Live) { Lock-ClientFile $locks $path }
        $bytes = [IO.File]::ReadAllBytes($path)
        if ($bytes.Length -lt 64 -or [BitConverter]::ToUInt16($bytes,0) -ne 0x5a4d) {
            throw "Invalid user test image $name"
        }
        $pe = [BitConverter]::ToUInt32($bytes,60)
        if ($pe -lt 64 -or $pe -gt $bytes.Length - 264 -or
            [BitConverter]::ToUInt32($bytes,$pe) -ne 0x4550 -or
            [BitConverter]::ToUInt16($bytes,$pe + 4) -ne 0x8664 -or
            [BitConverter]::ToUInt16($bytes,$pe + 24) -ne 0x20b) {
            throw "Wrong user test PE format $name"
        }
        $images[$name] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    }
    $receipt = [ordered]@{ empty = $true; images = $images }
    (ConvertTo-Json -InputObject $receipt -Compress -Depth 3) + "`n"
}
