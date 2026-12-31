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
| alloc-failure | done    | alloc-failure.yaml |
| mutation      | done    | mutation.yaml      |
| fuzz          | done    | fuzz.yaml          |
| fuzz-reach    | done    | fuzz.yaml          |

`analyzers` covers the package's own C, not the engine: `-fanalyzer` does not
finish on it (roadmap, Stage 1).

`alloc-failure` runs `tools/alloc-exercise.R`, which knows each answer, and has one
allocation after another fail: R's, and those of the package's own C, but not the
engine's, which are not from `malloc()`. A run gives the right answers or says that there
is no memory. On 2026-12-30 it was 10,897 allocations; zuray itself noticed 296. In 588
others R crashed, always in base R's regular expressions, which the workflow leaves out by
their names.

`fuzz` runs `tests/c/fuzz_store.c`. An input is a list of changes to a valid store,
and the oracle is more than no crash: an accepted table has columns of equal length, with
symbols that are in the symbol file and logicals that are 0 or 1, a column whose files are
as before has the values that were written, and queries neither lose nor gain rows.
`fuzz-reach` counts `src/zuray_store.c`, which has all checks and does not write. `make
check` goes through the seeds and 1,000 more inputs on every system.

## Boundaries

One row per boundary the package crosses. "Oracle" is what knows the
answer; a `gap` in "Carried by" means no test uses it yet. "No crash" is
not an oracle.

<!-- markdownlint-disable MD013 -->
| Boundary | Oracle | Carried by |
| --- | --- | --- |
| Rayfall source run by `ray_eval()` | base R's answer to the same arithmetic and grouped sums | `test-eval.R`, `test-runtime.R`; upstream's own `.rfl` files in upstream-suite.yaml; for text in groups known answers, in `test-eval.R` and `text_aggregates` in `tests/c/test_host.c` |
| Values copied between R and the engine | round trip by `identical()`, and against two opposite errors the engine's printed form of known dates, times, numbers and text | `test-types.R`, `test-values.R`; without R `tests/c/test_convert.c` |
| Values that one side cannot hold | the row they were put in, and the engine's memory and symbols as before | `test-refuse.R`, `test-zutempo.R`; `in_first_bad`, `zt_first_bad` and `zt_invalid` in `tests/c/test_convert.c` |
| zutempo's storage, read and made by zuray | zutempo's own constructors, accessors and `temporal_round()`; the engine's printed form of known times; 100,000 random nanoseconds against `epoch_nanoseconds()` | `test-zutempo.R`; without R `zt_known`, `zt_out` and `zt_there_and_back` in `tests/c/test_convert.c` |
| R expressions translated to Rayfall by the verbs | base R, zuint for 64 bits, and an exact division for `%%` and `%/%` of doubles, on the same data: every pair of values that a rule turns on, 200 random nested expressions, 300,000 rows | `test-translate.R`, `helper-oracle.R` |
| Sorting by `ray_arrange()` | `data.table::setorderv()`, with ties and up to four keys of any type | `test-arrange.R` |
| Aggregates of groups by `ray_group()` | data.table's on the same groups, with bit64 for the sums of integers: groups that are all `NA`, in part `NA` and of one row, `NA` as a key, no rows, 150,000 rows; base R for expressions of aggregates; for pairs of aggregates of any types, with any type of key, what each gives alone with a number as the key | `test-group.R`, `helper-oracle.R` |
| Joins by `ray_join()` | data.table's `merge()`: duplicate, missing and `NA` keys of every type and of two types, no rows, 100,000 rows | `test-join.R` |
| As-of joins by `ray_asof_join()` | data.table's rolling join, on 1 and 2 threads: every type of time, equal and duplicate times, a time before the first, `NA` keys and times, no rows, 70,000 rows of `y` in five orders; known instants one nanosecond apart | `test-asof.R`, `helper-oracle.R` |
| Window joins by `ray_window_join()` | data.table's non-equi join with `by = .EACHI`, with bit64 for the sums of integers, on 1 and 2 threads: every aggregate but the median, of every type and of times stored as integers, every type of time, empty windows, `NA`, no rows; at both ends and one nanosecond either side the rows that a sum of powers of 2 names; known text for the least and greatest of zutempo's types | `test-window.R`, `helper-oracle.R` |
| Rayforce's own joins by time, as text for `ray_eval()` | data.table's rolling and non-equi joins on the ranks of the times, on 1 and 2 threads: every pair of types of time, below 0, -0, infinite and missing ones, 3,000 rows and few, tables in memory, on disk and in days; base R for the values a window picks of every type; exact numbers near 2^62 and 2^63 for averages and variances; the engine's groups for sums | `test-join-text.R`, `helper-oracle.R`; without R `join_times` and `window_values` in `tests/c/test_host.c` |
| Pivots by `ray_pivot()` | data.table's `dcast()`, with missing cells; base R's `tapply()` for rows, columns and values of every type; for the names known text, also in a session with another locale, time zone and options | `test-pivot.R` |
| Column names in a query | the same query on plain names | `test-names.R` |
| The Rayfall that `ray_explain()` shows | `ray_collect()`'s rows, from the text run by `ray_eval()` with the values in its comments | `test-explain.R` |
| 64-bit integers handed to zuint | known digits, printed by zuint | `test-eval.R`, `test-types.R` |
| Splayed and partitioned store, written | unpatched upstream Rayforce reads it, against values written out in the test; round trip through a new R process by `identical()`, for every type; the result of every verb, with a column of every type, against what the query gives | `tests/c/exchange/` in upstream-suite.yaml; `test-store.R` |
| A store that another system or R version wrote | values written out in the script, bit for bit, for every type; then this system replaces the table, or adds a date to it, and reads it again | `tools/exchange.R` in exchange.yaml: Linux, macOS, Windows and R 4.3 |
| Splayed and partitioned store, opened | the same table in memory, for every verb and type, with an empty and a missing date; files of unpatched upstream against known values; for symbols of two stores, and of a store moved to the place of an open one, known text | `test-store.R`; `tests/c/exchange/` in upstream-suite.yaml |
| A write to the disk that fails | the old table, the new one, or one refused as cut off, with nothing in between, and after it the same write mends it: for each call in turn that fails, finds the disk full, or is the last before a kill or a power cut, which loses what was not flushed | `tests/c/test_store.c`, on Linux and macOS |
| A store that another process replaces while it is opened, or a Ctrl-C then | the old table, the new one, or the code that makes `ray_open()` try again, for a write before each call in turn that opens a file; after a Ctrl-C the old one or none, and the next try has it | `tests/c/test_store.c`, on Linux and macOS; `test-store.R` with two processes at full speed; `tests/c/test_host.c` (`symbols_added`), for texts added between the look at the size of the symbol file and at their number |
| A write whose result could not be opened | the table that was there, or none: for a record that is refused, and for files that are | `test-store.R` |
| Two processes that write to one store | what one of the two leaves when it is alone, and an error for the other; for a reader the old table or the new one, whole | `test-store.R`: the other write before each step of a write and of `ray_open()`, for tables that differ in types, key, kind and the case of the name, and for two that fit; two processes that add dates at full speed |
| Damaged store files, opened | a classed error whose words say which check refused it, for a valid store damaged at known places; for random damage the oracle of the fuzz harness | `test-store-damage.R`; `tests/c/fuzz_store.c` in fuzz.yaml, and in platforms.yaml without libFuzzer |
| The record of what R knows of a column (`.zuray`) | the record that was written; for hostile ones, that every template is one `column_plan()` takes for the type | `test-store-damage.R`: one bit of each byte changed, records with a right checksum that have a wrong form or contents, versions 1 and 2 |
<!-- markdownlint-enable MD013 -->

## Objects

One row per object that outlives the call that made it. "Sequences" is
the test of its out-of-order use (abort then read, use after end, use
after free). The guard columns name the test, or say why the guard
cannot apply.

<!-- markdownlint-disable MD013 -->
| Object | Sequences | Fork | Unwind | Owner |
| --- | --- | --- | --- | --- |
| Engine runtime | `test-runtime.R`: threads set before the start, unload and start again; every function that reaches the engine (`entry_points()`, which `test-fork.R` checks against the exports) during a query in `test-handles.R` and after a fatal error in `test-eval.R`; `test-memory.R`: a start that fails, then succeeds | `test-fork.R`: every entry point in a child, with and without an engine in the parent | `test-eval.R`: printing jumps out; `test-interrupt.R`: the interrupt handler is R's again after a result, an error and an interrupt | one per process, in static memory; the process that loaded the package owns it (`test-fork.R`) |
| Engine handle | `test-handles.R`: released twice, used after release, collected during a query, used after unload and with a second engine, read from a file | `test-fork.R`: used, released and collected in a child, then right in the parent | `test-eval.R`: a value is freed when printing jumps; `test-interrupt.R`: a discarded result is freed at once | R's external pointer; the count of the runtime it came from refuses it in a later one (`test-handles.R`) |
| Engine table | an engine handle, so `test-handles.R`; `test-values.R`: used in a query, then copied out | `test-fork.R`: made and copied out in a child, then right in the parent | `test-refuse.R`: refused; `test-interrupt.R`: Ctrl-C during a copy in and out; `test-memory.R`: no memory on either side | R's external pointer, which also holds what the engine does not keep; the columns' own handles are released when the table has them |
| Lazy query | `test-query.R`: run twice, added to after it has run, run after its table is gone from R, read from a file, used after unload | `test-fork.R`: built and run in a child, then right in the parent | `test-query.R`: stopped while it sorts, then run again; twenty runs leave nothing in the engine | an R list; the engine handle in it owns the table, and its rules are that row's |
| Opened store | `test-store.R`: replaced, added to and deleted while open, by this process and another; opened while another writes; written over itself; twenty openings leave nothing in the engine | `test-fork.R`: opened and written in a child, then right in the parent | `test-store.R`: a write stopped by Ctrl-C, by a kill and by a lack of permission leaves a whole table, or one that is refused; a Ctrl-C while partitions are moved in waits for the last | an engine handle, whose rules are those above; the files belong to the directory, and a table keeps those it opened (`test-store.R`) |
| Lock of a store | `test-store.R`: taken twice, let go twice, held at every step of a write from the look at the store on, and free after it; another process waits for it | `test-store.R`: let go in a child, and still held in the parent | `test-store.R`: a write that is refused when it has the lock; one that nobody lets go is freed by the collector | R's external pointer; the system lets it go when the process ends |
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
| Values of a query, 64 with its table | values | `test-query.R`: 63 and 64 beside the table |
| Integer `+`, `-` and `*` in a verb, ± (2^31 - 1) | integers | `test-translate.R`: the last one inside and the first outside, both ends |
| `int64` `+`, `-` and `*` in a verb, ± (2^63 - 1) | integers | `test-translate.R`: the same, and 3037000499 and 3037000500 squared |
| `sum()` of integers in `ray_group()`, ± (2^63 - 1) | integers | `test-group.R`: the last one inside and the first outside, both ends, and once and twice around |
| `n()` and `sum()` of a logical, 2^31 - 1 | rows | `test-group.R`: the Rayfall for it at 2^31 - 2 to 2^31, for no test makes so many rows |
| Ends of a window, ± (2^63 - 1) ns, or days, milliseconds or integers of the time | the time's unit | `test-window.R`: from the engine's first and last time and from 0, widths of 0, 1 and 2^63 - 1; for dates past 2^31 - 1 days |
| `sd()` and `var()` in a window, a mean of 1e5 deviations | ratio | `test-window.R`: 0.9e5 and 1.1e5 |
| Numbers as names in `ray_pivot()`, 15 digits | digits | `test-pivot.R`: two that differ in the 16th, which get 17 |
| A double written as text, 15 digits from 1e-7 to 1e15 | numbers | `test-translate.R`: 80,000 random ones from 1e-8 to 1e16, read back by the engine |
| Dates of partitions, 0000-01-01 to 9999-12-31 | days | `test-store.R`: the first and the last inside, and one day either side |
| Directory of a store, 1,011 bytes, or 989 with partitions | bytes | `test-store.R`: at the limit and one past it; 1,023, where R itself cuts a path, and 1,024 |
| Names of stored columns, 200 | bytes | `test-store.R`: 200 and 201 |
| A stored column file: header of 32 bytes, its values, header of the text, text | bytes | `test-store-damage.R`: cut at each and one byte either side; the number of values one below and above |
| Places in the symbol file, below its number of texts | symbols | `test-store-damage.R`: the last one and one more |
| Text in the pool of a column file | bytes | `test-store-damage.R`: up to the last byte, and one byte past it by place and by length |
| Tries to open a table that others replace, 20 | tries | `test-store.R`: replaced at 19 of them and at 20 |
| Version of the record, 1; of a column file, 0 | number | `test-store-damage.R`: 1 and 2; 0, 1, 2, 3 and 255 |
| Rows of a data frame, 2^31 - 1 | rows | `test-refuse.R`: 2^31, with the number faked; no test makes 2^31 - 1 |
<!-- markdownlint-enable MD013 -->

The engine's own limits on how deep source may nest and how far a function
may recurse end in a classed error (`test-eval.R`).

## Interrupts

`test-interrupt.R` sends a fresh R process a real Ctrl-C during a group-by, a
sort, an as-of join, a window join and a copy each way, on Linux, macOS and Windows.
The joins are stopped while they aggregate or merge, and in each of their sorts, with
rows in no order (design §4.5). Also there: an as-of and a window join that are stopped
return no table.

Without R, `cancel_asof` and `cancel_window` in `tests/c/test_host.c` cancel these
joins at each place in turn where the engine looks, by every way that it joins. Each
time the answer is an error, the memory in use is as before, and the next join is right.

Not tested: the stop button of a graphical console. It is heard where R hears a time
limit, which is tested.

## Mutants

`mutation` changes one operator at a time in `src/zuray*.c`, and runs the tests that
`tests/c/mutants.sh` names for the file. On 2026-12-30 it was 805 mutants. The tests
noticed 717 of them, and the other 88 were read. Two showed gaps, which have tests since.
These are left:

<!-- markdownlint-disable MD013 -->
| Why no test notices | Where |
| --- | --- |
| Both ways do the same at the one value where they differ, or that value cannot come: a rest that is exactly one block, a year far outside the range, symbol 0, a table without a column, a stream of ours given to the C library | most `<` and `<=` in all files; `join_ns()`, `to_ns()` and `to_secs()`; `joined_parts()`; `ray_sock_split_host()`; `zuray_fileno()` and `zuray_ferror()` |
| Only the time or the memory it takes: how often it looks for a Ctrl-C, whether a string is found in the cache, the room for a table that grows | `check_text()`, `add_symbols()`, `read_text()`, `zuray_cache_slot()`, `joined_parts()` |
| A check behind it refuses the same: the engine's, the system's for a long path, or the next line's | `join()`, `check_head()`, `is_plain_name()`, `claim_names()`, `move_in()`, `zuray_write_parted()` |
| One element is read past an end, and not used. Under the sanitizers those in `src/zuray_convert.c` end the C tests | loops in `convert()` and `guid_text()`; `check_text()`, `zuray_store_days()`, `file_is()`, `zuray_parted_write()` |
| A buffer is a little too short, and `R_alloc()` or the engine's heap had rounded it up | `print_engine_text()`, `native_to_utf8()`, `zuray_handle_format()`, `add_symbols()`, `zuray_write_parted()` |
| A flush that the next write to the same directory repeats | `move_in()`, for the name of a new date |
| Its test is in `test_host`, which has that file without mutants | the second look in `read_symbols()` |
| Only after another failure that the tests do not make: no memory in the middle of a table of partitions, a list that R has refused before | `new_parts()`, `write_failed()` |
| The test is skipped there, because it depends on how fast the machine is | the tries for the lock in `zuray_lock_store()` |
| Only the words of an error that is a mistake in this package | `zuray_flat_column()` |
<!-- markdownlint-enable MD013 -->

A mutant that makes a test run out of time counts as killed. `build/mutants/late.txt` has
those, for being slow is no proof that a test noticed.
