# Ouro command reference

Use the hosted launchers for a source checkout. For a standalone Windows
installation, start with the [native tool setup](#standalone-native-tools).
After [building the bootstrap toolchain](getting_started.md#build-the-bootstrap-toolchain),
run hosted examples from the checkout root in a POSIX-compatible shell
unless a command specifies another directory.

| Launcher | When to use it |
| --- | --- |
| `sh scripts/ouro1.sh` | Hosted commands. The wrapper builds most tools on demand. |
| `sh scripts/coil.sh` | The same hosted toolchain with project shortcuts such as `add`, `install` and `lock`. |
| `coil.exe` | Native Windows x86-64 commands. [Prepare its sibling executables](#standalone-native-tools) separately. |

- [Check or evaluate a module](#check-and-evaluate), [explore equations](#experimental-law-discovery), [compile a Windows program](#native-program-compile) or [select a named program](#named-programs).
- [Build a Wasm library](#browser-library-build), [package an extension](#package-a-browser-extension) or [run a browser probe](#browser-extension-probe).
- [Format](#formatter), [apply fixes](#autofixer), [analyze and lint](#analyzer-and-linter), [test](#user-tests) or [generate API pages](#documentation-generator).
- [Manage packages](pkg.md#commands), [start the language server](#language-server) or [configure VS Code](../editors/vscode/README.md).
- [Try checked transformations, cost contracts and differential tests](research/optimization_contracts.md#checked-language-experiments) with the hosted `lab` commands.

## Check and evaluate

Use the [natural-number example](../samples/examples/nat.ouro) to check a
module, inspect its dependency order and evaluate two terms. For `eval`,
the source directory must be writable. The wrapper creates a temporary
source file beside the input and runs the compiled program on the host.

```sh
sh scripts/ouro1.sh check samples/examples/nat.ouro
sh scripts/ouro1.sh collect samples/examples/nat.ouro
sh scripts/ouro1.sh eval samples/examples/nat.ouro --print four
sh scripts/ouro1.sh eval samples/examples/nat.ouro --eval 'add four two' --type Nat
```

`check` typechecks the module and all its imports. Look for `CHECK_OK`.
`collect` prints the source paths in dependency order, entry file last.
Both resolve relative input paths from the caller's directory. The checked
program output path also starts there. The collector verifies that normalizing
the entry path preserves the file and its directory for relative imports.
Hosted `check` and `collect` reject line breaks in entry paths and literal
backslashes in POSIX entry paths. Use forward slashes
for portable module names. To set the check budget, pass the fuel after
the file name. The hosted default is `OURO1_CHECK_FUEL` or `16000` if unset.

`check` and `build` reject [repeated pure calls](architecture.md#checking-and-checked-data)
with `OURO-WORK-001`. For example, if `work` computes a `Nat` from a local
`n`, replace `plus (work n) (work n)` with
`let value : Nat := work n in plus value value`. Check nested arguments and
intervening `let` bindings too. A wrapper that forwards `n` to `work` can
trigger the same diagnostic. Run the same command again after the edit.
When the two direct calls can be located, the diagnostic underlines
`first call` and `repeated call`. For a forwarded call or an ambiguous
pair, it can show the enclosing declaration instead. The compiler leaves
the source unchanged.

For simple inductive types, a failed check can point to an argument of a
nested call, an annotated expression, a local binding or a branch. An
incomplete `match` lists the missing constructors in declaration order when
the subject and supplied arms can be identified. With no imports, a unique
visible name one insertion, deletion, substitution or adjacent transposition
away can produce a `Did you mean` suggestion. Ambiguous cases retain the
enclosing declaration or the original error.

Excerpt columns count terminal cells. Common combining marks share a cell
with their base. Wide East Asian characters and common emoji sequences take
two cells. This approximation can differ from a terminal's font or Unicode
version. The source ranges still use byte offsets.

`eval` resolves relative paths from the checkout root. Choose one of
`--print NAME` and `--eval EXPR`. The wrapper checks the term in the module's
scope, emits C, and runs the resulting program with the C runtime. The two
examples print four and six as `Nat` constructors. The default result type
is `Nat`. Use `--type TYPE` for another type and `--fuel N` to override the
evaluation command's default compiler budget of `2000`.
The printer uses the checked result type to select the `Nat` format.

The native [evaluation command](../tools/native_eval.ouro) accepts the same
two examples from the checkout root.

```powershell
coil eval samples/examples/nat.ouro --print four
coil eval samples/examples/nat.ouro --eval "add four two" --type Nat --fuel 2000
```

The evaluator adds one declaration to the root in memory, checks the
entire import closure and normalizes the expression with the kernel. It
prints the result on stdout and describes the backend on stderr. Use it
for closed pure expressions. It does not execute effects. A malformed
request exits with status 2. A rejected module, a stuck expression or
exhausted fuel exits with status 1.
Other constructors use the runtime tag and field list, without a type label.

For transformation tests, write a
[checked snapshot](kernel_core_artifact.md#current-checked-snapshot)
to a dedicated output file. This can overwrite the destination. Use the
snapshot only after a successful check. An earlier file may survive a
failed check and a write failure can leave partial output.
The hosted `check FILE` command accepts one optional decimal fuel argument
and one `--emit-checked-program PATH`. Invalid arguments exit with status 2
before the collector or compiler starts.

```sh
sh scripts/ouro1.sh check samples/examples/nat.ouro --emit-checked-program _build/nat.checked
```

The [serializer](../compiler/checked_program_output.ouro) writes
`ouro.checked-program.v1`. For the retired JSON replay format, see the
[archive](kernel_core_artifact.md#archived-json-format).

### Fast checks while editing

Use the prepared compiler and collector to check several files in one run.
The hosted command checks the installed collector's build receipt against its current
sources and build settings. It also checks the scanner receipt when using `--lint`.
The command reports missing or stale tools without starting a build. To check with
a separate development toolchain, set `OURO1_COMPILER` and `OURO_PREPARED_COLLECTOR`
to the executable paths. This explicit collector can have its own sources and build settings.
Results reflect the selected compiler version, even after compiler source edits. In PowerShell, replace
`sh scripts/coil.sh check --fast` with `python -B scripts/fast_check.py`.
Both entry points select the compiler directory from `OURO_C_BUILD_DIR`,
then from the toolchain's `Ouro.seal`, with `_build/c` as the default.

```sh
sh scripts/coil.sh check --fast samples/examples/nat.ouro std/types.ouro
sh scripts/coil.sh check --fast --watch samples/examples/nat.ouro
sh scripts/coil.sh check --fast --base origin/main --plan
sh scripts/coil.sh check --fast --base origin/main --jobs 2
```

With explicit paths, each file is a root. Without paths, the hosted command
compares the working tree with `HEAD`, including staged and untracked files.
`--base REF` compares with the merge base of `HEAD` and a local ref. Both Git
modes check host script inventory coverage and follow reverse imports from
changed and deleted Ouro files. Consumers include compiler, standard library,
runtime and tool sources, registered compiler tests and sample cases.
Changes to native CLI, toolchain and release test inventories also trigger
the Windows runner's checks for test names and counts.
Under `tests/`, only registered cases are automatic roots. Other fixtures
can contain deliberate errors. Pass them explicitly to see their diagnostics.

- Use `--plan` to see the selected roots and hints without running the compiler.
  An edit to a common import can select many roots.
- The declaration index in `_cache/fast-check` reports signature and body
  changes since the previous scan. Use `--no-cache` to bypass it. The compiler
  checks every selected root and its imports regardless of index hits.
- Hints point to possible missing type annotations. The optional `--lint`
  flag also requires a prepared `ouro-strict-quality-firewall` in the C build
  directory and applies its release scan to changed production sources.
- `--jobs N` limits concurrent checks. The default is two. CPU and memory
  limits may reduce that count. Results appear as each process finishes.
  Use `--jobs 1` for input order. `--fuel N` overrides `OURO1_CHECK_FUEL`.
- `--watch` requires explicit paths. It polls the content of each root and
  its imports every second and runs fresh checks for affected roots. Stop
  with Ctrl+C. Restart after a collection failure or a toolchain change.

The [native Windows launcher](#standalone-native-tools) accepts
`coil.exe check --fast FILE.ouro [FILE.ouro ...]` for sequential checks.
Use `coil.exe check --fast --watch FILE.ouro` for one persistent editor
session. It checks immediately. Send `check` on stdin after saving a file
and `quit` to exit. End each command with LF or CRLF. Each response is
`CHECK_OK reused=N` or `CHECK_FAIL` on stdout. Errors go to stderr.
`N` counts declarations reused from the last successful snapshot.
Quit or an empty EOF returns the latest status. Start a new process after
64 checks to release the compiler arena.

Both batch commands continue after a rejected root and exit nonzero on
failure. A root can stop at its first blocking error. Run the relevant
[CI checks](ci.md#validation-matrix) for execution, generated artifacts,
bootstrap and platform behavior.

### Preview CI before pushing

Run `coil predict` in the checkout to inspect the [hosted job selection](ci.md#hosted-workflows).
In PowerShell use `python -B scripts/ci_predict.py` with the same options.
The preview assumes the workflow is triggered. Push and pull request events
in this workflow target `main` or `master`. A push to a feature branch alone
does not trigger this workflow.

```sh
sh scripts/coil.sh predict --event push --base origin/main --head HEAD
sh scripts/coil.sh predict --event pull_request --base origin/main --worktree
sh scripts/coil.sh predict --event pull_request --base "$BASE" --pr-head "$SOURCE" --head HEAD --json
sh scripts/coil.sh predict --event merge_group --base "$GROUP_BASE" --head HEAD --impact
```

For push use the previous ref value as the base. For a PR check out the
tested merge, pass its first parent as `--base` and its source parent as
`--pr-head`. Without `--head` a PR preview estimates from the source checkout.
For a merge group use the group base and the checked-out group head.
All revisions must be available locally.

The default diff compares commits. The JSON report lists staged, unstaged
and untracked paths separately. A dirty checkout can change policy or import
resolution, so this preview is approximate. Use `--worktree` to estimate
selection for current files, including untracked files and deletions.
It cannot reproduce the hosted text-only documentation shortcut.
`--impact` also traces quoted imports in the base and working tree for
production roots under `compiler/`, `std/`, `runtime/` and `tools/`.
These additional roots do not change the hosted lint command.

Planning runs no builds or CI jobs. Each invocation recomputes the selection.
The JSON report includes the scoped commands, fixture IDs, workflow owners,
matrix rows and dependencies. It cannot certify the host compiler or serve
as a Kernel receipt. A planned job has no execution result.

To check a single selected file in a clean checkout, request a probe.

```sh
sh scripts/coil.sh predict --event push --base origin/main --head HEAD \
  --probe lint-changed-fast -- compiler/extract.ouro
```

Repeat `--probe lint-changed-fast` once per path after `--`. The probe
requires an installed compiler with current bootstrap evidence and a matching
lint bundle. It may query the system C compiler version. It never builds
missing tools. Each file has a 60 second, 1024 MiB and 256 KiB output budget.
A successful file check leaves the rest of the job unverified.

Exit 0 means the requested preview or probes completed without a reproduced
failure. Exit 1 means a selected file reproduced a blocking lint diagnostic.
Exit 2 means the input, selection or requested checks are incomplete.
Inspect `gaps` in JSON or the error output. A preview never establishes CI success.

### Experimental law discovery

Use the hosted `laws` command to compare expressions over `List Nat`.
It uses the [prepared compiler and collector](#fast-checks-while-editing).
It creates a temporary directory beside the input, checks a module that
imports it and removes the directory on exit. The source directory must be
writable. No C compilation or program execution is required.

```sh
sh scripts/coil.sh laws std/prelude.ouro --functions append --max-length 1
sh scripts/coil.sh laws std/listx.ouro --functions reverse_lin,length,map
sh scripts/coil.sh laws std/assoc.ouro --functions set_from_list,nub,reverse_lin --depth 3
```

In PowerShell use `python -B scripts/ouro_laws.py` in place of
`sh scripts/coil.sh laws`. The standalone Windows launcher has no `laws` command.
The first example reports three different outcomes.

```text
PROVED      append Nat (Nil Nat) xs = xs
DISCOVERED  append Nat xs (Nil Nat) = xs
REFUTED     append Nat xs ys = append Nat ys xs  xs=[0]  ys=[1]  lhs=[0, 1]  rhs=[1, 0]
```

- `PROVED` requires the compiler to check an open proof for arbitrary input
  lists. For every predicate `P`, the generated function returns its argument
  of type `P lhs` at type `P rhs`. This works when conversion identifies both
  sides. A [static definition](tcb.md#checked-values) checks the proof's
  dependencies. With `--induct`, a failed conversion can also trigger a
  [structural induction attempt](research/optimization_contracts.md#discover-and-prove-equations).
- `DISCOVERED` means that the checked values matched on the selected finite
  domain. A larger domain may separate them. For example, lists of length two
  cannot expose every difference in duplicate handling on `[0, 1, 0]`.
- `REFUTED` includes the first differing input and both values. Lists are
  compared in order, including duplicates. A counterexample is a normal
  search result. Compiler errors, timeouts, missing tools and malformed
  observations stop the command with a nonzero exit status.

The default signature includes supported public definitions in the file
and visible `append`, `length` and `map`. Use `--functions NAME,...` to select
exact names from the file or its plain imports. Aliases and selective imports
are unsupported. The search accepts unary list transformations, functions
from lists to `Nat` and binary operations returning lists. Explicit type
parameters specialize to `Nat`. An equality parameter named `eq` uses
`eq_nat` when available. A supported function argument such as the one in
`map` uses `S`. These choices appear in the output.

The search groups expressions with the same result type and observations.
It also tests idempotence, empty-list identities and commutativity where
applicable. It reads normalized constructor data from a fresh
[checked snapshot](kernel_core_artifact.md#current-checked-snapshot).
No conjecture changes compiler optimization or program acceptance.

| Option | Default | Scope |
| --- | ---: | --- |
| `--depth N` | 2 | Compose unary functions up to depth 1–4. |
| `--max-length N` | 3 | Enumerate all lists over 0 and 1 up to length 1–4, starting with the empty list. Binary operations use all ordered pairs. |
| `--proofs N` | 2 | Attempt proofs for the first N matching equations, from 0 to 16. |
| `--induct` | Off | After conversion fails, try induction on a single list variable. |

The driver rejects searches over 2,048 observations before generating a
module. Narrow the function list or lower the bounds to fit this limit.
To turn a candidate identity into a checked replacement, see the
[end-to-end simplification](research/optimization_contracts.md#follow-one-simplification-end-to-end).

## Native program compile

`build FILE.ouro` checks the entry file and its imports and emits a Windows
PE image. The default program backend is `native` and the default
target is `x86_64-windows`. Use `doctor` to inspect the target, backend and
fuel settings. The native builder rejects `legacy-c`.

```sh
sh scripts/coil.sh doctor
sh scripts/ouro1.sh build samples/demo/01_hello.ouro --target x86_64-windows
sh scripts/ouro1.sh build samples/demo/01_hello.ouro --backend native --out _build/native/app.exe
```

The first build writes `_build/native/01_hello.exe`. The second selects a
different output path. Each option requires a value and may appear once.

For an ordinary Windows build, the driver keeps the normalized entry path
and the exact source bytes from import collection. It uses the same
buffered PE writer as a build with explicit ordered source units. The
writer packs each function as it goes. The driver validates the complete
program before publishing the image.

Win64 builds can check execution contracts on named scalar functions. The
same options work with a source path or `--program NAME`.

```sh
sh scripts/coil.sh build tests/native_execution_contracts/scalar.ouro --noalloc double_word --tailrec double_word
```

`--noalloc NAME` checks the function and its direct callees for managed
allocation. It follows calls transitively, including recursive calls. Stack
storage and writes through existing pointers are permitted. `--tailrec NAME`
requires an acyclic call graph after optimization. A self-call converted to
a loop satisfies the contract, as does a function with no calls. A remaining
direct or mutual recursion fails. The check also follows allocation runtime calls.
Both checks require a local body for every call and reject indirect and foreign
calls, including foreign functions marked `nogc`. They preserve the named
function even if it is inlined elsewhere. The builder checks the optimized MIR
before writing the executable and reports the failed option and function.

With a source path, the hosted wrapper resolves relative input and output
paths from the checkout root. `run FILE.ouro [PROGRAM_ARG ...]` builds
`_build/native/run/<stem>.exe`, prints its path on stdout and executes it
on Windows x86-64. The wrapper suppresses the build path for
[`run --program NAME`](#named-programs).

The hosted wrapper routes `--target wasm32` to the [browser builder](#browser-library-build).
Otherwise, an argument ending in `.ouro` selects program compilation.
Without one, `sh scripts/ouro1.sh build --profile dev` and
`sh scripts/ouro1.sh build --profile release` build the toolchain.
See [output publication and host limits](build.md#host-bound-build-boundary)
and the [native target contract](design.md#native-toolchain-contract).

The [native CLI](../tools/coil.ouro) checks library modules without requiring
an executable entry point. Native `coil collect FILE.ouro` uses the same
bounded import traversal as the native builder. It prints one normalized
path per line in dependency order, ending with the requested file. An
unreadable dependency or a cycle produces no partial list.
Native `coil check` defaults to 16000 fuel.
Program builds and runs use 200000. Unknown, repeated, or incomplete
check/build options return nonzero before compilation.

For an unknown command such as `coil chek`, the CLI suggests `check`
and exits with status 2. A suggestion requires a single matching command
within one insertion, deletion, replacement or swap of adjacent letters.
The CLI never runs a suggested command.

Native `coil run` checks, builds and atomically publishes
`_build/native/run/<stem>.exe`, then runs it with inherited stdin, stdout, stderr,
current directory and environment. Every argument after the source is passed
literally, including `--out` and `--`. The command has no build options. The
child owns stdout without a preceding build-path line. Build or process setup/wait errors
produce a `coil:` diagnostic and exit 1. Completed child exit codes, including
259, are preserved. Process cancellation uses the inherited-process runtime's
owned-job cleanup contract.

### Native optimization profiles

Use `--profile` with `coil build FILE.ouro` or `coil build --program NAME` for
a Windows x86-64 user program. Without tuning options the builder retains
the bootstrap pipeline and writes only the requested image.

| Profile | `--opt-level` | `--lto` | `--incremental` |
| --- | --- | --- | --- |
| `dev` | `1` | `off` | `true` |
| `release` | `3` | `thin` | `true` |
| `dist` | `3` | `fat` | `false` |

Individual flags override the selected profile. For example,
`coil build tests/native_managed/source_static_arrays.ouro --profile release --lto fat --incremental false`
uses level 3 and the whole-program specialization budget. With individual
flags alone, the starting values are `2`, `off` and `false`.

| Level | Main decisions |
| --- | --- |
| `0` | Validate and emit MIR. Skip the optional MIR passes and register reuse. |
| `1` | Inline small leaves, remove unreachable functions, fold integer constants and discard dead scalar writes. |
| `2` | Also unbox eligible folds, reuse scalar expressions and optimize guards and tail loops. |
| `3` | Increase budgets, merge eligible blocks, unroll short even loops and use four volatile registers. |
| `s` | Keep single-operation inlining and avoid loop expansion. |
| `z` | Skip inlining and use a larger scalar cleanup budget. |

Link-time optimization (LTO) uses the combined program MIR. `off` uses
the local budget. `thin` and `fat` expand the budgets for inlining and
scalar cleanup. `fat` can also share the cost of one scalar worker across
several calls. The [pass rules](architecture.md#native-optimization-passes)
limit both code growth and analysis work. Compare time and image size on
your own input when choosing a level.

Use `--profile-file PATH` to read a separate UTF-8 file. This selects
`dev` unless `--profile` selects another table. The file accepts the three
tables below, their literal keys and values, blank lines and `#` comments.
Each table and each key in a table may occur once. Missing keys retain the
preset. Unknown keys and tables fail even in an unselected profile.
The limits are 64 KiB and 1,024 lines. The builder does not search for a
file or change the format of `Ouro.seal`.

```toml
[profile.dev]
opt-level = 1
lto = "off"
incremental = true

[profile.release]
opt-level = 3
lto = "thin"
incremental = true

[profile.dist]
opt-level = 3
lto = "fat"
incremental = false
```

For profile-guided inlining, pass `--profile-use PATH` with execution
counts from a representative run. Supply one exact MIR function name,
one tab and its unsigned decimal count per line. Use printable ASCII names
without spaces, up to 255 bytes. Counts fit in 64 bits and at most 20
digits. The file has no header. It accepts LF or CRLF and at most 4,096
rows and 1 MiB. Duplicate names fail. A positive count gives that leaf
two additional instruction slots when the level permits expansion. Missing
or zero counts add no slots. The compiler consumes external counts and
does not instrument the program.

Incremental builds can write `OUT.exe.ouro-cache` beside the executable.
See [cache validation](build.md#native-function-cache) before sharing outputs.

### Windows x64 kernel image

Select the experimental `x86_64-windows-kernel` target explicitly. With no
`--out`, the builder writes `_build/native/<stem>.sys`. Declare the PE entry point in the root module as
[`DriverEntry`](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/wdm/nc-wdm-driver_initialize).
Ouro represents the driver object and registry path as opaque pointers.
The result holds the 32-bit NTSTATUS bits.

```ouro
def DriverEntry (_driver : RawPtr U8) (_registry_path : RawPtr U8) : Runtime I32 :=
    runtime_pure I32 (i32_sub (i32_literal 0) (i32_literal 1073741823));
```

Build [this fixture](../tests/native_kernel/entry.ouro) for offline inspection.
It ignores both arguments and returns `STATUS_UNSUCCESSFUL` (0xc0000001).

```sh
sh scripts/ouro1.sh build tests/native_kernel/entry.ouro --target x86_64-windows-kernel
```

The [lifecycle fixture](../tests/native_kernel/lifecycle.ouro) returns
`STATUS_SUCCESS` and defines a local
[`DriverUnload`](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/wdm/nc-wdm-driver_unload)
callback. It owns no devices or resources. To build it, run

```sh
sh scripts/ouro1.sh build tests/native_kernel/lifecycle.ouro --target x86_64-windows-kernel
```

A function named exactly `DriverUnload` must have type
`RawPtr U8 -> Runtime Unit`. Declare it in the root module. Its presence
instructs the builder to register it in the driver object before the
`DriverEntry` body runs. With this callback, only the OS may call
`DriverEntry`. Without it the builder leaves the unload slot untouched.
The driver must release any resources it owns on failed initialization
and on unload.

To test a freshly built native producer, pass its path to
`python -B scripts/windows_kernel_artifact.py --producer PATH`. The test reads
three images as data. It checks PE headers, checksums, unwind records,
entry points, relocations, callback registration, instruction sequences
and rejected builds. It never loads an image into Windows.

With NASM and QEMU installed, use the optional CPU test. Pass paths to
`nasm` and `qemu-system-x86_64` after `--emulate`.

```sh
python -B scripts/windows_kernel_artifact.py --producer PATH --emulate NASM QEMU
```

The [test ROM](../tests/native_kernel/lifecycle.asm) runs the lifecycle
fixture's text section in a single emulated CPU without disks or networking.
It calls the entry with a synthetic driver object, verifies the returned
status and pointer, then calls the registered callback. It checks the stack
and surrounding memory. This test does not exercise the Windows loader,
signing policy or I/O manager.

The builder emits an unsigned PE32+ image with subsystem `NATIVE` and no
imports. It provides no driver package, signature, device setup or loader.
Use the [kernel memory declarations](../runtime/platform/windows_kernel_memory.ouro)
for the supported operations. Read the [memory contract](design.md#windows-x64-kernel-memory)
and [compiler restrictions](tcb.md#native-lowering-and-pe-validation) before use.

### Named programs

Declare independent entry files in the project's `Ouro.seal`.

```text
seal 1

programs {
  quick = "src/quick.ouro"
  report = "src/report.ouro"
}
```

Run from the directory containing `Ouro.seal`. Use quoted relative `.ouro`
paths with forward slashes. Each entry file declares the imports for its own
program. Put `--program NAME` immediately after the command.

```sh
coil check --program quick
coil build --program report --out out/report.exe
coil run --program report --format csv
```

Use `sh /path/to/ouro/scripts/coil.sh` in place of `coil` with the hosted
launcher. The tool selects the entry before it collects imports. It checks every
import and declaration reached from that entry, including types and proofs.
Source files reachable only from other entries can be absent.

Relative output paths start at the project directory. The default build and
run outputs are `_build/native/<name>.exe` and
`_build/native/run/<name>.exe`. Run passes everything after the name to the
program.

Use an aliased import and [`open Alias in expr`](syntax.md#import-aliases) to limit where
unqualified names are visible inside a file.

### Native tool dispatch

For these commands, native `coil.exe` looks for a fixed executable beside
its loaded Windows image. It forwards the remaining arguments unchanged.
The child validates options and inherits stdin, stdout, stderr, the working
directory and the environment. The launcher preserves the completed child's
Windows exit code. Image or process failures produce a `coil:` diagnostic
on stderr and exit 1.

| Command | Executable | Additional requirements |
| --- | --- | --- |
| [`coil eval`](#check-and-evaluate) | `ouro-eval.exe` | Read access to the full import closure |
| [`coil collect`](#check-and-evaluate) | `ouro-tools.exe` | Read access to the full import closure |
| [`coil fmt`](#formatter) | `ouro-fmt.exe` | [Compiler worker for writes](#standalone-native-tools) |
| [`coil analyze`](../tools/analyze/README.md#native-bounded-entry) | `ouro-analyze.exe` | Separate base and drive workers |
| [`coil lsp`](#language-server) | `ouro-lsp.exe` | Native checker, formatter and an authorized workspace root |
| [`coil pkg`](pkg.md#native-commands) | `ouro-pkg.exe` | Native checker for package verification |
| [`coil test`](#user-tests) | `ouro-test.exe` | Native checker and builder |
| [`coil toolchain rebuild`](#native-successor-rebuild) | `ouro-toolchain.exe` | Accepted native producer |

The analyzer applies a provisional policy per worker. The dispatch code alone
cannot establish that a bundle was provisioned or that native IO and memory
use meet their targets. Keep the existing analyzer launchers and gates.

`coil lsp` reserves stdout for the server's protocol frames. It prints no
startup line. Before launch it checks `OURO_TEST_CHECK`, `OURO_PKG_CHECK`,
`OURO_HOSTED_COMPILER_WRAPPER` and `OURO_HOSTED_FMT` in order. It refuses
the first override returned by `prim_env_get`. The standalone
[hosted server](#hosted-language-server) uses those settings separately.

## Browser library build

Use the hosted wrapper with `--target wasm32` to build an experimental
library for a [custom popup](#use-an-ouro-function-in-your-extension),
[packaged application](#package-a-browser-extension) or
[browser probe](#browser-extension-probe). The build uses prepared local tools.
Set the following shell variables to absolute paths before running the examples.

| Variable | Required input |
| --- | --- |
| `OURO1_COMPILER` | The built Ouro compiler that emits C, normally `_build/c/ouro1` or `_build/c/ouro1.exe` |
| `LLVM_BIN` | Directory containing `clang` and `lld` 21.1.5 |
| `EMSCRIPTEN_ROOT` | Emscripten 6.0.8-git root with the [pinned revision](../scripts/browser_wasm_build.py), system sources and sysroot |
| `WASM_OPT` | Binaryen 132 `wasm-opt` executable |

The builder also uses Node.js for validation. Put `node` on `PATH` or
pass `--node FILE`. Choose a new output directory for each build. On
Windows, the direct command is `python -B scripts/browser_wasm_build.py`
followed by the arguments after `build`.

### Choose the exports

For one unary export, use `--export NAME`. The default signature is
`Bool -> Bool`. Use `--signature u64` for `MachineU64 -> MachineU64`
with exact JavaScript `BigInt` arguments and results. For byte lists, see
[the owned-byte profile](#pass-bytes-between-ouro-and-an-extension).

```sh
sh scripts/ouro1.sh build tests/browser/checked_wasm_bool.ouro --target wasm32 \
  --export invert --compiler "$OURO1_COMPILER" --llvm-bin "$LLVM_BIN" \
  --emscripten-root "$EMSCRIPTEN_ROOT" --wasm-opt "$WASM_OPT" --out _build/browser-bool

sh scripts/ouro1.sh build tests/browser/checked_wasm_u64.ouro --target wasm32 \
  --signature u64 --export identity_u64 --compiler "$OURO1_COMPILER" --llvm-bin "$LLVM_BIN" \
  --emscripten-root "$EMSCRIPTEN_ROOT" --wasm-opt "$WASM_OPT" --out _build/browser-u64
```

Use `--abi FILE` to declare several exports or a function with multiple
arguments. Omit both `--export` and `--signature` in this mode.
The v1 schema accepts closed libraries with up to 64 named exports.
Each export takes up to 32 `bool` or `u64` arguments and returns one of those
types. An empty parameter list exports a checked value as a zero-argument
function. The compiler checks every declaration against the named Ouro value.

```sh
sh scripts/ouro1.sh build tests/browser/checked_wasm_library.ouro --target wasm32 \
  --abi tests/browser/checked_wasm_library_abi.json --compiler "$OURO1_COMPILER" --llvm-bin "$LLVM_BIN" \
  --emscripten-root "$EMSCRIPTEN_ROOT" --wasm-opt "$WASM_OPT" --out _build/browser-library
```

After loading this library, `library.exports.choose(true, 9007199254740993n, 0n)`
returns `9007199254740993n`. See the [ABI declaration](../tests/browser/checked_wasm_library_abi.json)
and its [Ouro definitions](../tests/browser/checked_wasm_library.ouro).

### Build an external project

Set `PROJECT` to the absolute path of the project directory. Pass that
directory with `--project-root` and give the entry file as a separate
argument. Imports are relative to the file that contains them. The project
root reserves `std/` and `runtime/` for the toolchain's modules. For an entry in
`src/main.ouro`, use `import "../std/types.ouro";` for the standard Bool type
and `import "helper.ouro";` for a file alongside the entry.

The following example assumes the project exports `invert : Bool -> Bool`
and has a [version 2 package lock](pkg.md#lockfile-and-verification).
Omit `--locked` for a project without a lock.

```sh
sh scripts/ouro1.sh build "$PROJECT/src/main.ouro" --project-root "$PROJECT" --locked --target wasm32 \
  --export invert --compiler "$OURO1_COMPILER" --llvm-bin "$LLVM_BIN" \
  --emscripten-root "$EMSCRIPTEN_ROOT" --wasm-opt "$WASM_OPT" --out "$PROJECT/build/browser"
```

`--locked` requires `--project-root`. It checks each imported package's
complete installed tree in `_ouro_pkgs/`, including binary assets. The
compiler receipt records the lockfile SHA-256 and package digests. This
offline check allows 256 KiB for the lockfile, 1,024 tree entries and 64 MiB
of file bytes across checked packages, and 512 UTF-8 bytes per project-relative
path. Each package must contain a regular `Ouro.seal`.

### Use 64-bit arithmetic

Import `MachineU64` from `runtime/word_u64.ouro` in browser programs. The native
`U64` type aliases the same registered type. Import
`runtime/word_u64_ops.ouro` for arithmetic. For example, an entry in
`src/main.ouro` can expose checked multiplication with a caller-provided fallback.

```ouro
import "../std/types.ouro", "../runtime/word_u64.ouro";
import "../runtime/word_u64_ops.ouro" as Word;

def product_or (left : MachineU64) (right : MachineU64) (fallback : MachineU64) : MachineU64 :=
    match Word.u64_mul_checked left right with
    | Just value => value
    | Nothing => fallback
    end;
```

Declare this export with three `u64` parameters and a `u64` result using
`--abi`. The current C driver supports wrapping addition, subtraction and
multiplication, checked addition, subtraction, multiplication, division and
remainder, bitwise AND, OR and XOR, equality and unsigned less-than. Checked
overflow, underflow, and a zero divisor return `Nothing`. The build receipt's
`target.supported_intrinsics` lists the operations available with that compiler.
Older prepared compilers retain scalar transfer only. Shifts and word
conversions need separate lowering. For a checked U64 operation without a
browser implementation, the current emitter includes its canonical key in
the C diagnostic, for example `unsupported browser U64 primitive ouro.u64.shr`.

Large decimal and hexadecimal `Nat` literals can exhaust memory in the C
backend. The checked term for a literal such as `0x0102_0304` expands to
successor applications at execution time. For large public word inputs, pass
a `BigInt` through the `u64` ABI. The native C regression fixtures construct
large `Nat` boundaries from small operands using packed prelude arithmetic.

### Inspect the build

The output directory contains the library `module.wasm`, its schema `abi.json`,
the JavaScript loader `abi.mjs`, and their hashes in the compiler receipt
`manifest.json`. The [receipt](build.md#browser-build-inventory) lists the
Ouro sources and the C sources and headers Clang reported for each
translation unit. The builder hashes those inputs before compilation,
checks the compiler's dependency list,
and rechecks their bytes before linking. It also rechecks the prepared tool
executables before publishing.

Each publication attempt checks the recorded build scripts, loader, byte bridge
template and requested ABI when present. Subprocesses use a restricted
environment, and Clang uses explicit flags with default configuration files
disabled. A detected change fails the build.

The C input paths identify generated files, runtime sources, SDK files, or
Clang resources. Consumers accept compiler receipts up to 1 MiB. The
[browser target proposal](rfc/README.md#rfc-0006-browser-extension-libraries)
records the toolchain versions and profile limits.

When an export fails its requested signature, the builder reports the source
file, export name, and expected Ouro type alongside the checker diagnostic.
A uniquely located declaration also gets a one-based line and UTF-8 byte
column in the captured source.
The builder accepts up to 32 source files, 64 KiB each and 256 KiB in total.
If a nested import is missing or exceeds a source-collection limit, the
diagnostic shows the import path from the entry file to the failing source.
The source graphs of `std/bytes.ouro`, `std/crypto.ouro` and `std/jsonrpc.ouro`
fit the collection limits. Export signatures and supported primitives
still depend on the browser profile. For byte lists, use
`std/byte_validation.ouro` to validate octets,
`std/hex.ouro` to decode ASCII hex, or `std/leb128.ouro` to read an
unsigned LEB128 value.

To reduce the shipped Wasm size, add `--optimize-size` to
`ouro1 build FILE.ouro --target wasm32`. This selects Clang `-Oz` and
LLD `--strip-all`. The default is `-O2` with `--strip-debug`. Both modes
record the flags in the compiler receipt. Stripping removes internal symbol
names. With `--debug-map`, public export indices refer to the final Wasm.

Add `--debug-map` to the build command to write `debug-map.json` in the output
directory. For each public export, it records the name's zero-based, half-open
UTF-8 byte range in the captured Ouro source. It also records the one-based line
and UTF-8 byte column, the checked entry and C bridge names, and the Wasm export
name and function index. The map includes the source and module SHA-256 values.
A build with this option requires a unique public declaration and Wasm function
index for each mapped export. The owned-bytes profile maps the requested Ouro
name to `invoke_bytes`. Keep the map in the local build directory when packaging
an extension.

### Use an Ouro function in your extension

Copy `module.wasm`, `abi.json`, and `abi.mjs` from the build directory next to your popup's
JavaScript module. Keep your extension's own HTML and manifest. Its extension
page CSP needs `'wasm-unsafe-eval'` in `script-src` to compile local Wasm.
For example, the popup can call the checked `invert` export from the build above.

```js
import { compileBrowserModule, instantiateBrowserExports } from "./abi.mjs";

async function localAsset(name) {
  const response = await fetch(new URL(name, import.meta.url));
  if (!response.ok) throw new Error(`Failed to load ${name}`);
  return response;
}

const [schema, bytes] = await Promise.all([
  localAsset("abi.json").then(response => response.json()),
  localAsset("module.wasm").then(response => response.arrayBuffer()),
]);
const module = await compileBrowserModule(new Uint8Array(bytes));
const library = instantiateBrowserExports(schema, module);
try {
  document.querySelector("output").textContent = String(library.exports.invert(true));
} finally {
  library.close();
}
```

In a popup containing `<output></output>`, the module displays `false`.

### Pass bytes between Ouro and an extension

Use the owned-byte profile for a checked `List Nat -> List Nat` export.
The loader accepts one `Uint8Array` and returns a fresh `Uint8Array`.
Each side of the call has a 16 KiB limit. The result must contain values
from 0 through 255. An invalid element or oversized result fails the call.

```sh
sh scripts/ouro1.sh build tests/browser/checked_wasm_bytes.ouro --target wasm32 \
  --signature bytes --export increment_first --compiler "$OURO1_COMPILER" --llvm-bin "$LLVM_BIN" \
  --emscripten-root "$EMSCRIPTEN_ROOT" --wasm-opt "$WASM_OPT" --out _build/browser-bytes
```

Load the three files from this build with the same popup code above.
Call `library.exports.increment_first(Uint8Array.of(10, 0, 255))` to obtain
`Uint8Array.of(11, 0, 255)`. Later calls and writes to the input do not change
that result. Keep the loader from the same build with the Wasm module.

## Package a browser extension

The `app` packager combines a checked library with your own popup, background
module and local assets. The maximum example compares two unsigned 64-bit
integers in Ouro. Its popup sends the decimal strings to the background and
displays the returned value. [Application source](../samples/examples/browser_maximum/app/popup.mjs) ·
[Ouro export](../samples/examples/browser_maximum/maximum.ouro)

```sh
sample=samples/examples/browser_maximum
sh scripts/ouro1.sh build "$sample/maximum.ouro" --target wasm32 --abi "$sample/exports.json" \
  --compiler "$OURO1_COMPILER" --llvm-bin "$LLVM_BIN" --emscripten-root "$EMSCRIPTEN_ROOT" \
  --wasm-opt "$WASM_OPT" --out _build/browser-maximum
node scripts/browser_extension.mjs app chrome _build/browser-maximum "$sample/app" _build/maximum-chrome
node scripts/browser_extension.mjs app firefox _build/browser-maximum "$sample/app" _build/maximum-firefox
```

Each package needs a new output directory outside the library and application
directories. Its parent must already exist. The application directory contains
`popup.html`, `popup.mjs`, `background.mjs` and `app.json`. Set the extension
name and version in `app.json` and list any extra local assets there. For
example, `{"name":"Unsigned integer maximum","version":"1.0.0","assets":["popup.css"]}`
includes the popup stylesheet.

The packager verifies the compiler receipt, the ABI and the exact loader,
generates the Manifest V3 background entry for the selected browser, and records
the package hashes in `build.json`. This profile requests zero browser or host
permissions. The package's `manifest.json` is the browser manifest. Keep the
separate compiler receipt in `_build/browser-maximum` for
[browser checks](ci.md#checked-browser-wasm-build)
and the inventory command below.

Select `"adapters": ["dom"]` in `app.json` to use `bindTextForm` from
`./webextension/dom.mjs`. Pass a form, its named text inputs, its submit
button and its output element. The handler receives a frozen snapshot of the
input strings and returns a string or a promise of one. While it runs, the
button is disabled. The adapter writes the result or the supplied error text
as literal text. Call the returned function to remove the binding.
[Form example](../samples/examples/browser_maximum/app/popup.mjs)

To use the public WebCrypto provider or ordinary IndexedDB, select the
corresponding adapters in `app.json`. The packager includes the scheduler
automatically for either provider, or you can select `tasks` on its own.

```json
{
  "name": "Public digest",
  "version": "1.0",
  "adapters": ["crypto-provider", "storage"]
}
```

Import the selected modules from `./webextension/crypto-provider.mjs`,
`./webextension/storage.mjs` and `./webextension/tasks.mjs`. Create a
scheduler with `createTaskScheduler()`. Pass `scheduler.grant("Crypto")`
to `createPublicCryptoProvider` in its `authority` field. For
`createBrowserStorage`, pass `scheduler.grant("Storage")` and a database name.
`digestPublic`, `read` and `compareAndSwap` return task descriptions. Use
`start`, `join` and `closeTask` on the same scheduler. A completed
compare-and-swap can report a revision conflict. [Digest and storage example](../tests/browser/extension_host_conformance.mjs)

Register the message listener at background startup. Bind the allowed page and
the export name in the background module. The binding reuses its verified ABI
and compiled module until the background context closes. Each call checks its
inputs, creates a fresh Wasm instance and closes it after execution.
[Background module](../samples/examples/browser_maximum/app/background.mjs)

`requestExtensionCall(runtime, id, name, args)` sends a correlated request
from that page. Use a unique lowercase alphanumeric ID of up to 32 characters.
Pass 64-bit integers as canonical decimal strings and bytes as dense arrays
of octets. Calls accept up to 32 arguments and 16 KiB of octets in total.
A second request while the first is running receives `busy`. A lost message
channel rejects the pending request. The client can display the result with
`textContent`. The two contexts exchange independent public values.

To inventory an unsigned application package, run the SBOM command with
the original compiler receipt. Write its output outside the package.

```sh
node scripts/browser_extension.mjs sbom _build/maximum-chrome _build/browser-maximum/manifest.json \
  > _build/maximum-chrome.cdx.json
```

The command compares the actual files with the package receipt and the
library artifacts with the compiler receipt. It writes a CycloneDX 1.6
document to stdout on success. The document includes each shipped file's
SHA-256, the recorded build tools and available information on locked
dependencies. [Build and license inventory](build.md#browser-build-inventory)

## Browser extension probe

The experimental probe packages a trusted scalar or owned-byte WASM library and its ABI v1
schema as an unpacked Manifest V3 extension. It uses a service worker in Chrome
and an event page in Firefox. The package uses local assets and requests no
extension or host permissions.

Supply a probe JSON file with `export`, `arguments` and `result` fields.
Encode `u64` and `i64` as decimal strings, owned bytes as arrays of octets,
and `null` for a void result. Owned-byte packages require the compiler receipt.
The checked Bool fixture uses public values.

```json
{"export":"invert","arguments":[true],"result":false}
```

Package the output from the [browser library build](#browser-library-build)
with Node.js. The parent of each output directory must exist.

```sh
node scripts/browser_extension.mjs chrome _build/browser-bool/module.wasm _build/browser-bool/abi.json \
  tests/browser/checked_wasm_bool_probe.json _build/browser-chrome --compiler-receipt _build/browser-bool/manifest.json
node scripts/browser_extension.mjs firefox _build/browser-bool/module.wasm _build/browser-bool/abi.json \
  tests/browser/checked_wasm_bool_probe.json _build/browser-firefox --compiler-receipt _build/browser-bool/manifest.json
node --test tests/browser/webextension.test.mjs
```

The packager checks the WASM import and export surface and rejects a start
section. It copies the module and schema byte for byte and records SHA-256
digests of the bundled files in `build.json`. When packaging a checked Ouro
build, add `--compiler-receipt BUILD_DIR/manifest.json` to verify the module,
schema and recorded loader digests against the compiler's receipt. Keep it with the test
results.

Use **Load unpacked** in `chrome://extensions` for Chrome. In Firefox, use
**Load Temporary Add-on** in `about:debugging#/runtime/this-firefox` and select
the Firefox package's `manifest.json`. Open the toolbar popup. A test driver
can also open `webextension/probe.html` as a top-level extension page. The page
displays `PASS` when the export matches its expected result and the background
rejects a message with an unsupported version. A failed stage displays a
fixed error code. Record the full browser version, compiler build information
and `build.json` with actual browser results.

With Python Playwright and its Chromium build already available, run the
same popup and a service worker restart in a temporary browser profile.

```sh
python3 -B tests/browser/run_chromium_extension.py _build/browser-chrome _build/browser-bool/manifest.json
```

Use `--executable` to select an installed Chromium binary.

## Standalone native tools

From the repository root on Windows x86-64, start with an accepted native
compiler at `_build/seed/ouro-native-build.exe`. Build the provisioning
driver once. It uses that same compiler to produce the tools in a fresh
directory. The parent of the output must already exist.

```powershell
.\_build\seed\ouro-native-build.exe tools/native_tools.ouro _build/seed/ouro-tools.exe
.\_build\seed\ouro-tools.exe --source . --out _build/native
```

The [catalog](../tools/native_tools_model.ouro) fixes the entry and output
name of each tool. The driver snapshots each ordered import closure with
`Ouro.seal`, invokes the compiler beside its loaded image and rechecks the
original and copied sources, producer, raw streams and output PE. The
`_work` subdirectory keeps the snapshot, source order, NUL-separated
arguments and logs for each build. A failure returns nonzero and leaves the
directory for diagnosis. A complete run also copies and checks the compiler
and prints `NATIVE_TOOLS_OK`. Keep the original seed evidence separately.

To build a single tool in another fresh directory, use
`coil toolchain tools --source . --out _build/one --only fmt`.
A single-tool build omits the compiler and other siblings. The same
`--source`, `--out` and optional `--only` arguments work with `ouro-tools.exe`
in that order. The tool name must match the catalog exactly.

For a checkout with the native test clients, append `--with-tests`
instead of `--only NAME`. The clients use the same snapshot and image
checks as the tools. Keep these extra executables outside the release
directory. To build just one client, use its catalog name, for example
`--only suite-doc`. Place it beside its verified tools before running it.

```powershell
coil toolchain tools --source . --out _build/checked --with-tests
.\_build\checked\ouro-suite-doc.exe --out _build/doc-checks
.\_build\checked\ouro-suite-pkg.exe --out _build/package-checks
.\_build\checked\ouro-suite-user.exe --out _build/user-checks
.\_build\checked\ouro-suite-runtime-io.exe --out-partitioned _build/runtime-checks
```

Run `coil toolchain api --check` from the repository root to verify
the public baseline and its fragments. The check compares the exported
signatures and record projections in `std` and reports changed, added or
removed entries. It leaves the baseline and maintainer metadata unchanged.
Add `--report _build/api_baseline/api-baseline.json` for the
`ouro.api-baseline.v1` report. The output must be a relative JSON path
below `_build/` in a trusted checkout. The command stages and verifies the
report beside the destination, then renames it and rechecks the bytes.
It also records drift before returning status 1. The `api-native` profile
writes this file as `cases/api-baseline.json` under its output directory.
Use a new directory below `_build/` for this profile.

Use `coil doc --check --files-from LIST` to compare API pages with a list
of source files. The documentation tool also accepts explicit file names.
Use `coil lint --deny --family language --family style -- PATH` for language
and style checks. With no family filter, lint includes semantic analysis.
The native launcher rejects `OURO_LINT_STYLE_EXE`, `OURO_LINT_SEMANTIC_EXE`,
`OURO_CI_LINT_STAGE` and `OURO_CI_LINT_SUBSHARD` to keep companion selection
and the requested scope under the toolchain's control. Keep the lint, style,
Clippy grade and Clippy structural images together. The native style
worker loads the diagnostic registry once per group of up to 16 files.
A malformed file produces an error and later paths are still checked.
The launcher preserves input order and repeated diagnostics.

### Checking your own project

Put `--project DIR` first after `lint` or `analyze`. The directory can be a
standalone source tree without an Ouro checkout, a seal or a policy directory.
The installed tools resolve `DIR` from the caller's working directory. With
no paths they scan that tree. Scope paths are relative to `DIR`. Absolute
paths must also be inside it. Quote paths that contain spaces.

```sh
coil lint --project .
coil lint --project ../app --profile strict --family semantic -- src
coil analyze --project ../app --strict --enable-cfg --scope src
coil analyze --project . --include-fixtures --scope tests
```

Lint runs the language, style and semantic checks by default. Discovery
skips generated folders and test fixtures. Pass a test file or directory
explicitly to lint it. For analysis, use `--include-fixtures` to include
fixtures. Use `--api-baseline PATH` for a project API snapshot. An explicit
snapshot must exist inside the project. Without that option the analyzer
looks for the project's own `quality/api_surface.tsv`. Bounded native analysis
needs write access to `DIR/_build/analyze-bounded`.

Keep the provisioned `quality/diagnostics.json` and
`quality/clippy_grade_rules.json` beside the native tools in their
`quality` directory. The hosted `ouro` commands accept the same project
option and read lint rules from the installation. Hosted analysis uses
the Python supervisor. Omitting `--project` keeps the repository defaults.

### Checking changed repository files

From the checkout root, use `coil lint --changed --list -- PATH ...` to
select production sources from a list of changed Git paths. Supply repository
paths with forward slashes. The command sorts and deduplicates the live files,
omits deleted files and fixtures, skips `samples/pkg/` and includes the explicit
`samples/bench/core_suite.ouro` exception. Give it a stable checkout. It
rejects malformed paths and unsafe entries in selected paths. The listing
can be empty. Use `coil lint --changed -- PATH ...` to run all three families
on that selection. Execution rejects an empty selection with status 2.

Use `coil fix --check PATH` to detect pending edits or `coil fix --write PATH`
to apply them. Keep `ouro-fix-check.exe` beside `ouro-fix.exe`.

Invoke the formatter through `coil fmt` or `ouro-fmt.exe`. Formatter writes that
change source require the `ouro-fix-check.exe` compiler worker beside the
formatter. A missing worker prevents the write. The worker checks the complete
import closure, and accepted original units require an accepted candidate before
publication. Editor snippets rejected by the compiler retain the formatter's
existing token and fixpoint checks.

Use `coil lsp`, `coil pkg`, `coil test` or the standalone executables. On the
native path, the language server locates `ouro-native-build.exe` and `ouro-fmt.exe`
beside its loaded Windows image. The package verifier and test runner locate
`coil.exe` there. The subprocesses inherit the working directory and receive
literal arguments. A missing sibling, timeout, resource failure, or malformed
process result fails the operation.

Each child tree uses one CPU, 3072 MiB and 16 MiB per captured stream. The
provisional deadlines are 30 seconds for LSP checks, 10 seconds for formatting,
120 seconds per package source, 1800 seconds for a test check/build, 300 seconds
per test executable and 4000 seconds for the recursive runner probe.
Check the recorded child results against each limit. The elapsed time in
the parent gate report covers the whole suite.
The native test policy laws check the exact deadlines and all resource fields.
Large deadlines use small Nat factors so C-host builds avoid deeply nested
constant constructors without changing those limits.

The [Windows launcher](../tools/coil.ouro) accepts the following commands.

| Task | Commands after `coil` |
| --- | --- |
| Inspect the environment and sources | `doctor`, `config show`, `collect` |
| Check and execute programs | `check`, `build`, `run`, `eval`, `test` |
| Work on a project | `pkg`, `doc`, `fmt`, `fix`, `lsp` |
| Analyze sources | `analyze`, `lint`, `shed` |
| Build and verify the toolchain | `toolchain sources`, `toolchain rebuild`, `toolchain tools`, `toolchain check`, `toolchain api` |
| Check and package a release | `toolchain release-check`, `toolchain release`, `toolchain admission`, `toolchain archive` |

The [native source tree](build.md#native-source-tree) includes lint rules
and the standard library API baseline. Give analysis commands explicit
paths in this tree. Their repository defaults include `samples/`, which
is outside the export.

```powershell
coil lint --deny -- std/args.ouro
coil analyze --strict --scope=std/args.ouro
coil shed --scope std/args.ouro
```

The [toolchain commands](../tools/native_toolchain_route.ouro) select fixed
siblings of the launcher. Keep the executables from the same verified build
together. To run the retained shell suites against these Windows programs,
pass `--native-tools DIR` as shown in the
[native acceptance suites](ci.md#native-tool-acceptance). The shell prepares
fixtures and checks results. The PE programs exercise the bounded native
process API.

### Native repository checks

From the checkout root, use `coil toolchain check --profile pr-native`
to run the project, documentation, workflow and compiler boundary checks.
The runner uses `ouro-repo-gate.exe` beside its own image. It rejects
stale, malformed, incomplete and failing reports. The separate
`pr-native-full` profile runs the combined repository check. These
profiles cover only part of the full pull request workflow.

In a Git checkout, set `OURO_REPO_GIT` to an absolute path to a trusted
`git.exe` before starting the repository checks. The native worker uses
that executable for the tracked and untracked file lists and the Markdown
baseline. It refuses a relative path, a missing file or a directory.
Hosted runs retain their usual `git` command when this variable is unset.
The `host-bound` inventory requires Git.

```powershell
$env:OURO_REPO_GIT = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
coil toolchain check --profile pr-native --root . --out _build/repo
coil toolchain check --profile host-bound --root . --out _build/inventory
coil toolchain check --profile samples --list --shard=2/2
coil toolchain check --profile compiler-checking --shard=16/16 --out _build/shard
```

Run `coil config show --native` from the project root to inspect the nine
native build and cache settings as JSON. For example,
`coil config show --native --profile release --jobs 2` shows the selected
values and their sources. This view ignores the host compiler environment
and rejects `--cc`, `--ccache`, `--opt-level` and `--c-build-dir`.
The original `coil config show` report retains all thirteen settings for
build configuration inspection. The native launcher reads a regular
`Ouro.seal` up to 1 MiB, or the file named by `--config FILE`. A missing
file leaves the defaults in place. It accepts the build and cache options
in the configuration guide. It does not emit shell commands. Reporting a
C compiler or cache setting neither runs a compiler nor changes how the
native backend emits programs.

Use `coil shed` from the repository root for semantic lint and report
generation. The launcher resolves `ouro-shed.exe` and its analyzers beside
the running image. For example, to list the inputs and scan one file, run

```powershell
coil shed --validate-rules
coil shed --print-files --scope std/args.ouro
coil shed --scope std/args.ouro --report _build/shed.json --sarif _build/shed.sarif
```

The report and SARIF paths must differ. The coordinator partitions the
selected files according to `OURO_CLIPPY_JOBS` (one to four) and scheduler
limits. It runs each partition in turn, checks the worker's file inventory,
findings and exit status, then writes both reports in stable order.
If a worker times out or exceeds its memory budget, the coordinator
forwards its captured output and diagnostics before reporting failure.
A failed inventory query keeps its incomplete JSON private and forwards
the diagnostics.

The [Shed CLI test](../tests/native_shed_cli_tests.ouro) runs the same four
sources with one, two and four partitions. It checks that an out-of-scope
file prevents publication, a redundant binding produces the expected
diagnostic, and the complete JSON and SARIF reports stay byte-identical.
It also runs semantic lint on two clean sources.

Run `ouro-suite-clippy-grade.exe --self-test` to check the grade report
decoder. For a live scan, use `--out _build/NEW_DIR --manifest-sha256 SHA256`
from the repository root with an empty `PATH` and the verified tool set.
Supply the lowercase SHA-256 of [the fixture manifest](../quality/fixtures/clippy_grade/manifest.json)
from the checked revision. The suite creates a private directory, copies
the standard library and runtime and writes the fixtures with Windows line
endings. Keep the checkout and working directory stable until it finishes.
Each scan retains its JSON, SARIF, stdout and stderr alongside the fixtures.
Run the same client with `--policy --out _build/NEW_DIR --structural-sha256 SHA256`
and the digest of [the structural fixtures](../quality/fixtures/clippy_grade/structural.json)
to exercise frontend and source policy. Use a new directory for each run.

Run `ouro-suite-clippy-precision.exe --out _build/NEW_DIR` with
`ouro-clippy-structural.exe` beside it for all 281 cases. To isolate one
group, put `--precision-only` or `--runtime-imports-only` before `--out`.
The [argument and registry checks](../.github/scripts/native-clippy-closed.ps1)
run `ouro-suite-clippy-closed.exe` twice, first with `--arguments` and then
with `--registry`. The latter uses a private `OURO_ROOT` to keep malformed
registries outside the checkout's rule directory. Both invocations require
the same output path and the SHA-256 digests of the fixture manifest and
[rule registry](../quality/clippy_grade_rules.json). Each client also accepts
`--self-test` to check its fixture model without launching a worker.

Use `ouro-suite-clippy-summary.exe --self-test` to check the phase order
and report decoder. The [Windows runner](../.github/scripts/native-clippy-summary.ps1)
binds each group to its checkout, receipt and fixture manifest, then
collects the four sealed journals in a fresh workspace. Find the combined
report and per-phase timings in `_build/quality/clippy-grade-suite`.

Run `ouro-suite-anvil-kernel.exe --self-test` to check the Anvil kernel
protocol and its failure cases. For a live run, place the verified
`ouro-compiler-smith.exe` beside the client, clear `PATH` and start the
client from the repository root with `--profile pr`, `--profile kernel`
or `--profile nightly`. Keep both images and the checkout stable.
The client writes one JSON line per seed with the command, limits,
captured streams and verdict. The last line summarizes kernel coverage.
A finding or an incomplete run fails the command.

For the retained Anvil corpus, place `ouro-suite-retained.exe` beside
the client and run `ouro-suite-anvil-kernel.exe --corpus` with the same
empty `PATH`. This checks the 55 retained laws and reports their coverage.
The saved recipe directory `quality/smith/corpus/native` must be absent
or empty. Use the hosted Anvil runner for saved recipe replay.

Run `ouro-suite-analyze-production.exe --self-test` to check the report
decoder and rejection policy. For a live sweep, use the repository root,
an empty `PATH` and the verified client and `ouro-analyze-drive.exe` in
`_build/bin`. Pass `--out _build/NEW_DIR --policy-sha256 SHA256` with
the lowercase digest of the [production policy](../quality/analyze_production.json).
Keep the checkout, policy and programs stable throughout the run.
The client records the ordered input paths, worker output and error streams,
and `report.json`. Strict findings fail the run. Both sweeps check rejection
paths and reasons. The all-family sweep reuses the strict output only for
identical selections after the client rechecks the input files.
Use `--strict-only` for a single sweep during development.

The sample and compiler suites use the repository root as the working
directory and require a fresh `cases` subdirectory under the chosen output.
For samples, the runner first compares the default listing and both
shards with the expected partition. It requires the worker to reject
six invalid selectors with the exact usage diagnostic and exit code 2.
The runner compares the selected list and all result rows with the built-in
inventory, checks the child exit and error stream and compares the runner,
launcher and compiler images before and after execution.

Use `coil toolchain check` to verify downloaded [CI inputs and results](ci.md#reproduce-a-pr-plan)
offline. These checks use the `ouro-ci-check.exe` beside the launcher.
Supply repository-relative paths with forward slashes. The plan, Paths
output and job results JSON each have a 4 MiB limit. For a PR, `TESTED_SHA`
identifies the tested merge commit. Keep the checkout and all inputs
immutable while verifying.

| Arguments after `coil toolchain check` | Checks |
| --- | --- |
| `--verify-plan-coverage PLAN OUTPUTS TESTED_SHA` | Job assignments, selected gates and ordered fixtures against the original Paths output. |
| `--verify-workflow-results PLAN NEEDS_JSON TESTED_SHA` | The full set of GitHub job results and exported values supplied to Kernel. |
| `--verify-report-coverage PLAN NEEDS_JSON REPORTS TESTED_SHA RUN_ID ATTEMPT` | The same job results and the latest report for every selected worker, including earlier attempts retained by a partial rerun. |

Success prints the verified counts and exits with 0. Unreadable inputs
or inconsistent evidence produce a diagnostic on stderr and exit with 1.
Invalid arguments exit with 2. Get the inputs from the same trusted run.
The commands cannot authenticate GitHub or prove how the plan was made.

Use `--run-plan-group` to take a complete shard from a
[CI plan](ci.md#reproduce-a-pr-plan). Run from the checkout that supplied the
plan and the original Paths output. Provide the tested commit's full
lowercase SHA. Use repository-relative input paths with forward slashes.
Each input file can contain up to 4 MiB. This example uses the full plan
with its matching Paths file and an existing `_build/compiler` directory.

```powershell
$tested = git rev-parse HEAD
$group = "compiler-16", "_build/ci/broad-plan.json", "_build/ci/paths.txt", $tested
coil toolchain check --run-plan-group @group --list
coil toolchain check --run-plan-group @group --out _build/compiler/16
```

The [selector](../tools/ci_gate/native_check_group.ouro) accepts
`compiler-1` through `compiler-16`, `samples-1` and `samples-2`, and
`lint-production-1` through `lint-production-4` when the plan selects
that group. Use the current planner to export all selection
flags. The command checks those flags
against the original Paths output and the selected jobs. It verifies
the plan digest, matrix, compiler input key, prepared tool assignments
and fixture order. The selected
group must use the built-in command. Extra gate and shard options are
rejected. Listing compiler and sample groups runs the sibling test tool
without writing a report.

For production lint, `--list` prints the blocking suite command with an
example output path. It creates no package snapshot and runs no workers.
Use `--out` to install the sample packages, collect the full inventory
and run the selected quarter through `coil lint --deny`. The runner checks
the suite's result, installer logs and the selected paths in
`cases/selection.txt` against `cases/inventory.txt`. It derives every
child selection from that quarter and verifies each path list, exit
status and pair of output streams. Missing and extra files fail the check.

For execution, choose a fresh directory under `_build` with existing
parents. The runner saves `plan.json`, `paths.txt` and `selection.txt`
before launching the suite. The four lines of `selection.txt` give the
tested SHA, logical job, profile and shard. These files record the
request even if execution fails. Check the suite result and use the
same trusted inputs for all groups. This local command does not
authenticate the checkout or publish a GitHub result.

For a split run, give each shard a separate numbered subdirectory of a
trusted output root. Use the same checkout, runner and path spelling for
all shards. The read-only verifier requires both shards of `samples`,
all four shards of `samples-parallel` or all 16 compiler shards. It
checks the tool hashes against each receipt directory
and compares each command, log and result with the full selection. It
prints the verified rows in inventory order. The reports alone cannot
authenticate the checkout or establish when a suite ran.

```powershell
coil toolchain check --profile samples --shard=1/2 --out _build/samples/1
coil toolchain check --profile samples --shard=2/2 --out _build/samples/2
coil toolchain check --profile samples --out _build/samples --verify-shards
```

For a four-way run, start one process for each selector from `1/4` through
`4/4` with `--profile samples-parallel` and a separate numbered output
directory. After all four succeed, use `--profile samples-parallel` with
`--verify-shards` on their parent. Receipts for the two layouts cannot be
mixed.

Three Windows examples launch standalone POSIX commands. With the test
clients installed in `_build/bin`, run
[`./.github/scripts/native-sample-commands.ps1`](../.github/scripts/native-sample-commands.ps1)
once from PowerShell in a fresh checkout. It copies `echo` and `sh` from
Git for Windows or MSYS2 into `sample-commands/usr/bin` beside `ouro-test.exe`.
The script creates a private MSYS2 tree with a `tmp` directory and checks
that the shell can read the relative fixture with an empty PATH. Only the
three example executables use this working directory. The explicit
Windows application names have no extension. The compiler and checks
still run from the checkout root.

Run `source-native` from the [exported tree](build.md#native-source-tree)
using the installed tools. For the other profiles, build the test clients
with `--with-tests` and run from the checkout root. Give each run its own output directory.
Use `--list` to print the fixed command and `--echo-output` to see the
client streams. Only the sample and compiler suites accept `--shard`.

| Profile | Required checks |
| --- | --- |
| `tools-native` | Public commands, expected rejections and a compiled program |
| `doc-native`, `api-native` | Generated API pages and exported signatures, respectively |
| `fmt-native`, `replace-native` | Formatting and file replacement, including recovery |
| `fix-native` | Checked edits, rejection cases, repeated edits and quality checks |
| `pkg-native`, `lsp-native` | Offline packages and editor protocol sessions |
| `runtime-io-native` | Check 4,840 byte-search pairs and run all four runtime IO programs with 159 interoperability checks split across 54 processes |
| `user-native`, `imports-native` | User tests and positive and negative import examples |
| `analyze-contracts-native` | All 63 analyzer contracts with exact exit codes and a case report |
| `analyze-inputs-native` | Seven file read checks, 50 analyzer input and command-line checks and 18 style review checks |
| `retained-native` | 55 retained compiler laws and the process wall-time budget |
| `repo-controls-native` | Seven repository fixture checks and seven manifest runner checks |
| `ergonomics-native` | 482 Anvil language and record cases in 35 selections and 44 child processes |
| `check-manifest-native` | 60 negative Anvil checker examples, with diagnostic codes and metadata |
| `platform-native` | Windows rename and invalid path conversion |
| `shed-laws-native` | Semantic report coverage, diagnostics and SARIF interchange |
| `structural-report-native` | Structural report acceptance and mutation tests |
| `eval-native` | Expression checking, imported declarations and result printing |
| `quickstart-native` | Two checks, evaluation of `add four two` and the demo tests |
| `release-platform-native` | Platform observation decisions, archive membership and smoke results |
| `assemble-native` | Local assembly arguments, input separation and metadata binding |
| `admission-native` | Full and snapshot candidate decisions, workflow identity and Kernel attempt |
| `source-native` | Native source inventory, import closure, compiler and replay checks on the [exported tree](build.md#native-source-tree) |
| `release-check-laws-native` | Source manifests, Git status, generated files and release reports |
| `pack-native` | Build and verify control ZIP and TAR packages, including raw Zstandard frames |
| `zstd-native` | Zstandard frame boundaries, compressed blocks, tables and sequences |
| `package-cli-native` | Archive CLI argument parsing and output markers |
| `package-laws-native` | Release archive contents, platform wrappers and report digests |
| `lint-native`, `syntax-native` | Lint diagnostics, semantic sessions, syntax, file selection and edits |
| `generated-hashes-native` | Check both stage0 files and write `cases/generated-artifact-drift.json` |
| `hygiene-sources-native`, `generated-native` | Compiler wiring, then generated file hashes, shape and versions |
| `quality-laws-native`, `strict-native` | Input, diagnostic and semantic laws, then the release firewall |

The runner resolves programs beside its own executable. It checks each
required image and compares SHA-256 digests before and after the command.
The output directory holds `images.sha256`, the command log, the result
and `ci-summary.json`. The client must exit successfully with empty stderr
and the complete expected stdout. The LSP client requires `OURO_ROOT` to
resolve to the new `cases/workspace` inside the chosen output directory.

```powershell
coil toolchain check --profile imports-native --out _build/import-check --echo-output
coil toolchain check --profile check-manifest-native --out _build/checker-regressions --echo-output
$env:OURO_ROOT = Join-Path $PWD "_build/editor-check/cases/workspace"
try {
  coil toolchain check --profile lsp-native --out _build/editor-check
} finally {
  Remove-Item Env:OURO_ROOT
}
```

These profiles keep the legacy packer self-test, structural analysis and
host-specific integration checks separate. Run the required CI jobs as well.

To select or run one production lint shard, use the Windows
[lint suite](../tests/native_lint_suite.ouro) from the checkout root.
Keep the checkout and output parent immutable to other writers. The
suite needs the package installer beside it. Execution also needs
`coil.exe`, the lint driver and its style and semantic companions.

```powershell
_build/bin/ouro-suite-lint.exe --production 1/4 --out _build/inspect-lint --list
_build/bin/ouro-suite-lint.exe --production 1/4 --out _build/check-lint
```

Choose `1/4` through `4/4` and a fresh output directory for each call.
Both commands install the sample package in a private copy and write
`inventory.txt` and `selection.txt`. The first prints the selected paths.
The second runs `coil lint --deny --shard 1/4` on the original roots and
the prepared package, splitting the quarter with `--subshard` across
up to 128 consecutive invocations. It checks the inventory again after
the last invocation. Each child records its paths in `production-lint-I.txt`
and its result in the corresponding `.status`, `.out` and `.err` files.
Only a successful execution prints `NATIVE_LINT_PRODUCTION_OK 1/4`.

To run a smaller part within the same process limits, use
`_build/bin/ouro-suite-lint.exe --production-slice 1/128 --out _build/lint-part`.
This form always runs lint and accepts indices from `1/128` to `128/128`.
For quarter `q`, run the indices `q`, `q + 4`, …, `q + 124` with separate
output directories. The runner invokes all three families for each part of
a slice with `--subshard`, recording the selected paths, exit status, stdout
and stderr for each invocation. The [Windows jobs](ci.md#native-tool-acceptance)
check both levels against the complete ordered inventory.

### Native release checks

The P9 commands select native sources by default. To run the P8
checkout checks, change `release check` to `release check-hosted` and
`release-check` to `release-check --hosted`, including during replay.

Use `coil toolchain release check --root DIR` to verify an exported
[native source tree](build.md#native-source-tree) without Git. The checker
requires an exact inventory and a single verified seed. It refuses extra
files outside the ordinary `_build` output directory, indirect paths and
digest changes. It scans the inputs twice.

In a full checkout, use `--git` with an absolute Git executable. It selects
native sources from tracked files and untracked files that Git does not
ignore. Keep the approved `seed/ouro-native-build.exe` beside them.
The separate `check-hosted` command checks the generated C
files and the project, compiler and editor versions. Adding `--git` to
that command also checks the historical package documents and index.

```powershell
$git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
coil toolchain release check --root . --git $git
coil toolchain release check-hosted --root . --git $git
```

Run the [stage0 drift check](../tools/native_generated_run.ouro) from an
immutable checkout root. The command also accepts `--report _build/FILE.json`.

```powershell
coil toolchain release generated --mode hashes
coil toolchain check --profile generated-hashes-native --out _build/hash-check
```

The first command writes the [default drift report](build.md#check-for-generated-artifact-drift).
The second places the report under its output directory. Both read the
manifest and the two stage0 files twice. Each observation binds the digest,
length and generated C markers to the same locked file. The report lists
the observed and expected hashes and any drift. Only the exact ordered
manifest is accepted. Extra paths never become input files. Drift exits
with status 1 and an invalid command exits with status 2.

`coil toolchain release --snapshot-due` prints `true` every third UTC day
starting with 1970-01-01 and `false` on other days. Supply
`--date YYYY-MM-DD` after the switch to check a specific date. An invalid
date exits with status 1. This query does not publish a release.

Run the [native structural scan](../tools/structural/scan.ouro) at the root
of an immutable Windows checkout. Supply Git by absolute path. The scan
reads every Git input, including untracked files outside ignore rules,
and checks the original files again before publication. It accepts a
JSON destination under `_build/`. A failed scan or a blocking finding
returns 1. Invalid arguments return 2. A passing scan also verifies its
report. Use the second command to recheck a completed report separately.

```powershell
$git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
coil toolchain check --structural --report _build/quality/structural-quality.json --git $git
coil toolchain check --verify-structural --report _build/quality/structural-quality.json --git $git
```

The [verifier](../tools/structural/report_check.ouro) binds the report to
the sorted tracked and untracked inventory, checks every source row and
recounts findings. Each excluded source must match the
[fixture selectors](../tools/structural/boundaries.ouro) or a pinned
generated input. Only the lexical corpus can declare an expected lexer
error. The verifier checks the generated files against the stage0 hashes
and rereads the manifests before accepting a complete, passing report.
It checks each [lexical corpus source](../tools/structural/corpus.ouro)
twice, including the declaration count or expected lexical error, and
requires identical source bytes. It also recomputes Python findings for
literal boolean conditions and three exception fallback rules from
[all production Python sources](../tools/structural/python_control_replay.ouro).
A missing, extra or changed finding fails verification. All checked
Python sources must match on reread. Each file has a 1 MiB cap. The inventory
digest covers path names. Keep `_build` writable and its parent stable.
The verifier hashes a private temporary inventory file with Windows CNG,
compares the locked bytes with the names from Git and removes the file.
The caller must ensure that the files and report
belong to the same revision. Full repository analysis runs separately.

To prepare a source-only report, place the [verified compiler](build.md#native-source-tree)
at `seed/ouro-native-build.exe` in the checkout. Run the following command
at the checkout root with an absolute path to Git and a new directory below
`_build`.

```powershell
$git = (Get-Command git.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
coil toolchain release-check --git $git --out _build/source-check
```

The [release check](../tools/native_release_check.ouro) records the source
list, revision, working tree status, version, native seed and manifest
hashes. It writes the `ouro.native-release-source.v1` manifest, report
and `SHA256SUMS`, then rechecks the files. Add `--expect-tag TAG` to require
a matching tag and a clean checkout. This command neither creates a tag
nor publishes anything.

Use `--verify-source REVISION` to check a saved preflight against a clean
checkout of the expected revision. Supply the complete lowercase Git ID
independently of the manifest. The verifier obtains the ordered file list
from Git, reruns the version and native input checks and reconstructs
the manifest and report. It checks all three files byte for byte, including
`SHA256SUMS`, without writing to the output directory. The manifest
records source names. Git supplies the revision and clean working tree
check. Keep both the checkout and the report directory immutable.

For the hosted five-platform package, pass `--hosted` immediately after
`release-check` during both creation and replay. This checks stage0 and
uses the existing `ouro.release-package.v1` format. Each verifier rejects
receipts from the other mode. The assembly test client consumes the hosted
format. Use a clean checkout and PowerShell 7.4 or newer for this
independent check on Windows. Capture the streams on the first
run in a fresh directory. Pass the expected commit from the checkout.

```powershell
$revision = & $git rev-parse HEAD
$dir = "_build/preflight"
coil toolchain release-check --hosted --git $git --out $dir 1> "$dir.log" 2> "$dir.err"
if ($LASTEXITCODE -ne 0) { throw "Release check failed" }
coil toolchain release-check --hosted --verify-source $revision --git $git --out $dir
if ($LASTEXITCODE -ne 0) { throw "Release inputs differ from the checkout" }
ouro-suite-assemble.exe --verify-check-laws
if ($LASTEXITCODE -ne 0) { throw "Preflight tests failed" }
ouro-suite-assemble.exe --verify-check $dir --source-sha $revision
```

To replay a captured candidate decision, obtain the source revision and
SHA-256 of the observation from a trusted observer. Pass both independently
of the file in the immutable input directory.

```powershell
coil toolchain admission verify-candidate --source-sha $revision --observation _build/candidate.json --sha256 $digest
```

The [admission checker](../tools/native_release_admission.ouro) reads
`ouro.release-candidate-observation.v1` with `source_sha`, `env` and `full`.
Snapshot decisions also use `workflow_listing` and `jobs_pages`. The
[examples](../.github/scripts/native-admission.ps1) show both forms.
The check retains the existing snapshot owner restriction to
`ouro-language/ouro`. It validates the supplied records offline and cannot certify
their origin or freshness. It neither contacts GitHub nor publishes a release.

For a retained platform observation, supply the platform name, the checked
revision and an independent file digest. For example, on a Windows checkout
run the following command.

```powershell
coil toolchain admission verify-platform --platform windows --source-sha $revision --observation _build/platform.json --sha256 $digest
```

The [platform checker](../tools/native_release_platform.ouro) accepts
`ouro.release-platform-observation.v1` and prints the platform admission
record. The [fixtures](../tests/native_release_platform_fixtures.ouro)
illustrate the runner, checkout, compact compiler receipt, archive
members and seven process results. The observer remains responsible for
measuring these inputs, checking backend exports, decoding the archives
and running the relocated commands. The checker cannot establish where
a record came from or run the probes on other hosts.

To [assemble](../tools/native_release_assemble.ouro) a local candidate, keep
all inputs in separate immutable paths below `_build/`. Supply the digest
of the source check’s `SHA256SUMS` separately. Each of the five
`toolchain-PLATFORM` directories contains two archives and its
`platform-admission.json`.

```powershell
coil toolchain admission assemble --source-sha $revision --observation _build/candidate.json --sha256 $digest --metadata _build/source-check --metadata-sha256 $sumsDigest --packages _build/platforms --out _build/new-bundle
```

The command stages and checks the ten archives, manifest and checksums
before renaming the directory. Use a fresh output directory and keep
its parent stable. A failed operation can leave a staging directory for
inspection. This command makes no upload or tag.

For an unsigned tool directory, place only the compiler and 31 catalog executables
in `BIN`. Keep source, tool and parent directories immutable during checks.
Write the checksum file outside `BIN`. Use a byte-preserving shell such as
PowerShell 7.4 or newer for redirection.

```powershell
coil toolchain release sums --root BIN > SHA256SUMS
coil toolchain release verify --root BIN --manifest SHA256SUMS
```

Verification requires the exact file set, order, lowercase digests,
two spaces before each file name, and LF line endings. Use an independently
authenticated manifest to verify provenance. A locally generated checksum
file establishes consistency only.

For a proposed release, append `--tag vVERSION` to `check` to compare
the tag with the compiled version. For an assembled release directory,
use `coil toolchain release archives --root DIR --sha256 DIGEST` with
the trusted lowercase SHA-256 digest of its `SHA256SUMS`. This checks
the artifact set, archive headers, package and platform metadata and
every checksum twice. It does not extract archives, inspect their
members or attest the build. Follow the [release procedure](releasing.md)
for those checks and publication.

Compare the members of an individual ZIP with an independent, immutable
directory and an ordered file list. Use the package directory name for
`--prefix`. The UTF-8 list contains one member per line, in packing order.
Each line starts with `0644` or `0755`, followed by two spaces, a relative
path with forward slashes and LF. Omit the prefix from these paths.

```powershell
coil toolchain archive verify-zip --root TREE --manifest MEMBERS --prefix NAME --archive FILE.zip
```

The reader verifies the directory and local records, names, modes,
DEFLATE output and CRCs without extracting files. It supports the ZIP
layout produced by the release packer, with at most 8192 files, 128 MiB
per member, 512 MiB total uncompressed and 512 MiB for the archive. Keep
the directory, manifest, archive and their ancestors immutable for the
duration of the check. The manifest determines which local files belong
in the archive.

The same manifest can check a TAR or a gzip-compressed TAR. For Zstandard,
`verify-tar-zst-raw` accepts the release packer's raw-block fallback. It
rejects compressed blocks. The corresponding pair command is `verify-pair`.
Use `verify-tar-zst` or `verify-pair-zst` for the release packer's
compressed Zstandard frames. The [comparator](../tools/native_zstd.ouro)
checks one frame against the independently reconstructed TAR bytes.
It rejects dictionaries, frame checksums, concatenation and trailing bytes.
Use the `.tar.zst` and `.zip` suffixes on the new commands.

Use [`pack-pair`](../tools/native_release_pack_cli.ouro) with a trusted source
tree, manifest and compiler to create a local ZIP and a TAR with raw
Zstandard blocks. Choose a new relative directory below `_build/`. Keep
the inputs and the parent directories immutable. The tool rechecks the
input bytes and digests, verifies the staged pair and renames the directory.
It rejects reuse and can leave a sibling `.staging` directory after a
failure. Treat output as complete only on success.

A pair check compares both release archives to
one trusted source tree and compiler. Its source manifest excludes the
compiler and the platform wrappers. The checker adds these in packaging
order and uses the tool's compiled version for the package prefix.

```powershell
coil toolchain archive verify-tar-gz --root TREE --manifest MEMBERS --prefix NAME --archive FILE.tar.gz
coil toolchain archive verify-tar-zst --root TREE --manifest MEMBERS --prefix NAME --archive FILE.tar.zst
coil toolchain archive pack-pair --root TREE --manifest SOURCES --platform windows --compiler COMPILER --out _build/local-pair
coil toolchain archive verify-pair-zst --root TREE --manifest SOURCES --platform windows --compiler COMPILER --tar-zst BUNDLE.tar.zst --zip BUNDLE.zip
coil toolchain archive verify-pair --root TREE --manifest SOURCES --platform windows --compiler COMPILER --tar-zst BUNDLE.tar.zst --zip BUNDLE.zip
coil toolchain archive verify-report --root DIR --sha256 DIGEST
```

For `verify-report`, supply a trusted SHA-256 digest of `SHA256SUMS`
independently of the directory being checked. The verifier checks the file
inventory, report and digests. These commands do not execute the compiler,
extract the archives or establish the provenance of the trusted inputs.

### Hosted package and test wrappers

The [hosted entry points](../tools/hosted/) keep command wrappers out of
the native tool import graph. The reference builder binds the requested
root, its adapter and their import closures in the same build receipt.
Native workers use sibling executable names with the `.exe` extension.
They reject hosted overrides on direct invocation as well as through
`coil`. A missing companion is an error.

The hosted `ouro1 pkg` wrapper supplies `OURO_PKG_CHECK` when both that
variable and `OURO_TEST_CHECK` are empty or unset. The hosted `ouro1 test`
wrapper sets `OURO_TEST_CHECK` when it is empty or unset and also provides
defaults for `OURO_TEST_BUILD` and `OURO_HOSTED_COMPILER_WRAPPER` in that case.
With `OURO_TEST_CHECK` set, the runner uses the hosted C process interface for
test executables.

## Native source export

`coil toolchain sources --source DIR --out NEW_DIR` copies the declared
Windows toolchain sources and verified seed. It excludes C code, generated
stage0, hosted adapters, build caches and test clients. Use
`coil toolchain sources --inventory --source DIR --out NEW_DIR` to
[regenerate the inventory](build.md#regenerate-the-native-inventory) after
an input change. Both commands require an existing output parent and a
fresh destination. Inventory generation needs no seed executable.

## Native successor rebuild

On Windows x86-64, run the following PowerShell commands from the repository
root with an accepted `ouro-native-build.exe` beside `ouro-toolchain.exe`.
Choose new output directories with existing parents. Keep source inputs and
their parent tree read-only, and prevent other processes from modifying the
command's snapshot, output, or parent paths while it runs.

```powershell
.\_build\native\ouro-toolchain.exe rebuild --selfhost --source . --out _build/native-rebuild --stages 3 --no-cache
.\_build\native\coil.exe toolchain rebuild --selfhost --source . --out _build/native-rebuild-next --stages 3 --no-cache
```

These examples select the full compiler workload with `--selfhost`.
Omit that flag for small fixtures.
Both profiles require `--stages 3 --no-cache`. The command copies the complete ordered
import closure of `tools/native_build.ouro`, including that root and
`Ouro.seal`, into an owned snapshot. It refuses imports outside the declared
source root. Native handle-based resolution checks that each source parent
matches its requested path beneath the resolved root. A directory junction
to a different location inside the tree also fails this check. The bounded
file reader refuses final reparse points. The
inventory retains logical relative paths and their order. The entry must
come last. The inventory rejects paths that differ only in ASCII case
before copying the source files. The parent working
directory does not change. The command is subject to
time-of-check to time-of-use races if another process modifies these paths.

N1 is the fixed loaded-image sibling. N1 builds N2, then N2 builds N3 from the
same copied inputs and fixed native target, entry and fuel. Source, configuration
and producer bytes are checked before and after successful stages. The complete
unsigned N2/N3 images are compared, including padding and bytes after NUL.
The command uses no cache, prefix comparison or seed promotion. A successful
comparison prints only `NATIVE_REBUILD_COMPARE_OK`. Completed child streams, the ordered
inventory and policy are retained under the output directory. Failures leave
that owned directory for inspection and return nonzero.

The accepted snapshot is limited to 256 MiB in total. Discovery separately
limits each source file to 256 MiB. The file limits do not guarantee a
bound on total allocation.
Each complete image is limited to 512 MiB. The default per-stage limits are
900 seconds and 3072 MiB. The explicit `--selfhost` profile and tool
provisioning allow six hours and 12288 MiB per compiler invocation. The
[measured P7 run](https://github.com/ouro-language/ouro/actions/runs/52514173311)
used up to 8324.015 seconds and 6.29 GiB of committed memory per stage.
See [Build](build.md#verify-native-self-hosting-on-windows-x64) for the input
and image digests, exact measurements and recovery procedure.
Both profiles use one CPU, 16 MiB per captured stream and empty stdin.
Malformed native path encoding and raw allocation or cleanup can still exit 73.
The four hosted overrides refused by native `coil test` are also refused here.
The [Windows workflow](ci.md#native-tool-acceptance) checks provisioning.
A separate P7 job runs the runtime cases with N1. Release acceptance still
requires the [native toolchain contract](design.md#native-toolchain-contract)
and isolated-host evidence.

### Development builds on Windows x86-64

For a quick convergence check, use the standalone toolchain with the same
sibling N1 and a new output directory. It takes the full self-host limits
and always builds N2 from a fresh snapshot.

```powershell
.\_build\native\ouro-toolchain.exe rebuild-dev --source . --out _build/dev-rebuild
```

The command writes its result to stdout and `rebuild-dev.result`. If every
byte of N1 and N2 matches, it reports
`NATIVE_REBUILD_DEV_N3_SKIPPED_N1_EQUALS_N2` and leaves N3 absent. Otherwise
it builds N3 and requires full N2/N3 equality before reporting
`NATIVE_REBUILD_DEV_N2_N3_MATCH`. Neither result qualifies as P7 evidence.
Keep using the full three-stage command for acceptance.

For repeated edits, build the experimental compiler from a trusted checkout.
Run the following commands at the repository root with a current compiler
in `_build/native`. These developer tools are outside the exported source
inventory. The builder links the private worker ABI into the host. A direct
build of `tools/native_dev.ouro` would leave unresolved worker imports.

```powershell
$bin = "_build/native"
& "$bin/ouro-native-build.exe" tools/native_dev_builder.ouro "$bin/dev-builder.exe"
if ($LASTEXITCODE) { throw "Builder compilation failed" }
& "$bin/dev-builder.exe" --probe "$bin/thread-probe.exe"
if ($LASTEXITCODE) { throw "Probe compilation failed" }
& "$bin/thread-probe.exe"
if ($LASTEXITCODE) { throw "Thread probe failed" }
& "$bin/dev-builder.exe" "$bin/ouro-native-dev.exe"
if ($LASTEXITCODE) { throw "Development compiler build failed" }
& "$bin/ouro-native-dev.exe" --watch tools/native_build.ouro _build/dev-compiler.exe
```

The probe must print `NATIVE_CODEGEN_THREADS_OK`. The last command builds
immediately. Enter `build` after an edit and `quit` to exit with the last
build status. The session accepts up to 64 builds. Omit `--watch` for one
build. Use a separate output path and keep inputs stable during each build.
Append [native optimization options](#native-optimization-profiles) after
the output path. Each build reads the selected files again. The session
uses in-memory caches. Setting `--incremental false` disables reuse.
The session targets Windows user programs with the default entry and fuel.
It prints the output path on success. On stderr, `DEV_WORKERS` counts
accepted worker results and `DEV_CACHE` reports frontend and function reuse.
A failed request retains the last published cache. Restart after changing
the host itself. The [cache and placement rules](architecture.md#development-code-generation)
apply only inside one process.

## Formatter

Preview formatted text on stdout, check a file without changing it or
write the result in place. Hosted `fmt` and `fix` resolve relative paths
from the caller's directory. Replace the sample path with your file.

```sh
sh scripts/ouro1.sh fmt samples/demo/01_hello.ouro
sh scripts/ouro1.sh fmt --check samples/demo/01_hello.ouro
sh scripts/ouro1.sh fmt --write samples/demo/01_hello.ouro
```

`--check` reports `path: needs formatting` on stderr and exits 1 if any
file differs. A successful write prints `formatted path` for each changed
file. Already formatted files produce no output in either mode.

For both `fmt` and `fix`, a directory argument selects the sorted `.ouro`
files beneath it. Discovery skips `_build`, `_cache`, `_opam`, `_tools`,
`.git`, and `node_modules`. Explicit files remain accepted regardless of
extension or skipped directory names. A directory with no selected sources
exits 1 with `path: no .ouro files` and does not write. Missing paths report
`path: no such file`. The tool processes other valid roots and exits 1.

The formatter normalizes line endings, tabs, trailing whitespace, match-arm
spacing, spaces around `|>`, and the final newline. It is intentionally a
conservative text formatter that preserves comments and hand-aligned
continuation lines.
Unknown options, conflicting write/check modes and mixed file/selftest modes
exit `2` before reading or changing source files.

`ouro-fmt --selftest --fixtures DIR --out DIR` runs the retained golden,
idempotence, multiline, write/refusal and tree-drift checks through Ouro-owned
worker orchestration. Each worker and each tree file runs in a separate process.
`--selftest-plan` keeps the shell orchestration used by `fmt_suite.sh`. That suite
retains its fixture preparation and host checks. It does not by itself exercise
the public `--selftest` orchestration.

For a flat comma call already spread across lines, with each argument and the
closing parenthesis on its own line, the formatter indents arguments two spaces
past the opening line and aligns the closing parenthesis. It preserves comments,
quoted text, line breaks, and the presence or absence of a trailing comma.
Nested groups and declaration parameter lists keep their existing layout.

## Autofixer

Preview the changes first. `--check` reports pending edits and suggestions
without writing. Use `--write` only after reviewing the preview. It replaces
the source in place and leaves suggestions that need review on stderr.
Directory selection follows the [formatter rules](#formatter).

```sh
sh scripts/ouro1.sh fix samples/demo/01_hello.ouro
sh scripts/ouro1.sh fix --check samples/demo/01_hello.ouro
sh scripts/ouro1.sh fix --write samples/demo/01_hello.ouro
```

`fix` applies mechanical lint fixes to a positional token stream until the
rules produce no changes. It preserves comments, string contents and
unaffected formatting. It leaves constructs that do not match a rule's
expected shape unchanged.

| Mode | Output and status |
| --- | --- |
| No mode flag | Print the corrected text on stdout. |
| `--check` | Report `path:line: rule: message` on stderr. Exit 1 for pending edits or suggestions that need review. |
| `--write` | Save automatic edits and print them on stdout. Report review suggestions on stderr. |

When the candidate differs from the input, `path (candidate):line` refers
to the rewritten and formatted text. Unknown options, conflicting modes
and mixed selftest/file modes exit 2 before reading or changing source
files. Use `--` before a filename that starts with a dash.

A prepared `ouro-fix` executable runs its rewrite rules directly, without
a Python wrapper or fallback. The former `scripts/syntax_quality_fix.py`
command is removed. Suites invoke the native binary with `--check`,
`--write`, and file arguments.

Every preview/check and each automatic transformation class requires compiler
verification. [Safe rewrites](quality.md#precision-and-safe-rewrites) own
staging, replacement, recovery, and refusal conditions.

| Rule | Publication applicability |
| --- | --- |
| `dup-import` | automatic only for the identical path and alias, with trivia preserved |
| `do-bind` | automatic syntax canonicalization to `do let! x := action;` |
| `double-semi` | automatic removal of a redundant separator |
| `dead-let`, `identity-let` | review required to preserve binding identity and evaluation |
| `list-literal`, `peano-literal` | review required to confirm constructor and provider identity |
| `unused-binder`, `unreachable-arm` | review required before renaming a binder or removing an arm |
| `import-alias`, `list-type`, `nonrec-fix` | review required for changes to APIs or name resolution |

Review proposals remain visible without changing source. Unknown rules,
conflicting edits, cycles, and reopened formatting fail. The
[Shed boundary](clippy_grade_firewall.md#fix-publication-and-convergence)
records remaining convergence limits.

## Enumeration list preview

The experimental [enumeration tool](../tools/enum_list.ouro) checks a named
list against the constructors of a type in the same file. It runs only on
request. Run it from the root of a stable, trusted checkout. On Windows
x86-64, use a current C host compiler and an existing
[native builder](#standalone-native-tools). Keep the build receipt beside
the tool and put the native reader in the same directory.

```powershell
python -B scripts/native_tool_build.py tools/enum_list.ouro _build/enum-list/ouro-enum-list.exe --compiler _build/c/ouro1 --fuel 200000
& _build/native/ouro-native-build.exe tools/enum_list/read_main.ouro _build/enum-list/ouro-enum-read.exe
& _build/enum-list/ouro-enum-list.exe --check tests/enum_list/families.ouro LintFamily lint_all_families
```

The [example](../tests/enum_list/families.ouro) reports `state=unchanged`.
To preview a repair, omit `--check` and select a copy with `LintFamStyle`
missing. Only the literal changes.

```diff
-[ LintFamLanguage, LintFamSemantic ]
+[ LintFamLanguage, LintFamStyle, LintFamSemantic ]
```

Select a public, nonempty inductive type with no parameters, indices or
constructor fields. The target must be an ordinary public definition after
the type, with an explicit `List` annotation and a flat constructor list.
Comments inside the literal prevent replacement. Correct lists keep their
original spelling and spacing.

The tool captures the root and its imports once. It checks the original
module, reads the accepted Core body before erasure and checks the list
representation, constructor family and order. A matching list needs no
second compilation. Every proposed edit goes through both checks again
with the same imports. The report uses half-open byte ranges.
The [consumer](../tests/enum_list/consumer.ouro) prints `language`, `style`
and `semantic` on separate lines. The [witnesses](../tests/enum_list/witness.ouro)
state that this particular list equals the handwritten order and contains
each value once. The [tests](../tests/enum_witness_tests.ouro) check the
proof dependencies before erasure. Comparing the handwritten order with
the declaration still requires the separate constructor check.

Preview never writes source files. A successful preview exits 0. With
`--check`, a stale list exits 1. Input or verification errors exit 2.
The reader checks the remaining byte budget on each open file before
allocating its contents. A request permits 512 files, 8 MiB of source,
256 constructors, 256 list entries and a 64 KiB edit. The compiler worker
has 480 seconds, 5,120 MiB, one CPU, 512 KiB of stdout and 16 KiB of
stderr. Each reader has 15 seconds and 1,024 MiB within this job. Process
failure, invalid replies and exceeded limits suppress the preview.
The job limits do not protect against a concurrent directory replacement
or a same-length rewrite.

The v2 report includes normalized input paths, the tool and compiler
identities recorded in the build receipt, the rule, limits, and one
reference per constructor to the source type's byte range. Each input
row uses the analyzer's FNV-1a variant with offset `0x14650fb0739d0383`.
`snapshot.sha256` covers the ordered rows joined by LF without a final
newline. `candidate.sha256` covers the entire proposed root. Input
fingerprints detect drift but provide no authentication. Preserve the
exact source files, including uncommitted imports, along with the tool,
reader and receipt. To replay, run the same command in the saved tree,
compare the reports and review the diff before applying it by hand.

### Generate a list and count

Use `--declare ROOT TYPE LIST COUNT` to preview a new list and a count
that calls `std/prelude.ouro`'s `length` on that list. Both names must
be fresh or name the exact generated pair following the type. The tool
checks the references and the computed count. It rejects conflicts,
forward references, cycles and incomplete pairs.

Use `--codec ROOT TYPE LIST COUNT PREFIX` to generate the pair and three
functions under rule `enum-codec-and-fold.v1`. The root must provide the
standard `String`, `prim_string_eq`, `Maybe` and `foldr` names.
`PREFIX_serialize` returns the exact constructor spelling.
`PREFIX_parse` matches it case-sensitively and returns `Nothing` for an
unknown name. `PREFIX_fold A step initial` folds the list from the right
in declaration order. Given the exact pair, the preview adds just these
functions. A partial block, a name conflict or a changed function fails
verification. The tool leaves the file untouched.

The [analyzer table](../tools/analyze/host.ouro) contains ordinary Ouro
definitions. Building it requires no generator. After adding a rule,
update the list, serializer and parser together, or preview a fresh block
on a copy with the old block removed. Review the diff and run the codec
check on the resulting file. The script below repeats generation in two
clean trees and runs the [consumer](../tests/enum_list/analyzer_consumer.ouro)
against expected names and numbers. It also checks import drift, a changed
label, reordered functions and a list shortened from 19 to 18 entries.

```powershell
& _build/enum-list/ouro-enum-list.exe tools/analyze/host.ouro AnalyzeRule analyzer_rule_values
& _build/enum-list/ouro-enum-list.exe --check --declare tools/analyze/host.ouro AnalyzeRule analyzer_rule_values analyzer_rule_count
& _build/enum-list/ouro-enum-list.exe --check --codec tools/analyze/host.ouro AnalyzeRule analyzer_rule_values analyzer_rule_count analyzer_rule
python -B scripts/enum_list_check.py --tool _build/enum-list/ouro-enum-list.exe --builder _build/native/ouro-native-build.exe
```

## Analyzer and linter

```sh
sh scripts/ouro1.sh analyze --strict
sh scripts/ouro1.sh lint --deny --profile project std samples
sh scripts/ouro1.sh lint --family language samples/demo/01_hello.ouro
```

`analyze --strict` runs the base repository policy checks for architecture,
suppressions, and the strict format subset. API surface checking uses its
baseline. Dead code and trust graph checks require their own flags. Structured
families parse source with the compiler frontend. Select individual families
such as `--enable-cfg` or `--enable-taint`, or select a family set such as
`--enable-strict`. The bounded driver runs structured checks per file. Global
base-runner modes can hold the selected files in one process and have separate
scope limits.
[Analyzer flags and family sets](../tools/analyze/README.md#flags-and-family-sets) ·
[Bounded execution](../tools/analyze/README.md#bounded-execution)

`lint` runs language, style, and semantic checks over Ouro source. Each
language worker handles up to eight files in order. The bundled style
worker handles up to 16. Long paths can reduce either batch to one file.
After a semantic worker recycles early, the supervisor limits the next
request to twice the number of files just completed, up to 128. It resumes
at the first unfinished file. Directory discovery has no file-size cutoff.
A failed child process or memory exhaustion fails the command.
[Shed session lifetime](clippy_grade_firewall.md#session-lifetime-boundary)

Within a language batch, files can share scanned imports and public names.
The cache holds up to 128 entries and 8 MiB of source. Each root still runs
its own checks. The worker rereads dependencies and verifies the canonical
path, size, exact bytes and fingerprint before cross-file reuse. It resolves
relative imports and selectors from the original spelling, so aliases stay
local to each import. A failed read or malformed import still fails the check.

An explicit `--family` selection in the hosted launcher prepares only the
workers that the selected families need. Semantic lint also prepares its
structural worker. Runs with all families and prepared CI runs use the complete
bundle.

`lint --shard N/M` partitions the completed, deduplicated native inventory
in its stable order. Shard 1 receives the first file, shard 2 the second, and
so on cyclically. Run all shards over the same roots and source revision to
cover the complete inventory. Each selected file retains all requested families.
Indices satisfy `1 <= N <= M <= 128`. Invalid or empty shard selections fail.
To subdivide one shard, add `--subshard I/J` with the same index bounds.
For example, `coil lint --shard 1/4 --subshard 2/2 std` checks positions
5, 13, 21 and so on in the one-based inventory. Each invocation still
discovers all roots. A subshard requires a parent shard and cannot be
combined with the hosted worker split.

Both tools prune build and dependency directories during discovery. The analyzer
defaults to `std`, `compiler`, `tools/analyze`, and `samples`. Give an explicit
scope and `--include-fixtures` to include analyzer diagnostic fixtures. The
precision suite verifies their expected findings.

The analyzer and linter are quality tools. They do not establish compiler
acceptance. See [Quality tools](quality.md).

The repository structural gate is
`python3 scripts/strict_quality_firewall.py --structural`. It extends the existing
firewall with clone groups, wrappers, dead-code checks, recognized legacy
fallbacks, and cross-language candidates. See
[the rule and classification contract](quality.md#repository-structural-gate).

## User tests

For closed natural-number observations, the hosted
[`test --why` command](research/optimization_contracts.md#explain-a-disagreement)
can compare a reference module or ask for judgments.

Run a single test from the checkout root with the hosted launcher.

```sh
sh scripts/ouro1.sh test samples/examples/test_demo.ouro
```

Name a file explicitly or give a directory to discover `*_test.ouro`
files. The runner checks each file. A definition named `main`, an
`@entry` comment naming `main`, or a sibling `.golden` file requests
execution. The program must export `main` and exit successfully.
A golden file supplies the expected stdout. The runner
strips carriage returns from both texts before comparing them. Other files
receive a type check. See [the example](../samples/examples/test_demo.ouro)
and [test helpers](../std/test.ouro).

For [property tests](practical_stdlib.md#property-tests), import
[`std/property.ouro`](../std/property.ouro). Pass the result of `property_test`
to `test_run` alongside ordinary assertions. A counterexample, an empty
domain or a case limit that leaves inputs unchecked fails the test.

`std/test.ouro` imports [`std/output.ouro`](../std/output.ouro) for reporting
and exit. Import [`std/string.ouro`](../std/string.ouro) for string utilities
such as `str_eq`. Import [`std/io.ouro`](../std/io.ouro) explicitly for
`argv`, `readLine`, `io_fold` or other general IO helpers. See the
[selective import migrations](practical_stdlib.md#selective-import-migrations)
for the direct owners of the output functions.

On Windows x86-64, provision `coil.exe`, its checked build backend, and the
standalone test runner before running these PowerShell examples.
[Standalone native tools](#standalone-native-tools)

```powershell
.\_build\native\coil.exe test samples/examples/test_demo.ouro
.\_build\native\coil.exe test --out _build/native/user-tests path/to/test-directory
.\_build\native\ouro-test.exe samples/examples/test_demo.ouro
.\_build\native\ouro-test.exe path/to/test-directory
```

Native [`coil test` dispatch](#native-tool-dispatch) runs `ouro-test.exe`.
The runner validates options, discovers files and handles manifests and
`--native-suite` inventories.

This public native command refuses a hosted override returned by `prim_env_get`
for `OURO_TEST_CHECK`, `OURO_TEST_BUILD`, `OURO_PKG_CHECK` or
`OURO_HOSTED_COMPILER_WRAPPER`, reporting the first key in that order and exiting
1 before launching the runner. The standalone hosted runner keeps its existing
compatibility behavior. `OURO_TEST_OUT` and the runner's output and report
settings retain their meanings.

The hosted `ouro1 test` wrapper keeps successful tool-build logs in
`_build/c/ouro-test.build.log`. Failed builds print their complete diagnostics.
An ordinary failing test reports `FAIL run <path>` and `test: failed`, with
exit status 1.

With no input, `ouro-test.exe` discovers `*_test.ouro` below the current
directory. It sorts directory entries and preserves input-root order,
duplicate roots and explicitly named files. Discovery excludes `_build`,
`_cache`, `_opam`, `_tools`, `.git`, `bad`, `future`, `fixtures` and `bench`.
Unknown or incomplete long options, including `--out` without a directory,
print usage and exit 2. `--out DIR` selects the native binary directory.
The default is `OURO_TEST_OUT` or `_build/ouro_test` when unset. If discovery
finds no tests, the runner prints `test: no tests found` and exits 1.
An unreadable or exhausted native inventory fails explicitly. Native checks and
builds use sibling `coil.exe` and pass fixture stdin through bounded capture.

The hosted wrapper forwards paths and options to the same runner. Quote
shell arguments that contain spaces or wildcard characters. Repository-owned
check batches use the same native tool in strict manifest mode.

```sh
python3 scripts/anvil.py manifest --prefix=IMP.,ERGO.,REC. \
  --out=_build/surface_suite --label=SURFACE_SUITE
```

Repository and compiler tests use additional suites documented in
[Contributing](../CONTRIBUTING.md). The retained `ouro1-test` suite row
restarts the loaded standalone runner on its success fixture and requires
`test: ok`. Public `coil test` dispatch needs its own loaded-image, argv,
hosted-override refusal and full runner execution probes. The standalone row
does not establish them.
For an explicit manifest, `--root` defaults to its containing directory.
The native formatter, fixer, documentation, lint, and test selftests receive
generated inputs from [Anvil](ouro_smith.md). The suite wrappers prepare
those inputs before invoking the native assertions.

## Documentation generator

For a preview, set `--out` explicitly. The default destination is the
committed `docs/api/` directory. Each write replaces the index with one for
just the supplied modules, even when the directory contains other pages.

```sh
sh scripts/ouro1.sh doc --out _build/api std/io.ouro
sh scripts/ouro1.sh doc --check --out _build/api std/io.ouro
```

The first command writes the module page `std_io.md` and the index
`README.md`. Each page links back to the index and reports the number of
declarations found in that file. The second command compares both files
with the expected text without rewriting them. `--files-from LIST`
appends one source path per nonempty line to the positional inputs. A missing
source or unreadable list fails the command.

The [CLI](../tools/doc.ouro) and LSP share a
[line-based scanner](../tools/doc/model.ouro). Start each declaration at
column one. Put `--` comments immediately above it, without a blank line.
Separate the module introduction from the first declaration with a blank
line. The scanner omits markers such as `-- @entry`. It extracts source
signatures without typechecking or following imports. For example, the
[practical module](api/std_practical.md) imports helpers but declares none.

Run `sh scripts/doc_suite.sh` for the [generator self-tests](../tools/doc/selftest.ouro)
and the complete committed reference. If the shared scanner changes, also
run `sh scripts/lsp_suite.sh` for hover and symbol lookup. Follow the
[API regeneration procedure](build.md#regenerate-the-api-reference) when
changing the published pages.

## Repository gates and CI runner

Use the [validation matrix](ci.md#validation-matrix) to select a focused check.
The [local profiles](ci.md#local-profiles) define the combined checks, and
[native repository gates](native_repo_gates.md) describe the native inventory
and migration boundary.

## Core toolchain performance evidence

The timing runner, before/after comparison, and report interpretation live in
[CI performance evidence](ci.md#performance-evidence). Build receipts and cache
freshness are documented in [Build and bootstrap](build.md#cache-model).

## Packages

Use the [package guide](pkg.md#commands) for `coil`/`ouro1 pkg` commands,
local registries, installation, locks, and verification.

## Language server

The experimental server speaks the Language Server Protocol (LSP) over
standard input and output. Start it from an editor or another LSP client.
The server waits for framed requests. For VS Code, follow the
[extension setup](../editors/vscode/README.md#toolchain).

### Native Windows server

On Windows x86-64, provision `coil.exe`, `ouro-native-build.exe`,
`ouro-lsp.exe`, and `ouro-fmt.exe` before starting the server. Run these
commands from the workspace root, with the tools at `_build/native` and
an existing `_build` directory for formatting. [Standalone native tools](#standalone-native-tools)

```powershell
$env:OURO_ROOT = (Get-Location).Path
.\_build\native\coil.exe lsp
```

### Hosted language server

Use the [source-build prerequisites](getting_started.md#requirements).
From the checkout root, build both executables and set the hosted checker
and formatter paths in the environment inherited by the client. This is
the configuration used by the [hosted LSP suite](../scripts/lsp_suite.sh).

```sh
sh scripts/build_tool.sh tools/lsp.ouro _build/tools/ouro-lsp
sh scripts/build_tool.sh tools/fmt.ouro _build/tools/ouro-fmt
export OURO_HOSTED_COMPILER_WRAPPER="$PWD/scripts/ouro1.sh"
export OURO_HOSTED_FMT="$PWD/_build/tools/ouro-fmt"
```

Use the actual executable names, including `.exe` on Windows. The client
must pass the absolute checkout path as `OURO_ROOT` to `ouro-lsp` and
provide `sh` on `PATH`. The VS Code extension sets `OURO_ROOT` from its
selected folder. Leave `OURO_TEST_CHECK` and `OURO_PKG_CHECK` unset.
The server checks them in that order before `OURO_HOSTED_COMPILER_WRAPPER`.
Switch to an environment without hosted overrides before running native
[`coil lsp`](#native-tool-dispatch).

### Requests and document updates

The server provides diagnostics, hover, definition lookup, completion,
signature help, references, rename, quick fixes, document and workspace
symbols, and document formatting. It uses full-text
document synchronization and refreshes open buffers on watched-file changes.

Positions use UTF-16 code units, including after Unicode string contents.
The server converts compiler byte columns before publishing diagnostics. Definition
and symbol URIs percent-encode path bytes so spaces, `%`, `#`, `?`, and Unicode
retain their file identity. Malformed JSON-RPC request envelopes receive
`Invalid Request` (`-32600`). Valid notifications receive no response.

`textDocument/references` and `textDocument/rename` operate on open documents.
Open the declaring file and its callers before a cross-file search or edit.
References respect `context.includeDeclaration`. The server distinguishes
local binders, match fields and imported declarations. It ignores literal
text and comments. `textDocument/prepareRename` returns the identifier range.
Rename returns a workspace edit for the client to apply. An invalid name,
ambiguous target or possible capture can return `null`. Generated source
and incomplete parses can prevent resolution.

`textDocument/signatureHelp` triggers on `(` and `,`. It uses the indexed
declaration, tracks nested calls and named arguments, and skips implicit
type parameters. Request it explicitly for a space-separated call.

`textDocument/codeAction` checks up to 64 supplied diagnostics against the
current text and requested range. A native spelling hint can replace the
underlined name when it occurs once on the reported line. Other quick fixes
can parenthesize a decimal `#eval` argument (`OURO-META-005`), remove an extra
list comma (`OURO-LIST-002`) or remove a dangling pipe (`OURO-PIPE-001`).
Availability depends on which positioned diagnostics the checker emits.

### Select a checked expression

The experimental Windows request `ouro/synthesize` uses the
[synthesis worker](../tools/lsp_synthesis_worker.ouro) installed with the
other native tools. Keep `ouro-synthesize.exe` beside `ouro-lsp.exe`.
To rebuild just the worker in a new directory, run

```powershell
coil toolchain tools --source . --out _build/one --only synthesize
```

In an open document, select the entire `_` or `?name` in a definition
with an explicit result type. For example, the
selection in `def keep (A : Type) (x : A) : A := _;` starts at UTF-16
column 35 and ends at 36. The only candidate is `x`. Send the current
document URI, version and half-open range in the request parameters.

```json
{
  "textDocument": {"uri": "file:///C:/project/example.ouro", "version": 1},
  "range": {"start": {"line": 0, "character": 35}, "end": {"line": 0, "character": 36}}
}
```

The response echoes the document and range and supplies `status` and
`candidates`. Only `unique` and `ambiguous` offer edits. The client must
ask the user to select one and recheck the document version before editing.
`noSolution` means the supported search finished without a match.
Other outcomes are `stale`, `unsupported`, `budget` and
`rejected`. A compiler rejection includes its numeric code and detail.

The worker inspects a checked identity function in the original parameter
context. It follows the selected expression through a lambda, a `let` body,
an annotated initializer, a branch of a single-subject `match` or a positional
argument of a named function or constructor. For example, selecting
`?arg` in the following definition offers `(g x)`. The parentheses keep
the replacement inside the argument of `f`.

```ouro
def compose (A B C : Type) (f : B -> C) (g : A -> B) (x : A) : C := f ?arg;
```

Simple names and applications provide the types for these steps.
Match arms require a non-indexed constructor pattern with flat fields.
The worker checks the whole module and its imports for every replacement,
then compares the selected part of the checked body with the candidate.
Within a multi-file request it can [reuse preparation and parsing](architecture.md)
for unchanged modules.

The search tries local variables and matching nullary constructors first,
then other visible values, calls with one or two arguments and nested calls
such as `f (g x)`. It returns the first group with accepted candidates.
Earlier definitions and constructors in the root and public names from
direct imports can supply candidates. This includes renamed `exposing`
imports. Qualified names, private imports and ambiguous spellings are
excluded. If imported names exceed the search budget, the worker can still
offer a local solution. An unsuccessful local search then reports `budget`.

In files with directives or records, the worker uses the compiler's
source map to locate the selected hole and its result annotation.
Both must correspond to original source text. A hole inside a macro
invocation is outside the supported selection.

The selected path supports up to 31 steps and eight enclosing binders.
The search considers up to 32 names, 128 intermediate applications and
4,096 type comparisons per layer. It checks at most eight complete
substitutions. A candidate can contain seven names and occupy 256 bytes.
The worker accepts up to 32 modules, 64 KiB per module and 512 KiB total. The server bounds
the process to 30 seconds and 3,072 MiB. Normal compiler checks still
reject an unresolved goal. The request never writes to the workspace.

### Navigation and completion

Type `#` to request completions for [source directives](syntax.md#source-directives)
and local macros. Hover shows the directive syntax or macro signature.
Macros stay in the defining file. The server indexes declarations generated
by `#reflect` and `#derive` and points definition requests back to the
directive. For example, `level_parse` leads to `#derive Level as level;`.
These suggestions use source expansion and can appear before checking finishes.

Hover and definition lookup follow direct module aliases and renamed
`exposing` imports. A qualified reference uses the member's original name.
When an ordinary reference may refer to a local binder, or several imported
declarations share the name, lookup can return `null`. Identifier text
inside comments and literals has no definition.

Completion keeps name-prefix suggestions. In a direct top-level definition
with a simple explicit result type, such as `def value : Choice := Re`, it also
suggests matching nullary constructors from a local or directly imported
non-parameterized `inductive Choice` declaration. A selective import needs
to expose both the type and the constructors. Suggestions use their local
names. This editor hint does not infer types in nested expressions. Complex constructor
signatures and families with more than 256 arms keep ordinary prefix completion.

The native server sends the original paths and text of open documents to the
sibling `ouro-native-build.exe` in a bounded check request. The checker uses
those buffers wherever they appear in the import closure. It reads closed
dependencies from disk. An edit or close clears previously published
diagnostics for open documents that may depend on that file. Those documents
receive fresh results at their next check or watched-file refresh. A
publication includes the checked document version when the client provides
one. The server ignores a change older than or equal to the retained version.
A full edit over the source byte limit makes that open document unavailable.
Checks that reach it fail until the client sends a valid newer edit or closes it.

The native checker reports `OURO-META-001` through `OURO-META-005` for
directives and `OURO-PROP-001` for malformed properties. When it can
identify the source uniquely, it reports the position in the original file.
If an import fails, the importing document receives a check failure naming
the dependency. The server converts source byte positions to UTF-16 columns
in the affected document. Each check starts a separate process.

The server waits for each checker or formatter response before reading its
next request. Native checks and formatting use the
[child process limits](#standalone-native-tools). Missing checker
tools or check process failures produce diagnostics. A formatter failure
returns a `null` result.

The hosted compatibility checker rewrites import paths for its scratch file
and maps reported coordinates back to the original buffer. It publishes
`TOOL_ERROR` when a reachable open dependency has unsaved bytes.

Hover, definition, and completion can reuse a file's declarations and import
spellings when the path and source bytes match a cached entry. A workspace
symbol request can share those entries across open documents within the
request. The server uses the open buffer for each document, authorizes import
paths again, and reads the imported files from disk. The cache retains at most
64 entries, with a cost limit per entry for text and rows.

### Workspace paths and limits

For a Windows workspace on a UNC share, the server reads and emits URIs of
the form `file://server/share/path`. A remote file URI must identify the
workspace share.

The explicitly configured `OURO_ROOT` is the authorization boundary for
file URIs, imports, diagnostics, formatting and symbol indexing. Imports
resolve relative to the importing document. The server rejects absolute
imports, non-file URIs, file links and reparse points, and resolved paths
outside the root.

Protocol frames are limited to 1 MiB, one retained document
to 512 KiB, and all open document text to 2 MiB. A checker snapshot holds up
to 512 documents, with a 16 MiB encoded limit. Formatting and hosted checks
use exclusive scratch files under the root's existing `_build` directory
and remove them after the child command completes. A hosted check that cannot
create or write scratch publishes `TOOL_ERROR`. A formatting scratch failure
returns a `null` result.

## VS Code

The extension's installation, build, and settings are in the
[VS Code guide](../editors/vscode/README.md). The server protocol and
capabilities are described [above](#language-server).

## Building standalone tools

To build a C-hosted tool, run `sh scripts/build_tool.sh ENTRY.ouro OUTPUT [FUEL]`
from a POSIX-compatible shell. Relative entry and output paths start at
the caller's directory. The default fuel is 60000. The default
`OURO_BUILD_TOOL_MODE=native` uses the [C bootstrap](build.md#entry-points)
and host compiler. For direct Windows PE builds with `coil.exe`, see
[standalone native tools](#standalone-native-tools). See [Anvil](ouro_smith.md)
for generated tool properties and replay commands.

## Text-file statistics

`tools/lines.ouro` reports line, byte, empty-line, and non-empty-line counts.
LF and CRLF both end a line. The byte count includes the full line ending.

```sh
sh scripts/build_tool.sh tools/lines.ouro _build/tools/ouro-lines
_build/tools/ouro-lines --summary --ext .ouro --contains 'import' samples/demo
```

`--summary` omits per-file rows. `--contains TEXT` counts lines containing
the text. Directory searches include `.ouro`, `.md`, `.py`, `.sh`, `.c` and
`.h` by default. Explicit files can have any extension. `--ext EXT` filters
both. If a directory walk is incomplete, the command prints the reason and
path to stderr and exits with status 1. Run `sh scripts/lines_suite.sh`
for the text-file statistics suite.
