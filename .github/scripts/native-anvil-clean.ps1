# The launcher runs once per program. An import does not add another
# argument or another invocation.
#requires -Version 7.4
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. ./.github/scripts/native-client-inputs.ps1
. ./.github/scripts/native-anvil-observation.ps1
$client = '_build/bin/ouro-suite-anvil-run.exe'
$lint = '_build/bin/ouro-lint.exe'
$images = @($client, $lint, '_build/bin/ouro-lint-style.exe', '_build/bin/ouro-clippy-grade-firewall.exe',
    '_build/bin/ouro-clippy-structural.exe')
$out = '_build/anvil_lint_clean'
$log = '_build/results/anvil-lint-clean'
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks $images 'quality/smith/seeds.json'
    Lock-ClientFile $locks 'quality/smith/strategies.json'
    Lock-ClientFile $locks 'quality/smith/diagnostic_contract.json'
    Lock-ClientFile $locks 'quality/diagnostics.json'
    Lock-ClientFile $locks 'quality/clippy_grade_rules.json'
    if (Test-Path -LiteralPath $out) { throw 'Reused Anvil lint directory' }
    $env:OURO_ROOT = $PWD.Path
    $env:PATH = ''
    & $client --lint-clean 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil lint failed with code $LASTEXITCODE" }
    Confirm-Bytes "$log.log" "ANVIL_LINT_CLEAN: PASS cases=7 processes=7`n"
    Confirm-Bytes "$log.err" ''
    Confirm-Folder $out 8
    $file = "$out/inputs.json"
    Lock-ClientFile $locks $file
    if ($env:DEVELOPMENT -ceq 'success' -and (Get-FileHash $file).Hash.ToLowerInvariant() -cne $env:SURFACE_LINT_CLEAN) {
        throw 'Anvil lint inputs differ from the reference'
    }
    $items = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
    $names = @('refined-slots','imported-refinement','import-alias-open','nullary-multi-match',
        'used-scopes','typed-local-helpers','handler-scopes')
    if ($items -isnot [array] -or $items.Count -ne $names.Count) { throw 'Wrong Anvil lint inventory' }
    for ($index = 0; $index -lt $items.Count; $index++) {
        $item = $items[$index]
        $name = $names[$index]
        $dir = "$out/$name"
        $deps = $item.dependencies
        $dep = switch ($name) {
            'imported-refinement' { 'types.ouro' }
            'import-alias-open' { 'numbers.ouro' }
            default { '' }
        }
        if ($item.Count -ne 5 -or $item.seed -isnot [long] -or $item.seed -ne 1 -or
            $item.case -cne $name -or $item.recipe -cne 'lint_contracts' -or
            $item.source -isnot [string] -or !$item.source -or $deps -isnot [array] -or
            $deps.Count -ne [int][bool]$dep) { throw "Wrong Anvil lint inputs for $name" }
        $cwd = (Get-Item -LiteralPath $dir).FullName
        $words = @((Get-Item $lint).FullName, (Get-Item -LiteralPath "$dir/main.ouro").FullName)
        $row = Confirm-Observation $dir $cwd "lint-$name" $words 0 (4 + $deps.Count)
        if ($row.stdout.Trim() -or $row.stderr.Trim()) { throw "Unexpected lint diagnostics for $name" }
        Confirm-Bytes "$dir/main.ouro" $item.source
        if ($dep) {
            if ($deps[0] -isnot [array] -or $deps[0].Count -ne 2 -or $deps[0][0] -cne $dep -or
                $deps[0][1] -isnot [string] -or !$deps[0][1]) { throw "Wrong dependency for $name" }
            Confirm-Bytes "$dir/$dep" $deps[0][1]
        }
    }
    Write-Host 'Verified seven individual Anvil lint commands and nine source files'
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
