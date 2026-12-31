# Choose rows, columns and their order

`ray_filter()` keeps the rows where a condition is `TRUE`.
`ray_select()` keeps columns, and computes new ones. `ray_arrange()`
sorts the rows.

## Usage

``` r
ray_filter(.rt, expr)

ray_select(.rt, ...)

ray_arrange(.rt, ...)
```

## Arguments

- .rt:

  A table from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  or a query. The dot leaves other names free for new columns. For one
  called `.`, `.r` or `.rt`, write `.rt = ` before the table.

- expr:

  A condition on the columns. Rows where it is `NA` are dropped.

- ...:

  For `ray_select()`, columns to keep and `name = expression` for new
  ones, in the order of the result. All expressions see the columns of
  `.rt`, not each other.

  For `ray_arrange()`, what to sort by: columns or expressions, the
  first the most important. `desc()` around one sorts from high to low.
  Rows with equal keys keep their order. `NA` comes last, also with
  `desc()`. A factor sorts by its levels.

## Value

A query, an object of class `zuray_query`. Printing one shows its
Rayfall.

## Details

Each adds a step to a query, and
[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
runs it. A mistake in an expression is an error at once. A value from R
is the one it is now, not the one it is when the query runs.

## Expressions

An expression is R code. It is translated to Rayfall, the engine's
language, and gives the answer that R would give. These functions have a
translation:

- `+`, `-`, `*`, `/`, `^`, `%%` and `%/%`, for numbers and logicals. `^`
  takes no `int64`; `x / 1` is a double;

- `==`, `!=`, `<`, `<=`, `>` and `>=`, for two values of the same type
  or two numbers;

- `&`, `|` and `!`, for logicals and numbers;

- [`is.na()`](https://rdrr.io/r/base/NA.html);

- `%in%`, with values from R on its right, such as `c("a", "b")` or
  `1:5`.

Any other function is a `zuray_argument_error` that names it. A part
that needs no column can be computed before:
`from <- as.Date("2026-01-05")`, then `ray_filter(rt, day >= from)`.

A name is a column, or else a variable of the function that calls the
verb. In a function of yours that passes its `...` on to a verb, that is
this function and not its caller. The variable must be one value, except
after `%in%`.

As in R, a comparison with `NA` is `NA`, and an integer result out of
range is `NA`, though without R's warning. These points differ:

- The engine has no infinite number. A result that would be infinite,
  such as `x / 0`, is `NA`. `Inf` in an expression is a
  `zuray_value_error`. So is `1 / 0`: a part that has no column is
  computed by R. And so is `""` as a new column, which the engine cannot
  tell from `NA`; `x == ""` works.

- Text is compared and sorted by its bytes in UTF-8, as R does in the C
  locale: `"B"` comes before `"a"`. A factor is compared as text, and
  only for equality.

- An `int64` mixes with a double only when that is one whole number
  from R. `x / 1` turns an `int64` into a double.

- `%in%` compares a `difftime` as a duration, as `==` does: 60 minutes
  are in `as.difftime(1, units = "hours")`. R's `%in%` compares only the
  numbers.

- `%in%` looks at each value in turn for a column stored as `STR`, so a
  long set is slow there. See `strings` in
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md).

- `^` can differ from R in the last digit.

- `%%` of doubles is the exact remainder. R rounds on the way,
  differently on each kind of machine, so its last digits can differ. As
  in R, `%/%` is not reliable where the quotient of two doubles is
  beyond 2^53.

## See also

[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
to run a query and
[`ray_explain()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
to see it.

## Examples

``` r
trades <- data.frame(
  sym = c("AAA", "BBB", "AAA", "CCC"),
  price = c(10.1, 20.3, NA, 7),
  qty = c(100L, 50L, 200L, 75L)
)
rt <- ray_table(trades)

limit <- 60
ray_collect(ray_filter(rt, qty > limit & !is.na(price)))
#>   sym price qty
#> 1 AAA  10.1 100
#> 2 CCC   7.0  75
ray_collect(ray_select(rt, sym, value = price * qty))
#>   sym value
#> 1 AAA  1010
#> 2 BBB  1015
#> 3 AAA    NA
#> 4 CCC   525
ray_collect(ray_arrange(rt, sym, desc(qty)))
#>   sym price qty
#> 1 AAA    NA 200
#> 2 AAA  10.1 100
#> 3 BBB  20.3  50
#> 4 CCC   7.0  75

try(ray_filter(rt, startsWith(sym, "A")))
#> Error in ray_filter(rt, startsWith(sym, "A")) : 
#>   `startsWith()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
```
