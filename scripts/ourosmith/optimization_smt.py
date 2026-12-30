"""Check two U32 step chains over a free word with an explicitly selected Z3."""
from __future__ import annotations

import ctypes
import hashlib
import json
import os
import re
import sys
from pathlib import Path

MASK = (1 << 32) - 1
OPS = {"add": "bvadd", "sub": "bvsub", "mul": "bvmul", "and": "bvand", "or": "bvor", "xor": "bvxor"}
IDENTITIES = {"add": 0, "mul": 1, "and": MASK, "or": 0, "xor": 0}
SCHEMA = "ouro.anvil.qfbv.v1"


def simplify(steps):
    result = []
    for step in steps:
        op, value, rev = step
        if op == "sub" and not rev:
            op, value = "add", -value & MASK
        if op != "sub":
            rev = False
            if result and result[-1][0] == op:
                previous = result.pop()[1]
                if op == "add":
                    value = (previous + value) & MASK
                elif op == "mul":
                    value = (previous * value) & MASK
                elif op == "and":
                    value &= previous
                elif op == "or":
                    value |= previous
                else:
                    value ^= previous
            if value == IDENTITIES[op]:
                continue
        result.append((op, value, rev))
    return tuple(result)


def _literal(value, width):
    if type(value) is not int or not 0 <= value <= MASK:
        raise ValueError("invalid U32 solver literal")
    return f"#x{value:0{width // 4}x}"


def _expression(steps, width):
    if len(steps) > 16:
        raise ValueError("solver chain exceeds 16 steps")
    body = "word" if width == 32 else "((_ zero_extend 32) word)"
    for op, value, rev in steps:
        if op not in OPS or type(rev) is not bool:
            raise ValueError("invalid U32 solver operation")
        literal = _literal(value, width)
        args = f"{literal} {body}" if rev else f"{body} {literal}"
        body = f"({OPS[op]} {args})"
    return body if width == 32 else f"((_ extract 31 0) {body})"


def _query(left, right, start, expected, timeout_ms, model):
    if type(timeout_ms) is not int or not 0 < timeout_ms <= 2147483647 or type(model) is not bool:
        raise ValueError("invalid solver options")
    sort = "(_ BitVec 32)"
    return "\n".join((
        "(set-logic QF_BV)", f"(set-option :timeout {timeout_ms})", "(set-option :produce-models true)",
        f"(declare-const x {sort})", f"(define-fun orig ((word {sort})) {sort} {_expression(left, 32)})",
        f"(define-fun simp ((word {sort})) {sort} {_expression(right, 64)})",
        f"(define-fun lhs () {sort} (orig x))", f"(define-fun rhs () {sort} (simp x))",
        f"(define-fun at_start () {sort} (orig {_literal(start, 32)}))",
        f"(assert (or (distinct lhs rhs) (distinct at_start {_literal(expected, 32)})))",
        "(check-sat)", "(get-value (x lhs rhs at_start))" if model else "", ""))


def _canonical(steps):
    groups = []
    for op, value, rev in steps:
        if op in {"add", "sub", "mul"}:
            kind, identity = "affine", (1, 0)
            a, b = {"add": (1, value), "mul": (value, 0),
                    "sub": (-1, value) if rev else (1, -value)}[op]
        else:
            kind, identity = "bits", (MASK, 0)
            a, b = {"xor": (MASK, value), "and": (value, 0), "or": (~value & MASK, value)}[op]
        if (a, b) == identity:
            continue
        if groups and groups[-1][0] == kind:
            _, p, q = groups.pop()
            a, b = ((p * a, q * a + b) if kind == "affine" else (p & a, (q & a) ^ b))
        pair = a & MASK, b & MASK
        if pair != identity:
            groups.append((kind, *pair))
    return groups


def _evaluate(groups, word):
    for kind, a, b in groups:
        word = ((word * a + b) if kind == "affine" else ((word & a) ^ b)) & MASK
    return word


def _library_call(path, mode):
    if not path.is_absolute() or path.name.lower() != "libz3.dll" or mode not in {"version", "check"}:
        raise ValueError("invalid explicit Z3 library or operation")
    dll = ctypes.CDLL(str(path), winmode=0x900)
    ptr = ctypes.c_void_p
    def function(name, args, restype):
        symbol = getattr(dll, name)
        symbol.argtypes, symbol.restype = args, restype
        return symbol
    evaluate = function("Z3_eval_smtlib2_string", [ptr, ctypes.c_char_p], ctypes.c_char_p)
    if mode == "version":
        print(function("Z3_get_full_version", [], ctypes.c_char_p)().decode("ascii"))
        return
    recipe = sys.stdin.buffer.read(16385)
    if len(recipe) > 16384:
        raise ValueError("oversized Z3 recipe")
    query = _query(*json.loads(recipe))
    config = function("Z3_mk_config", [], ptr)()
    ctx = function("Z3_mk_context", [ptr], ptr)(config)
    try:
        print(evaluate(ctx, query.encode("ascii")).decode("ascii"), end="")
    finally:
        function("Z3_del_context", [ptr], None)(ctx)
        function("Z3_del_config", [ptr], None)(config)


class Solver:
    def __init__(self, path, cache, timeout, memory_mb):
        from repo_support import sha256_file
        selected = Path(path).absolute()
        if str(selected).startswith(("\\\\", "//")) or (os.name == "nt" and ctypes.windll.kernel32.GetDriveTypeW(selected.anchor) == 4):
            raise ValueError("Z3 requires a local file")
        self.path = selected.resolve(strict=True)
        if self.path.name.lower() not in {"z3", "z3.exe", "libz3.dll"} or not self.path.is_file():
            raise ValueError("select an explicit local z3 executable or libz3.dll")
        if os.name == "nt" and ctypes.windll.kernel32.GetDriveTypeW(self.path.anchor) == 4:
            raise ValueError("Z3 requires a local drive")
        self.library = self.path.suffix.lower() == ".dll"
        self.timeout, self.memory_mb, self.cache = timeout, memory_mb, Path(cache).resolve()
        self.cache.mkdir(parents=True, exist_ok=True)
        self.timeout_ms = max(1, int(min(2147483.647, timeout) * 1000))
        digest = sha256_file(self.path)
        version = self._invoke(None)
        if not version or len(version) > 256 or not version.isascii() or not version.isprintable():
            raise ValueError("Z3 did not report a valid version")
        self.identity = {"sha256": digest, "version": version, "interface": "dll" if self.library else "cli",
                         "timeout_s": timeout, "memory_mb": memory_mb}
        self.verify()

    def verify(self):
        from repo_support import sha256_file
        if sha256_file(self.path) != self.identity["sha256"]:
            raise ValueError("Z3 changed during the optimization run")

    def _invoke(self, recipe):
        from ourosmith.limits import clean_env, run_limited
        if self.library:
            argv = [sys.executable, "-I", "-B", "-S", str(Path(__file__).resolve()), str(self.path),
                    "version" if recipe is None else "check"]
            payload = None if recipe is None else json.dumps(recipe)
        else:
            argv = [str(self.path), *(["-version"] if recipe is None else ["-in", "-smt2"])]
            payload = None if recipe is None else _query(*recipe)
        env = clean_env()
        env.update(dict.fromkeys(("TEMP", "TMP", "TMPDIR"), str(self.cache)))
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        run = run_limited(argv, timeout_s=self.timeout, memory_mb=self.memory_mb, stdin_text=payload,
                          cwd=self.cache, env=env)
        if not run.ok or run.stderr:
            raise ValueError(f"Z3 {run.classify()}: {(run.stderr or run.stdout)[-512:]}")
        return run.stdout.strip()

    def check(self, left, right, start, expected):
        from repo_support import write_json_atomic
        recipe = (left, right, start, expected, self.timeout_ms, False)
        query = _query(*recipe)
        key = {"schema": SCHEMA, "solver": self.identity, "query": query}
        digest = hashlib.sha256(json.dumps(key, sort_keys=True).encode()).hexdigest()
        entry = self.cache / (digest + ".json")
        if entry.resolve() != entry:
            raise ValueError("Z3 cache entry redirects outside its keyed path")
        base = {"query_sha256": hashlib.sha256(query.encode()).hexdigest()}
        original, simplified = _canonical(left), _canonical(right)
        if entry.is_file() and entry.stat().st_size <= 16384:
            try:
                saved = json.loads(entry.read_bytes())
            except (ValueError, RecursionError):
                saved = None
            # A cache file cannot prove UNSAT. Check the two symbolic maps and the concrete oracle.
            if saved == {"key": key, "verdict": "unsat"} and original == simplified and _evaluate(original, start) == expected:
                return {**base, "status": "pass", "verdict": "unsat", "cache_hit": True}
        verdict = self._invoke(recipe)
        if verdict == "unsat":
            write_json_atomic(entry, {"key": key, "verdict": verdict})
            return {**base, "status": "pass", "verdict": verdict, "cache_hit": False}
        if verdict != "sat":
            return {**base, "status": "solver-error", "reason": verdict[:256] or "empty-result", "cache_hit": False}
        model = self._invoke((*recipe[:-1], True))
        pair = r"\(\s*(x|lhs|rhs|at_start)\s+#x([0-9a-fA-F]{8})\s*\)"
        if not re.fullmatch(r"sat\s*\(\s*(?:" + pair + r"\s*){4}\)", model):
            raise ValueError("Z3 returned an invalid counterexample")
        witness = {k: int(v, 16) for k, v in re.findall(pair, model)}
        if (set(witness) != {"x", "lhs", "rhs", "at_start"} or witness["lhs"] != _evaluate(original, witness["x"])
                or witness["rhs"] != _evaluate(simplified, witness["x"]) or witness["at_start"] != _evaluate(original, start)
                or (witness["lhs"] == witness["rhs"] and witness["at_start"] == expected)):
            raise ValueError("Z3 counterexample failed replay")
        violations = [kind for kind, failed in (("equivalence", witness["lhs"] != witness["rhs"]),
                      ("reference", witness["at_start"] != expected)) if failed]
        return {**base, "status": "wrong-result", "reason": "smt-counterexample", "verdict": verdict,
                "model": witness, "violations": violations, "cache_hit": False}

    def controls(self):
        subtract = (("sub", 5, False),)
        equivalent = self.check(subtract, simplify(subtract), 5, 0)
        swapped = self.check(subtract, (("sub", 5, True),), 5, 0)
        bad_reference = self.check(subtract, subtract, 5, 1)
        return {"pass": equivalent["status"] == "pass" and
                swapped["status"] == bad_reference["status"] == "wrong-result",
                "equivalent": equivalent, "swapped_subtraction": swapped, "wrong_reference": bad_reference}


if __name__ == "__main__":
    _library_call(Path(sys.argv[1]), sys.argv[2])
