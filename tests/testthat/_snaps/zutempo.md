# a refusal of zutempo's times says what to do

    Code
      ray_table(data.frame(x = zutempo::duration(c("PT1H", "P1M"))))
    Condition
      Error in `ray_table()`:
      ! column `x` has years, months or weeks in row 2, which have no fixed length; `temporal_round()` with `largest_unit = "day"` and `relative_to` turns them into days
    Code
      ray_table(data.frame(x = zutempo::duration(hours = 3e+06)))
    Condition
      Error in `ray_table()`:
      ! column `x` is outside the range of the engine's type in row 1
    Code
      ray_table(data.frame(x = zutempo::plain_time("12:00:00.0005")))
    Condition
      Error in `ray_table()`:
      ! column `x` has a part of a millisecond in row 1
    Code
      ray_table(data.frame(x = zutempo::instant("2300-01-01T00:00Z")))
    Condition
      Error in `ray_table()`:
      ! column `x` is outside the range of the engine's type in row 1
    Code
      ray_table(data.frame(x = zutempo::zoned_date_time(
        "2026-03-07T12:00[America/New_York]")))
    Condition
      Error in `ray_table()`:
      ! column `x` is a zoned_date_time, and the engine has no time zones; `temporal_to_instant()` keeps the moment
    Code
      ray_table(data.frame(x = zutempo::plain_date_time("2026-03-07T12:00")))
    Condition
      Error in `ray_table()`:
      ! column `x` is a plain_date_time, which is no moment without a time zone; make it a zoned_date_time and then an instant
    Code
      ray_table(data.frame(x = zutempo::plain_year_month("2026-03")))
    Condition
      Error in `ray_table()`:
      ! column `x` has the class "zutempo_plain_year_month", which has no engine type; convert it first
    Code
      ray_table(data.frame(x = structure(0+1i, class = "zutempo_plain_date")))
    Condition
      Error in `ray_table()`:
      ! column `x` is not a valid zutempo_plain_date
    Code
      ray_eval("(as 'TIME [0 -1])", times = "zutempo")
    Condition
      Error in `ray_eval()`:
      ! the result has a time in row 2 that zutempo's plain_time cannot hold
    Code
      ray_eval("(as 'DATE 2147483647)", times = "zutempo")
    Condition
      Error in `ray_eval()`:
      ! the result has a date in row 1 that zutempo's plain_date cannot hold
    Code
      ray_eval("(sum times)", times = c(1, 2))
    Condition
      Error in `ray_eval()`:
      ! `times` must be NULL or "zutempo"; a value for the text needs another name
    Code
      as.data.frame(ray_table(data.frame(x = 1)), times = "base")
    Condition
      Error in `as.data.frame.zuray_table()`:
      ! `times` must be NULL or "zutempo"

