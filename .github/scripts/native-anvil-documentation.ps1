# Compare the independently generated Anvil input with the three native
# process records, their original streams and the resulting Markdown.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$doc = '_build/bin/ouro-doc.exe'
$out = '_build/anvil_documentation'
$log = '_build/results/anvil-documentation'
$locks = [Collections.Generic.List[IO.FileStream]]::new()

function Confirm-DocText([string] $File, [string] $Text) {
    Lock-ClientFile $locks $File
    $raw = [IO.File]::ReadAllBytes($File)
    if ([Convert]::ToBase64String($raw) -cne [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))) {
        throw "Unexpected Anvil bytes in $File"
    }
}

function Confirm-DocFolder([string] $Path, [int] $Count) {
    $dir = Get-Item -LiteralPath $Path -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        @(Get-ChildItem -LiteralPath $Path -Force).Count -ne $Count) { throw "Unexpected contents of $Path" }
}

try {
    Confirm-ClientInputs $locks @($client, $doc) 'quality/smith/seeds.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused documentation directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    & $client --documentation 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil documentation failed with code $LASTEXITCODE" }
    Confirm-DocText "$log.log" "ANVIL_DOCUMENTATION: PASS cases=1 processes=3`n"
    Confirm-DocText "$log.err" ''
    Confirm-DocFolder $out 2
    Lock-ClientFile $locks "$out/inputs.json"
    if ($env:DEVELOPMENT -ceq 'success' -and
        (Get-FileHash "$out/inputs.json").Hash.ToLowerInvariant() -cne $env:SURFACE_DOCUMENTATION) {
        throw 'Generated documentation differs from the reference'
    }
    $case = Get-Content "$out/inputs.json" -Raw | ConvertFrom-Json
    if ($case.recipe -cne 'documentation' -or $case.seed -ne 1 -or
        !$case.expected_markdown.Contains($case.signature) -or !$case.expected_markdown.Contains($case.prose)) {
        throw 'Unexpected documentation inputs'
    }
    $dir = (Get-Item "$out/surface-1-documentation").FullName.Replace('\','/')
    $source = "$dir/documented.ouro"
    $pages = "$dir/docs"
    $page = $source.Substring(0,$source.IndexOf('.ouro',[StringComparison]::Ordinal)).Replace(':','_').Replace('/','_') + '.md'
    Confirm-DocFolder $dir 5
    Confirm-DocFolder $pages 2
    Confirm-DocText $source ($case.source + "`naxiom added1 : Type;`n")
    Confirm-DocText "$pages/$page" ("# $source`n`n" + $case.expected_markdown)
    $index = "# Ouro API reference`n`nChoose a module to see its signatures and source comments in declaration order.`n" +
        '`ouro doc` lists declarations in the input files without following imports or' +
        "`ntypechecking the source.`n`n- [$source]($page) — 14 declarations`n"
    Confirm-DocText "$pages/README.md" $index
    $program = (Get-Item $doc).FullName.Replace('\','/')
    foreach ($phase in 'doc-generate','doc-check','doc-drift') {
        $base = "$dir/$phase"
        Confirm-DocFolder $base 3
        Lock-ClientFile $locks "$base/observation.json"
        $row = Get-Content "$base/observation.json" -Raw | ConvertFrom-Json
        $expected = @($program)
        $stdout = ''
        $stderr = ''
        $code = 0
        if ($phase -ceq 'doc-generate') {
            $stdout = "wrote $pages/$page`nwrote $pages/README.md`n"
        } else {
            $expected += '--check'
        }
        if ($phase -ceq 'doc-drift') {
            $code = 1
            $stderr = "$pages/$($page): stale, rerun ouro doc`n$pages/README.md: stale, rerun ouro doc`n"
        }
        $expected += @('--out', $pages, $source)
        if ($row.argv.Count -ne $expected.Count) { throw "Invalid argv for $phase" }
        for ($i = 0; $i -lt $expected.Count; $i++) {
            if ($row.argv[$i].Replace('\','/') -cne $expected[$i]) { throw "Argument $i differs for $phase" }
        }
        if ($row.case -cne $phase -or $row.cwd.Replace('\','/') -cne $dir -or
            $row.pass -isnot [bool] -or !$row.pass -or $row.failure -cne '' -or
            $row.status -cne 'ok' -or $row.capture_status -cne 'ok' -or $row.capture_message -cne '' -or
            $row.exit_code -ne $code -or $row.stdout -cne $stdout -or $row.stderr -cne $stderr -or
            $row.timeout_ms -ne 20000 -or $row.memory_mib -ne 2048 -or $row.cpu_count -ne 1 -or
            $row.stdout_limit -ne 16777216 -or $row.stderr_limit -ne 16777216 -or
            $null -eq $row.elapsed_ms -or $row.elapsed_ms -lt 0 -or
            $row.peak_status -cne 'measured' -or $row.peak_bytes -le 0 -or $row.peak_bytes -gt 2GB) {
            throw "Inconsistent Anvil documentation result for $phase"
        }
        Confirm-DocText "$base/stdout.bin" $stdout
        Confirm-DocText "$base/stderr.bin" $stderr
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
