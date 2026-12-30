"""Check Win64 layouts and by-value calls against a C compiler and the Windows API."""

import argparse
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SOURCE = "tests/win32_file_layout.ouro"
BY_VALUE = "tests/win32_file_layout_by_value.ouro"


def run(command, *, cwd=ROOT, status=0, timeout=30):
    result = subprocess.run(command, cwd=cwd, capture_output=True, timeout=timeout)
    if result.returncode != status or (status == 0 and result.stderr):
        raise ValueError(f"{command} exited {result.returncode} (expected {status}): {result.stderr[:1500]!r}")
    return result


def check_signature(builder, work):
    source = (ROOT / BY_VALUE).read_text(encoding="utf-8")
    argument = " -> Win32AttributeData -> Runtime U32"
    if source.count(argument) != 1:
        raise ValueError(f"{BY_VALUE}: expected one aggregate argument in the extern declaration")
    control = work / "by-pointer.ouro"
    relative_import = Path(os.path.relpath(ROOT / "runtime/native_types.ouro", work)).as_posix()
    control.write_text(source.replace('"../runtime/native_types.ouro"', f'"{relative_import}"')
                       .replace(argument, " -> RawPtr U8 -> Runtime U32"), encoding="utf-8")
    check = [builder, "--coil-dispatch", "check"]
    if run([*check, control.relative_to(ROOT).as_posix()]).stdout.splitlines() != [b"CHECK_OK"]:
        raise ValueError(f"{control}: compiler did not confirm the pointer signature")
    rejected = run([*check, BY_VALUE], status=1)
    if rejected.stdout or not re.search(rb"^coil: source:42:[0-9]+\b", rejected.stderr):
        raise ValueError(f"{BY_VALUE}: expected an external declaration type error: {rejected.stderr[:1500]!r}")
    forged = run([*check, "tests/win64_layout_private.ouro"], status=1)
    if forged.stdout or not re.search(rb"^coil: source:95:[0-9]+\b", forged.stderr):
        raise ValueError(f"expected a private layout constructor error: {forged.stderr[:1500]!r}")


def exclusive_sample(path, flags):
    import _winapi
    import msvcrt

    create_new = 1
    handle = _winapi.CreateFile(path, _winapi.GENERIC_WRITE, 0, 0, create_new, stat.FILE_ATTRIBUTE_NORMAL, 0)
    try:
        return msvcrt.open_osfhandle(handle, flags)
    except OSError:
        _winapi.CloseHandle(handle)
        raise


def check_metadata(cc, builder, work):
    oracle = work / "sdk.exe"
    image = work / "metadata.exe"
    run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror", str(ROOT / "tests/win32_file_layout.c"),
         "-o", str(oracle)], timeout=60)
    run([builder, SOURCE, image.relative_to(ROOT).as_posix()], timeout=240)
    for program in (oracle, image):
        missing = run([program], cwd=work, status=2)
        if missing.stdout or missing.stderr:
            raise ValueError(f"{program}: missing file produced output")
    sample = work / "f"
    payload = bytes(range(251)) + b"sample"
    # A data read can change the last-access time between the two metadata queries.
    with open(sample, "xb", opener=exclusive_sample) as stream:
        stream.write(payload)
        stream.flush()
        os.utime(sample, (1630000000, 1700000000))
        expected = [int(field) for field in run([oracle], cwd=work).stdout.splitlines()]
        if len(expected) != 9 or expected[-2:] != [0, len(payload)] or expected[3:5] == expected[5:7]:
            raise ValueError(f"{oracle}: unexpected fields for the sample file: {expected}")
        actual = run([image], cwd=work).stdout
    if actual != struct.pack("<9I", *expected):
        raise ValueError(f"{SOURCE}: metadata {actual.hex()} differs from the Windows fields {expected}")


def check_layout(builder, work):
    source = "tests/win64_layout_tests.ouro"
    image = work / "layout-tests.exe"
    run([builder, source, image.relative_to(ROOT).as_posix()], timeout=240)
    lines = run([image], cwd=work).stdout.splitlines()
    if not lines or any(not line.startswith(b"ok ") for line in lines):
        raise ValueError(f"{source}: incomplete test report: {lines!r}")
    return len(lines)


def check_values(cc, builder, work):
    source = "tests/win64_value.ouro"
    image = work / "value-probe.exe"
    library = work / "ouro-value-test.dll"
    run([cc, "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-shared",
         str(ROOT / "tests/win64_value.c"), "-o", str(library)], timeout=60)
    run([builder, source, image.relative_to(ROOT).as_posix()], timeout=240)
    expected = [
        "1 byte by value", "2 bytes by value", "4 bytes by value", "8 bytes by value",
        "3 bytes by value", "packed struct by value", "union by value",
        "24 bytes by value with stack arguments", "value buffer and ABI guards",
        "record classification", "released value storage",
    ]
    lines = run([image], cwd=work).stdout.decode("ascii").splitlines()
    if lines != [f"ok {name}" for name in expected]:
        raise ValueError(f"{source}: incomplete C ABI probe: {lines!r}")
    return len(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--builder", type=Path, required=True, help="existing ouro-native-build.exe")
    parser.add_argument("--cc", default=os.environ.get("CC", "gcc"), help="Win64 C11 compiler with windows.h")
    parser.add_argument("--out", type=Path, default=Path("_build"), help="work directory under _build")
    args = parser.parse_args()
    try:
        if os.name != "nt":
            raise ValueError("the metadata probe requires Windows x86-64")
        builder = args.builder.resolve(strict=True)
        output = (ROOT / args.out).resolve()
        output.relative_to(ROOT / "_build")
        output.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="win32-file-layout-", dir=output) as temp:
            work = Path(temp)
            check_signature(builder, work)
            check_metadata(args.cc, builder, work)
            cases = check_layout(builder, work)
            values = check_values(args.cc, builder, work)
    except (OSError, ValueError, subprocess.TimeoutExpired, struct.error) as error:
        print(f"WIN32_FILE_LAYOUT: FAIL {error}", file=sys.stderr)
        return 1
    print(f"WIN32_FILE_LAYOUT: OK {cases} layout tests, 9 metadata words, missing file, "
          f"managed aggregate and private constructor rejections, {values} C ABI checks")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
