# Benchmark against data.table, DuckDB and zutable

zuray does well at joins by time, at groups, and at queries on tables
that are stored on disk. For sorting, and for joins by equal keys on
data that is already in R, data.table is faster.

The times below are medians in milliseconds, and lower is better. They
are from one computer, an Apple M1 with 8 cores and 16 GB, on 30
December 2026, with random data. Other data and computers will give
other numbers.

> An earlier version of this page had times for zuray that were two to
> three times too long. They were from a build without the compiler’s
> optimisation.

## In memory

Each table has 10 million rows, unless the row says otherwise. The data
is loaded before the clock starts, and it stops when the result is a
data frame in R. The last column is zuray without that final copy.

data.table, DuckDB and zuray used 8 threads.
[zutable](https://pedrobtz.github.io/zutable/) always uses one, so
compare it with the others in the second table.

| Operation | data.table | DuckDB | zuray | zutable, 1 thread | zuray, without the copy |
|----|---:|---:|---:|---:|---:|
| As-of join | 1922 | 3848 | **514** | – | 376 |
| Window join, 1 million rows | 1317 | 1483 | **303** | – | 295 |
| Group: 2 aggregates, 1 million groups | 184 | 233 | **39** | 848 | 36 |
| Group: 2 aggregates, 1,000 texts | 59 | 36 | **10** | 253 | 8 |
| Group: weighted mean, 1,000 texts | 137 | 37 | **14** | 363 | 13 |
| Group: 5 aggregates, 100 groups | 162 | 21 | **15** | 390 | 12 |
| Pivot | 83 | 67 | **39** | 2046 | 29 |
| Filter that keeps 1 % | 21 | 47 | **12** | 432 | 10 |
| Filter that keeps 25 % | **100** | 180 | 125 | 645 | 68 |
| Compute a column | **17** | 92 | 26 | 212 | 6 |
| Join by a text | **322** | 736 | 516 | 461 | 241 |
| Join by an integer | 692 | 696 | 938 | **625** | 649 |
| Sort by two columns | **696** | 1018 | 2319 | 2330 | 2055 |

With one thread each:

| Operation                             | data.table |  DuckDB |   zuray | zutable |
|---------------------------------------|-----------:|--------:|--------:|--------:|
| As-of join                            |       2646 |    3989 | **644** |       – |
| Group: 2 aggregates, 1 million groups |        459 | **341** |     374 |     848 |
| Group: 2 aggregates, 1,000 texts      |        191 |     152 |  **26** |     253 |
| Group: weighted mean, 1,000 texts     |        265 |     161 |  **33** |     363 |
| Group: 5 aggregates, 100 groups       |        252 |      85 |  **47** |     390 |
| Pivot                                 |        198 |     316 | **121** |    2046 |
| Filter that keeps 1 %                 |     **21** |      47 |      30 |     432 |
| Filter that keeps 25 %                |     **99** |     173 |     156 |     645 |
| Compute a column                      |     **17** |      89 |      31 |     212 |
| Join by a text                        |    **397** |     721 |     929 |     461 |
| Join by an integer                    |        948 |     677 |    1378 | **625** |
| Sort by two columns                   |   **1370** |    1425 |    2752 |    2330 |

zutable has no joins by time. It has no pivot and no
[`sd()`](https://rdrr.io/r/stats/sd.html) either: the pivot is five sums
with a condition, and the standard deviation is computed from sums.

Two things explain the slow rows of zuray. A large result has to be
copied into R, which can take as long as the query. And the engine is
slow at sorting by more than one column.

DuckDB has to copy its results as well, and for it that is often most of
the time. When the result stays in DuckDB, a join by equal keys takes
180 milliseconds, less than in any other package here, and the sort 351.

The data also has to go in once. For all five tables of the test that
took 266 milliseconds for data.table, 2235 for DuckDB, 647 for zuray and
717 for zutable.

## From disk

Here nothing is loaded before. Each query runs in a new R session, and
the time is for opening the table and running the query. There are 20
million quotes and 2 million trades over 20 dates. The files had been
read before, so the system had them in memory. A first read from the
disk takes longer. zutable does not store tables.

| Query | data.table with fst | DuckDB | DuckDB with Parquet | zuray |
|----|---:|---:|---:|---:|
| One symbol, all dates | 972 | 175 | 364 | **59** |
| As-of join, one date | 87 | 233 | 249 | **66** |
| Group by symbol, all dates | 1058 | **84** | 100 | 85 |
| Group by symbol, one date | 52 | 56 | 57 | **50** |

zuray checks the files when it opens them. That is part of its time, and
took no more than 4 milliseconds.

## What was compared

The packages do the same work, and their results were compared before
anything was timed. This is the as-of join in the three that have one:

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

- The times are medians of three runs in memory and five from disk,
  after one that was not counted. Loading the data was timed once.
- The versions were data.table 1.18.4, DuckDB 2.0.0, fst 0.9.8, zutable
  0.1.0 and zuray 0.1.0, on R 4.6.2.
- Text was plain text, and 1 % of the values in two columns were `NA`.
- The rows of `trades` and `quotes` were in the order of time.
- data.table had one fst file for each date and read only the columns it
  needed.
- DuckDB had `asof_loop_join_threshold = 0`. Without it, the as-of join
  from Parquet took 29 seconds.

The [scripts](https://github.com/pedrobtz/zuray/tree/main/tools/bench)
are in the repository.
