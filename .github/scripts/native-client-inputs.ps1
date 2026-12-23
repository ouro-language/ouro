# Hold the read handles until the caller has checked the result. Both the
# policy and the worker images must stay unchanged during native execution.
function Lock-ClientFile([Collections.Generic.List[IO.FileStream]] $Locks, [string] $File) {
    $item = Get-Item -LiteralPath $File -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe client input $File"
    }
    $Locks.Add([IO.File]::OpenRead($item.FullName))
}

function Confirm-ClientInputs([Collections.Generic.List[IO.FileStream]] $Locks, [string[]] $Programs, [string] $Policy) {
    $receipt = '_build/receipts.json'
    foreach ($file in $Programs + @($Policy, $receipt)) { Lock-ClientFile $Locks $file }
    if ((Get-FileHash $receipt).Hash -cne $env:EXPECTED) { throw 'Assembly receipt changed' }
    $images = Get-Content $receipt -Raw | ConvertFrom-Json
    foreach ($file in $Programs) {
        $rows = @($images | Where-Object { $_.path.Replace('\','/') -ceq $file })
        if ($rows.Count -ne 1 -or $rows[0].hash -cne (Get-FileHash $file).Hash) {
            throw "Missing or changed client image $file"
        }
    }
}
