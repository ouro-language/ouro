"""Oracle, failure and replay tests for the five native optimization profiles."""
import io
import hashlib
import json
import os
import sys
import unittest
from argparse import Namespace
from contextlib import redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from ourosmith import optimization as opt
from ourosmith.limits import RunResult, run_limited
from ourosmith import optimization_smt as smt


def _result(code, status="ok", stderr=""):
    return RunResult(status, code, "", stderr, 0, 0)


class OptimizationTests(unittest.TestCase):
    @unittest.skipUnless(os.name == "nt", "Win64 exit status propagation")
    def test_child_preserves_every_result_bit(self):
        tagged_value = 0x41fedcba
        result = run_limited([sys.executable, "-c", f"import sys; sys.exit({tagged_value})"], timeout_s=10, memory_mb=256)
        self.assertEqual((result.status, result.returncode), ("ok", tagged_value))

    def test_wrap_and_operand_order(self):
        examples = (("add", 0xffffffff, 2, 1, 1), ("sub", 1, 3, 0xfffffffe, 2),
                    ("mul", 0x80000001, 2, 2, 2), ("and", 0xf0f0, 0xff, 0xf0, 0xf0),
                    ("or", 0xf0f0, 0xff, 0xf0ff, 0xf0ff), ("xor", 0xf0f0, 0xff, 0xf00f, 0xf00f))
        for op, start, literal, forward, reverse in examples:
            for rev, expected in ((False, forward), (True, reverse)):
                case = opt.Case(start, ((op, literal, rev),))
                self.assertEqual(opt.reference(case), expected)
                operands = f"(bits {literal}) word" if rev else f"word (bits {literal})"
                self.assertIn(f":= (word_{op} {operands});", opt.render(case))
                encoded = expected ^ opt.exit_mask(expected)
                self.assertEqual(encoded >> 24, 0x41)
                self.assertEqual(encoded ^ opt.exit_mask(expected), expected)

    def test_deterministic_generation(self):
        seen = set()
        for seed in range(32):
            case = opt.generate(seed)
            self.assertEqual(case, opt.generate(seed))
            self.assertEqual(case.start, opt.MASK)
            self.assertEqual(case.steps[0][0], "add")
            self.assertGreater(case.steps[0][1], 0)
            self.assertEqual(case.steps[-1][::2], ("sub", True))
            seen.update(op for op, _, _ in case.steps)
        self.assertEqual(seen, set(opt.KEYS))
        self.assertNotEqual(opt.generate(1), opt.generate(2))

    def test_build_matrix_and_observation(self):
        case = opt.generate(17)
        expected = opt.reference(case)
        requests = []
        with TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            producer = root / "producer.exe"
            def execute(argv, *, cwd, timeout_s, memory_mb):
                self.assertEqual((timeout_s, memory_mb), (3, 500))
                if len(argv) == 1:
                    wrong = int(Path(argv[0]).name == "O3-fat.exe")
                    return _result((expected ^ opt.exit_mask(expected)) + wrong)
                source, image = root / argv[3], root / argv[5]
                self.assertEqual(source.read_text(encoding="utf-8"), opt.render(case))
                self.assertEqual(argv[:3], [str(producer), "--coil-dispatch", "build"])
                self.assertEqual(argv[4::2], ["--out", "--opt-level", "--lto", "--incremental"])
                self.assertEqual(cwd, root)
                requests.append(tuple(argv[7::2]))
                image.write_bytes(b"test")
                return _result(0)
            with patch.object(opt, "ROOT", root), patch.object(opt, "run_limited", side_effect=execute):
                rows = opt.observe(case, opt.PROFILES, producer, root, 3, 500)
        self.assertEqual(requests, [("0", "off", "false"), ("1", "off", "false"), ("2", "off", "false"),
                                    ("3", "off", "false"), ("3", "fat", "false")])
        self.assertEqual([k for k, row in rows.items() if row["status"] == "wrong-result"], ["O3-fat"])
        self.assertEqual(rows["O0"]["word"], expected)

    def test_incomplete_execution_blocks(self):
        case = opt.generate(0)
        with TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            image = root / "O0.exe"
            image.write_bytes(b"stale")
            def measure(*responses):
                def execute(argv, **_kwargs):
                    if len(argv) != 1 and len(responses) > 1:
                        image.write_bytes(b"test")
                    return responses[len(argv) == 1]
                with patch.object(opt, "ROOT", root), patch.object(opt, "run_limited", side_effect=execute):
                    return opt.observe(case, ["O0"], root / "builder", root, 2, 300)["O0"]
            self.assertEqual(measure(_result(0))["reason"], "missing-image")
            self.assertEqual(measure(_result(1))["status"], "build-error")
            self.assertEqual(measure(_result(0), _result(None, "timeout"))["reason"], "timeout")
            self.assertEqual(measure(_result(0), _result(0xc0000005))["reason"], "exception-status")

    def test_shrink_save_and_replay_swapped_subtraction(self):
        def faulty_profile(case, profiles, *_):
            swapped = opt.Case(case.start, tuple((op, x, False if op == "sub" else r) for op, x, r in case.steps))
            return {p: {"status": "wrong-result" if p == "O3-fat" and opt.reference(swapped) != opt.reference(case)
                       else "pass"} for p in profiles}
        with TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            producer = root / "producer.exe"
            producer.write_bytes(b"test producer")
            out = root / "run"
            args = Namespace(producer=producer, seed=17, seeds=1, out=out, replay=None, timeout=1, memory_mb=1024, shrink_budget=30)
            with patch.object(opt, "WINDOWS", True), patch.object(opt, "ROOT", root), patch.object(opt, "compiler_path", return_value=producer), \
                    patch.object(opt, "observe", side_effect=faulty_profile), redirect_stdout(io.StringIO()):
                self.assertEqual(opt.run(args), 1)
                report = json.loads((out / "report.json").read_text())
                finding = out / report["cases"][0]["finding"]
                data = json.loads(finding.read_text())
                seed, shrunk = opt.replay_case(finding)
                self.assertEqual(seed, 17)
                self.assertEqual(len(shrunk.steps), 1)
                self.assertEqual(shrunk.steps[0][::2], ("sub", True))
                self.assertEqual(data["source"], finding.with_suffix(".ouro").read_text())
                self.assertFalse(report["pass"])
                args.replay, args.seeds, args.seed, args.out = finding, None, None, root / "replay"
                self.assertEqual(opt.run(args), 1)
                repeated = json.loads((args.out / "findings" / finding.name).read_text())
                self.assertEqual(data["source"], repeated["source"])
                self.assertEqual(repeated["shrink_trials"], 0)
                args.out = root / "fixed"
                with patch.object(opt, "observe", return_value={p: {"status": "pass"} for p in opt.PROFILES}):
                    self.assertEqual(opt.run(args), 0)
                fixed = json.loads((args.out / "report.json").read_text())
                self.assertTrue(fixed["pass"])
                self.assertEqual(fixed["cases"][0]["recipe"], shrunk.recipe())
                data["source"] += "invalid"
                finding.write_text(json.dumps(data))
                with self.assertRaisesRegex(ValueError, "source or expectation"):
                    opt.run(args)
                self.assertFalse(json.loads((args.out / "report.json").read_text())["pass"])

    def test_shrinker_rejects_a_different_failure(self):
        case = opt.generate(11)
        observed = {"O0": {"status": "pass"}, "O3": {"status": "wrong-result"}}
        def broken(_):
            return {"O0": {"status": "wrong-result"}, "O3": {"status": "wrong-result"}}
        self.assertEqual(opt.minimize(case, observed, broken, 3), (case, observed, 3))
        exception = {"O3": {"status": "execution-error", "reason": "exception-status", "exit": 0xc0000005}}
        def another_status(_):
            return {"O3": {"status": "execution-error", "reason": "exception-status", "exit": 0xc0000094}}
        self.assertEqual(opt.minimize(case, exception, another_status, 2), (case, exception, 2))
        timeout = {"O3": {"status": "execution-error", "reason": "timeout"}}
        self.assertEqual(opt.minimize(case, timeout, self.fail, 2), (case, timeout, 0))

    def test_smt_simplification(self):
        steps = (("and", opt.MASK, True), ("sub", 1, False), ("add", 2, True),
                 ("xor", 9, False), ("xor", 9, True), ("or", 0, False),
                 ("mul", 3, True), ("mul", 7, False), ("sub", 12, True))
        short = smt.simplify(steps)
        self.assertEqual(short, (("add", 1, False), ("mul", 21, False), ("sub", 12, True)))
        for seed in range(32):
            case = opt.generate(seed)
            for value in (0, 1, opt.MASK, opt.reference(case)):
                self.assertEqual(opt.reference(opt.Case(value, case.steps)),
                                 opt.reference(opt.Case(value, smt.simplify(case.steps))))

    def test_smt_cli_and_untrusted_cache(self):
        original, swapped = (("sub", 5, False),), (("sub", 5, True),)
        model = "sat\n((x #x00000000) (lhs #xfffffffb) (rhs #x00000005) (at_start #x00000000))"
        with TemporaryDirectory() as directory:
            root = Path(directory)
            executable = root / "z3.exe"
            executable.write_bytes(b"selected mock CLI")
            def response(stdout):
                return RunResult("ok", 0, stdout, "", 0, 0)
            with patch("ourosmith.limits.run_limited") as invoke:
                invoke.return_value = response("Z3 version 4.15.4")
                solver = smt.Solver(executable, root / "cache", 5, 400)
                self.assertEqual(invoke.call_args.args[0], [str(executable.resolve()), "-version"])
                self.assertIsNone(invoke.call_args.kwargs["stdin_text"])
                invoke.return_value = response("unsat")
                correct = solver.check(original, smt.simplify(original), 5, 0)
                query = invoke.call_args.kwargs["stdin_text"]
                self.assertIn("(set-logic QF_BV)", query)
                self.assertIn("(declare-const x (_ BitVec 32))", query)
                self.assertIn("(bvsub word #x00000005)", query)
                self.assertIn("(bvadd ((_ zero_extend 32) word) #x00000000fffffffb)", query)
                self.assertIn("(_ extract 31 0)", query)
                self.assertEqual(invoke.call_args.args[0], [str(executable.resolve()), "-in", "-smt2"])
                self.assertEqual(invoke.call_args.kwargs["timeout_s"], 5)
                self.assertEqual(invoke.call_args.kwargs["memory_mb"], 400)
                self.assertEqual(invoke.call_args.kwargs["cwd"], solver.cache)
                self.assertEqual(invoke.call_args.kwargs["env"]["TEMP"], str(solver.cache))
                self.assertFalse(correct["cache_hit"])
                self.assertTrue(solver.check(original, smt.simplify(original), 5, 0)["cache_hit"])
                self.assertEqual(invoke.call_count, 2)
                next(solver.cache.glob("*.json")).write_text("[" * 2000 + "]" * 2000)
                self.assertFalse(solver.check(original, smt.simplify(original), 5, 0)["cache_hit"])
                invoke.side_effect = [response("sat"), response(model)]
                negative = solver.check(original, swapped, 5, 0)
                self.assertEqual(negative["status"], "wrong-result")
                self.assertEqual(negative["violations"], ["equivalence"])
                self.assertEqual(negative["model"], {"x": 0, "lhs": opt.MASK - 4, "rhs": 5, "at_start": 0})
                negative_query = invoke.call_args_list[-2].kwargs["stdin_text"]
                key = {"schema": smt.SCHEMA, "solver": solver.identity, "query": negative_query}
                digest = hashlib.sha256(json.dumps(key, sort_keys=True).encode()).hexdigest()
                (root / "cache" / (digest + ".json")).write_text(json.dumps({"key": key, "verdict": "unsat"}))
                invoke.side_effect = [response("sat"), response(model)]
                self.assertEqual(solver.check(original, swapped, 5, 0), negative)
                invoke.side_effect = [response("sat"), response(model.replace("fffffffb", "00000001"))]
                with self.assertRaisesRegex(ValueError, "counterexample failed replay"):
                    solver.check(original, swapped, 5, 0)
                invoke.side_effect = [response("unknown")]
                self.assertEqual(solver.check(original, original, 5, 99)["status"], "solver-error")
                with self.assertRaisesRegex(ValueError, "invalid U32 solver operation"):
                    solver.check((("xor) (anything", 4, False),), original, 5, 0)
                executable.write_bytes(b"replaced")
                with self.assertRaisesRegex(ValueError, "changed"):
                    solver.verify()

    def test_smt_regression_requires_explicit_solver(self):
        with TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            producer = root / "producer.exe"
            producer.write_bytes(b"compiler")
            out = root / "run"
            args = Namespace(producer=producer, seed=3, seeds=1, out=out, replay=None, timeout=1,
                             memory_mb=1024, shrink_budget=0, z3=str(root / "z3.exe"))
            native = {profile: {"status": "pass"} for profile in opt.PROFILES}
            with patch.object(opt, "WINDOWS", True), patch.object(opt, "ROOT", root), \
                    patch.object(opt, "compiler_path", return_value=producer), patch.object(opt, "observe", return_value=native), \
                    patch.object(smt, "Solver") as solver_type, redirect_stdout(io.StringIO()):
                solver = solver_type.return_value
                solver.identity, solver.path = {"version": "test"}, Path(args.z3)
                solver.controls.return_value = {"pass": True}
                solver.check.return_value = {"status": "wrong-result", "reason": "smt-counterexample"}
                self.assertEqual(opt.run(args), 1)
                report = json.loads((out / "report.json").read_text())
                row = report["cases"][0]
                self.assertEqual(set(row["profiles"]), set(opt.PROFILES))
                self.assertEqual(row["smt"]["status"], "wrong-result")
                finding = out / row["finding"]
                self.assertEqual(json.loads(finding.read_text())["replay"][-2:], ["--z3", args.z3])
                args.z3, args.replay, args.seeds = None, finding, None
                with self.assertRaisesRegex(ValueError, "explicitly selected --z3"):
                    opt.run(args)

    def test_smt_rejects_redirected_output_directory(self):
        with TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            out, outside = root / "out", root / "outside"
            out.mkdir()
            outside.mkdir()
            resolve = Path.resolve
            def redirected(path, *, strict=False):
                return outside if path == out / "smt-cache" else resolve(path, strict=strict)
            producer = root / "builder"
            producer.write_bytes(b"test")
            args = Namespace(producer=producer, seed=3, seeds=1, out=out, replay=None, timeout=1,
                             memory_mb=1024, shrink_budget=0, z3=str(root / "z3.exe"))
            with patch.object(opt, "WINDOWS", True), patch.object(opt, "ROOT", root), \
                    patch.object(opt, "compiler_path", return_value=producer), patch.object(smt, "Solver") as solver, \
                    patch.object(Path, "resolve", autospec=True, side_effect=redirected):
                with self.assertRaisesRegex(ValueError, "Z3 cache escapes"):
                    opt.run(args)
                solver.assert_not_called()
                self.assertEqual(list(outside.iterdir()), [])
