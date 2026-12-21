"""Tests for the external process observer. No synthetic row can enter stage evidence."""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WATCH = ROOT / "_build/p7/watch.exe"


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
        self.assertEqual(row["argv"], argv)
        self.assertEqual(row["exit_code"], 42)
        self.assertEqual(row["total_processes"], 1)
        self.assertEqual(row["initial_active"], 1)
        self.assertEqual(row["active_processes"], 0)
        self.assertGreater(row["peak_commit_bytes"], 0)
        self.assertTrue(Path(row["image"]).samefile(sys.executable))
        self.assertNotEqual(row["pid"], row["observer_pid"])
        self.assertEqual(Path(row["cwd"]), ROOT)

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
