# Aggregate groups of rows

`ray_group()` gives one row for each group, with the values of the
columns in `.by` and one new column for each expression in `...`.

## Usage

``` r
ray_group(.rt, .by, ...)
```

## Arguments

- .rt:

  A table from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  or a query.

- .by:

  The names of the columns to group by, as strings. `NULL` makes one
  group of all rows, which there is also when the table has none.

- ...:

  `name = expression` for each new column. None gives the distinct
  values of the columns in `.by`. For a column called `.b` or `.by`,
  write `.by = ` before the names.

## Value

A query, as from
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).

## Aggregates

An expression is R code as in
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
with these aggregates:

|  |  |  |
|----|----|----|
|  | Takes | Gives |
| `n()` | nothing | the number of rows, an integer |
| [`sum()`](https://rdrr.io/r/base/sum.html) | numbers, logicals, durations | `int64` for an integer, an integer for a logical, else the same type |
| [`mean()`](https://rdrr.io/r/base/mean.html), [`median()`](https://rdrr.io/r/stats/median.html) | numbers, logicals, durations, date-times | a double, or a duration or date-time |
| [`sd()`](https://rdrr.io/r/stats/sd.html), [`var()`](https://rdrr.io/r/stats/cor.html) | numbers, logicals | a double |
| [`min()`](https://rdrr.io/r/base/Extremes.html), [`max()`](https://rdrr.io/r/base/Extremes.html) | anything but a factor that is not ordered | the same type; an integer for a logical |
| `first()`, `last()` | anything | the same type |

An aggregate takes one column or an expression on the columns, such as
`sum(price * qty)`, and can be part of a larger expression, such as
`max(price) - min(price)`. Outside an aggregate only the columns in
`.by` have one value for a group. A duration is a `difftime` or
zutempo's `duration`.

As in R, an aggregate of values with an `NA` is `NA`, unless it has
`na.rm = TRUE`. `first()` and `last()` are `NA` only when that value is,
and with `na.rm = TRUE` they give the first or last value that is not.

These points differ from R:

- The engine has no infinite number, so
  [`min()`](https://rdrr.io/r/base/Extremes.html) and
  [`max()`](https://rdrr.io/r/base/Extremes.html) of no values are `NA`,
  without R's warning. So is
  [`mean()`](https://rdrr.io/r/base/mean.html) of none, which is `NaN`
  in R. And so is a sum of doubles that is too large for one, or a mean
  or a median that needs it.

- A sum of doubles, and what needs one, can differ from R's in the last
  digits, and for the same rows between a partitioned table and one that
  is not.

- [`sd()`](https://rdrr.io/r/stats/sd.html) and
  [`var()`](https://rdrr.io/r/stats/cor.html) lose digits where the
  values are far from 0 beside their spread. At 1e12 times the spread
  about eight digits are right, at 1e14 times about four. Subtract a
  number near the values first.

- [`sum()`](https://rdrr.io/r/base/sum.html) of an integer is a 64-bit
  integer, the `int64` of the zuint package. One too large for that is
  `NA`.

- [`median()`](https://rdrr.io/r/stats/median.html) of numbers is always
  a double.

- Text is compared by its bytes, as
  [`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  sorts it. An ordered factor is compared by its levels. Text that is
  none of them, which a partition that Rayforce wrote can have, is as
  `NA` there.

- The sum, mean and median of a date or a time of day are refused: a
  mean can be a part of a day or of a millisecond, which the engine's
  types cannot hold. So are the mean and median of zutempo's types,
  which zutempo does not define.

## Groups

`NA` in a column of `.by` is a group of its own. A factor's levels that
have no rows give no group. The groups are in no particular order;
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
sorts them. `first()` and `last()` follow the order of the rows in
`.rt`.

## See also

[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
to run a query and
[`ray_pivot()`](https://pedrobtz.github.io/zuray/reference/ray_pivot.md)
to put groups side by side.

## Examples

``` r
trades <- data.frame(
  sym = c("AAA", "BBB", "AAA", "BBB"),
  side = c("buy", "buy", "sell", "buy"),
  price = c(10.1, 20.3, NA, 20.1),
  qty = c(100L, 50L, 200L, 75L)
)
rt <- ray_table(trades)

ray_group(rt, "sym", qty = sum(qty), high = max(price, na.rm = TRUE)) |>
  ray_collect()
#>   sym qty high
#> 1 AAA 300 10.1
#> 2 BBB 125 20.3
ray_group(rt, c("sym", "side"), trades = n(), mean_qty = sum(qty) / n()) |>
  ray_arrange(sym, side) |>
  ray_collect()
#>   sym side trades mean_qty
#> 1 AAA  buy      1    100.0
#> 2 AAA sell      1    200.0
#> 3 BBB  buy      2     62.5
ray_group(rt, NULL, missing = sum(is.na(price))) |> ray_collect()
#>   missing
#> 1       1
```
