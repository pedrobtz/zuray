# a join that is refused says which types it cannot compare

    Code
      ray_eval("(asof-join [k at] a b)", a = a, b = b)
    Condition
      Error in `ray_eval()`:
      ! asof-join: a time of type DATE on the left and TIMESTAMP on the right cannot be compared [type]
    Code
      ray_eval("(window-join [k at] (list (at a 'at) (at a 'at)) a b {n: (count v)})",
        a = a, b = b)
    Condition
      Error in `ray_eval()`:
      ! window-join: intervals must be of the time key's type, TIMESTAMP, in the right table [type]

# a window join refuses what it would leave out or give as null

    Code
      run("{n: (count v) mean2: (avg (* v v))}")
    Condition
      Error in `ray_eval()`:
      ! window-join: `mean2` must be (op column), not another expression [nyi]
    Code
      run("{mid: (med v)}")
    Condition
      Error in `ray_eval()`:
      ! window-join: unsupported aggregation op in `mid` [domain]
    Code
      run("(sum v)")
    Condition
      Error in `ray_eval()`:
      ! window-join: aggregates must be a dictionary, {name: (op column)} [type]

