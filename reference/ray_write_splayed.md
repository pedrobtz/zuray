# Write a table to disk

`ray_write_splayed()` writes a table, or the result of a query, to files
that
[`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
opens again without loading them. A splayed table is a directory with
one file for each column. With `partition_by`, the rows of each date go
to a directory of their own, and a query for some dates reads only the
files of those.

## Usage

``` r
ray_write_splayed(
  rt,
  dir,
  partition_by = NULL,
  table = NULL,
  overwrite = FALSE
)
```

## Arguments

- rt:

  A table from
  [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  or
  [`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md),
  or a query.

- dir:

  The directory to write to. It is created if it is not there.

- partition_by:

  `NULL`, or the name of the column of dates to partition by.

- table:

  The name of the table in a partitioned store. By default it is
  `"table"`, also where the store has a table of another name: this then
  is a second one. Two tables of a store cannot have names that differ
  only in case.

- overwrite:

  Whether to replace a table that is there, or its partitions of the
  same dates. By default they are an error.

## Value

`dir`, invisibly.

## Partitions

`partition_by` names a column of dates. The table then is in
`dir/2024.01.02/table` and so on, and `dir` can have more tables beside
it. The dates are in the names of the directories, so their column has
no file. This is how kdb+ and Rayforce lay out a store.

Writing to a store that is there adds dates to the table. It must have
the same columns in the same order. They keep the classes and time zones
that they have in the store, and a factor gets the levels that are new.
With `overwrite = TRUE` the rows of a date that is there are replaced,
and all other dates stay.

The rows of a date keep their order.

## When it fails

A write that fails, or that is stopped with Ctrl-C, leaves the table
that was there, or none. This holds for all partitions of one call
together. The new files are opened before they take the place of the old
ones. Once the partitions are being moved into their place, Ctrl-C waits
until all of them are. If R is killed or the disk fails just then,
[`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
refuses the table until these dates are written again.

Two processes cannot write to one directory at a time: the second gets
an error after it has waited for a second. Others can read the table
meanwhile. A query runs before that. If another process has written a
table by its end that this one does not fit, the write is refused.

## What is stored

- The names of the columns become names of files. So a name such as
  `a/b` or `con`, which some system does not take, is refused.

- Classes, time zones, units and levels are stored, and other attributes
  of a column if they are plain vectors. Row names and names of elements
  are not.

- A logical column that a query computed can have `NA`, which the
  engine's logical type cannot. It is stored as an integer and comes
  back as a logical. Dates are added to such a column only from another
  one like it.

- The symbols of a store, its distinct strings, are in one file that
  only grows. Text that no row has any more stays in it.

## Errors

`ray_write_splayed()` raises

- a `zuray_store_error` when there is a table already, when `dir` has
  other files in it, when the columns are not those of the table to add
  to, when a file cannot be written, or when
  [`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
  would refuse what was;

- a `zuray_value_error` when a date is missing or outside the years 0 to
  9999;

- a `zuray_argument_error` when a column's name cannot be that of a
  file.

## See also

[`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md).

## Examples

``` r
trades <- data.frame(sym = c("a", "b", "a"), price = c(1, 2, 4))
rt <- ray_table(trades)

dir <- tempfile()
ray_write_splayed(rt, dir)
list.files(dir)
#> [1] "price" "sym"  
ray_open(dir)
#> <zuray table>
#> ┌─────┬───────────────────────────────┐
#> │ sym │             price             │
#> │ SYM │              F64              │
#> ├─────┼───────────────────────────────┤
#> │ a   │ 1.0                           │
#> │ b   │ 2.0                           │
#> │ a   │ 4.0                           │
#> ├─────┴───────────────────────────────┤
#> │ 3 rows (3 shown) 2 columns (2 shown)│
#> └─────────────────────────────────────┘

# A query can be written too, and can read the table it replaces
dear <- ray_filter(ray_open(dir), price > 1)
ray_write_splayed(dear, dir, overwrite = TRUE)
ray_collect(ray_open(dir))
#>   sym price
#> 1   b     2
#> 2   a     4
```
