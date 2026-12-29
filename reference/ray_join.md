# Join two tables

`ray_join()` puts beside each row of `x` the rows of `y` that have the
same values in the columns named in `on`.

## Usage

``` r
ray_join(x, y, on, how = c("inner", "left"))
```

## Arguments

- x, y:

  Tables from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  or queries. They can be the same table.

- on:

  The names of the columns to match, as strings.

- how:

  `"inner"` or `"left"`.

## Value

A query, as from
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).

## Details

An inner join keeps the rows of `x` that have a match, and a left join
all of them, with `NA` in the columns of `y` where there is none. A row
with more than one match is repeated for each.

## Keys

The columns in `on` have the same name in both tables;
[`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
can give one another name. `NA` matches `NA`, as in
[`merge()`](https://rdrr.io/r/base/merge.html). A key is taken from `x`,
with its type, time zone and levels, and is compared as R would:

- An integer matches the equal double or `int64`, and `TRUE` matches 1.
  An `int64` and a double are a `zuray_argument_error`, because a double
  is not exact above 2^53. `ray_select(x, k = k / 1)` makes a double of
  an `int64`.

- A factor is compared by its text, with text or a factor of any levels.

- Date-times match when they are the same moment, in any time zone, and
  also one of zutempo's `instant`s, to the nanosecond.

- Keys of two other types, such as a date and a date-time, are a
  `zuray_argument_error`.

## Result

The columns are those of `x` and then those of `y` without its keys. A
column in both tables that is no key is a `zuray_argument_error`: give
one another name with
[`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).
The rows are in no particular order;
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
sorts them.

## See also

[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
to run a query.

## Examples

``` r
trades <- ray_table(data.frame(sym = c("AAA", "BBB", "CCC"), qty = 1:3))
names <- ray_table(data.frame(sym = c("AAA", "BBB"), name = c("Aa", "Bb")))

ray_join(trades, names, on = "sym") |> ray_collect()
#>   sym qty name
#> 1 AAA   1   Aa
#> 2 BBB   2   Bb
ray_join(trades, names, on = "sym", how = "left") |>
  ray_arrange(sym) |>
  ray_collect()
#>   sym qty name
#> 1 AAA   1   Aa
#> 2 BBB   2   Bb
#> 3 CCC   3 <NA>
```
