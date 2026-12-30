# Benchmark against data.table and DuckDB

zuray does well at joins by time, at groups, and at queries on tables
that are stored on disk. For filters, sorting and joins by equal keys on
data that is already in R, data.table is faster.

The times below are medians in seconds, and lower is better. They are
from one computer, an Apple M1 with 8 cores and 16 GB, on 30 December
2026, with random data. Other data and computers will give other
numbers.

## In memory

Each table has 10 million rows, unless the row says otherwise. The data
is loaded before the clock starts, and it stops when the result is a
data frame in R. The last column is zuray without that final copy.

| Operation | data.table | DuckDB | zuray | zuray, without the copy |
|----|---:|---:|---:|---:|
| As-of join | 1.91 | 3.69 | **1.64** | 1.15 |
| Window join, 1 million rows | 1.30 | 1.40 | **0.78** | 0.73 |
| Group: 2 aggregates, 1 million groups | 0.18 | 0.22 | **0.13** | 0.13 |
| Group: 2 aggregates, 1,000 texts | 0.06 | **0.03** | **0.03** | 0.03 |
| Group: weighted mean, 1,000 texts | 0.14 | **0.03** | 0.04 | 0.04 |
| Group: 5 aggregates, 100 groups | 0.16 | **0.02** | 0.05 | 0.05 |
| Pivot | 0.08 | **0.06** | 0.10 | 0.10 |
| Filter that keeps 1 % | **0.02** | 0.05 | 0.04 | 0.03 |
| Filter that keeps 25 % | **0.10** | 0.17 | 0.37 | 0.17 |
| Compute a column | **0.02** | 0.09 | 0.09 | 0.02 |
| Join by a text | **0.32** | 0.72 | 1.77 | 0.91 |
| Join by an integer | **0.67** | **0.67** | 2.00 | 1.12 |
| Sort by two columns | **0.68** | 1.01 | 4.66 | 3.81 |

Two things explain most of the slow rows. A large result has to be
copied into R, which can take as long as the query. And the engine is
slow at sorting by more than one column.

DuckDB has to copy its results as well, and for it that is often most of
the time. When the result stays in DuckDB, its as-of join takes 0.88
seconds, less than the 1.15 of zuray, and its sort 0.34.

The data also has to go in once. That took 0.27 seconds for data.table,
2.21 for DuckDB and 1.84 for zuray, for all five tables of the test.

## From disk

Here nothing is loaded before. Each query runs in a new R session, and
the time is for opening the table and running the query. There are 20
million quotes and 2 million trades over 20 dates. The files had been
read before, so the system had them in memory. A first read from the
disk takes longer.

| Query | data.table with fst | DuckDB | DuckDB with Parquet | zuray |
|----|---:|---:|---:|---:|
| One symbol, all dates | 0.97 | 0.17 | 0.36 | **0.15** |
| As-of join, one date | **0.09** | 0.23 | 0.25 | 0.16 |
| Group by symbol, all dates | 1.02 | **0.08** | 0.10 | 0.18 |
| Group by symbol, one date | **0.05** | 0.06 | 0.06 | 0.13 |

zuray checks the files when it opens them, which is part of its time.
For files that you trust, `ray_open(check = FALSE)` took it to between
0.08 and 0.13 seconds in all four.

## What was compared

The three packages do the same work, and their results were compared
before anything was timed. This is the as-of join in each:

``` r

# zuray
ray_asof_join(trades, quotes, on = "sym", by_time = "time") |>
  ray_collect()

# data.table
quotes[trades, on = .(sym, time), roll = Inf]

# DuckDB
dbGetQuery(con, "
  select t.*, q.bid
  from trades t asof left join quotes q
  on t.sym = q.sym and t.time >= q.time
")
```

- All used 8 threads. With one thread the order of the three is mostly
  the same, but for a million groups zuray is then the slowest: 1.00
  seconds, against 0.46 for data.table and 0.34 for DuckDB.
- The times are medians of three runs in memory and five from disk,
  after one that was not counted. Loading the data was timed once.
- The versions were data.table 1.18.4, DuckDB 2.0.0, fst 0.9.8 and a
  development version of zuray, on R 4.6.2.
- Text was plain text, and 1 % of the values in two columns were `NA`.
- The rows of `trades` and `quotes` were in the order of time.
- data.table had one fst file for each date and read only the columns it
  needed.
- DuckDB had `asof_loop_join_threshold = 0`. Without it, the as-of join
  from Parquet took 29 seconds.

The [scripts](https://github.com/pedrobtz/zuray/tree/main/tools/bench)
are in the repository.
