# Benchmark against data.table, DuckDB and zutable

The results are in the article
[Benchmark](https://pedrobtz.github.io/zuray/articles/benchmark.html), from
`vignettes/articles/benchmark.Rmd`. Change its tables after a new run.

Each engine, size and number of threads has an R process of its own.
`compare.R` and `compare-disk.R` check that the results are the same. zutable has one
thread, and nothing on disk.

Install zuray with `R CMD INSTALL` from a clean checkout. devtools compiles without
optimisation, and `R CMD INSTALL` in a directory where it has done so takes its object
files: zuray is then two to three times as slow. On a laptop, turn low power mode off.

```sh
mkdir out store
Rscript memory.R zuray 1e6 8 1 out check   # also data.table, duckdb; zutable 1e6 1
Rscript compare.R out
Rscript memory.R zuray 1e7 8 3 out         # writes out/mem-*.csv
Rscript disk-write.R store
Rscript disk.R store zuray day_asof        # prints the seconds
Rscript summary.R out                      # needs the lines of disk.R in out/disk.csv
```
