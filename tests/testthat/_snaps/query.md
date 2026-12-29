# ray_select() refuses what gives no column, or two of one name

    Code
      ray_select(rt)
    Condition
      Error in `ray_select()`:
      ! `...` must name at least one column
    Code
      ray_select(rt, z)
    Condition
      Error in `ray_select()`:
      ! there is no column or value `z`
    Code
      ray_select(rt, x + 1L)
    Condition
      Error in `ray_select()`:
      ! a new column needs a name: `name = x + 1L`
    Code
      ray_select(rt, 1L)
    Condition
      Error in `ray_select()`:
      ! a new column needs a name: `name = 1L`
    Code
      ray_select(rt, x, x)
    Condition
      Error in `ray_select()`:
      ! two columns are named `x`
    Code
      ray_select(rt, s = x, s)
    Condition
      Error in `ray_select()`:
      ! two columns are named `s`
    Code
      ray_select(rt, x, )
    Condition
      Error in `ray_select()`:
      ! `...` has an empty argument
    Code
      ray_select(rt, y = s + 1)
    Condition
      Error in `ray_select()`:
      ! `+` takes numbers, and `s` is text
    Code
      ray_filter(rt)
    Condition
      Error in `ray_filter()`:
      ! `expr` must be a condition on the columns
    Code
      ray_filter(rt, )
    Condition
      Error in `ray_filter()`:
      ! `expr` must be a condition on the columns
    Code
      ray_select(1:3, x)
    Condition
      Error in `ray_select()`:
      ! `.rt` must be a table from `ray_table()`, or a query
    Code
      ray_filter(1:3, x)
    Condition
      Error in `ray_filter()`:
      ! `.rt` must be a table from `ray_table()`, or a query

