# Exercise the public read-only verifier against the checkout and a
# self-consistent set of receipts naming a different source.
param(
    [Parameter(Mandatory)][string]$Coil,
    [Parameter(Mandatory)][string]$Git,
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][string]$Revision,
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][int]$Count
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/native-client-inputs.ps1"
$encoding = [Text.UTF8Encoding]::new($false,$true)
$lf = [char]10
$report = 'release-package-report.json'
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Confirm-Replay([string]$Root, [string]$Pin, [string]$Label, [string]$ErrorText) {
    $words = 'toolchain','release-check','--hosted','--verify-source',$Pin,'--git',$Git,'--out',$Root
    $ok = $ErrorText.Length -eq 0
    $status = if ($ok) { 0 } else { 1 }
    $outText = if ($ok) { "NATIVE_RELEASE_SOURCE_OK revision=$Pin files=$Count$lf" } else { '' }
    $errText = if ($ok) { '' } else { "release package: $ErrorText$lf" }
    & "$PSScriptRoot/native-streams.ps1" -Program $Coil -Words $words -Log "$Directory-$Label" `
        -ExitCode $status -StdoutText $outText -StderrText $errText
    if (@(Get-ChildItem -LiteralPath $Root -Force).Count -ne 3) { throw 'Replay altered the inventory' }
}

try {
    foreach ($file in $Manifest,$report,'SHA256SUMS') { Lock-ClientFile $locks "$Directory/$file" }
    Confirm-Replay $Directory $Revision 'replay' ''
    Confirm-Replay $Directory ('0' * $Revision.Length) 'wrong-revision' 'expected a clean checkout at the supplied revision'

    $copy = "$Directory-other"
    New-Item -ItemType Directory -Path $copy | Out-Null
    $original = 'tests/native_managed/source_capture_environment.ouro'
    $other = 'tests/native_managed/source_capture_environmenx.ouro'
    $source = [IO.File]::ReadAllText("$Directory/$Manifest",$encoding)
    if (!$source.Contains('"' + $original + '"') -or (Test-Path -LiteralPath $other)) {
        throw 'Missing release replay fixture or occupied substitute'
    }
    $changed = $source.Replace('"' + $original + '"','"' + $other + '"')
    if ($source.Length -ne $changed.Length -or ($changed | ConvertFrom-Json).files.Count -ne $Count) {
        throw 'Replay fixture changed the size or count'
    }
    $receipt = [IO.File]::ReadAllText("$Directory/$report",$encoding).Replace($Directory,$copy)
    if (($receipt | ConvertFrom-Json).out -cne $copy) { throw 'Wrong output directory in copied receipt' }
    [IO.File]::WriteAllText("$copy/$Manifest",$changed,$encoding)
    [IO.File]::WriteAllText("$copy/$report",$receipt,$encoding)
    $sums = foreach ($file in $Manifest,$report) {
        (Get-FileHash -LiteralPath "$copy/$file").Hash.ToLowerInvariant() + "  $file$lf"
    }
    [IO.File]::WriteAllText("$copy/SHA256SUMS",($sums -join ''),$encoding)
    foreach ($file in $Manifest,$report,'SHA256SUMS') { Lock-ClientFile $locks "$copy/$file" }
    Confirm-Replay $copy $Revision 'wrong-source' "release replay mismatch: $Manifest"
    Write-Host "Verified $Count release source names and rejected both mismatches"
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
