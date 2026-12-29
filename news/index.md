# Changelog

## zuray 0.0.0.9000

- Initial CRAN submission.

- [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  copies a data frame into the engine and
  [`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) copies
  it back. A value that the engine cannot hold is an error that names
  the column.

- [`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
  runs Rayfall source in the engine. Ctrl-C stops it. R values can be
  given names for the source to use:
  `ray_eval("(sum x)", x = c(1.5, 2))`. Results come back as vectors and
  data frames, with 64-bit integers as zuint’s `int64`.

- The dates and times of the zutempo package go in and come back to the
  nanosecond. `times = "zutempo"` in
  [`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md),
  [`as.data.frame()`](https://rdrr.io/r/base/as.data.frame.html) and
  `as_tibble()` reads any result’s times as them.

- [`ray_set_threads()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md)
  sets how many threads the engine uses, and
  [`ray_runtime_info()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md)
  reports those, its version and its memory.
