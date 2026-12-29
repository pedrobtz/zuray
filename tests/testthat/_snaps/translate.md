# a wrong expression is an error that names what is wrong

    Code
      message_of(z > 1)
    Output
      there is no column or value `z`
    Code
      message_of(mean > 1)
    Output
      there is no column or value `mean`
    Code
      message_of(startsWith(s, "a"))
    Output
      `startsWith()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      message_of(x > sum(x))
    Output
      `sum()` gives one value for many rows, which this verb does not take
    Code
      message_of(base::abs(x) > 1)
    Output
      `base::abs` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      message_of((function(x) x)(x))
    Output
      `(function(x) x)` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      message_of(day >= as.Date("2026-01-05"))
    Output
      `as.Date()` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      message_of(s > 1)
    Output
      `>` does not take text and a double: `s`, `1`
    Code
      message_of(l == s)
    Output
      `==` does not take logical and text: `l`, `s`
    Code
      message_of(day == at)
    Output
      `==` does not take a date and a date-time: `day`, `at`
    Code
      message_of(day == "2026-01-05")
    Output
      `==` does not take a date and text: `day`, `"2026-01-05"`
    Code
      message_of(f < "b")
    Output
      `<` has no meaning for the factor `f`
    Code
      message_of(s < level)
    Output
      `<` has no meaning for the factor `level`
    Code
      message_of(day + 1 == day)
    Output
      `+` takes numbers, and `day` is a date
    Code
      message_of(-s == "a")
    Output
      `-` takes numbers, and `s` is text
    Code
      message_of(!s)
    Output
      `!` takes no text: `s`
    Code
      message_of(x & day)
    Output
      `&` takes no date: `day`
    Code
      message_of(x == two)
    Output
      `two` has 2 values, where one is needed
    Code
      message_of(x == two[1])
    Output
      `[` has no translation to Rayfall; if it needs no column, compute it before the query and use its name
    Code
      message_of(x %in% y)
    Output
      `%in%` takes a column on the left and values from R on the right: `y`
    Code
      message_of(1 %in% x)
    Output
      `%in%` takes a column on the left and values from R on the right: `x`
    Code
      message_of(x %in% "a")
    Output
      `%in%` does not take an integer and text: `x`, `"a"`
    Code
      message_of(x %in% c(x, 1))
    Output
      `c()` takes values from R, not columns
    Code
      message_of(x == x:3)
    Output
      `:` takes values from R, not columns
    Code
      message_of(x)
    Output
      the condition must be logical, and `x` is an integer
    Code
      message_of("a")
    Output
      the condition must be logical, and `"a"` is text
    Code
      message_of(is.na(x, y))
    Output
      `is.na()` takes one argument, not 2
    Code
      message_of(x %in% c(1, ))
    Output
      `c()` has an empty argument
    Code
      message_of(`&`(l))
    Output
      `&` takes 2 arguments, not 1
    Code
      message_of("a" + 1 == x)
    Output
      `+`: non-numeric argument to binary operator
    Code
      message_of(x + 1L)
    Output
      the condition must be logical, and `x + 1L` is an integer

