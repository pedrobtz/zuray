# Changelog

## zuray 0.1.0

- First release.

- [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  copies a data frame into the engine and
  [`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) copies
  it back. A value that the engine cannot hold is an error that names
  the column.

- [`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
  runs Rayfall source in the engine. Ctrl-C stops it. R values can be
  given names for the source to use:
  `ray_eval("(sum x)", x = c(1.5, 2))`. Vectors and tables come back as
  vectors and data frames, with 64-bit integers as zuint’s `int64`.

- [`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md),
  [`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  and
  [`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  build a query from R expressions, such as
  `ray_filter(rt, price > 10 & !is.na(qty))`.
  [`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
  runs it and
  [`ray_explain()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
  shows it in Rayfall. The answers are R’s, also for `NA` and for
  integers out of range. A function that has no translation is an error
  that names it.

- [`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
  aggregates groups of rows with
  [`sum()`](https://rdrr.io/r/base/sum.html),
  [`mean()`](https://rdrr.io/r/base/mean.html),
  [`median()`](https://rdrr.io/r/stats/median.html),
  [`sd()`](https://rdrr.io/r/stats/sd.html),
  [`var()`](https://rdrr.io/r/stats/cor.html),
  [`min()`](https://rdrr.io/r/base/Extremes.html),
  [`max()`](https://rdrr.io/r/base/Extremes.html), `first()`, `last()`
  and `n()`. As in R, `NA` makes an aggregate `NA` unless it has
  `na.rm = TRUE`. The sum of an integer is 64-bit.

- [`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md)
  joins two tables, inner or left, by columns of the same name. `NA`
  matches `NA`. Keys of types that cannot match are an error.

- [`ray_pivot()`](https://pedrobtz.github.io/zuray/reference/ray_pivot.md)
  makes a wide table, with a column for each value of another one.

- [`ray_asof_join()`](https://pedrobtz.github.io/zuray/reference/ray_asof_join.md)
  puts beside each row the last row of another table at or before its
  time, such as the quote in force at each trade. `NA` matches nothing.

- [`ray_window_join()`](https://pedrobtz.github.io/zuray/reference/ray_window_join.md)
  adds aggregates of the rows of another table in a window around each
  row’s time, those of
  [`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
  but for [`median()`](https://rdrr.io/r/stats/median.html). Both ends
  of the window are included, to the nanosecond.

- The dates and times of the zutempo package go in and come back without
  rounding, or are an error. `times = "zutempo"` in
  [`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md),
  [`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md),
  [`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) and
  `as_tibble()` reads any result’s times as them.

- [`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md)
  writes a table or a query to disk, a file for each column, and a
  directory for each date with `partition_by`.
  [`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
  opens it in another session without loading it, and every verb works
  on it. A column comes back with its levels, time zone, units and
  class. A file that is missing, cut off or points outside itself is a
  `zuray_store_error`. Rayforce can read these tables, and zuray those
  of Rayforce that have no compressed columns, lists or links.

- [`ray_set_threads()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md)
  sets how many threads the engine uses, and
  [`ray_runtime_info()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md)
  reports those, its version and its memory.
