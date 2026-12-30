# Benchmark against data.table and DuckDB

The results are in the article
[Benchmark](https://pedrobtz.github.io/zuray/articles/benchmark.html), from
`vignettes/articles/benchmark.Rmd`. Change its tables after a new run.

Each engine, size and number of threads has an R process of its own.
`compare.R` and `compare-disk.R` check that the results are the same.

```sh
mkdir out store
Rscript memory.R zuray 1e6 8 1 out check   # also for data.table and duckdb
Rscript compare.R out
Rscript memory.R zuray 1e7 8 3 out         # writes out/mem-*.csv
Rscript disk-write.R store
Rscript disk.R store zuray day_asof        # prints the seconds
Rscript summary.R out                      # needs the lines of disk.R in out/disk.csv
```
