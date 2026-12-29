# a wrong key is an error that names it

    Code
      ray_arrange(rt)
    Condition
      Error in `ray_arrange()`:
      ! `...` must have at least one key to sort by
    Code
      ray_arrange(rt, z)
    Condition
      Error in `ray_arrange()`:
      ! there is no column or value `z`
    Code
      ray_arrange(rt, 1)
    Condition
      Error in `ray_arrange()`:
      ! `1` is the same for all rows; sort by a column
    Code
      ray_arrange(rt, k = x)
    Condition
      Error in `ray_arrange()`:
      ! a key to sort by takes no name: `k`
    Code
      ray_arrange(rt, r = x)
    Condition
      Error in `ray_arrange()`:
      ! a key to sort by takes no name: `r`
    Code
      ray_arrange(rt, x, )
    Condition
      Error in `ray_arrange()`:
      ! `...` has an empty argument
    Code
      ray_arrange(rt, desc(x, s))
    Condition
      Error in `ray_arrange()`:
      ! `desc()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      ray_arrange(rt, rev(x))
    Condition
      Error in `ray_arrange()`:
      ! `rev()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      ray_arrange(rt, -s)
    Condition
      Error in `ray_arrange()`:
      ! `-` takes numbers, and `s` is text
    Code
      ray_arrange(data.frame(x = 1), x)
    Condition
      Error in `ray_arrange()`:
      ! `.rt` must be a table from `ray_table()`, or a query

