# Independent expectations for the Windows builders and the receiver.
# Keep the largest source closures in separate groups of four.
param(
    [Parameter(Mandatory)][ValidateSet('tool','client','companion')][string]$Family,
    [ValidateRange(0,20)][int]$Group = 0
)
$ErrorActionPreference = 'Stop'
if ($Family -eq 'tool') {
    $count = 8
    $groups = @(
    [ordered]@{
        "ouro-eval" = "tools/native_eval_main.ouro"
        "ouro-clippy-grade-firewall" = "tools/clippy/main.ouro"
        "ouro-fmt" = "tools/fmt.ouro"
        "ouro-hygiene" = "tools/native_hygiene.ouro"
    }
    [ordered]@{
        "ouro-fix-check" = "tools/fix/check_main.ouro"
        "ouro-release" = "tools/native_release_main.ouro"
        "ouro-test" = "tools/test/main.ouro"
        "ouro-quality-inputs" = "tools/quality/inventory.ouro"
    }
    [ordered]@{
        "ouro-ci-check" = "tools/ci_gate/native_check_main.ouro"
        "ouro-release-archive" = "tools/native_release_archive_main.ouro"
        "ouro-strict-quality-firewall" = "tools/strict/main.ouro"
        "ouro-api-baseline" = "tools/native_api_baseline.ouro"
    }
    [ordered]@{
        "ouro-clippy-structural" = "tools/clippy/structural_main.ouro"
        "ouro-fix" = "tools/fix/main.ouro"
        "ouro-pkg" = "tools/pkg/main.ouro"
        "ouro-doc" = "tools/doc.ouro"
    }
    [ordered]@{
        "ouro-analyze-drive" = "tools/analyze/drive_main.ouro"
        "ouro-repo-gate" = "tools/repo_gate/main.ouro"
        "ouro-toolchain" = "tools/native_toolchain.ouro"
        "ouro-lint-style" = "tools/lint_style.ouro"
    }
    [ordered]@{
        "ouro-lint" = "tools/lint.ouro"
        "ouro-release-admission" = "tools/native_release_admission_main.ouro"
        "ouro-analyze-base" = "tools/analyze/main.ouro"
        "ouro-shed" = "tools/native_shed.ouro"
    }
    [ordered]@{
        "ouro-lsp" = "tools/lsp.ouro"
        "ouro-analyze" = "tools/analyze/native_main.ouro"
        "ouro-release-check" = "tools/native_release_check_main.ouro"
        "ouro-ci-host-bound" = "tools/ci_gate/native_host_bound_main.ouro"
    }
    [ordered]@{
        "ouro-synthesize" = "tools/lsp_synthesis_worker.ouro"
    }
    )
} elseif ($Family -eq 'client') {
    $count = 20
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
} else {
    # Build these with the native compiler directly. Each key is the
    # installed path relative to the test directory, without .exe.
    $count = 7
    $groups = @(
    [ordered]@{
        "precision/precision-host" = "tests/analyze/precision/host.ouro"
        "clippy/ouro-clippy-grade-invariants" = "tests/clippy_grade_invariants.ouro"
        "clippy/ouro-clippy-laws-process_status" = "tests/clippy_semantic/process_status.ouro"
    }
    [ordered]@{
        "clippy/ouro-clippy-laws" = "tests/clippy_semantic/laws.ouro"
        "precision/precision-kernel_mirror" = "tests/analyze/precision/kernel_mirror.ouro"
        "probes/nat_wide_multiply" = "tests/native_managed/nat_wide_multiply.ouro"
        "loopback/loopback_value" = "tests/native_managed/loopback_value.ouro"
    }
    [ordered]@{
        "precision/precision-style" = "tests/analyze/precision/style.ouro"
        "loopback/native_http" = "tests/native_http_suite.ouro"
        "loopback/loopback" = "tests/native_loopback_tests.ouro"
        "precision/precision-lint" = "tests/analyze/precision/lint.ouro"
    }
    [ordered]@{
        "precision/precision-frontend_helpers" = "tests/analyze/precision/frontend_helpers.ouro"
        "precision/precision-bounded_report" = "tests/analyze/precision/bounded_report.ouro"
        "probes/native_generated_report" = "tests/native_generated_report_tests.ouro"
        "probes/source_small_nat" = "tests/native_managed/source_small_nat.ouro"
    }
    [ordered]@{
        "precision/precision-deadcode_patterns" = "tests/analyze/precision/deadcode_patterns.ouro"
        "precision/precision-format_fix" = "tests/analyze/precision/format_fix.ouro"
        "precision/native_precision_cores" = "tests/native_precision_cores.ouro"
        "probes/native_kernel" = "tests/native_kernel_suite.ouro"
    }
    [ordered]@{
        "probes/native_build_collection" = "tests/native_build_collection_tests.ouro"
        "precision/precision-imports" = "tests/analyze/precision/imports.ouro"
        "precision/precision-absint" = "tests/analyze/precision/absint.ouro"
        "precision/precision-architecture" = "tests/analyze/precision/architecture.ouro"
    }
    [ordered]@{
        "probes/compiler_depth" = "tests/compiler_depth_probe.ouro"
        "probes/compiler_scale" = "tests/compiler_scale_probe.ouro"
        "clippy/native_clippy_probes" = "tests/native_clippy_probes.ouro"
        "loopback/validate_http" = "samples/examples/validate_http.ouro"
    }
    )
}

$all = [ordered]@{}
if ($groups.Count -ne $count -or $Group -gt $count) { throw "Invalid $Family group count or index" }
$pattern = if ($Family -eq 'companion') { '^(clippy|loopback|precision|probes)/[a-z0-9_-]+$' } else { '^ouro-[a-z0-9-]+$' }
for ($i = 0; $i -lt $groups.Count; $i++) {
    $items = $groups[$i]
    $size = if ($Family -eq 'companion' -and $i -eq 0) { 3 } elseif ($Family -eq 'tool' -and $i -eq 7) { 1 } else { 4 }
    if ($items.Count -ne $size) { throw "Incomplete $Family group" }
    foreach ($name in $items.Keys) {
        $sample = $Family -eq 'companion' -and $name -ceq 'loopback/validate_http' -and
            $items[$name] -ceq 'samples/examples/validate_http.ouro'
        if ($name -cnotmatch $pattern -or
            (!$sample -and $items[$name] -cnotmatch '^(tools|tests)/([A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.ouro$')) {
            throw "Invalid native $Family $name"
        }
        $all.Add($name, $items[$name])
    }
}
if ($Group) { return $groups[$Group - 1] }
return $all
