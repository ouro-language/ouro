# Run from the checkout root, after installation and before PATH is cleared.
[CmdletBinding()]
param(
    [string]$Program = '_build/bin/ouro-suite-package-cli.exe',
    [string]$Git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
)
$ErrorActionPreference = 'Stop'
$case = '_build/results/selection'
$tree = "$case/tree"
$linked = [IO.Path]::GetFullPath("$tree/linked")
$outside = [IO.Path]::GetFullPath("$case/outside")
$streams = Join-Path $PSScriptRoot 'native-streams.ps1'
function Test-Selection([string]$name, [string]$verb, [string]$marker) {
    $words = @("--$verb", $case)
    if ($verb -ne 'selection-fixture') { $words += @('--git', $Git) }
    if ($marker) {
        & $streams -Program $Program -Log "$case-$name" -Words $words -ExitCode 0 -StderrText '' -StdoutText "NATIVE_RELEASE_${marker}_OK`n"
    } else {
        & $streams -Program $Program -Log "$case-$name" -Words $words -ExitCode 1 -StderrText "release selection: unexpected linked directory kind`n"
    }
}

foreach ($var in 'GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY','GIT_CONFIG_COUNT','GIT_TEMPLATE_DIR') {
    if ([Environment]::GetEnvironmentVariable($var)) { throw "Unexpected Git environment variable $var" }
}
$env:PATH = ''
Test-Selection 'make' 'selection-fixture' 'SELECTION_FIXTURE'
& $Git -C $tree init --quiet
if ($LASTEXITCODE -ne 0) { throw 'Cannot create private Git index' }
& $Git -C $tree -c core.autocrlf=false -c core.fsmonitor=false add -- tracked.txt linked/secret.txt
if ($LASTEXITCODE -ne 0) { throw 'Cannot index release fixture files' }
# Keep the tracked child and ignore a possible untracked directory alias.
[IO.Directory]::CreateDirectory([IO.Path]::GetFullPath("$tree/.git/info")) | Out-Null
[IO.File]::WriteAllText([IO.Path]::GetFullPath("$tree/.git/info/exclude"), "/linked`n", [Text.UTF8Encoding]::new($false))
$known = @(& $Git -C $tree -c core.fsmonitor=false ls-files --cached)
if ($LASTEXITCODE -ne 0 -or ($known -join '|') -cne 'linked/secret.txt|tracked.txt') { throw 'Fixture index differs' }
$other = @(& $Git -C $tree -c core.fsmonitor=false ls-files --others --exclude-standard -- untracked.txt)
if ($LASTEXITCODE -ne 0 -or $other.Count -ne 1 -or $other[0] -cne 'untracked.txt') { throw 'Missing untracked file' }
Test-Selection 'before' 'verify-selection' 'SELECTION'
Test-Selection 'ordinary-is-not-a-junction' 'verify-junction' ''
[IO.Directory]::Move($linked, $outside)
$created = $false
try {
    $null = New-Item -ItemType Junction -Path $linked -Target $outside
    $created = $true
    $entry = Get-Item -LiteralPath $linked -Force
    if ($entry.LinkType -ne 'Junction' -or [IO.Path]::GetFullPath([string]$entry.LinkTarget) -ine $outside) {
        throw 'Unexpected release junction'
    }
    Test-Selection 'refusals' 'verify-junction' 'JUNCTION'
    Test-Selection 'junction-is-not-ordinary' 'verify-selection' ''
    $output = "$case/blocked"
    $compiler = '_build/results/packaging/ouro1-windows'
    if (!(Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'Missing Windows compiler fixture' }
    $pack = @('pack-pair', '--root', $tree, '--manifest', "$case/source.txt", '--platform', 'windows',
              '--compiler', $compiler, '--out', $output)
    & $streams -Program '_build/bin/ouro-release-archive.exe' -Log "$case-write" -Words $pack -ExitCode 1 `
        -StderrText "release-archive: missing or unsafe parent: $tree/linked`n"
    if ((Test-Path -LiteralPath $output) -or (Test-Path -LiteralPath "$output.staging")) {
        throw 'The refused package created output'
    }
} finally {
    if ($created) { [IO.Directory]::Delete($linked) }
    [IO.Directory]::Move($outside, $linked)
}
Test-Selection 'after' 'verify-selection' 'SELECTION'
