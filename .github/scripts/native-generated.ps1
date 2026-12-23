# The checkout stays read-only. Report paths are relative to its root.
$ErrorActionPreference = 'Stop'
$env:PATH = ''
function Test-ExactString($Value, [string] $Expected) {
    return $Value -is [string] -and [string]::Equals($Value, $Expected, [StringComparison]::Ordinal)
}
$root = '_build/results/generated-hashes'
$report = "$root/cases/generated-artifact-drift.json"
$coil = '_build/bin/coil.exe'
if (Test-Path _build/dev-pe) {
    $exe = '_build/dev-pe/dev-pe-probes/native_generated_report.exe'
    $before = (Get-FileHash $exe).Hash
    $labels = 'hashes','policy-clock','missing-manifest','unreadable-manifest','empty-manifest',
        'missing-row','malformed-row','row-order','closed-inventory','canonical-digests',
        'digest-drift','shape','missing-file','unreadable-file','drift-and-shape','empty-file'
    $expected = -join ($labels | ForEach-Object { "NATIVE_GENERATED_REPORT_OK $_`n" })
    & $exe 1> "$root.laws" 2> "$root.err"
    if ($LASTEXITCODE -ne 0 -or (Get-Item "$root.err").Length -or
        [Convert]::ToBase64String([IO.File]::ReadAllBytes("$root.laws")) -cne
        [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($expected + "NATIVE_GENERATED_REPORT_TESTS_OK`n")) -or
        (Get-FileHash $exe).Hash -cne $before) { throw 'Generated artifact report tests failed' }
}
if (Test-Path -LiteralPath $report) { throw 'Generated drift report already exists' }
& $coil toolchain check --profile generated-hashes-native --out $root --quiet --echo-output
if ($LASTEXITCODE -ne 0) { throw 'Generated hashes profile failed' }
# ConvertFrom-Json alone silently collapses duplicate property names.
function Assert-DistinctKeys([Text.Json.JsonElement] $Value) {
    if ($Value.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($property in $Value.EnumerateObject()) {
            if (!$names.Add($property.Name)) { throw 'Duplicate generated report property' }
            Assert-DistinctKeys $property.Value
        }
    } elseif ($Value.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Value.EnumerateArray()) { Assert-DistinctKeys $item }
    }
}
$raw = [Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($report))
$json = [Text.Json.JsonDocument]::Parse($raw)
try { Assert-DistinctKeys $json.RootElement } finally { $json.Dispose() }
$doc = $raw | ConvertFrom-Json -AsHashtable -NoEnumerate
if ($doc -isnot [Collections.IDictionary] -or !(Test-ExactString $doc.kind 'ouro.generated-artifact-drift-report.v2') -or
    !(Test-ExactString $doc.mode 'hashes') -or
    $doc.pass -isnot [bool] -or !$doc.pass -or $doc.issues -isnot [array] -or $doc.issues.Count -ne 0 -or
    $doc.details -isnot [Collections.IDictionary] -or $doc.details.manifest_artifacts -isnot [array] -or
    $doc.details.manifest_artifacts.Count -ne 2 -or
    ($doc.elapsed_s -isnot [double] -and $doc.elapsed_s -isnot [long] -and $doc.elapsed_s -isnot [int]) -or
    ![double]::IsFinite($doc.elapsed_s) -or $doc.elapsed_s -lt 0) {
    throw 'Invalid generated artifact report'
}
$policy = @{
    hash_manifest = 'committed stage0 blobs must match docs/generated_artifact_hashes.sha256'
    frontend = 'fresh frontend regeneration must reproduce verified current P2 driver_u.c after promotion newline normalization'
    stage_loop = 'full mode must reach a frontend/backend fixpoint and reproduce both verified current P2 C artifacts after promotion newline normalization'
}
foreach ($key in $policy.Keys) {
    if ($doc.policy -isnot [Collections.IDictionary] -or !(Test-ExactString $doc.policy[$key] $policy[$key])) { throw "Incorrect generated artifact policy $key" }
}
$manifest = ''
$index = 0
foreach ($path in 'compiler/stage0/backend_u.c','compiler/stage0/driver_u.c') {
    $row = $doc.details.manifest_artifacts[$index++]
    $digest = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    $manifest += "$digest  $path`n"
    if ($row -isnot [Collections.IDictionary] -or !(Test-ExactString $row.path $path) -or
        !(Test-ExactString $row.actual_sha256 $digest) -or !(Test-ExactString $row.expected_sha256 $digest) -or
        $row.pass -isnot [bool] -or !$row.pass -or ($row.bytes -isnot [long] -and $row.bytes -isnot [int]) -or
        $row.bytes -ne (Get-Item -LiteralPath $path).Length) {
        throw "Invalid generated hash or size for $path"
    }
}
$actual = [IO.File]::ReadAllBytes('docs/generated_artifact_hashes.sha256')
if ([Convert]::ToBase64String($actual) -cne [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($manifest))) {
    throw 'Generated artifact manifest changed'
}
$prior = (Get-FileHash $report).Hash
foreach ($invalid in @(
    @{ words = @('--mode','frontend','--report',$report) }
    @{ words = @('--mode','hashes','--report',$report,'--report',$report) }
    @{ words = @('--mode','hashes','--report','_build/../invalid.json') }
)) {
    & $coil toolchain release generated @($invalid.words)
    if ($LASTEXITCODE -ne 2 -or (Get-FileHash $report).Hash -cne $prior) {
        throw 'Invalid generated report request accepted or original output changed'
    }
}
exit 0
