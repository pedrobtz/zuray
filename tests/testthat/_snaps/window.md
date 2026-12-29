# a window join that has no meaning is an error that says so

    Code
      ray_window_join(x, y, "sym", "at", back, m = median(bid))
    Condition
      Error in `ray_window_join()`:
      ! `median()` is not available in a window join
    Code
      ray_window_join(x, y, "sym", "at", back, m = bid)
    Condition
      Error in `ray_window_join()`:
      ! `bid` has many values in a window; an aggregate, such as `first(bid)`, gives one
    Code
      ray_window_join(x, y, "sym", "at", back, m = sum(bid * qty))
    Condition
      Error in `ray_window_join()`:
      ! `qty` is a column of `.x`, and an aggregate takes those of `.y`
    Code
      ray_window_join(x, y, "sym", "at", back, m = sum(max(bid)))
    Condition
      Error in `ray_window_join()`:
      ! `max()` gives one value for many rows, which `sum()` does not take
    Code
      ray_window_join(x, y, "sym", "at", back, m = min(f))
    Condition
      Error in `ray_window_join()`:
      ! `min()` has no meaning for the factor `f`, which is not ordered
    Code
      ray_window_join(x, y, "sym", "at", back, m = sum(at))
    Condition
      Error in `ray_window_join()`:
      ! `sum()` does not take a date-time: `at`
    Code
      ray_window_join(x, y, "sym", "at", back, n = n())
    Condition
      Error in `ray_window_join()`:
      ! two columns are named `n`
    Code
      ray_window_join(x, y, "sym", "at", back, n())
    Condition
      Error in `ray_window_join()`:
      ! a new column needs a name: `name = n()`
    Code
      ray_window_join(x, y, "sym", "at", back)
    Condition
      Error in `ray_window_join()`:
      ! `...` must have at least one `name = expression`
    Code
      ray_window_join(x, y, "sym", "at", c(-1, 0), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must be a difftime or a duration of two values, such as `as.difftime(c(-10, 0), units = "secs")`, for `at` is a date-time
    Code
      ray_window_join(x, y, "sym", "at", secs(0, -1), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must have its earlier end first
    Code
      ray_window_join(x, y, "sym", "at", secs(-1), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must be a difftime or a duration of two values, such as `as.difftime(c(-10, 0), units = "secs")`, for `at` is a date-time
    Code
      ray_window_join(x, y, "sym", "at", secs(-1, NA), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must have no NA
    Code
      ray_window_join(x, y, "sym", "at", secs(-Inf, 0), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must be finite; an end past the last time stops there
    Code
      ray_window_join(x, y, "sym", "at", m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must have the window's two ends
    Code
      ray_window_join(x, y, "sym", "n", secs(-1, 0), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must be two numbers, such as `c(-10, 0)`, for `n` is an integer
    Code
      ray_window_join(x, y, "sym", "n", c(-Inf, 0), m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.window` must be finite; an end past the last time stops there
    Code
      ray_window_join(x, y, .by_time = "at", .window = back, m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.on` must be column names, or NULL to match by time alone
    Code
      ray_window_join(x, y, "sym", .window = back, m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.by_time` must be the name of one column, as a string
    Code
      ray_window_join(x, y, "sym", "bid", back, m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.by_time`: there is no column `bid` in `.x`
    Code
      ray_window_join(ray_select(x, sym = at, at), y, "sym", "at", back, m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.on`: `sym` is a date-time in `.x` and text in `.y`, which do not match
    Code
      ray_window_join(data.frame(a = 1), y, "sym", "at", back, m = n())
    Condition
      Error in `ray_window_join()`:
      ! `.x` must be a table from `ray_table()`, or a query

