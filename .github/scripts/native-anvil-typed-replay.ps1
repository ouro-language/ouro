# Import only the typed observations, after checking the matching
# generated inputs against the independently bound runtime source graph.
function Invoke-TypedCoverage {
    $sections = @('recipes','library','frontend')
    Confirm-ReplayPrograms $sections
    foreach ($section in $sections) {
        $suite = if ($section -ceq 'library') { 'typed-library' } else { 'typed-frontend' }
        $archive = "_build/seed-inputs/accepted-tools-$suite"
        $from = "$archive/anvil_$section"
        $to = "_build/anvil_$section"
        Confirm-Folder $from 2
        Confirm-Source "$from/inputs.json" $hashes["$to/inputs.json"]
        $sources = @(Get-ChildItem -LiteralPath "$to/src" -Force)
        Confirm-Folder "$from/src" $sources.Count
        foreach ($file in $sources) {
            $name = $file.Name
            Confirm-Source "$from/src/$name" $hashes["$to/src/$name"]
        }
        Import-AnvilGroup $archive "anvil_typed_$section"
    }
    $prefix = '_build/results/anvil-typed-coverage'
    & _build/bin/ouro-suite-anvil-typed.exe --coverage $root 1> "$prefix.json" 2> "$prefix.err"
    if ($LASTEXITCODE -ne 0) { throw "Anvil typed coverage failed with code $LASTEXITCODE" }
    Confirm-Bytes "$prefix.err" ''
    if ((Get-Digest "$prefix.json") -cne $env:TYPED_COVERAGE) { throw 'Wrong Anvil typed coverage' }
    Confirm-ReplayPrograms $sections
}
