# an aggregate that has no meaning is an error that says so

    Code
      ray_group(rt, "s", a = sum(s))
    Condition
      Error in `ray_group()`:
      ! `sum()` does not take text: `s`
    Code
      ray_group(rt, "s", a = mean(day))
    Condition
      Error in `ray_group()`:
      ! `mean()` does not take a date: `day`
    Code
      ray_group(rt, "s", a = sd(at))
    Condition
      Error in `ray_group()`:
      ! `sd()` does not take a date-time: `at`
    Code
      ray_group(rt, "s", a = max(f))
    Condition
      Error in `ray_group()`:
      ! `max()` has no meaning for the factor `f`, which is not ordered
    Code
      ray_group(rt, "s", a = i)
    Condition
      Error in `ray_group()`:
      ! `i` has many values in a group; an aggregate, such as `first(i)`, gives one
    Code
      ray_group(rt, "s", a = sum(i) + i)
    Condition
      Error in `ray_group()`:
      ! `i` has many values in a group; an aggregate, such as `first(i)`, gives one
    Code
      ray_group(rt, "s", a = sum(max(i)))
    Condition
      Error in `ray_group()`:
      ! `max()` gives one value for many rows, which `sum()` does not take
    Code
      ray_group(rt, "s", a = sum(x))
    Condition
      Error in `ray_group()`:
      ! `sum()` takes a column, and `x` has none
    Code
      ray_group(rt, "s", a = sum(i, i))
    Condition
      Error in `ray_group()`:
      ! `sum()` takes one column or expression, and `na.rm`
    Code
      ray_group(rt, "s", a = sum(i, na.rm = flag))
    Condition
      Error in `ray_group()`:
      ! `na.rm` must be TRUE or FALSE
    Code
      ray_group(rt, "s", a = sum(i, digits = 3))
    Condition
      Error in `ray_group()`:
      ! `sum()` takes one column or expression, and `na.rm`
    Code
      ray_group(rt, "s", a = n(i))
    Condition
      Error in `ray_group()`:
      ! `n()` takes no argument
    Code
      ray_group(rt, "s", a = quantile(i))
    Condition
      Error in `ray_group()`:
      ! `quantile()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      ray_group(rt, "s", a = sum())
    Condition
      Error in `ray_group()`:
      ! `sum()` takes one column or expression, and `na.rm`
    Code
      ray_group(rt, "s", a = sum(i, ))
    Condition
      Error in `ray_group()`:
      ! `sum()` has an empty argument
    Code
      ray_group(rt, "s", sum(i))
    Condition
      Error in `ray_group()`:
      ! a new column needs a name: `name = sum(i)`
    Code
      ray_group(rt, "s", s = n())
    Condition
      Error in `ray_group()`:
      ! two columns are named `s`
    Code
      ray_group(rt, "z", n = n())
    Condition
      Error in `ray_group()`:
      ! `.by`: there is no column `z`
    Code
      ray_group(rt, c("s", "s"), n = n())
    Condition
      Error in `ray_group()`:
      ! `.by` has `s` twice
    Code
      ray_group(rt, c(a = "s"), n = n())
    Condition
      Error in `ray_group()`:
      ! `.by` takes no names; `ray_select()` gives a column another one
    Code
      ray_group(rt, s, n = n())
    Condition
      Error:
      ! object 's' not found
    Code
      ray_group(rt, character(), n = n())
    Condition
      Error in `ray_group()`:
      ! `.by` must be column names, as strings
    Code
      ray_group(rt, NA_character_, n = n())
    Condition
      Error in `ray_group()`:
      ! `.by` must be column names, as strings
    Code
      ray_group(rt, n = n())
    Condition
      Error in `ray_group()`:
      ! `.by` must be column names, or NULL for one group of all rows
    Code
      ray_group(rt, NULL)
    Condition
      Error in `ray_group()`:
      ! without `.by`, `...` must have at least one aggregate
    Code
      ray_group(df, "s")
    Condition
      Error in `ray_group()`:
      ! `.rt` must be a table from `ray_table()`, or a query
    Code
      ray_filter(rt, i > mean(i))
    Condition
      Error in `ray_filter()`:
      ! `mean()` gives one value for many rows, which this verb does not take

