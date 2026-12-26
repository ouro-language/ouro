"""Check conversion boundaries with the built replay host."""
from __future__ import annotations

import argparse
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import conversion_trace as trace
import conversion_trace_replay as replay
from conversion_trace_selftest import jsonl


CORE_TAGS = {name: tag for tag, (name, _) in enumerate(trace.CORE)}
SORT_ZERO = ("CSort", 0)
SORT_ONE = ("CSort", 1)


class QueryNodes:
    def __init__(self, rows: list[list]) -> None:
        self.rows = rows

    def constructor(self, tag: int, *fields: int) -> int:
        ref = len(self.rows)
        self.rows.append(["node", ref, tag, len(fields), list(fields)])
        return ref

    def nat(self, value: int) -> int:
        ref = len(self.rows)
        self.rows.append(["node", ref, trace.NAT, value, None])
        return ref

    def core(self, term: tuple) -> int:
        name, *fields = term
        refs = [self.core(field) if isinstance(field, tuple) else self.nat(field) for field in fields]
        return self.constructor(CORE_TAGS[name], *refs)


def query_records(fuel: int, left: tuple, right: tuple, outcome: str, fault: str | None) -> list[list]:
    rows = [[trace.TRACE_KIND, 1, None]]
    nodes = QueryNodes(rows)
    if outcome == "equal":
        result = nodes.constructor(0, nodes.constructor(0))
    elif outcome == "unequal":
        result = nodes.constructor(0, nodes.constructor(1))
    elif outcome == "exhausted":
        result = nodes.constructor(1)
    elif outcome == "malformed" and fault is not None:
        result = nodes.constructor(2, nodes.constructor(trace.FAULTS.index(fault)))
    else:
        raise ValueError(f"invalid reference outcome {outcome}")

    # The empty entry list and the empty index both use tag zero.
    empty = nodes.constructor(0)
    environment = nodes.constructor(0, empty, empty)
    fuel_ref, left_ref, right_ref = nodes.nat(fuel), nodes.core(left), nodes.core(right)
    rows.extend([
        ["query", 1, None, fuel_ref, environment, left_ref, right_ref, result],
        ["complete", len(rows) - 1, 1],
    ])
    return rows


class QueryFixture(unittest.TestCase):
    executable: Path
    temp_prefix: str
    trace_name: str

    def setUp(self) -> None:
        temporary = TemporaryDirectory(prefix=self.temp_prefix)
        self.addCleanup(temporary.cleanup)
        self.path = Path(temporary.name) / self.trace_name

    def replay_coverage(self, rows: list[list]) -> dict:
        self.path.write_bytes(jsonl(rows))
        stdout, stderr = StringIO(), StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = replay.main(["--replay", str(self.executable), "--trace", str(self.path), "--timeout", "10"])
        self.assertEqual(code, 0, stderr.getvalue())
        return json.loads(stdout.getvalue())["traces"][0]["coverage"]

    @classmethod
    def run_tests(cls, description: str | None) -> int:
        parser = argparse.ArgumentParser(description=description)
        parser.add_argument("--replay", type=Path, required=True, help="built offline replay executable")
        options = parser.parse_args()
        cls.executable = options.replay
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(cls)
        return 0 if unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful() else 1


class ConversionDifferentialTests(QueryFixture):
    temp_prefix = "ouro-conversion-differential-"
    trace_name = "synthetic.jsonl"

    def check_query(self, fuel: int, left: tuple, right: tuple, outcome: str, *,
                    fault: str | None = None, require_decision: bool = False) -> None:
        coverage = self.replay_coverage(query_records(fuel, left, right, outcome, fault))
        permitted = [outcome] if outcome in ("equal", "unequal") else []
        if not require_decision:
            permitted.extend(("unsupported", "exhausted"))
        row = coverage["by_oracle"][outcome]
        self.assertEqual(sum(row[candidate] for candidate in permitted), 1,
                         f"reference {outcome}, candidate outcomes {row}, expected one of {permitted}")

    def test_beta_reduction_at_fuel_boundary(self) -> None:
        beta_sort = ("CApp", ("CLam", SORT_ONE, ("CRel", 0)), SORT_ZERO)
        with self.subTest(fuel=3):
            self.check_query(3, SORT_ZERO, beta_sort, "equal")
        with self.subTest(fuel=4):
            self.check_query(4, SORT_ZERO, beta_sort, "equal", require_decision=True)

    def test_pi_domain_mismatch_preserves_worker_exhaustion(self) -> None:
        value = ("CPi", SORT_ZERO, ("CPi", SORT_ZERO, SORT_ZERO))
        body = ("CPi", SORT_ZERO, ("CPi", SORT_ZERO, ("CRel", 2)))
        codomain = ("CLetIn", value, SORT_ONE, body)
        left, right = ("CPi", SORT_ZERO, codomain), ("CPi", SORT_ONE, codomain)
        # Substitution grows each product from depth five to depth six.
        for fuel, outcome in ((5, "exhausted"), (6, "unequal")):
            with self.subTest(fuel=fuel):
                self.check_query(fuel, left, right, outcome)

    def test_pi_domain_mismatch_preserves_malformed_codomain(self) -> None:
        bad_application = ("CApp", SORT_ZERO, SORT_ZERO)
        malformed = ("CPi", SORT_ZERO, bad_application)
        product = ("CPi", SORT_ONE, SORT_ZERO)
        for side, left, right in (("left", malformed, product), ("right", product, malformed)):
            with self.subTest(malformed_side=side):
                self.check_query(64, left, right, "malformed", fault="NormalizeNonFunction")

    def test_eta_lifts_open_function_under_lambda(self) -> None:
        function = ("CRel", 0)
        expanded = ("CLam", SORT_ZERO, ("CApp", ("CRel", 1), ("CRel", 0)))
        for side, left, right in (("left", expanded, function), ("right", function, expanded)):
            with self.subTest(lambda_side=side):
                self.check_query(64, left, right, "equal")

    def test_open_local_differs_from_fresh_pi_binder(self) -> None:
        outer = ("CPi", SORT_ZERO, ("CRel", 1))
        inner = ("CPi", SORT_ZERO, ("CRel", 0))
        self.check_query(64, outer, inner, "unequal")

    def test_eta_inside_neutral_application_argument(self) -> None:
        function_type = ("CPi", SORT_ZERO, SORT_ZERO)
        family_type = ("CPi", function_type, SORT_ZERO)
        family = ("CRel", 0)
        function = ("CRel", 1)
        expanded = ("CLam", SORT_ZERO, ("CApp", ("CRel", 2), ("CRel", 0)))
        left = ("CPi", function_type, ("CPi", family_type, ("CApp", family, function)))
        right = ("CPi", function_type, ("CPi", family_type, ("CApp", family, expanded)))
        self.check_query(64, left, right, "equal")


def main() -> int:
    return ConversionDifferentialTests.run_tests(__doc__)


if __name__ == "__main__":
    raise SystemExit(main())
