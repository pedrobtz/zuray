# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working
with code in this repository.

## Shared conventions

The portfolio’s shared rules (`workflow`, `r-package`, `ci`,
`native-code`, `correctness`, `assurance`) come from the
[r-skills](https://github.com/pedrobtz/r-skills) plugin’s `rules/`,
loaded at session start because of the marker above. Never copy them
here. Where this file and a shared rule disagree, this file wins for
this package. Cloud sessions do not load the plugin and run without
them.

## What this is

zuray vendors [Rayforce](https://github.com/RayforceDB/rayforce), a
columnar analytics engine in C, and compiles it into an R package. It
copies data frames into the engine and back, runs Rayfall source
([`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)),
and offers a few lazy verbs that are translated to Rayfall queries. The
case for it is a kdb-style store (splayed and date-partitioned tables,
opened with `mmap`) and as-of and window joins, not speed. Zero hard
runtime dependencies.

It is not a SQL or DBI engine, not a dplyr backend in v0.1.0, and not a
server: Rayforce’s IPC, RDMA, multicast and REPL code is not compiled.

[.agents/design.md](https://pedrobtz.github.io/zuray/.agents/design.md)
is the specification and outranks this file; it records the RFC it came
from. In §10, a decision marked “maintainer” is settled, as is D1 (build
the package); the others are proposals.

## Current state

All stages of
[.agents/roadmap.md](https://pedrobtz.github.io/zuray/.agents/roadmap.md)
are done: Rayforce is vendored, R runs Rayfall text in it, data frames
go in and come back, with zutempo’s times to the nanosecond, the verbs
build queries on rows, groups and two tables, by equal keys and by time,
and tables are written to disk and opened again. Every check that
`.agents/assurance.md` asks for runs. The version is 0.1.0, on
r-universe, which builds `main`. It is not on CRAN. Exported:
[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
[`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md),
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
[`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
[`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md),
[`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md),
[`ray_asof_join()`](https://pedrobtz.github.io/zuray/reference/ray_asof_join.md),
[`ray_window_join()`](https://pedrobtz.github.io/zuray/reference/ray_window_join.md),
[`ray_pivot()`](https://pedrobtz.github.io/zuray/reference/ray_pivot.md),
[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md),
[`ray_explain()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md),
[`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md),
[`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md),
[`ray_runtime_info()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md),
[`ray_set_threads()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md).
A table and a query have
[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) and
`as_tibble()` methods.

## Versions and dependents

Open version issue: [v0.1.0
(#1)](https://github.com/pedrobtz/zuray/issues/1). Dependents: none.

[zuint](https://github.com/pedrobtz/zuint), a sibling, is in `Suggests`:
64-bit results are its `int64` (D18). So is
[zutempo](https://github.com/pedrobtz/zutempo), 0.1.0 or later: its
times pass exactly (D19). Neither is on CRAN yet, so
`Additional_repositories` names their r-universe. `pak` does not read
that field: `.Rprofile` adds the repository to a session that starts
here, in CI too. Do not remove it.

## Commands

The shared commands, and the suite as the coverage job runs it
(shuffled, against the installed package; `ZURAY_TEST_SEED` replays an
order). The engine is 122 C files, so set `MAKEFLAGS=-j6`.

``` sh
R CMD INSTALL . && Rscript tools/ci-run-tests.R
tools/vendor.sh [version]       # rebuild src/vendor, after changing a patch too
tools/verify-vendor [--canary]  # upstream plus exactly tools/patches/
make -C src -f ../tests/c/Makefile check                   # C tests, no R
make -C src -f ../tests/c/Makefile FLAVOUR=sanitize check  # ASan and UBSan
make -C src -f ../tests/c/Makefile FLAVOUR=mutants MULL_CC=<clang with Mull> mutants
make -C src -f ../tests/c/Makefile FLAVOUR=fuzz CC=<clang with libFuzzer> fuzz
TMPDIR=<scratch> tests/c/build/fuzz/fuzz_store <corpus> tests/c/seeds
tools/ci/platform.sh macos      # the C tests and the symbol check
```

**Never run upstream’s `.rfl` tests on your own machine.** They start
servers, and run `kill` and `rm`. `tests/c/rfl-suite.sh` refuses outside
CI.

## Architecture

[.agents/design.md](https://pedrobtz.github.io/zuray/.agents/design.md)
§4 has the reasons.

- `src/vendor/rayforce/`: the engine. Never edit it; change a patch.
- `src/zuray_host.h`: put in front of every C file with `-include`. It
  sends the engine’s `stdout` and `stderr` to a queue, replaces
  `abort()`, and holds the version and platform macros.
- `src/zuray_host.c`: the queue (`zuray_text_take()`) and the fatal flag
  (`zuray_fatal_message()`). No R, so that `tests/c` can build it.
- `src/zuray_net.c`: answers for the networking and REPL functions that
  are not vendored.
- `src/zuray.c`: the only file that sees both R and the engine.
  `call_engine()` is the one way in: it starts the engine, refuses a
  fork or a call from within a query, listens for Ctrl-C, and puts the
  value in a handle. After the engine has returned it prints the queue,
  then checks the fatal flag, the interrupt and the engine’s error, in
  that order. A new entry point goes through it.
- `src/zuray_convert.c`: the conversion loops, R’s storage to the
  engine’s and back. No R, so that `tests/c` can build it. It says which
  value does not fit and why; `R/convert.R` makes the error.
- `src/zuray_store.c`: tables on disk, opened. It checks every file
  before the engine maps it, and opens the partitions of a table as one.
  `src/zuray_store_write.c` writes them, partitions so that a reader
  sees all or none. `src/zuray_store_files.h` is what the two share. No
  R, so that `tests/c` can build them.
- `R/store.R`:
  [`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md)
  and
  [`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md):
  what is in a directory, names, and what is refused before anything is
  written. `R/record.R` writes and reads the record beside the columns,
  which has what R knows of them.
- `R/convert.R`: what each R class is to the engine (`column_plan()`),
  the refusals, and the classes put back on (`copy_out()`). `R/table.R`
  does it for a data frame.
- `R/verbs.R`: the row verbs. Each returns a new query, a list, and
  calls nothing but the translator.
- `R/group.R`:
  [`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md).
  An aggregate becomes the engine’s own in an inner `select` and a guard
  on it in an outer one (`aggregate_node()`).
- `R/join.R`:
  [`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md).
  `join_sides()` prepares two queries for any of the engine’s joins: new
  ids for `y`, keys of one type, which `type_of` chooses.
- `R/asof.R`:
  [`ray_asof_join()`](https://pedrobtz.github.io/zuray/reference/ray_asof_join.md),
  and `time_keys()`, the keys of both joins by time. `in_order()` sorts
  `y` by time first, for speed alone: the answer is the same without.
- `R/window.R`:
  [`ray_window_join()`](https://pedrobtz.github.io/zuray/reference/ray_window_join.md).
  `window_ends()` makes the window’s width digits, and `window_bounds()`
  each row’s first and last time. `window_node()` takes the place of
  `aggregate_node()` where the engine is wrong in a window.
- `R/pivot.R`:
  [`ray_pivot()`](https://pedrobtz.github.io/zuray/reference/ray_pivot.md).
  It runs a query for the names of the columns; no other verb runs one.
- `R/translate.R`: `translate()` makes a Rayfall tree of an R
  expression. The table `translators` at its end is the set of
  functions; a logical has two trees, where it is `TRUE` and where it is
  `FALSE` (§5.2). `aggregates` has the kinds that each aggregate takes;
  a scope with `groups` allows them.
- `R/query.R`: the query, its text (`rayfall_text()`), and what runs it,
  `run_query()`, through `eval_handle()` and `frame_out()`.
- `R/conditions.R`: C returns a failure as a value, and `engine_value()`
  raises it. The error classes are in `?zuray-conditions`.
- `R/eval.R`, `R/runtime.R`, `R/checks.R`: the exported functions, the
  load and unload hooks, and the argument checks.

## Invariants that are easy to break

Fixed by the design. Add others when a stage establishes them.

- **Only the main thread calls R.** The engine’s workers are plain
  threads, and calling R from one corrupts the session. `Rf_error()`
  never replaces an `abort()`: some sites run on a worker or hold a
  lock. `Rprintf()` can jump too, so all of the engine’s text is queued
  (§4.4).
- **`RAY_FATAL()` returns**, so the code after each use must be safe to
  run (`tools/patches/0003-fatal-hook.patch`, `tests/c/test_host.c`).
- **An interrupted query never returns a value**, even when the engine
  hands back a table: a cancelled window join returned wrong rows
  (§4.5).
- **The engine does not run in a forked child.** Its threads do not
  survive the fork. Only the process that loaded the package may use it
  (§4.3).
- **R code can run in the middle of a query**, from the progress
  callback: event handlers, and finalisers when R collects. So an entry
  point refuses while `engine.busy`, and a handle dropped then is
  released after the query.
- **One engine runtime per session**, created on first use and kept
  until `.onUnload()`. The symbol table, thread pool and heap are
  process-global, so there is no per-object engine state to reset
  (§4.3).
- **Every `ray_t*` held by R is an external pointer** whose finaliser
  calls `ray_release()`. The memory is outside R’s heap, so a missed
  release is invisible to the garbage collector (§4.3).
- **No `-O`, `-f`, `-m` or `-std` flag in `src/Makevars*`.** R’s checks
  flag them. Without upstream’s strict floating-point flags, `var` and
  `dev` move by about 1e-13 (§4.2).
- **A value is copied unchanged or refused**, by a `zuray_value_error`
  that names the column. The one exception is a time finer than a
  nanosecond (§6). A new type or class needs a rule there; an unknown
  class is refused, never read by its storage (zuint’s `uint64` is a
  double to [`typeof()`](https://rdrr.io/r/base/typeof.html)).
- **A vector’s attributes are read with `[["levels"]]`, never
  `$levels`**, which takes `levels_note` for it (#48).
- **Check every column before copying the first.** Symbols stay in the
  engine for good (§6).
- **R strings and the engine take turns.** Making or translating one can
  allocate and jump, so never inside `call_engine()`’s `fn` (§4.3).
- **A 64-bit result has zuint’s class always**, set in C. What is
  installed changes only whether there is a warning (D18).
- **zutempo’s classes are read and made by their storage** (its design
  §4.1), in C, so they need no zutempo. Check what is read;
  `test-zutempo.R` compares with what zutempo makes (§6.1).
- **`times = "zutempo"` is checked before the text runs**, by
  `check_times()`. `is_exact()` alone decides which columns are
  zutempo’s (§6.1).
- **A name in `ray_eval(src, ...)` is a parameter of the text**, not a
  variable: the functions the text calls must not see it (§5).
- **In a verb that takes named columns in `...`, every argument before
  `...` starts with a dot.** R matches a column’s name partially against
  the others (§5).
- **Verbs give R’s answers, not the engine’s**, on `NA` and integer
  overflow. Dropping a null guard changes results silently (§5.2).
- **A query carries each column’s template**, for its result has none in
  the engine. It counts only while the column has the type it had (§6).
- **Values are told apart by their bits** (`rayfall_text()`): the bits
  of many 64-bit integers are to R one NaN, and those of 0 and `NA` are
  0 and -0.
- **In a `select` an expression reads the columns made before it.** So
  never use a column’s id again for another one, and put helper columns
  first (§5). The type of what comes of such a column is lost where
  there are no rows: `made_first()` (#53).
- **The engine’s aggregates skip nulls**, `first` and `last` too, but
  not `false`. A sum of 64-bit integers wraps round in silence (§5.2).
- **No verb puts one of the engine’s aggregates in the argument of
  another**: they refuse it, a choice for the API (§5.2). It once could
  crash R (#27, patch 0009), and the engine takes another way there, one
  group at a time, which no comparison with data.table covers.
- **An engine function passed as an argument** is a `rayfall_function()`
  in the tree, or the check for rebound ones does not see it.
- **A window join takes only a column made before, `h1` and so on**: the
  engine refuses an expression (patch 0019; it dropped one in silence).
  And an aggregate that is right in
  [`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
  can be wrong or missing there: a sum wraps round, `med` is an error.
  The reasons are in design §5.2. Test a new one with
  `expect_window_like_dt()`.
- **A window’s width is never a double on the way to the engine**,
  unless it was given as one. `window_ends()` has the engine split it in
  two exact parts.
- **The two times of a join are of one unit, or one is an integer**
  (patch 0018): Rayforce compares counts, so days with nanoseconds are
  an error there. `time_type()` gives both sides of a verb one type.
- **The engine sorts -0 before 0**, so a double is sorted as `x + 0.0`.
- **An untranslatable function in a verb is an error that names it**,
  never a silent fallback to R (§5, D7).
- **A file of a store is untrusted.** Check a length, a type and a place
  in `src/zuray_store.c` before the engine sees the file. Do not rely on
  the engine’s own check: it may come after the mapping, or go in an
  update (§7).
- **The record is data, not code**: no
  [`unserialize()`](https://rdrr.io/r/base/serialize.html), no
  [`parse()`](https://rdrr.io/r/base/parse.html). A template from it has
  to pass `is_template()`. A change to its form is a new
  `record_version` (D6).
- **Files that are in place never change.** A new table has new files,
  for an open one maps the old ones. The list of columns, `.d`, is
  written last (§7).
- **A store’s dates are listed between two readings of the record**,
  when a table is opened and when it is written. Listed before, those of
  a write in between are missed.
- **What is in a store is looked at under its lock** (`store_lock()`),
  for it decides what may be written. The query runs before, and what
  was read then is not used again (§7).
- **A new name is on the disk only when its own directory is flushed.**
  The engine’s `ray_file_sync_dir(path)` flushes the one above `path`:
  use `flush_dir()`. And the symbol file is complete and flushed before
  any other file is written, for the table that is there reads it too
  (§7).
- **A stored column of symbols has its own symbol table.** Its numbers
  are not those of the session. Compare text, or have the engine
  translate (patch 0011).
- **A column of a partitioned table is in parts** (`RAY_PARTED_BASE`,
  `RAY_MAPCOMMON`). Read its type with `zuray_column_type()` and its
  values with `zuray_flat_column()`.

## Testing

- `tests/testthat/`: the engine through R. Seconds.
  `eval_with(text, during, after)` calls R functions in the middle of a
  query, or before its result is returned. `in_process()` runs a
  function in a fresh R process with this build of the package,
  `interrupt_query()` and `interrupt_copy()` send one Ctrl-C, and
  `with_little_memory()` limits the memory of one (Linux).
- Some CI builds are sixty times as slow. So a query that has to take a
  while is measured first, as in `slow_query()`, and never repeated a
  fixed number of times, unless the test stops it. What is measured
  beside other processes can be a seventh of that on a quiet machine.
  `unless_torture(n, few)` is a smaller size under gctorture, only for
  where more rows or values take the same way through the C.
- `helper-table.R`: `column_types()` has a column of every type, for
  loops over them all; add a new type there. A test that needs zutempo
  begins with `skip_without_zutempo()`. `engine_text()` is what the
  engine prints, the oracle against two opposite errors. `refused()`
  also checks that nothing stayed in the engine.
- `helper-oracle.R`: `expect_like_r()` runs expressions in the engine,
  as columns and as filters, and in base R. `edge_values()` has the
  values of each kind that the rules turn on, and
  `expect_pairs_like_r()` tries every pair of two kinds. A new function
  in `translators` goes in this grid and in `random_expr()`. Compare
  64-bit integers as text: to
  [`identical()`](https://rdrr.io/r/base/identical.html) many are one
  NaN. For `%%` and `%/%` of doubles the oracle is `exact_division()`:
  R’s own differ between x86_64 and arm64, so a green local run says
  nothing about CI there. `expect_groups_like_dt()` and
  `expect_joins_like_dt()` compare with data.table, which works only
  when called from outside a package’s namespace (`by_groups()`). What
  is in a query decides which of its ways through groups the engine
  takes, so `wrong_queries()` runs each pair of aggregates, and each
  with every type of key, alone. `expect_asof_like_dt()` and
  `expect_window_like_dt()` do so for the joins by time, and need bit64
  too. The engine’s own joins, as text, have `rolled()` and
  `in_windows()`, in `test-join-text.R`: the verbs avoid what patches
  0018 and 0019 change.
- `helper-store.R`: `local_store()`, `stored_trades()` and
  `write_trades()`. `with_other_write()` makes a write as of another
  process before step `k` of a call: a new look at the disk in
  `R/store.R` goes in its list of steps. A process that writes while the
  test reads rests for `reader_pause()`, for gctorture slows only the
  reader. `read_store()` gives a table as it was written.
  `rayforce_write()` writes one without a record, as Rayforce does.
  `change_file()` damages a file, as a new one. `expect_store_error()`
  also checks that no file of the store has changed.
- `test-store-damage.R`: `expect_damaged()` wants the words of our own
  check, because the engine refuses many of these files too.
- `entry_points()` in `helper-engine.R` calls every function that
  reaches the engine. A new export goes there: the tests of a fork, a
  running query and a fatal error use it.
- `tests/c/fuzz_store.c`: the fuzz harness for opening a store. Its
  oracle is at its top. `make check` builds it as `replay_store` and
  goes through `tests/c/seeds/`.
- `tests/c/exchange/`: stores that zuray and unpatched upstream write
  for each other, in CI’s upstream-suite job.
- `tests/c/test_convert.c`: the conversion loops, at the limits of each
  type.
- `tests/c/test_host.c`: the host side, and every place a patch changed.
  Both programs run one process per case (`cases.h`), because the fatal
  flag cannot be cleared. `domain_shim.c` and `eval_shim.c` include an
  engine file and make chosen calls in it fail. `join_shim.c` and
  `query_shim.c` raise a cancel at a chosen look for one: a new loop
  over rows in a patch goes in `cancel_asof` or `cancel_window`.
  `store_shim.c` has another process add to a file once
  `src/zuray_store.c` knows its size.
- `tests/c/test_store.c`: a store written while the disk fails, at each
  call in turn, or before a kill or a power cut, and one opened while
  another process replaces it. The oracle: the old table, the new one,
  or one refused as cut off, and writing again mends it. `disk.c` is the
  disk, in front of libc’s functions; not on Windows. `ZT_STEP=5` takes
  one call in five, and the last.
- `tests/c/mutants.sh`: which tests run for a mutant, by its file. The
  survivors that are known are in `.agents/assurance.md`.
- `tools/alloc-exercise.R`: runs once for each allocation that fails,
  and checks its own results.
- `tests/c/rfl.c`: runs one of upstream’s 1,417 `.rfl` files. CI runs
  them all on this build and on upstream’s own; `tests/c/rfl-known.txt`
  lists, with reasons, the files that pass only there and the line where
  each stops, and must stay exact.
- Oracles: base R, and `data.table` for sorting, groups and joins (§8).

## Continuous integration

- `R-CMD-check.yaml` calls the shared r-actions workflow. Its `runners`
  add Windows R-devel, which the full profile runs, as it does
  `nosuggests`: the examples without a suggested package.
  `tools/ci/pre-install.sh`, here and for the sanitizers, gets binaries
  of the dependencies on R-devel (`tools/ci-binaries.R`) and ccache, for
  a check compiles the engine twice. `nold`, an R without long double,
  is in the full profile too. `fail-on-skips` fails a job that skips a
  test for a reason not in `allowed-skips`: give a new skip its own
  words, and add them there. Never add “On CRAN” or a missing package.
  `has_package()` in the helpers is an error for a missing one, where
  `NOT_CRAN` is set.
- R packages come from Posit’s mirror. cloud.r-project.org is only for a
  download that failed, and r-universe for the siblings and for
  R-devel’s binaries, which Posit has not. `tools/ci/install-packages.R`
  does so where no shared step does.
- `coverage.yaml` calls the shared one, pinned to a commit, with
  `native: true` and `tools/ci-run-tests.R` as `native-run`. It fails
  below 93 %.
- `native-checks.yaml` calls the shared sanitizers, valgrind, lto, rchk,
  analyzers, threadcheck and cran-special, and `gctorture.yaml` the
  shared gctorture (step 100 weekly, 8000 on a pull request). Step 100
  runs in eight jobs, each with its share of the tests, so a test must
  not need another of its file to have run. The analyzers skip the
  engine, which they do not finish.
- `platforms.yaml` calls the shared one, which runs
  `tools/ci/platform.sh` on each system: the C tests and the symbol
  check, and under the full profile sanitizers, valgrind and, on macOS
  and Windows, upstream’s tests.
- `vendor.yaml` and `vendor-upstream.yaml` call the shared ones.
- `exchange.yaml` calls the shared one: each system, and R 4.3, writes
  the stores of `tools/exchange.R`, and reads those of all others. A new
  type of column goes there too.
- `fuzz.yaml` calls the shared one on `tests/c/fuzz_store.c`: half a
  minute on a pull request, half an hour under the full profile.
  `reach-floor` counts `src/zuray_store.c` alone.
- `alloc-failure.yaml` and `mutation.yaml` call the shared ones, weekly
  and by dispatch. The first fails for a crash, a wrong result or an
  error that does not say why, the second only when the tests fail
  without a mutant. Neither touches the engine’s own C.
- `mutation-pr.yaml` calls the shared `mutation.yml` and
  `r-mutation.yml` for the lines that a pull request changes, with
  `full-ci` only, for they take longer than five minutes.
  `mutation-review.yml`, pinned to a commit, makes each survivor a
  comment.
- `upstream-suite.yaml` is the package’s own: upstream’s tests on the
  patched and the unpatched build, on Linux, and the exchange of stores,
  under the full profile only.
- `assurance.yaml` calls the shared one with `ungated-jobs: fail`; it
  checks `.agents/assurance.md`.
- `cran-release.yaml` calls the shared one, pinned to a commit, when
  `CRAN-SUBMISSION` is pushed.
- `pkgdown.yaml` is the package’s own: it builds the site from `main`
  and deploys it to `gh-pages`; no pull request runs it.

## Vendored native code

Rayforce v3.6.0 (commit `518d7d1`), MIT, Anton Kundenko, in
`src/vendor/rayforce/`. `src/vendor/PROVENANCE` records it. Its
`src/ops/hash.h` is based on wyhash (Wang Yi, The Unlicense), which
`inst/COPYRIGHTS` credits. `tools/rayforce-exclude.txt` lists the files
left out (§4.1). The patches, each with its reason at the top, are in
`tools/patches/`:

| Patch | What |
|----|----|
| 0001 | compile on Windows |
| 0002 | rename a function that glibc also declares |
| 0003 | `RAY_FATAL()` in place of `abort()` |
| 0004 | leak an array that cannot be retired, instead of aborting |
| 0005 | `RAY_NO_EXIT`: `exit` and `quit` are errors |
| 0006 | mark GNU extensions, which `-pedantic` warns about |
| 0007 | `RAY_NO_SHELL`: `.sys.exec` and `.sys.cmd` run no shell command |
| 0008 | a builtin that cannot be allocated is a fatal error, not a bad one |
| 0009 | text from `min`, `max` and `mode` where groups are taken one by one (#27) |
| 0010 | as-of and window joins look for a cancel, and free what they hold |
| 0011 | a window join matches symbols of two symbol tables by their text |
| 0012 | `RAY_NO_STORED_INDEX`: an index in or beside a file is not read |
| 0013 | `mkdir` with parents works for an absolute path on another drive (Windows) |
| 0014 | a symbol file that replaced another at its path is noticed (Windows) |
| 0015 | a file can be read while another process replaces it or adds to it (Windows) |
| 0016 | a symbol file that another process is just adding to is not refused |
| 0017 | a symbol file that a full disk cut is cut back to what it was |
| 0018 | as-of and window joins read each time by its own type, or refuse it (#28) |
| 0019 | a window join’s aggregates are right for every type, or an error (#28) |
| 0020 | each `first` and `last` of a group goes by its own row (#49) |
| 0021 | groups of a `TIMESPAN` key where an output is no plain aggregate (#52) |
| 0022 | a table with symbols in a directory whose name is not ASCII (Windows) |

The C test build keeps the shell (`-DZURAY_SHELL`), which upstream’s
tests use. On Windows `tests/c/win_sh.c` sends their commands to Rtools’
`sh`.

Never open an issue or pull request on Rayforce’s repository without the
maintainer’s word.
