# zuray: roadmap

Status: approved 2026-12-29. Implements [design.md](design.md).
Target: v0.1.0, the first CRAN release.
Tracking: [v0.1.0 (#1)](https://github.com/pedrobtz/zuray/issues/1), with one
sub-issue per stage.

The go/no-go spike is done (2026-12-28, [design §9](design.md#9-the-spike-and-the-roadmap)).
Its branches are throwaway; Stage 1 rebuilds the work properly.

## Stages

| Stage | Title | CI | Issue | Pull request | Done |
| --- | --- | --- | --- | --- | --- |
| 0 | [Package identity](#stage-0--package-identity) | quick | [#2](https://github.com/pedrobtz/zuray/issues/2) | [#15](https://github.com/pedrobtz/zuray/pull/15) | 2026-12-29 |
| 1 | [Vendored engine](#stage-1--vendored-engine) | full | [#3](https://github.com/pedrobtz/zuray/issues/3) | [#16](https://github.com/pedrobtz/zuray/pull/16) | 2026-12-29 |
| 2 | [Runtime and interrupts](#stage-2--runtime-and-interrupts) | full | [#4](https://github.com/pedrobtz/zuray/issues/4) | [#18](https://github.com/pedrobtz/zuray/pull/18) | 2026-12-29 |
| 3 | [Tables and types](#stage-3--tables-and-types) | full | [#5](https://github.com/pedrobtz/zuray/issues/5) | [#19](https://github.com/pedrobtz/zuray/pull/19) | 2026-12-29 |
| 3b | [Exact times with zutempo](#stage-3b--exact-times-with-zutempo) | full | [#20](https://github.com/pedrobtz/zuray/issues/20) | [#22](https://github.com/pedrobtz/zuray/pull/22) | 2026-12-29 |
| 4 | [Row verbs](#stage-4--row-verbs) | quick | [#6](https://github.com/pedrobtz/zuray/issues/6) | [#25](https://github.com/pedrobtz/zuray/pull/25) | 2026-12-29 |
| 5 | [Groups, joins and pivot](#stage-5--groups-joins-and-pivot) | quick | [#7](https://github.com/pedrobtz/zuray/issues/7) | [#26](https://github.com/pedrobtz/zuray/pull/26) | 2026-12-29 |
| 6 | [As-of and window joins](#stage-6--as-of-and-window-joins) | quick | [#8](https://github.com/pedrobtz/zuray/issues/8) | [#29](https://github.com/pedrobtz/zuray/pull/29) | 2026-12-29 |
| 7 | [On-disk store](#stage-7--on-disk-store) | full | [#9](https://github.com/pedrobtz/zuray/issues/9) | [#32](https://github.com/pedrobtz/zuray/pull/32) | 2026-12-30 |
| 8 | [Assurance](#stage-8--assurance) | quick | [#10](https://github.com/pedrobtz/zuray/issues/10) | [#35](https://github.com/pedrobtz/zuray/pull/35) | 2026-12-30 |
| 9 | [Full CI](#stage-9--full-ci) | full | [#11](https://github.com/pedrobtz/zuray/issues/11) | [#36](https://github.com/pedrobtz/zuray/pull/36), [#37](https://github.com/pedrobtz/zuray/pull/37), [#38](https://github.com/pedrobtz/zuray/pull/38) | 2026-12-30 |
| 10 | [v0.1.0 readiness](#stage-10--v010-readiness) | full | [#12](https://github.com/pedrobtz/zuray/issues/12) | [#39](https://github.com/pedrobtz/zuray/pull/39) | 2026-12-30 |
| 11 | [Review](#stage-11--review) | full | [#13](https://github.com/pedrobtz/zuray/issues/13) | [#69](https://github.com/pedrobtz/zuray/pull/69), [#70](https://github.com/pedrobtz/zuray/pull/70) | 2026-12-31 |

## Stage 0 — Package identity

**Issue.** [#2](https://github.com/pedrobtz/zuray/issues/2), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `quick`.

**Goal.** The package has its real metadata, and CI and the assurance file are
ready for compiled code.

**Work.**

- `DESCRIPTION`: Title, Description, `Authors@R` with Anton Kundenko as `cph`
  for Rayforce, `SystemRequirements: USE_C17`, and the test-only `Suggests`.
- `inst/COPYRIGHTS`, and the `NEWS.md` heading.
- `.agents/assurance.md` with kinds `compiled`, `untrusted-input`,
  `lifecycle` and `emits`, and an `assurance.yaml` caller with
  `ungated-jobs: fail`.
- `R-CMD-check.yaml`: add the Windows R-devel runner row.
- `tools/ci-run-tests.R`: runs the suite shuffled, prints its seed, and
  measures coverage.

**Tests.**

- Shuffled runner: a deliberately failing test makes it exit non-zero, tried
  once by hand and recorded in the pull request.

**Exit criteria.**

- The quick profile is green in under five minutes.
- `assurance.yaml` passes, with every open row a `gap` that links an issue.
- No placeholder text is left in `DESCRIPTION`.

**Design.** The header, and [§2](design.md#2-scope).

**Deviation (2026-12-29).** `Suggests` gains no test-only package in this
stage: nothing here uses one, and an unused `Suggests` slows CI. `callr` is
added in Stage 2; `bit64`, `hms`, `tibble` and `data.table` in the stage
whose tests first use them. Only `testthat` is raised, to 3.2.0, as the
design asks. The shuffled runner itself needs `testthat` 3.3.0 for
`shuffle`, which CI installs.

**Note (2026-12-29).** The quick profile is close to the five-minute limit and
can exceed it: the `clang23` job took 4m54s, 5m33s and 4m22s on three runs
before the engine exists. Most of it installs dependencies from source, `sass`
for the vignette's `rmarkdown` alone taking 2m on the slow run. No check was
trimmed. Stage 1, which has to tune this job for the engine's compile time,
takes it over.

## Stage 1 — Vendored engine

**Issue.** [#3](https://github.com/pedrobtz/zuray/issues/3), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — first compiled code and a vendored library, with Windows-only
patches that the quick profile does not build`.

**Goal.** Rayforce v3.6.0 compiles into the package on every platform, from
sources anyone can reproduce, and passes upstream's own query tests.

**Work.**

- The vendored tree, its patches as separate files with reasons, the script
  that fetches and patches it, and a verifier run by the shared `vendor.yml`.
- Networking stubs, the output redirect with its worker queue, and the
  fatal-error flag, all in first-party C that builds without R.
- `tests/c/`: a C test binary that builds without R, and a runner for
  upstream's `.rfl` files. It can see query results and errors, but not
  R-level behaviour.
- A CI job for the upstream suite on the patched and unpatched builds, run
  only under the full profile. This time it builds upstream's standalone
  program, so the 88 files that failed in both builds can run.
- A symbol check on the built library, native-checks and gctorture callers.
- Compiler caching for CI, and the cause of the 30 MB Linux install.

**Tests.**

- Vendored tree: upstream's tag plus exactly the recorded patches, by the
  vendor verifier.
- Query results: the unpatched build of the same tag, over upstream's `.rfl`
  files, in the upstream-suite job.
- Forbidden symbols: `nm -u` finds no `abort`, `exit`, `stdout` or `stderr`.
  Seen to fail on an unpatched object.
- Fatal-error flag: a forced failure at each patched `abort()` site returns
  to the caller with the flag set, in `tests/c/test_host.c`.
- Output from a worker: the exact text arrives once, on the main thread, in
  `tests/c/test_host.c`.

**Exit criteria.**

- `R CMD check --as-cran` has no errors, warnings or notes on the full
  profile.
- Every `.rfl` file that passes only on the unpatched build is on the list of
  known exceptions with its reason.
- ASan, UBSan and Valgrind are clean over the C tests. A finding in upstream's
  code is patched or filed upstream.
- The quick profile finishes in under five minutes with the engine compiled,
  or this roadmap records what was tuned and the time reached.

**Design.** [§4.1](design.md#41-vendoring), [§4.2](design.md#42-build),
[§4.4](design.md#44-what-crans-compiled-code-checks-flag); D3, D4, D5, D17.

**Deviation (2026-12-29).**

- The engine leaks an array where it aborted for want of memory (patch 0004,
  four places). Nothing is wrong afterwards, so the fatal flag is not set
  there, which the test list above asked for.
- `DESCRIPTION` no longer asks for C17, which Stage 0 added
  ([§4.2](design.md#42-build)).
- No compiler caching: the shared workflows have no input for it. They compile
  with `-j4` where they take an `env` input; lto, valgrind, rchk, analyzers
  and coverage have none.
- A file on the list of exceptions stops at its first failing line, so
  upstream's tests after that line do not run on this build.
- The analyzers job skips the engine. In 45 minutes `-fanalyzer` finished 34 of
  its 122 files. It reported three things there, all wrong: a spin lock and a
  hash probe called infinite loops, and a null pointer that the byte count
  rules out. The engine has ASan, UBSan and Valgrind instead.

**Quick profile (2026-12-29).** Not under five minutes. Tuned: `-j4`, and
binaries of the dependencies on R-devel (`tools/ci-binaries.R`). `clang23` went
from 6m47s to 2m59s. The time reached is 11m33s: UBSan, with gcc and with
clang, compiles the engine twice. LTO takes 7m56s, because it compiles with one
process, and R CMD check on Ubuntu 3m54s. Going lower means running UBSan or LTO
under the full profile only, which was not done.

**For Stage 7.** On Windows the engine cannot create a directory from an
absolute path on another drive than the current one: `ray_mkdir_p()` starts
with `CreateDirectory("C:")`, which fails there with "access denied".

## Stage 2 — Runtime and interrupts

**Issue.** [#4](https://github.com/pedrobtz/zuray/issues/4), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — native handles, worker threads and a Windows-only Ctrl-C path`.
Dispatch gctorture at step 100 before merging.

**Goal.** R starts one engine, runs Rayfall text in it, stops it with Ctrl-C,
and survives errors and forks.

**Work.**

- `ray_runtime_info()`, `ray_set_threads()` and the start and unload of the
  runtime, with two threads under `R CMD check`.
- `ray_eval()` for source text, returning scalars, and an engine handle for
  anything else until Stage 3.
- Engine handles with finalisers, a guard against re-entry, and finalisers
  that wait while a query runs.
- Interrupt handling, including discarding the result.
- The fork guard.
- Classed errors for engine, fatal, interrupt and fork cases.
- Test helpers: one starts a fresh R process and sends it Ctrl-C (`callr`),
  on Windows too.

**Tests.**

- `ray_eval()` scalars: base R's answer to the same arithmetic, in
  `test-eval.R`.
- Engine error: classed, carrying upstream's message, and the next query is
  still right, in `test-eval.R`.
- Ctrl-C during a group-by, a sort and an as-of join: an R interrupt within
  one second, no value returned, and the next query equal to its known
  answer, in `test-interrupt.R`.
- Interrupt after the engine has finished but before the return: result
  discarded, in `test-interrupt.R`.
- Threads: 1, 2 and the machine's maximum give the same grouped integer
  sums; 0 and `NA` are refused, in `test-runtime.R`.
- `.sys.exec`: a classed error, and the command did not run (it would have
  created a file), in `test-eval.R`.
- Fork: every entry point in a `parallel::mclapply()` child raises the fork
  error, and the parent still answers correctly after the child exits, in
  `test-fork.R`.
- Handles: used after unload, released twice, and collected during a query,
  in `test-handles.R`.
- Out of memory: a query under a small address-space limit raises a classed
  error and the session goes on, in `test-memory.R` (Linux).

**Exit criteria.**

- Every test above exists and was seen to fail.
- `threadcheck` finds no R call on a worker thread.
- Ctrl-C is tested on Windows. If CI cannot send it, the documentation and
  `.agents/assurance.md` say that it is unverified there.
- The handle row in `.agents/assurance.md` is filled.

**Design.** [§4.3](design.md#43-runtime-and-global-state),
[§4.5](design.md#45-interrupts); D13, D14, D15.

**Deviation (2026-12-29).**

- `threadcheck` runs the whole suite under an R that ends when another thread
  calls its memory manager. It sees only what the suite makes the engine's
  threads do.
- `.sys.cmd` hands unknown commands to the shell, so it is disabled with
  `.sys.exec` (patch 0007). Upstream's own tests need the shell, so the C test
  build keeps it.
- When memory runs out while the engine fills its table of functions, the
  error is fatal: the session goes on, but the engine needs a new one (patch
  0008).

**For Stage 3.** `scalar()` in `src/zuray.c` leaves dates, times and the
narrower number types as handles.

**For Stage 6.** For about two thirds of an as-of join the engine does not
look for an interrupt: 0.10 s of a 0.15 s query on 5 million rows. That grows
with the rows, so a much larger join stops late.

**For Stage 7.** The engine starts one more thread on Linux, to write files
back, when a store is first written. That happens during a query, where
signals are not blocked, so it could run a signal handler of R's.

## Stage 3 — Tables and types

**Issue.** [#5](https://github.com/pedrobtz/zuray/issues/5), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — C code that allocates and protects R objects, which every later
stage builds on`. Dispatch gctorture at step 100 before merging.

**Goal.** Data frames go into the engine and come back unchanged, or are refused
with an error that names the column.

**Work.**

- `ray_table()`, `as.data.frame()` and a tibble method, for every type in the
  design.
- `ray_eval(src, ...)` with R values bound as names, and tables returned.
- The conversion loops in C that builds without R.
- Classed errors for the refused values, and the `lossy` and `strings`
  options.

**Tests.**

- Every type: `identical()` to the input after a round trip, with `NA`, zero
  rows, one row, and dates before 1970 and 2000, in `test-types.R`.
- What the engine really holds: Rayfall's printed value for known dates,
  times and timestamps, so two opposite errors cannot cancel, in
  `test-types.R`.
- Refusals: `NA` in a logical, `""`, `Inf`, a fractional `Date` and
  sub-millisecond `hms`, each at the first, middle and last row, and nothing
  is left in the engine, in `test-refuse.R`.
- `lossy = "null"`: the same columns with `NA` put in by hand, in
  `test-refuse.R`.
- `POSIXct`: 100,000 random microsecond stamps come back equal, in
  `test-types.R`.
- Integer limits: `.Machine$integer.max` and its negative, and the largest
  and smallest `integer64`, in `test-types.R`.
- Text: UTF-8, latin1 input, and names that are not valid R names, in
  `test-types.R`.
- `strings`: the named column is `STR` in the engine and comes back equal; an
  unknown column name is refused, in `test-types.R`.
- Hostile session (`LC_ALL=C`, `OutDec`, `scipen`, `digits`): the same
  results, in `test-types.R`.

**Exit criteria.**

- Every type in design §6 has a round-trip test and, where it can be refused,
  a refusal test.
- ASan, Valgrind, rchk and the step-100 gctorture run are green.

**Design.** [§6](design.md#6-types); D2, D11, D12, D16, D18.

**Deviation (2026-12-29).**

- 64-bit results are zuint's `int64` and no longer `bit64`'s `integer64` (D18).
  `zuint` is in `Suggests`, with a `Remotes` entry that Stage 10 settles.
- The design left open what a name in `ray_eval(src, ...)` may be and how long
  it lasts, and what happens to several values and types. §5 and §6 now say.

**For Stage 4.** `eval_handle(text, values)` in `R/eval.R` runs a query and
returns a handle, without a copy to R. `table_info()` in `R/table.R` gives a
table's names and engine types. A query's result has no R side: the time zone,
factor levels and units of its columns are lost unless the verb carries them
over from the table's template. `copy_out()` takes a template.

**For Stage 5.** The engine makes a list column when a group has several
values. That is a `zuray_value_error`.

**For Stage 7.** A partitioned column (`PARTED`) is a `zuray_value_error` until
then.

## Stage 3b — Exact times with zutempo

**Issue.** [#20](https://github.com/pedrobtz/zuray/issues/20), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — C code that converts and allocates, which the verbs build on`.
Dispatch gctorture at step 100 before merging.

**Goal.** zutempo's times go into the engine and come back to the nanosecond,
and any result can be read as zutempo's.

Added on 2026-12-29, after Stage 3: base R's times are doubles and are rounded
to the nearest nanosecond, zutempo's are exact. It comes before the verbs
because they carry each column's R type along. It is numbered 3b so that the
later stages keep their numbers.

**Work.**

- `instant`, `plain_date`, `plain_time` and `duration` columns in `ray_table()`
  and as values in `ray_eval()`.
- `times = "zutempo"` in `as.data.frame()`, `as_tibble()` and `ray_eval()`.
- The conversion loops in `src/zuray_convert.c`, without R.
- `zutempo` in `Suggests` and `Remotes`. Nothing needs it unless asked for.

**Tests.**

- Each of the four types: `identical()` after a round trip, with `NA`, zero
  rows, one row, and moments before 1970 and 2000, in `test-zutempo.R`. A
  `duration` compares by `duration_compare()`, and by its documented form.
- 100,000 random nanosecond instants (fixed seed): equal to the input, and to
  zutempo's own `epoch_nanoseconds()`, in `test-zutempo.R`.
- What the engine holds: Rayfall's printed value for known times, written by
  hand, in `test-zutempo.R`.
- Limits: the first and last nanosecond of the engine's range and one either
  side, in `tests/c/test_convert.c` and `test-zutempo.R`.
- Refusals: years, months or weeks in a `duration`, a `plain_time` finer than a
  millisecond, a time out of range, and the types left out, each a
  `zuray_value_error` with the column, and the row where one value is at fault,
  and nothing left in the engine, in `test-zutempo.R`.
- `times`: the same query read both ways agrees to what a double can hold; the
  default is unchanged, in `test-zutempo.R`.
- Without zutempo: a classed condition that names it, in a process that cannot
  load it, in `test-zutempo.R`.

**Exit criteria.**

- Every line above holds, and runs in at least one CI leg with zutempo 0.1.0.
- ASan, Valgrind, rchk and the step-100 gctorture run are green.

**Deviation** (2026-12-29). CI ran zutempo's `main`, 0.1.0.9000, which `Remotes`
installs, and not 0.1.0. The suite ran with 0.1.0 itself only on macOS, by hand.

**Design.** [§6.1](design.md#61-exact-times-with-zutempo); D19.

**For Stage 4.** `ray_collect(q, times = NULL)` calls `check_times()` first, so
that a missing zutempo is an error before the query runs, and gives its answer to
`frame_out(handle, call, times = )`. A column that a verb passes on unchanged
should keep its template, or an `instant` comes back as a `POSIXct`.
`frame_out()` takes the templates from the handle, and a query's result has none:
carry them in the lazy query, by column, and only for a column whose engine type
is still the same. `is_exact()` decides per column from the type, the template
and `times`; `copy_out()` takes its answer.

## Stage 4 — Row verbs

**Issue.** [#6](https://github.com/pedrobtz/zuray/issues/6), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `quick`.

**Goal.** The translator from R expressions to Rayfall exists, and filter,
select and sort use it with R's answers.

**Work.**

- The lazy query object, `ray_collect()` (with `times`, as in Stage 3b) and
  `ray_explain()`.
- The expression translator: column checks, safe names, null guards, integer
  overflow, `%in%`, and the error for an unknown function.
- The check for rebound builtins.
- `ray_filter()`, `ray_select()` and `ray_arrange()`.
- `helper-oracle.R`: runs one expression in the engine and in base R and
  compares the two.

**Tests.**

- Every translated function: base R on the same data, over a grid of types
  that includes `NA`, `NaN`, zero, negatives and empty columns, in
  `test-translate.R`.
- Random nested expressions from the supported set (fixed seed): base R, in
  `test-translate.R`.
- Integer overflow: results at `.Machine$integer.max` and one either side, in
  `test-translate.R`.
- Sort: `data.table::setorderv(na.last = TRUE)`, with ties and several keys,
  in `test-arrange.R`.
- Names: columns called `by`, `where`, `sum` and `Sepal.Length` give the same
  result as plain names, in `test-names.R`.
- Missing column, unsupported function, and a rebound `sum`: a classed error
  that names it, in `test-translate.R`.
- `ray_explain()`: the printed query, run through `ray_eval()`, gives the
  same rows, in `test-explain.R`.

**Exit criteria.**

- Every function in design §5 that these verbs accept is in the grid.
- Removing one null guard makes a test fail; shown in the pull request.

**Design.** [§5](design.md#5-public-r-api-proposed),
[§5.1](design.md#51-translation), [§5.2](design.md#52-matching-r); D7, D9, D10.

**Deviations** (2026-12-29).

- `setorderv(na.last = TRUE)` of data.table 1.18.4 puts the `NA` of a descending
  integer key first when it comes after a double. So the test gives data.table
  the place of `NA` as keys of their own.
- `%%` and `%/%` of doubles are compared with an exact division in
  `helper-oracle.R`, not with base R, whose answer depends on the machine's
  `long double`: CI on x86_64 failed where arm64 passed. The division is itself
  compared with fractions worked out by hand, and with base R within its rounding.
- No verb calls `sum` before Stage 5. The rebound `sum` is tested on the check
  itself, and `<`, `nil?` and `select` through a query.

**For Stage 5.** `translate(expr, scope)` in `R/translate.R` returns a node:
`kind`, `value` (a Rayfall tree, or `yes` and `no` for a logical), `nullable`.
Aggregates are entries in `translators`, and leave `aggregates`, the list of
names to refuse; the row verbs still have to refuse them, so `new_scope()` needs
to say which verb asks. `three_valued()` is a logical as a number. A query's
`from` is any tree that gives a table, and each of its `columns` has an `id`, a
`type` and a `template`: `ray_group()` puts its result there and calls `nested()`.
Put a rebound `sum` through a query. Arguments before `...` start with a dot
([§5](design.md#5-public-r-api-proposed)).

**For Stages 5 and 6.** A join reads two queries. Give the second one's columns
new ids, because both begin at `c1`; `rayfall_text()` names the tables `t`, `t2`.
A key that is a factor, or an `int64` against a double, needs the care of
`compare()`.

**For Stage 7.** `as_query()` takes what has the class `zuray_table` and an answer
from `table_info()`. A mapped table needs no more, if its columns have R types.

## Stage 5 — Groups, joins and pivot

**Issue.** [#7](https://github.com/pedrobtz/zuray/issues/7), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `quick`.

**Goal.** Grouped aggregates, inner and left joins, and pivots match
`data.table`.

**Work.**

- `ray_group()` with every aggregate in the design and `na.rm`.
- `ray_join()` and `ray_pivot()`.

**Tests.**

- Each aggregate with `na.rm` true and false: `data.table`, over groups that
  are all `NA`, partly `NA`, and of size one, in `test-group.R`.
- `sd()`, `var()` and `mean()`: `data.table`, within a relative tolerance of
  1e-9, in `test-group.R`.
- `first()` and `last()` on columns with `NA`: `data.table`, in
  `test-group.R`.
- Integer sums past 2^31: `bit64` in `data.table`, in `test-group.R`; the
  engine's come back as zuint's `int64`, so compare the values.
- Joins: `merge()` in `data.table`, with duplicate, missing and `NA` keys,
  after sorting both sides, in `test-join.R`.
- The same non-key column in both tables: a classed error, in `test-join.R`.
- Pivot: `data.table::dcast()`, with missing cells, in `test-pivot.R`.

**Exit criteria.**

- Every aggregate in design §5 is compared with `data.table`.
- A 1-million-row grouped sum, timed with and without the `NA` handling, is
  reported in the pull request.

**Design.** [§5](design.md#5-public-r-api-proposed),
[§5.2](design.md#52-matching-r); D10.

**Deviations** (2026-12-29).

- `first()` and `last()` need no row numbers
  ([§5.2](design.md#52-matching-r)).
- Where data.table gives `Inf` or `NaN`, and bit64 its largest integer, for no
  values, the tests expect `NA` ([§5.2](design.md#52-matching-r)).

**For Stage 6.** `join_sides(x, y, on, gaps, call)` in `R/join.R` gives two queries
as trees with the same names for the keys, no other name in both, the ids and the
types of the result: put `asof-join` or `window-join` before them. `gaps = TRUE`
makes the logicals of `y` able to be `NA`. `match_types()` makes keys one type or
refuses them, and takes a time as any other key. It makes text `STR` if one side
is, which the as-of and window joins do not accept. An `NA` key matches an `NA` in
inner and left joins only. `aggregate_node()` in `R/group.R` gives an aggregate as
the engine's calls and a guard on them, which a window join can use if it takes
several calls. Two rules of the engine's that cost time: in a `select` an
expression reads the columns made before it; and over no rows `(as 'STR k)` is a
list if `k` was made before it, so put helper columns first.

**For Stage 7.** `ray_pivot()` reads the values of `cols` twice, when it is called
and when it runs. A table that changes on disk in between would have its columns
misnamed.

## Stage 6 — As-of and window joins

**Issue.** [#8](https://github.com/pedrobtz/zuray/issues/8), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `quick`.

**Goal.** The joins that justify the package match `data.table` on exact, early
and missing times.

**Work.**

- `ray_asof_join()` and `ray_window_join()`.
- Expression arguments computed as columns first, and `median` refused.
- An upstream issue for each engine bug that is worked around, once the
  maintainer agrees to file it.

**Tests.**

- As-of join: `data.table` rolling join, with equal times, a time before the
  first quote, duplicate quote times, `NA` keys and unsorted input, in
  `test-asof.R`.
- Window join: `data.table` non-equi join with `by = .EACHI`, at the window's
  exact edges and one nanosecond either side, and with empty windows, in
  `test-window.R`.
- Expression argument: the same join on a column computed beforehand, in
  `test-window.R`.
- `median` in a window: a classed error, in `test-window.R`.
- Ctrl-C during a window join: no table is returned, in `test-interrupt.R`.

**Exit criteria.**

- Both joins match the oracle on random data with a fixed seed, for 1 and 2
  threads.
- The documentation states which end of the window is included, and a test
  proves it.

**Design.** [§5.2](design.md#52-matching-r); D1, D13.

**Deviations** (2026-12-29).

- No issue was opened upstream for the engine's faults: that waits for the
  maintainer. They are in
  [#28](https://github.com/pedrobtz/zuray/issues/28). **Resolved** in zuray's copy by
  patches 0018 and 0019 (2026-12-30).
- Ctrl-C does not stop an as-of join, nor the sort in a window join
  ([§4.5](design.md#45-interrupts)). The result is dropped, but late: after up to 7.3 s
  for 10 million rows in no order. The documentation says so. The acceptance
  criterion of one second (design §11) does not hold for these. **Resolved**
  (2026-12-29) by [#30](https://github.com/pedrobtz/zuray/pull/30), a pull request
  between this stage and the next that also mends the crash of
  [#27](https://github.com/pedrobtz/zuray/issues/27).

**For Stage 7.** Neither join has been tried on a table from a store, mapped or
partitioned. `ray_asof_join()` sorts a copy of `y` in memory unless its times are in
order from the first row to the last. A store in order within each symbol or day alone
is not, although the engine could join it as it is (`in_order()` in `R/asof.R`; #30).
But a table parted by symbol has the engine's index of parts, and an as-of join searches
that from the start for each symbol: 16 s for 100,000 of them. Time it before joining
such a table as it is. A window join reads `y` more than once, by the name `y` in its text. Two
rules for new queries: `every_row()` in `R/window.R` keeps the type of a constant where
there are no rows; and a column made from another new one in the same `select` loses its
type there, so make it in a `select` around that one, as `with_later()` does.

## Stage 7 — On-disk store

**Issue.** [#9](https://github.com/pedrobtz/zuray/issues/9), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — reads files the package did not write, and mapped files behave
differently on Windows`.

**Goal.** A table written in one session opens in another without being loaded,
and damaged files give an error, not a crash.

**Work.**

- First, a trial in Windows CI: run the test suite's `.sys.exec` commands with
  Rtools' `sh` instead of `cmd.exe`, in the test build only (added
  2026-12-29). Upstream marks 272 of its `.rfl` files as needing a POSIX shell,
  many of them about stores and CSV, so they are skipped on Windows.
- `ray_write_splayed()`, with and without partitions, and `ray_open()`.
- The format-version record and the refusal of newer ones.
- What happens when a table is overwritten or deleted while it is open, on
  each platform.
- A fuzz harness for opening damaged stores. It starts from a valid store and
  checks that every table it accepts has columns of equal length.

**Tests.**

- Round trip through a new R process: `identical()` to the input for every
  type, in `test-store.R`.
- Compatibility: unpatched upstream reads our store and we read upstream's,
  in the upstream-suite job.
- Every verb on an opened store: the same verb on the in-memory table, in
  `test-store.R`.
- Partitions: a filter on the date equals the in-memory filter, across an
  empty and a missing date, in `test-store.R`.
- Not loaded: the engine's heap in `ray_runtime_info()` grows by far less than
  the table's size on open, in `test-store.R`.
- Damage: a file cut at each header boundary and one byte either side, and a
  missing column file, give a classed error, in `test-store-damage.R`.
- Version: the current version opens and the next one is refused, in
  `test-store-damage.R`.
- Overwritten or deleted while open: the documented result on each platform,
  in `test-store.R`.

**Exit criteria.**

- The fuzz harness runs in CI with a `reach-floor`, and no crash is open.
- The Windows trial has a result: the files that now run are in the suite, with
  any failure listed and explained in `tests/c/rfl-known.txt`, or this roadmap
  records why it did not work.
- The store rows in `.agents/assurance.md` are filled.

**Design.** [§7](design.md#7-the-splayed-and-partitioned-store); D6.

**The Windows trial** (2026-12-30). It works. The test build sends the commands of the
suite to Rtools' `sh` (`tests/c/win_sh.c`), so 184 of the 272 files run that were skipped.
The other 88 start upstream's own program, which does not compile on Windows. The files
that stop, each with its reason, are in `tests/c/rfl-known.txt`. One of them showed a fault
that gave wrong text without an error: a symbol file that had taken the place of another
was not noticed on Windows. Patch 0014 mends it.

**Deviations** (2026-12-30).

- The engine does not use an index that is in a file (patch 0012), because it trusts what
  is in one, and a damaged one leads outside the column. So a filter on a column other than
  the date reads every partition, and 35 of upstream's files stop where they ask for an
  index ([§7](design.md#7-the-splayed-and-partitioned-store)). This also settles the slow
  search of [#31](https://github.com/pedrobtz/zuray/issues/31) for a table from a store. A
  table that the text of `ray_eval()` parts in memory still has it.
- `ray_asof_join()` still sorts a copy of a `y` whose rows are in order within each symbol
  or day alone. The help says so.

**For Stage 8.** `src/zuray_store.c` is new C with many checks, which mutation testing
should read first: damaged files that one check lets through are often refused by the
engine, so `test-store-damage.R` compares the words of the message. The functions that
write (`publish()` and its undo) are the least covered: their failures need a full disk or
a lack of permission.

## Stage 8 — Assurance

**Issue.** [#10](https://github.com/pedrobtz/zuray/issues/10), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `quick`.

**Goal.** Every check the assurance rules ask for runs, and its results have been
read.

**Work.**

- `alloc-failure` over a short driver. It covers `malloc` in the package's own
  code. The engine takes its memory from `mmap`, so Stage 2's memory-limit
  test covers that part.
- `mutation` on a schedule, over the package's own C and not the vendored
  code.
- Read the surviving mutants, the fuzz-reach gaps and the native coverage
  gaps. File each missing oracle as an issue.

**Tests.**

- Each missing oracle found: a test that kills the mutant or covers the gap,
  in the file of the behaviour it belongs to.

**Exit criteria.**

- `assurance.yaml` is green with every row filled.
- Each remaining gap is closed, or moved under "After 0.1.0" with a reason.

**Design.** [§8](design.md#8-testing-and-validation).

**What the checks found** (2026-12-30).

- `tests/c/test_store.c` writes a store while the disk fails, at every call in turn. It
  found four faults, all mended here: a date that a power cut lost without a word, a
  table that was lost when a power cut met the writing of its symbol file, a part of a
  table that could be read without its record after a flush had failed, and a symbol file
  that a full disk made unusable until the session ended (patch 0017). Design
  [§7](design.md#7-the-splayed-and-partitioned-store) has the order of writing now.
- Text that the engine printed was lost in silence when there was no memory for it. It is
  an error now.
- `test_store.c` also opens a store while another process replaces it, or until a Ctrl-C,
  at each file that is opened. This found no fault.
- `mutation`: the tests notice 717 of 805 changed operators. At first they noticed fewer
  than it said: R processes in an endless loop outlived their test, took all cores, and
  made the tests of later mutants too late, which counts as noticed. `mutants.sh` stops
  them now. The survivors showed that tests ran lines whose result nobody looked at. The
  gaps have tests now: whether the engine is told of nulls, a value that changes while it
  is copied, text in the session's own encoding, a symbol outside in a later block, a link
  to another table, and more. What is left, and why, is in
  [assurance.md](assurance.md#mutants).
- `alloc-failure`: 10,897 allocations failed in turn. There was no crash in zuray and no
  wrong result. It crashes base R's regular expressions 588 times, which the workflow
  leaves out by name.
- gctorture at step 100 takes 1 h 43 min. It was 3 h to 3 h 20 min. Under it alone some
  tests take fewer rows (`unless_torture()`), where more take the same way through the C.
- Three tests needed bit64 without saying so, and failed when CRAN had no file for it. The
  suite passes without it now.
- The fuzz seeds reach 83 % of the lines of `src/zuray_store.c`. The rest is writing,
  which `test_store.c` covers, and files that change while they are read, which
  `test-store.R` covers.

**Deviations** (2026-12-30).

- `test_store.c` does not run on Windows: its disk is made of POSIX's functions. So
  there a full disk and a power cut are not tested. Windows renames with
  `MOVEFILE_WRITE_THROUGH`, and the engine has no other flush of a directory there.
- Not tested anywhere: a network drive, and a disk that says a file is flushed when it is
  not. zuray can do nothing about either.
- The limit of 260 bytes for a path on Windows: `test-store.R` goes from 196 to 264, and
  each write gives a whole table or an error. On GitHub's runner, with R 4.6.2, a
  directory of 256 bytes works and one of 260 is an error.

## Stage 9 — Full CI

**Issue.** [#11](https://github.com/pedrobtz/zuray/issues/11), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — closing stage`.

**Goal.** The finished code passes everything the shared CI can run.

**Work.**

- Run the full profile and a step-100 gctorture run, and fix what they find.
- Run the upstream suite again on the final patches.

**Tests.**

- Each fix: a test that failed before it, in the file of the behaviour it
  belongs to.

**Exit criteria.**

- A full-profile run is green on the pull request, and a dispatched one is
  green on the merge commit.
- A dispatched step-100 gctorture run is green on the pull request's last
  commit.

**Design.** [§8](design.md#8-testing-and-validation),
[§11](design.md#11-acceptance-criteria-for-v010).

**What the full set found** (2026-12-30).

- One test of a long path failed where the temporary directory has one of a hundred
  lengths: its second table was then in a directory above that of the first. Each has
  names of its own now.
- Slow jobs spent their time on tests that did a fixed amount of work, for a query slow
  enough to interrupt. They measure the query first now. No test is gone.
- A check compiles the engine twice. ccache makes the second a copy. In
  [#36](https://github.com/pedrobtz/zuray/pull/36) it did not yet: rcmdcheck adds
  `-Wall -pedantic` to the first alone, so no file was the same.
- r-actions stops a job of a pull request after 15 minutes, one with `full-ci` too. The
  platforms and the sanitizers have more, for the full profile needs it.
- `mutation` stayed green when the tests failed without a mutant. It fails now.
- The full set on the merge commit then found one more, on Windows: a test helper repeated a
  query 1000 times where the clock read 0, and the engine takes 256 expressions.

## Stage 10 — v0.1.0 readiness

**Issue.** [#12](https://github.com/pedrobtz/zuray/issues/12), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — closing stage`.

**Goal.** The package is ready to submit.

**Work.**

- `Version: 0.1.0`, `NEWS.md` and `cran-comments.md` with the CI legs as test
  environments.
- The README, and the Get started vignette with its code running.
- The Linux installed size, explained or reduced.
- `Remotes` is removed, and zuint and zutempo are on CRAN or declared through
  `Additional_repositories`.
- Links and spelling clean.

**Tests.**

- The vignette and every example run in `R CMD check`.
- Each design §11 criterion: the test that shows it, listed in the pull
  request.

**Exit criteria.**

- `urlchecker::url_check()` and `spelling::spell_check_package()` are clean.
- A full-profile run is green on the merge commit.

**Design.** [§11](design.md#11-acceptance-criteria-for-v010).

**What was found** (2026-12-30).

- `pak`, which most of the shared workflows install with, does not read
  `Additional_repositories`. Some of them run nothing of ours before that. So
  `.Rprofile` adds the r-universe to the repositories of an R session that starts in the
  package's directory. CI has the released zuint and zutempo now, and no longer their
  `main`, which settles the deviation of Stage 3b.
- The nosuggests check had not been turned on. It is now, and `tests/testthat.R` runs
  nothing where testthat is not installed.
- The vignette printed wrong numbers, with a warning, where zuint is not installed. Its
  results have no 64-bit integers now.
- The installed size on Linux is debug information
  ([design §4.1](design.md#41-vendoring)).

## Stage 11 — Review

**Issue.** [#13](https://github.com/pedrobtz/zuray/issues/13), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuray/issues/1).

**CI.** `full — closing stage`.

**Goal.** The release candidate has been reviewed twice and its findings fixed.

**Work.**

- `pkg-critical-review`, with one pull request that fixes its blocking and
  required findings.
- `pkg-cran-review`, run after those fixes.

**Tests.**

- Each finding fixed: a test that failed before the fix.

**Exit criteria.**

- Every blocking and required review issue is closed.
- The CRAN review has no FAIL or WARN.
- A full-profile run is green on the default branch.

**Deviation (2026-12-31).** The full set ran on `210702c`, the merge of #69, and passed
but for valgrind, which the maintainer had stopped after an hour, with no failure, to
spend less on CI. Its last whole run was green on `0f0bb21`, and its shorter form for a
pull request on `6b41198`; after that only tests and `CLAUDE.md` changed before `210702c`.
The weekly run covers it. The fixes of the CRAN review change tests, credits and prose
only, and were checked with `R CMD check --as-cran` locally and one check in CI.

**Design.** [§11](design.md#11-acceptance-criteria-for-v010).

## After 0.1.0

- [Q2](design.md#12-open-questions), zero-copy columns: an optimisation, and
  copying is simpler to get right first.
- [Q3](design.md#12-open-questions), Rayforce's CSV and Parquet readers: the
  family's own readers come first, so these stay test-only.
- [Q4](design.md#12-open-questions), graph traversal and vector search: not
  part of the case for the package.
- [Q5](design.md#12-open-questions), a dplyr backend: waits for stable verbs.
- [Q6](design.md#12-open-questions), a SQL front end: a project of its own.

## Blocking open questions

None. D15, D16 and D17 settled the last three on 2026-12-29.
