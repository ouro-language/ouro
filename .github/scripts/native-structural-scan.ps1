# Exercise the real Git inventory, including an untracked Python source.
# Each report digest comes from structural_quality.run on the same files.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
$program = (Get-Item _build/bin/ouro-ci-check.exe).FullName
$dir = Join-Path $PWD '_build/structural-scan'
$report = '_build/quality/structural.json'
$old = $env:PATH
if (Test-Path -LiteralPath $dir) { throw 'Stale structural scan directory' }
$null = New-Item -ItemType Directory -Path $dir
function Write-ScanInput([string] $File, [string] $Body) {
    $target = Join-Path $dir $File
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    [IO.File]::WriteAllText($target, $Body)
}
function Confirm-Scan([string] $Name, [int] $Code, [string] $Digest) {
    $log = "_build/$Name"
    & $program --structural --report $report --git $git 1> "$log.out" 2> "$log.err"
    if ($LASTEXITCODE -ne $Code -or (Get-Item "$log.err").Length -or
        (Get-FileHash $report).Hash.ToLowerInvariant() -cne $Digest) {
        throw "Unexpected structural result for $Name"
    }
    $lines = [IO.File]::ReadAllLines((Join-Path $dir "$log.out"))
    $summary = if ($Code -eq 0) { 'PASS blocking=0' } else { 'FAIL blocking=2' }
    $prefix = "STRUCTURAL_QUALITY $summary intentional=0 candidates=0 report="
    if (!$lines[-1].StartsWith($prefix, [StringComparison]::Ordinal) -or
        [IO.Path]::GetFullPath($lines[-1].Substring($prefix.Length)) -cne (Get-Item $report).FullName) {
        throw "Unexpected structural summary for $Name"
    }
    if ($Code -eq 0) {
        if ($lines.Count -ne 1) { throw "Spurious structural diagnostics for $Name" }
    } elseif ($lines.Count -ne 9 -or $lines[0] -cne 'STRUCT_SILENT_FALLBACK a.py:1 x' -or
              $lines[4] -cne 'STRUCT_UNREACHABLE_BRANCH a.py:1 x') {
        throw 'Missing structural diagnostics'
    }
    & $program --verify-structural --report $report --git $git 1> "$log.verify.out" 2> "$log.verify.err"
    if ($LASTEXITCODE -ne $Code -or (Get-FileHash $report).Hash.ToLowerInvariant() -cne $Digest) {
        throw "Unexpected structural verification for $Name"
    }
    $stdout = [IO.File]::ReadAllLines((Join-Path $dir "$log.verify.out"))
    $stderr = [IO.File]::ReadAllLines((Join-Path $dir "$log.verify.err"))
    if ($Code -eq 0) {
        if ($stderr.Count -or $stdout.Count -ne 1 -or $stdout[0] -cne 'NATIVE_STRUCTURAL_REPORT_OK') {
            throw "Unexpected structural acceptance for $Name"
        }
    } elseif ($stdout.Count -or $stderr.Count -ne 1 -or
              $stderr[0] -cne 'NATIVE_STRUCTURAL_FAIL incomplete or failed structural gate') {
        throw 'Unexpected structural rejection'
    }
    Copy-Item -LiteralPath $report -Destination "$log.json"
}
# The independent verifier checks the release version, both extension
# manifests and the generated C file shapes before trusting the checksums.
$null = New-Item -ItemType Directory -Path (Join-Path $dir 'editors/vscode') -Force
foreach ($file in 'Ouro.seal', 'editors/vscode/package.json', 'editors/vscode/package-lock.json') {
    Copy-Item -LiteralPath $file -Destination (Join-Path $dir $file)
}
Push-Location $dir
try {
    & $git init --quiet --template= .
    if ($LASTEXITCODE) { throw 'Cannot initialize structural project' }
    Write-ScanInput '.git/info/exclude' "/_build/`n"
    Write-ScanInput 'compiler/stage0/backend_u.c' "int ouro_export_count = 1;`n"
    Write-ScanInput 'compiler/stage0/driver_u.c' "/* Generated frontend pack */`nstatic int other;`n"
    Write-ScanInput 'docs/generated_artifact_hashes.sha256' (
        "d163d559ec6f546616b6c3f56ab1f27f8297bc476bab9ec7e7a3cd8e2a749745  compiler/stage0/backend_u.c`n" +
        "4739b04a6ff2bf8d7499d1d08c37d62f00a497e38e534d879f2bd43088561867  compiler/stage0/driver_u.c`n")
    Write-ScanInput 'tests/analyze/manifest.json' '{}'
    Write-ScanInput 'tests/clippy_semantic/cases.json' '{}'
    Write-ScanInput 'quality/fixtures/manifest.json' '{}'
    $lex = 'quality/fixtures/structural_lex'
    Write-ScanInput "$lex/manifest.json" ('{"kind":"ouro.structural-lex-corpus.v1","cases":[' +
        '{"name":"good","language":"ouro","file":"good.ouro"},' +
        '{"name":"bad","language":"ouro","file":"bad.ouro","error":true}]}')
    Write-ScanInput "$lex/good.ouro" "def abc : Nat := saved;`n"
    Write-ScanInput "$lex/bad.ouro" 'def abc := "bad'
    & $git -c core.autocrlf=false add -- docs/generated_artifact_hashes.sha256
    if ($LASTEXITCODE) { throw 'Cannot stage the structural manifest' }
    $null = New-Item -ItemType Directory -Path _build
    $env:PATH = ''
    Confirm-Scan 'base' 0 'e0f014ee49a37be98291a72d1a02b43efcb3f9adea3088cb16c480e453bb54c9'
    Write-ScanInput 'a.py' "def f(x):`n    return x`n"
    Confirm-Scan 'mixed' 0 '8616fe8fe5f7f69e03790a3ee99db5b186b5a91cc0d1265b3e51b58abd38fec2'
    Write-ScanInput 'a.py' "def x():`n    if False:`n        run()`n    try:`n        work()`n    except:`n        pass`n"
    Confirm-Scan 'blocked' 1 '218716cee86e2385fb2dc85be2d0719079dc0b8962e429457d6061ae159c05bc'
    & $program --structural --report $report --git git.exe 1> _build/args.out 2> _build/args.err
    if ($LASTEXITCODE -ne 2 -or (Get-Item _build/args.out).Length -or !(Get-Item _build/args.err).Length -or
        (Get-FileHash $report).Hash -cne (Get-FileHash _build/blocked.json).Hash) {
        throw 'Unexpected result for a relative Git path'
    }
    # A same-size edit cannot inherit the prior report or manifest digest.
    Write-ScanInput 'compiler/stage0/backend_u.c' "int ouro_export_count = 2;`n"
    & $program --structural --report $report --git $git 1> _build/stale.out 2> _build/stale.err
    if ($LASTEXITCODE -ne 1) { throw 'Accepted modified generated source' }
    $rejected = [IO.File]::ReadAllLines((Join-Path $dir '_build/stale.err'))
    $issue = 'structural inventory digest mismatch'
    $failed = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
    if ($rejected.Count -ne 1 -or $rejected[0] -cne "STRUCT_SCAN_INCOMPLETE $issue" -or
        $failed.complete -isnot [bool] -or $failed.complete -or $failed.pass -isnot [bool] -or $failed.pass -or
        $failed.issues.Count -ne 1 -or $failed.issues[0] -cne $issue -or $failed.files.Count) {
        throw 'Missing generated digest refusal'
    }
    Copy-Item -LiteralPath $report -Destination '_build/stale.json'
} finally {
    $env:PATH = $old
    Pop-Location
}
Copy-Item -Recurse -LiteralPath (Join-Path $dir '_build') -Destination '_build/results/structural-scan'
exit 0
