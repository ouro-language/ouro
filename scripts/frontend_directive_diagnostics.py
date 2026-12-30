"""Check the compiler's directive diagnostic against the original imported source."""
import argparse
import re
import subprocess
from pathlib import Path


def check_diagnostic(compiler, work, source, code, label, message, hint, first, last):
    (work / "subject.ouro").write_bytes(source)
    check = subprocess.run([compiler, "check", "main.ouro", "999999",
                            "--unit", "subject.ouro", "--unit", "main.ouro"],
                           executable=compiler, cwd=work, capture_output=True, timeout=60, check=False)
    lines = check.stderr.decode("utf-8", errors="replace").splitlines()
    details = [int(match[1]) for line in lines
               if (match := re.fullmatch(rf"ouro1: CErr code={code} det=([0-9]+)", line))]
    if check.returncode != 1 or check.stdout or len(details) != 1:
        raise SystemExit(f"directive check failed, exit={check.returncode}, stdout={check.stdout!r}\n" + "\n".join(lines))
    offset = details[0]
    if not first <= offset <= last:
        raise SystemExit(f"{label} offset {offset} is outside {first}..{last}")
    before = source[:offset]
    line = before.count(b"\n") + 1
    column = offset - before.rfind(b"\n")
    owner = f"{label} error subject.ouro:{line}:{column} {message}"
    if owner not in lines or hint not in lines:
        raise SystemExit(f"expected {owner!r} and {hint!r}\n" + "\n".join(lines))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("work", type=Path)
    args = parser.parse_args()
    compiler = args.compiler.resolve()
    work = args.work
    work.mkdir(parents=True, exist_ok=True)
    (work / "main.ouro").write_bytes(b'import "subject.ouro";\n')
    prefix = b"-- original imported file\n#macro keep(x) := x;\n  "
    source = prefix + b"#reflect Missing as info;\n"
    check_diagnostic(compiler, work, source, 111, "OURO-META-001", "invalid #reflect directive or target",
                     "hint: Declare the target in this file before using #reflect Name as prefix;",
                     len(prefix), source.index(b";", len(prefix)))
    source = prefix + b"property invalid x := [] where True;\n"
    check_diagnostic(compiler, work, source, 116, "OURO-PROP-001", "malformed property declaration",
                     "hint: Declare distinct domains with at least one value each and a where condition.",
                     source.index(b"["), source.index(b"["))


if __name__ == "__main__":
    main()
