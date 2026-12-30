#!/usr/bin/env sh
set -eu

cd "$(dirname "$0")/.."
# shellcheck source=scripts/python.sh
. scripts/python.sh
cc=${CC:-gcc}
"${PYTHON:?native Windows Python is required}" -c '
import os, platform, subprocess, sys
if os.name != "nt" or platform.machine().lower() not in ("amd64", "x86_64") or sys.maxsize <= 2**32:
    raise SystemExit("windows-targeted requires 64-bit Python on Windows x86-64")
target = subprocess.check_output([sys.argv[1], "-dumpmachine"], text=True, timeout=10).strip()
if target != "x86_64-w64-mingw32":
    raise SystemExit(f"windows-targeted requires x86_64-w64-mingw32, got {target}")
' "$cc"

mkdir -p _build/ci/windows-targeted
work=$(mktemp -d _build/ci/windows-targeted/run.XXXXXX)
compiler=${OURO_C_BUILD_DIR:-_build/c}/ouro1
producer=$work/ouro-native-build.exe
"$PYTHON" scripts/windows_targeted_producer.py "$producer" --compiler "$compiler"
export OURO_SCHEDULER_JOBS=1 OURO_JOBS=1 OURO_FRONTEND_JOBS=1 RAYON_NUM_THREADS=1

"$PYTHON" scripts/windows_kernel_artifact.py --producer "$producer"

check_binary64() {
    name=$1
    shift
    if "$PYTHON" scripts/native_binary64_suite.py "$work/$name.exe" "$@" >"$work/$name.log" 2>&1; then
        cat "$work/$name.log"
    else
        status=$?
        cat "$work/$name.log" >&2
        return "$status"
    fi
}
check_exit() {
    "$PYTHON" -c '
import subprocess, sys
image, expected = sys.argv[1:]
status = subprocess.run([image], timeout=10).returncode
if status != int(expected):
    raise SystemExit(f"WINDOWS_TARGETED: FAIL {image} exited with {status}, expected {expected}")
' "$1" "$2"
}

OURO_MEM_TRACE=0 "$PYTHON" - "$producer" "$work" <<'PY'
from pathlib import Path
import re
import subprocess
import sys

producer, work = sys.argv[1], Path(sys.argv[2])
root = "tests/native_build_import_main.ouro"
library = "tests/native_build_import_lib.ouro"
phases = b"read check lower mir codegen pe publish".split()
timings = b"".join(b"native-build: phase=" + phase + rb" elapsed_ms=[0-9]+\n" for phase in phases)

def build(*args):
    return subprocess.run([producer, *args],
                          stdin=subprocess.DEVNULL, capture_output=True, timeout=120)

usage = build("--timings", root)
if usage.returncode != 2 or usage.stdout or not usage.stderr.startswith(b"native-build: usage: "):
    raise SystemExit(f"WINDOWS_TARGETED: --timings usage exit={usage.returncode} stderr={usage.stderr!r}")

plain, timed = work / "plain-import.exe", work / "timed-import.exe"
for flags, output, stderr in (([], plain, b""), (["--timings"], timed, timings)):
    result = build(*flags, root, output.as_posix(), library, root)
    if (result.returncode != 0 or result.stdout != (output.as_posix() + "\n").encode()
            or re.fullmatch(stderr, result.stderr) is None):
        raise SystemExit(f"WINDOWS_TARGETED: explicit units {flags} exit={result.returncode} "
                         f"stdout={result.stdout!r} stderr={result.stderr!r}")
if plain.read_bytes() != timed.read_bytes():
    raise SystemExit("WINDOWS_TARGETED: --timings changed the emitted PE")

missing = work / "missing-import.exe"
rejected = build("--timings", root, missing.as_posix(), root)
if (rejected.returncode != 1 or rejected.stdout or b"native-build: source:92:" not in rejected.stderr
        or re.findall(rb"^native-build: phase=(\w+)", rejected.stderr, re.MULTILINE) != phases[:2]
        or missing.exists()):
    raise SystemExit(f"WINDOWS_TARGETED: omitted explicit import exit={rejected.returncode} "
                     f"stdout={rejected.stdout!r} stderr={rejected.stderr!r} output={missing.exists()}")
PY
check_exit "$work/timed-import.exe" 42

"$producer" tests/native_managed/source_binary64.ouro "$work/binary64.exe"
check_binary64 binary64
"$producer" tests/native_managed/source_binary64_abi.ouro "$work/binary64-abi.exe"
check_binary64 binary64-abi --abi-cc "$cc"
"$producer" tests/native_managed/source_browser_u64.ouro "$work/browser-u64.exe"
check_exit "$work/browser-u64.exe" 42
"$producer" tests/native_managed/source_numeric_types.ouro "$work/numeric-types.exe"
check_exit "$work/numeric-types.exe" 42
"$producer" tests/native_managed/source_typed_literals.ouro "$work/typed-literals.exe"
check_exit "$work/typed-literals.exe" 42
"$producer" tests/native_managed/source_operators.ouro "$work/operators.exe"
check_exit "$work/operators.exe" 42
"$producer" tests/language_ergonomics/multimatch_runtime.ouro "$work/multimatch.exe"
check_exit "$work/multimatch.exe" 0
"$producer" tests/native_managed/source_static_arrays.ouro "$work/static-arrays.exe"
check_exit "$work/static-arrays.exe" 42
"$PYTHON" -c '
from pathlib import Path
from struct import unpack_from
import sys
payload = bytes((2, 1)) * 256
image = Path(sys.argv[1]).read_bytes()
pe, = unpack_from("<I", image, 60)
count, optional = unpack_from("<H12xH", image, pe + 6)
sections = pe + 24 + optional
for offset in range(sections, sections + count * 40, 40):
    name, size, start, flags = unpack_from("<8s8xII12xI", image, offset)
    if name.rstrip(b"\0") == b".rdata" and not flags & 0x80000000:
        if payload in image[start:start + size] and image.count(payload) == 1:
            break
else:
    raise SystemExit("WINDOWS_TARGETED: expected one 512-byte U16 table in read-only .rdata")
' "$work/static-arrays.exe"
"$producer" --coil-dispatch build tests/native_execution_contracts/scalar.ouro \
    --noalloc double_word --tailrec double_word --out "$work/contracts.exe"
check_exit "$work/contracts.exe" 0
if "$producer" --coil-dispatch build tests/native_execution_contracts/scalar.ouro \
        --noalloc main --out "$work/rejected-contract.exe" >"$work/contract.log" 2>&1; then
    echo "WINDOWS_TARGETED: FAIL noalloc accepted the external call" >&2
    exit 1
fi
grep -F -- "--noalloc main no local body for symbol " "$work/contract.log"
test ! -e "$work/rejected-contract.exe"
"$cc" -std=c11 -O1 -I runtime tests/browser/u64_runtime_test.c runtime/ouro_rt.c \
    runtime/browser/u64.c -o "$work/browser-u64-runtime.exe"
check_exit "$work/browser-u64-runtime.exe" 0
"$producer" tests/native_managed/process_parallel.ouro "$work/parallel.exe"
"$PYTHON" scripts/frontend_native_parallel.py --binary "$work/parallel.exe" --out "$work/process"

"$PYTHON" scripts/frontend_native_parallel_u32.py --prepare-fault-sources "$work/faults"
"$producer" tests/native_managed/source_parallel_u32.ouro "$work/u32.exe"
for fault in second-launch join; do
    "$producer" "$work/faults/$fault/tests/native_managed/source_parallel_u32.ouro" "$work/$fault.exe"
done
"$PYTHON" scripts/frontend_native_parallel_u32.py --binary "$work/u32.exe" \
    --second-launch-fault-image "$work/second-launch.exe" --join-fault-image "$work/join.exe" --out "$work/u32.json"
"$PYTHON" scripts/win32_file_layout.py --builder "$producer" --cc "$cc" --out "$work"
"$cc" -std=c11 -O2 -Wall -Wextra -Werror -msse2 -shared runtime/windows_simd.c \
    runtime/windows_atomics.c runtime/windows_d3d12.c -o "$work/ouro-win64.dll" -ld3d12 -ldxgi -ldxguid -luuid
"$cc" -std=c11 -O2 -Wall -Wextra -Werror -shared tests/windows_threads.c -o "$work/ouro-threads-test.dll"
for feature in simd atomics threads d3d12; do
    "$producer" "tests/windows_$feature.ouro" "$work/$feature.exe"
    "$PYTHON" - "$work/$feature.exe" "$feature" <<'PY'
import subprocess
import sys

image, feature = sys.argv[1:]
expected = {"simd": 18, "atomics": 0, "threads": 4, "d3d12": 18}[feature]
result = subprocess.run([image], capture_output=True, timeout=60)
rows = result.stdout.splitlines()
if (result.returncode or result.stderr or len(rows) != expected
        or any(not row.startswith(b"ok ") for row in rows)):
    raise SystemExit(f"WINDOWS_TARGETED: FAIL {feature} exit={result.returncode} "
                     f"stdout={result.stdout!r} stderr={result.stderr!r}")
print(f"WINDOWS_TARGETED: {feature} exit=0 rows={len(rows)}")
PY
done
echo "WINDOWS_TARGETED: PASS $work"
