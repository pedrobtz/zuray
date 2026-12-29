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
(`ray_eval()`), and offers a few lazy verbs that are translated to
Rayfall queries. The case for it is a kdb-style store (splayed and
date-partitioned tables, opened with `mmap`) and as-of and window joins,
not speed. Zero hard runtime dependencies.

It is not a SQL or DBI engine, not a dplyr backend in v0.1.0, and not a
server: Rayforce’s IPC, RDMA, multicast and REPL code is not compiled.

[.agents/design.md](https://pedrobtz.github.io/zuray/.agents/design.md)
is the specification and outranks this file; it records the RFC it came
from. In §10, a decision marked “maintainer” is settled, as is D1 (build
the package); the others are proposals.

## Current state

Stages 0 and 1 of
[.agents/roadmap.md](https://pedrobtz.github.io/zuray/.agents/roadmap.md)
are done: Rayforce is vendored and compiles on every platform. No R
function is exported yet. `zuray_smoke`, an internal entry point, starts
the engine, runs one text and stops it; Stage 2 replaces it.

## Versions and dependents

Open version issue: [v0.1.0
(#1)](https://github.com/pedrobtz/zuray/issues/1). Dependents: none.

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

After every call into the engine, print the queue and check the fatal
flag, in that order, with no engine call left on the stack.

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
  survive the fork (§4.3).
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
- **Verbs give R’s answers, not the engine’s**, on `NA` and integer
  overflow. Dropping a null guard changes results silently (§5.2).
- **An untranslatable function in a verb is an error that names it**,
  never a silent fallback to R (§5, D7).

## Testing

- `tests/testthat/`: the engine through R. Seconds.
- `tests/c/test_host.c`: the host side, and every place a patch changed.
  One process per case, because the fatal flag cannot be cleared.
  `domain_shim.c` and `eval_shim.c` include an engine file and make
  chosen calls in it fail.
- `tests/c/rfl.c`: runs one of upstream’s 1,417 `.rfl` files. CI runs
  them all on this build and on upstream’s own; `tests/c/rfl-known.txt`
  lists, with reasons, the files that pass only there and the line where
  each stops, and must stay exact.
- Planned oracles: `data.table` and base R (§8).

## Continuous integration

- `R-CMD-check.yaml` calls the shared r-actions workflow. Its `runners`
  add Windows R-devel, which the full profile runs.
  `tools/ci-binaries.R` gets binaries of the dependencies on R-devel,
  here and for the sanitizers.
- `coverage.yaml` calls the shared one, pinned to a commit, with
  `native: true` and `tools/ci-run-tests.R` as `native-run`.
- `native-checks.yaml` calls the shared sanitizers, valgrind, lto, rchk,
  analyzers and cran-special, and `gctorture.yaml` the shared gctorture
  (step 100 daily). The analyzers skip the engine, which they do not
  finish.
- `platforms.yaml` calls the shared one, which runs
  `tools/ci/platform.sh` on each system: the C tests and the symbol
  check, and under the full profile sanitizers, valgrind and, on macOS
  and Windows, upstream’s tests.
- `vendor.yaml` and `vendor-upstream.yaml` call the shared ones.
- `upstream-suite.yaml` is the package’s own: upstream’s tests on the
  patched and the unpatched build, on Linux, under the full profile
  only.
- `assurance.yaml` calls the shared one with `ungated-jobs: fail`; it
  checks `.agents/assurance.md`.
- `cran-release.yaml` calls the shared one when `CRAN-SUBMISSION` is
  pushed.
- `pkgdown.yaml` is the package’s own: it builds the site on pull
  requests and deploys it to `gh-pages` from `main`.

## Vendored native code

Rayforce v3.6.0 (commit `518d7d1`), MIT, Anton Kundenko, with no
third-party code, in `src/vendor/rayforce/`. `src/vendor/PROVENANCE`
records it, and `tools/rayforce-exclude.txt` lists the files left out
(§4.1). The patches, each with its reason at the top, are in
`tools/patches/`:

| Patch | What                                                      |
|-------|-----------------------------------------------------------|
| 0001  | compile on Windows                                        |
| 0002  | rename a function that glibc also declares                |
| 0003  | `RAY_FATAL()` in place of `abort()`                       |
| 0004  | leak an array that cannot be retired, instead of aborting |
| 0005  | `RAY_NO_EXIT`: `exit` and `quit` are errors               |
| 0006  | mark GNU extensions, which `-pedantic` warns about        |

Never open an issue or pull request on Rayforce’s repository without the
maintainer’s word.
