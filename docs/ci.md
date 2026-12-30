# Continuous integration

Choose the smallest check that covers the change. Before opening a pull
request, run the [local PR profile](#local-profiles) when feasible. GitHub
uses `Paths` to select [affected checks](#affected-pr-checks) and `Kernel`
to verify their results. The [Full workflow](#hosted-workflows) checks the
nightly inventory on Linux and Windows.

| Task | Procedure |
| --- | --- |
| Test a change locally | [Validation matrix](#validation-matrix) and [profile selection](#local-profiles) |
| Reproduce a hosted decision | [PR plan](#reproduce-a-pr-plan) and [groups by changed path](#group-selection-by-changed-path) |
| Investigate a failure | [Reports and logs](#reports-and-failures) and [compiler fixture shards](#compiler-fixtures-and-shards) |
| Investigate a timing change | [Cache reuse](#caches) and [performance evidence](#performance-evidence) |
| Maintain CI | [Documentation checks](#documentation-and-repository-checks) and [gate registration](#adding-a-gate) |

## Validation matrix

Run local commands from the repository root in a POSIX-compatible shell unless
the example specifies PowerShell. The Python profiles and the documentation,
project, and workflow wrappers can invoke `sh`. Use the
[build prerequisites](getting_started.md#requirements) and have Git available
for repository checks. A cold run can build the compiler and tools under
`_build/` and populate `_cache/`.

Record missing tools, timeouts, skipped probes and missing reports as
incomplete validation.

| Change | Focused command |
| --- | --- |
| Markdown prose | `python3 -B scripts/docs_text_gate.py` |
| Standard-library signatures, extracted comments or documentation renderer | `sh scripts/doc_suite.sh` after [regeneration](build.md#regenerate-the-api-reference) |
| Documentation examples | `python3 scripts/docs_examples_gate.py` |
| Public repository metadata | `python3 scripts/github_project_gate.py` |
| Workflow policy | `python3 scripts/github_workflow_gate.py` |
| CI profiles, group coverage and path selection | `python3 scripts/ci_gate.py --self-test` |
| Formatter / fixer | `sh scripts/fmt_suite.sh` / `sh scripts/fix_suite.sh` |
| Linter / analyzer | `sh scripts/lint_suite.sh` / `sh scripts/analyze_precision_suite.sh` |
| Public API fingerprints | `python3 scripts/api_baseline_regen_test.py` and `python3 scripts/api_baseline_regen.py --check` |
| Packages / LSP | `sh scripts/pkg_suite.sh` / `sh scripts/lsp_suite.sh` |
| Runtime and IO / samples | `sh scripts/runtime_io_suite.sh` / `sh scripts/samples_suite.sh` |
| Browser runtime and extension packaging | `node --test --test-concurrency=1 --test-timeout=15000 "runtime/browser/**/*.test.mjs" "tests/browser/**/*.test.mjs"` |
| Checked browser Wasm build | [Prepared-tool smoke test](#checked-browser-wasm-build) |
| User test runner on the C host | `sh scripts/test_suite.sh --require-cc` |
| Standalone Windows tools | [Native tool acceptance](#native-tool-acceptance) |
| Compiler import and representation boundaries | `sh scripts/ouro_repo_gate.sh --profile compiler-boundary` |
| Compiler fixture or support module | [Find and run its shard](#compiler-fixtures-and-shards) |
| Compiler checking | `sh scripts/test_suite.sh --compiler-checking` and `python3 scripts/ci_gate.py --profile kernel --out _build/ci/kernel` |
| Prepared stage inputs | `python3 scripts/compiler_stage_contract_suite.py --compiler _build/c/ouro1` |
| Handwritten runtime C | [C host analysis](#handwritten-c-host-analysis) |
| Frontend rejection and host code generation | `sh scripts/frontend_security_suite.sh` |
| Generated API reference | Regenerate through [Build](build.md#generated-artifacts-and-stage-loop), then `sh scripts/doc_suite.sh` |
| Bootstrap or stage0 | [Stage-loop profile](#local-profiles) and [promotion rules](build.md#generated-artifacts-and-stage-loop) |

The blocking user-test gate passes `--require-cc` to check the configured C
compiler. Without that option the launcher can print `TEST_SUITE: SKIP` and
return zero when it cannot find a compiler.

### Checked browser Wasm build

Run the source, ABI, package integrity, and publication unit tests with Python.

```sh
python3 -B -m unittest discover -s scripts -p browser_wasm_build_test.py
```

#### Packaged extension

After [building the maximum extension](tooling.md#package-a-browser-extension),
run the packaged form in each installed browser. The runner verifies the
package and compiler receipts, submits values above `2^53`, and checks that
a valid submission still works after rejecting a value outside the U64 range.

```sh
python3 -B tests/browser/run_extension_app.py --engine chromium --executable "$CHROMIUM" \
  _build/maximum-chrome _build/browser-maximum/manifest.json
python3 -B tests/browser/run_extension_app.py --engine firefox --executable "$FIREFOX" \
  _build/maximum-firefox _build/browser-maximum/manifest.json
```

For the first form submission in Chromium, add
`--cold-navigation-report _build/maximum-first-result.json`. Supply a new
output path. The report records two intervals for one fresh profile. The
first starts when Playwright launches Chromium and ends when it discovers
the extension worker. The second runs from popup navigation until Playwright
confirms the displayed result, including its input automation. File staging
and Playwright startup precede both intervals.

For Firefox, add `--firefox-xpi-report _build/maximum-firefox-first-result.json`.
The first interval runs from launching Firefox until Marionette returns a new
WebDriver session. The second runs from requesting temporary XPI installation
until Marionette reads the first expected form result. It includes the test
extension opening the page through `onInstalled` and the automated form input.
The runner writes the report after all submissions and shutdown succeed.

To measure a warm round trip, open the packaged maximum popup in a Chromium
tab. Run the following in that page's console. Keep the page in the foreground.
It performs nine warmups, measures 31 sequential calls and checks every reply.
Form rendering and input automation are outside the timed interval.

```js
const { requestExtensionCall } = await import("./webextension/protocol.mjs");
const pairs = [["9007199254740992", "9007199254740993"], ["18446744073709551615", "0"], ["13", "4"]];
const samples = [];
for (let i = 0; i < 40; i++) {
  const args = pairs[i % pairs.length];
  const expected = BigInt(args[0]) > BigInt(args[1]) ? args[0] : args[1];
  const start = performance.now();
  const reply = await requestExtensionCall(chrome.runtime, `m${i}`, "maximum_u64", args);
  const elapsed = performance.now() - start;
  if (reply !== expected) throw new Error("unexpected maximum");
  if (i >= 9) samples.push(elapsed);
}
const ranked = [...samples].sort((a, b) => a - b);
console.log({ samplesMs: samples, medianMs: ranked[15], p95Ms: ranked[29] });
```

For a comparison, retain both package receipts, the browser version, sample
order and raw times. Use the same Wasm, ABI, inputs and foreground conditions.

#### Prepared compiler and Wasm tools

Run the smoke test offline with a prepared Ouro compiler, LLVM binaries,
Emscripten installation, `wasm-opt`, and Node.js.

```sh
python3 scripts/browser_wasm_build_test.py --compiler "$OURO1" --llvm-bin "$LLVM_BIN" \
  --emscripten-root "$EMSCRIPTEN_ROOT" --wasm-opt "$WASM_OPT"
```

The full smoke test runs the unit tests, compares repeated builds and a build
from a copy of the project in another directory, runs scalar and byte exports
in Node.js, and checks rejection of invalid sources before publication.

Add `--bytes-only` to check the byte profile from an external project
and compare the standard ULEB128 decoder with an independent BigInt oracle.
The decoder fixture uses
`--optimize-size`, verifies its debug map against the linked module, and
reads one token from a 16 KiB input while checking the entire unread suffix.
The separate octet validation fixture scans all 16,384 elements, checks the
exact length and error offsets, and exercises the first element beyond the limit.

The hexadecimal fixture checks the full 4,096-digit limit with mixed-case
input, lowercase `f` digits and zeros. It also checks error offsets
and reassembles a 16 KiB input in four calls to the same Wasm instance.

The byte-view fixture reads near the end of a 16 KiB owner, checks nested
indexed slices against JavaScript subarrays and reads the parent and a
sibling after the nested slice. A checked call to the unsupported String
length primitive must name `ouro.string.length` at C compilation.

Add `--arithmetic-only` to compare the 13 supported U64 operations with
JavaScript BigInt. The test checks that a library can import unused shift
declarations. Calling a shift must identify the unsupported primitive, and
declaring the wrong count type must fail in the Ouro checker. Use a prepared
compiler with the current browser U64 diagnostics for this check. The full test also checks a
closure across timer completion and cancellation, and packed bytes across
Wasm memory growth. These two lifetime checks use diagnostic builds.

To measure the validator's heap use, add `--byte-heap-report _build/byte-heap.json`
to the prepared-tools command. Supply a new output path. This builds a separate
diagnostic module with the ordinary checked entry and byte bridge. Each workload
runs four times in a fresh Node.js Wasm instance. The report records cumulative
Ouro allocations, live arena bytes and linear memory size before and after each
call. The first call includes initialization. The other three must return the
expected value and restore the previous live-byte count after the call releases
its scope. The allocation counter includes temporaries reclaimed during the call.

#### Browser conformance and worker restarts

To run the closure and packed-byte lifetime checks on the same artifacts
in Node.js and Chromium, add
`--conformance-only --conformance-out _build/browser-conformance` to
the prepared-tools command above. Then run the installed browser with its own
sandbox and a temporary extension profile.

```sh
python3 -B tests/browser/run_chromium_extension.py _build/browser-conformance \
  --wasm-conformance --executable "$CHROMIUM"
```

The Firefox runner uses the browser's built-in Marionette driver and a fresh
offline profile. It installs a temporary test extension with an extra background
module that opens the packaged page. The driver reads the result from that page.

```sh
python3 -B tests/browser/run_firefox_extension.py _build/browser-firefox \
  _build/browser-bool/manifest.json --executable "$FIREFOX"
python3 -B tests/browser/run_firefox_extension.py _build/browser-conformance \
  --wasm-conformance --executable "$FIREFOX"
```

To exercise 100 Chromium service-worker restarts, use a packaged library and
its compiler receipt. The runner waits for the previous worker to stop and
requires a matching reply to one request after each restart.

```sh
python3 -B tests/browser/run_chromium_extension.py _build/browser-chrome \
  _build/browser-bool/manifest.json --executable "$CHROMIUM" --restart-stress
```

Use `--pending-restart` in place of `--restart-stress` to interrupt one
suspended task. The sender must observe the old message channel closing.
The runner then confirms a fresh worker context and one new Wasm result.

To measure delivery after worker shutdown, use `--cold-worker` on a verified
Chromium probe package.

```sh
python3 -B tests/browser/measure_extension.py chrome _build/browser-chrome \
  _build/browser-bool/manifest.json --executable "$CHROMIUM" --cold-worker
```

Each of the 31 samples starts on an open extension page after the previous
worker stops. Timing covers message delivery, worker startup, loading and
calling the packaged Wasm, and receipt of the checked reply. The report
retains the individual times in order and gives the median and nearest-rank
p95. The browser process and its caches are shared across the samples.

#### Loopback requests

Exercise the Fetch adapter with a local HTTP server in either installed browser.
The runner creates a temporary extension that can connect to one loopback
port. The server checks the exact requests and the extension checks the response
or typed failure for each one.

Add `--concurrent` to start eight Fetch tasks. The server holds one response until
a later request has completed, and the extension checks that every task gets the right response.

To exercise the checked Ouro application, pass the prepared conformance directory with
`--checked-conformance`. The extension rejects a mismatched echo, hashes the
correct response using WebCrypto, and commits the digest to IndexedDB. A new
page context reads the digest and its revision after reload. The server
checks that the read triggers no additional request.

```sh
python3 -B tests/browser/run_loopback_extension.py --engine chromium --executable "$CHROMIUM"
python3 -B tests/browser/run_loopback_extension.py --engine firefox --executable "$FIREFOX"
python3 -B tests/browser/run_loopback_extension.py --engine chromium --executable "$CHROMIUM" \
  --checked-conformance _build/browser-conformance
```

#### Package size and call latency

Measure a prepared module with a public input fixture. The command checks
the compiler receipt and the result of every call and prints a JSON report.
For example, after the [byte-profile build](tooling.md#pass-bytes-between-ouro-and-an-extension) run

```sh
node scripts/browser_wasm_measure.mjs _build/browser-bytes tests/browser/checked_wasm_bytes_probe.json
```

The reported compile and bind times cover the Node.js adapter. The report
includes all 31 batch means in observation order, plus their median and p95.
Each byte batch scales down as
the payload grows so that the local check stays bounded.

For an installed-browser measurement use the matching extension package and
compiler receipt from the [packaging example](tooling.md#browser-extension-probe).

The size check reads the unpacked probe and its receipt without starting a browser.

```sh
python3 -B tests/browser/measure_extension.py chrome _build/browser-chrome \
  _build/browser-bool/manifest.json --package-budget
```

This profile allows up to 2 MiB of uncompressed Wasm and 256 KiB of
uncompressed JavaScript across the shipped scripts. An unrecorded asset
or exceeded limit fails the check. The JSON report lists the raw and gzip-9
sizes of each file. Use `firefox` for its corresponding package.

```sh
python3 -B tests/browser/measure_extension.py chrome _build/browser-chrome \
  _build/browser-bool/manifest.json --executable "$CHROMIUM" > _build/chromium-measure.json
python3 -B tests/browser/measure_extension.py firefox _build/browser-firefox \
  _build/browser-bool/manifest.json --executable "$FIREFOX" > _build/firefox-measure.json
```

The runner loads a measurement page in a temporary extension. The JSON report
records the first local Wasm read, compilation, instantiation with ABI checks,
and checked call. It also records the bind time and total checked call time for
31 fresh instances of the same compiled module. Each call uses the packaged
input and checks the expected result.

Calibration aims for an 8 ms batch, with caps of 32,768 calls and 256 KiB of input
plus result bytes. It checks a 64 ms calibration budget between batches. The
report records the stopping condition.

Compare batches using the reported call count. Single operations can fall below
the browser's timer resolution.
The report includes artifact sizes before and after gzip level 9, hashes, host
versions, arguments supplied by the runner, and the target's declared memory limits.
The Chromium report also identifies the Playwright version that supplies its
default flags. Browser process startup,
power conditions, and live heap require separate measurements.

On Windows or Linux, add `--browser-rss` to the Chromium measurement to sample
resident memory for the browser process and its descendants during the
workload. The report records the requested 50 ms interval and the highest
sum observed. Shared pages can count in several processes. Peaks between
samples and allocations during browser startup are outside this measurement.

## Local profiles

Run the PR profile from the repository root with the
[build prerequisites](getting_started.md#requirements), Git, Node.js 22 or newer,
[Ruff](#host-python-lint), [ShellCheck](#host-shell-lint) and the
[C analysis tools](#handwritten-c-host-analysis). The required profiles
use the Ouro checker and [Anvil](ouro_smith.md) for Core laws and generated
tests. They no longer require OCaml, opam, Dune or independent Python Core
replay.

```sh
python3 scripts/ci_gate.py --profile pr --jobs auto --out _build/ci/pr
```

The local `pr` profile runs the broad suite on the working tree. GitHub's
[path selection](#affected-pr-checks) can choose different gates and combine
groups. To see the commands and groups before starting a run, use `--list`
and `--list-groups` separately. The last command below runs just `checks`.

```sh
python3 scripts/ci_gate.py --profile pr --list
python3 scripts/ci_gate.py --profile pr --list-groups
python3 scripts/ci_gate.py --profile pr --group checks
```

Use `--profile` to choose a gate inventory and `--group` to run a named
part of it. Without `--out`, reports go under `_build/ci/<profile>/`, with
an additional `<group>/` directory for a single group.

| Profile | Coverage |
| --- | --- |
| `pr` | Repository checks, tools, quality, tests, compiler fixtures, hardening, samples and the PR Anvil corpus |
| `docs` | Workflow and project policy, API baseline drift, documentation generation and example checks |
| `kernel` | All compiler shards, checker hardening, scale and depth, compiler boundaries, quality, module cache parity, artifact hashes and kernel Anvil |
| `kernel-extra` | The kernel Anvil gate added by the hosted `Compiler kernel` job |
| `stage-loop` | Parity, quality and the stage-loop fixpoint and generated-artifact drift checks |
| `bootstrap` | Python syntax and self-host bootstrap evidence. This profile has no group partition. |
| `nightly`, `manual` | Extended suites including full cache parity, production lint and analysis, bootstrap evidence, stage comparison and nightly Anvil. The two profiles group the same gates differently. |

For example, choose the relevant command for documentation, compiler
checking, generated artifacts or the full nightly suite on the current host.

```sh
python3 scripts/ci_gate.py --profile docs --out _build/ci/docs
python3 scripts/ci_gate.py --profile kernel --out _build/ci/kernel
python3 scripts/ci_gate.py --profile stage-loop --out _build/ci/stage-loop
python3 scripts/ci_gate.py --profile nightly --out _build/ci/nightly
```

The `pr` groups are `checks`, `checks-parity`, `checks-quality`, `analysis`,
`checker`, `analyzer`, `analyzer-lint`, `lint`, `tests`, `smith`, `samples-1`,
`samples-2` and `compiler-1` through `compiler-16`. The registry includes
`analyzer-lint` for changed-source lint. Without a change list, the runner
marks `lint-changed` as skipped and rejects `--group analyzer-lint` on its
own. Use `--group lint` for the complete local lint suite. The hosted matrix
can also select `checks-language-tools`, `lint-contracts` and individual
lint phases.

Add `--with-bootstrap-evidence` to an ungrouped profile to include
`selfhost-bootstrap-evidence` if absent. For release admission, see the
[hosted Full requirements](#hosted-workflows) and
[release workflow](releasing.md#github-release).

### Stage comparison

The stage-loop profile separates `checks-parity` (`parity`) and `checks-quality`
(`syntax-quality-firewall`) from `trust`. `trust` retains Python syntax,
strict and structural quality, and the complete stage-loop/drift gate.
The ungrouped command retains the complete gate inventory and each group's
registry order.

The full release scan in `syntax-quality-firewall` uses the verified scanner
prepared by that suite. Separate strict quality gates run their own scans.

The generated-artifact drift gate retains the historical stage0 manifest checks
and compares fresh frontend regeneration and the full stage-loop fixpoint with
the verified current P2 generated C. The installed compiler receipt must bind
the current source, toolchain, binary, and complete P1/P2 equality evidence before
and after regeneration. Missing or changed evidence fails the gate; see
[Build](build.md#generated-artifacts-and-stage-loop) for the retained seed and
promotion contracts. Its `ouro.generated-artifact-drift-report.v2` report records
the current reference key and artifact paths, with raw and LF-normalized hashes
and the frozen binary, receipt, report, and input-evidence hashes.

### Local scheduling and prepared tools

When a run needs multiple workspaces, the scheduler copies the current
working tree into separate checkouts under `_build`. A single group normally
runs in the current checkout. Each workspace has its own `_build`
and cache, and dependent gates share their group's checkout.

`--jobs` sets the total CPU slots for the run and its nested schedulers. It defaults to
`OURO_JOBS` or 20. The runner caps workers at 20, the parent allocation,
available CPUs, process affinity and any whole-CPU Linux cgroup quota. It
reserves memory for active tasks within host and cgroup limits. Use `--jobs 1`
for a serial run.

With at least two CPU slots, compiler preparation can reserve spare memory
to reach 6144 MiB and overlap eligible bootstrap phases. This counts toward
the scheduler's memory budget. Per-process limits still apply.

Local `compiler-scale` and `compiler-depth` each reserve one CPU slot and
3072 MiB. Each runs sequentially on one logical CPU. The local
`selfhost-module-cache` and `stage-loop-c-object-cache` suites also reserve
one CPU slot each for sequential checks.

#### Sharing a prepared toolchain

The full local profile prepares one compiler for its consumer groups.
Suites that share `ouro-test` and `ouro-collect`, including runtime IO, use
one preparation of each. When `OURO1_COMPILER` is unset, production lint
shards share one preparation of `ouro-lint`, its companions and `ouro-pkg`.
Each consumer receives private copies of the binaries and build evidence.

Local preparation uses `_build/ci-host` for the source snapshot and
`_build/ci-bootstrap` for checked compiler artifacts and historical stages.
The verified default build in `_build/c` can seed this locked cache. Reuse
requires the full bootstrap key, including matching reproducibility flags,
and verification of the binary and all bootstrap evidence. Set `OURO_CACHE=0`
for fresh preparation.

Independent gates in `checks` can run in separate checkouts. In hosted group
order, nightly Anvil follows the stage-loop fixpoint. In `pr`, `analysis`
covers memory budgets, C analysis and LSP. `checker` covers hardening, scale
and depth.

The runner rejects inventories that omit, duplicate or invent a gate.
Its self-test also checks complete matrix coverage and affected-path routing.

### Lint and analyzer suites

With a known PR diff, `analyzer-lint` runs blocking language lint on
changed `.ouro` files from the production inventory. Push and merge group
events also select style. The changed-source command omits semantic lint.
Use [the local preview](tooling.md#preview-ci-before-pushing) to inspect its
arguments and dependencies. Full covers style and semantic lint in its
production sweep. For a PR confined to
`tools/analyze/errors.ouro`, CI runs these lint and precision commands.

```sh
sh scripts/ouro1.sh lint --deny --family language -- tools/analyze/errors.ouro
sh scripts/lint_suite.sh --phase=contracts
sh scripts/analyze_precision_suite.sh --profile=contracts --family=errors
```

Changes to analyzer rules or their inputs select blocking positive and
negative fixtures in `analyzer` (`analyze-precision-affected`). Shared analyzer
code or facts select `--family=all`. The gate adds the native precision suites
whose inputs changed. For example, changes to shared analyzer code and the
frontend helpers, host, imports and style suite roots select the following command.

```sh
sh scripts/analyze_precision_suite.sh --profile=contracts --family=all \
  --core=frontend_helpers --core=host --core=imports --core=style
```

The `lint-semantic-contracts` gate in `lint-contracts` accepts distinct
declaration types and rejects the ambiguous declaration with its required
diagnostic. Changes to a lint rule or fixture also select its owning
`lint-fixtures` or `lint-clippy` gate. When the plan selects `lint-clippy`,
its Shed phase (`--phase=shed`) runs all five semantic contract cases. Kernel
checks each observed exit status in that gate's report. An incomplete report
fails admission.

The nightly and manual profiles schedule `lint-fixtures`, `lint-production-1`
through `lint-production-4`, and
`lint-clippy` as required groups. Each runs `lint_suite.sh --phase=...` with
the existing 120-minute job limit and checks the complete native tool receipts.
Fixtures retain the quality, launcher, semantic session, stress and import tests;
production shards retain the complete source inventory and deny verdicts. Each
uses `--phase=production --shard=N/4`; the native lint owner completes and
deduplicates the inventory before selecting every fourth file in its stable
order. All families run for each selected file, including the prepared package
snapshot and explicit bench source.

Shed requires all four compiler checks and the expected grade fixture verdicts.
The grade suite can reuse the firewall and structural worker built in the same
tool directory after it verifies both receipts against the selected compiler and inputs.

The `proofs`, `contracts`, `resources`, `lifetime`, and `precision` laws share one executable. The
`process_status` laws use a separate executable. Each law group runs in its
own process. `LINT_SUITE_TIMING` rows in `gate.log` record each compiler check
and the grade suite, plus tool preparation in `--phase=shed`. Detailed grade
suite times are in `clippy_grade/timings.json` under the lint suite output
directory.

The registry rejects missing, duplicated, reordered or recombined phases and
production shards. `--group lint` on these profiles runs all required groups
in order. `--group lint-production`
schedules the four production shards in isolated checkouts under the same CPU
and memory budget.

For a local run with the shared prepared toolchain, each shard installs its package
snapshot once. Workers then process disjoint parts
of its inventory using private scratch directories. Hosted shards with the
verified tool set use the same split when at least two CPU slots and 6144 MiB
are available. Each active worker reserves one slot and 3072 MiB. The gate
reports record each worker's result and peak concurrency. A shard that prepares
its own tools runs the ordinary production scan. Both aliases are excluded
from the hosted matrix inventory.

To compare assignments across the four production lint shards, collect one
local worker summary on Linux or Windows. Three available CPU slots and
9216 MiB allow more than one subshard per group.

```sh
python3 scripts/ci_gate.py --profile manual --group lint-production --jobs 4
python3 scripts/lint_shard_timing.py _build/ci/manual/lint-production/ci-summary.json
```

The offline proposal lists the original native `--shard` and worker
`OURO_CI_LINT_SUBSHARD` for each assignment. It requires successful results,
process intervals and sampled process-tree RSS for every subshard of the same
run. The model sums sequential worker time within each group. It proposes a
change only if the longest modeled group gets shorter and the sum of the four
groups' sampled memory peaks does not rise. Review the native selectors before
changing the CI assignment.

Use `sh scripts/lint_suite.sh --phase=production` for the whole production
sweep. The local PR `lint` group and `sh scripts/lint_suite.sh` without
arguments run the complete suite, including that sweep.

Affected precision always checks positive and negative contracts and trust
cases, a fact dump and rejection of an incomplete native unit alongside the
selected rule families. Full runs extended precision and the repository-wide
production lint and analyzer sweeps. Hosted lint and precision contract runs
upload `contracts-shadow.json` as `ci-shadow-<attempt>-<group>`. The gate
log's `QUALITY_TIMING` rows record the suite, preparation or execution phase,
case, exit status and elapsed milliseconds.

On Linux, precision runs the first core check alone to warm the collector.
With caching enabled and explicit scheduler limits, further checks can run
in parallel. Each worker reserves 3072 MiB and retains the 2944 MiB process
limit and 300 second timeout. The pool gives the expensive core checks,
the drive modules, `unit` and `architecture` priority. The report follows
input order.

With at least two allocated slots and 6144 MiB, extended precision can
build the native cases and style tools in parallel. Both style tools
verify the same prepared checker. The suite runs the cases in their usual
order. Smaller allocations keep serial preparation.

### Manifest batches and shared artifacts

Local `ergonomics` and `imports` use one CPU slot and 3072 MiB per manifest
batch. Invalid or missing reports fail the suite. Each batch uses its own
output directory and the same verified compiler and tools. The suite records
ordered batch results and peak concurrency in `manifest-batches.json`.

PR and Full validation jobs allow 120 minutes for the complete group;
per-program execution and memory limits remain separate. Independent PR matrix
groups finish when a sibling fails. The aggregate requires all selected jobs to succeed.

Fast groups run directly on Linux while a plan that needs Ouro starts one `Host compiler`
job. It restores or builds the compiler with its complete bootstrap evidence
and publishes a workflow-local artifact. Each
consumer checks the producer's SHA-256 and verifies the binary, current inputs,
host toolchain, and bootstrap evidence before running gates.

Partial job retries use the successful producer's artifact name, including its original attempt.
Release artifacts use the workflow run ID so branch names containing `/` remain
valid for uploads and downstream downloads.

### Compiler and sample scheduling

Linux compiler shards size C object builds to the available CPU and memory on
both targeted and complete PR plans. Push, merge queue and manual CI runs
also use that sizing after verifying the hosted plan. Regular Full compiler
shards use it on Linux and Windows.

A C build reserves 2560 MiB plus 512 MiB per worker. Two workers need at least
3584 MiB. On a confirmed cold Linux PR or push, or a cold Linux or Windows Full
validation, independent fixtures can prepare their binaries in parallel with one
CPU and 3072 MiB each.

A manual Windows run of one compiler group can use the same allocation after importing
the verified compiler for that platform. It publishes the selected group report.
On Windows each builder and its descendants share a Job Object pinned to a
separate CPU with a 3072 MiB commit limit. Preparation has one 20-minute
deadline across all workers and retains up to 16 MiB per output stream.

An exact or fallback suite-cache hit skips parallel preparation. On an
eligible miss, the supervisor compares the runner's `--list` output with
the planned shard before starting workers. It schedules any of
`native_source_debug`, `native_codegen_phase`, `compiler_abi`,
`source_origin`, `compiler_nat_literals`, `enum_list`,
`native_analyze_skeleton`, `lsp_synthesis`, `native_sibling_process`,
`native_linux_source`, `compiler_file_copy_helpers`, `compiler_directory_helpers`
and `native_parallel_worker_replay` first, preserving their relative order within the shard.
This priority applies even when only one of them is present. The native
runner still checks, builds and runs the fixtures in inventory order if
preparation succeeds or falls back. The dedicated `source_spans` shard
uses one slot.

Anvil compiler evidence requires all sixteen compiler gate commands and their
source-bound receipts. The shard runners must agree on the full inventory and
binary identity; their combined artifacts must cover every fixture exactly once.

The [standalone compiler suite](#compiler-fixtures-and-shards) schedules all
sixteen shards with `OURO_JOBS` or 20 slots and one slot per shard. Each run
writes `shards.json` and separate logs under a fresh `run.*` directory in
`_build/compiler_check_suite/` or `TEST_SUITE_OUT`. In parallel
runs with multiple waves, a recent successful local report can put longer
shards first if it covers every shard and matches the fixture inventory and
backend. Reports list shards by number, and fixture results print in inventory
order.

`--list` displays the selected fixtures. A numbered `--shard` runs one
shard.

The standard sample suite uses two shards with separate output directories. The native selector
alternates native builds and check-only cases independently, preserving all
positive and negative cases. Each invocation checks that the shards cover the
full inventory exactly once, balance both kinds of case, and reject invalid
shard options. The standalone command still runs the full inventory:

```sh
sh scripts/samples_suite.sh
sh scripts/samples_suite.sh --shard=1/2
sh scripts/samples_suite.sh --shard=2/2
```

### Native tool acceptance

Use `[p8-dev]` in the head commit on `native-selfhost` for changes to
the compiler or tools. A standard GitHub Linux runner verifies the C
bootstrap and builds P. Linux jobs use the same producer digest and
ordered source closures to emit Windows PE programs in parallel. Standard
GitHub `windows-2025` runners recheck the transferred files and run the CLI,
repository, formatter, release and loopback tests. The loopback probes use
only `127.0.0.1` and verify the application's Winsock imports separately.
The same producer emits the small Nat and wide multiplication programs.
Windows compares the exit status and exact output for all nine small Nat
selectors, nine dynamic products up to 321 bits and malformed arguments.
The product cases cover both operand orders and partially applied functions.
This development route makes no claim about native stage equality.

Each Linux development shard schedules one producer process per output
with the [local scheduler](../scripts/local_scheduler.py). Each process
uses one CPU slot and reserves 4096 MiB in the schedule. The shard runs
serially when memory capacity is unknown. It rejects duplicate Windows
names before launch, then rechecks the producer, complete image inventory,
input graphs and output hashes after all workers and negative cases finish.

Each Linux job transfers its assigned names and entry points with the
images and producer records. Windows checks that each name has exactly
one record and one executable. It compares the producer command with the
ordered source graph and checks each source digest against the checkout.
The assembled tools and separate test binaries must match the expected
paths and hashes before transfer. Windows test jobs verify the images
before and after execution and save the receipt as `results/tool-images.json`.

The development formatting job runs `coil toolchain tools --only fmt`
with the assembled Windows compiler and an empty PATH. It compares the
complete unsigned formatter image with the Linux producer's SHA-256,
retains the snapshot and exercises the same refusals as the native build.
The full native workflow uses the compiler pinned by the P7 report.

The [native HTTP test](../tests/native_http_suite.ouro) runs beside
`validate_http.exe` with an empty `PATH`. Both images stay open for reading
and their hashes must match the transfer record before and after the test.
The client starts the server on an ephemeral port, checks seven requests
including an incomplete request and verifies that the port refuses a new
connection after shutdown. The development job also runs the
[Python test](../scripts/http_loopback_suite.py) as an independent comparison.

The Windows [build collection suite](../tests/native_build_collection_tests.ouro)
compares the complete images produced with automatic import collection,
normalized paths and explicitly ordered units. It checks that a missing
dependency, a cycle and a type error in an imported body each preserve
the previous output. Both Windows builds require all 70 results.

The [Windows tool workflow](../.github/workflows/ouro-native-tools.yml)
also accepts a push to `native-selfhost` with `[p8-smoke]` for a formatter build,
`[p8-probes]` for the platform and tool tests alone, or `[p8]` for the
whole tool matrix. It retrieves N3 and its accepted
report from the same P7 run. A GitHub Linux runner verifies the pinned
report and executable hashes and checks the PE and the complete ordered
compiler inputs against the checkout. It requires the accepted stage
chain and six behavior results. The [seed check](../scripts/native_selfhost.py)
compares the N3 stage, parent image record and input list with the pinned
report. It rechecks the hashes of both observations, the Windows Job record,
the command and both streams. The run ID and source revision must match.
See the [P7 measurements](build.md#verify-native-self-hosting-on-windows-x64).

If the artifacts expire or the compiler changes, update `P7_RUN_ID`,
`P7_REVISION`, `P7_REPORT_SHA256` and `P7_COMPILER_SHA256` together from
a new accepted P7 run. Match the [seed description](native_seed.json) and
[compiled pins](../tools/native_source_policy.ouro) to the same evidence,
then [regenerate the native inventory](build.md#regenerate-the-native-inventory).
Keep the field order, two-space indentation and final LF. The PR workflow
checks the description against all four pins. The transfer and native
release check both require the exact document bytes. Updating the
description does not promote a seed.

The Linux transfer job first exercises the receiver with temporary
[fixtures](../scripts/test_native_selfhost.py). It then independently
resolves the compiler, every installed tool and every module under `std/`.
It includes the lint registries, the API baseline and its fingerprint
fragments. Windows runs lint and strict analysis inside the export and
checks that analysis used the baseline. It also compares the API reports
from the checkout and the exported tree byte for byte.
The transfer job compares the path catalog and digest list and transfers the declared
inputs in a fresh directory. Two Windows jobs run the
[rebuild observer](../.github/scripts/native-rebuild.ps1)
without checking out the repository. N1 is the verified P7 N3 image. The
first job uses N1 to emit N2. The second uses that N2 to emit N3. The jobs
check every input and the ordered compiler arguments, clear the compiler
environment except for SystemRoot and an empty PATH, and require byte-for-byte
agreement with the pinned image. Both jobs check the files beside the
compiler as well as the entire source tree before and after the build.
The observer requires all 13 metadata files listed alongside the Ouro
modules, including the seal, seed description and API fingerprint fragments.
Removing a required file and its manifest row fails the input check.
The observer independently rejects retired C backend modules and paths
under `compiler/stage0/`, `compiler/bootstrap/`, `runtime/hosted/` and
`tools/hosted/`, even if the manifest lists them with matching hashes.
The second job checks the digest of the first job's receipt before using N2.
The observer and its receipts remain
outside the source root. The Windows runner may still have installed build
tools. Isolated-host release acceptance remains a separate requirement.

On Windows, N3 builds `coil.exe` and `ouro-tools.exe` from the sealed
source tree using its internal source collector. Eight
[tool groups](../.github/scripts/native-groups.ps1) run
`coil toolchain tools` against the same tree. These jobs run without a
checkout and verify the source manifest, compiler and every input before
and after compilation. The snapshot observers and two formatter fixtures
arrive in a separate archive with a digest from the seed job.
Twenty client groups use a checkout to build tests with `ouro-tools --only`.
All eight tool groups can run concurrently. Up to eight client groups
can run at once. The matrices list long builds first to reduce the wait
for the last image before assembly. Runner availability determines start times.
Each [group](../.github/scripts/native-snapshots.ps1) launches up to four drivers
with an empty PATH, distinct processor masks and fresh destinations. Each
driver passes its mask to its bounded compiler child. The formatter smoke
run builds only the formatter after the two drivers.

The workflow checks the compiler, drivers, ordered arguments, source
snapshots and entry points. It checks the source list and NUL-separated
arguments byte for byte. The compiler must write the output path followed
by one LF to stdout and leave stderr empty. The formatter job checks that
changing any one of these four records causes rejection.
The workflow retains the inputs and child streams, checks
refusal of unknown tools and occupied output directories and exercises
accepted and rejected formatting. [Assembly](../.github/scripts/native-transfers.ps1)
checks the assignments, image hashes, revisions and compiler identities
of all 29 workers and 80 clients. It assembles the compiler and 31 tools
in a clean directory, compares the native manifest with independently
computed SHA-256 digests and rejects a mutated manifest before placing
the clients beside the verified tools.

In parallel with tool provisioning, N3 [compiles 27 more test programs](../.github/scripts/native-companions.ps1)
in seven groups, with up to four groups running at once.
Each group uses the compiler's built-in source collector,
clears PATH and checks the exact output path, final LF and empty stderr.
The transfer check verifies the revision, compiler, entry point and
image digest against the expected assignment. The reader rejects duplicate
keys, a top-level array, extra or misspelled fields and non-string values.
The assembled test directory keeps the precision, Clippy, loopback and compiler probes outside the release
manifest. Both producers run the same 27 programs. The seven tool policy
tests run as separate N3 jobs or from the development test directory.

The final job requires the native probes, tools, clients, all seven
additional groups and both source rebuilds on the N3 route. The development route requires its
platform probes, runtime images and Anvil seed cases. Both require the
acceptance matrix and the Clippy summary.
The native clients exercise
the public CLI, formatter, package manager, 25 framed LSP sessions,
repository checks and one compiler test shard. Repository inventory checks
receive the absolute path of Git through `OURO_REPO_GIT`. The Windows
job clears PATH before running these checks.

The [source suite](../.github/scripts/native-sources.ps1) compares the native
generator outputs with the checkout and runs the exported tree through the
17 `source-native` checks. It builds and runs a program using CSV and
byte views, verifies synthesis from an unsaved editor buffer, rejects both C
backend names and checks for extra stage0 files, changed source bytes, a
seed junction and a changed compiler. It also checks native Git receipt
creation and replay. Development builds test rejection of an unverified
seed. The [direct worker probes](../.github/scripts/native-direct.ps1) check
host overrides and missing sibling executables.

The [release preflight verifier](../tests/native_release_preflight.ouro)
checks the source manifest and report against the checkout revision and
extension version. It reads the three output files and both captured
streams, recomputes the digests and rejects extra files or stale results.
The [source replay](../.github/scripts/native-release-replay.ps1) runs
`coil toolchain release-check --hosted --verify-source` with the workflow revision.
It requires the complete inventory from Git. It also checks refusal of a
wrong revision and a replacement file name with the original file count
and fresh checksums.
The [package fixture](../tests/native_release_package_cli_tests.ouro)
verifies the first archive, rejects the partial update and requires a new
checksum digest after the report and archive have both changed.

For the [editor suite](../tests/native_lsp_suite.ouro), pass a fresh
directory to `--out` and set `OURO_ROOT` to its absolute `workspace` child.
The client creates the workspace, checks unsaved documents, formatting,
paths, completion limits and protocol errors, and records the raw streams.
The navigation session replaces a document with an edit of equal length,
rejects a stale edit and checks completion, hover and definition results.
It also opens an imported file with a different declaration line. Workspace
symbols must use the buffer for that file as a root and its on-disk bytes
when reached through an import.
The diagnostics sessions check that an oversized open dependency blocks
its importer, older or equal document versions cannot restore it, and
a newer edit restores diagnostics. A file watcher event must preserve an
unsaved error even when the file on disk is valid.

The [package suite](../tests/native_pkg_suite.ouro) takes `--out` with
a fresh directory under the checkout. It tests an offline registry,
lock migration, invalid dependencies, binary data and digest failures.
Each parent directory must already exist.

The [documentation suite](../tests/native_doc_suite.ouro) creates both
the annotated input and its independent expected pages before checking
the standard library. The [rename tests](../tests/native_platform_suite.ouro)
exercise action reuse, refusal to replace a directory and conversion
failures. A separate [Windows observer](../.github/scripts/native-rename-lock.ps1)
holds the destination open for shared reading. It checks that both files
survive the failed rename, releases the handle and requires the same
saved action to publish the source bytes. The observer checks exact
streams, the final directory contents and the executable hash.
The [user suite](../tests/native_user_suite.ouro) verifies all three
candidate images before and after the tests, recreates the seed-one
fixtures, exercises four CLI cases and checks every result in order.
These three clients use `--out` with a fresh directory below the repository
root. The [fix suite](../tests/native_fix_suite.ouro) checks the
47 generated examples, compiler refusals and repeated edits. The workflow
binds all the executable hashes before the Windows matrix starts. Separate
jobs exercise clients, quality checks, repository checks, user tests,
imports, language ergonomics, formatting, lint, syntax, samples and the
strict release firewall. The acceptance job requires successful assembly
through the selected producer. For a full or development run, the final
job fails if assembly or acceptance failed or was skipped.
The [runtime IO client](../tests/native_runtime_suite.ouro) first checks
[4,840 binary string pairs](../tests/native_runtime_search.ouro) in both
execution modes. A byte-list search supplies the expected presence and
first offset for every input and pattern, including empty strings, NUL
and byte 255. It checks [byte-list reversal and concatenation](../tests/native_runtime_codes.ouro)
on short inputs and 320 two-byte chunks. It also checks the runtime JSON
decoder on a 600,000-byte string and verifies the error offset of a
Unicode escape that this single-byte decoder rejects. The client then
checks four programs and all 255 lines against the independent seed-one
expected outputs. The IO program starts
its own image to exercise child processes
with an empty search path. The Windows job runs the 159 interoperability
checks in 54 consecutive groups using one compiled program. Each process
has the standard runtime limits. The client checks every group's status,
stdout and stderr before accepting the complete, ordered output.
Running the generated program with no selector invokes the same 54
groups in order.

The sample job runs four shards concurrently with separate output paths.
Each checks 15 or 16 programs and builds six or seven of them. The Windows
launcher verifies the processor mask each worker inherits. Each mask
selects a different processor so that bounded child processes can run
concurrently even when they use the lowest allowed processor. The worker
tests valid and invalid selectors for both the original two-way split and
the four-way split. The [shard verifier](../tools/ci_gate/native_shard_summary.ouro)
checks all 61 results in their original inventory order. The job also requires
rejection of a changed image manifest and rechecks the restored inputs.
Native negative cases require exit 1, empty stdout, the expected source
code and phase, the matching file and declaration excerpt on stderr.
For three examples that invoke external commands, the job
[stages](../.github/scripts/native-sample-commands.ps1) the installed
MSYS2 `echo`, `sh`, supporting libraries and the tracked fixture script
in a separate MSYS2 tree. It runs the shell in `sample-commands/usr/bin`
with an empty PATH and requires the expected fixture output before
starting any shard. It records SHA-256 digests and checks
the originals and copies after execution. The search path stays empty.

The Windows API job checks all exported members and verifies the full
report digest against the reviewed inventory. To review a baseline change,
run `python3 -B scripts/api_baseline_regen.py --check --report _build/api.json`
on Linux and compare that report with the output of the native
`coil toolchain api --check --report _build/native-api.json` command.
The report includes the fragment paths and the added, changed and removed
member lists. The public check leaves all source inputs intact.

The Windows repository job checks the 13 build settings through
`coil config show`. It applies environment and command-line overrides, gives
the compiler a nonexistent name, and requires rejection of zero jobs and
the retired Dune option. It also checks the nine-key
`coil config show --native` view with invalid host environment settings
and requires rejection of the four host-only command options.

The [import suite](../tests/native_imports_suite.ouro) checks all 37 Anvil
cases and preserves the hosted expectations separately. The six cases with
a different native diagnostic format check the corresponding source code,
position and metadata. The [checker suite](../tests/native_check_manifest.ouro)
requires failure for all 60 negative cases. It checks 53 source diagnostics,
six metadata errors and one malformed import caught during source collection.
Both suites write the seed 1 inputs, the hosted and native manifests and the
per-batch reports. They select up to 29 cases per batch, check the selected
IDs, logs and exit codes, then recheck the inputs and executable hashes.
Each batch has one CPU slot, 3072 MiB and 300 seconds.

The [analyzer input client](../tests/native_analyze_inputs.ouro) checks
seven file read outcomes and runs both analyzers directly. It compares
28 drive cases and 22 base cases, including invalid arguments, Unicode
paths, overlapping scopes and selection of explicit inputs.
Another 18 checks exercise the public analyzer, the fixer and the
formatter. A finding that needs review must survive `fix --write`
without changing the original bytes. After the explicit edit, the
formatter and fixer must leave the file unchanged on a second pass
and the analyzer must report a clean result. The client verifies
the same six executable images before and after the checks.

The [provider client](../tests/native_analyze_provider.ouro) runs
the [report provider](../tools/analyze/bounded_report_main.ouro) with a
30-second limit, one CPU and 3072 MiB per child. It checks eleven invalid
requests, three stdin length mismatches and one report with 1002 findings.
The report draws its paths from the default analyzer selection. Development
builds compare that list with the hosted selector. The client records the
input bytes, both streams and one observation per case in
`_build/analyze_provider/`.

The [analyzer contracts client](../tests/native_analyze_contracts.ouro)
checks 52 golden outputs and 11 additional cases. Its 63 observations
cover the `contracts` profile with all families selected. It writes
`quality-shadow.json` with each case’s status, elapsed time and expected
and observed exit codes. The Windows job requires the current commit,
31 acceptances and 32 rejections. Core suites run separately.

The [Windows precision runner](../tests/native_precision_cores.ouro) launches
each of the eleven core executables with its original entry point. The
[ordered inventory](../tests/native_precision_core_model.ouro) binds 653
assertions to their positions and suite names. It includes both occurrences
of the trailing-comma formatting check. Keep these lists in sync when a
suite changes. Each Windows job verifies all twelve images against the
assembly receipt, requires an empty error stream and checks all digests
again after execution. Each child runs with one CPU, a 3072 MiB job limit
and a 300-second timeout. The hosted precision gate remains required.

The [Anvil kernel client](../tests/native_anvil_kernel_tests.ouro)
runs the 40 PR seeds separately on Windows. The
[acceptance job](../.github/scripts/native-anvil-kernel.ps1) locks all three
images, the receipt and the [seed plan](../quality/smith/seeds.json).
It checks the argument order, process results and coverage totals.
The [kernel inventory](../tests/native_anvil_kernel_inventory.ouro)
compares seven constructor groups, negative cases and the declared
external owners with the [strategy registry](../quality/smith/strategies.json).
The native client checks the observed features, negative kinds and
properties before a successful profile exits.
Each child has one CPU, a 20-second timeout, a 2048 MiB Windows job
limit and a 16 MiB cap per stream. The job fails on incomplete captures,
missing observations or findings. A separate [corpus check](../tools/ci_gate/native_anvil_corpus.ouro)
runs all 55 retained laws under the Anvil limits. It requires the complete
ordered output and rejects saved native recipes until their replay is
available. After reporting a failure the [native reducer](../tools/ci_gate/native_anvil_kernel_shrink.ouro)
tries smaller definition counts and depths, preserving the seed and
failure identity. The PR, kernel and nightly profiles allow 40, 60 and
200 trials respectively. The installed client writes each attempt and
the minimum under a fresh `_build/results/anvil-kernel-shrink-*` directory.
[Reducer tests](../tests/native_anvil_kernel_shrink_tests.ouro) cover
budget exhaustion, unrelated failures and missing captures. These
diagnostics do not replace the generator-bound replay recipe. Hosted
Anvil still produces the complete report.

To obtain the generator identity or replay a single
[kernel recipe](../tools/ci_gate/native_anvil_recipe.ouro), run the
client from an immutable checkout with a verified sibling
`ouro-compiler-smith.exe` and an empty `PATH`. Use a repository-relative
JSON file up to 64 KiB and a fresh output directory under `_build` with
existing parents.

```powershell
.\_build\bin\ouro-suite-anvil-kernel.exe --generator-hash --out _build/generator
.\_build\bin\ouro-suite-anvil-kernel.exe --replay-recipe _build/recipe.json --out _build/replay
```

The [generator fingerprint](../tools/ci_gate/native_anvil_generator.ouro)
includes the two complete native source closures, the Anvil Python
sources and the seed plan. The client reads these files as data.
It normalizes CRLF to LF and writes the ordered, NUL-delimited paths
and bytes to `generator.bin`. The first command prints the first 16
hexadecimal digits of SHA-256. The second checks that identity against
the recipe before starting the worker. Both Windows builds compare the
first PR seed with the original capture, check the full file hashes and
require rejection of a stale recipe. The development job also compares
the identity with the Python producer. The automatic corpus check still
rejects an unexpected saved recipe.

The [Anvil surface client](../tests/native_anvil_surface_tests.ouro)
prints the ordered PR cases with `--plan` and extracts eight groups of
source items with `--inventory`. Each item must have a strategy or a
documented exception, even before execution. Development builds compare
both outputs with the hosted reference. Run
`ouro-suite-anvil-surface.exe --report _build/ci/smith-pr/report.json`
from the repository root to check the recorded surface coverage against
the PR seed sequence, cases, declared strategies and exceptions.

The [recorded verdict](../tests/native_anvil_report.ouro) checks that the
layer counts, finding counts and pass flag agree with the recorded run.
Use `ouro-suite-anvil-surface.exe --verdict FILE` to print the same summary
line as Anvil. A consistent failed run prints a failure summary and exits
with status 1. A malformed or contradictory report exits with status 1
and writes a diagnostic to stderr. Focused runs may pass with advisory
gaps. Skips, abstentions, blocking gaps, findings and empty runs prevent
a pass. The PR `--report` command also checks this verdict.

Use `ouro-suite-anvil-surface.exe --profile-counts PROFILE FILE` for the
[recorded counts](../tests/native_anvil_profile_counts.ouro) of a full
`pr`, `kernel` or `nightly` report. The check requires a passing verdict
without gaps, the profile seeds and bounds, strategy completeness and
the expected kernel and retained law counts. It checks every surface
seed case for PR and nightly. It rejects saved native recipes until
their counts have a generator-bound replay. A pass covers these recorded
counts only. The validation and migration commands still verify source
and binary provenance, fingerprints, stage proofs and current fixtures.

For a prepared worker, `--bundle GATE SHA256 FILE` accepts `ouro-smith`
or `ouro-smith-nightly` and the selected tool archive digest. The
[bundle check](../tests/native_anvil_bundle.ouro) requires a passing
report, the complete ordered seed sequence and exactly one occurrence
of every expected surface seed ID. It emits the archive and case
digests used by the CI result. These commands inspect recorded data.
The producer and observer still own freshness, provenance, execution
of the individual checks and verification of the full fingerprint.

The [negative input generator](../tests/native_anvil_surface_negative.ouro)
prints 218 cases with `--negative-inputs`. It checks the full surface
layer of the [strategy registry](../quality/smith/strategies.json) against
the [native policy](../tests/native_anvil_surface_policy.ouro) and the
[diagnostic owners](../tests/native_anvil_surface_strategies.ouro).
The native templates must also match the
[diagnostic contract](../quality/smith/diagnostic_contract.json).
Development builds compare each
program, dependency list, target tool, fuel and diagnostic list with the
hosted PR generator. The [native runner](../tests/native_anvil_surface_run.ouro)
executes the 172 compiler cases with the [checker](../tests/native_anvil_surface_check.ouro)
and the 46 lint cases with the public lint command. Each child has its
own directory, one CPU, 20 seconds, 2048 MiB and 16 MiB per output stream.
A rejection requires exit code 1, an expected diagnostic and no checked
output. A missing lint companion fails the run. The two Windows jobs keep
the inputs, raw streams and per-case observations in `_build/anvil_check/`
and `_build/anvil_lint/`. The [observer](../.github/scripts/native-anvil-run.ps1)
checks each source and dependency byte for byte, the working directory,
fuel, ordered arguments, raw output and diagnostic against the case.
It also checks the nine saved compiler rejections. The hosted gate
still verifies provenance and strategy freshness independently and
determines the overall verdict.

In the development workflow the [seed report](../tests/native_anvil_seed_cases.ouro)
joins the check, lint and surface archives from the same run. Its
[observer](../.github/scripts/native-anvil-seed-cases.ps1) checks the
checkout, assembly receipt, 40 runtime builds and input hashes. With
an empty `PATH`, the native client checks 400 frontend calls, 160 checked
programs, 40 executions and all 218 rejections. It reconstructs the
258 ordered entries of `seed_cases` from the 40 seeds and their mutations.
The client treats recorded paths as data. It opens only local files at
the expected locations. The companion [coverage report](../tests/native_anvil_seed_coverage.ouro)
counts the features, mutation kinds and properties exercised by those
same seeds. The development job compares both reports with the PR
generator. Neither report counts saved cases or other recipes.

The separate [replay report](../tests/native_anvil_replay.ouro) checks
232 observations and 88 checked programs for 41 forms and 13 saved
regressions. The observer verifies the inputs and build records for
45 images. The native runner reads the captured results without executing
the archived programs. Its [coverage counts](../tests/native_anvil_replay_model.ouro)
include only the tested syntax and properties. For example, the saved
analyzer case covers `AVar`. It cannot establish coverage for the rest
of the analyzer expression generator. The [coverage merger](../tests/native_anvil_totals.ouro)
checks the owner and count of each analyzer feature and property before
combining sections. The observer compares the report with a separate
calculation from the form generator and regression files.
These reports exclude C emission and native compilation. The full Anvil
verdict stays separate.

Two [recipe reports](../tests/native_anvil_recipe_coverage.ouro) verify
the nine library and three frontend programs against the same Windows
archive. Each checks the source, runtime output and observation for every
program in the requested group. The observer checks the build records
and compares each report with the generator's counts. These groups add
runtime properties without increasing the seed or typed-check counts.

The [typed client](../tests/native_anvil_typed.ouro) checks the nine
library programs on one Windows runner and the three frontend programs
plus two saved recipes on another. It invokes `coil check` with fuel
999999 and an empty `PATH`. Each child gets one CPU, 2048 MiB and
900 seconds. The [live observer](../.github/scripts/native-anvil-typed.ps1)
locks the sources and checks all 14 command lines and raw outputs.
The [replay observer](../.github/scripts/native-anvil-typed-replay.ps1)
requires both archives from the same run and the exact sources used
for the runtime images. Only these separate invocations can add the
14 `accepts-typed-source` checks. Hosted C emission and compilation
remain independent.

The [runtime IO report](../tests/native_anvil_io_coverage.ouro) checks
both the typed check and the IO program. It verifies the source files,
arguments, limits, stdin bytes, clock window, 66 protocol values and
final files. The observer binds both images and the helper copy to
their build records. If the junction check leaves an empty directory,
the live observer records that result before artifact upload. Replay
requires this record even when the archive omits the directory. The
report credits 14 features and 71 properties. It excludes C emission,
native compilation, C helper compilation and junction creation.

The [editor report](../tests/native_anvil_editor_coverage.ouro) verifies
70 process records for 51 text tool cases and seven clean lint cases.
Replay checks the captured streams, inputs and final files. Only live
execution can inspect intermediate files before the formatter replaces
them. The observer compares the report with the counts from both recipes.

The [contract report](../tests/native_anvil_contract_coverage.ouro)
checks 16 manifest runs, the frontend depth check and the depth program's
execution. Ten manifest runs must produce ordered reports and six must
leave no output directory. The observer verifies the copied status tools
and the depth program's build record. These 18 observations contribute
30 properties and two features without adding any seed cases.

The [user test report](../tests/native_anvil_user_coverage.ouro)
requires all ten observations from the four user test phases. It checks
the two successful native builds and their exact program output before
crediting the direct runner, discovery, empty selection, literal path
and golden checks. The observer records the empty directory before
upload and checks hashes of all six final images. A timeout, missing
build or nested failure cannot earn partial credit. The report counts
two native builds and excludes the hosted shell entry points.

The [module report](../tests/native_anvil_module_coverage.ouro)
checks ten suffix commands, four cache phases and the two complete
checked programs from before and after the edit. The observer verifies
the two emitted C streams, reconstructs all four cache reports and
checks the seven cache artifacts. The 16 process records contribute
28 properties. Replay does not claim C compilation or execution of the
Python reference tool.

The [import report](../tests/native_anvil_import_coverage.ouro) checks
the two dependency lists and three checked programs from the import
recipe. It verifies both job counts for each command. The direct and
dotted paths must produce identical output, with the dependency first.
The local open and the alias must produce the same checked program
across one and four jobs. These five observations cover 13 properties.

After all thirteen reports match their expected hashes, the observer locks
their files and runs `ouro-suite-anvil-surface.exe --coverage`. The
[coverage check](../tests/native_anvil_totals.ouro) combines the counters
and checks the 258 seed IDs, the negative strategies, generator features
and source inventory against the PR registry. It rejects missing reports,
duplicate JSON keys and inconsistent counts. The hosted Anvil verdict
still owns checks that require independent compilers, the kernel run
and the report fingerprint.

The [saved checker regressions](../tests/native_anvil_regressions.ouro)
run separately with `ouro-suite-anvil-run.exe --regressions-check`.
The client checks the inventory of 13 saved recipes and replays the
nine compiler rejections in filename order. It reads each saved source,
checks the diagnostics and compiler settings against the corresponding
seed and runs the checker again in a fresh directory. It preserves all
nine observations under `_build/anvil_regressions_check/`. The development
runtime job covers the four saved programs that should succeed.

The [parity client](../tests/native_anvil_parity.ouro) checks 19 programs
from the first seed. Sixteen must produce a checked program and three must
fail without one. The client also runs 42 `coil eval` commands, including
two that must overlap. Each supervisor creates its own results directory
and [waits for its peer](../tests/native_directory_signal.ouro) before
starting its capture clock. The wait ends after 3000 polls, 10 ms apart.
Both commands keep their 60-second limit. The
[observer](../.github/scripts/native-anvil-parity.ps1) checks the arguments,
diagnostics and overlap of the two measured intervals.
The job retains the 61 process records under `_build/anvil_parity/`.
The [runtime comparison](../tests/native_anvil_parity_runtime.ouro)
also executes the 16 accepted cases as Windows programs. For the eight
import cases, the harness keeps the entry and intermediate files intact
and binds the leaf prelude to the shared runtime types. The observer
checks the order and bytes of these dependencies and compares the output
with the first seed's expected values. The job saves the inputs, images
and process records under `_build/anvil_parity_runtime/`. The hosted gate
still compares the wrapper and independent compiler stages.

The [parity report](../tests/native_anvil_parity_coverage.ouro) checks
these 77 observations against the first seed, including both eval
intervals and all 16 runtime builds. The two overlapping evaluations
count as one property. Only the live observer can inspect the initial
constructor source before the homonym test overwrites it. Replay credits
108 checks and 16 features. It counts only direct rejections and excludes
wrapper comparisons, stage checks, C emission and compilation.

The [documentation test](../tests/native_anvil_documentation.ouro) runs
the first PR seed through three separate calls to `ouro-doc.exe`. The
first call writes a page with 14 declarations and an index. The second
checks both files without changing them. After the test adds a declaration,
the third call must reject both stale files. Development builds compare
the source, Markdown, prose and signature to the independent
[reference generator](../scripts/ourosmith/surface/doc_contract.py).
The [Windows observer](../.github/scripts/native-anvil-documentation.ps1)
checks each argument, stream and memory reading. The workflow retains
the evidence under `_build/anvil_documentation/`.

The [clean lint cases](../tests/native_anvil_clean.ouro) run seven
independent lint commands with the seed-one inputs from the lint suite.
The client starts each command in its own directory with the main file
as the sole argument. Two cases need a local module. The development
workflow compares all nine source files with the Anvil generator.
The job keeps inputs and process observations in `_build/anvil_lint_clean/`.

The [import test](../tests/native_anvil_imports.ouro) checks the source
order for the entry file and its spelling with a dot component. It runs
the checker with both job settings at one and then at four. The two
runs and the example with a local open must produce identical checked
programs. The observer retains all five commands,
inputs and snapshots under `_build/anvil_import_modules/`.

The [module cache test](../tests/native_anvil_cache_run.ouro) checks a
two-module project with an empty cache, a warm cache, caching disabled
and a changed dependency. The [worker](../tests/native_anvil_cache_main.ouro)
uses the bytes of the reference cache script in the tool digest without
executing the script. The [observer](../.github/scripts/native-anvil-cache.ps1)
checks the keys, reports and checked programs across the four runs.
The job retains the results under `_build/anvil_module_cache/`.

The [manifest client](../tests/native_anvil_manifest.ouro) runs 16 cases
through the test driver and checks ten reports. Three cases place the
same driver beside a [status fixture](../tests/native_anvil_manifest_status.ouro)
to check how the driver handles unexpected exit codes. The
[observer](../.github/scripts/native-anvil-manifest.ps1) verifies those
copies and keeps them separate from the installed checker.

The [suffix client](../tests/native_anvil_module_run.ouro) checks ten
module suffixes against a [native worker](../tests/native_anvil_module_main.ouro).
It inspects the emitted C text and diagnostics without compiling or
running the C program. The [observer](../.github/scripts/native-anvil-suffixes.ps1)
keeps the input and process records in `_build/anvil_module_suffixes/`.

The [user test client](../tests/native_anvil_user_runner.ouro) builds
a passing and a failing program. It checks both outputs, runs the test
driver, and verifies discovery, an empty directory, a literal Unicode
file name and golden file failures. It keeps the original per-command
limits of 20, 120 or 180 seconds and records all ten observations under
`_build/anvil_user_runner/`.

The [text tools client](../tests/native_anvil_text.ouro) runs the
47 fixer cases in separate processes, including the five that need a
second module. For four formatter cases it compares the preview, the
original check, a second preview and the check after writing the first
preview. The [observer](../.github/scripts/native-anvil-text.ps1) checks
the 51 inputs and all 63 results under `_build/anvil_text/`.

The [missing golden test](../tests/native_anvil_missing_golden.ouro)
runs the formatter, fixer and documentation self-tests in separate
directories. Each has a readable source and no golden file. Each worker
must exit with code 1, name the missing file, report a path error and
print its failure marker without a success marker. The job preserves
the fixtures and raw streams under `_build/anvil_missing_golden/`.

The [language server case](../tests/native_anvil_lsp.ouro) sends eight
framed messages to `ouro-lsp.exe` for the first PR seed. The test checks
the handshake, empty diagnostics, hover text, definition location,
document symbols and shutdown. The [observer](../.github/scripts/native-anvil-lsp.ps1)
holds the server and its native snapshot checker open and checks both
wire streams. The job keeps the source, inputs, request and response
bytes and process record under `_build/anvil_lsp/`.

The [positive client](../tests/native_anvil_positive.ouro) generates all
40 PR programs, including their formatting and naming variants. Development
builds compare the complete inputs to the reference generator. Each case
uses four checker calls, five formatter calls and a clean lint run. The
client compares the checked programs byte for byte and keeps all 400
process observations under `_build/anvil_positive/`.

For development builds the [runtime client](../tests/native_anvil_runtime.ouro)
also renders those 40 expressions as executable Ouro programs. On Linux
the C-hosted producer compiles an independent rendering of each expression
with the standard runtime and a printer for `Nat`. Each build has one CPU,
20 seconds and 2048 MiB. On Windows the client regenerates the sources
with an empty PATH. The workflow compares the source bytes and ordered
arguments with the build records and holds the verified executables open.
The client starts each program in a fresh directory under the same time,
memory and CPU limits. Both observers require exact output including the
final LF, empty stderr and exit code zero. The job preserves the build
records and `_build/anvil_runtime/`. This exercises the native runtime
with a hosted producer. The existing hosted reference and the native
toolchain checks remain separate.

The development run also replays the four saved programs outside the
nine negative checker cases. The positive client generates the saved
inputs with `--saved-inputs` and runs them with `--saved`. The surface
runner uses `--recipe-inputs` and `--recipes` for the library programs.
The [saved expressions](../tests/native_anvil_saved.ouro)
cover an applied lambda with a match and a binding in a do expression.
The positive client runs ten frontend checks on the lambda and four
on the binding. Both programs must print the expected natural number.
The [two library programs](../tests/native_anvil_recipes.ouro) measure
an analyzer expression and reject a trailing comma in a JSON array.
Their builds use the 900-second library compilation limit. All four
executions keep the 20 second, 2048 MiB and one CPU limits. The
[observer](../.github/scripts/native-anvil-runtime.ps1) verifies the
ordered input graphs, build records and raw outputs under a single
receipt digest. The job retains `_build/anvil_saved/`,
`_build/anvil_saved_frontend/` and `_build/anvil_recipes/`.

The [standard library client](../tests/native_anvil_library.ouro)
generates nine programs for the first PR seed with `--library-inputs`.
Together they check 459 expressions for strings, paths, data structures,
cryptography, protocols, tables, helpers, workflows and the application
library. The cryptography program shares its [159 expected results](../tests/native_runtime_suite_crypto.ouro)
with the runtime suite. Each program builds under the 900 second library
limit. The client runs each complete binary with `--library` under the
same 20 second, 2048 MiB and one CPU limits. The development job keeps
the manifests, sources, executables and observations under
`_build/anvil_library/`.

The [frontend client](../tests/native_anvil_frontend.ouro) checks the
PR analyzer trees, line splitting and parser contract. It compares
183 analyzer tree results, 10 line cases and 40 parser results with the
outputs from three separate programs. The build records, source inputs
and process results cover each program separately.

The [backend depth test](../tests/native_anvil_depth.ouro) checks a
standalone program and runs its native counterpart. Both construct
and count a list of 10,001 elements with non-tail recursion. The
runtime harness imports the primitives it needs while retaining the
original list type, multiplication and recursive functions. The job
retains the results under `_build/anvil_depth/` and
`_build/anvil_depth_frontend/`.

The [runtime I/O client](../tests/native_anvil_io_runner.ouro) checks
argument boundaries, environment variables, a binary stream containing
NUL bytes, file effects and nested process results. The native run uses
a second Ouro program to echo arguments and return the requested status.
The host test keeps its C helper. The Windows observer compares both
input graphs, executable hashes and direct imports. It retains the raw
streams and the result of a separate source check with fuel 999999
under `_build/anvil_io/`.

For the first PR seed, the [forms client](../tests/native_anvil_form_runtime.ouro)
checks 41 standalone language examples. It runs the checker before and
after formatting, compares both snapshots and requires a second formatting
pass to produce the same bytes. Five examples pass their source as an
explicit unit. Only the named argument shorthand changes layout.
The runtime harness uses import aliases where a standalone example
declares a type already supplied by the runtime. It keeps the formatted
result expression intact. The development run compares the manifest
from `--forms-inputs` with the hosted generator and runs `--forms`
with the same limits as the 40 PR expressions. The job preserves all
164 frontend observations under `_build/anvil_forms_frontend/` and
the 41 runtime records under `_build/anvil_forms/`.

The [fixer case](../tests/native_anvil_fixer.ouro) exercises the first
PR seed with twelve frontend commands and one runtime program.
A dead binding needs review, so preview and `--write` must preserve the
source and the proposal must still block `--check`. The test then adds
an extra semicolon. It requires the parser to reject the file without
emitting a checked program. It writes the certified preview, checks the
new snapshot and verifies idempotence, a clean lint result and the exact
runtime output `S Z : Nat` followed by LF. The development job compares
the three source versions with the hosted recipe and binds the corrected
body to the executable. It retains the process records and both checked
programs in `_build/anvil_fixer_frontend/` and the executable and its
inputs and output in `_build/anvil_fixer/`.

The [tool report](../tests/native_anvil_tool_coverage.ouro) checks 20
observations from the fixer, documentation, language server and three
missing golden tests. Its 31 checks include both dirty fixer runs and
the two typed snapshots. The [fixer replay](../tests/native_anvil_fixer_coverage.ouro)
requires `review-after.ouro`, a copy read immediately after `--write`.
It rejects older archives missing this proof. The live test also checks
that the syntax rejection leaves no snapshot before the next write.
Artifact transport can omit empty result directories for the formatter
and fixer self-tests. The documentation output must remain complete.

On failure the [minimizer](../tests/native_anvil_minimize.ouro) tries
up to 40 [smaller inputs](../tests/native_anvil_shrink.ouro) from the
PR strategy in generator order. Each attempt starts in a new directory.
A replacement must reproduce the same property and failure class.
The client saves the smallest reproducer it found in
`shrink/finding.json` under the failing case and still exits with an
error. The hosted gate continues to compile and run the runtime reference
for each expression and to aggregate the complete Anvil report.

The [source law supervisor](../tests/native_source_laws.ouro) runs
11 child processes across the toolchain, release and pure sections
with an empty PATH. Each gets one CPU, 30 seconds,
3072 MiB and 16 MiB per output stream. Independent checks bind the
ordered output to the source files and the expected stream digests.
Each child leaves its arguments, working directory, status, elapsed
time, peak Job memory and raw streams under `_build/results/source-laws/`.

The `--machine` section asks the assembled native compiler to resolve
imports from each entry point. Eighteen programs must return 42 with exact
streams within 300 seconds each. They check machine arithmetic, typed
literals, static arrays, browser integer helpers, proof erasure, heap
accounting and immutable views. The [word tests](../tests/native_managed/source_machine_word_edges.ouro)
exercise carries and masked shifts. The [conversion tests](../tests/native_managed/source_conversion_bits.ouro)
cover the 81 ordered integer pairs for narrowing, extension and
reinterpretation. Separate probes check `USize` to `Maybe U32` at both
bounds and after allocation pressure. The [indirect call tests](../tests/native_managed/source_raw_fn_deferred.ouro)
check deferred actions and [exact output with embedded NUL](../tests/native_managed/source_raw_fn_stdio.ouro).

A thread test reports two pairs of
distinct workers with the same controller. A binary64 test runs the
[19 boundary cases](../tests/native_stage/binary64.golden) from the
[integer reference](../scripts/native_binary64_suite.py), then rejects
an incorrect sum and missing arguments. These last four executions have
30 seconds each. All images must retain their bytes. Only `kernel32.dll`
is allowed, plus `shell32.dll` for binary64 argument handling.

Five invalid programs cover nominal types, out-of-range literals,
unchecked division and mixed operator widths. Each must exit 1 during
compilation, leave no image and write the complete expected diagnostic
to stderr with empty stdout. Each compile gets 1800 seconds. All 47
processes have one CPU, 3072 MiB and 16 MiB per output stream.
The [Windows observer](../.github/scripts/native-machine-cases.ps1)
pins the diagnostic files and binary64 vectors by SHA-256 and checks
the image inventory, arguments, measurements and raw streams.

A separate `--stdin` invocation runs the [toolchain child](../tests/native_managed/toolchain_protocol_child.ouro)
on all 23 binary payloads from [the C reference suite](../scripts/fs_read_suite.py).
It reads two chunks of up to eight bytes with the same deferred action
and compares the output to the first 16 input bytes. A 24th process reads
the four header bytes individually and checks EOF. These cases use one
CPU, 10 seconds, 3072 MiB and a 16-byte cap on each output stream.
The [Windows observer](../.github/scripts/native-stdin-cases.ps1) checks
the raw inputs and outputs, command arguments, process status and
resource observations under `_build/results/source-laws/stdin/`.

The toolchain section covers 18 reader and 19 subprocess checks.
The Windows observer also passes `--startup` with `--toolchain`.
The supervisor checks Unicode in environment names and values and
distinguishes an empty variable from a missing one. In a private
temporary directory it runs a saved file creation action twice and
checks that the paths differ. It reuses the same copy action with
binary, empty and replacement content, then verifies cleanup.

The release section covers 71 model and 12 staging checks. It also
[compares every file and directory](../tests/native_release_tree.ouro)
in the completed and partially written release trees. The pure section
covers 149 CLI argument cases, 53 process capture results, 16 bounded
read laws and three cleanup faults. Each fault must print its own marker
and exit with code 73. The live process and disk probes remain separate.

The [disk supervisor](../tests/native_fs_bounded_run.ouro) checks 22
small cases and two reads of a 31 MiB plus one byte fixture. Windows
creates a symbolic link and holds an exclusive file handle during the
locked read. One Windows Job limits the entire tree to one CPU and
3072 MiB for 300 seconds. Each child also has a 30 second limit. The large
cases allow exactly 32505857 bytes of stdout. Other streams keep the
16 MiB limit. The supervisor records raw streams and a partial report
after each attempt under `_build/results/source-laws/bounded/`. A failed
or incomplete report fails the job. The Windows step independently
checks the ordered arguments, input hashes, exit codes and streams.
The artifact records the symbolic link and target before and after the
run and omits the link itself. The assembly receipt
binds the tested images to the current run and its selected producer.

The [read status runner](../tests/native_fs_status.ouro) starts 14 separate
processes. It checks empty and missing files, invalid and Unicode paths,
exclusive locks, deferred actions, checked failures and two complete 8 MiB
reads before and after the lock refusals. Windows verifies raw
streams, process limits and the locked input. Reports go to
`_build/results/source-laws/status/`. The development producer must also
reject three read status and eight process fixtures with the expected
lowering diagnostics and no image. The separate n1-host checks still
verify which cases require a managed fallback diagnostic.

The [raw read driver](../tests/native_managed/source_file_read_raw.ouro)
covers 18 cases including the original Windows argument boundaries
and empty, Unicode and malformed paths. The
[live runner](../tests/native_fs_live.ouro) checks existence and directory
queries in separate processes because each malformed path terminates
the native process with code 73. The C self-test has its own 16-case
contract. The development job runs the native cases and keeps the C
checks separate. Seven additional runs exercise absolute analyzer scopes
against the family list printed by the same driver. A failed scope must
produce a diagnostic without a completion banner. Windows holds the input
open exclusively for the locked read and checks its contents before and
after releasing the handle.

The [projection client](../tests/native_analyze_projection.ouro) checks
18 import and 38 API header cases on LF and CRLF inputs. It compares
the staged bytes and exported signatures, including fingerprints and
errors for invalid declarations.

The [aggregation client](../tests/native_analyze_aggregation.ouro) checks
the native drive executor in 42 cases with controlled worker responses.
It verifies the order and arguments of 86 capture calls, the resulting
streams and reports, and rejection of changed files even when their size
stays the same. The Windows job records the traces in
`_build/analyze_aggregation/`. The provider and public CLI run separately.

The [strict project client](../tests/native_analyze_project.ouro) runs
`ouro-analyze.exe --strict` from the repository root for the precision
suite’s `project_no_fp` case. It compares all selected sources and the API
baseline before and after the command. The public analyzer runs the local,
format and architecture passes with a 120-second and 500 MiB limit per
base worker. The Windows job keeps the source list, sibling digests,
streams and observation in `_build/analyze_project/`.

The [production runner](../tests/native_analyze_production.ouro) checks
the strict and all-family selections on Windows. The
[acceptance job](../.github/scripts/native-analyze-production.ps1) locks
the policy, executable files, receipt and source files during the sweeps.
Development builds compare the ordered paths and SHA-256 digests with
the hosted selector on the same revision. The `accepted-tools-production`
artifact retains the input list, report and both sets of streams.
The nightly and manual hosted production gates remain required.

The `retained-native` profile launches the [retained compiler tests](../tests/compiler_retained_tests.ouro)
and requires the 55 result lines in order, the final marker, exit zero
and an empty error stream. It verifies the [kernel budgets](../quality/kernel_budgets.json)
before and after execution. The supervised child must finish within
500 ms. This direct PE run leaves the separate hosted cache checks in
force. Repository gate profiles also require the expected report path,
profile and ordered checks on stdout and reject unexpected stderr.

The [repository controls](../tests/native_repo_controls.ouro) exercise
seven small checkouts and seven test manifest cases using the native
repository gate and test runner directly. They check report contents,
diagnostics, refusal of invalid selections and the four executable images.

The [ergonomics suite](../tests/native_ergonomics.ouro) checks 482 language
and record examples in 35 batches. It reads the checked-in cases, constructs
the remaining forms and assigns eight units of the 29-unit batch budget to
each case that imports standard IO. Five selections contain multiple
standard IO cases. The runner executes their cases individually in
manifest order after verifying that each full ID selects exactly one case.
It records the original 35 selections in `selectors.tsv` and the resulting
44 invocations in `invocations.tsv`. Each child has 300 seconds, 3072 MiB
and one worker. The runner checks both plans after execution and requires
all case IDs in order and the matching final count.

The [Shed tests](../tests/native_shed_tests.ouro) cover report coverage,
diagnostics and SARIF. The Windows job also runs the public command on the
same files with one and two partitions, compares both reports byte for byte
and rejects aliased output paths. The
[package tests](../tests/native_release_package_tests.ouro) check release
layouts for both platforms, compressed inputs, compiler wrappers, report
checksums and changed contents. The
[archive CLI tests](../tests/native_release_package_cli_tests.ouro)
check ten command forms and produce matching archives for source, Windows
and Linux inputs. The Windows job tests those archives through the public
commands and rejects mismatched platforms, formats and report contents.

The [packaging tests](../tests/native_release_pack_tests.ouro)
build eight small archives from fixed inputs. They use stored DEFLATE
blocks for ZIP and gzip, plain TAR and raw blocks for Zstandard.
[Zstandard tests](../tests/native_zstd_tests.ouro) also cover compressed
package comparisons, table reuse and rejections. Windows acceptance
cross-checks the compressed Linux and Windows fixtures against the ZIP
files and checks that raw-only commands still reject compressed blocks.
The public archive checker compares the contents against a separate
source tree and compiler fixtures. The job repeats the build in another
directory, compares all bytes and rejects reuse of an existing directory.
The job also creates both platform pairs through `coil toolchain archive
pack-pair` and compares each file with the fixture writer before running
`verify-pair` on the results. The small compiler fixtures contain test data
only.

The [bundle tests](../tests/native_release_bundle_tests.ouro) create
synthetic archive pairs for all five release platforms. The job computes
the expected digest independently and exercises `coil toolchain release archives`
on the complete fixture and on copies with modified inventory, checksums
and metadata. The placeholder binaries are data for the archive reader.
They provide no evidence of a platform build or release.

The [admission tests](../tests/native_release_admission_tests.ouro) and
[Windows checks](../.github/scripts/native-admission.ps1) replay Full and
snapshot observations through the native command. They exercise stale
attempts, incomplete job listings and failed Kernel steps with local data.
The external observer remains responsible for GitHub provenance and freshness.
The [platform checks](../.github/scripts/native-release-platform.ps1)
exercise the five supported release host records and reject mismatched
hosts, dirty checkouts and changed observations. These synthetic fixtures
do not establish package behavior on the five hosts.
The [assembly checks](../.github/scripts/native-assembly.ps1) build local
directories from five synthetic platform records. They compare repeated
Full results and reject changed inputs before accepting a staged bundle.

The [quickstart client](../tests/native_quickstart.ouro) checks IO and
effects, evaluates the natural-number example through `coil eval` and runs
the demo tests. Nine variants exercise the sample's own definitions.
The [evaluation tests](../tests/native_eval_laws.ouro) cover argument
handling, imported terms, result printing and rejection of invalid input.

The [structural report verifier](../tools/structural/report.ouro) checks
the rule inventory, source coverage, classifications and counts. It
derives fixture ownership from the analyzer, quality, semantic and lexical
manifests. Generated boundaries require matching stage0 hashes. Development
builds generate the full report on Linux and recheck it against Git on
Windows. The Windows verifier replays the lexical fixtures with the
[native extractor](../tools/structural/symbols.ouro). It removes each
reported exemption in memory, then [reconstructs the exemptions](../tools/structural/classification_inputs.ouro)
from the files that own them.

The native tests include [three exception rules](../tools/structural/python_fallback.ouro)
and [literal boolean conditions](../tools/structural/python_branches.ouro)
for Python. A [source reader](../tools/structural/python_control.ouro)
extracts conditionals, exception handlers and calls from UTF-8 bytes.
The [scope reader](../tools/structural/python_owners.ouro) identifies
module functions, direct methods, test methods and the module body.
These [four checks](../tools/structural/python_control_file.ouro)
take a path and source text. They sort and deduplicate the affected
call names. [Thirty-seven checks](../tests/native_structural_python_control_tests.ouro)
cover source positions, continuations, nested suites, f-strings,
indirect calls and malformed input. [Twenty-six more](../tests/native_structural_python_owner_tests.ouro)
exercise scope and declaration errors. The reader does not validate
the full Python grammar or preserve the order of every nested call.
The [binding reader](../tools/structural/python_bindings.ouro) resolves
module declarations, assignments and import aliases for the structural
fingerprint tests. The last binding of a name wins. An imported member
uses the neighboring module only when its path is in the supplied source
map. Substituting a representative keeps the original dependency.
[The binding tests](../tests/native_structural_python_binding_tests.ouro)
exercise local names, aliases, shadowing and unsupported syntax.
The [scanner](../tools/structural/python_scan.ouro) tracks nested f-string
fields, including calls and assignments inside format specifications.
It ignores escaped braces and literal text. It rejects unsupported
named Unicode escapes inside nested strings.
Given a normalized Python declaration and its operations, the
[metric projector](../tools/structural/python_projection.ouro) computes
fingerprints and records the original dependencies. The
[resolver](../tools/structural/python_convergence.ouro) refreshes affected
declarations until the representatives stop changing. The
[projection tests](../tests/native_structural_python_projection_tests.ouro)
and [resolution tests](../tests/native_structural_python_convergence_tests.ouro)
cover duplicate keys, cyclic dependencies, substitutions and refusals.
The [function normalizer](../tools/structural/python_normalization.ouro)
takes a supplied syntax tree for a synchronous or asynchronous function.
It computes local names, operations, references, calls and wrapper status.
[Seven checks](../tests/native_structural_python_normalization_tests.ouro)
cover name binding, nested scopes, traversal order and invalid nodes.
The [module analysis](../tools/structural/python_module.ouro) checks
source locations and projects functions, methods, configuration settings
and the module body into the same declaration order as the reference.
The [primary expression parser](../tools/structural/python_primary.ouro)
takes a complete token sequence and returns a tree with start and end
lines. It handles ASCII names in load context, supported constants,
parentheses, attributes, lists, tuples, indices, slices, dictionaries, sets
and calls with positional arguments, keywords and unpacking.
[Twenty-two tests](../tests/native_structural_python_primary_tests.ouro)
cover traversal order, source ranges and refusals.
The [expression parser](../tools/structural/python_expression.ouro)
uses those same primary expressions with unary, binary and boolean
operators, comparisons and conditional expressions. It preserves
parentheses around nested boolean expressions and comparison chains.
[Nine checks](../tests/native_structural_python_named_tests.ouro)
cover assignment expressions in conditions and delimited items. Their
targets must be names. The parser rejects assignments inside formatted
string fields and requires parentheses in comprehension elements.
The [formatted string parser](../tools/structural/python_formatted.ouro)
uses the scanner's field boundaries to parse nested expressions, escaped
braces and conversions. Adjacent strings share a single sequence of
text and replacement fields. For debug fields such as `f"{x=}"`, the
parser preserves the label and surrounding spaces. It accepts plain
single-line format specifications and rejects nested specifications,
mixed bytes and text, and debug labels with a hash character.
[Thirty-four tests](../tests/native_structural_python_expression_tests.ouro)
check precedence, associativity, missing operands, starred items and
the structure and line ranges of formatted strings.
The [comprehension parser](../tools/structural/python_generators.ouro)
keeps generator expressions, list, set and dictionary comprehensions
distinct. It preserves the order of nested loops and filters, including
asynchronous loops. [Fifteen tests](../tests/native_structural_python_generator_tests.ouro)
cover nested unpacking, invalid targets and ambiguous call arguments.
The [simple statement parser](../tools/structural/python_statement.ouro)
takes a single tokenized statement. It handles expressions, assignments,
annotations, augmented assignments, assertions, exceptions and control
transfers. It also distinguishes scope declarations, deletion, standalone
`yield` and `yield from`. [Assignment and deletion targets](../tools/structural/python_targets.ouro)
preserve load context on the base of an attribute or a subscript
and on each index. [Sixteen tests](../tests/native_structural_python_statement_tests.ouro)
cover these contexts, unpacking, line ranges and malformed statements.
The [import parser](../tools/structural/python_import_statement.ouro)
handles dotted paths, relative imports and aliases. [Eight tests](../tests/native_structural_python_import_tests.ouro)
check locations and reject malformed paths and member lists.
The [module parser](../tools/structural/python_module_parse.ouro) groups
statements by indentation and separates inline suites at semicolons.
It attaches `elif` and `else` to the corresponding conditional or loop.
[Exception handlers](../tools/structural/python_try.ouro) preserve the
order and ranges of handlers, `else` and `finally` blocks. The
[context manager parser](../tools/structural/python_with.ouro) distinguishes
a list of managers from a tuple expression and assigns store context
to each `as` target. [Seventeen tests](../tests/native_structural_python_suite_tests.ouro)
cover nested suites, invalid clause order, inline bodies, asynchronous
loops and context managers, imports and projection into module symbols.
The parser leaves validation of control transfers to the enclosing scope.
The [pattern parser](../tools/structural/python_match.ouro) recognizes
`case` only at the direct child indentation of a `match` statement.
[Seven checks](../tests/native_structural_python_match_tests.ouro)
cover guards, sequences, alternatives, positional class patterns and
invalid clauses. Mapping patterns, keyword class patterns and explicit
`as` aliases remain unsupported.
The [parameter parser](../tools/structural/python_parameters.ouro)
separates positional and keyword parameters, defaults and annotations.
The [lambda parser](../tools/structural/python_lambda.ouro) shares
the [parameter ordering rules](../tools/structural/python_parameter_list.ouro)
and keeps defaults separate from the surrounding call or tuple.
[Sixteen tests](../tests/native_structural_python_parameter_tests.ouro)
check order, spans, invalid signatures and lambda precedence. The [definition parser](../tools/structural/python_definition.ouro)
builds class and function nodes, including asynchronous definitions
and decorators. [Seven tests](../tests/native_structural_python_definition_tests.ouro)
check method order, nested declarations, malformed headers and decorators.
The parser rejects unsupported syntax such as type parameter lists
and unparenthesized lambda annotations. The hosted repository check remains required.
The [token reader](../tools/structural/python_tokens.ouro) uses each
word's UTF-8 byte range to distinguish adjacent punctuation from
separated symbols. It combines operators and decimal literals, keeps
quoted strings intact and preserves the original statement inventory.
[Eight checks](../tests/native_structural_python_tokens_tests.ouro)
cover offsets, line endings, adjacency, unsupported numeric spellings
and the limit of 200 nested delimiters, including replacement fields.
The [number reader](../tools/structural/python_number.ouro) converts a
single unsigned Python token to its AST number spelling. It handles
decimal, binary, octal and hexadecimal integers and a bounded subset of
decimal floats. Tokens can have at most 256 bytes. For nonzero floats
the reader accepts up to 15 significant digits and limits the explicit
and normalized decimal exponents to magnitudes of 99. [Eight checks](../tests/native_structural_python_number_tests.ouro)
cover digit separators, radix conversion, notation and rejection.
The [literal decoder](../tools/structural/python_quoted.ouro) joins plain
string and byte tokens. It preserves surrogate escapes as code points.
[Nine tests](../tests/native_structural_python_quoted_tests.ouro) cover
these values, malformed tokens and rejection of formatted strings and
named Unicode escapes.
The [comment scanner](../tools/structural/python_comments.ouro) keeps
byte offsets and character columns. It rejects ambiguous comments after
a bare carriage return. The [reference analysis](../tools/structural/python_references.ouro)
uses names and attributes from the supplied tree and checks which
declaration owns each annotation.
[Eighteen tests](../tests/native_structural_python_module_tests.ouro)
cover ordering, positions, references, classification and refusal.
The [source reader](../tools/structural/python_source.ouro) derives
references and configuration calls from one parsed file. Each function
owns its complete subtree. The module owns the remaining top-level
statements outside classes and functions.
[Five source checks](../tests/native_structural_surface_tests.ouro)
cover nested defaults, repeated calls, argument positions and refusals.

The [project analyzer](../tools/structural/python_project.ouro) accepts
a list of paths and source strings. It orders the paths and rejects
duplicates before resolving [module bindings](../tools/structural/python_ast_bindings.ouro)
against that inventory. The [Python work analysis](../tools/structural/python_work_analysis.ouro)
locates advisory findings using the same parsed tree, source and comments.
The analyzer combines these with the lexical findings, resolves owners,
merges repeated evidence and computes the report counts after classification.
Unsupported syntax or ambiguous source locations stop the analysis.
[Binding tests](../tests/native_structural_python_ast_binding_tests.ouro),
[work tests](../tests/native_structural_python_work_analysis_tests.ouro)
and [project tests](../tests/native_structural_python_project_tests.ouro)
cover these operations and their rejection paths. Supplied projects have
no repository fixture exclusions.

For repository inputs, `st_inventory_project` checks the ordered paths
against the full set of supplied files. It recomputes both generated
source hashes and derives [fixture boundaries](../tools/structural/project_boundaries.ouro)
from the manifests. A negative lexical fixture must fail to lex. Source
files and the same six text formats as the hosted scan contribute name
references. Other files, including binary archives, contribute only their
paths to the inventory digest. The mandatory hosted check still reads
the Git checkout and validates the production report.

The [native checkout reader](../tools/structural/checkout.ouro) runs
Git twice and compares the second inventory and every input byte
against the first snapshot. An untracked file counts even if it is
omitted from release packages. For the two generated C files, the
[release digest reader](../tools/native_release_digest.ouro) computes
SHA-256 using Windows CNG. It compares every byte with the snapshot
while the file handle denies writes and deletion. The checkout and its
parent directories must stay immutable. The [scan command](../tools/structural/scan.ouro)
publishes the full report under `_build` and runs the existing report
verifier before returning success. The [Windows test](../.github/scripts/native-structural-scan.ps1)
compares all three reports from a small Git project against the hosted
reference, including an untracked Python file with two blocking findings.
It also changes one byte of a generated file and requires an incomplete
report with a digest error. A [separate Windows job](../.github/scripts/native-structural-checkout.ps1)
runs the native scanner on the complete checkout and reopens its report
through the verifier. Development builds also compare the full report
byte for byte with the hosted report from the same commit. The hosted
repository gate stays in place.

The [structural report suite](../tests/native_structural_report_tests.ouro)
checks 676 ordered results. These include 25 groups covering 146 distinct
scanner inputs and 15 additional token and ownership checks.
The [Python projection](../tools/structural/python_projection.ouro) preserves
isolated surrogate escapes in string literals and distinguishes them from
literal backslashes. It checks the original tuple byte for byte after
decoding. Identifiers and report JSON still require Unicode scalars.
Run the same executable with `--runtime-sources` from the checkout root
to test the
[platform-specific declarations](../tests/native_structural_scan_io.ouro)
in `runtime/ouro_io.c` and `runtime/ouro_io_selftest.c`. Both files
must be readable and contain the required symbols.

The [replay](../tools/structural/python_control_replay.ouro) scans all
production Python sources in the checked Git inventory, including files
with no reported findings. It merges repeated evidence and compares the
four rules in report order. Each file must fit within 1 MiB and remain
identical on a second read. The hosted check still runs Python's independent
AST analysis, marker classification and blocking suite.

The [quality laws](../tests/native_quality_suite.ouro)
run the five checked input, diagnostic and semantic programs.
The [session reader](../tests/native_quality_session.ouro) checks all seven
frames before the ordered list of semantic test results.

The Windows firewall job runs the [Clippy grade suite](../tests/native_clippy_grade.ouro)
through `coil shed`. It checks strict and release suppression policy, 114
negative fixtures, 153 clean cases and the project warning mode. The runner
requires all 117 expected rule matches, verifies the complete JSON and SARIF
reports against stdout and checks that the inputs are unchanged. The job
archives the four output files for each of the eleven invocations.
The same job checks 12 frontend failures, 15 source policy cases and
three invalid source selections in a separate workspace.

Two Windows jobs cover the rest of the grade fixtures in parallel.
The [precision client](../tests/native_clippy_precision.ouro) starts a new
structural worker for each of 270 semantic cases, six alias cases and five
runtime import cases. The job checks four reports and 562 output streams.
The [argument and registry client](../tests/native_clippy_closed_run.ouro)
checks eight malformed command lines and 53 registry and output cases.
It isolates the registry under a private root, exercises 16 mutations and
requires the worker to reject a finding with an unregistered rule.
Both jobs check their binaries against the assembly receipt and retain
their reports and output streams under `_build/results`.

Both Windows builds record 18 Clippy phases across four jobs.
The [native collector](../tests/native_clippy_summary.ouro) checks
each journal against the revision, tool receipt and fixture manifest.
Missing or corrupt journals fail the check. The `clippy-grade-summary`
artifact contains the journals, `suite.json` and `timings.json`. Durations
measure individual phases inside each job. Several phases run concurrently.

Both Windows builds run the [Clippy probes](../tests/native_clippy_probes.ouro)
against 44 structural fixtures and the grade invariants. Each job checks the
ordered proof groups, contracts, resources, lifetime, precision and
process status results. The runner saves both streams for all 20 commands
under `_build/clippy-probes`. Its `semantic-laws.json` records the command,
status, elapsed time and peak Windows Job memory for each of the 17 law
runs. The [hosted suite](../scripts/clippy_grade_suite.py) still checks
the production scans and report policies.

The [strict suite](../tests/native_strict_suite.ouro) compares the selected
files before and after the release scan and checks the reported counts,
findings, SARIF results and migration text. The
[lint suite](../tests/native_lint_suite.ouro) checks individual diagnostics,
ordered batches, sessions and transitive imports. The
[syntax suite](../tests/native_syntax_suite.ouro) exercises profiles,
literals, input selection and edits. Its
[Windows observer](../.github/scripts/native-quality.ps1) checks rejection
of directory junctions and verifies NTFS attributes and alternate data
streams across a write, check and repeated write.

The [production lint runner](../tests/native_lint_production.ouro)
uses the same [shard selection](../tools/lint_shard.ouro) as the lint
driver. It captures the sample app's transitive imports, installs its
registry packages in a fresh directory and checks the lock and installed
files. The [Windows observer](../.github/scripts/native-production-lint.ps1)
compares all four `--list` results with an independent directory walk.
Eight Windows jobs also run `--production-slice N/128 --out _build/NEW_DIR`
for 16 selections each. They split each quarter into 32 disjoint parts in
inventory order and [run four workers](../.github/scripts/native-production-batch.ps1)
at a time on distinct CPUs. Each worker subdivides its selection into
one child per source, up to 128 children. Larger selections distribute
the remaining sources cyclically. Every child invokes `coil lint --deny`
on the full roots with both `--shard` and `--subshard`. After the last
child the worker rediscovers the inventory. The observer checks each
child's selected paths, status and both output streams, the whole slice
and the five installed package sources. Each lint invocation retains
its 900 second, 3072 MiB and one CPU limits. The four hosted production
lint jobs continue to check all three diagnostic families.

For the Anvil user test and the syntax suite, the workflow
[samples child processes](../.github/scripts/native-client-timing.ps1)
and saves up to 1 MiB per suite in `_build/results/*-process-timing.jsonl`.
Use the recorded wall time, CPU time, peak working set and processor
affinity to investigate timeouts. Samples may miss short processes.
The last observed counters give lower bounds. These logs have no effect
on the verdict or the Windows Job limits.

The [hygiene checks](../tools/native_hygiene.ouro) cover 24 source and
routing checks in the full repository. The hosted release check also
verifies the generated files.
The host gate continues to execute the real packer self-test.
The [Git inventory](../tools/native_release_sources.ouro) runs the supplied
Git program directly and rejects unsafe paths, missing documents, unmerged
entries and filesystem indirection. The package generator and its self-tests
remain separate checks.

On Windows the [selection test](../tests/native_release_selection.ouro)
checks both tracked and untracked files in a temporary Git repository.
The [observer](../.github/scripts/native-release-selection.ps1) replaces
a tracked file's parent with a junction. Inventory, ZIP and TAR.GZ checks
must reject that parent, and the public packer must refuse to create either
a package or a staging directory. The observer restores the directory
and repeats the successful checks.

The separate probes compile and run the tool policy suites with N3. The
[external observer](../.github/scripts/native-platform.ps1) measures
blocking sleep, action reuse and conversion limits, and exercises WinHTTP
against a local IPv4 listener. Up to four compiler processes build the
eight HTTP probes in separate directories. The observer waits for all
builds, rechecks the images and runs the HTTP cases in their declared
order. It records binary streams, image hashes, request bodies and marker
times. All HTTP traffic stays on `127.0.0.1`. The client checks that
`http_post` preserves status 207 and 418 and their binary bodies, returns
empty headers and distinguishes an HTTP error from a transport failure.
A refused connection and a rejected header must return status zero with
an empty body and a nonempty reason. The rejected header must produce
the same reason as the underlying primitive without sending a request.
Both Windows producers also build the [native PE import test](../tests/native_platform_imports.ouro).
Before running any service probe the observer locks its image. The test
compares every imported DLL and symbol with the expected set and must
reject the other service's set. The compiler runs in the checkout.
Each service invocation uses a fresh empty directory, the two Windows
directory variables and an empty PATH. The observer checks that the
directory stays empty and retains the inspector receipt separately.
Clearing PATH cannot establish host isolation. These runs cover individual
contracts and leave the full PR and release checks in force.

Use Windows x86-64 and a shell that can execute PE images. Follow the
[standalone build commands](tooling.md#standalone-native-tools) and put
the candidates in one directory. The [candidate observer](../scripts/native_suite_tools.py)
checks these files for each suite.

| Suite | Required sibling images |
| --- | --- |
| LSP | `coil.exe`, `ouro-fmt.exe`, `ouro-lsp.exe`, `ouro-native-build.exe` |
| Packages | `coil.exe`, `ouro-pkg.exe`, `ouro-native-build.exe` |
| User tests and compiler checking | `coil.exe`, `ouro-test.exe`, `ouro-native-build.exe` |
| Samples | `coil.exe`, `ouro-test.exe`, `ouro-native-build.exe` |

Use fresh output directories. Each suite creates `native-candidates.json`
exclusively and refuses to overwrite a previous snapshot.

```sh
LSP_SUITE_OUT=_build/native-tool-tests/lsp sh scripts/lsp_suite.sh --native-tools _build/native
PKG_SUITE_OUT=_build/native-tool-tests/pkg sh scripts/pkg_suite.sh --native-tools _build/native
TEST_SUITE_OUT=_build/native-tool-tests/test sh scripts/test_suite.sh --native-tools _build/native
SAMPLES_SUITE_OUT=_build/native-tool-tests/samples sh scripts/samples_suite.sh --native-tools _build/native
```

Pass `--native-tools DIR` first. Sample shard options and `--compiler-checking`
follow it. The separate `--native-build-collection` C harness rejects this
option. Each invocation checks the required sibling images, PE format and
system imports, records their SHA-256 hashes in `native-candidates.json`, and checks
that those images remain unchanged at completion. Missing or invalid native
candidates fail without a C fallback. Retain the direct-PE build receipts with
source and producer hashes beside this execution evidence; the candidate
snapshot alone does not establish how the images were built.

The launchers still use shell/Python for fixture preparation and observation.
The default C build selection remains available separately, and its results
must identify that backend. A generated-C candidate cannot exercise bounded
native capture. Hosted C-host suites set `OURO_TEST_CHECK` /
`OURO_HOSTED_COMPILER_WRAPPER` to `scripts/ouro1.sh` (and `OURO_TEST_BUILD` to
`scripts/build_tool.sh`) so test, LSP, package, sample, and Anvil tool
processes invoke the current compiler without a Windows `coil.exe` sibling.
These invocations supply evidence for the retained suites. Native bootstrap and
full PR validation have separate requirements.

Run the hash and binary String crypto regressions separately with the provisioned
direct-PE test runner and its `coil.exe` sibling:

```powershell
.\_build\native\ouro-test.exe --out _build/ci/crypto-native tests/quality_crypto_native_regressions.ouro
```

This root includes the hash laws from `tests/native_crypto_hash_laws.ouro` and
embedded NUL cases. The shared compiler fixture catalog registers the bounded
stream state and error laws. Runtime IO checks a separate set of 159 SHA-256,
HMAC and stream observations against their exact golden output on the C host.

## Hosted profile composition

Full runs every `nightly` group on Linux and Windows, plus the site and editor
checks in a pinned Docker image. To inspect the current group inventory, run
`python3 scripts/ci_gate.py --profile nightly --list-groups`. The nightly
profile runs `language-speed-simplicity` and `fix` in separate jobs. The manual
profile runs both in `checks`.
The PR, nightly and manual profiles isolate parity and syntax quality in their respective
checks groups, with the existing gate commands and per-program limits.

In Full, the `trust` job runs stage-loop fixpoint/drift and then the nightly Anvil
corpus in the same checkout. Full also runs the PR corpus (seeds 1–40) in
`smith-pr` on both hosts and runs the harness self-tests in `smith-selftest`.
Scheduled Full also runs kernel hardening on Apple Silicon and Intel macOS.
These jobs report separately from the Linux and Windows release-admission
manifest.

The local PR `smith` group runs the same blocking self-tests before its generated
profile. Hosted PRs run the self-tests in `fast-host` when that group is
selected. Other CI events run them in `host-smith`. In the hosted
`PR (smith)` job for a pull request with exactly two
CPU slots, `ouro-smith` reserves 6144 MiB when that much memory is available
after headroom. This allows two native tool builds at 3072 MiB each. With
4096 to 6143 MiB available it reserves 4096 MiB. With three or more slots,
Smith can reserve up to 3072 MiB per slot when the budget fits two native
builds and all C workers. Hosted pull requests use the same upper bound for
`analyze-precision` when two builds fit. Both reservations stay within the
available memory after headroom.

Smith starts the fix checker and structural analyzer early so their
dependents can start as soon as possible. In Smith and analyzer precision
runs, the formatter and fixer can build concurrently after the checker
finishes. Both hold a shared lock on the prepared checker and independently
verify its receipt. Writers still need an exclusive lock.
On Linux pull requests, Smith
can also [schedule a large recipe alongside ordinary ones](ouro_smith.md#scheduling-and-memory-measurements).
The parser contract and analyzer line scanner still run one at a time.

The hosted `kernel-extra` Anvil gate reserves 4096 MiB with two slots and
at least that much memory.
A smaller or unknown budget uses the ordinary scheduling policy. The one-slot
minimum is 3072 MiB. Child processes keep their existing limits.

`Paths` writes `_build/ci/plan.json` and uploads it as
`ci-plan-<run-id>-<attempt>`. The plan identifies the tested commit, selected
jobs, gates and compiler fixtures, and records the reasons for omitted work.
When the wildcard download returns a single loose `ci-summary.json`, Kernel
uses its job and attempt to request the artifact by name from the same run.
Only the named download enters report verification. A missing artifact fails the job.

For each scoped check, its job's `planned_commands` entry contains the exact
argument list. For `lint-changed-fast` this includes every selected production file.

Fast groups run the CI routing self-test and selected host checks independently
of the shared compiler. Groups in `quick-firewall` can start as soon as
`Host compiler` is ready. For each of `test`, `collector`, `repo-gate`, `lint`
and `analyzer-drive`, two or more consumer groups select one producer.
The lint archive includes the linter and its three companions. Production lint
shards keep their own package and lint bundle. Before memory measurements,
the budget suite verifies shared copies of the collector, analyzer driver and
repository gate. The measured install cases still run. Each prepared validation job
waits only for the producers in its plan. A group that needs `test` and
`collector` can start even when `repo-gate` is still running. Before installing
each tool, the job verifies its archive digest, host, compiler receipt and inputs.

When portable checks are selected, `fast-host` checks Python syntax on Linux.
`PR (checker)` verifies the imported compiler with the build driver and runs
`kernel_hardening_suite.py`. Its report is in the `checker-Linux` artifact.

The portable job starts after `Paths`. It builds or verifies `ouro1` with its
[macOS bootstrap cache](#caches) and runs the same hardening suite. Branch
pushes use `macos-26-intel`. In public repositories they also run
`macos-latest` on ARM64 in parallel. Each runner publishes separate reports
and can warm its own historical cache.

For macOS, pull requests, merge groups and manual runs use ARM64 only. A PR
checks for a verified compiler from the same PR before looking for
[historical stages](#historical-bootstrap).

When the plan selects `Windows`, that job verifies MinGW GCC 16.1.0, restores
or builds the Windows compiler, then runs `sh scripts/windows_targeted.sh`.
The C build of `ouro-native-build.exe` uses the job's CPU and memory allocation.
Its Windows Job Object limits total process-tree commit. The report records
`PeakJobMemoryUsed` in MiB, which can include a denied allocation. A standalone
run without a complete allocation uses one C worker.

The suite checks native binary64 and its DLL ABI, U64 boundaries shared with
the browser fixture, and partial application in the U64 C runtime. The process
tests cover parallel execution and U32 success, launch failure and join failure.
The [Win64 ABI probe](../scripts/win32_file_layout.py) compares record
layouts with the Windows SDK and calls a C DLL with structures and unions
by value. The suite also builds the [Win64 application DLL](architecture.md#win64-application-apis)
and runs native tests for SIMD, atomic operations, thread joins and a
DirectX 12 offscreen clear on WARP. Each program must return zero and
produce its complete report.
The [kernel artifact test](../scripts/windows_kernel_artifact.py) uses the
same producer to check [kernel images](tooling.md#windows-x64-kernel-image)
as data. It requires no WDK or driver installation.
Each run writes its reports under `_build/ci/windows-targeted/run.*`.

macOS keeps the inherited Python stack when the host CPython build rejects
`setrlimit(RLIMIT_STACK)`. Darwin also rejects finite `RLIMIT_AS` (EINVAL);
POSIX children on Linux still apply a sticky AS cap when the host allows it,
and fall back to a soft-only cap when a lowered hard value is rejected.

The hosted `Compiler kernel` job runs `--profile kernel-extra`, which owns
the `ouro-smith-kernel` gate. A runner self-test checks that PR and kernel-extra
together cover every gate in the standalone kernel profile without duplicating
kernel-extra gates.

The `Kernel` check runs after all CI branches, including failed ones. It
matches the plan digest and tested SHA, the expected GitHub job results,
and the exact job, gate and fixture IDs reported for each group. It checks the
published matrices against the gate registry, native shard inventory and tool
demand. Each report must name its planned GitHub job and logical group. A missing,
duplicate, failed, cancelled or skipped required result blocks the aggregate.
On a partial rerun, the verifier selects the latest available group report
within that run and checks its attempt, plan and compiler identity.
On a failed push to `main`, the `Kernel` summary identifies failed gates and
their logs when matching reports are available.

The [branch protection configuration](../scripts/apply_github_settings.py)
requests an up-to-date branch and the `Kernel` check from GitHub Actions
(app ID `15368`). The recorded ruleset is `main protection` (ID `22976202`).
Check the repository settings for its current status. The workflow also
handles `merge_group` events.

### Affected PR checks

`Paths` compares the PR base with GitHub's tested merge commit. For a merge
group, it uses the group's base and tested SHA. A push to `main` or `master`
uses the event's `before` and tested SHA. A NUL-delimited Git diff with rename
detection disabled includes both names of a renamed file.

With a known diff, ordinary PRs select affected suites and fixtures. Changed
production files receive language lint. Push and merge-group CI also check
the style family on those files. Affected analyzer and lint rules select
their blocking fixtures. Shared compiler, runtime, ABI and
bootstrap changes select broader compiler and trust checks according to their
scope. Changes to stage inputs can select the stage-loop fixpoint and generated
drift gate directly. Platform checks follow their own input routes.

Use the plan's `profile` and `selection_reason` to distinguish these cases.

| Plan | Selection |
| --- | --- |
| `fast` | All selected Linux groups can run without the shared host compiler. Check `selection_flags` for other jobs. |
| `targeted` | The known diff selects work that needs the shared compiler. |
| `expanded-pr` | An unclassified input or an uncertain fixture dependency widens coverage to all sixteen compiler shards, hardening, bounded compiler depth and semantic lint contracts. An unavailable tested diff also selects Windows, portable hardening, site, editor, bootstrap evidence, full cache parity and stage comparison. |
| `complete-critical` | Manual **CI** dispatch requests `--full`. It includes nightly Anvil, all four production lint shards, both lint fixture phases and extended analyzer precision. |

The planner treats a missing revision, failed Git command, timeout, empty
diff, invalid path or oversized diff as unavailable. When the tested path list
exceeds 32,768 characters in its JSON encoding, the expanded PR also runs all
production lint shards, both lint fixture phases, extended analyzer precision,
all analyzer contracts and parity smoke. The shards cover changed sources.
The selection key distinguishes this route from an empty diff without sending
the oversized list to workers. Nightly Anvil still requires manual CI dispatch.
If only the source-head diff is unavailable, the tested diff still selects groups and
dependency review is required. The separate [Full workflow](#hosted-workflows)
provides release evidence for the candidate commit.

The compiler-free `docs-text` gate and CI runner self-test run in `fast-host`
when every change is an eligible prose edit. This route accepts existing
regular Markdown files at the repository root or under `docs/`. The planner
compares the base and tested blobs and checks that code blocks, embedded
HTML and example markers are unchanged. Added, deleted or renamed files,
unsupported Markdown, generated API pages, `docs/ci.md` and release
documentation use their regular routes. A mixed diff combines the checks for
its affected paths. Look for `selection_flags.docs_text` in the plan.

Edits to `tools/fmt.ouro`, `tools/fix/main.ouro` or `tools/analyze/main.ouro`
select the corresponding suite and suites that exercise that entry point. They
keep scoped lint, affected compiler fixture shards and the shared Anvil
regression. Shared tool modules retain the broader route. If the diff also
changes runtime or other platform-sensitive inputs, it still selects their
platform jobs.

### Reproduce a PR plan

Use a checkout at the tested merge commit with the base and source head in
its Git history. Set `BASE_SHA`, `TESTED_SHA` and `PR_HEAD_SHA` to the full
commit IDs. The planner checks that `TESTED_SHA` resolves to `HEAD`.
Set `GITHUB_EVENT_NAME=pull_request` on the first command so the planner
combines PR groups and selects the PR lint families. The second command
models a manual CI dispatch on the same commit. Both commands write plans
without running the gates.

```sh
GITHUB_EVENT_NAME=pull_request python3 scripts/ci_gate.py --select-paths \
  --base "$BASE_SHA" --head "$TESTED_SHA" --pr-head "$PR_HEAD_SHA" \
  --plan-out _build/ci/targeted-plan.json
GITHUB_EVENT_NAME=workflow_dispatch python3 scripts/ci_gate.py --select-paths \
  --base "$TESTED_SHA" --head "$TESTED_SHA" --full \
  --plan-out _build/ci/broad-plan.json
```

Compare `required_jobs`, `selected_gate_ids` and `selected_fixture_ids`.
Use `selection_flags`, `not_applicable_jobs` and `not_applicable_gates` to
explain omissions. Check each scoped gate's arguments in the owning job's
`planned_commands`. If routing omits a required gate, restore the broader
route and run CI for the affected SHA. `Kernel` requires verified GitHub results.

The [native CLI](tooling.md#native-repository-checks) compares the plan's
job assignments with the original Paths outputs. Pass
`--github-output _build/ci/paths.txt` to **one** of the planning commands
above with a fresh output file. For the targeted plan, run the following
command with the Windows tools from the same commit.

```sh
coil toolchain check --verify-plan-coverage \
  _build/ci/targeted-plan.json _build/ci/paths.txt "$TESTED_SHA"
```

To list or run a complete compiler, sample or production lint group
locally, pass the same plan, Paths output and tested SHA to
[`coil toolchain check --run-plan-group`](tooling.md#native-repository-checks).
The [Windows check](../.github/scripts/native-plan-group.ps1) compares the
last compiler shard with its exact fixture path and the first production
lint shard with its required worker command. It rejects a stale SHA,
unselected and unsupported groups, conflicting matrix flags, extra
selectors, duplicate switches and unsafe output paths. A refused test
environment override must leave
only the checked selection and the original inputs. Hosted planning,
report verification and Kernel remain required.

The [coverage calculation](../tools/ci_gate/coverage.ouro) derives each
selected compiler shard's ordered fixtures from the native test inventory.
It checks job, gate and fixture IDs, including services outside the matrices.
It also compares `workflow_jobs` with the [PR job registry](../tools/ci_gate/workflow_jobs.ouro).
This list includes every job Kernel waits for, even when the plan skips it.
The [digest check](../tools/ci_gate/coverage_digest.ouro) compares the SHA-256
of the complete plan with `plan_digest` from Paths. It sorts object keys,
preserves array order and uses compact, ASCII-escaped JSON without a final
newline. Plan numbers must be nonnegative integers. The client also checks
that both copies of `selection_key` match and use lowercase hexadecimal.
It validates the format of the policy and inventory digests, requires an
explicit base SHA or JSON null and rejects a blank selection reason.
The planner remains responsible for computing those digests from the checkout.

Use trusted Paths outputs from the same run. The client relies on the
planner's routing decision and checkout. Workers recompute the selection
key. Kernel still verifies the plan digest, tool requirements, provenance
and execution results.

To check the results that GitHub presents to Kernel, save its
`toJSON(needs)` object as UTF-8 JSON. Use the same tested commit and plan.

```sh
coil toolchain check --verify-workflow-results \
  _build/ci/targeted-plan.json _build/ci/needs.json "$TESTED_SHA"
```

The [native results check](../tools/ci_gate/coverage_results.ouro)
requires the complete job inventory, `success` for selected jobs and
`skipped` for the rest. It checks Paths outputs, the plan digest, matrix
assignments, selection flags and compiler key. It compares each selected
Anvil profile with its [ordered case list](../tools/ci_gate/native_anvil_surface_plan.ouro).
A digest of sorted case IDs alone cannot detect a change in execution
order. Both omission maps must be present. An omitted job or gate cannot
also appear in the selection, and each reason must contain at least one
non-whitespace character. The [shard test client](../tests/native_shard_summary_tests.ouro)
retains the same three verification switches. The development job passes
it a complete plan and synthetic job results.

Both Windows routes also [exercise the public CLI](../.github/scripts/native-plan-cli.ps1)
on a synthetic plan for `compiler-16`. The test checks the selected fixture,
the matching gate report and the complete workflow job list. A stale SHA,
a skipped job, an omitted fixture, a future report, an invalid attempt,
an oversized input, a path outside the checkout or extra arguments must
fail. The test compares both streams
byte for byte and checks that all inputs remain unchanged.

To check the downloaded gate reports too, supply the directory from
Kernel's artifact download, the run ID and the current attempt number.
Use the tested merge commit for a PR.

```sh
coil toolchain check --verify-report-coverage \
  _build/ci/targeted-plan.json _build/ci/needs.json _build/ci/results \
  "$TESTED_SHA" "$GITHUB_RUN_ID" "$GITHUB_RUN_ATTEMPT"
```

The [attempt selector](../tools/ci_gate/coverage_attempts.ouro) accepts
only `ci-result-ATTEMPT-JOB` directories for planned jobs with gates.
It takes the latest attempt for each job, including earlier successes
after a partial rerun. A future attempt, missing job or invalid latest
report fails the check. Each selected directory must contain exactly
one regular `ci-summary.json` file.

The [report verifier](../tools/ci_gate/coverage_reports.ouro) checks job
ownership, build identity, gate results, ordered fixtures and scoped
commands against the supplied inputs. It also checks which jobs require
each prepared tool family and compares artifact hashes. A successful
run prints `CI_REPORT_COVERAGE_OK` with report, gate and fixture counts.

The client also checks three kinds of evidence in the summaries.

- [Quality cases](../tools/ci_gate/coverage_quality.ouro) must cover the
  selected analyzer families, cores and contract cases or the required
  lint suite. Each named case needs matching expected and observed exit
  codes and a nonnegative duration.
- [Kernel probes](../tools/ci_gate/coverage_evidence.ouro) must have the
  operation and depth pairs from the native probe plan in order. A full
  run includes a separate list of contract cases. The client also checks
  registered lint, analyzer and kernel commands against their scopes.
- [Policy receipts](../tools/ci_gate/coverage_policy.ouro) must identify
  the parent inventory report in the same job. The receipt binds the
  selected attempt, run, commit, plan and parent digest. A direct policy
  check without that parent must use its own repository gate command.

The hosted [results verifier](../scripts/ci_results.py) remains required
to establish provenance and to derive the selection and commands from
the event and checkout. Summaries alone cannot establish the contents of
the original binaries or raw probe reports.

### Shared tools and compiler budgets

For a prepared-tool rollback, set the Actions repository variable
`OURO_CI_PREPARED_TOOLS` to `disabled` before producing a new plan. The
planner records this mode and routes the same gates and fixtures to build
their tools locally.

When a PR plan selects at least two production lint shards and tool sharing
is enabled, one Linux job prepares `ouro-lint`, its three companions and
`ouro-pkg`. Each selected shard verifies the archive digest, run, producer
attempt, tested commit, compiler and native receipts before it accepts the
tools. Its gate report records the archive digest. Other compiler groups can
start as soon as their own prerequisites finish. A single selected shard
prepares its tools in its own job.

The default mode, `with-smith`, shares the surface tools when manual CI selects
both Anvil profiles. After the host compiler is ready, Prepare Anvil tools
builds the seven tools and their companions while a separate Linux job runs
the stage-loop fixpoint and generated drift checks. Each profile checks the
archive digest, workflow origin, host compiler, source manifests and native
build receipts before running the tools. Nightly Anvil also requires the fresh
stage-loop binary to match its tool producer.

The gate report records the consumed archive digest. A failed verification fails the gate.

Prepared Anvil can start the PR profile as soon as the tools are ready.
Nightly Anvil also waits for the fixpoint producer. The producer hands off
the final executable and the passing drift report with the stage result.
Nightly Anvil checks the producer digest, workflow, attempt, tested commit,
plan, stage input signature and verified host compiler before installing the
stage for parity checks. A partial rerun can use the successful producer
from an earlier attempt of the same run.
The `smith-tool-build-<run-id>-<attempt>` artifact contains the schedule and
`tool-fingerprints.json`. To check whether any of the seven tools and its
companions had identical build inputs across two runs, compare their saved files.
The report distinguishes build keys, binary hashes and missing evidence.

```sh
python3 scripts/ci_prepared_tools.py compare-smith "$BASELINE_FINGERPRINTS" "$CURRENT_FINGERPRINTS"
```

Set `OURO_CI_PREPARED_TOOLS=enabled` to build Anvil tools in each profile. With
local tool preparation, the manual `trust` job runs the fresh fixpoint and
the Anvil nightly profile in the same checkout. For a comparison with
`with-smith`, use the same tested commit and cache state. Measure elapsed time
from host compiler completion to the end of the nightly profile, including
queue time and artifact transfers.

For each selected surface profile, the PR plan lists generated seed and
mutation IDs under `smith_surface_seed_cases`. In the Anvil report the
matching counts are under `summary.layers.surface.coverage.seed_cases`.
Recipes, forms and retained corpus have their own coverage checks.

Hosted compiler builds select a worker budget before calculating their keys.
The default `auto` uses the CPU and memory available to the job on Linux,
macOS and Windows. Full validation and Release toolchain builds use the same
selection. A parent allocation and the scheduler ceiling still apply.

On macOS, `vm_stat` reports overlapping sets of reclaimable pages. The
selector adds the largest count to the number of free pages. Without a parent
allocation, `auto` takes up to three more samples at one-second intervals if
the first positive budget limits the usable CPU slots.

With a numeric job cap, it only retries a positive budget below the 3072 MiB
bootstrap minimum. The selector reports the samples and uses the latest available measurement.
The PR workflow also accepts the repository variable `OURO_PR_JOBS` as a
lower cap. The budget step reports the CPU slots and MiB shared by children.

### Group selection by changed path

For `pull_request` runs, `checks-language-tools` runs the selected
`language-speed-simplicity`, `fmt`, and `fix` gates in registry order in one
checkout so they can reuse prepared tools. The other selected `checks` gates
run in a separate job. If the selection calls for `strict-quality-firewall`
and `syntax-quality-firewall`, the selected `syntax-quality-firewall` gate runs
the full release scan once. In hosted PRs, `checks-quality` joins `checks` when
both are selected. A strict-only selection runs `strict-quality-firewall` in
`checks`. Local runs without path routing use their registered groups and run
separate release scans when both
quality gates are selected.

The pull request matrix joins selected `runtime-io` and `frontend-security`
groups to `tests` when `tests` is selected, including in the broad automatic
fallback. The combined job runs each selected gate on the verified host
compiler and reports each result separately. Parity and compiler shards keep
their own jobs. The local `--profile pr --group tests` runs `ergonomics`,
`imports`, `test`, `compiler-boundary`, `runtime-io`, and `frontend-security`
together.

Before a selected host compiler build, `Paths` runs
`python3 scripts/pack_frontend.py --selftest`. A core plan that needs the
compiler also runs `python3 scripts/clippy_import_gap.py --self-test`.
`fast-host` installs Ruff or ShellCheck when the plan selects its respective
gate.

The `browser-js` gate runs the offline JavaScript tests with Node.js 22
or newer. The `browser-build-unit` gate runs the offline Python suite for
the Wasm builder, package locks, extension artifact verification and Firefox
workspace cleanup.
The local PR `checks` group includes both gates.

The `direct_matrix` output lists groups assigned to `quick-firewall` with
no shared tool producer. A separate `stage_fixpoint_matrix` selects the
fixpoint producer when Anvil tools are shared. Each `prepared_*_matrix`
groups consumers that need the same producers. These jobs restore the suite
cache and download, verify and install the compiler.

The following inputs have mapped consumers in `scripts/ci_gate.py`.

| Changed area | Additional checks |
| --- | --- |
| Diff confined to supported Markdown prose | Compiler-free `docs-text` in `fast-host` |
| Embedded examples and generated API reference | Documentation generation and native repository checks for the affected docs |
| Site and editor | The affected build, checks and tests. Shared Biome configuration selects both jobs |
| Formatter, fixer and analyzer implementations | Formatter, fixer, affected analyzer precision, memory budgets, LSP and integration tests |
| Package manager | Package suite, user tests, memory budgets and release packaging |
| LSP implementation | LSP protocol, memory budgets and Anvil |
| Documentation generator | Documentation, memory budgets and Anvil. The shared document model also selects LSP. |
| Browser JavaScript and HTML, extension packager and measurement tool | Browser JavaScript tests in `fast-host` |
| Browser Wasm builder, package lock reader, extension artifact verification and measurement, Chromium and Firefox runners and their tests | Browser build unit tests in `fast-host`, Python syntax and lint, host-bound inventory and structural quality |
| Loopback smoke runner | Python syntax and lint, host-bound inventory and structural quality |
| Registered suite fixtures and launchers | Their consuming suites, including analyzer precision, C static analysis, memory budgets or structural quality as applicable |
| GitHub issue forms, Dependabot configuration, PR template and review ownership | Project policy and documentation checks |
| License | Project policy, documentation and release packaging |
| Full workflow | CI runner self-tests, workflow policy, documentation, API baseline and build configuration checks |
| Pages workflow | CI runner self-tests, workflow policy, documentation examples and Site |
| Release workflow, release categories, packaging script and release documentation | Release packaging self-tests and metadata validation |
| PR workflow, CI runner and CI documentation | Routing and consumer self-tests, repository policy and compiler configuration |
| Anvil provenance collector | Source, binary and stage-receipt regression tests in the CI runner self-test |
| Anvil surface regression records | Replay through the PR Anvil profile |
| Kernel hardening budgets and baseline | Kernel hardening on Linux and macOS. The budgets also select kernel-extra and the host-bound inventory. |
| `tools/repo_gate/compiler_boundary_main.ouro` | Kernel hardening on Linux and macOS, plus kernel-extra |
| Memory budgets and baseline | Memory budget suite. The baseline also selects the host-bound inventory. |
| API fingerprint fragments under `quality/api_surface/` | Regenerate and compare the public API baseline |
| Native host inventories | Host-bound inventory and delegated native repository policy checks |
| Native repository checks and policy | Host-bound inventory, native policy checks, user tests and compiler-boundary checks |
| Strict debt manifest | Strict firewall and structural quality checks |
| Compiler, native runtime and system standard library | Compiler fixtures, checker hardening, frontend security, runtime IO and `parity-smoke`. Platform jobs follow the affected inputs |
| Bootstrap, stage0 and generated artifact inputs | Stage-loop fixpoint, generated drift, and the full parity and cache parity suites |

Mapped tool implementations run the syntax and strict quality firewalls,
structural quality and documentation examples. Each implementation also runs
the integration suites that exercise it. Changed production Ouro sources select
`lint-changed-fast` on a known diff. A change confined to `.shellcheckrc` selects ShellCheck,
and a change confined to `quality/ruff.toml` selects Ruff.
Unclassified inputs widen the route. Changes to shared compiler, runtime and
standard-library inputs can select kernel-extra.

Edits to `README.md` in `samples/demo`, `samples/examples`, `samples/tutorial`,
`samples/scientific` or `samples/bioinformatics` select `docs-examples` and
`structural-quality`. In hosted CI, `fast-host` owns `structural-quality`.

Sample shards derive from the runnable and check-only cases in
`tools/test/sample_cases.ouro`. A registered `.stdin` or `.golden` companion
selects every shard that consumes it. For a registered sample source the
planner follows transitive imports and includes other known suite consumers.
The sample launcher compares the router's expected cases and execution modes
with the native test runner's listing for each shard. A mismatch fails the suite.
Missing files, unsupported inventory entries or an unmapped consumer widen
the automatic route.
`tests/workflow_stdlib_tests.golden` selects its assigned sample shard when
the registered workflow fixture is its sole owner. Ambiguous ownership or
another consumer widens the route.

An explicitly mapped compiler fixture or support file selects its owning shard
and any additional consumers. For narrowed routes, the planner follows
transitive imports from the canonical compiler fixture inventory. It checks the
build system's import count against the existing source tokenizer and accounts
for sibling golden files and sources read as fixture data. An unreadable
dependency, unsupported import layout or inventory shape selects the broader
compiler route. New tool families use this route until their consumers are mapped.

### Validate the selected jobs

`Paths` publishes the changed paths, dynamic matrices, a selection key and
the digest of the full plan. A routed gate runner recomputes the selection
from its checkout and requires a matching key. Invalid JSON, an empty
selected group or disagreement with the producer fails the run. The
`Kernel` aggregate requires every selected job to succeed. Require this
aggregate in branch protection because the matrix names vary by change.

On a push to `main`, a cancelled Portable job makes the
`Report Portable cancellation` job eligible to run. The report marks the
cancellation as a failure when its runner starts.

The GitHub job summary lists selected groups and gates. Skipped CI jobs show
their base names. GitHub appends the matrix group or Portable runner to the
names of jobs that run. Runner availability determines start times.

Full creates a job for each selected group and OS.
The hosted `fast-host` group and combined PR groups finish their selected
checks after a failure and record every blocking failure in `ci-summary.json`.
Other routed PR matrix groups use `--fail-fast` and record unexecuted gates
as `not_run`.

On pull requests the runner emits an error annotation after the
summary for each blocking failure. Full and ordinary local profiles gather all
failures. A new CI run can cancel an obsolete run on the
same PR or ref. Full uses a separate concurrency group with cancellation disabled.
The already-compressed PR compiler archive uploads with `compression-level: 0`
and requests 30 days of retention, subject to repository policy.

GitHub references: [dynamic matrices](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/run-job-variations),
[required checks and skipped workflows](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks),
and [artifact compression](https://github.com/actions/upload-artifact#altering-compressions-level-speed-v-size).

### Compiler parity

`parity-smoke` runs `sh scripts/parity_suite.sh --smoke` for ordinary compiler
routes. It compares the host wrapper and direct compiler on two import
fixtures. Both paths must accept the fixture with spaces in its path and reject
the bad import with the expected diagnostic. Changes to the host dispatcher,
compiler backend or bootstrap, an unavailable diff, manual CI and Full
select the complete parity suite. It
requires acceptance on both paths for its positive programs, including
`compiler/extract.ouro`. Generated negative compiler cases retain their exact
diagnostic contracts in Anvil.

## Compiler fixtures and shards

Find a fixture by its repository-relative path in the assignment printed by
`--fixture-plan`. This reads the inventory without building the test runner.
For example, the `compiler-checking-1` gate corresponds to the `compiler-1`
group and `--shard=1/16`. The launcher can build tools even with `--list`.

```sh
python3 -B scripts/compiler_shards.py --fixture-plan
sh scripts/test_suite.sh --compiler-checking --list --shard=1/16
sh scripts/test_suite.sh --compiler-checking --shard=1/16
```

List all fixtures or run the complete suite with the same launcher.

```sh
sh scripts/test_suite.sh --compiler-checking --list
sh scripts/test_suite.sh --compiler-checking
```

The Ouro-native `suite-native` profile calls this complete suite separately
from the user tests. For resource limits and log locations, see
[compiler and sample scheduling](#compiler-and-sample-scheduling).

Changes to the compiler implementation select all sixteen `compiler-checking-1`
through `compiler-checking-16` gates. A fixture-only PR can select its owning
shard. Nightly, manual and `kernel` profiles run every shard.

The fixture inventory is in `tools/test/suites.ouro`; it checks, builds, and
executes the compiler laws, constructor-closure laws, native x86-64 encoding, MIR,
PE, lowering, GC metadata, liveness assertions, and related runner regressions.
Support-only fixture modules are checked through their imports. These assertions currently execute
through the transitional C bootstrap; they do not run the emitted Windows
executables.

A failed checker process cannot pass by printing `CHECK_OK`. Missing C tools and
any check, build, or assertion failure block this suite; it does not require
OCaml. The property executable runs its scoped and typed domains in sequential
children when both are requested, using the existing native/hosted test-process boundary.

The hosted suite provides `OURO_TEST_CHECK` and an outer process-tree budget. The default
retains all 400 + 400 cases, 12 fixed shapes, every-reference mutations and its
six-line report. Child failure or incomplete coverage cannot produce the
combined success report. This isolates the transitional C host's arenas without
changing checker laws or memory budgets. Bounded capture adds
53 pure API laws alongside the 18 compiler binding and 9 primitive registry
laws. These check byte preservation, tagged failures, exact child status,
limit validation, and primitive identity; they do not prove Windows Job
enforcement or descendant cleanup.

### Register a compiler fixture

Add each `tests/compiler_*_tests.ouro` and each `*_tests.ouro` under
`tests/compiler/` to `compiler_check_suite_fixtures` in
[`tools/test/suites.ouro`](../tools/test/suites.ouro). This list also selects
the [checker diagnostic fixtures](../tests/compiler/diagnostics/). Keep a
unique name and path for every row and leave `tests/source_span_tests.ouro`
last. The Python planner requires a literal list of `MkSuiteFixture` rows
with expected status `Z` and `SuiteGoldenNone` or `SuiteGoldenRequired`.

The native-lowering fixture runs each assertion in a separate process to bound
the transitional C host's compiler heap. It retains the full case inventory,
rejects duplicate names, and requires each child's exact output and zero status.

Each invocation verifies that the sixteen shards cover every fixture exactly
once and have unique fixture names and paths. The first fifteen shards contain
the remaining fixtures in round-robin order and differ in size by at most one;
the sixteenth runs `source_spans` alone so its cost is separate. Missing,
duplicated, unknown, or malformed selections fail. Omitting
`--shard` runs the full inventory. Each hosted shard has its own output directory
and retains the same checker, build, execution, and failure requirements.

The [source-span fixture](../tests/source_span_tests.ouro) and its
[preprocessor](../tests/source_span_prepare.ouro) have separate import
closures. The runner checks and builds both entries, saving the second
entry's logs as `source_spans.prepare.check` and `source_spans.prepare.build`.
Each check and build keeps the 1800-second native limit. The same 300-second
limit covers the entire test process tree, including preprocessing.
The fixture binds its [arguments and file checks](../tests/source_span_host.ouro)
and [process capture](../tests/source_span_process.ouro) to the existing
runtime operations and their checked Windows providers. The preprocessor
checks the file kind and read status. The parent checks each child status,
both streams and the progress file. Windows also exercises missing files,
directories and out-of-range partitions.
The [wire format](../tests/source_span_wire.ouro) quotes NUL and percent
bytes so the C stream writer can carry the full source. The reader checks
the requested case or path, the encoding and the original byte count.
One child per repository file shares its expanded bytes, parse tree and
token index across partitions. Each partition still reparses the assigned
expressions and checks their byte slices. The runner requires the complete
[transcript](../tests/source_span_tests.golden) with 128 passing rows and
31 summaries. Windows also checks the exact bytes and empty standard error.
A missing companion or partition fails the fixture.
For an explicit `coil test` invocation, the runner recognizes this fixture
by its filename and the first line `-- Test companion source_span_prepare.ouro`.
A file with the same name and no marker runs normally.

### Compare shard layouts

Calculate a candidate order from completed native timings. Set
`SHARDS_JSON` to the `shards.json` from one complete local run on the current
checkout, or pass the sixteen hosted `shard.json` files from one run, attempt,
revision and plan.

```sh
python3 scripts/compiler_shards.py --balance-reports "$SHARDS_JSON"
python3 scripts/compiler_shards.py --compare-shards "$SHARDS_JSON"
```

The candidate balances measured preparation and execution time and uses
per-fixture peak RSS samples when coverage is complete. For equal loads it
prefers fixtures with shared imports. It retains each shard's capacity and the
dedicated `source_spans` shard. Review the candidate before updating the native
inventory. `--compare-shards` uses one cohort for the registered layout and
balanced layouts of 8, 12 and 16 shards. The p95 and maximum sum fixture work
within a shard. The two-worker RSS estimate sums its two largest sampled peaks.
Queue time, runner setup and overlap during prewarming require separate
measurements.

Scheduled Full summarizes the current and candidate layouts when all sixteen
Linux compiler shards provide receipts for the same attempt, revision, plan
and compiler. A failure in another group still fails Full. Its job summary
includes the download command for the matching archives.

For offline collection, keep each `ci-summary.json` in its artifact directory
under `RESULTS_DIR`. The collector recognizes `full-result-<attempt>-linux-compiler-<N>`
for Full and `ci-result-<attempt>-compiler-<N>` for CI. Use one run and a
fresh output path. With fewer than sixteen receipts, the offline command can
report that the profile is unavailable and exit zero without creating a file.
Run the comparison on the tested revision only after the collector writes
the new profile.

```sh
python3 scripts/compiler_shards.py --collect-results "$RESULTS_DIR" --out profile.json
python3 scripts/compiler_shards.py --compare-shards profile.json
```

### Interpret fixture timings

The collected profile preserves each fixture's prewarm, check, build and
execution times in nanoseconds when available. Older receipts contain only
preparation and execution. Check and build intervals end at their native log
writes. Execution includes golden comparison when present. Per-fixture
prewarm work can overlap. Use the shard's `prewarm_s` for elapsed prewarm
time. If preparation stops early, a passing native run can still report
check, build and execution times in `native_fixture_costs`. The profile
collector requires complete preparation evidence for every shard.

The supervisor compares the log filesystem clock with a monotonic clock at
the start, every 30 seconds and at the end. A marker write that takes more
than 20 ms triggers retries within a one-second window. Adjacent samples
must be at most 60 seconds apart and agree within their measurement windows
plus one 20 ms timestamp tick. An invalid interval leaves fixture timings
unavailable. Check `timing_error` for the cause. The shard verdict still
depends on the runner's exit status and exact ordered output.

### Profile repeated preprocessing

To measure repeated preprocessing, pass fixture roots and an existing compiler.
Each root gets a separate checked invocation with its ordered imports. The report
counts repeated visits to identical source files and attributes allocator bytes
to imports using the compiler's trace. The first unit includes setup and is
reported separately. `check_elapsed_s` covers the full check.

```sh
python3 scripts/compiler_shards.py --compiler _build/c/ouro1 --profile-preprocess \
  tests/compiler_process_binding_tests.ouro tests/native_realpath_probe_strings.ouro
```

Use unique, repository-relative source paths. The profiler snapshots the
sources and imports in a temporary directory, invokes the compiler supplied
by `--compiler` with `OURO_MEM_TRACE=1` and writes the JSON profile to stdout.
It verifies the source snapshot and compiler hashes before returning.

## Frontend security and host probes

Run `sh scripts/frontend_security_suite.sh` to check malformed and
fuel-exhausted lexer results, safe `--module` C-symbol suffix handling and
the host probes below. The local PR profile includes this gate in `tests`.

The frontend-security host suite builds the fresh generated backend in shards
grouped by 256 generated getter clusters. It checks the original generated C,
shard manifest and shard contents for all six host images. The default build
uses `O2` for `runtime/ouro_rt.c` to speed up declaration replay and `O0` for
the other sources. An explicit `--opt-level` applies to all sources.
The build has one 1800-second deadline and a 3 GiB memory limit.

On hosted Windows, `--jobs auto` can use up to three allocated CPUs to compile independent C
objects. Each C worker requires 1 GiB of the build budget. The build and all
its descendants share a Windows Job Object with the selected CPU affinity and
commit limit.

The source compiler and subsequent native probes each run on one
CPU. The serial build remains available with `--jobs 1`.

### Read the frontend host timings

The host report covers the probes listed by `probe_cases()` in
[`frontend_host_suite.py`](../scripts/frontend_host_suite.py). Start and
completion markers identify the last unfinished phase after a timeout.
The phases are compiler emission, helper uniquification, hook installation
and publication.

| Compiler marker | Event |
| --- | --- |
| `compiler-compiled-ok` | Source acceptance |
| `compiler-walking-cores` | Start of the Core walk after checked body preparation |
| `compiler-emit-cores` | Start of C output |

Each time runs from compiler start until the supervisor observes the
diagnostic on stderr. Diagnostics observed together can share a timestamp.
For work before acceptance, the focused Windows process API build also
records `compiler-after-preprocess`, `compiler-after-parse-units`,
`compiler-after-resolve-imports` and `compiler-after-check-decls` from P2's
heap trace. The build evidence includes full stderr.

Each C worker writes a complete `CC` line before invoking the compiler.
Completed builds record per-object results in `build.json`. A bounded Windows
process reports all 32 bits of the exit code, including exception codes.

The bounded-process API build enables `n1-host --timings`. The command form
is `n1-host --timings ROOT.ouro OUT.exe UNIT.ouro ...`, with the root,
output and unit paths supplied by the caller. It reports monotonic elapsed
seconds at source checking, replay, type normalization, lowering, MIR, GC,
code generation and publication boundaries.

- For the first 24 functions, code generation records the function ID, block
  and local counts and elapsed time through body encoding and assembly.
- For managed functions, the trace includes root collection, liveness
  rounds 1, 2, 4 and subsequent powers of two, and the total round count
  before the host retains the result.
- The PE function scan samples its first eight calls and later powers of two.
  Each sample marks entry, return and retention. Entry includes the function
  symbol and encoded byte size when both fit a host word.
- Final markers cover the last prepare step, PE fixup planning, patch
  application and retention of their results. The trace also marks the
  return from checked code generation and the final image copy.

The process API check requires ordered prepare start, return and end markers.
For nested events, it checks the environment pair and every symbol lookup
pair. The host reports unavailable or backward clock samples. Timed runs
use the usual checks and deadlines. A host probe verifies the function
count for a deeply nested concatenation and the order of the timing records.

### Windows process and lifetime probes

On Windows, the required frontend-security host suite also uses its freshly
built `n1-host` to emit the 53 bounded-process API laws, runtime fixture, and
denied-commit child as direct PE32+ images. The required host probes cover
reachability/flow-round fuel, error-payload and nested
allocation, root clearing, per-declaration source checking, per-contract result
retention, and PE operation
lifetime checks, descriptor renumbering, forced codegen fallback, and canonical
block/body byte parity.

On Windows, the same fresh backend also emits the existing reclamation and active-caller fixtures
as direct PE images, including a validated descriptor renumbering across 65536.
All six lifetime images (`live-reclaim`, `live-calls`, `live-high-descriptor`,
`escaping_collect`, `pap_reuse_collect`, `pap_plateau`) must return 42 after
their heap/root assertions with empty stdout and stderr. The plateau case keeps
an escaping PAP graph live across 4096 applications and requires at least 16
observed automatic budget resets with actual object-count reduction. Raw
observations do not force collection or clear dead slots; requested managed
bytes and object counts stay bounded, followed by checked empty-heap release.
These assertions do not measure OS peak commit or establish native bootstrap.

Default-quiet host progress and
unchanged failure diagnostics are checked separately.

The native section requires all 53 API result lines in
order, including the two separate `capture cap` laws, 24 runtime cases, and
8 source-helper rejections after successful source checking and rechecking. The cases cover
exact captured bytes and binary stdin, deferred/reused actions, child status
73 and 259, invalid limits, launch failure, memory denial, output caps,
timeout, descendant completion, and parent termination. The explicit-cwd cases
retain literal Unicode/space paths, empty and quoted argv, unchanged parent cwd,
invalid UTF-8/NUL/relative path refusal, binary streams, and the same timeout,
resource, cap and descendant-cleanup failures. Source, producer, PE imports,
exact output and cwd input hashes remain bound to the invocation. Host receipt
protocol laws are separate from native execution acceptance.

### File reads and writes

The native file-read suite covers all 14 read-status cases and three
source-helper rejections. It also emits the bounded-reader's ten pure laws, six
order laws, all three cleanup fault modes, public binary probe and source-owned
call fixture as direct PE images. This section is required on Windows: it checks
exact NUL/FF bytes, zero/exact/excessive and large Nat caps, the 65537-byte chunk
boundary, Unicode paths, missing/directory/reparse/sharing refusals, source-owned
NUL/malformed UTF-8 paths, deferred/reused actions and recovery. Unknown source
modes and malformed/extra probe arguments must refuse. A host argv failure does
not replace a malformed String check inside the native helper.

The bounded observer pins complete source closures, the fresh producer, all four
PE images, input receipt and exact input/output bytes before and after execution.
All 22 runtime rows, ten/six law lines and three fault outcomes are required;
truncated or extra bytes, wrong status, stale inputs, timeout, missing reparse
support or incomplete observation cannot establish bounded native acceptance.
The existing one-CPU/3 GiB host budgets remain, with 30-second native invocations
and a 300-second observer deadline. Protocol regressions remain in
`scripts/fs_read_suite_test.py`, called by the existing runtime IO suite; the
frontend host suite runs the real native observer before declaring completion.
C stdin/read controls and all other host/lifetime/process gates remain required.

The runtime IO suite also runs the C writer observer and its protocol tests.
It compiles the writer harness as separate translation units; only the test
`ouro_io.c` object receives `ouro_io_write_test.h`. The configured C producer,
sources, objects and driver are pinned before and after observation.

All 12 write cases, five backup-copy cases, and four malformed-driver cases require
exact raw status, streams, and file bytes within a 90-second observer deadline.
The backup cases check binary and empty copies, refusal to open an existing
destination, and write and close failures before the original can be updated.
The existing backend enforces the configured 3072 MiB cap for the Windows
process tree and each Linux process.

Darwin inherits the host address-space limit. Windows cases hold a readable
ordinary file and verify direct-open sharing status 32. POSIX cases verify direct
no-follow refusal and retain ordinary symlink-target bytes.
These C controls do not establish native runtime acceptance.

### Windows directory creation and sleep

The fresh frontend host also builds the exclusive-directory API laws and native
probe from their complete current source closures. The Windows path requires
all 19 law lines and all 14 runtime rows: new/existing directory, existing
file, missing parent, eight conversion/allocation/cleanup fault cases, and
two contenders released only after both observed absence. Exactly one may
create the directory and publish its marker. Existing bytes, fault outcomes
and the winner's marker are read back after the worker exits.

The original one-CPU, 768 MiB aggregate worker budget, 240-second total and 20-second case
deadlines remain in force. Source, producer, PE/import and output hashes stay
bound to this invocation; unavailable Windows support is reported explicitly
and cannot establish native acceptance. The existing runtime/IO suite remains
required separately.

The same Windows invocation builds the sleep probe and two source-fault variants
with this fresh host. Each variant has a copied current import closure and an
exact source/producer/input/PE receipt; the original image must import
`kernel32.dll!Sleep`. All 11 runtime rows are required: zero delay, one-second
delay, delayed action, repeated execution of one action, eight precision laws,
two wide-Nat waits, and both conversion-failure branches with zero and delayed
actions. The worker compares exact stdout/stderr bytes and exit codes.

External observation requires each one-second interval to last 0.85–12 seconds and action
construction and zero delay to take at most 0.80 seconds. Each wide value must
remain running for at least 1.30 seconds after construction, then the harness
terminates it; this is not evidence that the full large delay completed.
The worker inherits the suite's one-CPU limit and has a 768 MiB aggregate budget,
a 120-second deadline and 15-second case deadlines. Host descheduling can fail a
timing assertion.

The source-fault copies leave repository sources unchanged.
These are direct-PE runtime checks with a Python observer and a C-hosted producer;
they do not establish native bootstrap or isolated-host acceptance.

### Windows CLI, toolchain and release staging

The Python observer retains descendant handles before cancellation and
checks their signaled state before closing the outer supervising Job.
Memory events, timeouts, malformed verdicts, changed inputs, and missing
images fail; `ENFORCEMENT_GAP` cannot count as an expected child failure.

The same required Windows owner also emits the current public `coil` entry,
all 145 CLI argument laws, and a source-owned sibling transport fixture. Its
33 public-route cases cover `lsp` and `pkg`, retained `fmt` and `test`, literal
arguments, inherited binary streams/cwd/environment, present-empty hosted
selectors, refusal priority, missing siblings and completed DWORD statuses.
Actual loaded-image paths are checked against cwd, PATH and argv0 decoys;
source, producer, images, inputs and raw byte receipts must stay unchanged.
The fixture aliases establish routing only. The retained standalone package
and LSP suites remain required for their real behavior; these observations do
not establish native bootstrap or isolated-host acceptance.

The same Windows process owner also emits the native toolchain model, reader,
IO fixture and source-owned protocol child from their complete current closures.
All 74 model, 18 paired-reader and 19 IO law lines are required in source order,
with exact raw output and empty stderr. The reader runs from the repository root;
the IO fixture uses a fresh owned directory, unrelated cwd, literal Unicode
environment and the checked bounded-process API. Source, producer, native
check/recheck/emission phases, exact PE imports and raw reports remain bound
before and after execution. These fixtures test source capture and transport;
the child publishes synthetic PE bytes and does not establish N2/N3 equality or
native independence. The pure model also remains in compiler-checking.

The same required Windows owner emits both internal release folder-staging
fixtures and requires all 48 model and 12 real-IO rows, exact raw bytes and empty
stderr. The IO image receives one absolute fresh directory and runs from an
unrelated cwd with empty PATH and hosted selectors removed. The observer also
checks the complete hand-expected binary file/directory inventory and retains
failed or timed-out child streams. This exercises experimental folder staging;
it does not authenticate native artifact origin, publish a release or replace
the existing archive, manifest and five-platform release checks.

The source closures, producer, PE machine/imports, images, and byte reports
are recorded under `host-*/native-process/`. These checks use one CPU and
the configured outer memory limit (3 GiB by default). POSIX retains the
strict host probes and records the Windows runtime section as unavailable
with zero native rows. This transitional Python supervision and C producer
do not establish native bootstrap or an isolated-host release.

## Compiler boundary and hardening

The `compiler-boundary` gate is required in the Python runner's PR `tests`
group, nightly, manual, and kernel profiles, and in `ouro_ci_gate.sh` profiles
`suite-native` and `pr-native`. It checks the pure-checker import allowlist,
the owners of checked-value representations, and their
[trust-boundary documentation](tcb.md). Unreadable or truncated source
inventories fail the gate. The compiler suites exercise typechecking behavior.

```sh
sh scripts/ouro_repo_gate.sh --profile compiler-boundary
```

The `kernel-hardening` gate also requires the canonical compiler profile and its
negative report-policy tests. The profile strictly checks the retained law
program, builds it without a cache, with a fresh cache, and from that cache,
then executes all 55 laws in each mode. Every complete executable run must
finish within 500 ms, including process startup and supervision. Checking and
compilation have separate bounded phases.

The retained executable uses `O1` in all three modes to reduce generated C code
and cold startup cost. Receipts verify the optimization flag and bind the exact
sources, producer, and executable; each mode still executes the laws without a
warmup. The optimization level is part of the baseline context, so previous `O0`
timings are not compared as the same build configuration.
The profile also requires all three blocking `compiler-boundary` checks.

```sh
python3 scripts/kernel_hardening_suite.py
```

This command uses the configured compiler in `OURO_C_BUILD_DIR`. `--compiler`
selects an explicit compiler, and `--repo-gate` can supply an existing boundary
executable with a current build receipt. Otherwise the suite prepares the
dedicated `compiler_boundary_main.ouro` entry through the configured native-tool
cache.

It runs the same three checks as the repository gate. The builder checks
the complete matching cache entry before installing a copy for the run.
`OURO_CACHE=0` forces a cold boundary build.

The retained-law modes use their own per-run cache. Reports and fresh per-run logs
are written under `_build/kernel`, or `--out`. The old JSON replay timing is a
different measurement and is not reused as an executable baseline.
`kernel_profile.py --baseline-out` records an explicitly requested baseline;
it never updates the blocking budgets.

### Scale and depth

Both Windows builds exercise the [Ouro probe runner](../tests/native_kernel_suite.ouro).
The producer builds both existing probe entry points and the runner. After
assembly checks their hashes, the runner accepts only a fixed sibling image
whose SHA-256 matches the receipt. It holds a read lock across the suite and
checks the [ordered cases and process responses](../tools/ci_gate/native_kernel_probes.ouro)
with an empty search path. Each child has one CPU and a 3072 MiB job limit.

The Windows jobs run `--scope contracts` for `--profile scale`
and `--profile depth`, with `--sha256` set to the lowercase probe digest.
The eight scale processes include the two-item constant inventory. The
sixteen depth processes include the expected rejection. Both profiles accept
`--scope full` to run the large inputs before the contracts. The required canonical
measurements below still need independent build receipts.

For ordinary production-source changes, `checker` runs `compiler-depth-contracts`
with `scripts/kernel_scale.py --profile depth --scope contracts`. One build
checks all 15 depth operations at depth 2 and rejects a free de Bruijn index
with failure code 6 and process exit 1. Changes to a probe or its compiler
or runtime inputs select the corresponding full scale or depth gate. Each
full command uses its executable for both small and large inputs. When the
plan selects `compiler-depth`, its report supplies the contract cases. Kernel
checks both case inventories.

```sh
python3 scripts/kernel_scale.py --profile scale --out _build/kernel_scale/scale
python3 scripts/kernel_scale.py --profile depth --out _build/kernel_scale/depth
```

Scale covers all six 20,000-element cases with a 10-second limit per executable
run, including declaration IDs and dependency-edge coverage. Depth covers all
15 checked entry points at both 10,000 and 1,000,000 nodes. Deep-input resource
rejection must be the exact typed resource outcome; a crash, timeout, or host
memory termination cannot satisfy it. The host verifies complete ordered
protocols, current source and producer hashes, executable receipts, and limits.
The full gates are required in nightly and manual `kernel` groups and the
standalone `kernel` profile. The standalone profile
runs the canonical compiler suites and the generated Core profile.

## Host analysis and lint

### Handwritten C host analysis

Run the C-host gate from the repository root.

```sh
python3 scripts/c_static_analysis_suite.py --out _build/c_static_analysis
```

The gate requires GCC `-fanalyzer`, Clang Static Analyzer, AddressSanitizer, and
UndefinedBehaviorSanitizer. Compiler warnings and analyzer findings are errors;
missing required tools fail the gate. Positive and intentionally unsafe
fixtures prove both false-positive behavior and nonzero deny behavior before
the gate scans every handwritten `runtime/*.c` file. The generated
`compiler/stage0/` tree remains under stage-loop and generated-artifact policy
and is not treated as handwritten analyzer input.

Reports and per-check logs are written under `_build/c_static_analysis/`. Clang's
version-dependent `unix.Stream` and `unix.Errno` state models are excluded when present because
they flag ordinary checked `fread`/`ftell` flows; compiler diagnostics and the
core, bounds, security, allocation, and lifetime checkers remain blocking.
On Windows, the gate also fault-injects the bounded capture reader's allocation:
empty output must succeed normally and return an OS error when allocation fails.

### Redundant-work adapters

These offline host tests run without building the Ouro toolchain.

```sh
python3 -B scripts/structural_quality_python_work_suite.py
python3 -B scripts/c_redundant_work_test.py
python3 -B scripts/redundant_work_ouro_test.py
python3 -B scripts/redundant_work_support_test.py
python3 -B scripts/redundant_work_fix_test.py
python3 -B scripts/redundant_work_audit_test.py
```

The C fixtures require GCC; an unavailable compiler does not establish C
coverage. Ouro adapter tests verify receipts, protocols and failure handling
with controlled fixtures. Native rule changes still require the existing
analyzer precision suite and compiler acceptance. See the
[audit reference](../tools/analyze/README.md#redundant-work-audit) for scope,
reports, resource bounds and exit codes.

### Host Python lint

Run the same check as the `python-lint` gate.

```sh
ruff check --config quality/ruff.toml scripts
```

`pr`, `nightly` and `manual` include this gate. Hosted CI installs Ruff
0.15.21. The local runner uses `ruff` on `PATH` or invokes the Python
module. Missing Ruff fails the gate. [The Ruff configuration](../quality/ruff.toml)
selects all rules and lists exceptions for formatting, docstrings, annotation
modernization, complexity, pytest, pathlib rewrites and host subprocesses.
Remaining findings are errors.
`python-syntax` (`python3 -m py_compile` on `scripts/*.py`) stays a separate
cheaper gate.

### Host shell lint

Run the same check as the `shell-lint` gate.

```sh
shellcheck --severity=style scripts/*.sh samples/bioinformatics/fixture_tool.sh
```

`pr`, `nightly` and `manual` include this gate. Missing ShellCheck fails the
gate. The command fixes `severity=style`.
`.shellcheckrc` enables `external-sources=true` and disables only
`SC3045` (`ulimit -s` is a best-effort host stack bump).
Leftover findings are errors.

## Ouro-native control-plane displacement

Use these native profiles for repository policy checks.

```sh
sh scripts/ouro_repo_gate.sh --profile docs-native --out _build/ouro_repo_gate/docs-native
sh scripts/ouro_repo_gate.sh --profile project-native --out _build/ouro_repo_gate/project-native
sh scripts/ouro_repo_gate.sh --profile workflow-native --out _build/ouro_repo_gate/workflow-native
sh scripts/ouro_repo_gate.sh --profile control-plane-native --out _build/ouro_repo_gate/control-plane-native
sh scripts/ouro_repo_gate.sh --profile retirement --out _build/ouro_repo_gate/retirement
sh scripts/ouro_repo_gate.sh --profile pr-native --out _build/ouro_repo_gate/pr-native
```

The Python PR profile invokes `docs-native`, `project-native`, and
`workflow-native` directly. The short names `docs`, `project`, and `workflow`
select the same repository checks. In `ouro_repo_gate.sh`, `pr-native` is an
alias for `repo`, which combines documentation, project-surface, and workflow
checks.

The Ouro-native CI runner can list or run grouped profiles without Python
composition.

```sh
sh scripts/ouro_ci_gate.sh --profile smoke --out _build/ouro_ci/smoke
sh scripts/ouro_ci_gate.sh --profile docs-native --out _build/ouro_ci/docs-native
sh scripts/ouro_ci_gate.sh --profile project-native --out _build/ouro_ci/project-native
sh scripts/ouro_ci_gate.sh --profile repo-native --out _build/ouro_ci/repo-native
sh scripts/ouro_ci_gate.sh --profile quickstart-native --out _build/ouro_ci/quickstart-native
sh scripts/ouro_ci_gate.sh --profile suite-native --out _build/ouro_ci/suite-native
sh scripts/ouro_ci_gate.sh --profile control-plane-native --out _build/ouro_ci/control-plane-native
sh scripts/ouro_ci_gate.sh --profile retirement --out _build/ouro_ci/retirement
sh scripts/ouro_ci_gate.sh --profile pr-native --list
sh scripts/ouro_ci_gate.sh --profile pr-native --out _build/ouro_ci/pr-native
sh scripts/ouro_ci_gate.sh --profile host-bound --out _build/ouro_ci/host-bound
```

[Native repository gates](native_repo_gates.md#explicit-execution-paths)
defines backend markers, strict CLI selection, report evidence, and retirement
conditions.

In `ouro_ci_gate.sh`, `pr-native` runs the documentation, project-surface,
workflow, and `compiler-boundary` gates. Use the Python PR profile for full
PR validation, including broad suites, module cache parity, release packaging
and analyzer checks. To include the separate bootstrap evidence gate, use
`--profile pr --with-bootstrap-evidence`.

Repository suites for manifests, formatting, documentation, lines, native lint
fixtures, runtime IO, user tests, samples, and quickstart now keep their cases
and assertions in Ouro. Their documented shell commands are compiler/bootstrap
compatibility launchers; `lint_suite.sh` compiler-checks
`tools/clippy/core.ouro`, `tools/clippy/scan.ouro`,
`tools/clippy/structural_main.ouro`, and `tools/clippy/main.ouro`, then runs the
host-bound Python Shed fixture suite. The [sample runner](../tools/test/process.ouro)
reads fixture bytes through the checked file API. On Windows it sends
them directly to the bounded child. The C-hosted runner pipes a quoted
argument through a fixed shell command. Neither route calls
[`process_stdin.sh`](../scripts/process_stdin.sh).

Host-script retirement follows the evidence rules in
[Native repository gates](native_repo_gates.md#compatibility-and-host-reference-boundaries).

## Hosted workflows

| Workflow | Role |
| --- | --- |
| [CI](../.github/workflows/ouro-pr.yml) | Plans and verifies Fast and targeted jobs for PRs, pushes and merge groups. Manual CI requests broad validation. |
| [Full](../.github/workflows/ouro-nightly-full.yml) | Scheduled and on-demand validation. Tag and package-only builds call Full with their candidate SHA. |
| [CI health](../.github/workflows/ouro-health.yml) | Reports scheduled Full health and CI timing trends daily. |
| [Release](../.github/workflows/ouro-release.yml) | Admits five host toolchains. Scheduled and manual snapshots require successful push CI on the same `main` commit. See [Releasing](releasing.md#github-release). |
| [Pages](../.github/workflows/ouro-pages.yml) | Builds selected site changes and deploys a successful build from `main`. |

### Full and release admission

Full is scheduled daily at 02:17 UTC. For the complete inventory, keep the
**Full → Run workflow** defaults of `task=validate`, `profile=nightly`,
`family=all`, `platform=both` and `independent_bootstrap=false`. A reusable
call from Release supplies only `source_sha`, which must match the checkout.
Each OS exports a verified compiler. The coverage manifest binds the tested commit,
compiler keys and archive digests to the planned gates and fixtures. The
aggregate checks each group report and the Docker source hashes. A successful
reusable run returns `tested_sha`, `manifest_sha256` and `complete=true`.
Release also requires verified packages from all five hosts. See
[release admission](releasing.md#github-release).

At 08:17 UTC, the CI health workflow independently checks Full on the
default branch. `Scheduled Full health` reports the last completed run and
any newer queued or running attempt. It fails if the last completed run failed
or was cancelled, if proof for its exact SHA and attempt is missing, or if the
verified event was scheduled over 48 hours ago. The summary links the run and
its jobs. It also reports recent CI times on the default branch and compares
completed push attempts when their job sets and definitions match.

### Full diagnostics

With `task=validate`, choose a profile (`nightly`, `manual`, `kernel` or
`stage-loop`), a group from that profile and a platform (`linux`, `windows`
or `both`). For `nightly` and `manual`, `family=lint` runs all lint groups
and `family=lint-production` selects just the production shards. Whole
`nightly` and `manual` profiles that include Linux also run Docker checks
for the site and editor.

With shared bootstrap, `disable_cache=true` skips Actions cache restore
and save and builds one cold compiler per selected OS. The groups still
reuse that verified compiler. Setting `independent_bootstrap=true` builds
a cold compiler in each group. Focused and independent runs supply
diagnostic evidence only.

For individual tasks, keep `family=all`. Select `frontend-security`,
`clippy-laws`, `clippy-precision` or `smith-kernel` to run a specific suite.
The `api` task produces a review patch. The remaining tasks have platform
constraints.

Use `task=process-api`, `platform=windows`, `family=all` and
`independent_bootstrap=false` for the bounded process API diagnostic with the
verified Windows x64 host compiler. It checks the full import closure of
`tests/frontend_process_api_codegen.ouro` and builds the production
`n1-host` from `runtime/n1_host_main.c`. The build report must identify
that executable and its generated C shards. The host then compiles the
53-law program from source and runs the resulting PE under the usual limits.

For a cold worker-count comparison, dispatch `task=bootstrap-workers` with
`family=all` and `platform=linux` or `both`. It requests 2 and 4 workers on
separate fresh Linux runners at the same commit, with caching disabled. The
comparison requires both allocations, matching runner and build inputs,
and matching generated C. It reports
build wall time, historical and P1/P2 spans, and sampled peak process-tree RSS.
To inspect a completed pair offline, unpack `bootstrap-workers-<run-id>-<attempt>-2`
and `bootstrap-workers-<run-id>-<attempt>-4` into `DIR_TWO` and `DIR_FOUR`, then run
`python3 scripts/ci_bootstrap_workers.py compare "$DIR_TWO" "$DIR_FOUR"`.

Dispatch `task=portable-intel` on the branch under review with `family=all`
and `platform=both`. One `macos-26-intel` runner builds the dispatch commit
from cold inputs and runs the same kernel hardening checks as Portable.
The summary records the commit, architecture, build time and kernel result.
The `portable-intel-<run-id>-<attempt>` artifact contains the timing and
validation reports.

The nightly and manual profiles also run extended `analyze-precision`
and `analyze-production` (`python3 scripts/analyze_production_suite.py`).
The production sweep fails on any finding from the promoted
`--enable-strict` families or on a frontend rejection absent from
`quality/analyze_production.json`.

### Editor, site and Pages

`Editor` validates `editors/vscode/`. Its npm manifest and lockfile also select
the repository version and release packaging checks. `Site` validates `site/`
and uploads the Pages preview artifact. The shared `quality/biome.json`
selects both jobs. A change to the Pages workflow also selects
`Site`. Markdown in either tree selects `docs-examples`. Removing or renaming
the editor package manifest or the site's Phosphor license also runs this gate
to check references to the old path.

Both jobs start after `Paths`. Site and Pages use `npm --prefix site run build:ci`
to install dependencies with `npm ci` and run `npm run check` for linting, tests,
and the build. The same path selection applies on merge-group events.
PR jobs use read-only permissions.

For pushes to `main` and `master`, the separate Pages workflow uses GitHub's
path filter for `site/**`, `quality/biome.json`, and the Pages workflow itself.
The workflow also builds the site on `workflow_dispatch`. A successful build
can publish only on `main`, after a push or manual dispatch.

### Dependency review and permissions

CI selects `Dependency review` for pull requests and merge groups that affect
`Ouro.seal` or a registered npm manifest or lockfile. The selector checks both
the tested commit and source head against the base. It also selects dependency
review if either diff is unavailable, empty, invalid or too large. The action
compares the base with the PR head or the merge-group head and fails
on findings of moderate severity or higher. Workflow policy runs through its
own native gate against the tested checkout using the shared compiler.

Validation jobs have read-only permissions. Release grants `contents: write` to
its guarded `Publish` job. The guarded `Attest release archives` job receives
`id-token: write` and `attestations: write`. The Pages
publish job requests `pages` and `id-token` write on `main`. The workflow
policy rejects `pull_request_target` and requires full commit SHAs for external
actions.

### Site configuration and assets

The public site source lives in `site/`. Hosted Pages use
`https://eluvane.github.io/ouro/`. After a custom domain is attached, rebuild
with `SITE_BASE=/` and add the hostname to `site/public/CNAME`. GitHub Pages
must be set to GitHub Actions as the source.

The Vite plugin uses `@jqhtml/parser` 2.3.77 because the documentation relies
on fixed HTML IDs for navigation. Parser 2.4.5 rejects those IDs. Check the
documentation links and skip links before removing the override.

Use Node 20.19 or later for the site. Run `npm ci`, `npm audit`, `npm test`,
`npm run lint`, and `npm run build` in `site/` to verify lockfile changes.

Site controls use regular-weight SVGs from [Phosphor Icons](https://github.com/phosphor-icons/core),
revision `2b75f3ad12b420c9504ef05df8d2564a28f8500e`. The files in
`site/src/assets/phosphor/` come from upstream `assets/regular/`: `github-logo.svg`,
`magnifying-glass.svg`, `list.svg`, `x.svg`, `copy.svg`, and `link.svg`.
Only descriptive SVG titles were added; the paths are unchanged.
`site/src/icons.css` applies the theme color through CSS masks. The MIT
license and upstream attribution ship in `site/public/licenses/phosphor-LICENSE.txt`.

### Repository policy and release checks

Hosted repository reachability is separate from local project-surface policy.
`scripts/github_project_hosted_probe.py` records `gh repo view` reachability for
manual or hosted contexts, but `scripts/github_project_gate.py` does not depend
on it and does not claim native hosted GitHub API parity.

`scripts/hygiene.sh` checks source presence, generated source shape, driver
wiring, and the packer self-tests. The Python PR profile owns the remaining
required gates. See the [release candidate checks](releasing.md#release-candidate-checks)
for `release_package.py` and [quality reports](quality.md#fixtures-and-reports)
for JSON and SARIF findings.

## Reports and failures

For a Python profile, start with `ci-summary.json` in the output directory.
For example, the ungrouped PR command writes `_build/ci/pr/ci-summary.json`.
Use the summary from the same run as the failure.

1. Check `profile`, `group` and `pass`. On GitHub, match `tested_sha` and
   `plan_digest` to the plan before comparing groups.
2. Read `blocking_failures` and `preparation`. A failed compiler or tool
   build can prevent dependent gates from starting.
3. Use a gate's `command`, `workspace`, `returncode` and `log` to reproduce
   the failure. For example, the PR formatter log is
   `_build/ci/pr/fmt/gate.log`.
4. Check `not_run` for selected gates that never ran and
   `informational_skips` for skipped work. Report a timeout, resource
   limit, missing tool or skip explicitly. A skipped gate supplies no
   evidence for its contract.

Execution removes the previous `ci-summary.json` before starting gates.
If the run stops before writing a new summary, inspect the console and
`ci-setup.json` when available. The native CI runner also invalidates
selected gate reports and the delegated host inventory report. Failure to
remove a report stops execution. Listing profiles leaves reports intact.

Most gates write JSON, logs, text, SARIF or Markdown under `_build/`.
Workflows can upload available reports after a failure. The hosted
aggregates check report identity, coverage and results against their plans.
A report alone cannot establish compiler acceptance.

In a validation summary, use **Ran** for exact commands and observed
results, **Not run** for omitted checks and their reasons, **Changed** for
the behavior, documentation, tests or artifacts affected, and **Risk** for
remaining compatibility, trust, runtime or performance concerns.

### Native reports

Ouro-native repository reports write `repo-gate.json`. Ouro-native CI reports
write `ci-summary.json` and per-gate JSON files. Both report families keep
stable `kind`, `version`, `profile`, `execution_backend`, `execution_mode`,
`pass`, `gates`, `issues` and `policy_note` fields. Each gate has a `status`
and a `blocking` flag. Repository checks include `metrics`. CI gate entries
record exact `command_argv`, `required`, `blocking`, `elapsed_ms`, `returncode`,
`output_log`, and `gate_report`.

The `host-bound` profile writes `host-bound.json`. Its
[inventory and validation contract](native_repo_gates.md#host-bound-inventory-and-validation)
defines the row fields, delegated report requirements, and failure conditions.
When a hosted group selects `host-bound-inventory` with workflow, project or
documentation checks, those checks run once under `control-plane-native`.
Each selected gate verifies the fresh report's digest and blocking rows against
the native tool's `--list`, then writes its own `repo-gate.json` in that workspace.

### Python logs and resource measurements

The Python PR runner keeps complete gate logs under the selected output
directory. Console tails are printed for failing gates; passing gate tails stay
on disk unless `OURO_CI_TAIL_PASS=1` is set. This keeps the console useful
without reading large successful logs back into memory.
`ci-summary.json` records tool preparation, workspace setup, gate elapsed time,
and resource allocations. Its peak task, CPU-slot, and memory counts describe
scheduled work. Local compiler shards reserve 3 GiB each and record sampled
peak RSS for the process tree when the host provides it.

For runs with isolated workspaces, the Python runner writes `ci-setup.json`
beside the summary. It records source freeze, preparation cache access and hashes,
workspace copies, and compiler and tool evidence installs. Each entry names the
workspace and, when applicable, the gate and evidence producer. A phase starts
with status `running` and gets a duration and status `completed` or `failed` at
its end. After an interruption, a `running` entry identifies unfinished setup.
Times are in seconds from the start of the scheduler. A new run clears the
previous journal in its output directory.

### Quality reports

The `structural-quality-suite` and `structural-quality` gates run in the
local PR `checks` group and the nightly, manual and stage-loop profiles.
Run `python3 scripts/strict_quality_firewall.py --structural`. Its report
at `_build/quality/structural-quality.json` must be complete, well formed
and contain zero unclassified blocking findings. There is no existing-debt
baseline. See [structural quality](quality.md#repository-structural-gate)
for precision, generated boundaries and intentional classifications.

The strict firewall releases source-reading and scan temporaries per file
through the native quality arena adapter. Declaration checks release their
intermediates after each declaration. Configuration loading, registry checks
and fixture validation also release intermediates after returning results.
Memory limits remain blocking. The scanner recognizes suppression directives
in comments and treats quoted examples as source data. On Linux, the memory
monitor terminates measured descendants even when a nested runner creates
a new session.

## Caches

Hosted and local caches may accelerate C objects, native tool binaries,
frontend regeneration, self-hosted modules, and generated-C shards. A pull
request can read eligible caches from its base branch. CI also reuses compiler
and native tool artifacts from earlier runs of the same repository's pull
request. Each run produces fresh results for its selected checks.

Artifact-only jobs disable Actions cache access with `cache-mode: none`.
Restore-only jobs use `cache-mode: read`. Jobs that populate eligible caches
keep GitHub's event-specific access and the existing save conditions. Release
limits its reusable Full validation to reads.

### Host compiler and tool reuse

The host compiler cache key includes the runner OS, architecture and the
bootstrap driver's full current input identity, including the host C compiler
and flags.
The cache holds the compiler, `ouro1.bootstrap.json`, the completion report,
the input manifest, and the P1/P2 generated C referenced by the receipt. The
build driver verifies the evidence before reusing the compiler. It builds a
current compiler when reuse is unavailable. Portable uses the same input
identity in its macOS cache key.
On Apple Silicon, Portable links the same object twice in separate directories,
verifies both signatures with `codesign`, and compares the executable hashes.

Pushes to `main` and `master` may restore or save the branch's compiler cache.
On a pull request, Linux, macOS and Windows look for an artifact from a
successful compiler job in a previous attempt or run. The job must belong to
the same repository and pull request. The workflow, platform, build policy,
compiler inputs and historical key must match. CI reads
the artifact by its GitHub ID, verifies the archive and payload digests, and
checks the compiler receipt and P1/P2 evidence against the current checkout.

After a new push, GitHub can show the latest PR head even in an older
run's pull request metadata. Compiler and prepared tool jobs record the
tested merge SHA alongside the input keys and artifact digest. When GitHub
identifies the run by its source commit, the job and artifact must identify
that same commit. CI checks the merge parents in base and source order
and independently derives the expected tree from their ancestry. A missing
commit, divergent history or tree mismatch results in a cold build.

For a rerun of the same PR workflow, CI can use the merge commit retained
by GitHub for that run. It verifies the local checkout, the producer job and
the marker upload from the previous attempt.
Unavailable or rejected evidence triggers a build. The build driver reports verified reuse as
`BOOTSTRAP: current compiler unchanged; checked successor reused`.

The native Docs job for a same-repository documentation-only PR can use a host
compiler archive from a successful default-branch CI push. The archive must
match the workflow and compiler input keys and pass bootstrap verification.

An executable-bit change to an offline reporting command such as
`scripts/ci_timing_report.py` can reuse the same script blob. Changes to its
contents or file type invalidate the previous producer.

The same provenance checks apply to `ouro-test`, `ouro-collect`, `ouro-repo-gate`,
the analyzer driver and the linter. The receiving job checks the native build
receipt, source inputs, compiler and host ABI. A change to a Linux runner's
image build can still use a linked tool for the same OS, architecture and libc.
The artifact records the image and linker used to build it. Selected consumers
run their own gates with these tools. CI requests 30 days of retention for
compiler archives, tools built in dedicated jobs and their cache markers.
Tools built inside a suite and their markers have a seven-day lifetime.
Repository policy can shorten these periods.

To trace reuse across pushes, look for `PR_CACHE: downloaded a verified archive`
and the earlier run and attempt in the compiler job. Confirm that the
import succeeded before counting a hit. For tools, `CI_PR_TOOL_CACHE: reused`
identifies the family and its producer. Keep the producer run and its
artifacts available. The [saved Windows compiler](build.md#save-and-reuse-the-verified-windows-compiler)
has a separate lifetime and verification procedure.

Editor and Site save npm package downloads under `~/.npm/_cacache` in the same
pull request's merge-ref cache. Each job keys downloads by its own lockfile
and runner OS. The protected-branch caches for Editor, Site and Pages also
store only `~/.npm/_cacache`. Each run executes `npm ci` and validates the editor or site.

### Historical bootstrap

After an exact compiler cache miss, the Linux, Windows and macOS jobs in
public repositories look for C0 and both historical bridges in the
[bootstrap sequence](build.md#five-bootstrap-stages). They first check the
protected branch cache. Its archive digest must match evidence from a
successful first CI attempt on a push to `main` or `master` in the same
repository.

If that lookup yields no verified archive, a pull request from the same
public repository can reuse historical stages from an earlier successful
compiler job on that PR. This fallback runs only on `refs/pull/PR/merge`.
After a cold build, the job rechecks the archive against the bootstrap
report before publishing `ouro-pr-bootstrap-v1-PR-OS-ARCH-HISTORY` for
14 days. The job skips publication if the packet exceeds 511 MiB.
If the driver rejects a restored PR packet and rebuilds it with a
different digest, the job publishes the replacement.
The name includes the PR number, runner OS, architecture and exact historical
input key. CI verifies the producer job and its marker. It checks the tested
merge SHA and the archive SHA-256 against the job's seal.

The current compiler key may differ. The historical key still covers the
pinned inputs, build helpers, host toolchain and worker count. The fallback
uses the [compiler job's build policy](#host-compiler-and-tool-reuse) with
two changes. Regular `.ouro` files directly under `compiler/` or
`compiler/native/` may differ. The entire `scripts/` tree must match,
including file modes.

For either source, the driver verifies the archive contents, bootstrap
evidence and payload hashes before using the stages. With no verified
archive, it builds the historical stages from pinned inputs. Private and
internal repositories always use those inputs when they need a bootstrap.
The driver builds and checks current P1 and P2 in full. The
[P7 native self-hosting checks](build.md#verify-native-self-hosting-on-windows-x64)
remain separate.

To check protected branch reuse, start with a successful first push attempt that
saved the cache and published `bootstrap-history-<historical-key>-<packet-sha256>`.
Open the compiler job for a later pull request on the same platform. It must
have the same historical key and need a new current compiler. In its report
artifact, `build-timing.json` must show `historical.cache` as `hit`,
`historical.source` as `verified_runner_packet`, a positive
`historical.restored_bytes`, and the packet digest from the push. For the
same-PR fallback, compare the packet digest with the producer job's seal.
Check the matching bootstrap `report.json` for reused C0 and bridge stages
and completed P1/P2. Compare the compiler job elapsed time with a cold
build on the same runner type.

### Suite caches

Paths and Full selection each compute one digest from the tracked suite inputs
of the tested commit. Matrix jobs receive this digest from the selector.
Suite keys include the runner OS, architecture, group and host compiler input
key. Full also includes its profile. A Full fallback stays in the same group
and compiler configuration.

Combined PR tests use the `tests` cache prefix. Separate `runtime-io` and
`frontend-security` groups first request their own archives, then try the
`tests` prefix for the same compiler. Kernel checks its own prefix first.
Docs can read the `checks` archive. Only trusted branch pushes save PR suite caches.

In a cache-enabled complete Full, each platform's host compiler job prepares
and verifies the five production lint tools once. It may restore its exact
native tool cache for that platform, compiler and suite input digest. Only
an eligible default-branch run can save that cache. The producer publishes a
run artifact bound to its OS, architecture and compiler attempt. Each of the
four production shards for that platform checks the package before its own
`--deny` scan. Full checks all eight gate receipts against the two published
digests. With `disable_cache`, or when independent bootstrap is selected,
the jobs prepare their tools locally.

Restored data is followed by the relevant parity, hash, regeneration, or
compiler-checking validation. Cache state does not establish program acceptance
or generated-artifact integrity. Workflows have no OCaml setup, opam dependency
cache, or Dune invocation.

### Native tool manifests

Source manifests speed up tool startup. The
[native tool cache](build.md#cache-model) uses hashes and build receipts
to validate a binary before reuse.
`scripts/build_tool.sh` writes a `<tool>.sources` manifest beside supported
native binaries. Missing, empty, malformed, escaping, or stale manifests trigger
an explicit content check/build. `native_tool_build.py` validates source/import,
compiler, runtime, helper and flag hashes, plus the cached binary's hash. A
timestamp change alone can reuse a complete matching binary. Suite wrappers
building `tools/test/main.ouro` share the same cached runner, and tool builds
share runtime C objects. The launchers no longer fall back to a broad
freshness scan; a failed rebuild rejects any previously discovered executable
instead of running stale code.

The default build-tool backend is `OURO_BUILD_TOOL_MODE=native`. A retained host
adapter requires an explicit `OURO_BUILD_TOOL_MODE=host-wrapper`; unsupported
entries fail instead of switching to native. `OURO_BUILD_TOOL_MODE=auto` remains
only as a named compatibility mode and reports the selected backend and reason.

Manifest-only Anvil checks prepare `collect` and `test`; the full generated
profiles still prepare every required text and test tool.

## Performance evidence

### Compare workflow attempts

Use `scripts/ci_timing_report.py` to read saved evidence. Set `RUN_JSON`
to a saved GitHub Actions run-attempt response and `JOBS_JSON` to the jobs
response or an array of all jobs pages from that attempt. For the cold/warm
PR example, use the matching run and jobs responses and a downloaded group
`ci-summary.json` from each attempt.

```sh
python3 scripts/ci_timing_report.py --run "$RUN_JSON" --jobs "$JOBS_JSON" \
  --gate-report "$COLD_GATE_REPORT" --change-class compiler --cache-state cold > before.json
python3 scripts/ci_timing_report.py --run "$WARM_RUN_JSON" --jobs "$WARM_JOBS_JSON" \
  --gate-report "$WARM_GATE_REPORT" --change-class compiler --cache-state warm > after.json
python3 scripts/ci_timing_report.py --compare before.json after.json
python3 scripts/ci_timing_report.py --gate _build/ci/pr/ci-summary.json
python3 scripts/ci_timing_report.py --bootstrap "$BOOTSTRAP_REPORT"
python3 scripts/ci_timing_report.py --quality-log _build/ci/pr-lint-contracts/lint-semantic-contracts/gate.log
```

The Actions report separates wall time, time before job creation, per-job
wait and total runner minutes. Concurrent jobs contribute separately to
runner minutes. When GitHub records a cancellation before runner assignment,
the job contributes its wait through cancellation and zero execution time.

Add `--needs "$NEEDS_JSON"` to identify the observed critical path. The file
identifies the same run ID, attempt and head SHA and maps
each GitHub job ID to its prerequisite IDs. Missing timestamps, missing jobs
or an incomplete dependency graph leave the affected measures unavailable.

Use two completed attempts from the same repository, workflow, event, change
class and conclusion. Supply each attempt's observed cache state (`warm`,
`cold` or `mixed`). To compare different cache states, both attempts must
share the head SHA, job names and outcomes.

For a PR, `--gate-report` binds each attempt to the tested merge SHA and plan
digest, which must also match. `after_minus_before` gives the change in admission
time, wall time and runner minutes. Different timing
origins on a retry leave admission and wall deltas unavailable.
`--bootstrap` accepts a bootstrap `report.json` or a compiler `build-timing.json`.
Its `exclusive_phases_s` partitions elapsed time into observed stage windows,
verification where measured, and the remaining time. The quality report
records `raw_rc` as `1` for the expected rejection of the ambiguous declaration.
The gate also checks its diagnostic.

For a gate summary, `--gate` retains the reported build identity, scheduler
budget, per-gate CPU slots, memory allocation and sampled peak RSS where
available. CPU slots measure allocations. Peak RSS is a sampled observation.

### Compare a candidate with its parent

Save a timing report for each attempt
using its run response, jobs, CI plan and at least one matching gate summary.
Set the cache class to the observed value for each run. Supply the Git commit
record for the tested candidate, including its parents. For a PR, this can be
the merge commit. The Markdown report measures time from the workflow attempt
to the required `Kernel` check. When the run also supplies a Git commit
timestamp for the tested SHA, it reports the interval from that timestamp to
`Kernel` completion. Incomplete or incompatible evidence
leaves the delta unavailable. Job creation to start can include dependency waits.

```sh
python3 scripts/ci_timing_report.py --run "$RUN_JSON" --jobs "$JOBS_JSON" --ci-plan "$PLAN_JSON" \
  --gate-report "$GATE_SUMMARY" --cache-state "$CACHE_STATE" > "$ATTEMPT_REPORT"
python3 scripts/ci_timing_report.py --baseline "$PARENT_REPORT" --candidate "$CANDIDATE_REPORT" \
  --candidate-commit "$COMMIT_JSON" --format markdown
```

### Measure command latency locally

Run the local timing suite three times per command.

```sh
sh scripts/perf_core_toolchain.sh --repeat 3 --out _build/perf/core-toolchain-current.json
```

To compare two runs, save the first report as the baseline.

```sh
sh scripts/perf_core_toolchain.sh --repeat 3 --out _build/perf/core-toolchain-before.json
sh scripts/perf_core_toolchain.sh --repeat 3 \
  --baseline _build/perf/core-toolchain-before.json \
  --out _build/perf/core-toolchain-after.json
```

The runner records exact commands, wall-clock milliseconds, exit codes,
stdout/stderr byte counts, min/median/max timings, environment information, and
cache notes. Missing commands are reported as unavailable. A median greater than
twice the baseline is a warning by default and can become a local blocking check
with `--fail-on-regression`. Avoid absolute timing budgets in hosted CI unless
they are very conservative.

## Documentation and repository checks

`docs-text` checks the working-tree contents of tracked and non-ignored
untracked Markdown files. New pages need no staging. A tracked file missing
from disk stops the check. Generated API pages have a
[separate check](build.md#regenerate-the-api-reference).

The check covers inline links, link reference definitions, repository paths, required
pages and index links, public wording, active syntax and the synchronized
README example. Check heading fragments separately. See
[affected PR checks](#affected-pr-checks) for path selection.

The [validation matrix](#validation-matrix) lists the documentation, project,
and workflow compatibility wrappers. They delegate to native profiles and
require a fresh, passing native report.
The [wrapper report contract](native_repo_gates.md#compatibility-wrapper-reports)
defines the evidence each wrapper requires.

The Ouro-native repository `docs` profile checks canonical docs, the docs
index, relative link paths, documented repository paths, README example drift,
active syntax docs, manifest prefixes, sample companion pairs, and generated
API presence. Both checks resolve local link reference definitions relative
to the page that defines them.

The native gate fails if the Markdown file count grows relative to the base.
Set `OURO_REPO_GATE_BASE_REF` to select a local Git revision. An unreadable
explicit base fails the check. Otherwise the gate tries `origin/<branch>`
and `<branch>` for `GITHUB_BASE_REF`, or `HEAD` when no branch is supplied.
Without an available automatic base, including in a source export, the report
records `base_markdown` as `null` and the count comparison remains unverified.
`scripts/docs_examples_gate.py` preserves the legacy report kind and path while
delegating to this profile.

The Ouro-native `project` profile covers required files, retired paths, required
public phrases, public wording, README shape, pull-request template shape, issue
form shape, and version-baseline parity. `scripts/github_project_gate.py`
preserves the legacy report kind and path while delegating local project policy
to this native profile. Hosted GitHub/API reachability remains host-bound and is
recorded by `scripts/github_project_hosted_probe.py` when explicitly run.

The Ouro-native `workflow` profile applies the structured, fail-closed YAML
[workflow policy](native_repo_gates.md#workflow-policy).
`scripts/github_workflow_gate.py` preserves the legacy CLI and report path.

## Adding a gate

A blocking gate should be deterministic, locally runnable, scoped to a clear
contract, and registered in the appropriate `ci_gate.py` profile or
Ouro-native `tools/ci_gate/` profile. It should write a useful report when
diagnosis would otherwise be difficult.

A required gate must not use `continue-on-error` or silently downgrade because
a dependency is absent. New workflow permissions, external actions, privileged
triggers, or hosted-only services require an explicit security review.

A new Ouro-native gate can be added under `tools/repo_gate/` or
`tools/ci_gate/` when it has focused coverage, deterministic listing, stable
reports, and clear parity boundaries with the Python or shell reference path.
