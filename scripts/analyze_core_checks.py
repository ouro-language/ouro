#!/usr/bin/env python3
"""Prepare native precision tools and run bounded analyzer core checks.

For check-only runs, Windows bounds up to ten workers with one 3 GiB Job
Object. Linux reserves 3 GiB per concurrent check. Each POSIX check
keeps its 2944 MiB address space limit.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Lock

from local_scheduler import JOBS_ENV, MEMORY_ENV, Allocation, Task, available_memory_mib, bounded_jobs, configured_jobs, run_tasks
from ourosmith import ROOT
from ourosmith.host import build_config, environment, job_count, shell, tool_entry
from ourosmith.limits import run_limited
from repo_support import write_json_atomic

EXPENSIVE_CORES = {"host", "frontend_helpers", "imports", "deadcode_patterns"}
CHECK_MEMORY_MIB = 3072


def command_environment():
    env = environment(build=True)
    for key in ("OURO_C_BUILD_DIR", "OURO1_COMPILER"):
        if key in os.environ:
            env[key] = os.environ[key]
    return env


def prepare_precision_tools(out: Path, compiler: str, *, contract_cores: list[str] | None = None) -> bool:
    """Prepare selected contract cores or the extended suite. False retains serial builds."""
    from native_tool_build import C_BUILD_BASE_MEMORY_MIB, C_WORKER_MEMORY_MIB, tool_companions
    from ouro_build import cache_build_access, trim_cache
    from quality_shadow import ANALYZER_CORES

    cores = ANALYZER_CORES
    if contract_cores is not None:
        selected = set(contract_cores)
        if unknown := selected.difference(cores):
            raise ValueError(f"unknown analyzer precision cores: {', '.join(sorted(unknown))}")
        if len(selected) < 2 or not os.environ.get(JOBS_ENV) or not os.environ.get(MEMORY_ENV):
            return False
        cores = tuple(core for core in cores if core in selected)

    jobs = configured_jobs()
    memory = available_memory_mib()
    if jobs < 2 or memory is None or memory < 2 * (C_BUILD_BASE_MEMORY_MIB + C_WORKER_MEMORY_MIB):
        return False

    builds = {}
    tasks = []

    def add(entry: str, binary: str, case: str) -> None:
        if entry in builds:
            return
        companions = tool_companions(entry)
        for dependency, name in companions:
            add(dependency, name, "style_build_" + name)
        builds[entry] = (binary, case)
        tasks.append(Task(entry, tuple(path for path, _ in companions),
                          base_memory_mib=C_BUILD_BASE_MEMORY_MIB, memory_mib=C_WORKER_MEMORY_MIB))

    if contract_cores is None:
        for tool in ("fix", "fmt"):
            add(tool_entry(tool), "style-" + tool, "style_build_" + tool)
    for core in sorted(cores, key=lambda name: name not in EXPENSIVE_CORES):
        add(f"tests/analyze/precision/{core}.ouro", "precision-" + core, "precision_build_" + core)

    timing_lock = Lock()

    def prepare(task: Task, allocation: Allocation) -> int:
        binary, case = builds[task.name]
        command = [sys.executable, "-B", "scripts/native_tool_build.py", task.name, str(out / binary),
                   "--compiler", compiler, "--fuel", "60000", "--jobs", str(allocation.jobs),
                   "--prepared-companions", proofs]
        started = time.monotonic_ns()
        raw = out / (case + ".raw")
        try:
            with raw.open("wb") as stdout, (out / (case + ".err")).open("wb") as stderr:
                result = subprocess.run(command, cwd=ROOT, env={**os.environ, **allocation.environment()},
                                        stdout=stdout, stderr=stderr)
            elapsed = (time.monotonic_ns() - started) // 1_000_000
            rc = result.returncode if result.returncode >= 0 else 128 - result.returncode
            with timing_lock:
                print(f"QUALITY_TIMING suite=analyze-precision phase=prepare case={case} rc={rc} elapsed_ms={elapsed}",
                      file=sys.stderr, flush=True)
            (out / (case + ".out")).write_bytes(raw.read_bytes().replace(b"\r", b""))
        except OSError as error:
            raise RuntimeError(f"{case} native build failed: {error}") from error
        return rc

    # Protect companion receipts from cache eviction until both consumers finish.
    cfg = build_config()
    with cache_build_access(cfg), tempfile.TemporaryDirectory(dir=out, prefix="proofs-") as proofs:
        results, _ = run_tasks(tasks, jobs=jobs, memory_mib=memory, run=prepare, stop=bool)
    for entry, (_, case) in builds.items():
        rc = results.get(entry)
        if rc:
            for suffix in (".out", ".err"):
                sys.stderr.buffer.write((out / (case + suffix)).read_bytes())
            raise RuntimeError(f"{case} native build failed, exit={rc}")
    if results.keys() != builds.keys():
        raise RuntimeError("incomplete native preparation")
    trim_cache(cfg)
    return True


def run_checks(files: list[str], out: Path, jobs: int) -> dict:
    started = time.perf_counter()
    out.mkdir(parents=True, exist_ok=True)
    env, sh = command_environment(), shell().as_posix()
    jobs = min(10, bounded_jobs(max(1, jobs)), max(1, len(files) - 1))
    if os.name != "nt":
        budget = None
        if sys.platform == "linux" and JOBS_ENV in env and MEMORY_ENV in env and build_config().get_bool("cache_enabled"):
            budget = available_memory_mib(only_if_limited=True)
        jobs = min(jobs, max(1, (budget or 0) // CHECK_MEMORY_MIB))
    # OURO_JOBS is part of the collector launch digest. Limit each worker
    # through the scheduler without invalidating the warm launch.
    worker_env = {**env, JOBS_ENV: "1", "OURO_FRONTEND_JOBS": "1"}
    if os.name != "nt" and jobs > 1:
        worker_env[MEMORY_ENV] = str(CHECK_MEMORY_MIB)
    memory = CHECK_MEMORY_MIB if os.name == "nt" else 2944

    def check(item, *, child_env=worker_env):
        index, path = item
        argv = [sh, "scripts/ouro1.sh", "check", path, "200000"]
        result = run_limited(argv, cwd=ROOT, env=child_env, timeout_s=300, memory_mb=memory)
        status = "PASS" if result.ok else "TIMEOUT" if result.status == "timeout" else "FAIL"
        log = out / f"{index:02}-{Path(path).stem}.log"
        row = {"file": path, "command": argv, "status": status,
               "exit_code": result.returncode, "resource": result.classify(),
               "seconds": round(result.elapsed_s, 3), "peak_mb": round(result.peak_rss_mb, 3),
               "log": log.as_posix()}
        log.write_text(json.dumps(row) + "\n" + result.stdout + result.stderr, encoding="utf-8")
        return row

    # The wrapper may bootstrap the compiler/collector. Finish that first;
    # subsequent check invocations only read them and own their output logs.
    rows = [check((0, files[0]), child_env=env)]
    if rows[0]["status"] == "PASS":
        completed = {0: rows[0]}
        pooled = []
        exclusive = (ROOT / "tools/analyze/drive_main.ouro").resolve() if os.name == "nt" else None
        # This entry checks the complete analyzer/frontend closure. On Windows,
        # give its existing deadline CPU time without competing core checks.
        for item in enumerate(files[1:], 1):
            if exclusive is not None and (ROOT / item[1]).resolve() == exclusive:
                completed[item[0]] = check(item, child_env=env)
            else:
                pooled.append(item)
        if jobs > 1 and len(pooled) > 1:
            if os.name != "nt":
                long_checks = EXPENSIVE_CORES | {"drive_main", "drive", "drive_smells", "drive_env",
                                                 "unit", "architecture"}
                pooled.sort(key=lambda item: Path(item[1]).stem not in long_checks)
            with ThreadPoolExecutor(max_workers=jobs) as pool:
                results = list(pool.map(check, pooled))
        else:
            results = [check(item) for item in pooled]
        for item, row in zip(pooled, results, strict=True):
            completed[item[0]] = row
        rows = [completed[index] for index in range(len(files))]
    passed = len(rows) == len(files) and all(row["status"] == "PASS" for row in rows)
    report = {"kind": "ouro.analyzer-core-checks.v1", "pass": passed,
              "jobs": jobs, "requested_checks": len(files), "wrapper_launches": len(rows),
              "seconds": round(time.perf_counter() - started, 3), "checks": rows}
    write_json_atomic(out / "report.json", report)
    for row in rows:
        print(f"ANALYZE_CORE {row['status']} {row['file']} exit={row['exit_code']} log={row['log']}", flush=True)
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("files", nargs="+")
    args = parser.parse_args(argv)
    out = args.out.resolve()
    if args.worker:
        return int(not run_checks(args.files, out, job_count())["pass"])
    out.mkdir(parents=True, exist_ok=True)
    report_path = out / "report.json"
    report_path.unlink(missing_ok=True)
    command = [sys.executable, str(Path(__file__).resolve()), "--worker", "--out", out.as_posix(), *args.files]
    result = run_limited(command, cwd=ROOT, env=command_environment(), timeout_s=1800, memory_mb=CHECK_MEMORY_MIB)
    (out / "pool.log").write_text(result.stdout + result.stderr, encoding="utf-8")
    print(result.stdout + result.stderr, end="")
    report = json.loads(report_path.read_text(encoding="utf-8")) if report_path.is_file() else {"pass": False}
    report.update({"pool_resource": result.classify(), "pool_exit_code": result.returncode,
                   "pool_seconds": round(result.elapsed_s, 3), "pool_peak_mb": round(result.peak_rss_mb, 3)})
    report["pass"] = report["pass"] and result.ok
    write_json_atomic(report_path, report)
    print(f"ANALYZE_CORE_POOL {'PASS' if report['pass'] else 'FAIL'} jobs={report.get('jobs', 1)} "
          f"launched={report.get('wrapper_launches', 0)} seconds={result.elapsed_s:.3f} peak_mb={result.peak_rss_mb:.3f}")
    return int(not report["pass"])


if __name__ == "__main__":
    raise SystemExit(main())
