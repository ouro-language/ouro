# The three external-process examples call echo and sh by literal name.
# Only their working directory contains the commands. Neither the compiler
# nor the other samples need these programs on PATH.
$ErrorActionPreference = 'Stop'
$root = (Get-Item -LiteralPath .).FullName
$stage = Join-Path $root '_build/bin/sample-commands'
$git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
$exec = & $git --exec-path
if ($LASTEXITCODE -ne 0 -or ![IO.Path]::IsPathFullyQualified($exec)) {
    throw 'Cannot locate the Git for Windows installation'
}
$install = [IO.Directory]::GetParent($exec).Parent.Parent.FullName
$bins = @((Join-Path $install 'usr/bin'), (Join-Path $env:SystemDrive 'msys64/usr/bin'))
$tools = $null
foreach ($bin in $bins) {
    if ([IO.File]::Exists("$bin/echo.exe") -and [IO.File]::Exists("$bin/sh.exe") -and
        [IO.File]::Exists("$bin/msys-2.0.dll")) {
        $tools = $bin
        break
    }
}
if (!$tools) { throw 'Install the MSYS2 echo, sh and runtime together before running the samples' }

New-Item -ItemType Directory -Path $stage | Out-Null
New-Item -ItemType Directory -Path "$stage/samples/bioinformatics", "$stage/_build/bioinformatics" | Out-Null
$script = 'samples/bioinformatics/fixture_tool.sh'
$inputs = [ordered]@{
    'echo' = "$tools/echo.exe"
    'sh' = "$tools/sh.exe"
    'msys-2.0.dll' = "$tools/msys-2.0.dll"
    $script = "$root/$script"
}
foreach ($dll in 'msys-iconv-2.dll', 'msys-intl-8.dll', 'msys-readline8.dll', 'msys-ncursesw6.dll') {
    if ([IO.File]::Exists("$tools/$dll")) { $inputs[$dll] = "$tools/$dll" }
}
foreach ($name in $inputs.Keys) {
    $source = $inputs[$name]
    $target = Join-Path $stage $name
    $digest = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
    [IO.File]::Copy($source, $target, $false)
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -cne $digest) {
        throw "Sample command fixture changed during preparation ($name)"
    }
    [pscustomobject]@{ source = $source; path = $target; sha256 = $digest }
}
