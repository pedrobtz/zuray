# an as-of join that the engine cannot do is an error that says why

    Code
      ray_asof_join(x, y, "s", "at")
    Condition
      Error in `ray_asof_join()`:
      ! `d` is a column of both tables and not in `on`; `ray_select()` gives one of them another name
    Code
      ray_asof_join(ray_select(x, s, at), z, "s", "at")
    Condition
      Error in `ray_asof_join()`:
      ! `on`: `s` is stored as strings in `y`, which this join does not match; leave it out of `strings` in `ray_table()`
    Code
      ray_asof_join(ray_select(x, d, at), ray_select(y, d, at), "d", "at")
    Condition
      Error in `ray_asof_join()`:
      ! `on`: `d` is a double in `x`, which this join does not match; use an integer
    Code
      ray_asof_join(ray_select(x, d), ray_select(y, d), NULL, "d")
    Condition
      Error in `ray_asof_join()`:
      ! `by_time`: `d` is a double; a time is a date-time, a date, a time of day, a duration or an integer
    Code
      ray_asof_join(ray_select(x, l), ray_select(y, l), NULL, "l")
    Condition
      Error in `ray_asof_join()`:
      ! `by_time`: `l` is logical; a time is a date-time, a date, a time of day, a duration or an integer
    Code
      ray_asof_join(ray_select(x, s), ray_select(y, s), NULL, "s")
    Condition
      Error in `ray_asof_join()`:
      ! `by_time`: `s` is text; a time is a date-time, a date, a time of day, a duration or an integer
    Code
      ray_asof_join(ray_select(x, at = 1L), ray_select(y, at), NULL, "at")
    Condition
      Error in `ray_asof_join()`:
      ! `by_time`: `at` is an integer in `x` and a date-time in `y`, which do not match
    Code
      ray_asof_join(x, y, c("s", "at"), "at")
    Condition
      Error in `ray_asof_join()`:
      ! `at` is in `on` and in `by_time`; a time matches an earlier one
    Code
      ray_asof_join(x, y, "s", c("at", "d"))
    Condition
      Error in `ray_asof_join()`:
      ! `by_time` must be the name of one column, as a string
    Code
      ray_asof_join(x, y, "s", "z")
    Condition
      Error in `ray_asof_join()`:
      ! `by_time`: there is no column `z` in `y`
    Code
      ray_asof_join(x, y, "z", "at")
    Condition
      Error in `ray_asof_join()`:
      ! `on`: there is no column `z` in `y`
    Code
      ray_asof_join(x, y, "s")
    Condition
      Error in `ray_asof_join()`:
      ! `by_time` must be the name of one column, as a string
    Code
      ray_asof_join(x, y, by_time = "at")
    Condition
      Error in `ray_asof_join()`:
      ! `on` must be column names, or NULL to match by time alone
    Code
      ray_asof_join(df, y, "s", "at")
    Condition
      Error in `ray_asof_join()`:
      ! `x` must be a table from `ray_table()`, or a query

