
<!-- README.md is generated from README.Rmd. Please edit that file -->

# zuray

<!-- badges: start -->

[![R-CMD-check](https://github.com/pedrobtz/zuray/actions/workflows/R-CMD-check.yaml/badge.svg)](https://github.com/pedrobtz/zuray/actions/workflows/R-CMD-check.yaml)
[![coverage](https://raw.githubusercontent.com/pedrobtz/zuray/gh-pages/badges/coverage.svg)](https://github.com/pedrobtz/zuray/actions/workflows/coverage.yaml)
<!-- badges: end -->

zuray is an R package that runs [Rayforce](https://rayforcedb.com/), a
columnar database written in C, inside your R session.

- It keeps tables on disk as kdb+ does, with a file for each column and
  a directory for each date. A query on such a table reads only the
  parts that it needs.
- It joins by time: each trade with the latest quote up to then, or with
  a summary of all quotes in a window around it.
- You write queries as R expressions, and `NA` means in them what it
  means in R.
- The engine is included, and no other package is required.

## Installation

zuray is not on CRAN. Once it is on
[r-universe](https://pedrobtz.r-universe.dev), this installs it:

``` r
install.packages(
  "zuray",
  repos = c("https://pedrobtz.r-universe.dev", "https://cloud.r-project.org")
)
```

The version on GitHub compiles the engine, which takes a few minutes:

``` r
# install.packages("pak")
pak::pak("pedrobtz/zuray")
```

Two packages are optional, and are on the same r-universe:
[zuint](https://pedrobtz.github.io/zuint/), which R needs to show 64-bit
integers, and [zutempo](https://pedrobtz.github.io/zutempo/), for times
that are exact to the nanosecond.

## Usage

`ray_asof_join()` gives each trade the quote that was in force at its
time.

``` r
library(zuray)

start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
trades <- data.frame(
  symbol = c("AAA", "BBB", "AAA"),
  time = start + c(1, 2, 5),
  price = c(10.1, 20.3, 10.2)
)
quotes <- data.frame(
  symbol = c("AAA", "BBB", "AAA", "AAA"),
  time = start + c(0, 1, 4, 6),
  bid = c(10.0, 20.2, 10.1, 10.3)
)

ray_asof_join(
  ray_table(trades), ray_table(quotes),
  on = "symbol", by_time = "time"
) |>
  ray_collect()
#>   symbol                time price  bid
#> 1    AAA 2026-01-05 09:30:01  10.1 10.0
#> 2    BBB 2026-01-05 09:30:02  20.3 20.2
#> 3    AAA 2026-01-05 09:30:05  10.2 10.1
```

A table on disk goes into the same join: `ray_open()` opens one without
loading it. zuray also filters, sorts, groups, joins by equal keys and
makes wide tables, and [Get
started](https://pedrobtz.github.io/zuray/articles/zuray.html) shows
each of these.

## Learn more

- [Get started](https://pedrobtz.github.io/zuray/articles/zuray.html)
  takes a few trades through queries, joins and a table on disk.
- [Benchmark](https://pedrobtz.github.io/zuray/articles/benchmark.html)
  compares zuray with data.table, DuckDB and zutable, and says where
  each is faster.
- [Write a table to
  disk](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.html)
  explains how tables are stored, and what happens when a write fails.
- The [reference](https://pedrobtz.github.io/zuray/reference/index.html)
  lists every function.

For sorting, and for joins by equal keys on data that is already in R,
[data.table](https://CRAN.R-project.org/package=data.table) is faster.
