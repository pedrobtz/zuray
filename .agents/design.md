# RFC 0082: `zuray`, the Rayforce columnar engine in R

Adopted from
[RFC 0082](https://github.com/pedrobtz/packages/blob/b0a0614989c46cea0330a8864bfa21e594a99c39/rfcs/not-started/0082-zuray-rayforce-columnar-engine-for-r.md)
on 2026-12-28. This file is the single source of truth for the design; the RFC
is now a pointer here.

- **Decision:** Go ahead (maintainer, 2026-12-28). This reverses the drop of
  2026-12-26 recorded in
  [the triage](https://github.com/pedrobtz/packages/blob/main/rfcs/triage-2026-12-26.md).
- **Status:** Started. The go/no-go spike ran on 2026-12-28 and the answer
  is go (§9). §10 says which decisions the maintainer has settled and which
  are still proposals.
- **Date:** 2026-11-29.
- **Packages:** `zuray`, which does not exist yet. On 2026-11-29 crandb
  returned `not_found` for `zuray`, `zurayforce` and `rayforce`, and
  there was no `pedrobtz/zuray` repository. `Imports:` none beyond base R.
  `Suggests: testthat (>= 3.2.0), withr, zucsv, qio, data.table`.
  Vendors Rayforce v3.6.0 (MIT, Anton Kundenko), whose only
  third-party code is `src/ops/hash.h`, based on wyhash (Wang Yi, The Unlicense). MIT for the package's own code.
- **Source:** a clone of
  [RayforceDB/rayforce](https://github.com/RayforceDB/rayforce) at `dev`,
  commit `535df0d` (2026-11-28), was read but not built: `README.md`,
  `LICENSE`, `RELEASE.md`, `AGENTS.md`, `Makefile`,
  `include/rayforce.h`, `src/core/{runtime,pool,crash}.c`,
  `src/vec/vec.c`, `.github/workflows/`, and a grep of `src/` for the
  calls in §4.4. Repository metadata, releases and contributors came
  through `gh` (tag `v3.0.2` is commit `d5a44cd`, 2026-11-06).
  [RayforceDB/rayforce-py](https://github.com/RayforceDB/rayforce-py)
  was read only through its metadata. The zugodb design (RFC 0075) is the
  nearest model, and `tools::CRAN_package_db()` was checked on
  2026-11-29. The spike then built and ran v3.6.0 (§9, §13).

## 1. What zuray is

`zuray` vendors Rayforce and compiles it into an R package. Rayforce is
a columnar analytics engine in pure C with no dependencies. It runs
queries as a lazy operation graph, which an optimiser rewrites and a
thread pool executes over morsels. Its own query language, Rayfall, is a
Lisp in the kdb+/q tradition. Its README lists these features:

- grouped aggregation, pivots, sorting and joins, including as-of and
  window joins;
- graph traversal over CSR adjacency (BFS, PageRank and others);
- HNSW vector search;
- splayed and date-partitioned on-disk tables, read with `mmap`;
- CSV and Parquet readers.

From R, `zuray` moves data frames into the engine and back, runs Rayfall
source, and offers a few lazy R verbs that are translated to Rayfall
queries:

```r
rt <- ray_table(trades)                    # copies columns in, once
ray_eval("(select {from:t by: Symbol Qty: (sum Qty)})", t = rt)
ray_group(rt, .by = "Symbol", qty = sum(Qty)) |> ray_collect()
ray_asof_join(trades, quotes, on = "Symbol", by_time = "Time")
```

### 1.1 What zuray is not

- **Not SQL and not DBI.** Rayforce has no SQL front end, so `zuray`
  offers no `dbConnect()`. zugodb (RFC 0075) is the portfolio's DBI
  engine. A SQL front end could later be built from `zusql`
  (RFC 0066) plus a planner that lowers SQL to Rayfall queries, but
  that is a project of its own and out of scope here (Q6).
- **Not a dplyr backend in v0.1.0.** The verbs in §5 are small and
  explicit. A `dbplyr`-style translation waits until those verbs are
  stable (Q5).
- **Not a server.** Rayforce's IPC, RDMA, multicast and REPL code is not
  compiled (D4).

### 1.2 Where it sits among CRAN packages

These versions were checked on 2026-11-29:

- **`data.table`** 1.18.6.1 and **`collapse`** 2.1.9 already offer fast
  in-memory grouping, rolling (as-of) joins and pivots with no external
  engine. Speed alone is not a reason to admit `zuray`.
- **`duckdb`** 2.0.1 is the mature embedded columnar engine. It speaks
  SQL, has an 8 MB tarball, and is written in C++.
- **`arrow`** 26.0.1.1 handles the Arrow format and Acero queries. It
  needs the Arrow C++ library.

No CRAN package today offers a kdb-style engine: one process-wide symbol
table, splayed and date-partitioned tables on disk, and as-of and window
joins, all in one C library. Graph traversal and vector search over the
same columns are a second gap. That is the case for D1, and it is a
narrower case than speed.

### 1.3 Upstream health

This was the question that stopped zugodb's engine (RFC 0075 §1.3).
Rayforce's answer is much stronger, though not yet complete:

- **Activity.** The repository was created on 2023-02-23 and has about
  4,800 commits on `dev`, the latest on 2026-11-28. Releases follow a
  tag-driven process (`RELEASE.md`): v2.9.0 came out on 2026-09-19 and
  v3.0.2 on 2026-11-06, with a further dev pre-release on 2026-11-14.
  The repository has 297 stars.
- **People.** One author made 3,879 of the commits. The next
  contributor made 498, and four more made between 39 and 146 each. The
  project is sponsored by a trading firm (Lynx). The bus factor is low,
  but higher than SlothDB's single author.
- **CI.** Linux and macOS are tested on every merge, with a nightly run,
  fuzzing (`fuzz/` has harnesses for CSV, Parquet, eval and parse) and
  an audit workflow. The Windows entry in the matrix is commented out.
- **Stability.** The README promises no ABI or API stability between
  revisions. Vendoring a pinned release absorbs that risk, but each
  update may break the glue code (D3).
- **Machine assistance.** An audit workflow runs on a self-hosted runner
  labelled `claude-code`, and the repository has an `AGENTS.md`. This
  matters less than for SlothDB, because the project has a release
  process, CI that passes, and outside contributors.

## 2. Scope

v0.1.0 covers:

1. One engine runtime per R session, created on first use and destroyed
   when the package unloads.
2. Moving data both ways between data frames and Rayforce tables, for
   the types in §6.
3. `ray_eval()` for Rayfall source, with R values bound as names.
4. Verbs translated to Rayfall queries (§5.1): filter, select,
   group and aggregate, sort, join (inner, left, as-of, window), pivot.
   Each verb is lazy and runs on `ray_collect()`.
5. Splayed and partitioned tables on disk: write, open with `mmap`,
   and query without loading.
6. A thread count that is set from R and that defaults to two threads
   under `R CMD check`.

Graph, HNSW, Rayforce's own CSV and Parquet readers, and the journal and
AOF storage are compiled but not exposed in v0.1.0 (Q3, Q4).

## 3. Position in the `zu*` family

- **`zucsv` and `qio`** read CSV and Parquet into data frames, which
  `ray_table()` then takes in. This follows zugodb's D9: the family's
  readers come first. Rayforce's own readers are a second
  implementation, so they serve as test oracles (§8).
- **`zutable`** (RFC 0074) is typed in-memory tables with a SQL-shaped
  bracket. `zuray` is an engine, not a table class. A `zutable` could
  become one input type later.
- **`zuarrow`** could carry columns in without an R copy once §6's
  zero-copy question is settled (Q2).
- **zugodb** is unchanged. Its D11 should record that Rayforce was
  considered as a core and set aside for zugodb because it has no SQL.

## 4. Architecture

### 4.1 Vendoring

`src/vendor/rayforce/` holds `src/` and `include/` from tag v3.6.0 (commit
`518d7d12c8da06692a547f38dbd5879ed4662f18`, 2026-12-14), without the
files in `tools/rayforce-exclude.txt`: the REPL and `main` in `src/app/`,
the networking listed in D4, and `core/crash.c`, whose signal handlers
nothing in the package would call. `tools/vendor.sh` copies the tree in and
applies the patches in `tools/patches/`. `src/vendor/PROVENANCE` records the
tag, the commit, a digest of the files taken and the patches applied (D17).
`tools/verify-vendor` rebuilds the tree from upstream and compares.

v3.6.0 needs the same kinds of patch as v3.0.2 and carries two more
releases of fixes. It is about 347,000 lines, against 240,000. Installed, the
package takes 6.7 MB on Windows, 7.4 MB on macOS and 31.0 MB on Linux (CI,
2026-12-30, at 50d9204). The compiled library is nearly all of it: 6.1, 6.7 and
30.3 MB. The Linux size is debug information: R is set up there to compile with
`-g`, and the library keeps it, some 23 MB. Without it the library was 7.4 MB
(2026-12-29), and in the clang23 container, whose R compiles without `-g`, it is
7.0 MB. The rest is the engine's code. `R CMD check` reports the size as INFO, not
as a NOTE.

It stays as it is. R's checks allow no `-g0` in `src/Makevars`. A rule there that
strips the library would take away the line numbers that valgrind and the
sanitizers report. Who wants a small library sets `_R_SHLIB_STRIP_=true`, or runs
`R CMD INSTALL --strip`.

The networking can be left out, but `ops/system.c` and others still refer
to it. One small file of stubs, `src/zuray_net.c`, supplies the missing
symbols. Stubbing `ray_ipc_decompress` means that compressed journals cannot
be read.

### 4.2 Build

`src/Makevars` lists the objects and passes only `-I`, `-include` and
`-pthread`. It serves Windows too: every macro the engine needs is in
`src/zuray_host.h`, the header put in front of each file (2026-12-29).
`DESCRIPTION` does not ask for a C standard (2026-12-29; the spike used
`USE_C17`). The engine is C17 and compiles cleanly as C23 too, R's default,
with GCC 16 and with clang. With `USE_C17`, R takes the compiler and its flags
from `CC17` and `C17FLAGS`. The shared analyzer and UBSan jobs set only `CC` and
`CFLAGS`, so they did not work. R's checks flag any `-O`, `-f`, `-m` or `-std`
flag in `PKG_CFLAGS`, so neither upstream's `-march=native` nor its
per-file strict floating-point flags (`FP_STRICT_*`) carry over. Without
them, sums and means were bit-identical to upstream's release build, and
`dev` and `var` differed by about 1e-13 relative. One risk remains: gcc on
aarch64 may fuse multiply-adds in `enc_alp.c`.

Windows needs small patches, because upstream has no Windows CI and its
port has drifted: `timegm`, a variable named `far`, a missing include, and
unguarded `sysconf`, `madvise` and `pread`. It also needs
`_WIN32_WINNT=0x0A00` and `_FILE_OFFSET_BITS=64`, which the header sets. On Linux,
`canonicalize` in `datalog.c` clashes with glibc and is renamed.

### 4.3 Runtime and global state

The engine holds process-global state: the symbol table (`g_sym`), the
thread pool (`g_pool`), the global environment and the heap. Error
messages are thread-local. So the package creates one runtime, on first
use, with `ray_runtime_create()`, and keeps it until `.onUnload()`.
The symbol table only ever grows. `ray_runtime_info()` reports its size,
and the documentation says that a long session with many distinct
strings will hold their memory.

A forked child (`parallel::mclapply()`) inherits the engine's memory but
not its worker threads. The package records the process that loaded it. In
any other process every entry point is an error, and finalisers do nothing
(D14). Recording the process that created the runtime would let a child
start an engine when its parent had none, so the answer would depend on what
the parent did before (2026-12-29).

R values that wrap a `ray_t*` are external pointers whose finalisers
call `ray_release()`. The engine allocates from its own buddy heap
through `mmap`, not through R, so R's garbage collector cannot see that
memory. `ray_runtime_info()` reports it as well.

Decided in Stage 2 (2026-12-29):

- **The engine is entered in one place**, `call_engine()` in `src/zuray.c`,
  which returns a failure as a value. R code raises it, so no jump crosses
  the engine's frames.
- **Finalisers wait while a query runs.** R may collect inside the progress
  callback, where the engine must not be called. A handle given up there is
  put on a list, and released when the query has ended.
- **The library stays loaded while there are handles**, since their
  finalisers are in it. `.onUnload()` stops the engine all the same.
- **Workers take no signals.** One could otherwise run a signal handler of
  R's. Since Stage 7 that holds for every thread that the engine starts, also
  the one that writes files back on Linux.
- **1 to 256 threads**, the caller's included. The engine sizes its counters
  for 256 (`RAY_QS_MAX_WORKERS`). R CMD check gets two.

Decided in Stage 3 (2026-12-29):

- **A copy alternates between the two sides.** Reading or making an R string
  can allocate and jump, so text goes in steps of 65,536 rows: R's part, then
  the engine's. Between steps a handle owns the engine's vector. The loops are
  in `src/zuray_convert.c`, which has no R in it.
- **A copy hears Ctrl-C** every 65,536 rows, as a query does, and out of memory
  on either side is an error. Both leave nothing behind.

### 4.4 What CRAN's compiled-code checks flag

With the patches below, `R CMD check --as-cran` was clean on Linux, macOS
and Windows (§9).

- **`exit()`**, in `lang/syscmd.c` and `ops/builtins.c`: returns an error
  instead, as upstream's own fuzzing build does.
- **`abort()`**, in `lang/eval.c`, `mem/heap.c` and `table/domain.c`:
  never replaced by `Rf_error()`. Some sites hold a lock, and a worker
  thread can reach some of them. Three sites set a sticky failure flag and
  request an interrupt, and the R error is raised once the engine has
  returned. The four out-of-memory sites in `table/domain.c` leave the old
  array off the list of things to free: it leaks, but stays valid for its
  readers. They do not set the flag, because the engine stays correct
  (2026-12-29). The calls left in the tree are inside `#ifdef DEBUG`.
- **`stdout` and `stderr`**: a header added with `-include` redirects them
  to a queue, with no edits to upstream's files. Text from every thread is
  queued, the main thread's too, and R prints it once the engine has
  returned. Printing in R can jump out, on an interrupt or a broken
  `sink()`, and must not do so through the engine's frames (2026-12-29).
- **`signal()` and `sigaction()`** were only in `core/crash.c`, which is
  not vendored.
- **`getenv()`** in `core/pool.c` is allowed. The thread count is set from
  R (§2, item 6).
- **`system()` and `popen()`** are not flagged. The package compiles the
  engine with `RAY_NO_SHELL`, which makes `.sys.exec` an error, and
  `.sys.cmd` too when the command is not one of the engine's own: it hands
  those to the shell (D15, 2026-12-29).

Workers are `pthread` threads (`CreateThread` on Windows) that never
call R. All R API calls stay on the main thread.

### 4.5 Interrupts

While a query runs, two things listen for Ctrl-C. A handler, installed only
for that call, calls `ray_request_interrupt()`: for `SIGINT`, and on Windows
a console handler (2026-12-29: the callback is as slow there as elsewhere).
The progress callback runs
`R_CheckUserInterrupt()` inside `R_ToplevelExec()` and requests an
interrupt if it fires. The callback alone is not enough, because it can go
seconds without being called.

A result is discarded whenever an interrupt was requested during the call,
even if the engine returned a table. A cancelled window join once returned
a normal-looking table with almost every row wrong.

A group-by, a sort and an as-of join on 5 million rows stopped within 0.3 s
in every run of Stage 2, on Linux, macOS and Windows. The test allows one
second and prints its times. It uses fewer rows on a build where one query
takes over half a second, such as the one for coverage. The spike's
40-million-row sort took up to 1.45 s.

**The as-of and window joins listen throughout** (2026-12-29, #30). As vendored the
engine looked for no interrupt in an as-of join, nor while a window join sorts `y`. In
runs with 10 million rows in no order on an M-series Mac a Ctrl-C was heard after up to
19 s, and in the sort after up to 5 s. Patch 0010 looks once in 65,536 rows, as the
engine's other serial loops do, and there also calls the progress callback, on the main
thread alone. In the same runs it is now heard within 0.02 s. The cost is about 1% of
an as-of join, and none that could be measured in a window join. It looks too where the
join searches an index of parts for each symbol (§5), and where it asks of each row
whether a key is null: a build without optimisation needs over a second for that. To
the engine too a cancelled join is now an error, which has freed what it held.

An interrupt is not an error. R code gets a condition of the classes
`zuray_interrupt` and `interrupt`, and then the top level, as from R's own
Ctrl-C (2026-12-29).

A process whose parent ignores Ctrl-C ignores it too: a background job on
Unix, and any process of a CI job on Windows. R leaves that as it is, and so
does a query (2026-12-29). The tests undo it in the process they interrupt.

## 5. Public R API (proposed)

```r
# Runtime
ray_runtime_info()                 # versions, threads, heap and symbol bytes
ray_set_threads(n)

# Data in and out
ray_table(df, strings = NULL, lossy = "error")  # data frame -> ray table
as.data.frame(rt)                  # and as_tibble() if tibble is installed
ray_eval(src, ...)                 # Rayfall source; ... binds R values as names

# Lazy verbs, run by ray_collect()
ray_filter(.rt, expr)
ray_select(.rt, ...)
ray_group(.rt, .by, ...)           # named aggregate expressions
ray_arrange(.rt, ...)
ray_join(x, y, on, how = c("inner", "left"))
ray_asof_join(x, y, on, by_time)
ray_window_join(.x, .y, .on, .by_time, .window, ...)
ray_pivot(rt, rows, cols, value, fun)
ray_explain(q)                     # the Rayfall query the verbs became
ray_collect(q, times = NULL)       # and as.data.frame(q), as_tibble(q)

# On disk
ray_write_splayed(rt, dir, partition_by = NULL, table = NULL, overwrite = FALSE)
ray_open(dir, table = NULL, check = TRUE)   # mmap; no load
```

Expressions in the verbs are R expressions, captured and translated to a
Rayfall query. They are not strings. Only a fixed set of functions
translates: arithmetic, comparison, `&`, `|`, `!`, `is.na`, `%in%`,
`sum`, `mean`, `min`, `max`, `n()`, `first`, `last`, `sd`, `var` and
`median`. Anything else is an error that names the function, not a
silent fallback to R.

**In a verb that takes named columns in `...`, every argument before `...` starts
with a dot** (maintainer, 2026-12-29), because R matches a column's name partially
against it: `ray_select(rt, r = price * 2)` took `r` for `rt`. Verbs without `...`
keep plain names. `ray_filter()` has no `...`, and has `.rt` so that the row verbs
agree.

Decided in Stage 4, for the row verbs (2026-12-29):

- **A name is a column, or else a variable of the caller**, as in R's own data
  masking. It is read when the verb is called, so that a query does not change
  afterwards. A function does not count: a misspelled column is often one's name.
- **A value from R is one value**, except after `%in%`. Recycling a vector along
  the rows would depend on their order.
- **What needs no column is computed by R**, from the functions that translate
  and `c()` and `:`, which only write down values. Any other call is refused even
  then, or which functions work would depend on where the columns are.
- **Aggregates are refused by name** in the row verbs: they have one value for
  many rows.
- **`ray_select()`** keeps a plain column under its name, and any other
  expression needs one. All see the columns of `.rt`, not each other. The engine
  does otherwise: in its `select` an expression reads a column made before it, if
  one has the name. So a new column's name in the query is always a new one. And an
  expression that reads a column passed on is made before that one, or, where there
  are no rows, what is made of it may have no type for the next verb (2026-12-31, #53).
  `xcols` puts the columns back in order. For the same reason `ray_group()` makes text
  of symbols before the groups. No column at all, or two of one name, is an error.
- **`ray_arrange()`** takes `desc()` for high to low, dplyr's word. It is not a
  function of zuray's. `NA` is last either way, as in dplyr and data.table.
- **`ray_filter()`** takes one condition, which must be a logical. `NA` drops the
  row.
- **Row names, and names of elements, are dropped** in a query's result: a filter
  or a sort would have to carry them along. All else that R keeps of a column
  stays while a verb passes it on (§6).
- **A verb takes a table or a query**, not a data frame: that would copy it into
  the engine at each call.
- **`as_tibble()` has a method for a query** and makes the check that it makes for
  a table (#23). Without one, tibble would take the data frame unchecked.

Decided in Stage 5, for groups, joins and pivots (2026-12-29):

- **The rows of a result are in no particular order.** The engine's order depends
  on the route that it takes. `ray_arrange()` sorts.
- **`.by = NULL` is one group of all rows**, also of a table with none, as
  `sum(integer())` is 0. No aggregate gives the distinct keys, as in dplyr's
  `distinct()`.
- **An expression in `ray_group()` can combine aggregates**: `sum(x) / n()`.
  Outside one only the columns in `.by` have a value. Inside one a value from R
  alone is refused, because its sum over the rows is seldom meant.
- **`sum()` takes numbers, logicals and durations; `mean()` and `median()` also
  date-times; `sd()` and `var()` only numbers and logicals.** The mean of dates or
  times of day can be a part of a day or millisecond, which the engine's type
  cannot hold. zutempo defines no `mean()` or `median()`, so its types have none.
- **`min()` and `max()` refuse a factor that is not ordered**, as R does. They
  compare an ordered one by its levels, and text by its bytes, as a sort does. Text
  that is none of the levels, which only a partition that Rayforce wrote can have, is
  as `NA` there, and sorts last, for R would have made it `NA` (2026-12-31, #66). Until
  then they passed over it. `first()` and `last()` give the text.
- **`median()` of numbers is always a double.** R's is an integer for some data and
  a double for other.
- **`.by`, `on`, `rows`, `cols` and `value` refuse a named vector.** dplyr reads
  the names as a renaming; nothing here would, and silence would hide that.
- **A join's keys come from `x`**, with its type, time zone and levels, as in
  dplyr. The columns are those of `x`, then those of `y` without its keys.
- **Keys of two types match as R's `==` has them, or are refused.** An integer, a
  logical, a double and an `int64` are made the wider of the two, but an `int64` and
  a double are refused, for a double is not exact above 2^53. A factor is its text.
- **A logical column of `y` can become `NA` in a left join**, so it is passed as an
  integer and made a logical again. Since 2026-12-31 (#46) also one that a query
  computed, or that Rayforce wrote.
- **`ray_pivot()` reads the distinct values of `cols` when it is called**, as
  dbplyr's `pivot_wider()` does: a query must know its columns. All else is lazy.
- **`fun` is the name of an aggregate**, bare or a string. An R function could not
  be translated.
- **An empty cell is what `fun` gives for no values**, as in `dcast()`: 0 for `sum`
  and `n`, else `NA`. There is no `na.rm`; `ray_filter()` takes `NA` away before.
- **New columns are sorted by value**, factors by their levels and `NA` last, as
  `ray_arrange()` sorts. More than one column in `cols` gives names joined by `_`,
  as in `dcast()` and tidyr.
- **Their names are the same in every session**: numbers with 15 digits, or 17 if
  two would look alike, dates and times in ISO 8601, date-times in UTC. Two alike,
  or one like a column of `rows`, is an error, not a changed name.
- **A pivot of no rows has only the columns in `rows`**, for there are no values to
  name others.

Decided in Stage 6, for as-of and window joins (2026-12-29):

- **The rows of a result are those of `x`, in their order**, each once. In other joins
  there is no order.
- **`NA` matches nothing**, in a key or in a time, in both joins. In a window join the
  engine would match it to `NA`.
- **Of equal times the last row of `y` counts** in an as-of join, as in data.table with
  `mult = "last"`. The time in the result is that of `x`.
- **`NULL` in place of keys makes all rows candidates**, in `on` and `.on`. They have
  no default, so that nobody forgets them.
- **`ray_asof_join()` sorts `y` by its time first, unless it is in order** (2026-12-29,
  #30). Otherwise the engine sorts both tables, on one thread. `xasc` keeps the order
  of equal rows, so the matches are the same. With 5 million rows in each table, on an
  M-series Mac, a join in no order took 0.9 s instead of 8.9 s, and with eight more
  columns in `y` 1.9 s instead of 9.2 s. In order of time it took 0.27 s both ways, and
  with the eight columns 0.37 s instead of 0.36 s. The sorted copy takes memory.
- **It does not sort by the keys as well** (2026-12-29, #30). For 1,000 keys that took
  0.6 s. But `xasc` by several columns leaves an index of parts on the first, in which
  the engine looks for a symbol from the first part on: with 100,000 symbols in a
  million rows the join took 16 s, and 0.7 s without any sort. The engine's own text
  can still meet this. A table from a store cannot: its indexes are not read (§7).
- **A time is a date-time, a date, a time of day, a duration, an integer or an
  `int64`.** The two times match in type as keys do. A double is refused, as a time and
  as a key, and so is text in `STR`: the engine takes neither.
- **Both ends of a window are included.** `.window` is two values, the earlier one
  first: a `difftime` or a `duration`, a number for an integer, and either for a date.
- **A window is exact.** A `duration`'s nanoseconds go to the engine as digits. A part
  of a day, for a date, or of any unit reaches no value beyond it. An end past the
  engine's last time stops there and does not wrap round.
- **In a window join an aggregate takes the columns of `.y`, and all else those of
  `.x`.** So the two may have columns of one name. A column of `.x` alone in an
  aggregate is an error. The columns of `.y` are not in the result.
- **A window without rows** gives 0 for `n()` and `sum()`, and `NA` for all others, as
  a group of no values does.
- **`sd()` and `var()` can be `NA` in a window for lack of digits** (§5.2).

`ray_eval()` returns a scalar or a vector as an R vector, with the types of §6,
and a table as a data frame. A dict, a list or a function, for which R has no
one form, is an engine handle (2026-12-29).

Values in `ray_eval(src, ...)` (2026-12-29):

- **A name belongs to the text alone.** The text runs as a function whose
  parameters are the names. So a value cannot outlive the call or change a
  variable, and a function that the text calls does not see it. Plain local
  variables were set aside, because the functions the text calls did see them.
- **A name is refused** if Rayfall cannot read it as one, if it is a function or
  a word of Rayfall's, or if a table in the call has a column of that name.
  Inside a query a parameter hides a column, unlike a global, so
  `where: (> price 5)` would test the value and not the column.
- **A vector of length one is a single value**, as in Rayfall text, and in `I()`
  a vector. Rayfall treats the two differently: `(type x)` is `f64` or `F64`.
- **At most 64 values**, the engine's limit for one call.

Each error has the class `zuray_error` and one of `zuray_engine_error` (with
the engine's `code`), `zuray_fatal_error`, `zuray_fork_error`,
`zuray_busy_error`, `zuray_handle_error`, `zuray_argument_error`,
`zuray_value_error` (with `column` and `row`: a value that one side cannot
hold) and `zuray_store_error` (files on disk, §7). These are the portfolio's `<package>_<kind>_error`, one for each thing
a caller would do differently (2026-12-29).

### 5.1 Translation

Each verb becomes a Rayfall query value, a dict and an expression tree,
that runs through the public `ray_select()`. The C graph API is not used:
it is an internal header with no stability promise, and it has no builder
for window joins. `rayforce-py` takes the same route. The price is that the
engine's planner decides the plan, and that `ray_explain()` can show the
query but not the optimised graph.

Names need care, because Rayfall resolves them loosely:

- Columns are checked in R. Rayfall reads a missing column as a global.
- Columns are renamed to `c1`..`cn` for the query and restored on collect.
  Names such as `Sepal.Length`, `by` and `where` otherwise fail or change
  the query. A new column takes the next number, so no two share a name.
- A user can rebind a builtin through `ray_eval()`. After
  `(set sum count)`, `sum` silently counted. Before a query runs, every function
  that it calls must still be the engine's own.

Decided in Stage 4 (2026-12-29):

- **A query is kept as a tree and becomes text when it runs**, through
  `ray_eval()`'s way in. The text that `ray_explain()` shows is what runs.
- **A value goes into the text as a literal** if Rayfall reads the same one from
  it: a whole number, a double of at most 15 digits between 1e-7 and 1e15, text.
  Any other is a parameter `v1`..`vn`, as is every date and time. A query with
  more than 63 of those beside its table is an error, by `ray_eval()`'s limit.
- **`ray_explain()` returns text that runs.** Comments above it say what `c1` and
  `v1` stand for, the values as R code that is exact to the last bit.
- **A group is two `select`s** (Stage 5). The inner one has `by` and the plain
  aggregates, and the outer one the guards on them. Both in one took ten times as
  long. A user sees it only in `ray_explain()`.
- **In a join the columns of `y` get the numbers after those of `x`** (Stage 5), and
  a key that both must change to match is a helper column, `k1`..`kn`.
- **Filters are merged, other steps nest.** Two filters in a row are one `where`,
  and a selection goes in the same `select`. After that a verb reads the result
  of the one before. A chain of some 150 nested steps is an error of the engine's.

### 5.2 Matching R

The verbs give R's answers, at some cost in speed, where the engine's own
rules differ:

- **Comparisons.** To the engine, null is below every value and equal to
  itself, so `x < 5` is true for `NA`. The translation adds null guards. A
  computed logical column is held as an integer with nulls and converted
  on collect.
- **Logic (2026-12-29).** A logical is translated to two conditions, where it is
  `TRUE` and where it is `FALSE`; it is `NA` where neither holds. So `&`, `|` and
  `!` need no guards of their own, and a filter uses the first alone.
- **`%in%`.** `NA` never goes into the set. It is tested separately.
- **Aggregates.** The engine skips nulls. `na.rm = FALSE`, the default,
  also counts them and returns `NA` if there are any. `sd` and `var` use the
  sample forms.
- **`first` and `last` (2026-12-29).** The engine's skip nulls too. The first of
  `(nil? x)`, which has none, says whether the first value was one. So the route by
  row numbers, which was planned here, is not needed.
- **`first` and `last` beside each other (2026-12-31, #49).** One of a `TIMESPAN` sends
  its query to an older way of the engine through groups, where all `first`s of a group
  shared one row number, and all `last`s another. So one could be null, or 0, that is
  right alone, and with several threads at random. The engine is patched (0020), and
  not the verb: it is a fault that upstream's own comment names, any query as text has
  it, and the verb could not tell which way a query goes.
- **Groups by a duration (2026-12-31, #52).** `min()` and `max()` of an ordered factor
  look for places in the levels, which the engine does group by group, and there it
  left `TIMESPAN` out of its list of keys. Patch 0021 adds it.
- **An aggregate in the argument of another (2026-12-29, #27).** The verbs refuse it.
  That is a choice for a clear API, not a guard. As vendored the engine could crash on
  text beside one: where it takes the groups one by one, `min`, `max` and `mode` of a
  `STR` column wrote no value and left what the memory had held. Any output with a
  value for each row led there too. Patch 0009 mends it, for the text of `ray_eval()`.
- **Aggregates of no values (2026-12-29).** `sum` is 0, and all others are `NA`:
  the engine has no infinite number for R's `min()` and `max()`, and no `NaN` for
  its `mean()`. There is no warning, for a query cannot tell R of one group.
- **Integers.** The engine wraps on overflow. Integer `+`, `-` and `*` run
  in 64 bits and become `NA` outside R's range. `sum()` of an integer
  column is 64-bit.
- **64-bit integers (2026-12-29).** They follow zuint. Its result out of range is
  `NA`, found by a second computation in doubles. A sum that wraps round is 2^64
  from the same sum in doubles. A whole double from R is an
  `int64` too. An `int64` with another double is refused: the engine compares and
  adds the two as doubles, which is wrong above 2^53. `x / 1` makes it a double.
- **Doubles (2026-12-29).** `x %/% y` is the lower of the engine's `div` and a
  quotient made from `x %% y`: `div` gives `1 %/% 0.1` as 10, and R 9, and the
  other gives `-1e-20 %/% 1` as 0, and R -1. `x %% y` is the engine's, which is
  exact. R's goes through `long double`: it is the same on arm64, but has other
  last digits on x86_64, and without that type `1 %% 0.1` is 0. So the tests
  compare with an exact division, not with R. `1^NA` and `NA^0` are 1. The
  engine has no infinite number, so what R makes `Inf` is `NA`, and the
  documentation says so. So it does of `^`, whose last digit can differ.
- **Sorting.** `NA` sorts last, through a helper column. Strings sort by
  byte, not by locale, and the documentation says so. A factor sorts by its
  levels, and -0 with 0, which the engine puts before it (2026-12-29).
- **Types that do not mix (2026-12-29).** A comparison takes two numbers or two
  values of one type. R compares a date with text or a number by turning one into
  the other, which is seldom meant. A factor is compared as text and has no `<`.
  Arithmetic on dates and times is refused for now: R picks the units of a
  difference from the data.
- **Joins.** A non-key column in both tables is an error; the engine would
  overwrite one with the other. `NA` keys match each other in inner and
  left joins, as in R, and never in as-of joins. Row order is unspecified
  unless sorted.
- **Window joins.** `median` is refused, because the engine has none in a window.
  Expression arguments are computed as columns first, because it takes no others. The
  verb also goes around these faults of v3.6.0 (2026-12-29), and still does, although
  patch 0019 mends them for the text of `ray_eval()`:
  - `min`, `max`, `first` and `last` of a `TIMESPAN` keep one byte of eight. They run
    on 64-bit integers.
  - `first` and `last` of a logical are not set where a window has no rows. They run
    on integers, and so does the flag that says whether the first value was one.
  - `sum` of 64-bit integers is a signed sum in C, which must not overflow. In
    `ray_group()` it wraps round. So the upper and the lower 32 bits are summed apart.
  - The mean of 64-bit integers and times adds in 64 bits and wraps round. It runs on
    doubles, and for a date-time on days and the rest of the day apart.
  - Text is refused. Its `first` and `last` are found by row number, and its `min` and
    `max` by place in the sorted order.
  - `sd` and `var` subtract two large numbers, and no digit is right for values far
    from 0. They run a second time on the values less their mean over all rows with
    the same keys, and the better one is taken. The variance of equal values is 0. One
    that is less than 1e-10 of the squared mean would have few right digits, so it is
    `NA`, and the documentation says so.
- **As-of joins (2026-12-29).** v3.6.0 reads a time of 32 bits as 64, past the end
  of the column, so an integer is widened. It orders a double by its bits, wrongly
  below 0, so a double is refused. Patch 0018 mends both for the text of `ray_eval()`.
- **The engine's own joins by time, as text (2026-12-30, #28).** Patches 0018 and 0019
  make right what was wrong in silence, or an error where there is no right answer:
  - Each time is read by its own type, on every way that these joins take. A double is
    compared by its value: -0 is 0, and a null is before all others.
  - Times that count different things, such as days and nanoseconds, are an error, and
    so is a type that is no time. An integer compares with the count of any but a
    float. Rayforce converts neither, and to guess a unit is worse than to refuse.
  - An aggregate over a window is what the engine's `select` gives for those rows. One
    that no window computes, and an output that is not `(op column)`, are errors.
  - Left as they are: `sum` and `prod` of 64-bit integers wrap round, as in the engine's
    groups. A column alone gives nulls, which upstream's tests ask for. In a window join
    a null key matches a null, and a row without a time is before all others. An as-of
    join matches neither, and nor do the verbs.

## 6. Types

- **`logical` to `RAY_BOOL`.** The type cannot hold a null, so a column
  with `NA` is an error that names the column, the number of `NA`s and the
  fix: `as.integer()`, which keeps them. `ray_eval()` refuses a scalar `NA`
  too.
- **`integer` to `RAY_I32`.** `NULL_I32` is `INT32_MIN`, which is
  `NA_integer_`.
- **`double` to `RAY_F64`.** Rayforce's null is NaN, so R's `NA` and
  `NaN` both become null and both come back as `NA`. `Inf` and `-Inf` are
  an error by default: they survive a copy, but arithmetic, `sum`, `mean`
  and `max` turn them into null.
- **zuint's `int64` to `RAY_I64`.** `NULL_I64` is `INT64_MIN`, which is
  zuint's `NA`. Every 64-bit integer that comes back has the class
  `c("zu_int64", "integer64")`, set in C whatever is installed (D18). The
  result loads `zuint`, because without its methods R prints a wrong number;
  where it is not installed there is a warning. A plain `integer64`, from
  `bit64`, goes in too and comes back as zuint's: the same values, another
  class. zuint's `uint64`, `int128`, `uint128` and `decimal128` have no engine
  type and are refused; R stores them as double or complex, so they are told
  by their class before their storage is looked at (2026-12-29).
- **`character` to `RAY_SYM`.** Null is `NA_character_`. The engine cannot
  tell it from `""`, so `""` is an error by default. Merging the two
  silently would create false join matches. So `""` as a new column of a verb is an
  error too (2026-12-31, #50): it came back as `NA`. In a comparison it is a value as
  any other, for no column has it. `SYM` is the default because
  as-of joins, window joins and pivots do not accept `STR` keys, and a
  `STR` key does not join to a `SYM` one. `strings` names
  the columns to store as `STR` instead (D16).
- **`factor` to `RAY_SYM`.** It comes back as `character`, or as
  `factor` when asked.
- **`POSIXct` to `RAY_TIMESTAMP`.** Nanoseconds since 2000-01-01, as
  the header states. Seconds and nanoseconds are converted separately,
  because one double loses microseconds. `tzone` is kept on the R side.
- **`Date` to `RAY_DATE`.** `int32` days since 2000-01-01, so each value
  shifts by 10,957 days. A fractional `Date` is an error.
- **`difftime` to `RAY_TIMESPAN`.** Nanoseconds.
- **`hms` to `RAY_TIME`.** `int32` milliseconds since midnight. A value
  with a finer fraction is an error.

`ray_table(df, lossy = "null")` accepts `""` and `Inf` and turns them into
`NA`. The default, `lossy = "error"`, names the column and suggests it.

What the list leaves open, decided in Stage 3 (2026-12-29):

- **Every column is checked before the first is copied**, so a refused table
  leaves nothing in the engine, not even symbols, which would stay.
- **Times are read to the nearest nanosecond.** This is the one change that is
  not an error. A double is hardly ever a whole number of nanoseconds, so
  refusing would refuse nearly every `difftime`. Where a whole number of
  microseconds is the same double, that is stored: the double nearest to
  12:34:56.123456 is 1 ns off, and would not match that time from a file. A
  `POSIXct` more than about 100 days from 1970 comes back identical. A
  `difftime` in another unit than seconds can change in its last digit.
- **`hms` is read to the nanosecond, and must then be a whole number of
  milliseconds.** So `hms(0.1 + 0.2)` passes and `hms(0.0005)` does not. Nor
  does `as_hms()` of a `POSIXct`, which is some 1e-7 s off; round it first.
- **Out of range is an error**: a `POSIXct` or `difftime` past `int64`
  nanoseconds, a `Date` past `int32` days, an `hms` past `int32` milliseconds.
  A negative `hms` and one past a day pass. An infinite date or time is treated
  as an infinite double, `lossy` included.
- **`lossy = "null"` is not for `NA` in a logical column**, which has a way in
  without loss.
- **All else is a `zuray_value_error`**: lists, complex, raw, matrices,
  `POSIXlt`, a class that is not listed, a factor or `difftime` that is not
  valid, and text not valid in its encoding. A subclass of a listed class, such
  as data.table's `IDate`, is that class.
- **The object `ray_table()` returns keeps what the engine does not**: classes,
  storage, `tzone`, levels, units and row names. A level that is `NA` comes back
  as text `NA`. Attributes of the data frame, such as a tibble's groups, are
  dropped.
- **A time that R had as an integer is one again only if all values are whole and an
  integer can hold them** (2026-12-31, #45), and else a double. An aggregate, or a
  partition from another day, can have a fraction, which was cut off in silence.
- **Types that only the engine makes.** `U8` and `I16` are integers in R, `F32`
  is a double and `GUID` is text. A `TIMESTAMP` from a query is in UTC and a
  `TIMESPAN` in seconds. Text that is not UTF-8 is marked as bytes. Text with a
  NUL byte, a list column, and more rows than a data frame can have are a
  `zuray_value_error`.

Columns are copied going in. `ray_vec_from_raw()` allocates and copies,
and the epoch shift and NaN mapping need a pass over the data in any
case. Integer and double columns could later be zero-copy (Q2).

Copying out returns R vectors. A splayed table opened with `ray_open()`
stays in the engine until it is collected.

### 6.1 Exact times with zutempo

Base R's times are doubles and cannot hold a nanosecond of today.
[zutempo](https://github.com/pedrobtz/zutempo)'s are whole nanoseconds, like the
engine's, so they pass without rounding (D19, 2026-12-29).

| zutempo | Engine | Refused |
| --- | --- | --- |
| `instant` | `TIMESTAMP` | outside the engine's range, 1707 to 2292 |
| `plain_date` | `DATE` | |
| `plain_time` | `TIME` | a part of a millisecond |
| `duration` | `TIMESPAN` | years, months or weeks; more than 292 years |

- **A column that went in as zutempo's comes back as zutempo's.** Everything
  else comes back as base R's types and `hms`. `times = "zutempo"` in
  `as.data.frame()`, `as_tibble()`, `ray_eval()` and `ray_collect()` reads all
  of a result's times as zutempo's.
- **Base R's types stay the default**, unlike zuint's `int64` (D18). That one
  still is an `integer64`. An `instant` is not a `POSIXct`, and code that asks
  for one, such as plotting code, would not take it.
- **A `duration` keeps its length and not its fields.** The engine has one
  number, so `PT90M` comes back as `PT1H30M`, with hours the largest unit. A
  day is 24 hours, as in Temporal without a reference date. Weeks, months and
  years have no length without one, and are refused.
- **`zoned_date_time` and `plain_date_time` are refused**, because the engine
  stores no time zone: the first would lose it, and the second would come back
  as a moment. `plain_year_month` and `plain_month_day` have no engine type.
- **`zutempo` is in `Suggests`.** `times = "zutempo"` without it is an error.

Decided in Stage 3b (2026-12-29):

- **`times` is `NULL` by default**, not `"base"`: a column that went in as
  zutempo's comes back so, and `"base"` would promise otherwise. A value named
  `times` cannot be given to `ray_eval()`, as one named `src` cannot. Anything
  else than `NULL` and `"zutempo"`, and `"zutempo"` without the package, is a
  `zuray_argument_error`, raised before the text runs.
- **zuray reads and makes the storage of the classes itself**, in C, as
  zutempo's design has it in §4.1. zutempo offers no C interface yet. So a table
  with zutempo's columns comes back also where zutempo is not installed: the same
  values and classes, with a `zuray_zutempo_warning`. `test-zutempo.R` fails if
  the storage changes, and `times = "zutempo"` asks for 0.1.0, the first release.
- **`as_tibble()` refuses a `duration` where zutempo is not installed**, with a
  `zuray_value_error`: vctrs takes no classed list without methods, and a tibble
  made to hold one cannot be printed or subset (#23, 2026-12-29).
- **What is read is checked.** A second that is not whole, nanoseconds outside 0
  to 999,999,999, a duration with two signs or with fields that differ in length,
  or a value outside its class's own range is a `zuray_value_error`. `lossy`
  does not apply, since zutempo has no infinite time.
- **On the way out a value can be one that zutempo has not.** A `TIME` before
  midnight or past 24 hours is no `plain_time`, and a `DATE` outside the years
  -271,821 to 275,760 no `plain_date`. Each is a `zuray_value_error` with the
  column and the row. Every `TIMESTAMP` is an `instant` and every `TIMESPAN` a
  `duration`.
- **With `times = "zutempo"` the R side of a base R column is dropped**: its
  class, time zone, units and storage. Names of its elements stay.

## 7. The splayed and partitioned store

A splayed table is a directory with one file per column, and a
partitioned table is one splayed table per date. They are the reason
`zuray` exists (§1.2), so v0.1.0 covers writing them, opening them
without loading, and querying them with the verbs. The README states
the store's format, but upstream gives no stability promise for it.
D6 records the format version a file was written with and refuses one
from a newer version.

The files are the engine's, so that Rayforce reads what zuray writes and the
other way round. What zuray adds is in three places: a check of every file
before the engine maps it, and the opening of partitions (`src/zuray_store.c`), the
writing of partitions (`src/zuray_store_write.c`), and a record of what R knows of the
columns (`R/record.R`).

Decided in Stage 7 (2026-12-29). The interface:

- **`ray_write_splayed(rt, dir, partition_by = NULL, table = NULL,
  overwrite = FALSE)` and `ray_open(dir, table = NULL, check = TRUE)`.** One
  function writes both kinds, for they differ in one argument. `rt` is a table
  or a query. A store can have more than one partitioned table, so `table`
  names it: `"table"` by default when writing, and when opening the only one
  there is.
- **`partition_by` is the name of one column of dates**, in the years 0 to 9999,
  which `YYYY.MM.DD` can write. Rayforce also has partitions by month, year or
  number. They are refused, not guessed at.
- **The date column comes back where it was and under its name.** kdb+ and
  Rayforce put it first and call it `date`; then a table would not come back
  `identical()`. So the record says where it was. Rows come back in order of
  date, and within one date in theirs.
- **A table is replaced only with `overwrite = TRUE`**, as in the other `zu*`
  packages. For partitions that is per date: new dates are added, those that are
  there are an error or are replaced, and all others stay. A daily load is then
  one call that cannot lose a day by mistake.
- **Added rows need the columns of the table**: names, types and order. Its
  classes and time zones hold for all rows. A factor gets the new levels after
  its own. An ordered factor is refused if there are other levels, for where they
  belong is not known.
- **Dates are added by the column that the table is partitioned by** (2026-12-31, #59).
  Another one is an error, unless every date that is there is replaced. It was written,
  and then nothing could open the table.
- **An error is a `zuray_store_error`**, with the engine's `code` if it has one.
  It is about files, and the caller would try again or look at the disk, which is
  not so for a wrong argument or a failed query.
- **Column and table names are names of files**, so they have to be good ones on
  Linux, macOS and Windows alike: no `/ \ : * ? " < > |`, no device name, no dot
  first or last, and no two that differ only in case. A store can be copied to
  another system, and an error then would come too late. So a table's name is compared
  with those that the directories have, and not by asking the system whether it is there
  (2026-12-31, #60). A name that the session's encoding does not have is refused, for R
  would write another one (2026-12-31, #61).
- **A directory with anything else in it is refused**, and so is a splayed table
  where there are partitions and the other way round.
- **In the directory of a date only a directory is a table** (2026-12-31, #44). A file
  there, which a desktop can put anywhere, is ignored.

The record:

- **It is a text file of zuray's own**, `.zuray` beside the columns of a splayed
  table and `.zuray-<table>` at the root of a partitioned one. Rayforce ignores
  it. It has each column's name and engine type, and the storage and attributes
  that a table in memory carries (§6): classes, levels, units, time zone. Other
  attributes that are plain vectors are kept too. Row names, and names of
  elements, are not.
- **It is not R code or R's serialization.** Reading those from a file that
  somebody else made could run code. A column's template has to be one that
  `column_plan()` accepts for that engine type, or the record is damaged.
- **It has a version, 1, and a checksum** (D6). A newer version is refused before
  any other file is looked at. The engine's own format numbers its files too:
  the generation in a column's header has to be 0. 2 is the compressed form,
  which v3.6.0 reads and zuray does not, and a higher one is refused as unknown.
- **A record is read back before anything is written** (2026-12-31, #43). One that
  `ray_open()` would refuse is an error, and the table that is there stays. The review
  found two that were written and refused: of a logical that can be `NA`, which a query
  holds as `I32`, and of a factor whose levels have names. The first is a type of
  column now, and the names of levels, units, classes and time zones are dropped.
  Attributes that hold for the rows, such as `tsp`, are dropped like the names of
  elements, and by every query too.
- **A logical that is `I32` and an integer are two types of column** (2026-12-31, #43).
  Dates of one are not added to a table with the other, for the record would say the
  wrong thing of some rows.
- **A store without the record is one that Rayforce wrote.** Its columns come
  back as results of `ray_eval()` do: base R's types, UTC, and text as character.
  If Rayforce has written over one of zuray's, the record holds for the columns
  whose type is the same.

Damaged and hostile files:

- **Every file is checked before the engine maps it**: that it is a file, its
  kind, its type, and that it has all the values it claims, as many as the other
  columns. v3.6.0 trusts much of this: a short file was a bus error. The checks
  are in zuray and not in patches, so that an engine update cannot drop them.
- **`check = TRUE` also reads the values that point somewhere**: places in the
  symbol file, the place and length of each text, and logicals. And it looks for a null
  in each column whose header says that it has none (2026-12-31, #62): the engine
  believes the header, and one changed bit gave wrong answers in silence, for doubles
  too. No file that the engine writes is like that. For 10 million rows in five columns
  this takes 0.2 s, and took 0.03 s before that. `check = FALSE` is for files that one
  trusts. A changed number is noticed by neither: there is no checksum of values.
- **Files with lists, links to other tables or compression are refused.** zuray
  writes none. Lists nest, so that their check would be a second reader.
- **Indexes in files are not read** (patch 0012). v3.6.0 trusts them, and one
  that is wrong gives wrong rows without an error. zuray writes none. This also
  settles an as-of join on a table parted by symbol, which was slow through such
  an index (#31): on a stored table of a million rows with 100,000 symbols, in
  order of symbol, `ray_asof_join()` takes 0.08 s. The text of `ray_eval()` on a
  table sorted in memory can still meet it, and took 6.6 s.

Writing:

- **A table is whole or not there.** A splayed table is written to a directory of
  its own and then named the current one, by the engine. For partitions the
  engine has nothing alike, so zuray writes them all to `.zuray.tmp`, flushes them
  to the disk, and then moves them in. Until the last one is in, the record lists
  them as pending. A reader waits as long as the writer lives, and refuses the
  table if the writer is gone. Writing these dates again mends it.
- **This holds when the disk is full, a write fails, R is killed or the power is
  cut**, at any step (2026-12-30, `tests/c/test_store.c`). For that every new name is
  flushed in the directory that it is in. And the symbol file, which also belongs to the
  table that is there already, is complete and flushed before any other file is written:
  the engine wrote it without a flush, and a power cut then lost the old table. A symbol
  file that cannot grow is cut back to what it was, so that the session can go on
  (patch 0017).
- **What such an end leaves.** The error of a last flush that fails comes although the
  new table is there. When R is killed in the first write of a splayed table, its files
  stay, and writing there is refused until they are deleted. A disk that says a file is
  flushed when it is not can lose a table, and so can a network drive: neither is tested.
- **New files are opened before they take the place of the old ones** (2026-12-31, #43),
  with the checks of `ray_open(check = TRUE)`. So a table that cannot be opened never
  replaces one that can, whatever the reason.
- **Ctrl-C is heard until the moving begins**, and then waits for its end.
- **One process writes at a time**, by a lock of the file `.zuray.lock`, for tables of
  both kinds (2026-12-31, #58). The second gets an error after a second. It asks for so
  long because a reader also has the lock for an instant, to see whether a writer lives.
  For a splayed table there was the engine's `.write.lock` alone, which is waited for
  without end, and which does not keep a partitioned table out. Rayforce's own functions
  do not know our lock.
- **What is there is looked at under that lock** (2026-12-31, #58): the kind of table,
  its record, dates, columns and key. The query runs before, without it, for it can take
  long, and other processes can write meanwhile. What they leave decides whether this
  table fits.
- **The files of an open table are never changed.** A new table has new files, so
  a table that is open has its old rows until it is opened again. Its files can
  also be deleted, on GitHub's Windows runners too. An older Windows refuses that.
  So what §9 says of overwriting on Windows does not come up here.
- **A reader and a writer do not disturb each other.** A table is published by a rename
  of a small file, the engine's `.current` or our record. A reader takes such a file to
  its end, not for the size it had (2026-12-30: a longer record that came in between
  was cut, and a good table refused). Windows refuses the rename while a reader has the
  old file open, and the reader while the rename is made, so both try for a second. And
  it lets no one write to a file that is mapped in the mode the engine used, so the
  symbol file could not grow just then (patch 0015). And a table that was open
  already was refused, on Linux, in the moment in which another process added texts to
  its symbol file, which then has a new time but its old size (patch 0016). And our own
  check called that file cut short when it had read the size from before and the number
  of texts from after (2026-12-31, #66). It looks again while the size changes. A table
  that is replaced while it is opened is opened again, twenty times in all. More would
  not help: a reader that is always slower than a whole write never gets one.
- **The dates of a table are listed after its record is read, and before it is read
  again** (2026-12-31, #44, #57). They were listed first. So a write that ended just then
  was opened without its new dates.
- **The symbol file only grows**, for places in it are in the files of all
  partitions.

Symbols:

- **A stored table has its own symbols**: a place in a column is one in its
  symbol file, not in the session's table. The engine's joins translate between
  the two, but a window join did not and gave wrong rows (patch 0011).
- **An open table keeps its symbols when another store takes its place.** The engine
  tells the two symbol files apart by the inode. On Windows it had none, and a file of
  the same size gave the new table the old text, without an error (patch 0014).

Set aside: the engine's own function for opening partitions, which wants the table
in every one and the date first; checking by patches; `saveRDS()` for the record; and
a column of dates in each partition, which Rayforce does not have.

## 8. Testing and validation

- **Oracles.** `data.table` and base R, on the same data: grouped
  aggregates, joins (`data.table`'s rolling join for as-of), sorting and
  pivots. Floating-point aggregates are compared with a tolerance that
  each test states.
- **Round trips.** Every type in §6, with `NA` where it can be held, empty
  columns, zero-row tables, and dates before 2000 and before 1970.
- **Second readers.** The same CSV and Parquet files read by
  `zucsv`/`qio` and by Rayforce's readers should match. These tests run
  in CI only.
- **Upstream's suite.** v3.6.0 has 1,417 Rayfall test files under `test/`.
  CI runs them on the vendored engine and on an unpatched build of the same
  tag. A file that passes only on the unpatched build is a regression,
  unless it is on a list of known exceptions, each with its reason. They do
  not ship to CRAN.
- **Unpatched upstream.** A table written by one build is read by the
  other, in both directions.
- **Sanitisers.** ASan, UBSan and Valgrind runs in CI, as for the rest
  of the family.
- **A disk that fails.** `tests/c/test_store.c` puts its own `fopen()`, `rename()` and
  the like in front of the C library's, and fails each call of a write in turn.
- **Mutants.** Each operator in the package's own C is changed in turn, and
  the tests have to notice. The ones that they do not are in
  [assurance.md](assurance.md#mutants), with the reasons.

## 9. The spike, and the roadmap

The stages are in [roadmap.md](roadmap.md). The first step was a go/no-go
spike, run on 2026-12-28 with v3.6.0. Neither reason to stop in the
original plan applied: Windows builds with modest patches, and §4.4 did not grow
past patches that upstream could accept.

- **`R CMD check --as-cran`** had no errors, warnings or notes on Linux,
  macOS and Windows (Rtools45, gcc 14.3), with the incoming check off.
- **Ctrl-C** worked on Linux and macOS (§4.5).
- **Upstream's Rayfall tests.** On Linux 1,322 of 1,417 passed; an unpatched
  build passed 1,329, and the seven extra failures test the networking and
  REPL code that is left out. On Windows 1,132 passed, 272 were skipped and
  13 failed.
  Two of the 13 seemed to return deleted rows. The test was at fault: its `rm`
  and the engine resolved `/tmp` to different folders. With one path,
  `symfile_root_deleted` passed. `parted_remount` got further and then failed
  with an `io` error, because on Windows a column file cannot be overwritten
  in place while a table that maps it is open.
- **Not covered:** sanitisers, running out of memory, forked processes, and
  Ctrl-C on Windows.

## 10. Decisions

- **D1.** Admit `zuray` as a new package, on the case in §1.2: a
  kdb-style store and as-of and window joins, not speed. Set aside: no
  package, because `data.table` and `duckdb` cover most uses; making
  Rayforce zugodb's engine, which needs a SQL front end.
- **D2.** Data frames go in and out by copy. `zuray` defines no R table
  class of its own. `ray_table()` returns an engine handle, of class
  `zuray_table` for its methods (2026-12-29).
- **D3 (maintainer, 2026-12-29).** Vendor tagged releases, not `dev`.
  Start with v3.6.0 and the spike's patches. An update is a pull request
  that runs upstream's suite and the oracles.
- **D4.** Do not compile `src/app/`, IPC, sockets, the poll loop, RDMA,
  multicast or shared memory. The spike showed that one file of stubs is
  enough.
- **D5.** Patches for §4.4, and the portability fixes in §4.2, are offered
  upstream. They are carried locally until upstream accepts them. The hook
  for a fatal error sets a flag; it does not jump (§4.4).
- **D6.** Files on disk record the vendored format version. A newer
  version is refused, not guessed at. Since Stage 7 (2026-12-29) a record
  beside the columns has the version, and the version of the engine (§7).
- **D7.** Verb expressions are R expressions, translated over a fixed
  set of functions. An unsupported function is an error.
- **D8 (maintainer, 2026-11-29).** The package is named `zuray` for
  now. It is shorter than `zurayforce`, which says which engine it
  is.
- **D9 (maintainer, 2026-12-29).** Verbs run through the public
  `ray_select()`, not the C graph (§5.1).
- **D10 (maintainer, 2026-12-29).** Verbs match R on `NA` and integer
  overflow, even where that costs speed (§5.2).
- **D11 (maintainer, 2026-12-29).** `NA` in a logical column and infinite
  doubles are errors by default (§6).
- **D12 (maintainer, 2026-12-29).** `""` in a character column is an error
  by default, with an option that turns it into `NA` (§6). Set aside:
  converting silently, which can create false join matches. `read.csv()`
  often yields `""`, so if the error proves too noisy, only this default
  changes.
- **D13 (maintainer, 2026-12-29).** The result of an interrupted query is
  always discarded (§4.5).
- **D14 (maintainer, 2026-12-29).** The engine refuses to run in a forked
  child (§4.3).
- **D15 (maintainer, 2026-12-29).** `ray_eval()` disables `.sys.exec`, which
  runs shell commands. R already has `system2()`, and a Rayfall string
  should not be a second way in.
- **D16 (maintainer, 2026-12-29).** `ray_table(df, strings = "notes")`
  stores the named columns as `STR`. The symbol table never frees memory: 2
  million distinct strings held 192 MB after release. `STR` columns cannot
  be keys of as-of or window joins, or pivot columns.
- **D17 (maintainer, 2026-12-29).** Vendor into `src/vendor/rayforce/` with
  `src/vendor/PROVENANCE`, as the shared native-code rules ask. The shared
  vendor and mutation workflows look there by default.
- **D18 (maintainer, 2026-12-29).** 64-bit results are zuint's `int64`, not
  `bit64`'s `integer64` (§6). Its arithmetic is exact once the result is in R,
  and it still inherits `integer64` for packages that know only that. `zuint`
  is in `Suggests`, so nothing depends on it, and the class does not either. It
  is not on CRAN yet, and nor is zutempo: `Additional_repositories` names
  <https://pedrobtz.r-universe.dev>, where users and CI get both. Since Stage 10
  (2026-12-30) there is no `Remotes`. `pak`, which CI uses, does not read
  `Additional_repositories`, so `.Rprofile` adds that repository.
- **D19 (maintainer, 2026-12-29).** zutempo's `instant`, `plain_date`,
  `plain_time` and `duration` go in and out exactly, and `times = "zutempo"`
  reads any result as them (§6.1). Base R's types stay the default, and are
  rounded to the nearest nanosecond (§6), which the maintainer accepted with
  this.

## 11. Acceptance criteria for v0.1.0

- `R CMD check --as-cran` passes on every platform in `r-actions`,
  including Windows, with no NOTE about entry points.
- Every type in §6 and §6.1 round-trips, and the result is identical to the input
  except where §6 says otherwise. Each value that §6 refuses is an error
  that names the column.
- The verbs match the `data.table` oracle on the test corpus.
- A splayed table written in one session opens and queries in another.
- Ctrl-C stops a long query within a second and leaves the session
  usable. A sort of tens of millions of rows may take longer. Since
  2026-12-29 (#30) this holds for as-of and window joins in no order too.
- An interrupted query never returns a table.

## 12. Open questions

- **Q1.** Settled in §6 from v3.6.0's source and by running it.
- **Q2.** Zero-copy for integer and double columns, through an external
  buffer or `zuarrow`? After v0.1.0. (`SYM` or `STR` is settled in §6
  and D16.)
- **Q3.** Expose Rayforce's CSV and Parquet readers in v0.1.0, or keep
  them for tests only?
- **Q4.** Expose graph traversal and HNSW in v0.1.0 or a later version?
- **Q5.** Should a `dplyr` backend be written, and where: in `zuray` or
  in a companion package?
- **Q6.** Should a SQL front end over `zusql` be its own RFC? It could
  one day back zugodb.
- **Q7.** Name: settled as D8.
- **Q8.** Will upstream take the patches in D5? They are carried locally
  either way.

## 13. Sources and verification

- RayforceDB/rayforce, `dev` at `535df0d` (2026-11-28), and tag
  `v3.0.2` at `d5a44cd` (2026-11-06), through `git clone --depth 200`
  and `gh api`, on 2026-11-29.
- Sizes: `wc -l` and `tar czf | wc -c` over `src/` and `include/` at
  `535df0d`.
- CRAN: `tools::CRAN_package_db()` and `crandb.r-pkg.org`, on
  2026-11-29.
- zugodb `.agents/design.md`: §1.3, D9 and D11.
- The spike: v3.6.0 at `518d7d1`, built and run on 2026-12-28 on macOS
  arm64 and on GitHub's Linux, macOS and Windows runners, from the
  throwaway branches `spike-windows` and `spike-package`. The
  [package run](https://github.com/pedrobtz/zuray/actions/runs/52400802302)
  has the check results and the upstream test counts. The engine behaviour
  in §5 and §6 was probed on v3.6.0 on macOS only.
