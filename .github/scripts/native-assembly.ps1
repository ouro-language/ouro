param(
  [string] $Coil = '_build/bin/coil.exe',
  [string] $Suite = '_build/bin/ouro-suite-assemble.exe',
  [string] $Out = '_build/results/assembly',
  [string] $Candidate = '_build/results/admission',
  [string] $Bundle = '_build/bundle-fixture'
)
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$null = New-Item -ItemType Directory -Path $Out
$meta = "$Out/metadata"
$packages = "$Out/packages"
$sha = 'a' * 40
$version = (Get-Content editors/vscode/package.json -Raw | ConvertFrom-Json).version
$manifest = "ouro-$version-release-manifest.json"
$original = Get-Content "$Bundle/$manifest" -Raw | ConvertFrom-Json -AsHashtable
if ($original.fixture -cne 'test-only' -or $original.git_commit -cne $sha) { throw 'Expected the synthetic bundle' }
function Get-AssemblyHash([string] $File) {
  (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
}
& $Suite --fixture $meta 1> "$Out/fixture.out" 2> "$Out/fixture.err"
if ($LASTEXITCODE -ne 0 -or (Get-Item "$Out/fixture.err").Length -or
    [IO.File]::ReadAllText("$Out/fixture.out") -cne "NATIVE_RELEASE_ASSEMBLY_METADATA_OK`n") {
  throw 'Missing synthetic metadata'
}
$metaDigest = Get-AssemblyHash "$meta/SHA256SUMS"
$artifacts = [Collections.Generic.List[string]]::new()
foreach ($platform in 'darwin','darwin_aarch64','linux','linux_aarch64','windows') {
  $dir = "$packages/toolchain-$platform"
  $null = New-Item -ItemType Directory -Path $dir
  $report = $original.toolchains[$platform]
  [IO.File]::WriteAllText("$dir/platform-admission.json", ($report | ConvertTo-Json -Depth 10 -Compress))
  foreach ($ext in 'tar.zst','zip') {
    $name = "ouro-$version-$platform.$ext"
    $artifacts.Add($name)
    Copy-Item -LiteralPath "$Bundle/$name" -Destination "$dir/$name"
  }
}
$artifacts.Add($manifest)
$artifacts.Sort([StringComparer]::Ordinal)
function Test-LocalAssembly([string] $Name, [string] $Case, [int] $Expected, [string] $Dir = "$Out/$Name",
                            [string] $MetadataHash = $metaDigest, [string] $SourceDir = $packages) {
  $obs = "$Candidate/$Case.json"
  $obsDigest = Get-AssemblyHash $obs
  $log = "$Out/$Name"
  & $Coil toolchain admission assemble --source-sha $sha --observation $obs --sha256 $obsDigest `
    --metadata $meta --metadata-sha256 $MetadataHash --packages $SourceDir --out $Dir 1> "$log.out" 2> "$log.err"
  $status = $LASTEXITCODE
  $stdout = [IO.File]::ReadAllText("$log.out")
  $stderr = [IO.File]::ReadAllText("$log.err")
  if ($status -ne $Expected) { throw "Unexpected assembly status for $Name ($status) $stderr" }
  if ($Expected -ne 0) {
    if ($stdout.Length -or $stderr -cnotmatch '^RELEASE_ADMISSION: FAIL ' -or
        ($Name -cne 'occupied' -and (Test-Path -LiteralPath $Dir))) { throw "Invalid rejection for $Name" }
    return
  }
  $doc = Get-Content "$Dir/$manifest" -Raw | ConvertFrom-Json -AsHashtable
  $profile = if ($Case -ceq 'full') { 'full' } else { 'ci' }
  if ($stderr.Length -or $doc.validation.profile -cne $profile -or $doc.validation.tested_sha -cne $sha -or
      $doc.toolchains.Count -ne 5 -or $doc.git_commit -cne $sha -or
      @(Get-ChildItem -LiteralPath $Dir -Force).Count -ne 12 -or (Test-Path -LiteralPath "$Dir.staging")) {
    throw "Invalid assembled metadata for $Name"
  }
  $expectedLog = "RELEASE_ADMISSION: PASS assemble $sha`nRELEASE_PACKAGE: PASS verify_dir=1 version=$version out=$Dir artifacts=11`n"
  $sums = ''
  foreach ($file in $artifacts) {
    $digest = Get-AssemblyHash "$Dir/$file"
    if ($file -cne $manifest -and $digest -cne (Get-AssemblyHash "$Bundle/$file")) { throw "Changed $file" }
    $sums += "$digest  $file`n"
    $expectedLog += "RELEASE_SHA256 $digest  $file`n"
  }
  if ($stdout -cne $expectedLog -or [IO.File]::ReadAllText("$Dir/SHA256SUMS") -cne $sums) { throw "Invalid sums for $Name" }
  & $Coil toolchain release archives --root $Dir --sha256 (Get-AssemblyHash "$Dir/SHA256SUMS") `
    1> "$log.verify.out" 2> "$log.verify.err"
  if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.verify.err").Length -or
      [IO.File]::ReadAllText("$log.verify.out") -cne "NATIVE_RELEASE_ARCHIVES_OK`n") { throw "Unverified output $Name" }
}
Test-LocalAssembly first full 0
Test-LocalAssembly occupied full 1 "$Out/first"
$null = New-Item -ItemType Directory -Path "$Out/prior.staging"
[IO.File]::WriteAllText("$Out/prior.staging/marker", 'keep')
Test-LocalAssembly prior full 1
if ([IO.File]::ReadAllText("$Out/prior.staging/marker") -cne 'keep' -or
    @(Get-ChildItem -LiteralPath "$Out/prior.staging" -Force).Count -ne 1) { throw 'Existing staging path changed' }
Test-LocalAssembly stale stale 1
Test-LocalAssembly hash full 1 "$Out/hash" ('f' * 64)
$reportPath = "$packages/toolchain-windows/platform-admission.json"
$bytes = [IO.File]::ReadAllBytes($reportPath)
[IO.File]::WriteAllText($reportPath, '{}')
Test-LocalAssembly receipt full 1
[IO.File]::WriteAllBytes($reportPath, $bytes)
$zip = "$packages/toolchain-linux/ouro-$version-linux.zip"
$bytes = [IO.File]::ReadAllBytes($zip)
[IO.File]::AppendAllText($zip, 'corruption')
Test-LocalAssembly changed full 1
[IO.File]::WriteAllBytes($zip, $bytes)
$extra = "$packages/toolchain-linux/unexpected"
[IO.File]::WriteAllText($extra, 'extra')
Test-LocalAssembly extra full 1
[IO.File]::Delete($extra)
$link = "$Out/alias"
$kind = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
$null = New-Item -ItemType $kind -Path $link -Target (Get-Item $packages).FullName
try { Test-LocalAssembly alias-case full 1 "$Out/alias-case" $metaDigest $link }
finally { [IO.Directory]::Delete($link) }
Test-LocalAssembly snapshot snapshot 0
Test-LocalAssembly repeated full 0
if ((Get-AssemblyHash "$Out/repeated/SHA256SUMS") -cne (Get-AssemblyHash "$Out/first/SHA256SUMS")) {
  throw 'Assembly is unstable'
}
Write-Host 'Local assembly controls passed'
exit 0
