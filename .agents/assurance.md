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
| Values copied between R and the engine | round trip by `identical()`, and against two opposite errors the engine's printed form of known dates, times, numbers and text | `test-types.R`, `test-values.R`; without R `tests/c/test_convert.c` |
| Values that one side cannot hold | the row they were put in, and the engine's memory and symbols as before | `test-refuse.R`, `test-zutempo.R`; `in_first_bad`, `zt_first_bad` and `zt_invalid` in `tests/c/test_convert.c` |
| zutempo's storage, read and made by zuray | zutempo's own constructors, accessors and `temporal_round()`; the engine's printed form of known times; 100,000 random nanoseconds against `epoch_nanoseconds()` | `test-zutempo.R`; without R `zt_known`, `zt_out` and `zt_there_and_back` in `tests/c/test_convert.c` |
| 64-bit integers handed to zuint | known digits, printed by zuint | `test-eval.R`, `test-types.R` |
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
| Engine table | an engine handle, so `test-handles.R`; `test-values.R`: used in a query, then copied out | `test-fork.R`: made and copied out in a child, then right in the parent | `test-refuse.R`: refused; `test-interrupt.R`: Ctrl-C during a copy in and out; `test-memory.R`: no memory on either side | R's external pointer, which also holds what the engine does not keep; the columns' own handles are released when the table has them |
| Lazy query | gap #6 | gap #6 | gap #6 | gap #6 |
| Opened store | gap #9 | gap #9 | gap #9 | gap #9 |
<!-- markdownlint-enable MD013 -->

## Limits

<!-- markdownlint-disable MD013 -->
| Limit | Unit | Test |
| --- | --- | --- |
| `ray_set_threads(n)`, 1 to 256 | threads, the caller's included | `test-runtime.R`: 0, 1, 2, 255, 256 and 257 |
| `POSIXct`, 2000-01-01 ± (2^63 - 1) ns | seconds since 1970 | `in_limits` in `tests/c/test_convert.c` at the last double inside and the first outside; `test-types.R` and `test-refuse.R` one second either side |
| `difftime`, ± (2^63 - 1) ns | seconds | the same three |
| `Date`, 2000-01-01 ± (2^31 - 1) days | days since 1970 | the same three, one day either side |
| `hms`, ± (2^31 - 1) ms | seconds | the same three, one millisecond either side |
| `instant`, 1707-09-22T00:12:43.145224193Z to 2292-04-10T23:47:16.854775807Z | nanoseconds | `zt_limits` in `tests/c/test_convert.c` and `test-zutempo.R`, one nanosecond either side |
| `duration`, ± (2^63 - 1) ns | nanoseconds | the same two, one nanosecond either side; in C also each unit's largest number |
| `plain_date`, -271821-04-19 to +275760-09-13 | days | the same two, one day either side; read from the engine, `zt_out` too |
| `plain_time`, 00:00 to 23:59:59.999 | milliseconds | `zt_limits` one nanosecond either side; read from the engine, `zt_out` and `test-zutempo.R`, one millisecond either side |
| Values in `ray_eval(src, ...)`, 64 | values | `test-values.R`: 64 and 65 |
| Rows of a data frame, 2^31 - 1 | rows | `test-refuse.R`: 2^31, with the number faked; no test makes 2^31 - 1 |
<!-- markdownlint-enable MD013 -->

The engine's own limits on how deep source may nest and how far a function
may recurse end in a classed error (`test-eval.R`).

## Interrupts

`test-interrupt.R` sends a fresh R process a real Ctrl-C during a group-by, a
sort, an as-of join and a copy each way, on Linux, macOS and Windows. Not tested: the stop
button of a graphical console. It is heard where R hears a time limit, which
is tested.
