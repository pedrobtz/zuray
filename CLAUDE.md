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

Stage 0 (package identity) of
[.agents/roadmap.md](https://pedrobtz.github.io/zuray/.agents/roadmap.md)
is done: real `DESCRIPTION` metadata, `.agents/assurance.md`, the CI
callers and the shuffled test runner. There is no functionality yet, and
Rayforce is not vendored; Stage 1 does that. The spike (design §9)
answered go.

## Versions and dependents

Open version issue: [v0.1.0
(#1)](https://github.com/pedrobtz/zuray/issues/1). Dependents: none.

## Commands

The shared commands, and the suite as the coverage job runs it
(shuffled, against the installed package; `ZURAY_TEST_SEED` replays an
order):

``` sh
R CMD INSTALL . && Rscript tools/ci-run-tests.R
```

## Architecture

To be written as stages land; see
[.agents/design.md](https://pedrobtz.github.io/zuray/.agents/design.md)
§4. The scaffold set up a C layer (`src/zuray.c`, registered through
`useDynLib(zuray, .registration = TRUE)`), with no entry points yet.

## Invariants that are easy to break

Fixed by the design, before any code exists. Add others when a stage
establishes them.

- **Only the main thread calls R.** The engine’s workers are plain
  threads, and calling R from one corrupts the session. `Rf_error()`
  never replaces an `abort()`: some sites run on a worker or hold a lock
  (§4.4).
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

No behaviour tests yet: no conformance suite, helpers or measured
runtime. The planned oracles are `data.table`, base R, upstream’s
Rayfall tests and an unpatched upstream build (§8).

## Continuous integration

- `R-CMD-check.yaml` calls the shared r-actions workflow. Its `runners`
  add Windows R-devel, which the full profile runs.
- `coverage.yaml` calls the shared one, pinned to a commit, with
  `native: true` and `tools/ci-run-tests.R` as `native-run`.
- `assurance.yaml` calls the shared one with `ungated-jobs: fail`; it
  checks `.agents/assurance.md`.
- `cran-release.yaml` calls the shared one when `CRAN-SUBMISSION` is
  pushed.
- `pkgdown.yaml` is the package’s own: it builds the site on pull
  requests and deploys it to `gh-pages` from `main`.

## Vendored native code

Planned, not vendored yet: Rayforce v3.6.0 (commit `518d7d1`), MIT,
Anton Kundenko, with no third-party code. Local patches: fill in when it
is vendored; §4.2 and §4.4 list what needs one.

The tree goes in `src/vendor/rayforce/`, and `src/vendor/PROVENANCE`
records the tag, commit and patches (§4.1).
