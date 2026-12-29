# Put groups side by side

`ray_pivot()` makes a wide table: one row for each group of `rows`, one
new column for each value of `cols`, and in the cells `fun` of `value`.

## Usage

``` r
ray_pivot(rt, rows, cols, value, fun)
```

## Arguments

- rt:

  A table from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  or a query.

- rows:

  The names of the columns whose groups are the rows, as strings.

- cols:

  The names of the columns whose values are the new columns, as strings.

- value:

  The name of the column to aggregate, a string.

- fun:

  One of the aggregates of
  [`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md),
  as its name: `sum` or `"sum"`. `n` counts the rows.

## Value

A query, as from
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md).
Its rows are in no particular order;
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
sorts them.

## Details

It gives what `ray_group(rt, c(rows, cols), fun(value))` gives, in
another shape. An aggregate is `NA` where a value is `NA`, as there. To
leave those out, take them away before: `ray_filter(rt, !is.na(price))`.

A cell for which there are no rows has what `fun` gives for no values: 0
for `sum` and `n`, and `NA` for the others.

## New columns

The new columns come after those in `rows`, sorted by the values of
`cols` as
[`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
sorts them: a factor by its levels, and `NA` last. The names are the
values, written the same way in every session:

- text and factors as they are, `NA` as `NA`, and logicals as `TRUE` and
  `FALSE`;

- numbers with the digits that they need, such as `100000` and `0.1`;

- a date as `2026-01-05`, a time of day as `09:30:00`, and a date-time
  in UTC as `2026-01-05T09:30:00Z`;

- a duration as a number, in the column's units, or in seconds if it is
  zutempo's.

With more than one column in `cols` there is a new column for each
combination that the table has, and `_` joins the parts of its name. Two
new columns of one name, or one named like a column in `rows`, are a
`zuray_argument_error`.

The other verbs only add to a query. To know its columns, `ray_pivot()`
reads the distinct values of `cols` when it is called, and for that runs
the query it is given. The cells are computed by
[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md).

## See also

[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
to run a query.

## Examples

``` r
trades <- data.frame(
  sym = c("AAA", "BBB", "AAA", "BBB"),
  side = c("buy", "buy", "sell", "buy"),
  qty = c(100L, 50L, 200L, 75L)
)
rt <- ray_table(trades)

ray_pivot(rt, rows = "sym", cols = "side", value = "qty", fun = sum) |>
  ray_arrange(sym) |>
  ray_collect()
#>   sym buy sell
#> 1 AAA 100  200
#> 2 BBB 125    0
```
