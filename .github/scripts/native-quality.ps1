#requires -Version 7.4
# Observe NTFS state not exposed by the source-level test client.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'NTFS observations require Windows.' }
$env:PATH = ''
$base = '_build/results/syntax/cases'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$inventory = (Get-Item -LiteralPath "$base/inventory").FullName
$link = New-Item -ItemType Junction -Path "$inventory/unsafe-link" -Target "$inventory/std"
try {
    foreach ($scope in $link.FullName, $inventory) {
        $leaf = if ($scope -ceq $inventory) { 'tree' } else { 'link' }
        $out = "$base/$leaf.stdout"
        $err = "$base/$leaf.stderr"
        & _build/bin/ouro-quality-inputs.exe strict include $inventory $scope 1> $out 2> $err
        if ($LASTEXITCODE -ne 1 -or (Get-Item $out).Length -ne 0 -or (Get-Item $err).Length -eq 0) {
            throw "Expected a complete refusal of $scope without partial output"
        }
    }
} finally {
    $link.Delete()
}

$path = "$base/native-source-metadata.ouro"
$prefix = "inductive Nat : Type := | Z : Nat | S : Nat -> Nat;`n"
$source = $prefix + "def retained_value : Nat :=0;`n"
$expected = $utf8.GetBytes($prefix + "def retained_value : Nat := 0;`n")
if (![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($path), $expected)) {
    throw 'Missing or invalid metadata fixture'
}
[IO.File]::WriteAllText($path, $source, $utf8)
[IO.File]::SetAttributes($path, [IO.FileAttributes]0x2020)
$stream = $path + ':quality-contract'
$payload = $utf8.GetBytes("retained source stream`n")
[IO.File]::WriteAllBytes($stream, $payload)
$attributes = [IO.File]::GetAttributes($path)
if ($attributes -ne 0x2020) { throw 'Could not set both NTFS attributes' }
foreach ($label in 'write', 'check', 'repeat') {
    $action = if ($label -ceq 'check') { '--check' } else { '--write' }
    $out = "$base/metadata-$label.stdout"
    $err = "$base/metadata-$label.stderr"
    & _build/bin/ouro-fix.exe $action $path 1> $out 2> $err
    if ($LASTEXITCODE -ne 0 -or (Get-Item $err).Length -ne 0 -or
        ($label -ceq 'repeat' -and (Get-Item $out).Length -ne 0) -or
        [IO.File]::GetAttributes($path) -ne $attributes -or
        ![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($stream), $payload) -or
        ![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($path), $expected)) {
        throw "Unexpected source, metadata or output after $label"
    }
}
Write-Output 'NATIVE_SYNTAX_NTFS_OK'
