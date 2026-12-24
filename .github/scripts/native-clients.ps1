# Keep the acceptance inventory independent of the provisioning catalog.
# Each group has four clients. Larger source closures share a group with
# smaller ones. Group zero requests the complete inventory for assembly.
param([ValidateRange(0,20)][int]$Group = 0)
$ErrorActionPreference = 'Stop'
$groups = @(
    [ordered]@{
        "ouro-suite-quickstart" = "tests/native_quickstart.ouro"
        "ouro-suite-fs-calls" = "tests/native_fs_bounded_calls.ouro"
        "ouro-suite-fs-status" = "tests/native_managed/source_file_read_status.ouro"
        "ouro-suite-fs-raw" = "tests/native_managed/source_file_read_raw.ouro"
    }
    [ordered]@{
        "ouro-anvil-check" = "tests/native_anvil_surface_check.ouro"
        "ouro-suite-zstd" = "tests/native_zstd_tests.ouro"
        "ouro-suite-hygiene" = "tests/native_hygiene_tests.ouro"
        "ouro-suite-fs-bounded" = "tests/fs_bounded_tests.ouro"
    }
    [ordered]@{
        "ouro-anvil-module" = "tests/native_anvil_module_main.ouro"
        "ouro-suite-platform" = "tests/native_platform_suite.ouro"
        "ouro-suite-anvil-status" = "tests/native_anvil_manifest_status.ouro"
        "ouro-suite-fs-probe" = "tests/native_fs_bounded_probe.ouro"
    }
    [ordered]@{
        "ouro-suite-semantic-session" = "tests/clippy_semantic/session.ouro"
        "ouro-suite-toolchain-child" = "tests/native_managed/toolchain_protocol_child.ouro"
        "ouro-suite-quality" = "tests/native_quality_suite.ouro"
        "ouro-suite-fs-order" = "tests/native_fs_bounded_order_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-semantic-performance" = "tests/clippy_semantic/performance.ouro"
        "ouro-suite-format" = "tests/native_format_suite.ouro"
        "ouro-suite-doc" = "tests/native_doc_suite.ouro"
        "ouro-suite-quality-diagnostics" = "tests/quality_diagnostic_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-structural-report" = "tests/native_structural_report_tests.ouro"
        "ouro-suite-strict" = "tests/native_strict_suite.ouro"
        "ouro-suite-release-sources" = "tests/native_release_sources_tests.ouro"
        "ouro-suite-capture-laws" = "tests/process_capture_bounded_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-anvil-run" = "tests/native_anvil_surface_run.ouro"
        "ouro-suite-check-manifest" = "tests/native_check_manifest.ouro"
        "ouro-suite-cli-args" = "tests/native_cli_args_tests.ouro"
        "ouro-suite-pkg" = "tests/native_pkg_suite.ouro"
    }
    [ordered]@{
        "ouro-suite-lint" = "tests/native_lint_suite.ouro"
        "ouro-suite-toolchain-reader" = "tests/native_toolchain_reader_tests.ouro"
        "ouro-suite-pack" = "tests/native_release_pack_tests.ouro"
        "ouro-suite-replace" = "tests/native_format_replace_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-anvil-typed" = "tests/native_anvil_typed.ouro"
        "ouro-suite-analyze-contracts" = "tests/native_analyze_contracts.ouro"
        "ouro-suite-imports" = "tests/native_imports_suite.ouro"
        "ouro-analyze-report" = "tools/analyze/bounded_report_main.ouro"
    }
    [ordered]@{
        "ouro-suite-anvil-positive" = "tests/native_anvil_positive.ouro"
        "ouro-suite-clippy-closed" = "tests/native_clippy_closed_run.ouro"
        "ouro-suite-shed-cli" = "tests/native_shed_cli_tests.ouro"
        "ouro-suite-release-stage" = "tests/native_managed/release_stage.ouro"
    }
    [ordered]@{
        "ouro-suite-fs-run" = "tests/native_fs_bounded_run.ouro"
        "ouro-suite-syntax" = "tests/native_syntax_suite.ouro"
        "ouro-suite-shed" = "tests/native_shed_tests.ouro"
        "ouro-suite-api" = "tests/native_api_baseline_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-source-laws" = "tests/native_source_laws.ouro"
        "ouro-suite-release-package" = "tests/native_release_package_tests.ouro"
        "ouro-suite-ergonomics" = "tests/native_ergonomics.ouro"
        "ouro-suite-acceptance" = "tests/native_tools_acceptance.ouro"
    }
    [ordered]@{
        "ouro-suite-analyze-inputs" = "tests/native_analyze_inputs.ouro"
        "ouro-suite-toolchain-io" = "tests/native_toolchain_io_tests.ouro"
        "ouro-suite-repo-controls" = "tests/native_repo_controls.ouro"
        "ouro-suite-release-model" = "tests/native_release_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-analyze-project" = "tests/native_analyze_project.ouro"
        "ouro-suite-release-platform" = "tests/native_release_platform_tests.ouro"
        "ouro-suite-user" = "tests/native_user_suite.ouro"
        "ouro-suite-lsp" = "tests/native_lsp_suite.ouro"
    }
    [ordered]@{
        "ouro-suite-anvil-kernel" = "tests/native_anvil_kernel_tests.ouro"
        "ouro-suite-clippy-grade" = "tests/native_clippy_grade.ouro"
        "ouro-suite-release-bundle" = "tests/native_release_bundle_tests.ouro"
        "ouro-suite-quality-inputs" = "tests/quality_input_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-analyze-production" = "tests/native_analyze_production.ouro"
        "ouro-suite-archive" = "tests/native_release_archive_tests.ouro"
        "ouro-suite-release-check" = "tests/native_release_check_tests.ouro"
        "ouro-suite-semantic-wire" = "tests/clippy_semantic/session_wire.ouro"
    }
    [ordered]@{
        "ouro-compiler-smith" = "tests/compiler_smith_runner.ouro"
        "ouro-suite-package-cli" = "tests/native_release_package_cli_tests.ouro"
        "ouro-suite-clippy-precision" = "tests/native_clippy_precision.ouro"
        "ouro-suite-fix" = "tests/native_fix_suite.ouro"
    }
    [ordered]@{
        "ouro-suite-analyze-aggregation" = "tests/native_analyze_aggregation.ouro"
        "ouro-suite-anvil-negative" = "tests/native_anvil_surface_negative.ouro"
        "ouro-suite-runtime-io" = "tests/native_runtime_suite.ouro"
        "ouro-anvil-cache" = "tests/native_anvil_cache_main.ouro"
    }
    [ordered]@{
        "ouro-suite-analyze-provider" = "tests/native_analyze_provider.ouro"
        "ouro-suite-admission" = "tests/native_release_admission_tests.ouro"
        "ouro-suite-clippy-summary" = "tests/native_clippy_summary.ouro"
        "ouro-suite-anvil-surface" = "tests/native_anvil_surface_tests.ouro"
    }
    [ordered]@{
        "ouro-suite-assemble" = "tests/native_release_assemble_tests.ouro"
        "ouro-suite-retained" = "tests/compiler_retained_tests.ouro"
        "ouro-suite-analyze-projection" = "tests/native_analyze_projection.ouro"
        "ouro-fix-laws" = "tests/fix_laws.ouro"
    }
)

$clients = [ordered]@{}
if ($groups.Count -ne 20) { throw 'Unexpected client group count' }
for ($i = 0; $i -lt $groups.Count; $i++) {
    $items = $groups[$i]
    if ($items.Count -ne 4) { throw 'Incomplete client group' }
    foreach ($name in $items.Keys) {
        if ($name -cnotmatch '^ouro-[a-z0-9-]+$' -or
            $items[$name] -cnotmatch '^(tools|tests)/([A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.ouro$') {
            throw "Invalid native client $name"
        }
        $clients.Add($name, $items[$name])
    }
}
if ($Group) { return $groups[$Group - 1] }
return $clients
