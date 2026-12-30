# Benchmark against data.table and DuckDB

Run on 2026-12-30 on an Apple M1 (8 cores, 16 GB), with R 4.6.2, data.table
1.18.4 and DuckDB 2.0.0. Each engine, size and number of threads has an R
process of its own. `compare.R` and `compare-disk.R` first check that the
results are the same.

```sh
Rscript memory.R zuray 1e6 8 1 out check   # and data.table, duckdb
Rscript compare.R out
Rscript memory.R zuray 1e7 8 3 out         # writes out/mem-*.csv
Rscript disk-write.R store
Rscript disk.R store zuray day_asof        # prints the seconds
Rscript summary.R out
```

## In memory

Median seconds for 10 million rows and 8 threads, with the data loaded already
and the result as a data frame in R. "Engine" is zuray without copying the
result to R.

| Operation | data.table | DuckDB | zuray | Engine |
| --- | --- | --- | --- | --- |
| copy the data in | 0.27 | 2.21 | 1.84 | |
| filter, 25 % of rows | 0.10 | 0.17 | 0.37 | 0.17 |
| filter, 1 % of rows | 0.02 | 0.05 | 0.04 | 0.03 |
| compute a column | 0.02 | 0.09 | 0.09 | 0.02 |
| sort by two columns | 0.68 | 1.01 | 4.66 | 3.81 |
| 5 aggregates, 100 groups | 0.16 | 0.02 | 0.05 | 0.05 |
| 2 aggregates, 1M groups | 0.18 | 0.22 | 0.13 | 0.13 |
| 2 aggregates, 1,000 texts | 0.06 | 0.03 | 0.03 | 0.03 |
| weighted mean, 1,000 texts | 0.14 | 0.03 | 0.04 | 0.04 |
| join, integer key | 0.67 | 0.67 | 2.00 | 1.12 |
| join, text key | 0.32 | 0.72 | 1.77 | 0.91 |
| pivot | 0.08 | 0.06 | 0.10 | 0.10 |
| as-of join | 1.91 | 3.69 | 1.64 | 1.15 |
| window join, 1M rows | 1.30 | 1.40 | 0.78 | 0.73 |

## From disk

Median seconds to open and query 20 million quotes and 2 million trades over 20
dates, in a new session, with the files in the system's cache. `fst` is
data.table with one `fst` file for each date.

| Query | fst | DuckDB file | Parquet, DuckDB | zuray | zuray, `check = FALSE` |
| --- | --- | --- | --- | --- | --- |
| group one day | 0.05 | 0.06 | 0.06 | 0.13 | 0.08 |
| group all days | 1.02 | 0.08 | 0.10 | 0.18 | 0.13 |
| one symbol, all days | 0.97 | 0.17 | 0.36 | 0.15 | 0.10 |
| as-of join of one day | 0.09 | 0.23 | 0.25 | 0.16 | 0.11 |

DuckDB has `asof_loop_join_threshold = 0`. Without it the as-of join from Parquet
took 29 seconds.
