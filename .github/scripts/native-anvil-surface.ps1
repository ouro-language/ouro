# Keep the plan and the source inventory independent of any captured report.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-anvil-surface.exe'
$generator = '_build/bin/ouro-suite-anvil-negative.exe'
$log = '_build/results/anvil-surface'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks @($program, $generator) 'quality/smith/seeds.json'
    foreach ($path in 'compiler/ast.ouro','tools/analyze/ast.ouro','compiler/token.ouro',
        'runtime/frontend_link.c','tools/lint_host.ouro','quality/smith/strategies.json',
        'quality/smith/diagnostic_contract.json') { Lock-ClientFile $locks $path }
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_SURFACE_LAWS: PASS`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-mismatch" `
        -Words @('--report','quality/smith/seeds.json') -ExitCode 1 `
        -StderrText "expected Anvil PR profile and complete seed sequence`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-verdict" `
        -Words @('--verdict','quality/smith/seeds.json') -ExitCode 1 `
        -StderrText "invalid Anvil report header`n"
    ./.github/scripts/native-streams.ps1 -Program $generator -Log "$log-negative-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_NEGATIVE_INPUT_LAWS: PASS`n"
    foreach ($key in 'plan','inventory','negative-inputs') {
        $file = "$log-$key.json"
        $tool = if ($key -ceq 'negative-inputs') { $generator } else { $program }
        & $tool "--$key" 1> $file 2> "$file.err"
        if ($LASTEXITCODE -ne 0 -or (Get-Item "$file.err").Length -or !(Get-Item $file).Length) {
            throw "Failed to read Anvil surface $key"
        }
        $digest = switch ($key) {
            'plan' { $env:SURFACE_PLAN }
            'inventory' { $env:SURFACE_INVENTORY }
            'negative-inputs' { $env:SURFACE_NEGATIVES }
        }
        if ($env:DEVELOPMENT -ceq 'success' -and (Get-FileHash $file).Hash.ToLowerInvariant() -cne $digest) {
            throw "Anvil surface $key disagrees with the PR reference"
        }
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
