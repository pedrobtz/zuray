# Get started with zuray

zuray runs the Rayforce columnar engine inside R. It is for time-stamped
tables: matching each trade to the latest quote, and querying tables on
disk without loading them. This page shows the interface on a few
trades.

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

[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
copies a data frame into the engine once.
[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) brings it
back as it was.

``` r

rt <- ray_table(trades)
rt
#> <zuray table>
#> ┌────────┬───────────────────────────────┬───────┬─────┐
#> │ Symbol │             Time              │ Price │ Qty │
#> │  SYM   │           TIMESTAMP           │  F64  │ I32 │
#> ├────────┼───────────────────────────────┼───────┼─────┤
#> │ AAA    │ 2026.01.05D09:30:01.000000000 │ 10.1  │ 100 │
#> │ BBB    │ 2026.01.05D09:30:02.000000000 │ 20.3  │ 50  │
#> │ AAA    │ 2026.01.05D09:30:05.000000000 │ 10.2  │ 200 │
#> │ BBB    │ 2026.01.05D09:30:08.000000000 │ 20.1  │ 75  │
#> ├────────┴───────────────────────────────┴───────┴─────┤
#> │ 4 rows (4 shown) 4 columns (4 shown)                 │
#> └──────────────────────────────────────────────────────┘

identical(as.data.frame(rt), trades)
#> [1] TRUE
```

A value that the engine cannot hold is an error that names the column.

``` r

ray_table(data.frame(Filled = c(TRUE, NA)))
#> Error in `ray_table()`:
#> ! column `Filled` is logical and has a missing value in row 2, and the engine's logical type has none; `as.integer()` keeps them
```

[`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
runs source in Rayfall, the engine’s own language. The names given after
it are values from R.

``` r

ray_eval("(select {High: (max Price) from: t by: Symbol})", t = rt)
#>   Symbol High
#> 1    AAA 10.2
#> 2    BBB 20.3
```

The verbs write that source for you.
[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
runs it and returns a data frame.

``` r

ray_filter(rt, Qty >= 75) |>
  ray_select(Symbol, Time, Value = Price * Qty) |>
  ray_arrange(Symbol, desc(Value)) |>
  ray_collect()
#>   Symbol                Time  Value
#> 1    AAA 2026-01-05 09:30:05 2040.0
#> 2    AAA 2026-01-05 09:30:01 1010.0
#> 3    BBB 2026-01-05 09:30:08 1507.5
```

[`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
gives one row for each group, in no particular order, so sort them if it
matters.
[`ray_pivot()`](https://pedrobtz.github.io/zuray/reference/ray_pivot.md)
puts the groups side by side.

``` r

ray_group(rt, .by = "Symbol", value = sum(Price * Qty), price = mean(Price)) |>
  ray_arrange(Symbol) |>
  ray_collect()
#>   Symbol  value price
#> 1    AAA 3050.0 10.15
#> 2    BBB 2522.5 20.20
```

The sum of a column of integers, such as `sum(Qty)`, has 64 bits,
because it can be too large for an integer of R. R shows such numbers
only with the [zuint](https://pedrobtz.github.io/zuint/) package, and
zuray warns when it is not there. zuint is not on CRAN; the
[README](https://pedrobtz.github.io/zuray/#installation) says where it
is.

[`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md)
adds the columns of another table. A left join keeps the trades that
have no match.

``` r

names <- ray_table(data.frame(Symbol = "AAA", Name = "Triple A"))

ray_join(rt, names, on = "Symbol", how = "left") |>
  ray_arrange(Time) |>
  ray_collect()
#>   Symbol                Time Price Qty     Name
#> 1    AAA 2026-01-05 09:30:01  10.1 100 Triple A
#> 2    BBB 2026-01-05 09:30:02  20.3  50     <NA>
#> 3    AAA 2026-01-05 09:30:05  10.2 200 Triple A
#> 4    BBB 2026-01-05 09:30:08  20.1  75     <NA>
```

## Verbs are lazy R expressions

A verb only adds a step to a query, so the engine can optimise the whole
query before it runs. A name that is no column is a variable of yours.
[`ray_explain()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
shows the query in Rayfall.

``` r

opening <- start + 5

early <- ray_filter(rt, Time < opening & Symbol %in% c("AAA", "CCC"))
ray_explain(early)
#> ; t: c1 Symbol, c2 Time, c3 Price, c4 Qty
#> ; result: c1 Symbol, c2 Time, c3 Price, c4 Qty
#> ; v1 = structure(1767605405, tzone = "UTC", class = c("POSIXct", "POSIXt"))
#> ; v2 = I(c("AAA", "CCC"))
#> (select {from: (xcol t [c1 c2 c3 c4])
#>          where: (and (and (not (nil? c2)) (< c2 v1)) (in c1 v2))})
ray_collect(early)
#>   Symbol                Time Price Qty
#> 1    AAA 2026-01-05 09:30:01  10.1 100
```

The answers are those that R gives. `NA` is never less than 5, and an
integer too large for R is `NA`. To the engine, `NA` is less than
everything, so the query says what to do with it.

``` r

small <- ray_table(data.frame(x = c(1L, NA, 2147483647L)))

ray_filter(small, x < 5L) |> ray_collect()
#>   x
#> 1 1
ray_select(small, x, next_x = x + 1L) |> ray_collect()
#>            x next_x
#> 1          1      2
#> 2         NA     NA
#> 3 2147483647     NA
```

Only a fixed set of functions is translated. Any other is an error that
names the function, so a query never falls back to R unnoticed.

``` r

ray_filter(rt, startsWith(Symbol, "A")) |>
  ray_collect()
#> Error in `ray_filter()`:
#> ! `startsWith()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
```

## Join on the latest earlier time

An as-of join gives each trade the most recent quote for its symbol. It
is a verb of its own because trade and quote times rarely match exactly.

``` r

ray_asof_join(rt, ray_table(quotes), on = "Symbol", by_time = "Time") |>
  ray_collect()
#>   Symbol                Time Price Qty  Bid
#> 1    AAA 2026-01-05 09:30:01  10.1 100 10.0
#> 2    BBB 2026-01-05 09:30:02  20.3  50 20.2
#> 3    AAA 2026-01-05 09:30:05  10.2 200 10.1
#> 4    BBB 2026-01-05 09:30:08  20.1  75 20.0
```

A window join aggregates all quotes near each trade. The window has two
ends, relative to the time of the trade, and both are included.

``` r

before <- as.difftime(c(-5, 0), units = "secs")

ray_window_join(
  rt, ray_table(quotes), "Symbol", "Time", before,
  quotes = n(), best = max(Bid)
) |>
  ray_collect()
#>   Symbol                Time Price Qty quotes best
#> 1    AAA 2026-01-05 09:30:01  10.1 100      1 10.0
#> 2    BBB 2026-01-05 09:30:02  20.3  50      1 20.2
#> 3    AAA 2026-01-05 09:30:05  10.2 200      2 10.1
#> 4    BBB 2026-01-05 09:30:08  20.1  75      1 20.0
```

## Query a table on disk

A splayed table is a directory with one file per column.
[`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
maps those files instead of loading them, and the same verbs work on the
result.

``` r

dir <- file.path(tempdir(), "trades")
ray_write_splayed(rt, dir)
list.files(dir)
#> [1] "Price"  "Qty"    "Symbol" "Time"

ray_open(dir) |>
  ray_group(.by = "Symbol", trades = n(), high = max(Price)) |>
  ray_arrange(Symbol) |>
  ray_collect()
#>   Symbol trades high
#> 1    AAA      2 10.2
#> 2    BBB      2 20.3
```

With `partition_by`, the rows of each date have a directory of their
own. A query for one date reads only the values of that date.

``` r

days <- as.Date("2026-01-05") + 0:1
store <- file.path(tempdir(), "store")

for (day in as.list(days)) {
  one_day <- transform(trades, Date = day, Time = Time + (day - days[1]))
  ray_write_splayed(ray_table(one_day), store, partition_by = "Date")
}
list.files(store)
#> [1] "2026.01.05" "2026.01.06"

monday <- days[1]
ray_open(store) |>
  ray_filter(Date == monday & Qty >= 100L) |>
  ray_collect()
#>   Symbol                Time Price Qty       Date
#> 1    AAA 2026-01-05 09:30:01  10.1 100 2026-01-05
#> 2    AAA 2026-01-05 09:30:05  10.2 200 2026-01-05
```

Dates are added to the table that is there. To write a date again, say
so with `overwrite = TRUE`. A table comes back as it was written, with
its classes, time zones and levels.

## Where next

- [`?ray_filter`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  and
  [`?ray_group`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
  list the functions that an expression can use, and where an answer
  differs from R’s.
- [`?ray_table`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  has the type that each class of R gets in the engine, and how the
  [zutempo](https://pedrobtz.github.io/zutempo/) package keeps times
  exact to the nanosecond.
- [`?ray_open`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
  says which files are checked, and what happens to an open table when
  its files change.
- The
  [benchmark](https://pedrobtz.github.io/zuray/articles/benchmark.html)
  compares zuray with data.table and DuckDB, and shows where another
  package is faster.
- The [reference
  index](https://pedrobtz.github.io/zuray/reference/index.html) lists
  every function.
