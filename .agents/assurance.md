# Assurance

How this package meets the shared `assurance.md` rules. CI checks this
file (r-actions `assurance.yml`), so keep the headings and table
columns as they are.

- **Statuses:** a cell is a fact, `gap #<issue>` or `n/a: <reason>`.
- **Gaps:** each links the sub-issue of the roadmap stage that closes it.

## Kinds

`compiled` `untrusted-input` `lifecycle` `emits`

## Required checks

`Where` names the workflow file under `.github/workflows/` that runs the
check. Add `(own)` when that workflow is the package's own rather than a
call to r-actions.

| Check         | Status  | Where              |
| ------------- | ------- | ------------------ |
| sanitizers    | done    | native-checks.yaml |
| valgrind      | done    | native-checks.yaml |
| rchk          | done    | native-checks.yaml |
| gctorture     | done    | gctorture.yaml     |
| analyzers     | done    | native-checks.yaml |
| alloc-failure | gap #10 |                    |
| mutation      | gap #10 |                    |
| fuzz          | gap #9  |                    |
| fuzz-reach    | gap #9  |                    |

`analyzers` covers the package's own C, not the engine: `-fanalyzer` does not
finish on it (roadmap, Stage 1).

## Boundaries

One row per boundary the package crosses. "Oracle" is what knows the
answer; a `gap` in "Carried by" means no test uses it yet. "No crash" is
not an oracle.

<!-- markdownlint-disable MD013 -->
| Boundary | Oracle | Carried by |
| --- | --- | --- |
| Rayfall source run by `ray_eval()` | base R's answer to the same arithmetic and grouped sums | `test-eval.R`, `test-runtime.R`; upstream's own `.rfl` files in upstream-suite.yaml |
| Values copied between R and the engine | round trip, and the engine's printed form of known dates and times | gap #5 |
| Splayed and partitioned store, written | unpatched upstream Rayforce reads it | gap #9 |
| Splayed and partitioned store, opened | round trip through a new R process, and upstream's own files | gap #9 |
| Damaged store files, opened | a classed error, or columns of equal length, from a valid store damaged at known places | gap #9 |
<!-- markdownlint-enable MD013 -->

## Objects

One row per object that outlives the call that made it. "Sequences" is
the test of its out-of-order use (abort then read, use after end, use
after free). The guard columns name the test, or say why the guard
cannot apply.

<!-- markdownlint-disable MD013 -->
| Object | Sequences | Fork | Unwind | Owner |
| --- | --- | --- | --- | --- |
| Engine runtime | `test-runtime.R`: threads set before the start, unload and start again; `test-handles.R`: entered during a query; `test-eval.R`: every call after a fatal error; `test-memory.R`: a start that fails, then succeeds | `test-fork.R`: every entry point in a child, with and without an engine in the parent | `test-eval.R`: printing jumps out; `test-interrupt.R`: the interrupt handler is R's again after a result, an error and an interrupt | one per process, in static memory; the process that loaded the package owns it (`test-fork.R`) |
| Engine handle | `test-handles.R`: released twice, used after release, collected during a query, used after unload and with a second engine, read from a file | `test-fork.R`: used, released and collected in a child, then right in the parent | `test-eval.R`: a value is freed when printing jumps; `test-interrupt.R`: a discarded result is freed at once | R's external pointer; the count of the runtime it came from refuses it in a later one (`test-handles.R`) |
| Engine table | gap #5 | gap #5 | gap #5 | gap #5 |
| Lazy query | gap #6 | gap #6 | gap #6 | gap #6 |
| Opened store | gap #9 | gap #9 | gap #9 | gap #9 |
<!-- markdownlint-enable MD013 -->

## Limits

<!-- markdownlint-disable MD013 -->
| Limit | Unit | Test |
| --- | --- | --- |
| `ray_set_threads(n)`, 1 to 256 | threads, the caller's included | `test-runtime.R`: 0, 1, 2, 255, 256 and 257 |
<!-- markdownlint-enable MD013 -->

The engine's own limits on how deep source may nest and how far a function
may recurse end in a classed error (`test-eval.R`).

## Interrupts

`test-interrupt.R` sends a fresh R process a real Ctrl-C during a group-by, a
sort and an as-of join, on Linux, macOS and Windows. Not tested: the stop
button of a graphical console. It is heard where R hears a time limit, which
is tested.
