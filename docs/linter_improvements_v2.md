# Ouro linter improvements

A proposal for the maintainers of `lint`, Strict, Shed, `analyze` and `fix`.
The source snapshot is `3e66da144b8b5b997ed9d39e7fb7ffd3f954907c` with local
runtime and native changes. The [quality policy](quality.md) and
[Shed contract](clippy_grade_firewall.md) remain authoritative.

**Start with the cases where the tool gives the wrong verdict.** A comment can
silence two trust diagnostics. Another comment can fail a style check. Moving
a list binding down one line can either introduce or hide a finding. These
outcomes are reproducible without a new rule or any change to the checker.

The largest measured cost was in the base analyzer. A 14 KiB file with
2,048 tab findings took a median **22.73 seconds**. The first experiment
should separate diagnostic ordering from line-number comparisons and output.
See the [workloads and controls](#measured-starting-points).

This is a working proposal. For publication, observe the repository's
[Markdown inventory limit](ci.md#documentation-and-repository-checks).
Keep implementation guidance on the owning pages when adopting a change.

## Delivery order

| Order | Change | Evidence required to finish |
| --- | --- | --- |
| 1 | [Parse permissions and suppressions](#permissions-and-suppressions) in the owning tools. | Invalid directives leave the underlying issue visible. Valid narrow directives keep their effect. No change to a checker boundary. |
| 2 | [Repair style and Strict](#style-and-strict) independently of the compiler frontend. | Identical decisions across layout changes, correct token locations and both positive and negative controls. |
| 3 | [Give language warnings a source occurrence](#locations-and-identity), then [fix lexical scope](#language-scope-and-imports). | The same written name at two sites has two ranges. One written domain copied into two trees has one obligation. |
| 4 | [Repair analyzer flow](#analyzer-flow) and [Shed proofs](#shed-proofs) in separate changes. | Compare actual producers, diagnostics and failure paths. A missing proof cannot count as a successful negative test on its own. |
| 5 | [Measure and remove repeated work](#speed-of-the-linter). Baseline each affected path before changing it. | Paired measurements on identical inputs, exact output parity and bounded resource use. Keep verdict fixes out of the timing comparison. |
| 6 | [Pilot a small number of new rules](#first-pilots) outside required checks. | Demonstrate a useful result on real code, explain each false positive and pass the [release criteria](#release-criteria) per rule. |

Steps 1 and 2 can proceed independently. Capture baselines and add regression
cases in parallel with both. Build shared facts only when the first consumer
needs them. Keep [automatic edits](#automatic-edits) on a separate review path.

The E and O numbers preserve the original work item identifiers. They can be
used to split the work into reviews. In this document `LINT002` means
`OURO-LINT002` and `REDUNDANT-001` means `OURO-CLIPPY-REDUNDANT-001`.
Numbers under [candidate rules](#candidate-rules) are proposal labels only.
No ID, default level, suppression, new compiler behavior or edit is authorized here.

## How to read the evidence

**Observed** means a local process ran on the stated input. Tests used Windows
x64 tools built from the working tree with the repository's C host, GCC and
`-O0`. Each probe used UTF-8 without a BOM and LF, in a fresh process. For a
multi-file case place the dependencies beside the entry file unless stated
otherwise. Copy test inputs to a scratch directory with equivalent import
paths. For analyzer runs on repository fixtures, pass `--include-fixtures`.
The examples below describe scanner or worker inputs. Some deliberately
violate the language. Acceptance by a linter does not establish compiler acceptance.

**Source review** means the cited implementation or assertion establishes a
premise. Unless marked observed, examples and expected results are regression
specifications. **Target** describes a change. Retain the old observation in
the review and show the exact intended delta, including extra or removed
diagnostics and changes to their order.

### Command boundaries

| Consumer | Input and observation point | Decision |
| --- | --- | --- |
| [Language worker](../tools/lint_worker.ouro#L443) | Run `ouro-lint --single-file FILE`. Source preparation and import harvesting precede [parsing and filtering](../tools/lint_host.ouro#L535). | A rendered warning returns 1. Check both streams. A dependency read failure and a finding in the entry file have different routes. |
| [Style worker](../tools/lint_style.ouro#L28) | Run `ouro-lint-style --profile release --single-file FILE`. This calls the scanner with policy disabled. | A visible warning or denial returns 1. A clean file returns 0. Do not expect this path to validate suppression policy. |
| [Strict](../tools/strict/main.ouro#L209) | Inspect scanner JSON separately from the full report. The latter applies profile, policy, debt and inventory checks. | A successful `--scan-source` can return 0 with blocking rows. The full gate fails on a blocker or issue. A `forbid` cannot be weakened by a source directive. |
| [Shed](../tools/clippy/main.ouro#L313) | Compare companion output with report mode on the same input. The [Python entry](../scripts/shed.py) also selects a mode based on arguments. | A lone unsuppressed `warn` returns 1 in lint mode and 0 in a normal report. Unsuppressed `deny`, any `fatal` and analysis failures block the normal report. |
| [Base analyzer](../tools/analyze/main.ouro#L343) | Run the C-host `ouro-analyze` with the stated flags and `--scope PATH`. The native package calls this tool [ouro-analyze-base](../tools/analyze/README.md#native-bounded-entry). | A displayed diagnostic returns 1. Architecture and suppression checks already run in standard mode. `--strict` adds formatting checks. The structured families run separately. |
| [Analyzer drive](../tools/analyze/drive_main.ouro) | Run `ouro-analyze-drive --enable-FAMILY --scope FILE`. Check the family list, file count, findings and rejected count. | A finding or rejected unit returns 1. A missing family may do no work. Base suppressions cannot be assumed to apply to this path. |

Compare the integrated [lint dispatcher](../tools/lint.ouro#L348) and analyzer
wrapper after testing the individual producers. Keep argument failures, unreadable
input, invalid worker responses and valid findings distinct. See
[levels and profiles](quality.md#levels-and-profiles) for the public contracts.

**Observed mode difference.** The [minimal guard fixture](../tests/clippy_semantic/fixtures/minimal-guard.ouro)
produced five project warnings. With `--include-fixtures` in report mode it
returned 0. With `--lint-companion` on the same file it returned 1.

### Inventory and test coverage

| Registry | Snapshot | Recheck |
| --- | --- | --- |
| [Quality](../quality/diagnostics.json) | 147 unique codes, 10 retired. Of all 147 records, 27 list no fixtures. | Group by status and level vector in baseline, project, strict, compiler, release order. Check every fixture path and compare the IDs to [known codes](../tools/analyze/model.ouro). |
| [Shed](../quality/clippy_grade_rules.json) | 127 unique live IDs. 126 appear in the union of the three expected-code sets below. | Compare the `id` set with the union of bad-case `codes`, structural `expect` and semantic `codes`. Preserve the distinction between absent, retired and unregistered. |

Use the [bad-case manifest](../quality/fixtures/clippy_grade/manifest.json),
[structural facts](../quality/fixtures/clippy_grade/structural.json) and
[semantic cases](../tests/clippy_semantic/cases.json). The missing direct
expectation is `PERF-002`. It already has [proof tests](../tests/clippy_semantic/precision.ouro#L462).
Add a case that proves the intended source reaches the public diagnostic.
For the analyzer, the [manifest](../tests/analyze/manifest.json) selects 52 text
goldens containing 100 distinct Quality codes. A directory scan finds 53 and
101. The [format test](../scripts/analyze_precision_suite.sh#L220) checks
`FMT001` and `FMT005` dynamically. None of these counts is a pass rate.

Follow each ID from producer to renderer. For example, [orphan contracts](../tools/analyze/drive_heavy.ouro#L320)
can point to the annotation, as in the [CTR001 golden](../tests/analyze/golden/contracts_bad.txt#L19).
`API001` has registry level `warn` in every profile, yet the
[base output](../tests/analyze/golden/api_surface_bad.txt#L4) says `error`.
For `LINT027` and `EFF002`, the review found renderers but no production
construction of the corresponding warnings. Require a producer test or an
explicit lifecycle decision. Check `FMT003` and `FMT008` through `FMT011`
for the same gap. Retired `LINT038` and `LINT039` do not redirect to current IDs.
Keep the [registries authoritative](quality.md#diagnostic-registry).

## Permissions and suppressions

Fix a directive at the point where it grants permission. Changing a displayed
message after that decision cannot restore the hidden finding.

### E01. Trust at a definition and at an import

**Observed at an import.** Copy only `kernel.ouro` and `user.ouro` from
[trust_bad](../tests/analyze/trust_bad) into a scope. Replace the second
comment in `user.ouro` and run the base analyzer with `--enable-trust`.

| Entire second line | Current result | Target |
| --- | --- | --- |
| `-- comment` | `ARCH005`, `TRUST001` at 3:7, exit 1 | Same |
| `-- Do not use ouro-analyze:allow-trust-import here` | Neither, exit 0 | Both at 3:7, exit 1 |
| `-- Do not use ouro-analyze:trusted=true here` | Neither, exit 0 | Both at 3:7, exit 1 |
| `-- ouro-analyze:allow-trust-import` | Neither, exit 0 | Keep the existing explicit exception for this ordinary edge |

[Extraction](../tools/analyze/extract.ouro#L343) searches the whole comment
for marker text. Require the exact command in directive position. Test a
prefix, a longer token, quoted prose, two adjacent imports, grouped imports
and a declaration between marker and import. Record which import consumed
the permission. Audit `allow-layer-import` under its own grammar. The
[checker dependency path](../tools/analyze/policy.ouro#L221) must continue to
ignore such exceptions. This work concerns diagnostics only.

**Observed for file policy.** The third row changes the classification of
the whole file through [apply_policy](../tools/analyze/extract.ouro#L205).
The [drive](../tools/analyze/drive.ouro#L77) also searches annotation text.
With `--enable-trust`, replacing line 2 in a copy of
[untrusted_kernel.ouro](../tests/analyze/trust_bad/untrusted_kernel.ouro)
with `-- comment` produced `TRUST003` at 3:1. The third row's text hid
it and changed exit 1 to 0. Require both consumers to recognize a real
file directive with exact field names. Keep the legitimate combined form
`-- ouro-analyze:layer=3 trusted=false`. Test conflicting fields and
preserve the mandatory trust classification of the checker itself.

**Observed at a definition.** Copy the [reviewed fixture](../tests/analyze/trust_good/reviewed.ouro#L13)
and use the drive with `--enable-trust`. Keep the first review unchanged.
Replacing line 13 with `-- none` produced `TRUST004` at 14:1 and exit 1.
The bare tag, `@trust-reviewed()` and `@trust-reviewed checked by caller`
each gave zero findings, zero rejections and exit 0.
The [annotation parser](../tools/analyze/runtime_contracts.ouro#L103) can
produce a name without a reason. [trust_fact_with](../tools/analyze/drive_heavy.ouro#L254)
tests only for the name. The resulting bit bypasses all
[definition issues](../tools/analyze/trust.ouro#L73).

Require one unambiguous attached review with substantive text before granting
that allowance. Cover a missing tag, a bare tag, whitespace, `()`, `=`,
empty quotes, prose mentioning the tag and a following annotation that must
not supply the reason. Expect `TRUST004` on the unreviewed read and no finding
for the existing documented review. Repeat for `TRUST002` and `TRUST003`.
The [first-name association test](../tests/analyze/precision/host.ouro#L141)
matters when declarations share a name. Test that input at the drive boundary.
Bind the permission to its declaration occurrence or withhold it on ambiguity.
Leave the general note lookup unchanged until its callers have been checked.

### E02 and E12. Parse the command before the reason

**Observed in base** with `--strict`. Use a directive on line 1 and
`def bad : Nat :=<TAB>Z;` on line 2. Replace `<TAB>` with one byte 09.
Append each suffix below to `-- ouro-lint:disable=OURO-FMT004`, separated
by one space when present.

| Suffix | Current result | Target |
| --- | --- | --- |
| Absent | `SUP002`, `SUP004`, `FMT004`, exit 1 | Same |
| `reason=` or `noreason=x` | Clean, exit 0 | Same three findings as the absent case, exit 1 |
| `reason=layout fixture` | Clean, exit 0 | Same |
| No directive, just `-- off` | `FMT004` at 2:17, exit 1 | Same |

[Base parsing](../tools/analyze/policy.ouro#L39) and
[Strict scanning](../tools/strict/scan_more.ouro#L48) search for a substring.
In base, retain the malformed suppression with `has_reason=false` and
`used=false`. Both policy findings belong at 1:4. Preserve their order and
the original tab finding. Strict owns its own subset of policy diagnostics.

Use a bounded pass over the real line comment and preserve the original byte
offsets. Parse the command and its target first. Accept the existing spellings
in each dialect. Recognize standalone field names and delimiters, with a
nonempty reason after trimming. Do not count punctuation-only empty forms
or a following control field as a reason. Preserve multiword explanations and
the [existing trailing `scope=file` case](../tests/analyze/suppressions_bad/policy.ouro#L6).
Define and test the treatment of duplicate fields before accepting any new
syntax. A malformed command must never suppress a finding.

| Adversarial input | Required observation |
| --- | --- |
| A narrow Shed directive followed by `reason=avoid disable-all in generated examples` | No blanket finding from the reason. Keep the actual blanket-command rejection. |
| `-- ouro-clippy:disable typo reason=disable=OURO-CLIPPY-REDUNDANT-001` before an identity let | The ID cannot come from the reason. The identity remains visible. Check [ID extraction](../tools/clippy/scan.ouro#L14) and [policy](../tools/clippy/scan.ouro#L75) together. |
| `reason= scope=file`, `reason=" "`, an unknown ID or a forbidden ID | Preserve all applicable policy failures. Check `SUP006` for file scope in base. Retain the bans on `ARCH005` and `TRUST*`. |
| A directive in a string, raw literal or explanatory prose, two adjacent directives, CRLF or EOF | Verify lexical origin, exact scope and which directives were used. Exercise all three parsers separately. |

**Observed in Shed.** With the identity let from E13 and a directive just
above it, the first case emitted `SUPPRESS-001` plus `REDUNDANT-001` and
returned 1. The malformed second case hid the identity and returned 0.
A valid narrow directive with `reason=explicit local identity example`
also returned 0. Keep that valid control.

**Resolve a contract discrepancy before optimizing.** The
[base documentation](../tools/analyze/README.md#suppressions) says next line
only. [supp_match](../tools/analyze/policy.ouro#L479) accepts the same line too.
Use an embedded tab inside a reason to expose the difference. Keep the observed
behavior in optimization parity tests until the policy change is reviewed.
[Shed](quality.md#suppressions) explicitly supports both lines.

## Style and Strict

The style tool has a [small dependency boundary](../tools/lint_style.ouro#L4).
Reuse the lightweight [tokenizer](../tools/fix/lex.ouro) and token boundaries
already used by [Strict literals](../tools/strict/literals.ouro#L244).
Retain comment bytes separately for policy. Do not import the full compiler
or the fix planner. A scanner can reject malformed input without classifying
arbitrary text as code.

### E03 and E04. Legacy syntax

All rows were **observed** in the release style worker. Lines in the table
are scanner inputs. The first legacy example deliberately consists only of
a comment.

| Input | Current result | Target |
| --- | --- | --- |
| `-- do x <- action;` | `LINT030` at 1:4, exit 1 | Clean |
| `def s : String := "do x <- action;";` | Clean | Clean |
| `do x <- action; io_pure Nat x` | `LINT030` at 1:1, exit 1 | Same |
| `do let! x := action; y <- action; io_pure Nat (add x y)` | Clean | Report the second binding |
| `do x <- action; y <- action; io_pure Nat (add x y)` | One `LINT030` | One per legacy binding, in source order |
| `def local_open_demo : Nat :=` then `  open Good in Z;` | `LINT044` at 2:3, exit 1 | Clean |
| `open Names;` | `LINT044` at 1:1, exit 1 | Keep location and exit. Correct the explanation. |

- **E03.** [st_old_do_col](../tools/strict/lexlike.ouro#L61) stops at the
  first semicolon. Recognize each statement start inside its `do` block.
  Test nested blocks, newlines, comments, escaped and raw strings, a NUL
  before the declaration and an unrelated arrow. Keep the
  [first diagnostic on `do`](../tests/native_syntax_suite_strict.ouro#L144).
  Identify each later site by its binder. The [edit range](../tools/fix/basic_rules.ouro#L64)
  starts at the binder and requires a separate certificate.
- **E04.** [st_open_alias](../tools/strict/lexlike.ouro#L97) overlooks
  `in`. Inspect the terminating token even across whitespace and comments.
  Keep [file-level detection without an import](../tests/native_syntax_suite_style.ouro#L41).
  For a known alias the file-level open is [erased by preprocessing](../compiler/preprocess_import.ouro#L219).
  An unknown alias yields `IMP-003`. Replace the claim that names leak with
  “Legacy file-level open. Use a qualified name or a local open.”
  For a compiler-level control, use
  [actual modules](../tests/native_imports_suite_inputs.ouro#L10).

### E05 and E14. List binding boundaries

**Observed.** Put `def inferred : List Nat :=` on the line before
`  let xs := [Z] in xs;`. Prefix the file with the exact number of LF bytes
shown below. The binding line starts with two spaces.

| LF prefix | Current `LINT041` | Target |
| --- | --- | --- |
| 4094 | 4096:13, exit 1 | Same |
| 4095 | Missing, exit 0 | 4097:13, exit 1 |
| 4096 | 4098:13, exit 1 | Same |

[The sentinel](../tools/strict/scan.ouro#L5) equals the valid zero-based
index 4096. Use an explicit optional position through the inline and
[continuation paths](../tools/strict/scan.ouro#L181). First land this
independent fix. Keep a scanner-only continuation case with `def xs :=`
followed by `  [1];` at 4097:3. Ordinary source definitions
[require a type](../compiler/parser_file.ouro#L298).

**Observed layout failures.** The worker accepts
`def inferred : List Nat := let values := [Z] in values;`. Moving the inner
`let` to a new line with two spaces gives `LINT041` at 2:17. The positive
control is the inner untyped binding in both layouts. The outer result
annotation does not annotate that binder. Conversely,
`def xs : (List Nat) := [Z];` gives a spurious `LINT041` at 1:24.

Track the nearest binding, its own annotation and where its initializer
starts. Handle balanced parentheses, split assignment, nested `let`,
multiple declarations on a line and termination by the next declaration.
Use token offsets for `[`. Closed-literal facts alone can be empty without a
`Nil` occurrence. Keep strings, indexed expressions and unrelated brackets
out of this rule. Compare the exact pre-sort event sequence against
[qit_def_scan_events](../tests/quality_input_tests.ouro#L100), including the
split binding at 26:5.

### E15. Public wildcard slots

**Source review.** [st_wildcard_col](../tools/strict/scan.ouro#L159) scans
past the pattern arrow. Use a public `PairNat` definition with the arm
`| MkPairNat left right => (fun (_ : Nat) => right) left`. The wildcard
belongs to the lambda. Expect no `LINT040`. A `let _ :=` example would
exercise a [different frontend](../tools/clippy/structural_frontend.ouro#L49).

Restrict detection to constructor field slots in the active arm, including two
arms on one line. Verify the export belongs to this declaration, respecting
`private` and intervening declarations. Compare full Strict with policy-free
style. The current event test expects the bar at 5:26. A change to the actual
slot at 5:33 needs an explicit golden delta. For two ignored slots, retain both
ranges, and review multiplicity separately before changing the public count.

## Locations and identity

### E06. Attach the warning where the decision is made

**Observed in the language worker.** The status was 1 for each row.
Locations below are one-based byte columns.

| Input | Current `LINT002` sites | Target |
| --- | --- | --- |
| `-- missing` then `def bad : Type := missing;` | 1:4 in the comment | 2:19 on the use |
| `axiom Foo : Type;` then `def first : Missing := Other Missing;` | 2:13, 2:24, 2:13 | 2:13, 2:24, 2:30 in that order |
| `def f (x : Missing) : Type := x;` | 1:12 twice | 1:12 once |

Two independent losses explain the first two rows.
[The lint adapter](../tools/lint_host.ouro#L141) removes spans and
[WUnbound](../compiler/lint.ouro#L488) carries only an ID. The
[renderer](../tools/lint_host.ouro#L352) searches from byte zero, then
[lint_messages](../tools/lint_host.ouro#L515) caches a complete line by that ID.
Conversely, the [definition parser](../compiler/parser_file.ouro#L312) can
use one domain in both a Pi and a lambda. Taking the next text match for
each warning would fail the third case.

1. Preserve an occurrence reference while visiting the source expression.
   Evaluate [spanned lexing and parsing](../compiler/source_spans.ouro#L58)
   with the import lexer. Keep the existing indexed name lookup and fuel
   behavior. Bind the reference at the decision in the lint walk. Use an
   internal located path so existing pure `lintCtx` callers retain their contract.
2. Keep the filter result cacheable only when all its inputs are constant
   for that name in that file. Compute scope separately per use. Render the
   accepted warning with its own location. Avoid a full scan for each warning.
3. Map each transformed span back through import, record and module rewrites.
   [Import masking](../compiler/preprocess_import.ouro#L194) preserves width.
   [Record expansion](../compiler/preprocess_record.ouro#L146) can carry origin.
   [Module rewriting](../tools/lint_names.ouro#L303) can shift bytes.
   Use [original source mappings](../compiler/source_origin.ouro#L184).
   An exact token requires a verified copy. Label a parent anchor as approximate.
   For an unknown origin use the renderer's supported fallback, with no edit.
4. Distinguish the unit version, authored occurrence, rule and obligation.
   Collapse only repeated evidence for the same obligation at the same origin.
   Keep the order of independent uses, including identical text on one line.
   Test `(A B : Missing)` against `(A : Missing) (B : Missing)` and
   [shared alternative bodies](../compiler/parse_match_alternatives.ouro#L101).

The [indexed-name test](../tests/compiler_native_lint_tests.ouro#L319)
currently requires the first location twice. Review an exact replacement for
all three input variants. Keep the independent qualified-name and byte-column
checks for the old string helper. A change to that helper alone cannot fix
the end-to-end route.

### Diagnostic contract

- Carry zero-based half-open byte ranges over immutable original bytes.
  Preserve the selected path spelling. Build line starts once. Test tabs,
  CRLF, standalone CR, apostrophes, NUL, `雪😀`, an empty file and EOF.
  Use the [LSP conversion](../tools/lsp_model.ouro#L872) for both ends in
  UTF-16. Check SARIF against an independent coordinate oracle. Copying a
  JSON column into SARIF cannot establish its unit.
- Keep the [Shed wire checks](../tools/clippy/scan.ouro#L127). Reject a
  reversed or out-of-bounds span. The decoder accepts a point `[p,p)` even at EOF.
  Keep the [direct attachment tests](../tests/clippy_semantic/session_wire.ouro#L75).
  It cannot support a claim about an expression's first byte. Make the
  anchor request, selected location and span note use the same decision.
- For the drive, change [equality and sorted grouping](../tools/analyze/finding.ouro#L262)
  together if occurrence identity is added. Test both sides of the small-input
  threshold and the existing survivor and tie order. A presentation group may
  relate findings but cannot alter IDs, counts, levels or suppression decisions.
- Name the value and the observed consequence. Include one related site when
  needed to explain the proof. For example, “This branch requires n ≥ 5.
  The enclosing condition establishes n < 4.” Suggest a review when intent
  is uncertain. Escape and bound user text. Never embed captured streams.

## Language scope and imports

### E07. Check parameter domains in declaration order

**Observed.** The language worker accepted
`inductive Box (A : Missing) : Type := | Pack : A -> Box A;` with exit 0.
It rejected `effect Get where (A : Type) | get : A;` with a spurious
`LINT002` at 1:19. [lint_decl_with](../tools/lint_host.ouro#L443) skips
inductive domains and checks effect operations under the outer environment.

Visit each domain under its predecessors, then enter its binder. Visit the
kind, constructors and operation types under the completed parameter scope,
respecting the [module name rules](../compiler/module_names.ouro#L223).
The first input must report `Missing` and the second must be clean.
Test a later parameter referenced early, a repeated real reference and a
grouped domain. Keep inference placeholders out of the source walk.

### E08 and E09. Field arity and duplicate names

**Observed.** Use a local `Nat` with `Z` and `S`. Add one of the declarations
below and put the corresponding expression in `def test : Nat := …;`.
All three inputs currently return 0.

| Declaration and expression | Target |
| --- | --- |
| `inductive M (A : Type) : Type := \| N : M A \| J : A -> M A;` then `if let J first _ := J Nat Z then first else Z` | `LINT005` on `J`. One field is expected, two were supplied. |
| `inductive P : Type := \| Q : P \| K : Nat -> Nat -> P;` then `if let K same same := K Z Z then same else Z` | `LINT009` on the second `same`, with the first as related evidence. |
| Same `P`, then `if let K _ _ := K Z Z then Z else Z` | Clean |

[The current walk](../compiler/lint.ouro#L538) skips both checks.
Use a known field signature for E08 and count every slot, including `_`.
The [ergonomics harness](../tests/native_ergonomics_cases.ouro#L109)
imports `ErgJust`. Keep that case as a control with no local arity evidence.

E09 requires only the authored pattern. Follow [if-let lowering](../compiler/lower_iflet.ouro#L28).
Only ID zero denotes the anonymous wildcard. The source name `Z` is an
ordinary named slot here. Scan nonzero IDs left to right with first positions.
Introduce the bindings only in the success arm. Avoid the
[match-specific filter](../compiler/lint.ouro#L108), which removes constructor
names. Include `Z Z`, `_item _item`, `x y y x`, an unknown signature and
an else-arm use. Check [host filtering](../tools/lint_host.ouro#L202)
explicitly for duplicate named underscores. Preserve the independent unused
and shadow policies.

### E10. Distinguish declarations from local bindings

**Observed.** With the local `Nat` above,
`def test (S : Nat -> Nat -> Nat) : Nat := S Z Z;` emits `LINT004`,
`LINT020` and `LINT021` in order. Without the parameter the same call emits
only `LINT021`. Keep both shadow warnings, and reserve the constructor
application check for the second input.

[The application walk](../compiler/lint.ouro#L488) consults global signatures
even after finding a local binding. Track the nearest binder separately from
the set of visible declarations. Count source arguments including explicit type
arguments. Check the annotation and initializer in the enclosing scope and
the body with the local installed. Use [the pure scope fixture](../tests/analyze/precision/lint.ouro#L12)
to ensure an overapplication in the initializer still fires.

Review these related cases before generalizing the traversal.

- **Observed.** `def f (A : Type) (x : A) : A := let A := x in x;` emitted
  only `LINT004`. The [unused filter](../tools/lint_host.ouro#L416) should
  exempt only the matching definition parameter. Expect the unused inner
  binder to retain `LINT003`.
- **Source review.** Compare `fix go (x : go) : Type := x` with a genuinely
  recursive body. Check when the recursive name enters scope against
  [lowering](../compiler/lower.ouro#L389) and the [existing assertion](../tests/analyze/precision/lint.ouro#L176)
  before changing `LINT002` or `LINT016`.
- Retain the namespace of effect operations. A value named `tick` cannot
  establish that `perform tick()` names an operation. Use the
  [operation name cases](../tests/compiler_module_names_tests.ouro#L289),
  including the built-in `pure` case.

### E25. Preserve import errors and exclude phantom declarations

**Observed.** Use the [duplicate alias fixture](../tests/native_lint_suite_inputs.ouro#L29).
The root prints `OURO-IMP-002: duplicate import alias` on stdout and exits 1.
Importing the same file as `bridge.ouro` instead gives “malformed import
selection” with the dependency path on stderr and exits 1.

Preserve each route's stream, path and status. Retain the actual failure kind
through [dependency preparation](../tools/lint_worker.ouro#L113). For a
confirmed alias collision use [scanned offsets](../tools/quality/import_scan.ouro#L9)
before expansion. In this fixture mark the second `N` at 2:22 and relate the
first at 1:22. Do not change the compiler's `ImpErr` detail or
[ABI assertions](../tests/compiler_abi_tests.ouro#L818). If positions cannot
be recovered, keep the correct error without guessing a token. Test malformed
selection, reserved alias, unknown open, bad literal and unreadable dependency
separately. Preserve style's independent alias checks.

**Observed.** A client importing a file as `D` and using `D.fake` at 2:19
returned 0 with a real export in `real.ouro`. It also returned 0 for
`fake.ouro` when the only apparent
declaration was a line `def fake : Type := Type;` inside a multiline raw
string. With only `axiom other : Type;` in `empty.ouro` it reported `LINT002` and returned 1.
Mask literals consistently before [harvesting public names](../tools/lint_names.ouro#L173).
Use the [raw text fixture](../tests/quality_input_tests.ouro#L214) as a
cross-check. Include phantom constructors, record projections and ordinary
multiline strings.

Keep this independent of changing how bare names are inherited. Compare the
[compiler exposure tests](../tests/compiler_driver_tests.ouro#L1389) with
[language inventory expectations](../tests/native_lint_suite.ouro#L135).
The flat cone can admit a name hidden by `exposing ()`. Treat a visibility
change as a separate compatibility decision. Different selections on one
canonical file already have a compiler rejection case. Test distinct aliases
with compatible selections too. A duplicate path alone never proves that an
import can be deleted.

## Analyzer flow

### E11 and E18. Taint follows values through scope and fields

**Observed** with `--enable-taint`. Use the declarations and source and sink
markers before the entry in [flow.ouro](../tests/analyze/taint_bad/flow.ouro).
Test one `def test : Nat` at a time. These probes all reported one analyzed
file and zero rejections.

| Body | Current `TAINT001` | Target |
| --- | --- | --- |
| `let x := user_input in let x := Z in eval x` | One | None |
| `let x := user_input in let x := x in eval x` | One | One |
| Same with `user_input` as the second initializer | One | One |
| With local `M` from E08, `match J Nat user_input with \| N => Z \| J v => eval v end` | None | One |

**Fix E11 first.** [The clean initializer](../tools/analyze/taint.ouro#L112)
currently leaves the old tainted entry visible. Use a stack or persistent map
with an explicit clean entry for a new binding. Visit annotation and RHS in
the outer scope. Restore the environment on exit. Test lambdas, telescopes,
handlers, alternative arms and `if let`. Preserve the existing
[file-wide name policy](../tools/analyze/unit.ouro#L423) for marked sources
and sinks. Changing what a shadowed marker means is a separate policy change.
Use [taint_ids_of](../tools/analyze/drive_heavy.ouro#L185) or the real drive.
The [primitive-only helper](../tests/analyze/precision/host.ouro#L430)
cannot test those comments.

**Add E18 only with field evidence.** Begin with fully applied, resolved
local constructors. Keep parameter count and field order before projection.
In `J Nat user_input`, `Nat` is a parameter. Assign the second argument to
the first field. Advance over `_` without binding it. Test swapped tainted
and clean fields and an imported constructor with insufficient metadata.
Preserve issues found while evaluating the subject. For a proved selected
branch derive the result's taint from its returned value. Test a branch
returning `Z` that ignores the payload. Unknown selection must retain the
existing conservative behavior. Keep the paired `TAINT002` hole case and
one `TAINT001` per affected call.

### E16 and E17. A discard spelling is not a use count

**Observed** with `--enable-errors --enable-naming` on local `Nat` and
`Either` declarations. In a function from `Either Nat Nat` to itself,
return `Right Nat Nat v` from the `Right v` arm. With
`Left _err => Right Nat Nat _err`, the drive reports `ERR002` and `NAME001`.
Replacing the final `_err` with `Z` gives only `ERR002`. Keep `NAME001`
alone in the first case and preserve the second result.

- **E16.** [errh_drops_payload](../tools/analyze/errors.ouro#L66) tests
  discard membership before use count. For an authored anonymous slot keep
  the discard. For a named field require zero scope-aware uses. Count reads
  in an inner binder's own annotation as required by the
  [precision test](../tests/analyze/precision/host.ouro#L558). Supply a
  nonempty discard set or the full drive environment in the test. In
  `Left _, Just v`, reading `v` says nothing about the error payload.
- **E17.** Preserve statement kind before [do adaptation](../tools/analyze/expr_adapt.ouro#L26).
  For a known action of type `IO (Either E A)`, test the existing
  [four-argument continuation](../tools/analyze/errors.ouro#L119), a
  discarded `let!` and a nonfinal action statement without a binder.
  Check the same named-discard defect for `_out` when read. Keep a final
  action, a pure let, an inspected failure, an unknown action type and
  [synthetic `match!` binding and use](../compiler/parse_b.ouro#L259) quiet.
  A synthetic zero ID alone does not establish a discard. Test a named
  dependent call at the AST boundary only. Say “This continuation ignores
  the action's Either result.” Static syntax does not prove execution.

### E22 to E24. Model limits

| Work | Evidence and implementation boundary | Acceptance pair |
| --- | --- | --- |
| E22 · `ABS001` | [Division models](../tools/analyze/drive_heavy.ouro#L24) are selected by name. A [current positive fixture](../tests/analyze/absint_bad/div_zero.ouro) defines `div_nat` as a projection. The [native fixture](../tests/native_analyze_inputs_drive.ouro#L18) also relies on a modeled name. | Keep these model tests and their exact results. Distinguish a modeled zero divisor from confirmed provider semantics. Test a local shadow and a same-named addition function before proposing any model change. |
| E23 · `MATCH001` | [adapt_rows](../tools/analyze/expr_adapt.ouro#L39) keeps one head and flattens binders. Preserve the subject vector separately from list literals, all column heads and slot origins before projection. Extend [the missing-case representation](../tools/analyze/match_cover.ouro#L10) and renderer together. | For two independent local Boolean subjects provide all pairs except `False, False`. Require that exact witness. Restore the [fourth pair](syntax.md#matching-several-values) and require silence. Multi-subject matches have no catch-all row. Also test a real inner match on a field. |
| E24 · `CFG001` | **Observed** with `--enable-cfg`, local `Empty` and `Nat`. `match e with end` is quiet for `e : Empty`, fires for `e : Nat` and is incorrectly quiet after `let e : Nat := Z in` shadows the empty parameter. | Fix [scope of empty facts](../tools/analyze/cfg.ouro#L100) through lets, parameters and pattern binders. Keep the first two results and report the third. Compare [local empty types](../tests/analyze/cfg_good/ok.ouro#L15), imported types and calls returning an empty type separately. |

In E23, `MkBox True` binds a field named `True` in a flat constructor pattern.
It does not compare the field with a Boolean. See [pattern syntax](syntax.md#inductive-data-and-pattern-matching)
and [field lowering](../compiler/lower.ouro#L490). Never use that example as an
uncovered-value oracle. Use only complete, bounded, independent families for
a product witness. Stop on unknown coverage, dependent constraints or a
limit. Do not require an incomplete program to have passed the checker before
reporting a source diagnostic. Lack of a proof of emptiness also cannot
establish inhabitation.

## Shed proofs

The [structural walk](../tools/clippy/structural_walk.ouro#L113) and
[semantic walk](../tools/clippy/semantic_walk.ouro) have different consumers.
For a worker probe, run `ouro-clippy-structural ROOT RELATIVE_FILE`, confirm
the protocol version and `ok`, then compare the proof records. An `error`
response can arrive with process exit 0. For user-visible behavior use
`ouro-clippy-grade-firewall --lint-companion --profile project --scope FILE`
with its sibling worker. Count all findings and check the streams and exit.

### E13. Retain the meaning of propagation

**Observed** at both layers. These probes reached the worker's `ok` response.
They make no independent claim about compiler acceptance.

| Case | Visible project result | Target |
| --- | --- | --- |
| Import [types](../std/types.ouro) and use `def retain (value : Nat) : Nat := let local := value in local;` | `REDUNDANT-001` at 2:35, exit 1 | Same |
| Same import, then `def flatten (m : Maybe (Maybe Nat)) : Maybe Nat := let? (Nothing, Just) : Maybe Nat do let x := m?; x? end;` | `REDUNDANT-001` at 2:52, exit 1 | No plain identity proof for this propagation |
| [Direct parser return](../tests/clippy_semantic/fixtures/pure-parse-return.ouro) | Clean | Clean |
| Replace that return expression by `let? (Nothing, Just) : Maybe Nat do (str_parse_nat text)? end` | `ERROR-004` at 4:42, exit 1 | Clean. The parser result is returned. |

[fallible_analysis_body](../compiler/ast.ouro#L106) strips the two propagation
operators before the structural rule sees the let. Preserve the control
boundary. The first propagation unwraps a layer and can short-circuit.
[Final propagation](../compiler/lower_fallible.ouro#L198) returns its operand.
Visit the header as a type and still detect independent plain lets in the
executable region. Check the [structural facts suite](../tests/clippy_structural_facts.ouro).

In the [semantic path](../tools/clippy/semantic_walk.ouro#L324), retain the
returned producer through the final propagation. Record inspection at an
intermediate `?`. Preserve independent issues and keep an actually discarded
parser result reportable. Test failure and success paths, nested blocks and
an annotated let before proposing a new redundancy rule.

### E19. Preserve checked obligations through identity callbacks

**Observed.** Compare [the discarded identity map](../tests/clippy_semantic/fixtures/result-expansion-identity-discard.ouro)
with the same file after replacing only the callback argument with
`(fun (text : String) => text)`. The named version emits `CHECKED-006` at
7:6 then `REDUNDANT-116` at 9:12 and exits 1. The inline version returns 0
with neither proof. The worker emits the named proofs in the reverse order
from the renderer. Assert both orders separately.

Require an exact unary binder return, unchanged input and output types, pure
evaluation and no competing effect. Feed one witness to both
[callback checks](../tools/clippy/semantic_result_roles.ouro#L36). Transfer
the producer through [cm_apply_call](../tools/clippy/semantic_calls.ouro#L376)
before escape accounting. A transfer alone cannot discharge the obligation.
Require both findings on the discarded checked result, only the redundancy
on a handled identity map and no checked obligation for an arbitrary
untracked `Either`. Reject a captured namesake, an extra argument, a type
change or an unknown callback. Reuse this witness for later identity laws.

### E20 and E21. Branch evidence

**Observed in worker proofs.** In the [checked-result cases](../tests/clippy_semantic/fixtures/result-expansion-bad.ouro#L67),
isolate the file-read default and predicate functions with their imports.
The two-arm matches produced `REDUNDANT-120` and `REDUNDANT-119` respectively.
Selecting the same `Right _` with `if let` produced neither. For the guard
`if flag then (if flag then 1 else 2) else 3`, a Boolean parameter produced
`REDUNDANT-027`. Binding `flag` with `let flag := ltb_nat a b in` produced
none. All six responses were complete.

- **E20.** Keep the existing pattern fields 22 and 23. Supply the missing
  parent linkage 20 and 21 with distinct parent and branch IDs and unique
  fields. Enforce [the result path join](../tools/clippy/semantic_result_paths.ouro#L41)
  on producer, dominance, branch and effect epoch. A fixed predicate can be
  proved for an explicitly selected `Left` or `Right`. The default is
  redundant only on `Right`. Distinguish `result_is_ok` from `result_is_err`
  before saying which Boolean follows. Preserve eager fallback evaluation.
- **E21.** Carry the proved Boolean comparison through the immutable binding.
  [cm_predicate](../tools/clippy/semantic_guards.ouro#L53) currently accepts
  only one value kind on the variable path. A generic call value cannot prove
  a Boolean. Compare the same evaluated result. Test a new binding with the
  same spelling, a different producer, an opposite branch and a new effect
  epoch against [the existing guards](../tests/clippy_semantic/fixtures/minimal-guard.ouro).

## Speed of the linter

### Measured starting points

These measurements include process startup, input processing and output.
They describe one Windows x64 development build with GCC 13.2.0 at `-O0`.
They establish a baseline. No linter implementation changed during the run.
The SHA-256 digests of the measured executables identify this local build.

| Executable | SHA-256 |
| --- | --- |
| `ouro-lint.exe` | `1008cbfc49a2ea2d10c142648949e9ff4dbdfa64298662f2b964b750a0f74aa4` |
| `ouro-analyze.exe` | `2bb911f4db9082ceb99f05887e4121c69ac8eb4a9268ef23c46ba3454b6df545` |

Use one warm-up per input and seven timed launches per input, one launch
per case per round. Start each series with ascending sizes. For language,
put the repeated name before the distinct names at each size. Start a Python
`Random(137)` instance per series and shuffle a fresh copy of the input
order each round, including warm-up. Measure elapsed time from process launch
through capture of both streams. Require exact expected stdout bytes, empty
stderr and status 1 on every diagnostic workload. Rebuild and rerun the
baseline alongside any candidate with the same compiler options.

**Language worker.** Generate one file per size and column. For each
zero-based index write `def f0000 : Type := Missing0000;` plus LF. Increment
the four digits on the definition in both files. Use all zeros on the RHS
in the first file and the matching index in the second. Run the E06 worker
path. Median elapsed time in milliseconds follows.

| Definitions | One unresolved name | Distinct unresolved names |
| ---: | ---: | ---: |
| 32 | 21.82 | 24.26 |
| 64 | 29.07 | 34.39 |
| 128 | 43.23 | 52.11 |
| 256 | 73.49 | 96.74 |
| 512 | 150.19 | 225.07 |
| 1024 | 346.84 | 526.96 |

Each file produces one `LINT002` per line. The repeated-name workload
currently reports line 1 every time. The distinct names give successive lines.
Both use byte column 21. The repeated name exposes the E06 defect. After E06,
require successive lines in both columns, then freeze that corrected oracle
before optimizing. The time difference also includes interning and different
output lengths. Measure the number of source scans directly.

**Base analyzer.** Run `ouro-analyze --strict --scope FILE` on one file
containing N copies of the seven bytes `2D 2D 20 61 09 62 0A`. These are
line comments with one interior tab. Expect one `FMT004` at column 5 of
every line, in ascending line order, with the tab witness and the two-space
hint. For a separate clean control replace only byte 09 with 20, require
one file, no strict diagnostics, exact stable stdout, empty stderr and exit 0.
The two series ran separately. Times below are medians in milliseconds.

| Lines | Space control | Tab findings | Range for tab findings |
| ---: | ---: | ---: | ---: |
| 64 | 12.88 | 21.36 | 19.44–24.35 |
| 128 | 15.07 | 44.97 | 43.47–54.93 |
| 256 | 18.68 | 140.45 | 137.31–167.89 |
| 512 | 24.50 | 667.54 | 663.06–700.50 |
| 1024 | 38.52 | 3697.66 | 3650.42–3811.83 |
| 2048 | 67.29 | 22729.41 | 22537.06–23741.02 |

This is the strongest reason to profile **O01 first**. At 2048 lines the
input is only 14 KiB. [The format scan](../tools/analyze/families.ouro#L44)
accumulates rows in reverse line order, which forces 2,096,128 comparisons
in the current insertion sort for 2048 distinct descending rows. The
measurements also include extraction, allocation, rendering and pipe costs.
The clean control changes the output volume. It cannot isolate sorting time
or predict the speedup of changing the sort. Instrument the phases and
repeat the **same tab case** before and after the change.

**Control for line numbers.** Keep 128 tab lines and 9,000 empty LF lines
in a single file. Move the block from after 1,000 empty lines to after
8,000 empty lines. Keep the remaining empty lines at the end. Use relative
paths of 40 ASCII bytes each. Both runs have 8,128 comparator calls by
construction, four digits per reported line and 21,248 bytes of stdout.
The early block took a median **136.73 ms** (130.70–161.50). The late
block took **497.24 ms** (487.61–591.32). Profile line-number handling,
including rendering, even if the number of comparisons falls.

### First optimization experiments

**O01. Base diagnostic ordering.** [sort_diags](../tools/analyze/main.ouro#L135)
inserts into an already sorted suffix. Each comparison looks up both file
paths through [file_at](../tools/analyze/model_types.ouro#L228). With D
diagnostics and F files this can cost O(D²F) list steps plus string work.
One descending diagnostic per file with file indices in path order gives
a cubic construction for file lookup. For one file in descending line order
the **number of comparator calls** is quadratic.

Line keys themselves may be expensive. [fmt_scan](../tools/analyze/families.ouro#L79)
advances the line with `S`. The C host [caches 255 successors](../runtime/ouro_rt.c#L138).
For dynamic chains beyond that cache, [Nat comparisons](../runtime/ouro_rt.c#L2414)
can [walk the chain](../runtime/ouro_rt.c#L2199) again for each comparison.
This can add cubic work on a single file. Count successor visits separately.
Test a compact comparison key computed once per row with the same exact Nat
semantics. Check lines 254, 255 and 256 as well as very large indices.

1. Precompute a file lookup and assign equal ranks to equal paths under
   the existing comparator. Decorate each diagnostic once with path rank,
   line, column, code and original ordinal. Preserve the existing fallback
   for a missing file index.
2. Apply [quality_sort](../tools/quality/order.ouro#L16) with a non-strict
   comparison over the decorated key. Break ties by **descending** original
   ordinal. The current right fold inserts an earlier equal item after later
   ones. A stable sort alone would change output. Reuse the lookup at render.
3. Target O(F log F + D log F + D log D) comparisons with ordered indexes.
   Test zero and one item, all equal keys with distinct witnesses, reversed
   paths, sorted paths, repeated paths and suppressed rows. Compare exact
   sequences with the old pure sorter on small inputs. Measure comparisons
   and cell traversals separately from text creation.

**O06. Suppression matching and reporting.** [apply_supps](../tools/analyze/policy.ouro#L486)
scans in both directions. A single diagnostic can mark several directives
used. Index eligible keys by file, accepted line and exact ID, retaining
all directive ordinals. Match each diagnostic once and derive used flags
in original order. Test one-to-many, many-to-one, malformed and unused
cases. Even with D = 0, repeated [supp_at](../tools/analyze/policy.ouro#L521)
calls can cost quadratic work for S unused directives. Walk ordered issue
spans against directives with a cursor or an ordinal index. Retain all
issues per span. Measure D and S independently, including D = 0 and S = 0.

**O07. Source and import scans.** Collect exact locations during lexing.
Index original line starts once per immutable input. For remaining lookups,
use an ordered traversal or indexed search. In [import scanning](../tools/quality/import_scan.ouro#L54),
replace repeated [suffix searches](../tools/quality/text.ouro#L159) with a
cursor over the original bytes. A repeated short import can request a
quadratic sum of suffix lengths. The [packed C representation](../runtime/ouro_io.c#L2079)
can share the suffix, while [managed slicing](../compiler/native/managed_string_access.ouro#L49)
can copy it. Count bytes visited and bytes copied separately. Verify escaped
quotes, multiline literals, NUL, malformed imports and the first error offset.

**Wide import cones.** [harvest_import_paths](../tools/lint_names.ouro#L235)
and [snoc_resolved](../tools/lint_worker.ouro#L68) both use linear membership.
For I distinct spellings remaining distinct after resolution each pass can
perform I(I−1)/2 comparisons. Preserve the sequence and add separate
membership indexes for pending and visited paths. Remove a pending entry
when popped. Preserve first spelling, alias scope, repeated-visit fuel and
the first failure. Measure fan-out separately from a deep chain and a
diamond. Repeated dependencies should still exercise cache validation.

### Other costs to investigate when a profile points to them

| Area | Experiment | Required control |
| --- | --- | --- |
| O02 · [reverse](../std/data.ouro#L57) | Compare accumulator reversal in file loading, suppression collection, dead diagnostics and header normalization with `reverse_lin`. Inspect target lowering first. | Skip the change where a fast path already applies. Keep trimming, signature hashes, module and tie order. |
| O03 and O20 · [enrichment](../tools/analyze/main.ouro#L109) | Bucket declarations by file, carry the next ordinal, flatten chunks once and index declarations for dead finding projection. | Use `--dump-facts` and `--enable-deadcode`. Compare owners, fallback owners, edges, branches, missing indices and full dump order. |
| O04 · [match rows](../compiler/lint.ouro#L390) | Index first signatures and seen heads. Transpose rows once. Retain directional subsumption on compatible row pairs. | Compare the existing walker on ragged rows, repeated heads, late mismatches and both directions of coverage. Keep the order of coverage, redundancy, reachability and binder checks. |
| O05 and O12 · [use counts](../tools/analyze/dataflow.ouro#L102) | Count resolved uses during a scope walk. Index private owners and nearest bindings per unit. | Keep `df_typed_use` separate. Its declared-type search includes variable IDs irrespective of shadowing. Check local masks before imports and separate signature visibility from body visibility. |
| O08 · [repeated work](../tools/analyze/perf.ouro#L506) | For K surviving keys over N nodes, compare K walks with a sparse bottom-up map. Keep the single-key path. | Compare scalar minimum, maximum, separate, deferred and recursive counts per key. A zero-hit recursive path differs from absence. Track peak live pairs, which can still approach KN. |
| O09 · [duplication](../tools/analyze/duplication.ouro#L246) | Precompute binder depths and filter same-size pairs only by necessary conditions for near matches. The old comparisons can visit O(m²n) nodes for m bodies of size n, with up to H scope steps per reference. | Inject collisions and run the original matcher on survivors. Check 8 and 9 candidates, identical bodies, near duplicates, witness order and second-definition positions. |
| O10 · [cycles](../tools/analyze/architecture.ouro#L298) | Keep the DAG fast path. Use strong components to exclude proved noncycles before the original ordered witness search. | Preserve every required per-edge witness. Include self-loops, parallel edges, diamonds, low fuel and unknown reachability. Linear component discovery does not bound output size. |
| O11 · [API rows](../tools/analyze/policy.ouro#L285) | Avoid quadratic grouping on unique paths. Index by path and first exact name for checking and rendering. Retain ordered duplicate rows. | Verify `API001` through `API005`, removed names and exact old and new hashes with an explicit baseline. |
| O13 · [literal pool](../tools/clippy/semantic_calls.ouro#L208) | Reuse the existing intern index with an optional result before caching byte lengths. | Distinguish missing from empty, escaped and multibyte contents, pool kind and epoch reset. |
| O14 and O17 · [naming](../tools/analyze/unit.ouro#L559) | Count actual fallback parses. Share source bytes, masks and line starts inside one worker first. | Keep the reserved-name fallback on ambiguous generated records. An import summary cannot substitute for a parsed body. |
| O15 · [drive walks](../tools/analyze/drive.ouro#L55) | Measure the work left after sharing definition information. Collect only facts requested by the selected families. | Compare single and combined drive runs, including family isolation, rejection and exact order. |
| O19 · [Shed proof joins](../tools/clippy/semantic_rules.ouro#L498) | Request facts by operation and operand slot. Batch the producer join. Keep zero and single request paths. | Use `semantic-small` and `semantic-shared-imports` plus proof fixtures. Check ownership, producer tie order, branch, epoch and multiplicity. Avoid an extra tree walk per rule. |

### O16 and O18. Caches, batching and failures

- Cache an immutable version with its canonical file identity, exact bytes,
  fingerprint and the relevant mode and import environment. A hash is a
  filter. Preserve exact equality and current admission, expiry and limits.
  [Language](../tools/lint_worker.ouro#L345) and
  [Shed](../tools/clippy/semantic_unit.ouro#L340) already return unchanged
  caches on hits. Measure fresh reads, equality, rows visited, retention
  and epoch maintenance separately. Change one byte without changing size,
  modify a dependency, change selection and reset the intern epoch.
- Preserve the [dispatcher limits](../tools/lint.ouro#L323) of 8 language
  and 16 style files plus command-size limits. A multi-file child exit above
  1 can retry the **whole batch** individually. Keep the first fatal status
  and test identical, empty, partial and divergent output prefixes. A noisy
  zero exit cannot count as success. Retry copying has a bounded multiplier.
- [Shed continuation](../tools/clippy/main.ouro#L248) resumes only after a
  validated prefix, including the supported `recycle/0` and `error/1` cases.
  Retain failure state. Reject a corrupt response. Two roots are an epoch
  ceiling. A limit can end an epoch after one. Check odd prefixes and the
  [next window](../tools/clippy/session_policy.ouro#L10) of
  `min(128, 2 × completed)`. Verify exact-once coverage and output order
  across resets, retries, shards and roots sharing imports.

### Performance acceptance

Use the repository's [paired comparison procedure](research/optimization_contracts.md#compare-tool-performance)
and [quality manifest](../quality/linter_bench.json) for clean workloads.
Run `lint-small` and `lint-shared-imports` and the affected single-family
variants. The base `analyze` cases cannot establish drive performance. Select
the actual structured families for O08, O09 and O15. The
[benchmark runner](../scripts/bench_suite.py#L482) requires exit 0.
Keep negative CLI workloads in a separate expected-failure harness and
measure the pure functions independently. Preserve the runner's checks.

Predeclare the primary workload. Pin tool and corpus hashes, compiler options,
CPU and memory limits, profile, roots, paths, scopes and worker mode.
Use seeded pairs and record failures, timeouts, sample count, spread and peak
memory. Windows Job commit and POSIX RSS are different quantities. Keep missing
counters unknown. Measure warm in-process reuse separately with the
[session tests](../scripts/lint_suite.sh#L434).

Aim for a median paired ratio of at least **2×** on the selected bottleneck.
Compute each ratio as baseline time divided by candidate time. If the affected
phase takes 60% of wall time, even a 6× phase improvement yields only 2× overall.
Report both levels. Reject any speedup that changes roots, evidence, count,
order, streams, status or failure handling. Investigate time and memory
regressions on the other workloads before adoption.

## First pilots

**Start with a proof of a small law, then test whether people need the
diagnostic.** A lexical screen of 970 tracked `.ouro` files under `compiler`,
`runtime`, `std` and `tools` found no non-definition lines naming
`nat_range_by`, `list_windows`, `queue_to_list`, `collect_list` or
`bytes_from_list_exact`. The screen matched whole words and excluded
comment-only lines and direct `def` or `private def` lines for each name.
It can miss aliases and count text in literals. It gives no estimate of
precision. Several proposed error cases already occur in tests that
deliberately exercise failure. Prioritize demonstrated problems in existing
rules over filling ID ranges.

### LOGIC-021. Test the smallest useful proof

For [nat_range_by](../std/range.ouro#L26), a zero step always returns
`Left RangeZeroStep`, including a descending range. Match the exact saturated
provider with step 0 or the resolved Nat zero constructor. Start with a
direct call. Use `nat_range_by 0 (nat_range_exclusive 9 2)` and repeat with
`Z`. The message should say “A zero step returns RangeZeroStep.” Point to
the step, even when both endpoints are also zero.

A step of 1, an unknown step, a different provider, a local namesake and a
partial application are negative controls. Check the [intentional rejection
case](../tests/practical_stdlib_tests.ouro#L475). Separate a true statement
about the result from a useful warning. If all real hits check the failure
deliberately, keep the law as a test. No path graph or general constant
evaluator is needed.

### PERF-036. Test a pattern that already appears in production sources

[Enum derivation](../compiler/meta_derive.ouro#L10) and the
[codec](../tools/enum_list/codec.ouro#L29) both use
`flatten Nat (map (List Nat) (List Nat) arm members)`.
[concat_map](../std/listx.ouro#L5) can produce the same ordered sequence
without the outer mapped list. These sites use local callbacks. Treat them
as review targets. The current [callback model](../tools/clippy/semantic_collections.ouro#L43)
does not by itself certify those functions.

First prove the simpler `flatten Nat (map String (List Nat) str_codes parts)`
case for an exact, pure, total provider. Compare empty, singleton, repeated
and multibyte parts. Then request a local callback summary if needed. Require
the same argument and result types, one consumer of the mapped list, an
available helper and compatible evaluation order. Reject unknown, effectful,
partial or shared producers. Compare the generated bytes on both enum sites.
Measure allocation on the selected backend before claiming a saving.

### CHECKED-010. Test a consequential misuse of process results

The [capture helpers](../std/processx.ouro#L97) distinguish transport from
child status. Test a completed capture of a child returning 7 and another
returning 0. If both reach an unconditional success result at an explicitly
declared child-success boundary, identify the capture and the decision.
The message should say “Capture completed. The child exit code was not
checked.” Cover direct, input, working-directory and command-spec wrappers.

Keep an explicit nonzero accepted status, negative tests, forwarding the
capture, examining its status and transport-only APIs quiet. A returned
`Right` is insufficient evidence of the caller's policy. Start with the
[transport consumer](../tools/enum_list/transport.ouro#L19) and the
[bounded capture tests](../tests/process_capture_bounded_tests.ouro#L24).
Defer the rule if no reliable success contract exists.

### Evidence required by a new rule

1. **Provider.** Resolve the exact owner, visibility, declaration, signature
   and saturation, including type arguments and named slots. Match intrinsics
   by the reviewed provider and ABI. [Harvest](../tools/clippy/semantic_unit.ouro#L281)
   only the required fields before compact signatures lose domains, labels
   or defaults. Do not retain the imported body graph. Test an alias, a local
   shadow, an impostor module and a changed signature.
2. **Occurrence.** Keep call and operand occurrences separate from values.
   Two literal zeros can have the same value ID. A producer ordinal belongs
   to one unit version and intern epoch. [Select the actual operand](../tools/clippy/semantic_rules.ouro#L220)
   for each law. The last argument is not always the subject.
3. **Value and control.** Track only demanded facts such as a known length,
   exact Nat, selected constructor, callback summary, region and effect epoch.
   Flow an observation through proven aliases. An all-path claim needs path
   evidence at exits. [The current event sets](../tools/clippy/semantic_definition.ouro#L123)
   lose branch context. Preserve the existing observation contract of
   `CHECKED-006` while evaluating stronger claims separately.
4. **Failure.** An optional inference with unknown, conflicting or exhausted
   evidence cannot publish a proof. A failed required traversal, corrupt wire
   record, unreadable input or missing mandatory metadata must propagate a
   typed failure before [folding proofs](../tools/clippy/semantic_rules.ouro#L793).
   [cm_proof_for](../tools/clippy/semantic_proof.ouro#L429) sets the completion
   flag. Its caller must establish completion first. A filtered empty proof
   list cannot stand in for error handling.
5. **Compatibility.** Keep [compiler checking](tcb.md#compiler-checking-boundary)
   and [native replay](tcb.md#native-replay) intact. Cached lint facts do not
   prove acceptance, source origin or import closure. Defer any rule needing
   unavailable checked type or erasure evidence. No new trusted component,
   source acceptance change or stage0 update is part of this proposal.

## Candidate rules

These tables cover the original 54 suggestions, including the three pilots.
They separate reusable laws from project policy and backend experiments.
All start outside the required profiles. “Test” means develop an isolated
oracle. “Hold” identifies missing evidence. “Merge” means extend the named
owner if there is a gap. A passing proof does not authorize an edit.

### Correctness and indexed data

| Proposal | Disposition and discriminating case |
| --- | --- |
| LOGIC-020 · past the end | Test `nth_maybe Nat (length Nat xs) xs` against a different list of unknown length. Bind the index slot separately. Yield to `COLLECTION-009` only for an actual overlapping proof. It covers [nth](../tools/clippy/semantic_quality.ouro#L16), leaving `nth_maybe Nat 2 (replicate Nat 7 2)` distinct. |
| LOGIC-021 · zero step | First proof pilot. Test both representations of zero. Descending endpoints are valid. |
| LOGIC-022 · short zip | Hold for an explicit equal-length contract. [zip_with](../std/listx.ouro#L170) with addition on `[1,2,3]` and `[4,5]` produces `[5,7]`. Intentional shifted zips are common counterexamples. |
| LOGIC-023 · zero width | Test [chunks and windows](../std/collections.ouro#L110) with width 0 or `Z` and known nonempty input. The result is empty. Exclude intentional boundary tests and unknown widths. |
| LOGIC-024 · saturating difference | Test `sub a b` under a proved `a < b` or `a ≤ b`. The result is zero. Do not assume the programmer meant to swap operands. Check existing `LOGIC-010`. |
| LOGIC-025 · incompatible bounds | Test `n < 4` followed by `n ≥ 5` on one immutable Nat in the dominated branch. Respect existing `REDUNDANT-027` and [LOGIC-008](../tools/clippy/semantic_calls.ouro#L153) for an independently constant inner test such as `n < 0`. |
| LOGIC-026 · checked word operation | Hold for a verified [intrinsic provider](../tools/clippy/semantic_registry.ouro#L239). Checked U8 addition of 255 and 1 fails. [u8_literal 256](../compiler/native/managed_word.ouro#L277) yields 0, so adding 1 succeeds. Interpret word values before arithmetic. |
| LOGIC-027 · narrowing | Test `u8_from_nat 255` and `u8_from_nat 256` under [the exact conversion](../compiler/native/lower_constants.ouro#L23). The second returns `Nothing`. A rejected typed literal belongs to the compiler. |
| LOGIC-028 · write width | Test `bytes_write_u8 data 0 300`. Check [bounds before width](../std/bytes.ouro#L229). Compare 255 and a short buffer. Suggest no wider write without room and an explicit wire format. |
| LOGIC-029 · pull budget | Test a direct [list iterator](../std/iter.ouro#L69) of length n. Budget n misses `IterDone`, less than n stops earlier, n + 1 suffices. Include n = 0 and [expected failures](../tests/practical_stdlib_tests.ouro#L508). Exclude arbitrary skipping or failing sources. |
| LOGIC-030 · replacing a map entry | Hold. [Replacement](../std/map.ouro#L22) can be intentional. Require the same literal key, different proved literal values, no intervening observation and a single consumer. Different node IDs cannot prove inequality. |
| LOGIC-031 · closed ascending bounds | Hold as a low-priority fact. [nat_range_closed](../std/num.ouro#L37) applied to 8 and 3 returns an empty list. A descending [NatRange](../std/range.ouro#L36) is valid. |
| LOGIC-032 · exact byte extent | Test [bytes_from_list_exact](../std/bytes.ouro#L155) on a short valid input, an invalid byte in budget and one extra byte. Distinguish length mismatch, invalid byte and input limit in evaluation order. Changing the index changes the type. Keep [negative tests](../tests/quality_bytes_regressions.ouro#L223) intentional. |
| LOGIC-033 · view end | Hold until a successful construction and identical index are known. [byte_view_read](../std/byte_view.ouro#L137) at the extent fails. Select the first argument for view provenance and test a different view, zero length and the last valid index. |
| LOGIC-034 and LOGIC-035 · units and labels | Project policy only. A change of domain through `Nat` or crossing endpoint labels needs a declared conversion or forwarding contract. Bounds and argument names alone cannot prove intent. |

### Cost of the analyzed program

These rules concern user code. Keep their evidence separate from the
linter timings above. Require proof of the relevant representation, demand,
sharing and callback behavior. Use proved bounds where available. For example,
`replicate Nat x 3` has length three even when `x` is unknown. For small
inputs, measure whether the suggested change is worth reporting.

| Proposal | Disposition and discriminating case |
| --- | --- |
| PERF-026 · reverse | Hold for target evidence. Distinguish the exact `reverse` definition from `reverse_lin` despite shared tags. The [C host](../runtime/ouro_rt.c#L2056) has a fast path. Check [managed append](../compiler/native/managed_list_append.ouro#L30) and more specific existing laws before claiming quadratic cost. |
| PERF-027 · insertion sort | Hold. [Insertion sort](../std/listx.ouro#L102) uses n−1 comparisons on ordered input and up to n(n−1)/2 in reverse order. Check actual bounds, stability and comparator laws. Include [small reference sorts](../tests/quality_input_tests.ouro#L43). |
| PERF-028 and PERF-029 · sorted data | Test repeated stable sort with the same pure total preorder. For `nub` after sorting, require equality to coincide with ordering equivalence, adjacent duplicates and the same surviving representative. Test all-equal and all-distinct inputs and verify [dedup_adjacent](../std/collections.ouro#L186) is visible. |
| PERF-030 · repeated lookup | Test [map_has followed by map_get](../std/map.ouro#L13) only when the entire hit branch returns the lookup of that same key and map, with the matching absence result on miss. A hit searches twice. A miss searches once. |
| PERF-031 and PERF-032 · materialization | Test size or rank through [ordered_set_to_list](../std/set.ouro#L134) and size through [queue_to_list](../std/queue.ouro#L18) or deque conversion. Compare stored size or [one-path selection](../std/set.ouro#L77). Exclude shared conversions and check the helper is visible. |
| PERF-033 and PERF-034 · byte counts | Hold for layout evidence. [bytes_to_list](../std/bytes.ouro#L134) reads a field. A traversal saving cannot satisfy a required allocation proof. Compare managed lists, [packed C bytes](../runtime/ouro_rt.c#L2148) and [Win64 string conversion](../compiler/native/managed_string_lists.ouro#L40). Preserve the distinction between bytes and scalars. |
| PERF-035 · string fold | Test an empty seed, exact append direction and the [target join implementation](../compiler/native/managed_string_join.ouro#L76). Compare `str_join "" parts` on empty, mixed-length and non-ASCII inputs. Exclude reversed folds and different separators. |
| PERF-036 · flatten after map | Production-source pilot above. The removable object is the outer mapped list. Do not count the output or each inner list as removed. |
| PERF-037 · collect mapped results | Test [list_traverse_result](../std/collections.ouro#L272) with two different failure values. Retain the first failure and success order. Require that skipping later callback evaluations is safe. |
| PERF-038 · first successful map | Test `nth_maybe Nat 0 (filter_map String Nat str_parse_nat parts)` against [find_map](../std/collections.ouro#L13). Check first, last and no hit. A miss still traverses the list. |
| PERF-039 · Boolean fold | Test [any and all](../std/listx.ouro#L36) separately. On empty input they return false and true respectively. Eager [map](../std/prelude.ouro#L16) can evaluate callbacks that the conditional recursion skips. Verify the target and reconcile the [Shed description](clippy_grade_firewall.md#rule-laws) before relying on short-circuiting. Require pure, total callbacks. |
| PERF-040 · loop invariant | Merge into `OURO-PERF004`. The [each_round fixture](../tests/analyze/perf_bad/conversion.ouro#L17) and [golden](../tests/analyze/golden/perf_bad.txt#L7) already cover one traversal of a captured value at a recursive site. Test the changed-value and exit-only paths. |
| PERF-041 · partial application | Keep in target research. Count closure allocations and captured environments separately. A [single capture](../compiler/native/managed_model.ouro#L434) such as `add offset` can live in the closure slot. |

Do not weaken the existing [collection proof](../tools/clippy/semantic_collections.ouro#L158)
to accommodate new cases. A binary comparator needs its own law. Avoided
traversal, avoided allocation and clearer naming are three different claims.

### Reliability

| Proposal | Disposition and discriminating case |
| --- | --- |
| ERROR-005 · error replacement | Test `result_from_maybe FsError String FsEmptyPath (result_to_maybe FsError String reply)`. Each original failure becomes the fallback. The [existing round trip](../tools/clippy/semantic_result_laws.ouro#L86) goes the other way. Keep deliberate normalization and [dynamic fallback](../tests/clippy_semantic/fixtures/result-expansion-good.ouro#L52) as controls. |
| ERROR-006 · constant error mapper | Hold for an explicit cause-preservation requirement and a callback-body proof. Test deliberate redaction. Avoid suggesting a renderer that exposes private path information by default. |
| ERROR-007 · required input | Hold for an explicit required-input policy. Use [the existing clean fallback](../tests/clippy_semantic/fixtures/explicit-default-policy.ouro) with and without that policy. A selected successful branch already belongs to `REDUNDANT-120`. |
| CHECKED-009 · no accepted exit code | Test [process_run_expected_codes](../std/processx.ouro#L35) with an empty list in a context that requires possible success. Include `[0,1]`, an unknown list and [deliberate rejection of zero](../tests/clippy_semantic/process_status.ouro#L26). Never guess the allowed statuses. |
| CHECKED-010 · capture and exit | Process pilot above. Track transport success and the observed child status separately. |
| CHECKED-011 · capture decoding | Prefer tests at both [decoder call sites](../std/process.ouro#L229). Compare just below, at and above each capture limit. Check `CHECKED-003` before proposing a second owner. |
| CHECKED-012 and CHECKED-013 · unconditional success | Hold as one analysis with separate write and release contracts. Model `do`, `io_bind` and `runtime_bind`. Test a forwarded status, a deliberate negative test and [a fatal failure handler](../runtime/managed_collect.ouro#L175). Losing the status does not establish that ownership was lost. |
| CHECKED-014 · nonzero success | Prefer a target ABI regression for [the Windows adapter](../runtime/platform/windows_x64.ouro#L33). Test 0, 1 and another nonzero value. A predicate visitor limited to `if` conditions misses a directly returned comparison. |

A test-only policy is sufficient for a pilot. Before enabling a policy rule,
identify who defines it, how the analyzer resolves it and what happens when
it is absent. Never infer a required input, expected status or authorization
from a function name. Keep the existing meaning of `cm_contract_policy`.

### Redundancy and maintainability

| Proposal | Disposition and discriminating case |
| --- | --- |
| REDUNDANT-030 and REDUNDANT-031 · reinjection | Extend E19 with proof that the callback returns its own parameter in the correct `Right`, `Just` or `Left` constructor. Compare a changed payload and a recovery that returns success. Keep the original result obligation through the [active call path](../tools/clippy/semantic_calls.ouro#L376). |
| REDUNDANT-032 · revalidation | Hold for a successful, unchanged indexed value. Test `bytes_with_length 3 (bytes_to_checked 3 block)` and the same projection with a different required size. A matching numeral alone cannot establish lineage. |
| REDUNDANT-033 · final propagation | Revisit after E13. Only an entire block containing a single final propagation is eligible. Require the operand's actual type and the surrounding expected type. A header may supply necessary inference context. |
| REDUNDANT-034 · erased parameters | Keep in checked research. Matching retained operands does not prove equal dependent terms or dispensable proof arguments. Follow [execution erasure](tcb.md#emission-and-proof-dependencies). |
| MAINT-018 and MAINT-019 · lookup and map helpers | Consider variants of [MAINT-016](clippy_grade_firewall.md#shared-implementations). Keep eager fallback semantics. Exclude the [helper's own body](../std/map.ouro#L18) and unavailable helpers. `map_pairs` is the underlying list, so no allocation claim follows. |
| MAINT-020 · scalar count | Test [utf8_length](../std/utf8_scalar.ouro#L77) after modeling a partial `length Nat` callback. Compare an invalid suffix, a supplementary scalar and a combining mark. Preserve `Nothing` on malformed input. |
| MAINT-021 · absolute difference | Merge with the visible-operation analysis. Check both directions of `sub`, swapped operands and equality. A reversed branch that always produces zero belongs to LOGIC-024. |

### Architecture

Keep these experiments opt-in. The [architecture projection](../tools/analyze/native_skeleton.ouro#L273)
intentionally removes information. Capture resolved uses from original
source before projection if a pilot needs them. Verify results against the
full path and [projection tests](../tests/native_analyze_projection.ouro#L28).

| Proposal | Missing premise and acceptance test |
| --- | --- |
| API006 · internal types in public signatures | Require a reviewed type-owner and public-facade map. The [API baseline](../quality/api_surface.tsv) records definitions and cannot establish internal ownership for all inductives. Keep `API004` distinct. Check a public facade and an actual exposed internal type. |
| ARCH006 · inherited names | Require an explicit direct-import policy. Preserve competing paths before import deduplication. Use [the practical library](practical_stdlib.md#finite-nat-ranges) as a deliberate inherited-name control. |
| ARCH007 · component cycles | Require a complete, stable component map. A file DAG can still produce a component cycle. Test A1 → B1 and B2 → A2 with no file cycle. Report one deterministic witness per nontrivial strongly connected component and retain all existing `ARCH001` witnesses. |
| ARCH008 · dependency budgets | Hold for an approved budget and comparable history. Separate an increased count from a changed dependency set. Replacing `{A,B}` by `{A,C}` keeps the count at two. Do not silently classify an unknown owner as internal. |

Do not add text-only equivalence, general recursion alarms, blanket rejection
of defaults, host-sized overflow checks on `Nat` or ownership claims based on
raw pointer spellings. Keep removed rules retired. When existing evidence
explains a site, improve that producer and retain its counterexamples.

## Automatic edits

Keep [the mechanical allowlist](../tools/fix/plan.ouro#L8) limited to
`dup-import`, `do-bind` and `double-semi`. Preserve the existing nine
review-only intents. No proposed rule grants edit authority. The compiler
can accept a rewrite that changes evaluation order, drops an effect, changes
visibility or loses an error.

| Work item | Required checks |
| --- | --- |
| F01 · proposal identity | [The planner](../tools/fix/plan.ouro#L23) compares range and replacement. [Certification](../tools/fix/proof.ouro#L77) also checks the rule. Preserve distinct reasons through coalescing. Submit the same deletion from two rules in both orders. An unrelated certificate cannot authorize it. |
| F02 · trivia | Keep a compound proposal together. A comment in one affected range blocks the existing group. Test one plain and one blocked occurrence, plus string data that looks like a comment. |
| F03 · proof trace | In tests, record intent, original range, round, certificate or refusal phase from [the checked plan](../tools/fix/plan.ouro#L110). Keep the public output stable. Exercise invalid spans, overlaps, lost trivia and no improvement. |
| F04 · convergence | Keep exact source-cycle detection and fuel. Test success on the last allowed round and exhaustion one round earlier. [Replan after formatting](../tools/fix/pipeline.ouro#L109) and check a reopened edit. |
| F05 · worker validation | Verify each transition in order and the final candidate separately. Distinguish original bytes from the [normalized checker input](../tools/fix/main.ouro#L142). The [worker protocol](../tools/fix/candidate_check.ouro#L97) expects one result for equal inputs and two otherwise. Reject malformed counts, missing or extra results, noisy exits and candidate rejection. |
| F06 · publication | Use [checked source publication](../tools/quality/source_write.ouro#L124). Simulate stale source, unexpected replacement, unreadable metadata and recovery failure. Verify actual files and both streams, including failures between rename and reread. |

**Review recovery separately.** [The recovery path](../tools/quality/source_write.ouro#L55)
can attempt restoration after a false existence result, including replacement
status 1177. [The C host](../runtime/ouro_io.c#L1276) can return false on
an attribute error. Distinguish absence from an indeterminate state before
overwriting anything. Preserve the unexpected version and the backup when
uncertain. After a successful restore rename, a failed verification must
report which paths still exist. Add fault injection to the
[replace suite](../scripts/fs_replace_suite.py#L303). These are source-review
risks. No fault injection was performed in this review.

Preserve [the review-only CLI behavior](../tests/native_fix_suite_review.ouro#L34).
With suggestions alone, `--check` returns 1 and `--write` returns 0, leaving
source unchanged, stdout empty and suggestions on stderr. For mixed cases
the review locations can refer to the candidate. Keep ambiguous binding
refusals and all required checks before publication.

## Release criteria

### Regression evidence

A case passes only if the intended consumer ran on the intended input.
Record source bytes, dependencies, selected families and profile with each
observation. Compare the ordered raw evidence, then the rendered findings
and process result. A test that checks only a subset of IDs cannot establish
the absence of extra warnings.

| Layer | Owning checks and additions |
| --- | --- |
| Language and dispatch | [Compiler lint tests](../tests/compiler_native_lint_tests.ouro), [precision scope](../tests/analyze/precision/lint.ouro), [native lint suite](../tests/native_lint_suite.ouro). Verify raw warnings, host filtering, exact locations, qualified names, multiple roots and failed children. Run `sh scripts/lint_suite.sh --phase=fixtures`. |
| Style and Strict | [Scanner events](../tests/quality_input_tests.ouro#L100), [native style cases](../tests/native_syntax_suite_style.ouro), [Strict fixtures](../tools/strict/fixtures.ouro#L190). Keep `codes` and `must_not` plus exact coordinates, multiplicity, ordering and policy mode. |
| Analyze | [Fixture contract](../tools/analyze/README.md#fixture-contract), base and drive separately, then `sh scripts/analyze_precision_suite.sh`. Compare ordered text with each reviewed golden, plus rejection, selected family, scope and count. |
| Shed | [Structural facts](../tests/clippy_structural_facts.ouro), [suppression cases](../scripts/clippy_grade_suite.py#L148), [precision cases](../tests/clippy_semantic/cases.json) and [wire tests](../tests/clippy_semantic/session_wire.ouro). Run the [validation sequence](clippy_grade_firewall.md#validation-commands), including rules, laws, precision and the Shed phase. |
| Fix | [Proofs](../tests/fix_proofs.ouro), [precision](../tests/fix_precision.ouro), [laws](../tests/fix_laws.ouro) and [native checker tests](../tests/native_fix_suite_checker.ouro). Verify exact source and import closure, convergence, parser and checker failures, publication and restoration. |

For Shed, the [bad-case client](../scripts/clippy_grade_suite.py#L951)
checks for missing codes and the [precision model](../tests/native_clippy_precision_model.ouro#L158)
compares sorted IDs. Do not put an unsupported `must_not` key into a Shed
manifest. Supplement those assertions with exact ordered records in the owning
suite. Compare rule, module, declaration, occurrence, range, evidence,
level, suppression and witness. Check the original raw proof order separately
from display order. Respect the [native catalog constraints](../tests/native_clippy_precision_model.ouro#L69)
of 270 cases, 9 rejections and 145 expected ID occurrences at this revision.
If fixtures change, review the exact new totals, schema, native clients and
[law protocol](../tests/native_clippy_probe_model.ouro#L525) together.
Preserve existing positive, negative, rejection and count assertions.

### Quality and adoption

1. **Freeze the baseline.** Save the ordered root inventory, import closure,
   exact inputs, binary and registry identities, profile and output streams.
   Start with the narrow case that fails today. For every intended change
   name the old result, target result and unchanged control. Keep failures
   unrelated to the change visible.
2. **Check invariants.** Rename a binder without capture, qualify an import
   and change trivia. Equivalent inputs should preserve the semantic verdict
   after mapping positions. Change a single provider, field, slot, effect,
   file version or branch and require the affected proof to be recomputed.
   Inject missing metadata, budget exhaustion and malformed protocol records.
3. **Measure on a fixed corpus.** Review production, samples and deliberate
   negative tests separately. Select negatives independently of analyzer
   output. Label each rule and site for semantic truth and usefulness. An
   intentional error-path test may make a true observation unhelpful. Keep
   disputed and unreviewed cases separate. Withhold an independent set of
   labeled cases for final evaluation.
4. **Report denominators.** Match by rule, origin and obligation, at most
   once per expected site. Count duplicates, wrong locations, missing roots,
   rejections and incomplete analyses separately. Compute precision as
   TP / (TP + FP) on reviewed reports and recall as TP / (TP + FN) only on
   exhaustively labeled inputs. Show counts before and after suppression,
   by profile. Report undefined ratios as unavailable. JSON can retain
   suppressed rows absent from SARIF. Compare [their intended projections](../scripts/shed.py#L148).
5. **Decide per rule.** A pilot needs a reviewed useful case beyond its
   synthetic positives, an independent counterexample and an acceptable
   measured cost. Keep it off if the evidence is missing. Require no
   unresolved new blocking false positives, no lost required finding and
   no unexplained golden, stream or status change. Review the impact in
   every command before enabling any level. Even a warning can fail lint.
6. **Integrate deliberately.** Update producers, proof validation, registry,
   diagnostics, tests and canonical documentation together. Run the
   [applicable CI matrix](ci.md#validation-matrix). Withdraw a regressing
   pilot or optimization independently. Preserve the previous checks,
   baselines, hash validation and compiler acceptance requirements.

For the first change, reproduce the four import rows in E01 and the
file-policy pair in the drive. Fix the two permission decisions, keep the
positive controls and compare the affected trust goldens. Review definition
allowances and suppressions in their own changes. Each step should leave an
independently testable improvement.
