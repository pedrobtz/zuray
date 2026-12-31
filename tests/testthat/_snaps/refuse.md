# a refusal says what to do

    Code
      ray_table(data.frame(up = c(TRUE, NA, NA)))
    Condition
      Error in `ray_table()`:
      ! column `up` is logical and has 2 missing values (the first in row 2), and the engine's logical type has none; `as.integer()` keeps them
    Code
      ray_table(data.frame(up = NA))
    Condition
      Error in `ray_table()`:
      ! column `up` is logical and has a missing value in row 1, and the engine's logical type has none; `as.integer()` keeps them
    Code
      ray_table(data.frame(sym = c("a", "")))
    Condition
      Error in `ray_table()`:
      ! column `sym` has an empty string in row 2, which the engine cannot tell from NA; `lossy = "null"` stores it as NA
    Code
      ray_table(data.frame(price = c(1, Inf)))
    Condition
      Error in `ray_table()`:
      ! column `price` is infinite in row 2; `lossy = "null"` stores it as NA
    Code
      ray_table(data.frame(day = as.Date("2024-02-29") + 0.5))
    Condition
      Error in `ray_table()`:
      ! column `day` has a part of a day in row 1
    Code
      ray_table(data.frame(day = as.POSIXct(1e+12)))
    Condition
      Error in `ray_table()`:
      ! column `day` is outside the range of the engine's type in row 1
    Code
      ray_table(data.frame(z = 0+1i))
    Condition
      Error in `ray_table()`:
      ! column `z` is of type complex, which has no engine type
    Code
      ray_table(data.frame(x = 1), strings = "x")
    Condition
      Error in `ray_table()`:
      ! `strings` names column `x`, which is not text
    Code
      ray_table(data.frame(x = 1), strings = "y")
    Condition
      Error in `ray_table()`:
      ! `strings`: there is no column `y`
    Code
      ray_table(data.frame(x = 1), lossy = "yes")
    Condition
      Error in `ray_table()`:
      ! `lossy` must be "error" or "null"
    Code
      ray_table(setNames(data.frame(1, 2), c("a", "a")))
    Condition
      Error in `ray_table()`:
      ! two columns are named `a`
    Code
      ray_eval("x", x = "")
    Condition
      Error in `ray_eval()`:
      ! `x` has an empty string in row 1, which the engine cannot tell from NA; use NA instead
    Code
      ray_eval("t", t = data.frame(x = Inf))
    Condition
      Error in `ray_eval()`:
      ! column `x` of `t` is infinite in row 1; `ray_table()` with `lossy = "null"` stores it as NA
    Code
      ray_eval("(+ s 1)", s = 1)
    Condition
      Error in `ray_eval()`:
      ! every value in `...` needs a name; an argument that starts like `src`, such as `s = 1`, is taken for `src` unless that is written out
    Code
      ray_eval("x", sum = 1)
    Condition
      Error in `ray_eval()`:
      ! `sum` already means something in Rayfall; use another name
    Code
      ray_eval("x", a.b = 1)
    Condition
      Error in `ray_eval()`:
      ! Rayfall cannot read `a.b` as a name; use another
    Code
      ray_eval("d", d = data.frame(x = 1), x = 2)
    Condition
      Error in `ray_eval()`:
      ! `x` is also a column of `d`; give the value another name
    Code
      ray_select(ray_table(data.frame(x = 1)), note = "")
    Condition
      Error in `ray_select()`:
      ! column `note` is an empty string, which the engine cannot tell from NA; use NA instead
    Code
      ray_filter(ray_table(data.frame(x = 1)), x < 1 / 0)
    Condition
      Error in `ray_filter()`:
      ! `1/0` is infinite in row 1

