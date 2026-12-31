# Open a table on disk

`ray_open()` opens a table that
[`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md)
or Rayforce has written, in this session or another one. It does not
load the table. The verbs, such as
[`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
work on it as on one from
[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md),
and only the parts of the files that a query needs are read, when it
runs.

## Usage

``` r
ray_open(dir, table = NULL, check = TRUE)
```

## Arguments

- dir:

  The directory of a splayed table, or the store that has the
  partitions.

- table:

  The name of a table in a partitioned store. It is needed only when the
  store has more than one.

- check:

  Whether to check the values too: see "Which files are trusted".

## Value

A table, like one from
[`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md).

## What comes back

[`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) and
[`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
give each column the type it had when it was written: its class, time
zone, units and levels. zuray keeps these in a file of its own beside
the columns. A table that Rayforce has written has no such file. Its
columns come back as the results of
[`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
do: times in UTC, and text as character.

A partitioned table has its rows in the order of their dates. The column
of dates is where it was, or the first one, called `date`, when Rayforce
has written the table.

## Which files are trusted

A file can be damaged, or made to do harm, and the engine reads files
without looking twice. So `ray_open()` first checks that every file has
the length it claims. With `check = TRUE` it also reads the values.
Those of text, factors and logicals point somewhere, and a column that
says it has no `NA` must have none. That reads most of the files once,
which takes some time for a large table. Use `check = FALSE` only for
files that you trust.

A changed number, or a changed letter in a text, is not noticed.

These are not opened: compressed columns, columns of lists, columns that
link to another table, and partitions by something other than a date.
Rayforce can write all of them. An index in a file is ignored.

## When the files change

An open table keeps the files it was opened with. When
[`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md)
replaces the table, on this or another system process, the open one
still has the old rows; open it again to see the new ones. A new table
never changes files that are in place. The same holds for partitions
that are added.

Deleting the directory of an open table is safe: the files are only gone
when no table has them open. An older Windows does not delete them until
then. There, remove the table with
[`rm()`](https://rdrr.io/r/base/rm.html) and call
[`gc()`](https://rdrr.io/r/base/gc.html) first.

Do not edit or cut the files of an open table in place, with any
program. That can crash R.

## Errors

`ray_open()` raises a `zuray_store_error` when there is no table in
`dir`, when a file is missing or damaged, when a newer version of zuray
or Rayforce has written it in a form that this one does not know, and
when a write to a partitioned table was cut off while it moved
partitions in. It also raises one when other processes write to the
table faster than it can be opened, after twenty tries, or when one is
still moving partitions in after 60 seconds.

## See also

[`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md)
to write one,
[zuray-conditions](https://pedrobtz.github.io/zuray/reference/zuray-conditions.md)
for the errors.

## Examples

``` r
dir <- tempfile()
trades <- data.frame(
  date = as.Date("2024-01-02") + c(0, 0, 1),
  sym = factor(c("a", "b", "a")),
  price = c(1, 2, 4)
)
ray_write_splayed(ray_table(trades), dir, partition_by = "date")

rt <- ray_open(dir)
day <- as.Date("2024-01-02")
ray_collect(ray_filter(rt, date == day))
#>         date sym price
#> 1 2024-01-02   a     1
#> 2 2024-01-02   b     2
identical(as.data.frame(rt, stringsAsFactors = TRUE), trades)
#> [1] TRUE
```
