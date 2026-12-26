param(
  [string] $Coil = '_build/bin/coil.exe',
  [string] $Suite = '_build/bin/ouro-suite-release-platform.exe',
  [string] $Out = '_build/results/release-platform'
)
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$null = New-Item -ItemType Directory -Path $Out
$source = 'a' * 40
$version = (Get-Content editors/vscode/package.json -Raw | ConvertFrom-Json).version
function Test-PlatformDecision([string] $Label, [string] $Target, [string] $File,
    [string] $Digest, [int] $Code, [string] $Expected = '') {
  $result = "$Out/$Label"
  & $Coil toolchain admission verify-platform --platform $Target --source-sha $source --observation $File --sha256 $Digest 1> "$result.out" 2> "$result.err"
  if ($LASTEXITCODE -ne $Code -or [IO.File]::ReadAllText("$result.out") -cne $Expected) {
    throw "Platform decision mismatch for $Label"
  }
  $errorText = [IO.File]::ReadAllText("$result.err")
  if (($Code -eq 0 -and $errorText.Length) -or
      ($Code -eq 1 -and -not $errorText.StartsWith('RELEASE_ADMISSION: FAIL ')) -or
      ($Code -eq 2 -and -not $errorText.StartsWith('usage: ouro-release-admission verify-platform '))) {
    throw "Unexpected platform diagnostics for $Label"
  }
}
foreach ($target in 'darwin','darwin_aarch64','linux','linux_aarch64','windows') {
  $path = "$Out/$target.json"
  & $Suite --fixture $target 1> $path 2> "$path.err"
  if ($LASTEXITCODE -ne 0 -or (Get-Item "$path.err").Length) { throw "Missing $target fixture" }
  $digest = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant()
  $name = "ouro-$version-$target"
  $expected = [ordered]@{
    archives = [ordered]@{ "$name.tar.zst" = 'b' * 64; "$name.zip" = 'c' * 64 }
    bootstrap_key = '4' * 64
    compiler_sha256 = '3' * 64
    kind = 'ouro.release-platform.v1'
    platform = $target
    probe_exit_codes = [ordered]@{
      cli_accept=0; cli_emit=0; cli_reject=1; compiler_accept=0; compiler_reject=1; runtime_link=0; runtime_run=0
    }
    source_sha = $source
  }
  $record = ($expected | ConvertTo-Json -Depth 4).Replace("`r`n", "`n") + "`n"
  Test-PlatformDecision $target $target $path $digest 0 $record
  if ((Get-FileHash $path).Hash.ToLowerInvariant() -cne $digest) { throw "Fixture changed for $target" }
}
Test-PlatformDecision swapped linux $path $digest 1
Test-PlatformDecision digest windows $path ('0' * 64) 1
Test-PlatformDecision unsupported unknown $path $digest 2
$changed = Get-Content $path -Raw | ConvertFrom-Json -AsHashtable
$changed.dirty = $true
$file = "$Out/dirty.json"
[IO.File]::WriteAllText($file, ($changed | ConvertTo-Json -Depth 30))
Test-PlatformDecision dirty windows $file (Get-FileHash $file).Hash.ToLowerInvariant() 1
Write-Output 'NATIVE_PLATFORM_DECISIONS_OK cases=9'
exit 0
