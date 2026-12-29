# Data frames in the engine

`ray_table()` copies a data frame into the engine.
[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) copies it
back.

## Usage

``` r
ray_table(df, strings = NULL, lossy = "error")

# S3 method for class 'zuray_table'
as.data.frame(
  x,
  row.names = NULL,
  optional = FALSE,
  ...,
  stringsAsFactors = FALSE,
  times = NULL
)

# S3 method for class 'zuray_table'
as_tibble(x, ..., times = NULL)
```

## Arguments

- df:

  A data frame. Column names must be unique.

- strings:

  The names of character or factor columns to store as `STR`.

- lossy:

  `"error"`, or `"null"` to store `""` and infinite values as `NA`.

- x:

  A table from `ray_table()`.

- row.names:

  Row names to set. By default a table has those it came with.

- optional:

  Ignored.

- ...:

  For [`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html),
  ignored. For `as_tibble()`, passed to tibble's method for data frames.

- stringsAsFactors:

  Whether text comes back as factors. One that was a factor gets its own
  levels.

- times:

  `NULL`, or `"zutempo"` to read all dates and times as zutempo's types,
  which needs that package. By default they come back as they went in.

## Value

`ray_table()` returns an engine handle. It keeps the table in the
engine's memory until R collects it, and cannot be saved to a file.
[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) returns a
data frame, and `as_tibble()` a tibble.

## Details

A copied table comes back as it went in, or `ray_table()` refuses it
with a `zuray_value_error` that names the column, and leaves nothing in
the engine. These are the types:

|  |  |  |
|----|----|----|
| R | Engine | Refused |
| logical | `B8` | `NA`; convert the column with [`as.integer()`](https://rdrr.io/r/base/integer.html) |
| integer | `I32` |  |
| double | `F64` | `Inf`, `-Inf` |
| `int64` of zuint, `integer64` of bit64 | `I64` |  |
| character | `SYM`, or `STR` if named in `strings` | `""` |
| factor | as character | `""` |
| [Date](https://rdrr.io/r/base/Dates.html) | `DATE` | a part of a day |
| [POSIXct](https://rdrr.io/r/base/DateTimeClasses.html) | `TIMESTAMP` | before 1707-09-22 or after 2292-04-10 |
| [difftime](https://rdrr.io/r/base/difftime.html) | `TIMESPAN` | more than 292 years |
| [`hms::hms`](https://hms.tidyverse.org/reference/hms.html) | `TIME` | a part of a millisecond, more than 24 days |
| `instant` of zutempo | `TIMESTAMP` | as [POSIXct](https://rdrr.io/r/base/DateTimeClasses.html) |
| `plain_date` of zutempo | `DATE` |  |
| `plain_time` of zutempo | `TIME` | a part of a millisecond |
| `duration` of zutempo | `TIMESPAN` | years, months, weeks; more than 292 years |

Text that is not valid in its encoding is refused, and so are all other
types, such as lists, complex numbers, matrices and classes not in the
table.

The engine has one null for each type, and so:

- `NaN` comes back as `NA`.

- `Inf` is refused, because the engine turns it into a null when it
  computes with it. `""` is refused because the engine cannot tell it
  from `NA`. With `lossy = "null"` both are stored as `NA`.

Times of base R are stored to the nearest nanosecond. That is finer than
a `POSIXct` of today, which comes back equal. A `difftime` in another
unit than seconds is converted to seconds, and its last digit can
change.

A 64-bit integer column comes back as zuint's `int64`, also one that
went in as bit64's `integer64`: the values are the same, the class is
not. zuint's unsigned, 128-bit and decimal types have no engine type and
are refused.

The time zone of a `POSIXct`, the levels of a factor, the units of a
`difftime`, and row names stay on the R side, in the object
`ray_table()` returns. Attributes of the data frame itself, such as the
groups of a grouped tibble, are dropped.

`character` columns are stored as symbols, each distinct string once for
the session. The engine joins on symbols only. Name columns of free
text, with few repeats, in `strings`: the engine frees that text with
the table.

## Exact times

Base R's times are doubles, and a double cannot hold a nanosecond of
today. Those of the [zutempo](https://pedrobtz.github.io/zutempo/)
package are whole nanoseconds, as the engine's are, so they pass without
rounding.

- A column that went in as one of zutempo's types comes back as that
  type. `times = "zutempo"` reads the others so too: a date as a
  `plain_date`, a time of day as a `plain_time`, a `POSIXct` as an
  `instant` and a `difftime` as a `duration`. An `instant` has no time
  zone.

- A `duration` keeps its length and not its fields. The engine stores
  one number, so `PT90M` comes back as `PT1H30M`, and `P1D` as `PT24H`.

- Where zutempo is not installed, zutempo's columns come back with a
  `zuray_zutempo_warning`. A tibble cannot hold a `duration` there, so
  `as_tibble()` stops with a `zuray_value_error`.

- The engine has times of day before midnight and after 24 hours, and
  dates outside the years -271,821 to 275,760. Read as zutempo's, they
  are a `zuray_value_error`.

- zutempo's `zoned_date_time` and `plain_date_time` are refused, because
  the engine stores no time zone. Its `plain_year_month` and
  `plain_month_day` have no engine type.

## See also

[`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
to query a table with Rayfall.

## Examples

``` r
trades <- data.frame(
  sym = c("AAPL", "MSFT", NA),
  price = c(187.2, 411.5, 188),
  time = as.POSIXct("2024-02-29 09:30:00", tz = "UTC") + 0:2
)
rt <- ray_table(trades)
rt
#> <zuray table>
#> ┌──────┬───────┬───────────────────────────────┐
#> │ sym  │ price │             time              │
#> │ SYM  │  F64  │           TIMESTAMP           │
#> ├──────┼───────┼───────────────────────────────┤
#> │ AAPL │ 187.2 │ 2024.02.29D09:30:00.000000000 │
#> │ MSFT │ 411.5 │ 2024.02.29D09:30:01.000000000 │
#> │ '    │ 188.0 │ 2024.02.29D09:30:02.000000000 │
#> ├──────┴───────┴───────────────────────────────┤
#> │ 3 rows (3 shown) 3 columns (3 shown)         │
#> └──────────────────────────────────────────────┘
identical(as.data.frame(rt), trades)
#> [1] TRUE

try(ray_table(data.frame(ok = c(TRUE, NA))))
#> Error in ray_table(data.frame(ok = c(TRUE, NA))) : 
#>   column `ok` is logical and has a missing value in row 2, and the engine's logical type has none; `as.integer()` keeps them

# To the nanosecond
exact <- data.frame(at = zutempo::instant("2024-02-29T09:30:00.123456789Z"))
as.data.frame(ray_table(exact))
#>                               at
#> 1 2024-02-29T09:30:00.123456789Z
as.data.frame(rt, times = "zutempo")
#>    sym price                 time
#> 1 AAPL 187.2 2024-02-29T09:30:00Z
#> 2 MSFT 411.5 2024-02-29T09:30:01Z
#> 3 <NA> 188.0 2024-02-29T09:30:02Z
```
