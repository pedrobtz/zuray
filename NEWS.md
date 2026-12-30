# zuray 0.1.0

* First release.

* `ray_table()` copies a data frame into the engine and `as.data.frame()`
  copies it back. A value that the engine cannot hold is an error that names
  the column.

* `ray_eval()` runs Rayfall source in the engine. Ctrl-C stops it. R values can
  be given names for the source to use: `ray_eval("(sum x)", x = c(1.5, 2))`.
  Vectors and tables come back as vectors and data frames, with 64-bit integers as
  zuint's `int64`.

* `ray_filter()`, `ray_select()` and `ray_arrange()` build a query from R
  expressions, such as `ray_filter(rt, price > 10 & !is.na(qty))`.
  `ray_collect()` runs it and `ray_explain()` shows it in Rayfall. The answers
  are R's, also for `NA` and for integers out of range. A function that has no
  translation is an error that names it.

* `ray_group()` aggregates groups of rows with `sum()`, `mean()`, `median()`,
  `sd()`, `var()`, `min()`, `max()`, `first()`, `last()` and `n()`. As in R, `NA`
  makes an aggregate `NA` unless it has `na.rm = TRUE`. The sum of an integer is
  64-bit.

* `ray_join()` joins two tables, inner or left, by columns of the same name. `NA`
  matches `NA`. Keys of types that cannot match are an error.

* `ray_pivot()` makes a wide table, with a column for each value of another one.

* `ray_asof_join()` puts beside each row the last row of another table at or before
  its time, such as the quote in force at each trade. `NA` matches nothing.

* `ray_window_join()` adds aggregates of the rows of another table in a window
  around each row's time, those of `ray_group()` but for `median()`. Both ends of the
  window are included, to the nanosecond.

* The dates and times of the zutempo package go in and come back without rounding,
  or are an error. `times = "zutempo"` in `ray_eval()`, `ray_collect()`,
  `as.data.frame()` and `as_tibble()` reads any result's times as them.

* `ray_write_splayed()` writes a table or a query to disk, a file for each column,
  and a directory for each date with `partition_by`. `ray_open()` opens it in
  another session without loading it, and every verb works on it. A column comes back
  with its levels, time zone, units and class. A file that is missing, cut off or
  points outside itself is a `zuray_store_error`. Rayforce can read these tables, and
  zuray those of Rayforce that have no compressed columns, lists or links.

* `ray_set_threads()` sets how many threads the engine uses, and
  `ray_runtime_info()` reports those, its version and its memory.
