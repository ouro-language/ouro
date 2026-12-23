# Keep the plan and the source inventory independent of any captured report.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-anvil-surface.exe'
$log = '_build/results/anvil-surface'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks @($program) 'quality/smith/seeds.json'
    foreach ($path in 'compiler/ast.ouro','tools/analyze/ast.ouro','compiler/token.ouro',
        'runtime/frontend_link.c','tools/lint_host.ouro','quality/smith/strategies.json',
        'quality/smith/diagnostic_contract.json') { Lock-ClientFile $locks $path }
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-self" `
        -Words @('--self-test') -ExitCode 0 -StderrText '' -StdoutText "ANVIL_SURFACE_LAWS: PASS`n"
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-mismatch" `
        -Words @('--report','quality/smith/seeds.json') -ExitCode 1 `
        -StderrText "expected Anvil PR profile and complete seed sequence`n"
    foreach ($key in 'plan','inventory') {
        $file = "$log-$key.json"
        & $program "--$key" 1> $file 2> "$file.err"
        if ($LASTEXITCODE -ne 0 -or (Get-Item "$file.err").Length -or !(Get-Item $file).Length) {
            throw "Failed to read Anvil surface $key"
        }
        $digest = if ($key -ceq 'plan') { $env:SURFACE_PLAN } else { $env:SURFACE_INVENTORY }
        if ($env:DEVELOPMENT -ceq 'success' -and (Get-FileHash $file).Hash.ToLowerInvariant() -cne $digest) {
            throw "Anvil surface $key disagrees with the PR reference"
        }
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
