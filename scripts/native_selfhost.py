#!/usr/bin/env python3
"""Prepare and collect Windows P7 observations for selfhost_bootstrap_evidence.

The three emission commands run outside Python. A separate, prebuilt Job
observer can run the exact command file after the prepare process has exited.
No observer can supply or modify a compiler image on a successful run.
"""
from __future__ import annotations

import argparse
import functools
import json
import os
import platform
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

import bootstrap_compiler
import selfhost_bootstrap_evidence as evidence
from frontend_native_process import inspect_image
from repo_support import hash_json, require, sha256_bytes, sha256_file, write_json_atomic

ROOT = evidence.ROOT
DIR = Path("_build/p7")
WATCH = DIR / "watch.exe"
SEED = Path("_build/c/ouro1")
P = DIR / "P.exe"
STAGES = ("N1", "N2", "N3")
SUITES = ("compiler", "runtime", "tools")
DLLS = {"kernel32.dll", "shell32.dll", "advapi32.dll", "bcrypt.dll"}
EMPTY = "tests/native_stage_empty.golden"
LIBRARY = "tests/native_cli/no_main.ouro"
READ_AT_CAP = "tests/native_stage/read-at-cap.golden"
GOOD = "tests/analyze/format_good/lf.ouro"
BAD = "tests/analyze/format_bad/crlf.ouro"
CLI = "tests/native_cli_check_tests.ouro"


def revision() -> str:
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    require(head == os.environ.get("GITHUB_SHA", head), "unexpected checkout")
    require(not subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT),
            "stage inputs require a clean checkout")
    return head


def ref(path: Path | str) -> dict:
    name = Path(path).as_posix()
    return {"path": name, "sha256": sha256_file(evidence.native_path(ROOT, name))}


def inventory(names) -> dict[str, str]:
    return {name: ref(name)["sha256"] for name in sorted(set(names))}


def inputs(entry: str = evidence.NATIVE_ENTRY) -> dict:
    units = evidence.native_units(ROOT, entry)
    return {"entry": entry, "units": units, "sources": inventory(units),
            "config": dict(evidence.NATIVE_CONFIG)}


def stage_image(stage: str) -> Path:
    return DIR / stage / (stage + ".exe")


def previous(stage: str) -> Path:
    return P if stage == "N1" else stage_image(STAGES[STAGES.index(stage) - 1])


def observer() -> dict:
    expected = [ref("scripts/native_stage_watch.c"), ref(WATCH)]
    actual = (DIR / "watch.sha256").read_text(encoding="ascii").splitlines()
    require(len(actual) == len(expected) and all(
        line[:64] == item["sha256"] and line[64:66] in (" *", "  ") and line[66:] == item["path"]
        for item, line in zip(expected, actual, strict=True)), "observer source or binary changed")
    return {"source": expected[0], "image": expected[1]}


def inspect(path: Path, *, compiler: bool = False, hosted: bool = False) -> dict:
    """Read declared DLLs and extra directories, then recheck with the project's PE reader."""
    require(64 <= path.stat().st_size <= 256 * 1024 * 1024, "invalid image size")
    data = path.read_bytes()
    pe, = struct.unpack_from("<I", data, 60)
    machine, count, stamp = struct.unpack_from("<HHI", data, pe + 4)
    optional_size, = struct.unpack_from("<H", data, pe + 20)
    optional = pe + 24
    directories, = struct.unpack_from("<I", data, optional + 108)
    require(machine == 0x8664 and 0 < count <= 96 and 15 <= directories <= 16
            and optional_size >= 112 + directories * 8, "wrong target or incomplete PE directories")
    sections = []
    for index in range(count):
        pos = optional + optional_size + 40 * index
        size, rva, raw, start = struct.unpack_from("<4I", data, pos + 8)
        require(start + raw <= len(data), "truncated PE section")
        sections.append((rva, min(size, raw), start))

    def locate(target: int, length: int) -> int:
        found = [start + target - rva for rva, size, start in sections
                 if rva <= target and target + length <= rva + size]
        require(len(found) == 1, "invalid PE import RVA")
        return found[0]

    def directory(index: int) -> tuple[int, int]:
        return struct.unpack_from("<II", data, optional + 112 + 8 * index)

    extras = {name: list(directory(index)) for index, name in
              ((4, "certificate"), (13, "delay_imports"), (14, "clr"))}
    require(all(pair == [0, 0] for pair in extras.values()), "signed, delay-loaded or managed image")
    imports, length = directory(1)
    require(20 <= length <= 1024 * 1024, "invalid PE import length")
    offset = locate(imports, length)
    names = []
    for pos in range(offset, offset + length - 19, 20):
        if data[pos:pos + 20] == bytes(20):
            break
        name, = struct.unpack_from("<I", data, pos + 12)
        start = locate(name, 1)
        end = data.find(b"\0", start, start + 256)
        require(end > start, "invalid PE module name")
        names.append(data[start:end].decode("ascii").lower())
    require(names and len(set(names)) == len(names), "missing or duplicate PE import")
    if not hosted:
        require(set(names) <= evidence.NATIVE_IMPORTS, "undeclared OS or host imports")
        if compiler:
            require(set(names) == DLLS, "compiler DLL set changed")
    result = inspect_image(path, names, required_symbols={})
    require(result["sha256"] == sha256_file(path), "image changed during inspection")
    result.update(extras, timestamp=stamp, section_count=count)
    return result


def producer() -> dict:
    receipt = Path(str(P) + ".build.json")
    manifest = Path(str(P) + ".sources")
    seed_receipt = SEED.with_name("ouro1.bootstrap.json")
    seed_data = evidence.native_json(seed_receipt)
    require(bootstrap_compiler.installed_current(SEED, seed_receipt, seed_data["selected"]),
            "stale seed or incomplete C comparison")
    build = evidence.native_json(receipt)
    require(build["inputs"]["fuel"] == 60000 and build["inputs"]["compiler_sha256"] == sha256_file(SEED)
            and build["binary_sha256"] == sha256_file(P) and build["key"] == hash_json(build["inputs"])
            and build["inputs"]["entry"] == evidence.NATIVE_ENTRY, "P receipt mismatch")
    for record in (seed_data["selected"], build["inputs"]):
        require(inventory(record["sources"]) == record["sources"], "stale hosted inputs")
    return {"origin": "c-hosted", "image": ref(P), "receipt": ref(receipt), "manifest": ref(manifest),
            "seed": ref(SEED), "seed_receipt": ref(seed_receipt), "seed_pe": inspect(SEED, hosted=True),
            "producer_pe": inspect(P, hosted=True)}


def check_job(job: dict, argv: list[str], cwd: Path) -> None:
    require(job["command_line"] == subprocess.list2cmdline(argv) and job["argv"] == argv
            and Path(job["cwd"]) == cwd and Path(job["image"]) == (cwd / argv[0]).resolve(),
            "observed image, arguments or directory differ")
    require(job["pid"] != job["observer_pid"] and job["pid"] > 0 and job["thread_id"] > 0
            and job["initial_active"] == job["total_processes"] == job["active_limit"] == 1
            and job["active_processes"] == job["terminated_by_limit"] == 0
            and job["job_flags"] & 0x3808 == 0x2008, "unexpected process tree or job restrictions")
    require(job["peak_commit_bytes"] > 0 and job["elapsed_ms"] >= 0, "missing job measurements")
    env = job["environment"]
    require(set(env) == {"SystemRoot", "windir", "TEMP", "TMP", "PATH"} and env["PATH"] == "",
            "unexpected compiler environment")


def command_files(work: Path) -> list[Path]:
    return [work / name for name in ("command.bin", "stdout", "stderr", "job.json")]


def prepare_call(work: Path, argv: list[str], bound: dict) -> None:
    work.mkdir(parents=True, exist_ok=False)
    command = subprocess.list2cmdline(argv).encode("utf-16-le")
    require(len(command) <= 65532 and not any("\0" in word for word in argv), "invalid Win32 command")
    command_files(work)[0].write_bytes(command)
    record = {"argv": argv, "cwd": str(ROOT), "source_revision": revision(), "observer": observer(),
              "producer": ref(argv[0]), "sources": bound, "started": evidence.now(),
              "machine": platform.machine(), "windows_version": platform.version(),
              "runner": os.environ.get("RUNNER_NAME"), "run_id": os.environ.get("GITHUB_RUN_ID"),
              "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT")}
    write_json_atomic(work / "before.json", record)
    print(f"Prepared {work} with {len(bound)} bound inputs, producer {record['producer']['sha256']}", flush=True)


def collect_call(work: Path, argv: list[str], bound: dict) -> dict:
    command, stdout, stderr, report = command_files(work)
    before = evidence.native_json(work / "before.json")
    job = evidence.native_json(report)
    check_job(job, argv, ROOT)
    require(command.read_bytes() == subprocess.list2cmdline(argv).encode("utf-16-le")
            and before["cwd"] == str(ROOT) and before["argv"] == argv
            and before["source_revision"] == revision() and before["observer"] == observer(),
            "command or run identity changed")
    after = {"producer": ref(argv[0]), "sources": bound, "finished": evidence.now()}
    write_json_atomic(work / "after.json", after)
    require(after["producer"] == before["producer"] and after["sources"] == before["sources"],
            "producer or sources changed")
    return {"argv": argv, "cwd": str(ROOT), "source_revision": before["source_revision"],
            "stdout": ref(stdout), "stderr": ref(stderr), "producer": before["producer"],
            "producer_after_sha256": after["producer"]["sha256"], "exit_code": job["exit_code"],
            "process_status": "ok", "process": job, "command_file": ref(command),
            "before": ref(work / "before.json"), "after": ref(work / "after.json"), "job": ref(report),
            "elapsed_s": job["elapsed_ms"] / 1000, "peak_commit_bytes": job["peak_commit_bytes"]}


def emission_argv(binary: Path, output: Path, graph: dict) -> list[str]:
    return [binary.as_posix(), graph["entry"], output.as_posix(), *graph["units"]]


def prepare_emission(work: Path, binary: Path, output: Path, graph: dict) -> None:
    require(not output.exists(), f"refusing existing output {output}")
    prepare_call(work, emission_argv(binary, output, graph), graph["sources"])
    write_json_atomic(work / "inputs.json", graph)


def finish_emission(work: Path, binary: Path, output: Path, graph: dict, *, compiler=False) -> dict:
    before = evidence.native_json(work / "inputs.json")
    require(before == graph, "ordered inputs changed")
    row = collect_call(work, emission_argv(binary, output, graph), graph["sources"])
    require(row["exit_code"] == 0 and (work / "stdout").read_bytes() == (output.as_posix() + "\n").encode()
            and not (work / "stderr").read_bytes(), f"emission failed or exact streams differ in {work}")
    pe = inspect(output, compiler=compiler)
    image = {**ref(output), "imports": pe["imports"]}
    require(pe["sha256"] == image["sha256"] and not output.samefile(binary), "output aliases producer or changed")
    row.update(status="pass", backend="ouro-native", runtime="ouro-native", inputs_sha256=hash_json(before),
               inputs_after_sha256=hash_json(graph), image=image, pe=pe)
    print(f"{output} {pe['bytes']} bytes SHA256={pe['sha256']} in {row['elapsed_s']} s", flush=True)
    return row


def verify_stage(stage: str, graph: dict) -> dict:
    directory = DIR / stage
    row = evidence.native_json(directory / "stage.json")
    require(row["source_revision"] == revision() and row["stage"] == stage
            and row["image"]["sha256"] == sha256_file(stage_image(stage))
            and row["inputs_sha256"] == row["inputs_after_sha256"] == hash_json(graph)
            and row["pe"] == inspect(stage_image(stage), compiler=True), "stale native stage")
    return row


def accepted_seed(report: dict, graph: dict, head: str) -> dict:
    """Check the pinned P7 verdict and its parent chain before consuming N3."""
    def zero(value: object) -> bool:
        return type(value) is int and value == 0

    def passed(row: dict) -> bool:
        return row["status"] == "pass" and row["process_status"] == "ok" and zero(row["exit_code"])

    summary = report["summary"]
    require(report["kind"] == evidence.NATIVE_REPORT_KIND and report["repo"]["git_head"] == head
            and summary["status"] == "pass" and summary["provenance_accepted"] is True
            and summary["behavior_accepted"] is True and summary["converged"] is True
            and zero(summary["mismatch_count"]) and summary["hard_errors"] == [], "unaccepted P7 chain")
    digest = hash_json(graph)
    require(hash_json(report["inputs"]) == report["inputs_sha256"] == digest, "P7 graph mismatch")
    rows = report["stages"]
    require([row["stage"] for row in rows] == list(STAGES), "wrong P7 stages")
    parent = report["producer"]["image"]
    expected = []
    for row in rows:
        require(passed(row) and row["source_revision"] == head and row["producer"] == parent
                and row["producer_after_sha256"] == parent["sha256"]
                and row["inputs_sha256"] == row["inputs_after_sha256"] == digest, "stale P7 stage")
        parent = {"path": stage_image(row["stage"]).as_posix(), "sha256": row["image"]["sha256"]}
        require(row["image"]["path"] == parent["path"], "unexpected P7 image")
        if row["stage"] != "N1":
            expected.extend((row["stage"], suite, head, parent) for suite in SUITES)
    _, second, third = rows
    comparison, = report["comparisons"]
    require(comparison["policy"] == "all-file-bytes" and comparison["status"] == "pass"
            and comparison["left"] == second["image"] and comparison["right"] == third["image"]
            and second["image"]["sha256"] == third["image"]["sha256"], "missing complete N2/N3 comparison")
    tests = report["tests"]
    observed = [(test["stage"], test["suite"], test["source_revision"], test["compiler"]) for test in tests]
    require(observed == expected and all(passed(test) and zero(test["skipped"]) for test in tests),
            "missing or failed P7 behavior")
    return third


def verify_downloaded_seed(run_id: str, head: str) -> None:
    """Rebind the N3 download to a separately pinned report. P7 may predate this checkout."""
    graph = inputs()
    report = evidence.native_json(ROOT / DIR / "evidence.json")
    third = accepted_seed(report, graph, head)
    directory = DIR / "N3"
    # Canonical JSON distinguishes false, 0 and 0.0 even in nested records.
    for name, expected in (("stage.json", third), ("origin.json", report["stages"][1]["image"]),
                           ("inputs.json", graph)):
        require(hash_json(evidence.native_json(ROOT / directory / name)) == hash_json(expected), f"wrong N3 {name}")
    for field, name in (("before", "before.json"), ("after", "after.json"), ("job", "job.json"),
                        ("command_file", "command.bin"), ("stdout", "stdout"), ("stderr", "stderr")):
        require(third[field] == ref(directory / name), f"stale N3 {name}")
    before = evidence.native_json(ROOT / directory / "before.json")
    require(before["run_id"] == run_id and before["source_revision"] == head, "wrong P7 run")
    image = inspect(ROOT / stage_image("N3"), compiler=True)
    require(hash_json(third["pe"]) == hash_json(image) and third["image"]["sha256"] == image["sha256"],
            "unexpected N3 image")


def prepare_stage(stage: str) -> None:
    graph = inputs()
    directory = DIR / stage
    if stage == "N1":
        origin = producer()
    else:
        prior = verify_stage(STAGES[STAGES.index(stage) - 1], graph)
        require(not SEED.exists() and not P.exists(), "hosted producer present in native job")
        origin = prior["image"]
    prepare_emission(directory, previous(stage), stage_image(stage), graph)
    write_json_atomic(directory / "origin.json", origin)
    print("Graph", hash_json(graph), len(graph["units"]), "units", flush=True)


def collect_stage(stage: str) -> None:
    directory = DIR / stage
    row = finish_emission(directory, previous(stage), stage_image(stage), inputs(), compiler=True)
    row["stage"] = stage
    origin = evidence.native_json(directory / "origin.json")
    require(row["producer"]["sha256"] == (origin["image"] if stage == "N1" else origin)["sha256"],
            "incorrect stage parent")
    write_json_atomic(directory / "stage.json", row)


class Case(NamedTuple):
    name: str
    args: tuple[str, ...]
    status: int
    stdout: str = EMPTY
    stderr: str = EMPTY


def behavior_plan(suite: str, work: Path) -> tuple[dict, list[str]]:
    """Every oracle is fixed in source control before emitting a program."""
    if suite == "compiler":
        missing = (work / "no-main.exe").as_posix()
        return {
            None: [
                Case("check-library", ("--coil-dispatch", "check", LIBRARY), 0, "tests/native_stage/check.golden"),
                Case("reject-no-entry", (LIBRARY, missing, *evidence.native_units(ROOT, LIBRARY)),
                     1, EMPTY, "tests/native_stage/no-entry.golden"),
            ],
            CLI: [Case("cli-check-laws", (), 0, "tests/native_stage/cli-check.golden")],
        }, [LIBRARY]
    if suite == "runtime":
        return {
            "tests/native_fs_bounded_probe.ouro": [
                Case("read-at-cap", (READ_AT_CAP, "6"), 0, READ_AT_CAP),
                Case("reject-over-cap", (READ_AT_CAP, "5"), 1, EMPTY, "tests/native_stage/limit.golden"),
            ],
            "tests/native_managed/source_capture_environment.ouro": [Case("closure-captures", (), 42)],
            "tests/native_managed/source_byte_roundtrip.ouro": [Case("byte-roundtrip", (), 42)],
            "tests/native_gc/index_collisions.ouro": [Case("index-collisions", (), 42)],
            "tests/native_gc/standalone_membership.ouro": [Case("membership", (), 42)],
            "tests/native_gc/reject_index_fabricated_root.ouro": [Case("reject-invalid-root", (), 73)],
            "tests/native_gc/reject_frame_descriptor_role.ouro": [Case("reject-invalid-role", (), 73)],
        }, [READ_AT_CAP]
    require(suite == "tools", "bad suite")
    return {
        "tools/fmt.ouro": [
            Case("clean-format", ("--check", GOOD), 0),
            Case("reject-format-drift", ("--check", BAD), 1, EMPTY, "tests/native_stage/drift.golden"),
        ],
        "tests/native_build_args_tests.ouro": [
            Case("build-arguments", (), 0, "tests/native_build_args_tests.golden")
        ],
    }, [GOOD, BAD]


def launch_watch(work: Path) -> None:
    subprocess.run([WATCH.resolve(), *command_files(work)], cwd=ROOT, check=True)


def run_case(work: Path, binary: Path, case: Case, sources: dict) -> dict:
    argv = [binary.as_posix(), *case.args]
    prepare_call(work, argv, sources)
    launch_watch(work)
    result = collect_call(work, argv, inventory(sources))
    require(result["exit_code"] == case.status, f"wrong status on {case.name}: {result['exit_code']}")
    for stream, expected in (("stdout", case.stdout), ("stderr", case.stderr)):
        oracle = ref(expected)
        require(oracle["sha256"] == sources[expected]
                and (work / stream).read_bytes() == Path(expected).read_bytes(),
                f"{case.name}: {stream} differs from {expected}")
        result["expected_" + stream] = oracle
    result.update(name=case.name, expected_exit_code=case.status, status="pass")
    return result


def behavior(stage: str, suite: str) -> None:
    require(stage in ("N2", "N3"), "expected a self-built compiler")
    measure_suite(stage, suite)


def measure_suite(stage: str, suite: str) -> None:
    """The N1 pilot uses the same runtime checks, outside the six P7 observations."""
    require(stage in STAGES and (stage != "N1" or suite == "runtime"), "unexpected behavior producer")
    graph = inputs()
    verify_stage(stage, graph)
    binary = stage_image(stage)
    work = DIR / (stage + "-" + suite)
    plan, fixtures = behavior_plan(suite, work)
    roots = [source for source in plan if source is not None]
    if None in plan:
        roots.append(LIBRARY)
    files = {name for source in roots for name in evidence.native_units(ROOT, source)}
    files.update(fixtures)
    files.update(name for cases in plan.values() for case in cases for name in (case.stdout, case.stderr))
    sources = inventory(files)
    compiler = ref(binary)
    work.mkdir(exist_ok=False)
    programs, checks = [], []
    for entry, cases in plan.items():
        tool = binary
        if entry:
            build = work / Path(entry).stem
            tool = build / "test.exe"
            prepare_emission(build, binary, tool, inputs(entry))
            launch_watch(build)
            declared = inputs(entry)
            program = finish_emission(build, binary, tool, declared)
            program["inputs"] = declared
            programs.append(program)
        for case in cases:
            checks.append(run_case(work / case.name, tool, case, sources))
            require(not (work / "no-main.exe").exists(), "rejected build left a binary")
    require(ref(binary) == compiler and sources == inventory(files) and inputs() == graph,
            "behavior inputs or compiler changed")
    result = {"stage": stage, "suite": suite, "status": "pass", "process_status": "ok",
              "exit_code": 0, "compiler": compiler, "roots": roots, "sources": sources, "skipped": 0,
              "inputs_sha256": hash_json(graph), "inputs_after_sha256": hash_json(inputs()),
              "programs": programs, "checks": checks, "source_revision": revision()}
    for stream in ("stdout", "stderr"):
        joined = work / ("combined." + stream)
        with joined.open("xb") as output:
            for check in [*programs, *checks]:
                output.write(Path(check[stream]["path"]).read_bytes())
        result[stream] = ref(joined)
    write_json_atomic(work / "result.json", result)
    print(f"{stage} {suite}: {len(programs)} programs and {len(checks)} checks passed")


def verify_case_command(check: dict, case: Case, tool: Path) -> None:
    require(check["argv"] == [tool.as_posix(), *case.args] and check["producer"]["path"] == tool.as_posix(),
            f"unexpected executable or arguments for {case.name}")


def verify_call(row: dict, head: str, sources: dict) -> None:
    """Rebind the external measurements to their transported files."""
    for name in ("before", "after", "job", "command_file", "stdout", "stderr", "producer"):
        require(row[name] == ref(row[name]["path"]), f"stale {name} file")
    before = evidence.native_json(Path(row["before"]["path"]))
    after = evidence.native_json(Path(row["after"]["path"]))
    job = evidence.native_json(Path(row["job"]["path"]))
    check_job(job, row["argv"], ROOT)
    if os.environ.get("GITHUB_RUN_ID"):
        require(before["run_id"] == os.environ["GITHUB_RUN_ID"] and before["run_attempt"].isdecimal(),
                "unexpected workflow run")
    require(before["observer"] == observer() and before["producer"] == after["producer"] == row["producer"]
            and before["argv"] == row["argv"] and job == row["process"] and job["exit_code"] == row["exit_code"]
            and before["source_revision"] == row["source_revision"] == head
            and before["sources"] == after["sources"] == sources
            and before["cwd"] == row["cwd"] == str(ROOT)
            and Path(row["command_file"]["path"]).read_bytes() == job["command_line"].encode("utf-16-le"),
            "transported process observation differs")
    if "image" in row:
        path = Path(row["image"]["path"])
        require(row["pe"] == inspect(path, compiler="stage" in row)
                and row["image"]["imports"] == row["pe"]["imports"]
                and not Path(row["stderr"]["path"]).read_bytes(), "stale PE measurements or diagnostics")


def assemble() -> None:
    head, graph = revision(), inputs()
    seed = producer()
    require(evidence.native_json(DIR / "N1/origin.json") == seed, "initial hosted evidence differs")
    stages = []
    for stage in STAGES:
        row = verify_stage(stage, graph)
        verify_call(row, head, graph["sources"])
        if stages:
            require(evidence.native_json(DIR / stage / "origin.json") == stages[-1]["image"],
                    "incorrect parent image")
        stages.append(row)
    results = []
    for stage in ("N2", "N3"):
        for suite in SUITES:
            work = DIR / (stage + "-" + suite)
            result = evidence.native_json(work / "result.json")
            plan, _ = behavior_plan(suite, work)
            cases = [(entry, case) for entry, group in plan.items() for case in group]
            require(result["source_revision"] == head and result["stage"] == stage and result["suite"] == suite
                    and [program["inputs"]["entry"] for program in result["programs"]]
                    == [entry for entry in plan if entry], "unexpected behavior fixture list")
            for program in result["programs"]:
                verify_call(program, head, program["inputs"]["sources"])
            for (entry, case), check in zip(cases, result["checks"], strict=True):
                tool = work / Path(entry).stem / "test.exe" if entry else stage_image(stage)
                verify_case_command(check, case, tool)
                verify_call(check, head, result["sources"])
                require(case.name == check["name"]
                        and case.status == check["expected_exit_code"]
                        and ref(case.stdout) == check["expected_stdout"] and ref(case.stderr) == check["expected_stderr"],
                        "missing or altered behavior case")
            results.append(result)
    write_json_atomic(DIR / "observation.json", {
        "kind": evidence.NATIVE_RESULT_KIND, "schema_version": 1, "source_revision": head,
        "inputs": graph, "inputs_sha256": hash_json(graph), "producer": seed, "stages": stages,
        "behavior": results, "observer": observer(), "seal": ref("Ouro.seal"),
    })


# The Windows acceptance jobs get only these source files, a sealed graph and
# the already accepted N3. This independent CI observer never emits a compiler.
SOURCE_MANIFEST = "docs/native_source.tsv"
SOURCE_CATALOG = "tools/native_source_catalog.ouro"
SOURCE_API_FRAGMENTS = {
    "quality/api_surface/practical-capability.tsv",
    "quality/api_surface/practical-workflow-config-data.tsv",
    "quality/api_surface/practical-workflow-lines.tsv",
    "quality/api_surface/practical-workflow-process-report.tsv",
    "quality/api_surface/practical-workflow-tables-validation.tsv",
    "quality/api_surface/practical-workflow-workspace.tsv",
}
SOURCE_RUNTIME_MODULES = (
    "runtime/platform/windows_atomics.ouro", "runtime/platform/windows_d3d12.ouro",
    "runtime/platform/windows_simd.ouro", "runtime/platform/windows_threads.ouro", "runtime/win64_value.ouro",
)
SOURCE_RUNTIME_ADAPTERS = {"runtime/windows_atomics.c", "runtime/windows_d3d12.c", "runtime/windows_simd.c"}
SOURCE_METADATA = {"LICENSE", "Ouro.seal", "docs/native_seed.json", SOURCE_MANIFEST, "docs/tcb.md",
                   "quality/api_surface.tsv", "quality/clippy_grade_rules.json", "quality/diagnostics.json",
                   *SOURCE_API_FRAGMENTS, *SOURCE_RUNTIME_ADAPTERS}
SOURCE_RETIRED = {"compiler/backend.ouro", "compiler/checked_program_c.ouro", "compiler/extract.ouro",
                  "compiler/jsir.ouro", "compiler/pipeline.ouro", "compiler/print_c.ouro"}


def source_unit_allowed(name: str) -> bool:
    folded = name.lower()
    return bool(re.fullmatch(r"(?:compiler|runtime|std|tools)/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.ouro", name)
                and not re.search(r"/(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:/|\.ouro$)", folded)
                and folded not in SOURCE_RETIRED
                and not folded.startswith(("compiler/stage0/", "compiler/bootstrap/", "runtime/hosted/", "tools/hosted/")))


def source_catalog(names: list[str]) -> bytes:
    """Check the exact name table compiled into the standalone verifier."""
    chunks = [" ".join(names[i:i + 4]) for i in range(0, len(names), 4)]
    return ("-- Generated by coil toolchain sources --inventory from the compiler, tools and standard library.\n"
            'import "../std/string.ouro";\n\ndef native_source_names : List String :=\n'
            '    str_split (str_join " "\n      [ "' + '"\n      , "'.join(chunks) + '" ]) 32;\n').encode()


def source_inventory(root: Path) -> dict[str, str]:
    """Independently recover the shipping closure, including all worker images."""
    from selfhost_module_cache import collect_units, quoted_import_targets

    # Cross-check the Ouro catalog with the Windows assignment. A self-consistent
    # manifest from a truncated catalog must not pass either side of the transfer.
    groups = (root / ".github/scripts/native-groups.ps1").read_text(encoding="utf-8").split("} elseif ($Family", 1)[0]
    workers = re.findall(r'^\s*"ouro-([a-z0-9-]+)" = "(tools/[^"]+\.ouro)"$', groups, re.MULTILINE)
    entries = [("coil", "tools/coil.ouro"), ("tools", "tools/native_tools.ouro"), *workers]
    model = (root / "tools/native_tools_model.ouro").read_text(encoding="utf-8").split("def native_tools_clients", 1)[0]
    tools = re.findall(r'NativeToolOf "([a-z0-9-]+)" "(tools/[^"]+\.ouro)"', model)
    require(len(entries) == len(dict(entries)) == len({path for _, path in entries}) == 31
            and sorted(entries) == sorted(tools), "native tool catalogs disagree")
    digests = {}

    def read(name: str) -> bytes:
        path = evidence.native_path(root, name)
        require(path == root / name and 0 < path.stat().st_size <= 1024 * 1024, f"invalid native source {name}")
        data = path.read_bytes()
        digests[name] = sha256_bytes(data)
        return data

    has_absolute_import = False

    @functools.cache
    def direct_imports(name: str) -> list[str]:
        nonlocal has_absolute_import
        require(source_unit_allowed(name), f"non-native toolchain input: {name}")
        targets = quoted_import_targets(read(name).decode("utf-8"), name)
        has_absolute_import = has_absolute_import or any(Path(target).is_absolute() for target in targets)
        return targets

    units: set[str] = set()

    def imports(name: str) -> list[str]:
        # Absolute imports may follow different links on each walk.
        if not has_absolute_import and name in units:
            return []
        return direct_imports(name)

    # The tools need only part of std/. Also include modules reached solely
    # from user programs, with the same import and path checks on every root.
    library = sorted(path.relative_to(root).as_posix() for path in (root / "std").rglob("*.ouro"))
    require(library, "missing native standard library")
    for entry in [evidence.NATIVE_ENTRY, *(name for _, name in entries), *SOURCE_RUNTIME_MODULES, *library]:
        units.update(collect_units(entry, imports=imports, cycle_error=lambda path: f"cyclic source: {path}"))
    require(SOURCE_CATALOG in units and set(digests) == units, "incomplete native import capture")
    folder = root / "quality/api_surface"
    require(folder.is_dir() and folder.resolve() == folder, "missing or unsafe API fragment directory")
    fragments = {path.relative_to(root).as_posix() for path in folder.iterdir() if path.name.endswith(".tsv")}
    require(fragments == SOURCE_API_FRAGMENTS, "unexpected API fragment inventory")
    for item in SOURCE_METADATA:
        read(item)
    names = sorted(digests)
    require(len(set(name.lower() for name in names)) == len(names), "overlapping Windows source paths")
    require(digests[SOURCE_CATALOG] == sha256_bytes(source_catalog(names)),
            "stale compiled source catalog")
    manifest = "".join(f"{digests[name]}  {name}\n" for name in names if name != SOURCE_MANIFEST)
    require(digests[SOURCE_MANIFEST] == sha256_bytes(manifest.encode()),
            "native input digest or path differs; regenerate with coil toolchain sources --inventory")
    require(all(sha256_file(root / name) == digest for name, digest in digests.items()),
            "native source changed while checking the inventory")
    return {name: digests[name] for name in names}


def verify_seed_description(root: Path, pins: dict) -> dict:
    """Match the exact LF-terminated document read by the native release checker."""
    path = root / "docs/native_seed.json"
    require(all(re.fullmatch(pattern, pins.get(key, "")) for key, pattern in (
        ("P7_RUN_ID", r"[1-9][0-9]*"), ("P7_REVISION", r"[0-9a-f]{40}"),
        ("P7_REPORT_SHA256", r"[0-9a-f]{64}"), ("P7_COMPILER_SHA256", r"[0-9a-f]{64}"))),
        "invalid P7 seed pins")
    expected = {"kind": "ouro.native-seed.v1", "target": "x86_64-windows", "repository": "ouro-language/ouro",
                "run": int(pins["P7_RUN_ID"]), "revision": pins["P7_REVISION"],
                "evidence_sha256": pins["P7_REPORT_SHA256"], "artifact": "N3", "file": "N3.exe",
                "sha256": pins["P7_COMPILER_SHA256"]}
    require(hash_json(evidence.native_json(path)) == hash_json(expected)
            and path.read_bytes() == (json.dumps(expected, indent=2) + "\n").encode(),
            "native seed pin drift in docs/native_seed.json")
    return expected


def transfer_native_sources(output: Path, pins: dict) -> None:
    digests = source_inventory(ROOT)
    graph = inputs()
    require(all(digests.get(name) == digest for name, digest in graph["sources"].items()),
            "compiler and tool sources differ")
    seed = ROOT / DIR / "N3/N3.exe"
    expected = verify_seed_description(ROOT, pins)
    require(sha256_file(seed) == expected["sha256"]
            and sha256_file(ROOT / DIR / "evidence.json") == expected["evidence_sha256"], "native seed pin drift")
    output.mkdir(parents=True, exist_ok=False)
    for name, digest in digests.items():
        dest = output / "source" / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / name, dest)
        require(sha256_file(dest) == digest, f"native input changed: {name}")
    shutil.copyfile(seed, output / "N1.exe")
    require(sha256_file(output / "N1.exe") == expected["sha256"], "copied seed changed")
    (output / "compiler.units").write_bytes(("".join(name + "\n" for name in graph["units"])).encode())
    shutil.copyfile(ROOT / ".github/scripts/native-rebuild.ps1", output / "observe.ps1")
    print("manifest=" + digests[SOURCE_MANIFEST])
    print("units=" + sha256_file(output / "compiler.units"))
    print("observer=" + sha256_file(output / "observe.ps1"))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    commands = parser.add_subparsers(dest="action", required=True)
    for name in ("prepare", "collect", "behavior"):
        child = commands.add_parser(name)
        child.add_argument("stage", choices=STAGES)
        if name == "behavior":
            child.add_argument("suite", choices=SUITES)
    commands.add_parser("pilot")
    commands.add_parser("assemble")
    args = parser.parse_args()
    require(ROOT == Path.cwd() and sys.platform == "win32" and platform.machine().lower() in {"amd64", "x86_64"}
            and struct.calcsize("P") == 8, "run from the repository root on Windows x64")
    if args.action == "prepare":
        prepare_stage(args.stage)
    elif args.action == "collect":
        collect_stage(args.stage)
    elif args.action == "pilot":
        measure_suite("N1", "runtime")
    elif args.action == "behavior":
        behavior(args.stage, args.suite)
    else:
        assemble()


if __name__ == "__main__":
    main()
