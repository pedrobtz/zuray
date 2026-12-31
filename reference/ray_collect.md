# Run a query, or see it

`ray_collect()` runs a query that the verbs, such as
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
have built, and returns its result as a data frame. Until then nothing
has run. `ray_explain()` shows the query in Rayfall, the engine's
language.

## Usage

``` r
ray_collect(q, times = NULL)

ray_explain(q)

# S3 method for class 'zuray_query'
as.data.frame(
  x,
  row.names = NULL,
  optional = FALSE,
  ...,
  stringsAsFactors = FALSE,
  times = NULL
)

# S3 method for class 'zuray_query'
as_tibble(x, ..., times = NULL)
```

## Arguments

- q:

  A query, or a table from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md).

- times:

  `NULL`, or `"zutempo"` to read all dates and times as zutempo's types:
  see "Exact times" in
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md).

- x:

  A query.

- row.names:

  Row names to set.

- optional:

  Ignored.

- ...:

  For [`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html),
  ignored. For `as_tibble()`, passed to tibble's method for data frames.

- stringsAsFactors:

  Whether text comes back as factors. A column that was a factor gets
  its own levels.

## Value

`ray_collect()` and
[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) return a
data frame, and `as_tibble()` a tibble. `ray_explain()` returns the
text, a string of class `zuray_rayfall`, which prints as it is.

## Details

A query can be run more than once, and more verbs can be added to it
after it has run. It holds its table in the engine's memory, as the
table itself does.

A column that the verbs only passed on comes back as
[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) brings it
back from its table: with its time zone, units and class. Other columns
have the types of
[`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)'s
results. Row names, and names of the elements of a column, are dropped.

In the query the columns are called `c1`, `c2` and so on, because
Rayfall would take a name such as `by` or `Sepal.Length` for something
else. The comments above the query say which is which. They also have
the values from R that the query uses, as R code. So
[`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
runs what `ray_explain()` returns, when it is given the table and those
values.

## Errors

`ray_collect()` raises a `zuray_engine_error` when

- one of the engine's functions that the query uses has another meaning,
  because Rayfall code such as `(set sum count)` gave it one;

- the query uses more than 63 values from R that Rayfall cannot write,
  such as dates, times and numbers of over 15 digits. A set after `%in%`
  is one value.

`as_tibble()` refuses a `duration` where zutempo is not installed, as it
does for a table.

## See also

[zuray-conditions](https://pedrobtz.github.io/zuray/reference/zuray-conditions.md)
for the errors.

## Examples

``` r
trades <- data.frame(sym = c("a", "b", "a"), price = c(1, 2, 4))
rt <- ray_table(trades)

q <- ray_arrange(ray_filter(rt, price > 1), desc(price))
ray_explain(q)
#> ; t: c1 sym, c2 price
#> ; result: c1 sym, c2 price
#> (xcols (select {from: (select {from: (xcol t [c1 c2])
#>                                where: (> c2 1.0)})
#>                 k1: (+ c2 0.0)
#>                 c1: c1
#>                 c2: c2
#>                 desc: k1}) [c1 c2])
ray_collect(q)
#>   sym price
#> 1   a     4
#> 2   b     2

ray_eval(ray_explain(q), t = rt)
#>   c1 c2
#> 1  a  4
#> 2  b  2
```
