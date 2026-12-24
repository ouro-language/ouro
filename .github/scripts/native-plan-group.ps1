# The local command must derive its selector from the checked plan and
# original Paths output, without consulting an alternate test driver.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:PATH = ''
$coil = '_build/bin/coil.exe'
$plan = '_build/plan-coverage/plan.json'
$paths = '_build/plan-coverage/paths.txt'
$sha = $env:GITHUB_SHA
$root = '_build/results/plan-group'
New-Item -ItemType Directory -Path $root | Out-Null
$inputs = $coil, '_build/bin/ouro-ci-check.exe', '_build/bin/ouro-test.exe', $plan, $paths
$before = @($inputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
$usage = "usage: ouro-ci-check --run-plan-group JOB PLAN PATHS TESTED_SHA (--list | --out NEW_DIR)`n"
function Assert-Group([string] $Label, [string[]] $Words, [int] $Code, [string] $Stdout, [string] $Stderr) {
    $arguments = @('toolchain', 'check', '--run-plan-group') + $Words
    ./.github/scripts/native-streams.ps1 -Program $coil -Words $arguments -Log "$root/$Label" `
        -ExitCode $Code -StdoutText $Stdout -StderrText $Stderr
}
$job = 'compiler-16', $plan, $paths, $sha
$other = if ($sha -ceq ('0' * 40)) { '1' * 40 } else { '0' * 40 }
$target = "$root/attempt"
Assert-Group 'fixture' ($job + '--list') 0 "tests/source_span_tests.ouro`n" ''
$lint = 'lint-production-1', $plan, $paths, $sha
$example = '_build/lint-production-1'
if (Test-Path -LiteralPath $example) { throw 'Unexpected production lint output before listing' }
$listed = @(Get-ChildItem -Force -Name -LiteralPath $root) + @('lint.log', 'lint.err')
Assert-Group 'lint' ($lint + '--list') 0 `
    "BLOCKING lint-production ouro-suite-lint.exe --production 1/4 --out $example/cases`n" ''
if ((Test-Path -LiteralPath $example) -or
    (Compare-Object -CaseSensitive $listed @(Get-ChildItem -Force -Name -LiteralPath $root))) {
    throw 'Listing installed packages or started the lint suite'
}
Assert-Group 'stale' @('compiler-16', $plan, $paths, $other, '--out', $target) 1 '' "native suite: wrong version or tested SHA`n"
Assert-Group 'missing' @('compiler-016', $plan, $paths, $sha, '--out', $target) 1 '' "native suite: expected one selected plan group`n"
Assert-Group 'unknown' @('paths', $plan, $paths, $sha, '--out', $target) 1 '' "native suite: expected a complete compiler or sample shard`n"
$rawPaths = [IO.File]::ReadAllText($paths)
foreach ($flag in 'compiler_matrix_required', 'prepared_required') {
    $changed = $rawPaths.Replace("$flag=true", "$flag=false")
    if ($changed -ceq $rawPaths) { throw "Missing full plan flag $flag" }
    $altered = "$root/$flag.txt"
    [IO.File]::WriteAllText($altered, $changed)
    Assert-Group $flag @('compiler-16', $plan, $altered, $sha, '--out', $target) 1 '' `
        "native suite: inconsistent selection flags`n"
}
Assert-Group 'override' ($job + @('--list', '--shard=1/16')) 2 '' $usage
Assert-Group 'duplicate' ($job + @('--list', '--list')) 2 '' $usage
Assert-Group 'invalid' ($job + @('--out', '_build/../invalid')) 2 '' $usage
if (Test-Path -LiteralPath $target) { throw 'Rejected plan created output' }
if (Test-Path Env:OURO_TEST_SUITE_DISPLAY_OUT) { throw 'Unexpected test override before plan replay' }
try {
    $env:OURO_TEST_SUITE_DISPLAY_OUT = 'forbidden'
    Assert-Group 'refused' ($job + @('--out', $target)) 1 '' "native suite: refused environment override OURO_TEST_SUITE_DISPLAY_OUT`n"
    $lintTarget = "$root/lint-attempt"
    $refused = @(Get-ChildItem -Force -Name -LiteralPath $root) + @('lint-refused.log', 'lint-refused.err', 'lint-attempt')
    Assert-Group 'lint-refused' ($lint + @('--out', $lintTarget)) 1 '' `
        "native suite: refused environment override OURO_TEST_SUITE_DISPLAY_OUT`n"
} finally {
    Remove-Item Env:OURO_TEST_SUITE_DISPLAY_OUT
}
$expectedSelection = [Text.Encoding]::UTF8.GetBytes("$sha`ncompiler-16`ncompiler-checking`n16/16`n")
$selection = [IO.File]::ReadAllBytes("$target/selection.txt")
if ((Get-FileHash -LiteralPath "$target/plan.json").Hash -cne $before[3] -or
    (Get-FileHash -LiteralPath "$target/paths.txt").Hash -cne $before[4] -or
    [Convert]::ToBase64String($selection) -cne [Convert]::ToBase64String($expectedSelection) -or
    @(Get-ChildItem -Force -LiteralPath $target).Count -ne 3) {
    throw 'The worker started or its selected inputs differ'
}
$expectedLint = [Text.Encoding]::UTF8.GetBytes("$sha`nlint-production-1`nlint-production`n1/4`n")
$selectedLint = [IO.File]::ReadAllBytes("$lintTarget/selection.txt")
if ((Test-Path -LiteralPath $example) -or
    (Compare-Object -CaseSensitive $refused @(Get-ChildItem -Force -Name -LiteralPath $root)) -or
    (Get-FileHash -LiteralPath "$lintTarget/plan.json").Hash -cne $before[3] -or
    (Get-FileHash -LiteralPath "$lintTarget/paths.txt").Hash -cne $before[4] -or
    [Convert]::ToBase64String($selectedLint) -cne [Convert]::ToBase64String($expectedLint) -or
    @(Get-ChildItem -Force -LiteralPath $lintTarget).Count -ne 3) {
    throw 'The lint worker started or its selected inputs differ'
}
$after = @($inputs | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
if (($before -join ',') -cne ($after -join ',')) { throw 'Native group input changed' }
exit 0
