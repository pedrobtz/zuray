# Aggregate the rows around a time

`ray_window_join()` adds to each row of `.x` aggregates of the rows of
`.y` in a window around its time, among those with the same values in
the columns named in `.on`. For example the mean quote in the ten
seconds before a trade. With one table as both it gives rolling
aggregates.

## Usage

``` r
ray_window_join(.x, .y, .on, .by_time, .window, ...)
```

## Arguments

- .x, .y:

  Tables from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  or queries. They can be the same table, and can have columns of the
  same name.

- .on:

  The names of the columns to match exactly, as strings. `NULL` makes
  all rows of `.y` candidates.

- .by_time:

  The name of the column with the time, in both tables.

- .window:

  The first and the last time of the window, relative to the row's.

- ...:

  `name = expression` for each new column, at least one. For a column
  whose name begins like one of the arguments above, such as `.w`, write
  out the names of those.

## Value

A query, as from
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).
It has the rows and columns of `.x`, in their order, and then the new
columns.

## Window

`.window` has the two ends of the window, relative to the time of the
row of `.x`: `as.difftime(c(-10, 0), units = "secs")` is from ten
seconds before it to the time itself. **Both ends are included.** A row
of `.y` at exactly either end is in the window, and one a nanosecond
outside is not.

- For date-times, times of day and durations the ends are a `difftime`
  or zutempo's `duration`. A `duration` is exact to the nanosecond. A
  `difftime` is a double, and is read to the nearest nanosecond.

- For dates they can also be numbers, which are days, and for integers
  they are numbers.

- An end between two times that the column can hold, such as half a day
  for a date, takes in nothing beyond it.

- An end past the first or last time that the engine has is that time.

## Expressions

The expressions are those of
[`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md),
with the same aggregates but for
[`median()`](https://rdrr.io/r/stats/median.html), which the engine does
not compute in a window. In an aggregate a name is a column of `.y`, and
outside one it is a column of `.x`. So `price - mean(bid)` compares the
price of a trade with the quotes around it.

As in R, an aggregate of values with an `NA` is `NA`, unless it has
`na.rm = TRUE`. In a window without rows `n()` and
[`sum()`](https://rdrr.io/r/base/sum.html) are 0, and all others are
`NA`. `first()` and `last()` follow the time, and among equal times the
order of the rows in `.y`. Where
[`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
says that it differs from R, so does this.

[`sd()`](https://rdrr.io/r/stats/sd.html) and
[`var()`](https://rdrr.io/r/stats/cor.html) are `NA` where the values in
a window are over 100,000 times closer to each other than they are to 0
and to the mean of all rows with the same keys, because rounding would
leave too few digits right. Equal values give 0.

## Matching

`NA` in a key or in a time matches nothing, not even `NA`, so such a row
of `.x` has a window without rows. The types of times and keys are those
of
[`ray_asof_join()`](https://pedrobtz.github.io/zuray/reference/ray_asof_join.md),
and the tables need no order.

## Speed and Ctrl-C

The engine sorts `.y` before it aggregates, on one thread. With ten
million rows of `.y` in no order and few windows, on one computer, a
join took five seconds, and less than two when
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
had sorted `.y` by the keys and the time. Ctrl-C stops it at any point,
and a join that was stopped never returns a table.

## See also

[`ray_asof_join()`](https://pedrobtz.github.io/zuray/reference/ray_asof_join.md)
for the latest row alone, and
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
  sym = c("AAA", "AAA", "AAA", "BBB"),
  time = start + c(0, 3, 5, 9),
  bid = c(10, 10.1, 10.3, 20.2)
))

before <- as.difftime(c(-2, 0), units = "secs")
ray_window_join(
  trades, quotes, "sym", "time", before,
  quotes = n(), mean_bid = mean(bid), above = price - max(bid)
) |>
  ray_collect()
#>   sym                time price quotes mean_bid above
#> 1 AAA 2026-01-05 09:30:01  10.1      1     10.0   0.1
#> 2 BBB 2026-01-05 09:30:02  20.3      0       NA    NA
#> 3 AAA 2026-01-05 09:30:05  10.2      2     10.2  -0.1

# The number of trades so far in the last three seconds, of any symbol.
ray_window_join(
  trades, trades, NULL, "time", as.difftime(c(-3, 0), units = "secs"),
  recent = n()
) |>
  ray_collect()
#>   sym                time price recent
#> 1 AAA 2026-01-05 09:30:01  10.1      1
#> 2 BBB 2026-01-05 09:30:02  20.3      2
#> 3 AAA 2026-01-05 09:30:05  10.2      2
```
