#requires -Version 7.4
# Observe NTFS state not exposed by the source-level test client.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'NTFS observations require Windows.' }
$env:PATH = ''
$base = '_build/results/syntax/cases'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$inventory = (Get-Item -LiteralPath "$base/inventory").FullName
$target = [IO.Path]::Combine($inventory, 'std')
$client = '_build/bin/ouro-suite-syntax.exe'
$missing = "$base/inventory-no-link"
& $client --out $missing --part inventory-links 1> "$missing.out" 2> "$missing.err"
if ($LASTEXITCODE -ne 1 -or (Get-Item "$missing.out").Length -ne 0 -or
    ![string]::Equals([IO.File]::ReadAllText("$missing.err", $utf8).Replace([Environment]::NewLine, [string][char]10),
        ("NATIVE_SYNTAX_SUITE: FAIL expected inventory junction" + [char]10), [StringComparison]::Ordinal)) {
    throw 'Inventory link probe accepted a missing junction'
}

function Assert-InventoryJunction([string]$Path, [string]$Target) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.LinkType -cne 'Junction' -or !($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        ![string]::Equals($item.ResolveLinkTarget($false).FullName, $Target, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Unexpected inventory junction or target'
    }
}

$probe = "$base/inventory-links"
$link = New-Item -ItemType Junction -Path "$inventory/unsafe-link" -Target $target
try {
    Assert-InventoryJunction $link.FullName $target
    & $client --out $probe --part inventory-links 1> "$probe.out" 2> "$probe.err"
    $status = $LASTEXITCODE
    # Retain the original observer paths even when a child fails a limit.
    foreach ($leaf in 'link','tree') {
        foreach ($stream in 'out','err') {
            $file = "$probe/$leaf.$stream"
            if ([IO.File]::Exists($file)) { [IO.File]::Copy($file, "$base/$leaf.std$stream") }
        }
    }
    Assert-InventoryJunction $link.FullName $target
    if ($status -ne 0 -or (Get-Item "$probe.err").Length -ne 0 -or
        ![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes("$probe.out"),
            $utf8.GetBytes("NATIVE_SYNTAX_SUITE: PASS part=inventory-links" + [char]10))) {
        throw 'Bounded inventory link probes failed'
    }
    foreach ($leaf in 'link','tree') {
        if (![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes("$probe/$leaf.status"), $utf8.GetBytes('1')) -or
            (Get-Item "$base/$leaf.stdout").Length -ne 0 -or (Get-Item "$base/$leaf.stderr").Length -eq 0) {
            throw "Expected a complete refusal of $leaf without partial output"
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
