# a pivot whose columns cannot be told apart is an error

    Code
      ray_pivot(rt, "r", "k", "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! two columns of the result are named `r`
    Code
      ray_pivot(same, "r", "k", "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! two columns of the result are named `NA`
    Code
      ray_pivot(rt, "r", c("j", "m"), "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! two columns of the result are named `a_b_c`
    Code
      ray_pivot(rt, "r", "r", "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! `r` is in both `rows` and `cols`
    Code
      ray_pivot(rt, "r", "d", c("v", "d"), sum)
    Condition
      Error in `ray_pivot()`:
      ! `value` must be one column name
    Code
      ray_pivot(rt, "r", "d", "s", sum)
    Condition
      Error in `ray_pivot()`:
      ! `sum()` does not take text: `s`
    Code
      ray_pivot(rt, "r", "d", "v", quantile)
    Condition
      Error in `ray_pivot()`:
      ! `fun` must be the name of an aggregate: `n`, `sum`, `mean`, `median`, `sd`, `var`, `min`, `max`, `first`, `last`
    Code
      ray_pivot(rt, "r", "d", "v", "mad")
    Condition
      Error in `ray_pivot()`:
      ! `fun` must be the name of an aggregate: `n`, `sum`, `mean`, `median`, `sd`, `var`, `min`, `max`, `first`, `last`
    Code
      ray_pivot(rt, "r", "d", "v", function(x) sum(x))
    Condition
      Error in `ray_pivot()`:
      ! `fun` must be the name of an aggregate: `n`, `sum`, `mean`, `median`, `sd`, `var`, `min`, `max`, `first`, `last`
    Code
      ray_pivot(rt, "r", "d", "v")
    Condition
      Error in `ray_pivot()`:
      ! `fun` is missing
    Code
      ray_pivot(rt, "z", "d", "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! `rows`: there is no column `z`
    Code
      ray_pivot(rt, "r", character(), "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! `cols` must be column names, as strings
    Code
      ray_pivot(rt, NULL, "d", "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! `rows` must be column names, as strings
    Code
      ray_pivot(df, "r", "d", "v", sum)
    Condition
      Error in `ray_pivot()`:
      ! `rt` must be a table from `ray_table()`, or a query

