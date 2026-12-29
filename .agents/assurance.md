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
| Rayfall source run by `ray_eval()` | base R's answer to the same arithmetic | gap #4 |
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
| Engine runtime | gap #4 | gap #4 | gap #4 | gap #4 |
| Engine handle | gap #4 | gap #4 | gap #4 | gap #4 |
| Engine table | gap #5 | gap #5 | gap #5 | gap #5 |
| Lazy query | gap #6 | gap #6 | gap #6 | gap #6 |
| Opened store | gap #9 | gap #9 | gap #9 | gap #9 |
<!-- markdownlint-enable MD013 -->

## Limits

The package enforces no limit yet. A stage that adds one adds a table row
with its unit and the test of `limit - 1`, `limit` and `limit + 1`.
