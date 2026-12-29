# an error carries the engine's message

    Code
      ray_eval("(+ 1 'a)")
    Condition
      Error in `ray_eval()`:
      ! cannot add i64 and sym [type]
    Code
      ray_eval("zt_no_such_name")
    Condition
      Error in `ray_eval()`:
      ! 'zt_no_such_name' undefined [name]
    Code
      ray_eval("(raise 'zt)")
    Condition
      Error in `ray_eval()`:
      ! the query failed [domain]

