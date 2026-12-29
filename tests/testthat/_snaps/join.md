# a join that has no one answer is an error that says why

    Code
      ray_join(x, y, "k")
    Condition
      Error in `ray_join()`:
      ! `v` is a column of both tables and not in `on`; `ray_select()` gives one of them another name
    Code
      ray_join(ray_select(x, s), ray_select(y, s), "s")
    Condition
      Error in `ray_join()`:
      ! `on`: `s` is text in `x` and a date in `y`, which do not match
    Code
      ray_join(x, y, "z")
    Condition
      Error in `ray_join()`:
      ! `on`: there is no column `z` in `x`
    Code
      ray_join(x, ray_select(y, w = v), "k")
    Condition
      Error in `ray_join()`:
      ! `on`: there is no column `k` in `y`
    Code
      ray_join(x, y, c("k", "k"))
    Condition
      Error in `ray_join()`:
      ! `on` has `k` twice
    Code
      ray_join(x, y, c(k = "v"))
    Condition
      Error in `ray_join()`:
      ! `on` takes no names; `ray_select()` gives a column another one
    Code
      ray_join(x, y, character())
    Condition
      Error in `ray_join()`:
      ! `on` must be column names, as strings
    Code
      ray_join(x, y, 1)
    Condition
      Error in `ray_join()`:
      ! `on` must be column names, as strings
    Code
      ray_join(x, y)
    Condition
      Error in `ray_join()`:
      ! `on` must be column names, as strings
    Code
      ray_join(x, y, "k", "full")
    Condition
      Error in `ray_join()`:
      ! `how` must be "inner" or "left"
    Code
      ray_join(a, y, "k")
    Condition
      Error in `ray_join()`:
      ! `x` must be a table from `ray_table()`, or a query
    Code
      ray_join(x, b, "k")
    Condition
      Error in `ray_join()`:
      ! `y` must be a table from `ray_table()`, or a query

