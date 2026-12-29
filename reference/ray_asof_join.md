# Match each row to the latest earlier one

`ray_asof_join()` puts beside each row of `x` the last row of `y` at or
before its time, among those with the same values in the columns named
in `on`. For each trade that is the quote that was in force.

## Usage

``` r
ray_asof_join(x, y, on, by_time)
```

## Arguments

- x, y:

  Tables from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  or queries. They can be the same table.

- on:

  The names of the columns to match exactly, as strings. `NULL` makes
  all rows of `y` candidates.

- by_time:

  The name of the column with the time, in both tables.

## Value

A query, as from
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).

## Result

The rows are those of `x`, in their order, each once. The columns are
those of `x` and then those of `y` without its keys. A row without a
match has `NA` in the columns of `y`. The time is the one in `x`; to
have the other one too, give `y` a copy of it under another name with
[`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).

A column in both tables that is no key is a `zuray_argument_error`: give
one another name with
[`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).

## Matching

- The time of a match is the same or earlier, to the nanosecond.

- Of several rows of `y` with that time the last one in `y` counts.
  Neither table needs to be sorted.

- `NA` matches nothing, not even `NA`, in a key or in a time. In
  [`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md)
  it does.

- A value of `y` that is `NA` is given as `NA`. An earlier one is not
  looked for;
  [`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  takes such rows of `y` away before.

## Types

The times are date-times, dates, times of day, durations or integers.
Keys are compared as
[`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md)
does. But an as-of join takes no double, as a time or as a key, and no
text that
[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
has stored with `strings`. These are a `zuray_argument_error`.

## Speed and Ctrl-C

The engine does not look for an interrupt while it does an as-of join.
So Ctrl-C takes effect only when the join is done, and its result is
then dropped. With ten million rows in each table, on one computer, that
was after half a second for rows in the order of time, but ten seconds
for rows in no order.
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
sorts far faster than that, and Ctrl-C stops it: sort both tables by the
time first if they are large and in no order.

## See also

[`ray_window_join()`](https://pedrobtz.github.io/zuray/reference/ray_window_join.md)
for all rows of `y` near a time,
[`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md)
for equal keys alone, and
[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
to run a query.

## Examples

``` r
start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
trades <- ray_table(data.frame(
  sym = c("AAA", "BBB", "AAA"),
  time = start + c(1, 2, 5),
  price = c(10.1, 20.3, 10.2)
))
quotes <- ray_table(data.frame(
  sym = c("AAA", "AAA", "BBB"),
  time = start + c(0, 5, 3),
  bid = c(10, 10.1, 20.2)
))

ray_asof_join(trades, quotes, on = "sym", by_time = "time") |>
  ray_collect()
#>   sym                time price  bid
#> 1 AAA 2026-01-05 09:30:01  10.1 10.0
#> 2 BBB 2026-01-05 09:30:02  20.3   NA
#> 3 AAA 2026-01-05 09:30:05  10.2 10.1

# With the time of the quote.
ray_select(quotes, sym, time, bid, quoted = time) |>
  ray_asof_join(x = trades, on = "sym", by_time = "time") |>
  ray_collect()
#>   sym                time price  bid              quoted
#> 1 AAA 2026-01-05 09:30:01  10.1 10.0 2026-01-05 09:30:00
#> 2 BBB 2026-01-05 09:30:02  20.3   NA                <NA>
#> 3 AAA 2026-01-05 09:30:05  10.2 10.1 2026-01-05 09:30:05
```
