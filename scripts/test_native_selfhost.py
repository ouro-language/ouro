"""Tests for the external process observer. No synthetic row can enter stage evidence."""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import native_selfhost as stage

ROOT = Path(__file__).resolve().parents[1]
WATCH = ROOT / "_build/p7/watch.exe"


def cli_oracle():
    """Follow main's append order and precision_run without executing the compiler."""
    def labels(text):
        return re.findall(r'MkPair String Bool "(native-cli-check/[^"]+)"', text)

    def source(name):
        return (ROOT / "tests" / name).read_text(encoding="utf-8")

    work, laws = source("native_cli_check_tests.ouro").split("def native_cli_check_laws")
    laws, main = laws.split("def main : IO Unit")
    names = (labels(laws) + labels(source("native_cli_type_locations.ouro")) + labels(main)
             + labels(work) + labels(source("native_cli_work_erasure.ouro")))
    if len(set(names)) != len(names) or len(names) != 93:
        raise ValueError("unexpected native CLI laws")
    lines = [f"PRECISION_OK {name}" for name in names]
    lines.append(f"PRECISION_SUITE native-cli-check rows={len(names)}")
    return ("\n".join(lines) + "\n").encode()


def seed_receipt(root, graph, head):
    """Test the consumer's file bindings with an isolated, synthetic report."""
    directory = stage.DIR / "N3"
    (root / directory).mkdir(parents=True)
    digest = stage.hash_json(graph)
    parent = {"path": stage.P.as_posix(), "sha256": "a" * 64}
    rows, tests = [], []
    summary = dict(status="pass", provenance_accepted=True, behavior_accepted=True,
                   converged=True, mismatch_count=0, hard_errors=[])
    report = dict(kind=stage.evidence.NATIVE_REPORT_KIND, summary=summary, repo=dict(git_head=head),
                  inputs=graph, inputs_sha256=digest, producer=dict(image=parent), stages=rows, tests=tests)
    for name in stage.STAGES:
        image = {"path": stage.stage_image(name).as_posix(), "sha256": ("b" if name == "N1" else "c") * 64}
        rows.append(dict(stage=name, image=image, status="pass", process_status="ok", exit_code=0,
                         source_revision=head, producer=parent,
                         producer_after_sha256=parent["sha256"], inputs_sha256=digest, inputs_after_sha256=digest))
        parent = image
        if name != "N1":
            tests.extend(dict(stage=name, suite=suite, compiler=image, status="pass", process_status="ok",
                              exit_code=0, skipped=0, source_revision=head)
                         for suite in stage.SUITES)
    report["comparisons"] = [dict(policy="all-file-bytes", status="pass", left=rows[1]["image"], right=rows[2]["image"])]
    last = rows[2]
    last["pe"] = {"sha256": last["image"]["sha256"], "timestamp": 0}
    for field, name in (("job", "job.json"), ("after", "after.json"), ("before", "before.json"),
                        ("command_file", "command.bin"), ("stdout", "stdout"), ("stderr", "stderr")):
        path = directory / name
        data = {"source_revision": head, "run_id": "42"} if field == "before" else {}
        (root / path).write_bytes(json.dumps(data).encode())
        last[field] = stage.ref(path)
    for name, row in (("origin", rows[1]["image"]), ("inputs", graph), ("stage", last)):
        (root / directory / (name + ".json")).write_bytes(json.dumps(row).encode())
    (root / stage.DIR / "evidence.json").write_bytes(json.dumps(report).encode())
    return report


class SeedTests(unittest.TestCase):
    def test_seed_preserves_json_number_types(self):
        head = "1" * 40
        graph = {"units": ["a.ouro"], "config": {"fuel": 200000}}
        with tempfile.TemporaryDirectory() as work, patch.object(stage, "ROOT", Path(work)), \
                patch.object(stage, "inputs", return_value=graph), patch.object(stage, "inspect") as inspect:
            report = seed_receipt(Path(work), graph, head)
            last = report["stages"][2]
            inspect.return_value = last["pe"]
            directory = Path(work) / stage.DIR / "N3"
            for name, row, changed in (("stage", last, dict(last, exit_code=False)),
                                       ("stage", last, dict(last, pe=dict(last["pe"], timestamp=0.0))),
                                       ("inputs", graph, dict(graph, config={"fuel": 200000.0}))):
                path = directory / (name + ".json")
                path.write_bytes(json.dumps(changed).encode())
                with self.subTest(name=name), self.assertRaises(ValueError):
                    stage.verify_downloaded_seed("42", head)
                path.write_bytes(json.dumps(row, sort_keys=True, indent=2).encode())
            stage.verify_downloaded_seed("42", head)
            inspect.return_value = dict(last["pe"], timestamp=False)
            with self.assertRaises(ValueError):
                stage.verify_downloaded_seed("42", head)

    def test_seed_requires_the_whole_download(self):
        head = "1" * 40
        graph = {"units": ["a.ouro", "b.ouro"]}
        with tempfile.TemporaryDirectory() as work, patch.object(stage, "ROOT", Path(work)), \
                patch.object(stage, "inputs", return_value=graph), patch.object(stage, "inspect") as inspect:
            report = seed_receipt(Path(work), graph, head)
            inspect.return_value = report["stages"][2]["pe"]
            stage.verify_downloaded_seed("42", head)
            with self.assertRaises(ValueError):
                stage.verify_downloaded_seed("43", head)
            for path in (Path(work) / stage.DIR / "N3").iterdir():
                original = path.read_bytes()
                path.write_bytes(b"{}" if original != b"{}" else b"changed")
                with self.subTest(path=path.name), self.assertRaises(ValueError):
                    stage.verify_downloaded_seed("42", head)
                path.write_bytes(original)
            stage.verify_downloaded_seed("42", head)

    def test_seed_requires_the_accepted_chain(self):
        head = "1" * 40
        graph = {"units": ["a.ouro", "b.ouro"]}
        with tempfile.TemporaryDirectory() as work, patch.object(stage, "ROOT", Path(work)):
            report = seed_receipt(Path(work), graph, head)
        with self.assertRaises(ValueError):
            stage.accepted_seed(report, {"units": graph["units"][::-1]}, head)
        for obj, key, value in ((report["summary"], "behavior_accepted", False),
                                (report["summary"], "provenance_accepted", False),
                                (report["summary"], "mismatch_count", False),
                                (report["summary"], "mismatch_count", 0.0),
                                (report["stages"][2], "exit_code", False),
                                (report["stages"][1], "process_status", "failed"),
                                (report["stages"][1], "producer", report["producer"]["image"]),
                                (report["stages"][0], "inputs_after_sha256", "0" * 64),
                                (report["comparisons"][0], "policy", "prefix"),
                                (report["tests"][0], "skipped", 1),
                                (report["tests"][0], "skipped", 0.0),
                                (report["tests"][0], "skipped", False),
                                (report["tests"][1], "exit_code", 0.0),
                                (report["tests"][2], "process_status", "timeout"),
                                (report["tests"][1], "compiler", report["producer"]["image"]),
                                (report, "tests", report["tests"][:-1])):
            original = obj[key]
            obj[key] = value
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                stage.accepted_seed(report, graph, head)
            obj[key] = original
        self.assertEqual(stage.accepted_seed(report, graph, head), report["stages"][2])


class PlanTests(unittest.TestCase):
    def test_hosted_regressions_cover_each_suite_once(self):
        workflow = (ROOT / ".github/workflows/ouro-native-selfhost.yml").read_text(encoding="utf-8")
        job = workflow.split("\n  regressions:\n", 1)[1].split("\n  observer:\n", 1)[0]
        self.assertEqual(re.findall(r"^      max-parallel: (\d+)$", job, re.MULTILINE), ["2"])
        groups = re.findall(r"^          - group: (\d+)\n            suites: (.+)$", job, re.MULTILINE)
        self.assertEqual([group for group, _ in groups], ["1", "2", "3", "4"])
        expected = (
            "native_managed_workers native_fast_nat native_lower native_mir native_gc native_codegen_phase "
            "native_managed_split compiler_structural compiler_incremental_units compiler_native_syntax "
            "native_string_intrinsic_value compiler_module_names compiler_startup_helper compiler_driver "
            "native_live native_pe compiler_scale_structure compiler_primitive_registry native_managed_phase"
        ).split()
        self.assertCountEqual([suite for _, row in groups for suite in row.split()], expected)
        self.assertTrue(all(4 <= len(row.split()) <= 5 for _, row in groups))
        self.assertIn("    needs: producer\n", job)
        self.assertIn("      fail-fast: false\n", job)
        self.assertNotIn("continue-on-error:", job)
        self.assertIn("          SUITES: ${{ matrix.suites }}", job)
        self.assertIn(r"$suites = $env:SUITES -split '\s+'", job)
        self.assertEqual(job.count("foreach ($suite in $suites) {"), 2)
        self.assertIn("        id: seed\n        background: true", job)
        steps = ["id: seed", "Set up host Python", "Verify Windows gcc", "wait: seed",
                 "python scripts/native_tool_build.py @buildArgs", "if ($LASTEXITCODE -ne 0) { throw \"Build failed",
                 "& (Resolve-Path $exe).Path", "if ($LASTEXITCODE -ne 0) { throw \"Tests failed"]
        positions = [job.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("'--compiler', '_build/c/ouro1', '--fuel', '60000', '--cache'", job)
        self.assertIn("""@('--tool', "tests/${suite}_tests.ouro", "_build/p7/laws/$suite.exe")""", job)
        verify = workflow.split("\n  verify:\n", 1)[1]
        self.assertRegex(verify, r"(?m)^    needs: \[ [^\n]*\bregressions\b")

    def test_runtime_read_fixture_has_exact_byte_budget(self):
        plan, fixtures = stage.behavior_plan("runtime", stage.DIR / "N2-runtime")
        self.assertIn(stage.READ_AT_CAP, fixtures)
        self.assertEqual((ROOT / stage.READ_AT_CAP).read_bytes(), b"hello\n")
        cases = {case.name: case for group in plan.values() for case in group}
        self.assertEqual(cases["read-at-cap"].args, (stage.READ_AT_CAP, "6"))
        self.assertEqual(cases["reject-over-cap"].args, (stage.READ_AT_CAP, "5"))

    def test_exact_cli_laws(self):
        self.assertEqual((ROOT / "tests/native_stage/cli-check.golden").read_bytes(), cli_oracle())

    def test_sources_and_oracles_exist_and_cover_both_outcomes(self):
        for suite in stage.SUITES:
            plan, fixtures = stage.behavior_plan(suite, stage.DIR / ("N2-" + suite))
            cases = [case for group in plan.values() for case in group]
            self.assertTrue(any(c.status in (0, 42) for c in cases))
            self.assertTrue(any(c.status in (1, 73) for c in cases))
            self.assertEqual(len(set(c.name for c in cases)), len(cases))
            for entry in plan:
                if entry:
                    self.assertIn(entry, stage.inputs(entry)["units"])
            for name in [*fixtures, *(p for c in cases for p in (c.stdout, c.stderr))]:
                self.assertEqual(stage.ref(name)["path"], name)
                self.assertNotIn("_build", Path(name).parts)

    def test_native_command_has_the_complete_ordered_closure(self):
        graph = stage.inputs()
        for name in stage.STAGES:
            argv = stage.emission_argv(stage.previous(name), stage.stage_image(name), graph)
            self.assertEqual(argv[1], stage.evidence.NATIVE_ENTRY)
            self.assertEqual(argv[3:], stage.evidence.native_units(ROOT, argv[1]))
            self.assertLessEqual(len(subprocess.list2cmdline(argv).encode("utf-16-le")), 65532)

    def test_case_is_bound_to_the_expected_executable(self):
        tool = stage.stage_image("N2")
        case = stage.Case("version", ("--version",), 0)
        row = dict(argv=[tool.as_posix(), "--version"], producer=dict(path=tool.as_posix()))
        stage.verify_case_command(row, case, tool)
        with self.assertRaises(ValueError):
            stage.verify_case_command(row, case, stage.stage_image("N3"))
        with self.assertRaises(ValueError):
            stage.verify_case_command(dict(row, producer=dict(path="other.exe")), case, tool)
        with self.assertRaises(ValueError):
            stage.verify_case_command(dict(row, argv=[tool.as_posix()]), case, tool)

    def test_observer_rejects_mismatched_job_or_command(self):
        argv = ["test.exe", "one two"]
        row = dict(command_line=subprocess.list2cmdline(argv), argv=argv, cwd=str(ROOT),
                   image=str(ROOT / "test.exe"), pid=16, observer_pid=20, thread_id=28,
                   initial_active=1, total_processes=1, active_limit=1, active_processes=0,
                   terminated_by_limit=0, job_flags=0x2008, peak_commit_bytes=100, elapsed_ms=1,
                   environment=dict(SystemRoot="w", windir="w", TEMP="t", TMP="t", PATH=""))
        stage.check_job(row, argv, ROOT)
        for key, value in (("job_flags", 0x3008), ("active_processes", 1), ("initial_active", 2),
                           ("total_processes", 2), ("active_limit", 0), ("terminated_by_limit", 1),
                           ("peak_commit_bytes", 0), ("observer_pid", 16), ("command_line", "test.exe"),
                           ("argv", argv[::-1]), ("cwd", str(ROOT.parent)), ("image", str(ROOT / "wrong.exe")),
                           ("environment", dict(row["environment"], PATH="tools"))):
            with self.subTest(field=key), self.assertRaises(ValueError):
                stage.check_job(dict(row, **{key: value}), argv, ROOT)


@unittest.skipUnless(sys.platform in {"linux", "win32"}, "requires PowerShell on Linux or Windows")
class RebuildTransferTests(unittest.TestCase):
    """Run the actual receiver on a fixture outside the real stage directories."""

    def observe(self, case, *, retired_unit=None, missing_required=None):
        with tempfile.TemporaryDirectory(prefix="native transfer ") as folder:
            root = Path(folder)
            source = root / "source"
            observer = root / "observe.ps1"
            observer.write_bytes((ROOT / ".github/scripts/native-rebuild.ps1").read_bytes())
            entry = "tools/native_build.ouro"
            order = root / "compiler.units"
            order.write_bytes((entry + "\n").encode())
            manifest = source / stage.SOURCE_MANIFEST
            names = sorted((stage.SOURCE_METADATA - {stage.SOURCE_MANIFEST}) | {entry, *stage.SOURCE_RUNTIME_MODULES})
            if missing_required is not None:
                names.remove(missing_required)
            if case == "unknown fragment":
                names.append("quality/api_surface/practical-workflow-extra.tsv")
                names.sort()
            if case == "unlisted adapter":
                names.append("runtime/windows_extra.c")
                names.sort()
            if retired_unit is not None:
                names.append(retired_unit)
                names.sort()
            for name in names:
                (source / name).parent.mkdir(parents=True, exist_ok=True)
                (source / name).write_bytes(b"fixture\n")
            manifest.write_bytes("".join(f"{stage.sha256_file(source / name)}  {name}\n" for name in names).encode())
            seed = root / "N1.exe"
            inputs_only = case in {"inputs", "missing member", "retired unit", "unlisted adapter"}
            if inputs_only:
                seed.write_bytes(b"input fixture\n")
            else:
                copy = "/bin/ln" if case == "linked image" else "/bin/cp"
                action = {"changed source": 'echo changed >> "$1"', "changed image": 'echo changed >> "$2"',
                          "added sidecar": "echo extra > ../N1.exe.local", "stderr": "echo error >&2",
                          "stdout": "echo extra"}.get(case, "")
                seed.write_bytes(('#!/bin/sh\nset -eu\n[ -z "$PATH" ]\n[ "$#" = 3 ]\n'
                                  f'[ "$1" = "{entry}" ]\n[ "$3" = "$1" ]\n{copy} "$0" "$2"\n'
                                  f'printf "%s\\n" "$2"\n{action}\n').encode())
                seed.chmod(0o700)
            env = dict(os.environ, OBSERVER_SHA256=stage.sha256_file(observer), UNITS_SHA256=stage.sha256_file(order),
                       MANIFEST_SHA256=stage.sha256_file(manifest), P7_COMPILER_SHA256=stage.sha256_file(seed),
                       SystemRoot=os.environ.get("SystemRoot", "/"), GITHUB_SHA="1" * 40)
            if case == "extra directory":
                (source / "tools/hosted").mkdir()
            elif case == "alias":
                (source / "alias").symlink_to(source / "tools")
            elif case == "untrusted order":
                order.write_bytes(b"tools/other.ouro\n")
            elif case == "stale image":
                (root / "N2.exe").write_bytes(seed.read_bytes())
            if inputs_only or case in {"valid", "extra directory", "unknown fragment", "untrusted order"}:
                probe = subprocess.run(["pwsh", "-NoProfile", "-File", str(observer), "-Stage", "Inputs"],
                                       env=env, capture_output=True, timeout=60, text=True)
                accepted = case in {"valid", "inputs"}
                self.assertEqual(probe.returncode == 0, accepted, (probe.stdout, probe.stderr))
                if accepted:
                    self.assertEqual(probe.stdout.strip(), f"NATIVE_INPUTS_OK files={len(names) + 1}")
                self.assertFalse((root / "Inputs.exe").exists() or (root / "Inputs.json").exists())
                if retired_unit is not None:
                    self.assertIn(f"Retired native source {retired_unit}", probe.stderr)
                if missing_required is not None:
                    reason = ("Missing runtime module" if missing_required in stage.SOURCE_RUNTIME_MODULES
                              else "Missing required metadata")
                    self.assertIn(f"{reason} {missing_required}", probe.stderr)
                if case == "unlisted adapter":
                    self.assertIn("Malformed source manifest row", probe.stderr)
                if inputs_only:
                    return
            for name in ("N2", "N3"):
                result = subprocess.run(["pwsh", "-NoProfile", "-File", str(observer), "-Stage", name],
                                        env=env, capture_output=True, timeout=60, text=True)
                receipt = root / (name + ".json")
                if case != "valid" and (case != "replaced receipt" or name == "N3"):
                    self.assertNotEqual(result.returncode, 0)
                    if case == "unknown fragment":
                        self.assertIn("Malformed source manifest row", result.stderr)
                    self.assertFalse(receipt.exists())
                    return
                self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
                self.assertEqual(result.stdout, f"NATIVE_REBUILD_OK {name} units=1\n")
                self.assertEqual((root / (name + ".exe")).read_bytes(), seed.read_bytes())
                row = json.loads(receipt.read_bytes())
                self.assertEqual(row["stage"], name)
                self.assertEqual(row["source_count"], len(names) + 1)
                self.assertEqual(row["compiler_units"], 1)
                self.assertEqual(row["image_sha256"], env["P7_COMPILER_SHA256"])
                self.assertEqual(row["source_manifest_sha256"], env["MANIFEST_SHA256"])
                self.assertEqual(row["ordered_inputs_sha256"], env["UNITS_SHA256"])
                env["PREDECESSOR_RECEIPT_SHA256"] = stage.sha256_file(receipt)
                if case == "replaced receipt":
                    receipt.write_bytes(b"{}")

    @unittest.skipUnless(sys.platform == "linux", "requires the Linux fixture producer")
    def test_two_images_and_receipts(self):
        self.observe("valid")

    def test_inputs_require_metadata_in_matching_manifest(self):
        self.observe("inputs")
        for name in ("Ouro.seal", "quality/diagnostics.json", "quality/api_surface/practical-capability.tsv",
                     "runtime/windows_d3d12.c", "runtime/platform/windows_d3d12.ouro"):
            with self.subTest(name=name):
                self.observe("missing member", missing_required=name)
        self.observe("unlisted adapter")

    def test_reject_retired_units_in_matching_manifest(self):
        for name in (*sorted(stage.SOURCE_RETIRED), "compiler/BackEnd.ouro", "compiler/STAGE0/a.ouro",
                     "compiler/Bootstrap/b.ouro", "runtime/hosted/sub/c.ouro", "tools/Hosted/d.ouro"):
            with self.subTest(name=name):
                self.observe("retired unit", retired_unit=name)

    @unittest.skipUnless(sys.platform == "linux", "requires the Linux fixture producer")
    def test_reject_incomplete_or_changed_transfers(self):
        for case in ("changed source", "changed image", "extra directory", "added sidecar", "alias",
                     "linked image", "untrusted order", "stale image", "replaced receipt", "stdout", "stderr",
                     "unknown fragment"):
            with self.subTest(case=case):
                self.observe(case)


@unittest.skipUnless(sys.platform == "win32", "requires a Windows x64 Job Object")
class WindowsObservationTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.directory = Path(work.name)
        self.command, self.stdout, self.stderr, self.report = (
            self.directory / name for name in ("command", "stdout", "stderr", "report.json")
        )

    def observe(self, argv):
        self.command.write_bytes(subprocess.list2cmdline(argv).encode("utf-16-le"))
        return subprocess.run([WATCH, self.command, self.stdout, self.stderr, self.report],
                              capture_output=True, timeout=30, cwd=ROOT, check=False)

    def test_literal_argv_binary_output_and_no_hosted_selectors(self):
        values = ["", "a b", "test\U0001F600", 'q"uote', "tail\\", "a" * 12500]
        code = ("import os,sys,json;sys.stdout.buffer.write(json.dumps(sys.argv[1:]).encode());"
                "sys.stderr.buffer.write(bytes([255,0,10,13]));"
                "sys.exit(42 if not os.getenv('PATH') and not os.getenv('GITHUB_ACTIONS') else 41)")
        argv = [sys.executable, "-I", "-c", code, *values]
        run = self.observe(argv)
        self.assertEqual(run.returncode, 0, (run.stdout, run.stderr))
        self.assertEqual(json.loads(self.stdout.read_bytes()), values)
        self.assertEqual(self.stderr.read_bytes(), bytes([255, 0, 10, 13]))
        row = json.loads(self.report.read_bytes())
        stage.check_job(row, argv, ROOT)
        self.assertEqual(row["argv"], argv)
        self.assertEqual(row["exit_code"], 42)
        self.assertEqual(row["total_processes"], 1)
        self.assertEqual(row["initial_active"], 1)
        self.assertEqual(row["active_processes"], 0)
        self.assertGreater(row["peak_commit_bytes"], 0)
        self.assertTrue(Path(row["image"]).samefile(sys.executable))
        self.assertNotEqual(row["pid"], row["observer_pid"])
        self.assertEqual(Path(row["cwd"]), ROOT)

    def test_hosted_observer_cannot_pass_as_native(self):
        stage.observer()
        info = stage.inspect(WATCH, hosted=True)
        self.assertEqual(info["sha256"], stage.ref(stage.WATCH)["sha256"])
        with self.assertRaises(ValueError):
            stage.inspect(WATCH, compiler=True)

    def test_refuse_output_alias(self):
        self.stdout.write_bytes(b"existing")
        self.assertNotEqual(self.observe([sys.executable, "-V"]).returncode, 0)
        self.assertEqual(self.stdout.read_bytes(), b"existing")

    def test_child_cannot_run(self):
        child = self.directory / "child"
        payload = "import pathlib;pathlib.Path(" + repr(str(child)) + ").touch()"
        code = ("import subprocess,sys\ntry:\n subprocess.run([sys.executable,'-I','-c',sys.argv[1]])\n"
                "except OSError:\n print('blocked')\n")
        run = self.observe([sys.executable, "-I", "-c", code, payload])
        self.assertFalse(child.exists())
        self.assertTrue(self.report.exists(), (run.stdout, run.stderr))
        self.assertEqual(self.stdout.read_bytes().strip(), b"blocked")
        row = json.loads(self.report.read_bytes())
        self.assertEqual(row["active_limit"], 1)
        self.assertEqual(row["active_processes"], 0)
        if row["total_processes"] > 1 or row["terminated_by_limit"]:
            self.assertNotEqual(run.returncode, 0)


if __name__ == "__main__":
    unittest.main()
