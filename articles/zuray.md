# Get started with zuray

zuray runs the Rayforce columnar engine inside R. It is for time-stamped
tables: matching each trade to the latest quote, and querying tables on
disk without loading them. This page shows the planned interface on a
few trades; the functions are not built yet.

``` r

library(zuray)

start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")

trades <- data.frame(
  Symbol = c("AAA", "BBB", "AAA", "BBB"),
  Time = start + c(1, 2, 5, 8),
  Price = c(10.1, 20.3, 10.2, 20.1),
  Qty = c(100L, 50L, 200L, 75L)
)
quotes <- data.frame(
  Symbol = c("AAA", "BBB", "AAA", "BBB"),
  Time = start + c(0, 1, 4, 6),
  Bid = c(10.0, 20.2, 10.1, 20.0)
)
```

## Put a table in the engine

`ray_table()` copies a data frame into the engine once. Queries then run
there, and `ray_collect()` brings the result back as R vectors.

``` r

rt <- ray_table(trades)

ray_group(rt, by = "Symbol", qty = sum(Qty), price = mean(Price)) |>
  ray_collect()
```

## Verbs are lazy R expressions

A verb only adds a step to a query, so the engine can optimise the whole
query before it runs. `ray_explain()` shows the query in Rayfall, the
engine’s own language.

``` r

large <- ray_filter(rt, Qty >= 75L) |>
  ray_group(by = "Symbol", qty = sum(Qty))

ray_explain(large)
ray_collect(large)
```

Only a fixed set of functions is translated. Any other is an error that
names the function, so a query never falls back to R unnoticed.

``` r

ray_filter(rt, startsWith(Symbol, "A")) |>
  ray_collect()
```

## Join on the latest earlier time

An as-of join gives each trade the most recent quote for its symbol. It
is a verb of its own because trade and quote times rarely match exactly.

``` r

ray_asof_join(rt, ray_table(quotes), on = "Symbol", by_time = "Time") |>
  ray_collect()
```

## Query a table on disk

A splayed table is a directory with one file per column. `ray_open()`
maps those files instead of loading them, and the same verbs work on the
result.

``` r

dir <- file.path(tempdir(), "trades")
ray_write_splayed(rt, dir)

ray_open(dir) |>
  ray_group(by = "Symbol", qty = sum(Qty)) |>
  ray_collect()
```

## Where next

The [reference
index](https://pedrobtz.github.io/zuray/reference/index.html) will list
every function as it is added.
