"""Tests for the external process observer. No synthetic row can enter stage evidence."""
from __future__ import annotations

import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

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
    if len(set(names)) != len(names) or len(names) != 92:
        raise ValueError("unexpected native CLI laws")
    lines = [f"PRECISION_OK {name}" for name in names]
    lines.append(f"PRECISION_SUITE native-cli-check rows={len(names)}")
    return ("\n".join(lines) + "\n").encode()


class PlanTests(unittest.TestCase):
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
