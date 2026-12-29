# Run Rayfall source

Rayfall is the query language of the Rayforce engine, a Lisp with prefix
calls such as `(+ 1 2)`. The engine starts on first use and stays until
the package is unloaded, and so do the variables that Rayfall code sets.

## Usage

``` r
ray_eval(src, ..., times = NULL)
```

## Arguments

- src:

  Rayfall source text, one string.

- ...:

  Values for the text, each with a name.

- times:

  `NULL`, or `"zutempo"` to read all dates and times of the result as
  the types of the zutempo package, to the nanosecond: see "Exact times"
  in
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md).

## Value

The value of the last expression, as an R object:

- A table is a data frame, and a vector or a single value a vector. The
  types are those of
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
  in the other direction. A date or time is base R's or an `hms`, unless
  `times` says otherwise. A `TIMESTAMP` has the time zone UTC, and a
  `TIMESPAN` the unit seconds.

- Types that only the engine makes: `U8` and `I16` are integers, `F32`
  is double, and `GUID` is text.

- A null is `NA`, and so is the empty string, which the engine does not
  tell from a null. The engine's null object is `NULL`.

- Text that is not UTF-8 is marked as bytes, see
  [`Encoding()`](https://rdrr.io/r/base/Encoding.html).

Rayfall's integers have 64 bits, and so has the result of `(+ 1 2)`. In
R these are the `int64` of the
[zuint](https://pedrobtz.github.io/zuint/) package, which is also an
`integer64` to the packages that know bit64. zuint prints them and
computes with them exactly. Without it R shows wrong numbers, and
`ray_eval()` warns.

Anything else, such as a dictionary or a list, comes back as an engine
handle. It keeps the value in the engine's memory until R collects the
handle. Printing one shows the value.

A table with a column that R has nothing for, such as a list of vectors,
is a `zuray_value_error`, as is text with a NUL byte.

## Details

Ctrl-C stops a running query. Its result is then always discarded, and R
gets an ordinary interrupt.

Rayfall's `.sys.exec` and `.sys.cmd` do not run shell commands here; use
[`system2()`](https://rdrr.io/r/base/system2.html). `exit` and `quit`
are errors too. Other functions that touch files, such as `.csv.write`,
do work, so do not run source you do not trust.

### Values from R

`...` gives up to 64 values names that the text can use. A data frame
becomes a table, a vector becomes a vector, and a vector of length one
becomes a single value; wrap it in
[`I()`](https://rdrr.io/r/base/AsIs.html) to keep it a vector. `NULL`
becomes the engine's null object. A table from
[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
is used as it is, without a copy, as is an engine handle. The types, and
what is refused, are those of
[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md).

A name has its value in this text only. A variable that Rayfall code has
set under the same name keeps its own, also in the functions the text
calls. A name cannot be that of one of the engine's functions, nor that
of a column of a table in `...`: it would hide the column. A variable
set with `let` ends with the call too; `set` makes one that stays. `src`
and `times` are arguments of `ray_eval()`, so a value needs another name
than those.

Text becomes a symbol. Where Rayfall wants a string, such as a pattern
for `like`, convert it in the text: `(as 'STR x)`.

## See also

[zuray-conditions](https://pedrobtz.github.io/zuray/reference/zuray-conditions.md)
for the errors.

## Examples

``` r
ray_eval("(+ 1.5 2)")
#> [1] 3.5
ray_eval("(+ x 1)", x = c(1.5, NA, 3))
#> [1] 2.5  NA 4.0
ray_eval("{a: 1 b: 2}")
#> <zuray handle>
#> {a:1 b:2}

trades <- data.frame(sym = c("a", "b", "a"), price = c(1, 2, 4))
ray_eval("(select {high: (max price) from: t by: sym})", t = trades)
#>   sym high
#> 1   a    4
#> 2   b    2

ray_eval("2024.02.29D09:30:00.123456789", times = "zutempo")
#> <zutempo_instant[1]>
#> [1] 2024-02-29T09:30:00.123456789Z
```
