# Pin the complete ordered PRECISION_OK transcript, including the final counts.
$ErrorActionPreference = 'Stop'
$program = '_build/bin/ouro-suite-analyze-projection.exe'
$log = '_build/results/analyze-projection'
. ./.github/scripts/native-client-inputs.ps1
$locks = [Collections.Generic.List[IO.FileStream]]::new()
try {
    Confirm-ClientInputs $locks @($program) 'tools/analyze/native_skeleton.ouro'
    $env:PATH = ''
    ./.github/scripts/native-streams.ps1 -Program $program -Log "$log-invalid" `
        -Words @('--invalid') -ExitCode 2 -StderrText "usage: ouro-suite-analyze-projection`n"
    & $program 1> "$log.log" 2> "$log.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$log.err").Length -or
        (Get-FileHash "$log.log").Hash -cne '5C3A94A49636C47C4A48F179BEC486F0154B1E72445A16B393B54656C3F8FEDA') {
        Get-Content "$log.err" -Tail 10
        throw 'Incomplete or changed analyzer projection results'
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
