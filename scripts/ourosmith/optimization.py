"""Compare five Win64 builds of a generated, terminating U32 program to a host oracle."""
from __future__ import annotations

import hashlib
import json
import math
import operator
import os
from dataclasses import dataclass
from pathlib import Path
from tempfile import TemporaryDirectory

from ourosmith import ROOT
from ourosmith.host import compiler_path
from ourosmith.limits import run_limited
from ourosmith.rng import Rng
from repo_support import resolve_repo_local_path, sha256_file, write_json_atomic

MASK = (1 << 32) - 1
PROFILES = {"O0": ("0", "off"), "O1": ("1", "off"), "O2": ("2", "off"),
            "O3": ("3", "off"), "O3-fat": ("3", "fat")}
ARITHMETIC = {"add": operator.add, "sub": operator.sub, "mul": operator.mul,
              "and": operator.and_, "or": operator.or_, "xor": operator.xor}
KEYS = {"add": "add.wrap", "sub": "sub.wrap", "mul": "mul.wrap", "and": "and", "or": "or", "xor": "xor"}
SCHEMA = "ouro.anvil.optimization-regression.v1"
WINDOWS = os.name == "nt"


@dataclass(frozen=True)
class Case:
    start: int
    steps: tuple[tuple[str, int, bool], ...]

    def recipe(self):
        return {"start": self.start, "steps": [list(step) for step in self.steps]}


def generate(seed: int) -> Case:
    rng = Rng(seed)
    steps = [("add", rng.between(1, 255), False)]
    for _ in range(rng.between(2, 6)):
        op = rng.choice(tuple(KEYS))
        value = rng.choice((0x80000000, 0x7fffffff, MASK, rng.next_u64() & MASK))
        steps.append((op, value, rng.chance(1, 2)))
    steps.append(("sub", rng.next_u64() & MASK, True))
    return Case(MASK, tuple(steps))


def reference(case: Case) -> int:
    word = case.start
    for op, constant, reversed_args in case.steps:
        args = (constant, word) if reversed_args else (word, constant)
        word = ARITHMETIC[op](*args) & MASK
    return word


def exit_mask(expected: int) -> int:
    # Keep the expected status outside the Win32 failure and exception ranges.
    # XOR still carries every observed result bit to the host.
    return (expected & 0xff000000) ^ 0x41000000


def render(case: Case) -> str:
    source = ['inductive Nat : Type := | Z : Nat | S : Nat -> Nat;',
              'representation Nat := "ouro.nat";',
              'intrinsic Word : Type := "ouro.u32";',
              'intrinsic bits : Nat -> Word := "ouro.u32.literal";',
              'intrinsic Runtime : Type -> Type := "ouro.runtime";',
              'intrinsic pure : (A : Type) -> A -> Runtime A := "ouro.runtime.pure";',
              'intrinsic bind : (A : Type) -> (B : Type) -> Runtime A -> (A -> Runtime B) -> Runtime B := "ouro.runtime.bind";',
              'extern process_id : Runtime Word := "windows-x86_64" "win64" "kernel32.dll" "GetCurrentProcessId" "maygc";']
    operators = {"add", "sub", "xor"} | {op for op, _, _ in case.steps}
    for op in sorted(operators):
        source.append(f'intrinsic word_{op} : Word -> Word -> Word := "ouro.u32.{KEYS[op]}";')
    expression = f"(word_add zero (bits {case.start}))"
    for index in range(0, len(case.steps), 3):
        body = "word"
        for op, value, reversed_args in case.steps[index:index + 3]:
            constant = f"(bits {value})"
            args = f"{constant} {body}" if reversed_args else f"{body} {constant}"
            body = f"(word_{op} {args})"
        source.append(f"private def step_{index} (word : Word) : Word := {body};")
        expression = f"(step_{index} {expression})"
    source.extend(["def main : Runtime Word :=",
                   "    bind Word Word process_id (fun (first : Word) =>",
                   "    bind Word Word process_id (fun (second : Word) =>",
                   "      let zero := word_sub first second in",
                   f"      pure Word (word_xor {expression} (bits {exit_mask(reference(case))}))));"])
    return "\n".join(source) + "\n"


def _word(value):
    return type(value) is int and 0 <= value <= MASK


def replay_case(path: Path, *, z3_enabled=True) -> tuple[int, Case]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or data.get("schema") != SCHEMA:
        raise ValueError("unrecognized optimization regression")
    if "smt" in data and not z3_enabled:
        raise ValueError("this regression requires an explicitly selected --z3")
    recipe = data.get("recipe")
    if not _word(data.get("seed")) or not isinstance(recipe, dict) or not _word(recipe.get("start")):
        raise ValueError("invalid regression seed or initial word")
    steps = recipe.get("steps")
    if not isinstance(steps, list) or len(steps) > 16:
        raise ValueError("invalid regression step count")
    for step in steps:
        if (not isinstance(step, list) or len(step) != 3 or not isinstance(step[0], str)
                or step[0] not in KEYS or not _word(step[1]) or type(step[2]) is not bool):
            raise ValueError("invalid optimization regression step")
    case = Case(recipe["start"], tuple((op, n, rev) for op, n, rev in steps))
    if data.get("source") != render(case) or not _word(data.get("expected")) or data["expected"] != reference(case):
        raise ValueError("saved source or expectation differs from the checked recipe")
    return data["seed"], case


def observe(case, profiles, producer, work, timeout, memory_mb):
    source = work / "program.ouro"
    source.write_text(render(case), encoding="utf-8", newline="\n")
    result = {}
    expected = reference(case)
    for profile in profiles:
        level, lto = PROFILES[profile]
        image = work / f"{profile}.exe"
        image.unlink(missing_ok=True)
        command = [str(producer), "--coil-dispatch", "build", source.relative_to(ROOT).as_posix(), "--out",
                   image.relative_to(ROOT).as_posix(), "--opt-level", level, "--lto", lto, "--incremental", "false"]
        build = run_limited(command, cwd=ROOT, timeout_s=timeout, memory_mb=memory_mb)
        if not build.ok or not image.is_file():
            result[profile] = {"status": "build-error", "reason": build.classify() if not build.ok else "missing-image",
                               "exit": build.returncode, "detail": (build.stdout + build.stderr)[-2048:]}
            continue
        execution = run_limited([str(image)], cwd=work, timeout_s=timeout, memory_mb=memory_mb)
        if execution.status != "ok" or execution.returncode is None:
            result[profile] = {"status": "execution-error", "reason": execution.status, "detail": execution.stderr[-2048:]}
            continue
        code = execution.returncode & MASK
        if code >= 0xc0000000 or execution.stdout or execution.stderr:
            result[profile] = {"status": "execution-error", "reason": "exception-status" if code >= 0xc0000000 else "unexpected-output",
                               "exit": code, "detail": (execution.stdout + execution.stderr)[-2048:]}
            continue
        value = code ^ exit_mask(expected)
        result[profile] = {"status": "pass" if value == expected else "wrong-result", "word": value, "exit": code}
    return result


def smaller(case):
    steps = case.steps
    for size in range(len(steps), 0, -1):
        for start in range(len(steps) - size + 1):
            yield Case(case.start, steps[:start] + steps[start + size:])
    for value in (0, 1):
        if value < case.start:
            yield Case(value, steps)
    for i, (op, constant, rev) in enumerate(steps):
        for value in (0, 1):
            if value < constant:
                yield Case(case.start, steps[:i] + ((op, value, rev),) + steps[i + 1:])


def _failure_signature(observations):
    return {profile: (row["status"], tuple(row["violations"]) if "violations" in row else row.get("reason"),
                      row.get("exit") if row["status"] == "execution-error" else None)
            for profile, row in observations.items()}


def minimize(case, observations, measure, budget):
    used = 0
    attempted = {case}
    # Keep the exact set of profiles with a wrong word. A resource failure
    # or a different affected profile cannot replace this witness.
    signature = _failure_signature(observations)
    if not any(status != "pass" for status, _, _ in signature.values()):
        return case, observations, used
    if any(status not in {"pass", "wrong-result"} and reason != "exception-status" for status, reason, _ in signature.values()):
        return case, observations, used
    while used < budget:
        for trial in smaller(case):
            if trial in attempted:
                continue
            attempted.add(trial)
            used += 1
            seen = measure(trial)
            if _failure_signature(seen) == signature:
                case, observations = trial, seen
                break
            if used == budget:
                return case, observations, used
        else:
            break
    return case, observations, used


def _inputs(args):
    if args.replay:
        if args.seeds is not None:
            raise ValueError("--seeds cannot accompany --replay")
        return [replay_case(Path(args.replay), z3_enabled=bool(getattr(args, "z3", None)))]
    start = 1 if args.seed is None else args.seed
    count = 1 if args.seeds is None else args.seeds
    if not 0 <= start <= MASK or not 1 <= count <= MASK + 1 - start:
        raise ValueError("seeds must be a nonempty unsigned 32-bit range")
    return ((seed, generate(seed)) for seed in range(start, start + count))


def run(args) -> int:
    out = Path(args.out).resolve()
    if out == ROOT or not out.is_relative_to(ROOT):
        raise ValueError("--out must be a directory inside the checkout")
    out.mkdir(parents=True, exist_ok=True)
    report_path = resolve_repo_local_path(out, "report.json", label="optimization report")
    report = {"schema": "ouro.anvil.optimization.v1", "pass": False, "profiles": list(PROFILES), "cases": []}
    write_json_atomic(report_path, report)
    if not WINDOWS:
        raise ValueError("the optimization matrix requires a Win64 execution host")
    if not math.isfinite(args.timeout) or args.timeout <= 0 or args.memory_mb <= 0 or args.shrink_budget < 0:
        raise ValueError("expected positive time and memory limits and a nonnegative shrink budget")
    inputs = _inputs(args)
    producer = compiler_path(args.producer)
    digest = sha256_file(producer)
    report.update(producer_sha256=digest, timeout_s=args.timeout, memory_mb=args.memory_mb)
    solver = None
    if getattr(args, "z3", None):
        from ourosmith.optimization_smt import Solver, simplify
        cache = resolve_repo_local_path(out, "smt-cache", label="Z3 cache")
        solver = Solver(args.z3, cache, args.timeout, args.memory_mb)
        report["z3"] = solver.identity
        try:
            report["z3_controls"] = solver.controls()
        except (OSError, ValueError) as error:
            report["z3_controls"] = {"pass": False, "error": str(error)[-512:]}
        if not report["z3_controls"]["pass"]:
            write_json_atomic(report_path, report)
            print(f"OPTIMIZATION_FAIL Z3 controls report={report_path}")
            return 1
    with TemporaryDirectory(prefix="run-", dir=out) as directory:
        def measure(case):
            results = observe(case, PROFILES, producer, Path(directory), args.timeout, args.memory_mb)
            if results.keys() != PROFILES.keys():
                raise ValueError("incomplete optimization matrix")
            if solver:
                try:
                    results["smt"] = solver.check(case.steps, simplify(case.steps), case.start, reference(case))
                except (OSError, ValueError) as error:
                    results["smt"] = {"status": "solver-error", "reason": "validation-error", "detail": str(error)[-512:]}
            return results
        for seed, original in inputs:
            observations = measure(original)
            row = {"seed": seed, "recipe": original.recipe(), "source_sha256": hashlib.sha256(render(original).encode()).hexdigest(),
                   "expected": reference(original), "profiles": {p: observations[p] for p in PROFILES}}
            if solver:
                row["smt"] = observations["smt"]
            report["cases"].append(row)
            if any(item["status"] != "pass" for item in observations.values()):
                limit = 0 if args.replay else args.shrink_budget
                case, result, used = minimize(original, observations, measure, limit)
                finding = resolve_repo_local_path(out, f"findings/seed-{seed}.json", label="optimization finding")
                saved_source = resolve_repo_local_path(out, f"findings/seed-{seed}.ouro", label="optimization source")
                row["finding"] = finding.relative_to(out).as_posix()
                replay = ["python", "scripts/anvil.py", "optimization", "--producer", producer.relative_to(ROOT).as_posix(),
                          "--replay", finding.relative_to(ROOT).as_posix(), "--timeout", str(args.timeout),
                          "--memory-mb", str(args.memory_mb), "--out", (out / f"replay-{seed}").relative_to(ROOT).as_posix()]
                record = {"schema": SCHEMA, "seed": seed, "recipe": case.recipe(),
                          "source": render(case), "expected": reference(case), "producer_sha256": digest,
                          "original": original.recipe(), "profiles": {p: result[p] for p in PROFILES},
                          "shrink_trials": used, "shrink_budget": limit, "replay": replay}
                if solver:
                    replay.extend(["--z3", str(solver.path)])
                    record.update(smt=result["smt"], z3=solver.identity)
                write_json_atomic(finding, record)
                saved_source.write_text(render(case), encoding="utf-8", newline="\n")
                print(f"OPTIMIZATION_FAIL seed={seed} replay={finding}")
                break
    if sha256_file(producer) != digest:
        raise ValueError("producer changed during the optimization run")
    if solver:
        solver.verify()
    report["pass"] = bool(report["cases"]) and all("finding" not in row for row in report["cases"])
    write_json_atomic(report_path, report)
    print(f"OPTIMIZATION_{'PASS' if report['pass'] else 'FAIL'} cases={len(report['cases'])} report={report_path}")
    return 0 if report["pass"] else 1
