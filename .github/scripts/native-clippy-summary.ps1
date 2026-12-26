# The caller supplies the same authorized receipt and checkout to all four
# jobs. The native executable owns the phase order, timing and verdict.
param(
    [Parameter(Mandatory, Position=0)]
    [ValidateSet('Begin','Start','Stop','Pass','Fail','Collect','SelfTest')]
    [string] $Operation,
    [Parameter(Position=1)][string] $Name,
    [string] $Revision = $env:GITHUB_SHA,
    [string] $Expected = $env:EXPECTED
)
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-clippy-summary.exe'
$receipt = '_build/receipts.json'
$manifest = 'quality/fixtures/clippy_grade/manifest.json'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$files = @($program, $receipt, $manifest)
if ($Operation -eq 'Collect') {
    foreach ($group in 'quality','firewall','precision','clippy') {
        foreach ($suffix in '.sealed','.sealed.sha256') {
            $file = "_build/results/clippy-$group.phases$suffix"
            if (Test-Path -LiteralPath $file) { $files += $file }
        }
    }
}
try {
    foreach ($file in $files) {
        $item = Get-Item -LiteralPath $file -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe summary input $file"
        }
        $locks.Add([IO.File]::OpenRead($item.FullName))
    }
    if ((Get-FileHash $receipt).Hash -cne $Expected) { throw 'Clippy assembly receipt changed' }
    $rows = @(Get-Content $receipt -Raw | ConvertFrom-Json | ForEach-Object { $_ } |
        Where-Object { $_.path.Replace('\','/') -ceq $program })
    if ($rows.Count -ne 1 -or $rows[0].hash -cne (Get-FileHash $program).Hash) {
        throw 'Missing or changed Clippy summary image'
    }
    $env:PATH = ''
    $action = '--' + $Operation.ToLowerInvariant()
    $binding = @($Revision, $Expected.ToLowerInvariant(), (Get-FileHash $manifest).Hash.ToLowerInvariant())
    if ($Operation -eq 'SelfTest') {
        ./.github/scripts/native-streams.ps1 -Program $program -Log '_build/results/clippy-summary-test' `
            -Words @('--self-test') -ExitCode 0 -StderrText '' `
            -StdoutText "NATIVE_CLIPPY_SUMMARY_SELFTEST: PASS groups=4 phases=18`n"
        return
    }
    if ($Operation -eq 'Collect') { & $program $action @binding }
    elseif ($Operation -in 'Start','Stop') { & $program $action $Name }
    else { & $program $action $Name @binding }
    if ($LASTEXITCODE -ne 0) { throw "Clippy $Operation $Name failed" }
    if ($Operation -eq 'Begin') { $env:OURO_CLIPPY_TIMING = $Name }
    if ($Operation -in 'Pass','Fail') { $env:OURO_CLIPPY_TIMING = '' }
    if ($Operation -eq 'Fail') { throw "Clippy $Name failed" }
} finally {
    foreach ($lock in $locks) { $lock.Dispose() }
}
