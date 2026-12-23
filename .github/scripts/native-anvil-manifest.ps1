# The manifest recipe exercises the installed checker for all ordinary
# cases. Only the three false-success controls use isolated sibling pairs.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$helper = '_build/bin/ouro-suite-anvil-status.exe'
$test = '_build/bin/ouro-test.exe'
$images = @($client, $helper, $test, '_build/bin/coil.exe', '_build/bin/ouro-native-build.exe')
$seeds = 'quality/smith/seeds.json'
$registry = 'quality/smith/strategies.json'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$pinned = @{}
$root = $PWD.Path.Replace('\','/')
$out = '_build/anvil_manifest'
$controls = '_build/anvil_manifest_status'
$dir = "$root/$out/cases/surface-1-manifest_contract"
$log = '_build/results/anvil-manifest'
$good = "SMITH.good`tgood.ouro`tcheck`tpass`t0`tCHECK_OK`n"
$bad = "SMITH.bad`tbad.ouro`tcheck`tfail`t0`tCErr code=41`n"
$missing = $bad.Replace('bad.ouro','missing.ouro')
$tables = [ordered]@{
    'accept' = $good
    'reject' = $bad
    'invert-accept' = $good.Replace("`tpass`t","`tfail`t")
    'invert-reject' = $bad.Replace("`tfail`t","`tpass`t")
    'diagnostic' = $bad.Replace('code=41','code=43')
    'missing' = $missing
    'ordered-partial' = $missing + "OTHER.bad`tbad`n" + $good
    'duplicate' = $good + $good
    'columns' = $good.TrimEnd() + "`textra`n"
    'traversal' = $good.Replace('good.ouro','../good.ouro')
    'unsupported' = $good.Replace("`tcheck`t","`tlint`t")
    'empty' = $good.Replace('SMITH.','OTHER.')
    'number' = $good.Replace("`t0`t","`t-1`t")
    'status-139' = $bad
    'status-2' = $bad
    'status-0' = $good
}
$invalid = @{
    'duplicate' = 'duplicate id:'
    'columns' = 'expected exactly six tab-separated columns'
    'traversal' = 'unsafe or empty path'
    'unsupported' = 'unsupported selected tool'
    'empty' = 'no rows selected'
    'number' = 'min_issues must be a natural number'
}
$statuses = @('status-139','status-2','status-0')

function Lock-ManifestFile([string] $File) {
    Lock-ClientFile $locks $File
    $pinned[$File] = (Get-FileHash -LiteralPath $File).Hash
}

function Confirm-ManifestPins {
    foreach ($file in $pinned.Keys) {
        if ((Get-FileHash -LiteralPath $file).Hash -cne $pinned[$file]) { throw "Changed manifest input $file" }
    }
}

function Confirm-ManifestResult([string] $Name, [string] $Table, [int] $Code) {
    $target = "$dir/$Name"
    $results = [Collections.Generic.List[object]]::new()
    $rows = ''
    $selected = @($Table.Split("`n") | Where-Object { $_.StartsWith('SMITH.',[StringComparison]::Ordinal) })
    Confirm-Folder $target ($selected.Count + 2)
    foreach ($line in $selected) {
        $columns = $line.Split("`t")
        $id, $source = $columns[0], $columns[1]
        $rows += ($columns[0,1,2,3,5] -join '|') + "`n"
        $path = "$target/$id.out"
        Lock-ClientFile $locks $path
        $issue = ''
        if ($source -ceq 'missing.ouro') {
            $rc = 127
            $issue = 'missing file'
            Confirm-Bytes $path "missing file`n"
        } elseif ($Name -in $statuses) {
            $rc = [int]$Name.Substring(7)
            $issue = if ($rc) { 'expected fail' } else { 'expected pass' }
            $marker = if ($rc) { 'CErr code=41' } else { 'no acceptance marker' }
            Confirm-Bytes $path "$marker`n"
        } elseif ($source -ceq 'good.ouro') {
            $rc = 0
            Confirm-Bytes $path "CHECK_OK`n"
            if ($Name -ceq 'invert-accept') { $issue = 'expected fail' }
        } else {
            $rc = 1
            $diagnostic = [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false,$true))
            if (!$diagnostic.StartsWith('coil: source:41:13 owner=',[StringComparison]::Ordinal) -or
                $diagnostic.Contains('CHECK_OK')) { throw "Wrong rejection in $Name" }
            if ($Name -ceq 'diagnostic') { $issue = 'missing coil: source:43:13' }
            if ($Name -ceq 'invert-reject') { $issue = 'expected pass' }
        }
        $status = if ($issue) { 'fail' } else { 'pass' }
        $results.Add([ordered]@{ id = $id; status = $status; exit_code = $rc; log = $path; issue = $issue })
    }
    Lock-ClientFile $locks "$target/rows.tsv"
    Confirm-Bytes "$target/rows.tsv" $rows
    $report = [ordered]@{
        kind = 'ouro.test-manifest-report.v1'; version = '1'; pass = ($Code -eq 0); suite = 'SMITH_MANIFEST'
        manifest = "$dir/$Name.tsv"; root = $dir; out = $target; prefixes = @('SMITH.')
        rows = $results.Count; failures = $Code; results = $results.ToArray()
    }
    Lock-ClientFile $locks "$target/manifest-report.json"
    Confirm-Bytes "$target/manifest-report.json" ((ConvertTo-Json -InputObject $report -Depth 6 -Compress) + "`n")
}

$oldPath, $oldRoot = $env:PATH, $env:OURO_ROOT
try {
    Confirm-ClientInputs $locks $images $seeds
    foreach ($file in $seeds, $registry) { Lock-ManifestFile $file }
    foreach ($path in '_build','_build/bin','_build/results') {
        $item = Get-Item -LiteralPath $path -Force
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe manifest parent $path"
        }
    }
    foreach ($path in $out, $controls) {
        if (Test-Path -LiteralPath $path) { throw "Reused manifest output $path" }
    }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    & ./.github/scripts/native-streams.ps1 $helper @('--self-test') "$log-helper" 0 '' "ANVIL_MANIFEST_STATUS_LAWS: PASS`n"
    & ./.github/scripts/native-streams.ps1 $client @('--manifest-inputs') "$log-inputs" 0 '' "ANVIL_MANIFEST_INPUTS: PASS cases=16`n"
    Confirm-Folder $out 3
    Confirm-Folder "$out/cases" 1
    Confirm-Folder "$out/hosted" 16
    Confirm-Folder $dir 18
    Lock-ManifestFile "$out/inputs.json"
    if ($pinned["$out/inputs.json"] -cne '32EBAA0E545BE66DC4D8DCC66467B2A42F0F62FB23A441EFF52D93DECAEA20E0') {
        throw 'Manifest sources differ from the seed-one recipe'
    }
    $saved = Get-Content -LiteralPath "$out/inputs.json" -Raw | ConvertFrom-Json -AsHashtable
    foreach ($file in 'good.ouro','bad.ouro') {
        Lock-ManifestFile "$dir/$file"
        Confirm-Bytes "$dir/$file" $saved.sources[$file]
    }
    $native = @{}
    foreach ($name in $tables.Keys) {
        $text = $tables[$name]
        Lock-ManifestFile "$out/hosted/$name.tsv"
        Confirm-Bytes "$out/hosted/$name.tsv" $text
        if ($name -notin $statuses) {
            $text = $text.Replace('CErr code=41','coil: source:41:13').Replace('CErr code=43','coil: source:43:13')
        }
        Lock-ManifestFile "$dir/$name.tsv"
        Confirm-Bytes "$dir/$name.tsv" $text
        $native[$name] = $text
    }
    $null = New-Item -ItemType Directory -Path $controls
    $origins = [Collections.Generic.List[object]]::new()
    foreach ($name in $statuses) {
        $folder = "$controls/$name"
        $null = New-Item -ItemType Directory -Path $folder
        foreach ($original in $test, $helper) {
            $leaf = if ($original -ceq $test) { 'ouro-test.exe' } else { 'coil.exe' }
            $copy = "$folder/$leaf"
            [IO.File]::Copy($original, $copy, $false)
            Lock-ManifestFile $copy
            if ($pinned[$copy] -cne (Get-FileHash -LiteralPath $original).Hash) { throw "Wrong control image $copy" }
            $origins.Add([ordered]@{ source = $original; path = $copy; hash = $pinned[$copy] })
        }
        Confirm-Folder $folder 2
        & ./.github/scripts/native-streams.ps1 "$folder/coil.exe" @('check',"$dir/bad.ouro",'0') `
            "$log-$name-refusal" 91 "invalid manifest status control`n"
    }
    Confirm-Folder $controls 3
    $origins.ToArray() | ConvertTo-Json | Set-Content -LiteralPath "$log-copies.json" -Encoding utf8NoBOM
    Lock-ManifestFile "$log-copies.json"
    Confirm-ManifestPins
    & $client --manifest 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil manifest exited with $LASTEXITCODE" }
    Confirm-Bytes "$log.log" "ANVIL_MANIFEST_RUN: PASS cases=16 reports=10`n"
    Confirm-Bytes "$log.err" ''
    Confirm-Folder $out 4
    Confirm-Folder "$out/cases" 1
    Confirm-Folder "$out/hosted" 16
    Confirm-Folder "$out/results" 16
    Confirm-Folder $dir 28
    Confirm-Folder $controls 3
    foreach ($name in $tables.Keys) {
        $record = "$out/results/$name"
        Confirm-Folder $record 3
        foreach ($file in 'observation.json','stdout.bin','stderr.bin') { Lock-ClientFile $locks "$record/$file" }
        $runner = "$root/$test"
        if ($name -in $statuses) {
            Confirm-Folder "$controls/$name" 2
            $runner = "$root/$controls/$name/ouro-test.exe"
        }
        $words = @($runner, "--manifest=$dir/$name.tsv", "--root=$dir", '--prefix=SMITH.', "--out=$dir/$name", '--suite-label=SMITH_MANIFEST')
        $code = if ($invalid.ContainsKey($name)) { 2 } elseif ($name -in 'accept','reject') { 0 } else { 1 }
        $row = Confirm-Observation $record $dir "manifest-$name" $words $code
        $required = switch ($name) {
            'invert-accept' { 'expected fail' }
            'invert-reject' { 'expected pass' }
            'diagnostic' { 'missing coil: source:43:13' }
            'missing' { 'missing file' }
            'ordered-partial' { 'missing file' }
            default {
                if ($code -eq 2) { $invalid[$name] }
                elseif ($code -eq 0) { 'SMITH_MANIFEST: PASS rows=1' }
                else { 'SMITH_MANIFEST: FAIL' }
            }
        }
        if (!($row.stdout + $row.stderr).Contains($required)) { throw "Wrong manifest diagnostic in $name" }
        if ($code -eq 2) {
            if (Test-Path -LiteralPath "$dir/$name") { throw "Unexpected report directory for $name" }
        } else { Confirm-ManifestResult $name $native[$name] $code }
    }
    Confirm-ManifestPins
    Confirm-ClientInputs $locks $images $seeds
    'ANVIL_MANIFEST: PASS cases=16 reports=10 controls=3'
} finally {
    $env:PATH, $env:OURO_ROOT = $oldPath, $oldRoot
    foreach ($stream in $locks) { $stream.Dispose() }
}
