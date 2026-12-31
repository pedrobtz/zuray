test_that("comparisons of numbers and logicals are R's", {
  values <- edge_values()
  for (x in c("logical", "integer", "double")) {
    for (y in c("logical", "integer", "double")) {
      expect_pairs_like_r(comparisons(), values[[x]], values[[y]])
    }
  }
})

test_that("comparisons of 64-bit integers are zuint's", {
  skip_if_not_installed("zuint")
  values <- edge_values()
  for (y in c("int64", "integer", "logical")) {
    expect_pairs_like_r(comparisons(), values$int64, values[[y]])
  }
  # Next to the largest int64, a double is 2^63 or 1024 less.
  doubles <- c(5, 5.5, -7, 2^53, 2^63, -2^63, 2^63 - 1024, 1e300, -1e300, NA)
  text <- c("9007199254740993", "9007199254740992", "9223372036854775807")
  text <- c(text, "-9223372036854775807", "9223372036854774784", "5", "6", NA)
  df <- data.frame(row = seq_along(text))
  df$x <- zuint::int64(text)
  for (op in comparisons()) {
    calls <- lapply(doubles, function(y) call(op, quote(x), y))
    calls <- c(calls, lapply(doubles, function(y) call(op, y, quote(x))))
    expect_like_r(calls, df)
  }
})

test_that("comparisons of text are R's in the C locale", {
  withr::local_collate("C")
  text <- edge_values()$character
  for (strings in list(NULL, "x", c("x", "y"))) {
    expect_pairs_like_r(comparisons(), text, text, strings = strings)
  }
  # No column has an empty string, which the engine takes for NA.
  calls <- lapply(comparisons(), function(op) call(op, quote(x), ""))
  calls <- c(calls, lapply(comparisons(), function(op) call(op, "", quote(x))))
  for (strings in list(NULL, "x")) {
    expect_like_r(calls, data.frame(x = text), strings = strings)
  }
  odd <- c("\"", "\\", "a\\\"b\\", "line\nbreak", "tab\t", "\r", "';)]}", "\\n")
  expect_pairs_like_r("==", odd, odd)
})

test_that("a factor is equal to its text", {
  f <- edge_values()$factor
  equality <- c("==", "!=")
  expect_pairs_like_r(equality, f, as.character(f))
  df <- all_pairs(f, f)
  expect_like_r(list(quote(x == y), quote(x != y), quote(is.na(x))), df)
  expect_like_r(list(quote(x == y)), df, strings = "x")
})

test_that("comparisons of dates and times are R's", {
  values <- edge_values()
  for (kind in intersect(
    c("Date", "POSIXct", "difftime", "hms"),
    names(values)
  )) {
    expect_pairs_like_r(comparisons(), values[[kind]], values[[kind]])
  }
  # Another unit, another storage, and data.table's class.
  hours <- as.difftime(c(-1.5, 0.5 / 60, 1, NA), units = "hours")
  expect_pairs_like_r(comparisons(), values$difftime, hours)
  days <- as.Date(c(-1L, 0L, 10957L, NA))
  storage.mode(days) <- "integer"
  expect_pairs_like_r(comparisons(), values$Date, days)
})

test_that("zutempo's types compare by their time, which R refuses to do", {
  skip_without_zutempo()
  # `order` is the number of each value in the order of time.
  check <- function(x, order, bound) {
    rt <- ray_table(one_column(x))
    some <- x[c(bound, length(x))]
    bound_value <- x[bound]
    got <- ray_select(
      rt,
      less = x < bound_value,
      equal = x == bound_value,
      more = bound_value <= x,
      among = x %in% some,
      missing = is.na(x),
      same = x == x
    )
    want <- data.frame(
      less = order < order[bound],
      equal = order == order[bound],
      more = order >= order[bound],
      among = is.na(order) | order == order[bound] & !is.na(order),
      missing = is.na(order),
      same = order == order
    )
    expect_identical(ray_collect(got), want)
    sorted <- ray_collect(ray_arrange(
      ray_select(rt, x, i = x < bound_value),
      x
    ))
    expect_identical(sorted$x, x[order(order)])
  }
  check(instants(), c(2, 3, 4, 5, 1, 6, NA), 3)
  types <- column_types()
  check(types$plain_date, c(1, 2, 3, NA), 2)
  check(types$plain_time, c(1, 2, 3, NA), 2)
  check(types$duration, c(3, 1, 2, NA), 3)
  # An instant and a POSIXct are both a time to the nanosecond.
  second <- as.POSIXct("2000-01-01", tz = "UTC")
  got <- ray_select(ray_table(one_column(instants())), e = x >= second)
  want <- c(FALSE, FALSE, FALSE, TRUE, FALSE, TRUE, NA)
  expect_identical(ray_collect(got)$e, want)
})

test_that("`&`, `|` and `!` are R's", {
  values <- edge_values()
  for (y in c("logical", "integer", "double")) {
    expect_pairs_like_r(c("&", "|"), values$logical, values[[y]])
    expect_like_r(list(quote(!x)), data.frame(x = values[[y]]))
  }
  expect_pairs_like_r(c("&", "|"), c(TRUE, FALSE), c(TRUE, FALSE))
  # A logical column without NA is held in another way.
  expect_like_r(list(quote(!x), quote(x)), data.frame(x = c(TRUE, FALSE)))
  skip_if_not_installed("zuint")
  expect_pairs_like_r(c("&", "|"), values$int64, values$logical)
})

test_that("is.na() is R's for every type", {
  values <- c(edge_values(), list(never = c(TRUE, FALSE)))
  for (kind in names(values)) {
    df <- one_column(values[[kind]])
    expect_like_r(list(quote(is.na(x)), quote(!is.na(x))), df)
    expect_like_r(list(quote(is.na(x))), df[0, , drop = FALSE])
  }
  text <- one_column(values$character)
  expect_like_r(list(quote(is.na(x))), text, strings = "x")
  # What is missing in a part can be known in the whole.
  df <- all_pairs(values$logical, values$integer)
  parts <- list(
    quote(is.na(x & y > 0L)),
    quote(is.na(x | y > 0L)),
    quote(is.na(x) | is.na(y)),
    quote(is.na(x == (y > 0L))),
    quote(is.na(!x))
  )
  expect_like_r(parts, df)
})

test_that("%in% is R's for every type", {
  values <- edge_values()
  for (kind in names(values)) {
    x <- values[[kind]]
    df <- one_column(x)
    sets <- list(
      x,
      x[0],
      x[1],
      x[!is.na(x)],
      x[is.na(x)],
      x[c(2, 2, length(x))]
    )
    calls <- lapply(sets, function(set) call("%in%", quote(x), set))
    expect_like_r(calls, df)
    expect_like_r(calls, df[0, , drop = FALSE])
  }
  text <- edge_values()$character
  calls <- list(
    call("%in%", quote(x), c("a", NA, "", "h\u00e9")),
    call("%in%", quote(x), ""),
    call("%in%", quote(x), factor(c("a", "zz"))),
    call("%in%", quote(x), NULL),
    quote(x %in% c("a", "b")),
    quote(!x %in% c("a", NA))
  )
  expect_like_r(calls, one_column(text))
  expect_like_r(calls, one_column(text), strings = "x")
  expect_like_r(calls[1:2], one_column(values$factor))
  # One value, an odd and an even number of them, and many.
  words <- sprintf("word %d longer than twelve", 1:300)
  for (count in c(1, 2, 3, 6, 7, 150)) {
    call <- list(call("%in%", quote(x), words[seq_len(count) * 2]))
    expect_like_r(call, one_column(words))
    expect_like_r(call, one_column(words), strings = "x")
  }
  # NA alone is a logical, and still in the set of any type.
  for (kind in setdiff(names(values), "int64")) {
    expect_like_r(list(quote(x %in% NA)), one_column(values[[kind]]))
  }
})

test_that("%in% takes a set of another type of number", {
  values <- edge_values()
  numbers <- list(
    c(TRUE, NA),
    FALSE,
    c(1L, 7L, NA),
    c(1, 2.5, 7, NaN),
    c(0, 3e9, -2147483648, 0.5),
    c(Inf, -Inf, 1),
    Inf,
    1e300,
    NA
  )
  calls <- lapply(numbers, function(set) call("%in%", quote(x), set))
  for (kind in c("logical", "integer", "double")) {
    expect_like_r(calls, one_column(values[[kind]]))
  }
  skip_if_not_installed("zuint")
  # zuint refuses what is no int64, which no int64 is equal to.
  whole <- list(c(1L, 7L, NA), c(1, 7), c(4294967296, NA))
  calls <- lapply(whole, function(set) call("%in%", quote(x), set))
  expect_like_r(calls, one_column(values$int64))
  rt <- ray_table(one_column(zuint::int64(c("5", "9223372036854775807", NA))))
  found <- function(set) ray_collect(ray_select(rt, e = x %in% set))$e
  expect_identical(found(c(5, 5.5, 2^63, Inf)), c(TRUE, FALSE, FALSE))
  calls <- list(call("%in%", quote(x), zuint::int64(c("7", "4294967296", NA))))
  expect_like_r(calls, one_column(values$integer))
})

test_that("arithmetic on numbers and logicals is R's", {
  values <- edge_values()
  exact <- c("+", "-", "*", "/", "%%", "%/%")
  for (x in c("logical", "integer", "double")) {
    for (y in c("logical", "integer", "double")) {
      expect_pairs_like_r(exact, values[[x]], values[[y]])
      expect_pairs_like_r("^", values[[x]], values[[y]], digits = TRUE)
    }
    expect_like_r(
      list(quote(-x), quote(+x), quote((x))),
      one_column(values[[x]])
    )
  }
  # A quotient that rounding brings up to a whole number.
  tenths <- c(-7, -3, -1, 0.5, 1, 2, 3, 6.2, 7, 10)
  expect_pairs_like_r(c("%%", "%/%"), tenths, c(0.1, 0.2, -0.1, 0.8))
  # So near to zero that adding `y` gives `y`, and a zero with a sign.
  tiny <- c(-1e-20, 1e-20, -1e-300, 1e-300, -0, 0, -2^52, 2^52)
  expect_pairs_like_r(c("%%", "%/%"), tiny, c(1, -1, 3, -3))
  # The last digit too, for the commonest power.
  withr::local_seed(4)
  df <- data.frame(x = stats::rnorm(1000), i = sample(-50000:50000, 1000))
  expect_like_r(list(quote(x^2), quote(i^2), quote(i^2L)), df)
})

test_that("arithmetic on what is the same for all rows has R's type", {
  df <- data.frame(b = c(TRUE, FALSE), i = c(1L, NA))
  one <- list(quote(is.na(b)), quote(!is.na(b)), quote((i > NA)))
  exprs <- lapply(one, function(x) {
    list(
      call("-", x),
      call("+", x),
      call("-", call("-", x)),
      call("+", x, 1L),
      call("*", x, quote(i)),
      call("-", x, x),
      call("%%", x, 2L),
      call("%/%", x, 2L),
      call("/", x, 2L),
      call("^", x, 2)
    )
  })
  for (expr in unlist(exprs)) {
    for (rows in list(1:2, 0L)) {
      rt <- ray_table(df[rows, ])
      got <- ray_collect(do.call(ray_select, list(rt, z = expr)))$z
      want <- eval(expr, df[rows, ])
      expect_identical(got, want, label = deparse(expr))
    }
  }
})

test_that("the exact division that tests compare with is right", {
  # Written by hand, from arithmetic on fractions.
  x <- c(46341, 2147483647, -2147483647, 1e10, 1, -7, 7, -1e-20, 7.5, -7.5)
  y <- c(0.1, 0.1, 0.1, 0.1, 0.1, 0.1, -0.1, 1, 2, 2)
  got <- exact_division(x, y)
  rest <- c(
    3602879701803715 * 2^-55,
    3602875406929103 * 2^-55,
    2147483647 * 2^-54,
    3602859701896397 * 2^-55,
    3602879701896395 * 2^-55,
    7 * 2^-54,
    -7 * 2^-54,
    c(0, 1.5, 0.5)
  )
  times <- c(463409, 21474836469, -21474836470, 99999999999, 9, -70, -70)
  expect_identical(got$rest, rest)
  expect_identical(got$times, c(times, -1, 3, -4))
  expect_identical(
    exact_division(c(1, NA, NaN), c(0, 1, 1))$rest,
    rep(NA_real_, 3)
  )
  expect_identical(
    exact_division(double(), 1),
    list(rest = double(), times = double())
  )
  # Base R's own is as near as its rounding lets it be: a remainder just below
  # `y` can become 0. Where nothing is rounded the two are the same.
  withr::local_seed(5)
  x <- stats::rnorm(5000, sd = 1000)
  y <- stats::rnorm(5000)
  off <- abs(exact_division(x, y)$rest - x %% y)
  expect_true(all(pmin(off, abs(abs(y) - off)) <= 2^-51 * abs(x)))
  x <- sample(-4000:4000, 5000, TRUE) / 8
  y <- sample(c(-40:-1, 1:40), 5000, TRUE) / 8
  expect_identical(exact_division(x, y), list(rest = x %% y, times = x %/% y))
})

test_that("arithmetic on 64-bit integers is zuint's", {
  skip_if_not_installed("zuint")
  values <- edge_values()
  whole <- c("+", "-", "*", "%%", "%/%")
  for (y in c("int64", "integer")) {
    expect_pairs_like_r(c(whole, "/"), values$int64, values[[y]])
  }
  expect_like_r(list(quote(-x), quote(+x)), one_column(values$int64))
  # A whole double from R is one too.
  calls <- lapply(whole, function(op) call(op, quote(x), 7))
  expect_like_r(calls, one_column(values$int64))
  calls <- lapply(whole, function(op) call(op, 7, quote(x)))
  expect_like_r(calls, one_column(values$int64))
})

test_that("an integer result out of range is NA", {
  max <- .Machine$integer.max
  df <- data.frame(
    x = c(max - 1L, max, -max + 1L, -max, 0L),
    one = 1L,
    two = 2L
  )
  got <- ray_table(df) |>
    ray_select(
      up = x + one,
      down = x - one,
      far = x + two,
      twice = x * two,
      up1 = x + 1L,
      back = x + 1L - 1L,
      times = x * x
    ) |>
    ray_collect()
  want <- data.frame(
    up = c(max, NA, -max + 2L, -max + 1L, 1L),
    down = c(max - 2L, max - 1L, -max, NA, -1L),
    far = c(NA, NA, -max + 3L, -max + 2L, 2L),
    twice = c(NA, NA, NA, NA, 0L),
    up1 = c(max, NA, -max + 2L, -max + 1L, 1L),
    back = c(max - 1L, NA, -max + 1L, -max, 0L),
    times = c(NA, NA, NA, NA, 0L)
  )
  expect_identical(got, want)
  root <- data.frame(x = c(46340L, 46341L, 65536L))
  got <- ray_collect(ray_select(ray_table(root), square = x * x))
  expect_identical(got$square, c(2147395600L, NA, NA))

  skip_if_not_installed("zuint")
  # 3037000499 is the last whole number whose square fits.
  big <- c(
    "9223372036854775806",
    "9223372036854775807",
    "3037000499",
    "3037000500"
  )
  df <- data.frame(row = 1:4)
  df$x <- zuint::int64(big)
  got <- ray_table(df) |>
    ray_select(
      up = x + 1L,
      far = x + 2,
      down = -x - 1L,
      lost = -x - 2,
      sq = x * x
    ) |>
    ray_collect()
  got <- lapply(got, as.character)
  expect_identical(got$up, c(big[2], NA, "3037000500", "3037000501"))
  expect_identical(got$far, c(NA, NA, "3037000501", "3037000502"))
  negative <- c("-9223372036854775807", NA, "-3037000500", "-3037000501")
  expect_identical(got$down, negative)
  expect_identical(got$lost, c(NA, NA, "-3037000501", "-3037000502"))
  expect_identical(got$sq, c(NA, NA, "9223372030926249001", NA))
})

test_that("random nested expressions are R's", {
  withr::local_seed(20261229)
  withr::local_collate("C")
  n <- 200
  some <- function(x) sample(c(x, NA), n, replace = TRUE)
  max <- .Machine$integer.max
  df <- data.frame(
    i = some(c(-3:3, 7L, 46341L, max, -max)),
    j = some(-20:20),
    x = some(c(-2.5, 0, 0.1, 1, 3, 1e6)),
    y = round(stats::rnorm(n), 3),
    l = some(c(TRUE, FALSE)),
    m = sample(c(TRUE, FALSE), n, replace = TRUE),
    s = some(c("a", "b", "B", "\u20ac"))
  )
  for (batch in 1:20) {
    exprs <- lapply(
      rep(c("number", "logical"), each = 5),
      random_expr,
      depth = 4
    )
    expect_like_r(exprs, df)
    # With no rows, and with so many that the engine splits them up.
    if (batch <= 4) {
      expect_like_r(exprs, df[0, ])
      expect_like_r(exprs, df[sample(n, 70000, replace = TRUE), ])
    }
  }
})

test_that("large tables, which the engine splits up, give the same answers", {
  withr::local_seed(6)
  withr::local_collate("C")
  n <- 300000
  max <- .Machine$integer.max
  df <- data.frame(
    i = sample(c(-max, -1L, 0L, 1L, max, NA), n, replace = TRUE),
    x = sample(c(-1.5, 0, -0, 2.5, NA), n, replace = TRUE),
    s = sample(c("a", "B", "b", NA), n, replace = TRUE),
    l = sample(c(TRUE, FALSE, NA), n, replace = TRUE)
  )
  exprs <- list(
    quote(i + i),
    quote(i * 2L - 1L),
    quote(x %/% 0.7),
    quote(i / x),
    quote(x < 1 & i >= 0L),
    quote(!(s == "a" | l)),
    quote(s > "B"),
    quote(s %in% c("b", NA)),
    quote(i %in% c(1L, NA)),
    quote(x == 0),
    quote(x %in% c(0, 7)),
    quote(is.na(x) | l),
    quote(x != i)
  )
  expect_like_r(exprs, df)
  # Sets that are large too.
  n <- unless_torture(100000, 2000)
  i <- sample(1e6L, n)
  df <- data.frame(i = i, x = i / 7, s = paste0("k", i), day = .Date(i))
  some <- i[seq(1, n, by = 3)]
  sets <- list(i = some, x = some / 7, s = paste0("k", some), day = .Date(some))
  calls <- Map(
    function(x, set) call("%in%", as.name(x), set),
    names(sets),
    sets
  )
  expect_like_r(unname(calls), df)
  got <- ray_table(df[c("i", "x")]) |>
    ray_filter(x > 0) |>
    ray_select(i, up = i + 1L) |>
    ray_collect()
  kept <- df$i[which(df$x > 0)]
  expect_identical(got$i, kept)
  expect_identical(got$up, suppressWarnings(kept + 1L))
})

test_that("a number is written so that the engine reads the same one", {
  withr::local_seed(15)
  size <- 10^stats::runif(unless_torture(20000, 500), -8, 16)
  x <- c(size, -size)
  x <- c(x, signif(x, sample(15, length(x), replace = TRUE)))
  x <- c(x, 0, 0.1, 1e-7, 1e15)
  text <- lapply(x, double_literal)
  written <- vapply(text, is.character, NA)
  # Short ones are in the text, and long ones are values.
  expect_gt(mean(written), 0.4)
  text <- unlist(text[written])
  part <- seq_along(text) %/% 5000
  got <- lapply(split(text, part), function(text) {
    ray_eval(paste0("[", paste(text, collapse = " "), "]"))
  })
  expect_identical(unlist(got, use.names = FALSE), x[written])
  # A value that is no literal goes in beside the text.
  df <- data.frame(x = c(1 / 3, 1e-300, 1e300, 0.1 + 0.2, 0.3))
  calls <- lapply(df$x, function(value) call("==", quote(x), value))
  expect_like_r(calls, df)
})

test_that("a name that is no column is the caller's value of now", {
  rt <- ray_table(data.frame(x = 1:5, limit2 = 5:1))
  limit <- 3
  q <- ray_filter(rt, x > limit)
  limit <- 0
  expect_identical(ray_collect(q)$x, 4:5)
  above <- function(rt) {
    limit <- 4L
    ray_filter(rt, x >= limit)
  }
  expect_identical(ray_collect(above(rt))$x, 4:5)
  # A column comes before a variable.
  limit2 <- 100
  expect_identical(ray_collect(ray_filter(rt, limit2 > 3))$x, 1:2)
  sum <- 2L
  expect_identical(ray_collect(ray_filter(rt, x < sum))$x, 1L)
  wanted <- c(b = 2L, a = 9L)
  expect_identical(ray_collect(ray_filter(rt, x %in% wanted))$x, 2L)
  # What needs no column is R's to compute.
  expect_identical(
    ray_collect(ray_filter(rt, x %in% 2:3 | x == -(-5)))$x,
    c(2:3, 5L)
  )
  day <- as.POSIXct("2026-01-05", tz = "UTC")
  times <- ray_table(data.frame(at = day + c(0, 60, 120)))
  expect_identical(ray_collect(ray_filter(times, at > day + 60))$at, day + 120)
})

test_that("a wrong expression is an error that names what is wrong", {
  df <- data.frame(x = 1:2, y = c(0.5, 1), s = c("a", "b"), l = c(TRUE, FALSE))
  df$f <- factor(df$s)
  df$day <- as.Date("2026-01-05") + 0:1
  df$at <- as.POSIXct("2026-01-05", tz = "UTC") + 0:1
  rt <- ray_table(df)
  two <- 1:2
  level <- factor("b")
  message_of <- function(expr) {
    call <- as.call(list(quote(ray_filter), quote(rt), substitute(expr)))
    error <- expect_error(
      eval(call, parent.frame()),
      class = "zuray_argument_error"
    )
    expect_identical(conditionCall(error), call)
    writeLines(conditionMessage(error))
  }
  expect_snapshot({
    message_of(z > 1)
    message_of(mean > 1)
    message_of(startsWith(s, "a"))
    message_of(x > sum(x))
    message_of(base::abs(x) > 1)
    message_of((function(x) x)(x))
    message_of(day >= as.Date("2026-01-05"))
    message_of(s > 1)
    message_of(l == s)
    message_of(day == at)
    message_of(day == "2026-01-05")
    message_of(f < "b")
    message_of(s < level)
    message_of(day + 1 == day)
    message_of(-s == "a")
    message_of(!s)
    message_of(x & day)
    message_of(x == two)
    message_of(x == two[1])
    message_of(x %in% y)
    message_of(1 %in% x)
    message_of(x %in% "a")
    message_of(x %in% c(x, 1))
    message_of(x == x:3)
    message_of(x)
    message_of("a")
    message_of(is.na(x, y))
    message_of(x %in% c(1, ))
    message_of(`&`(l))
    message_of("a" + 1 == x)
    message_of(x + 1L)
  })
  # A snapshot writes these calls in another way.
  expect_error(ray_filter(rt, `!`(l, l)), class = "zuray_argument_error")
  expect_error(ray_filter(rt, `-`(x, x, x)), class = "zuray_argument_error")
  # A type that R has nothing for, as a file can have.
  column <- list(name = "x", id = "c1", type = "GUID", template = NULL)
  scope <- new_scope(list(column), environment(), NULL)
  error <- expect_error(
    translate(quote(x == 1), scope),
    class = "zuray_argument_error"
  )
  expect_match(conditionMessage(error), "`x`.*GUID")
})

test_that("a value that the engine cannot hold is refused", {
  rt <- ray_table(data.frame(x = c(1, 2), s = c("a", "b")))
  times <- ray_table(data.frame(at = as.POSIXct("2026-01-05", tz = "UTC")))
  far <- as.POSIXct("3000-01-01", tz = "UTC")
  bad <- "\xff"
  Encoding(bad) <- "UTF-8"
  expect_error(ray_filter(rt, x < Inf), class = "zuray_value_error")
  expect_error(ray_filter(rt, x < 1 / 0), class = "zuray_value_error")
  expect_error(ray_filter(times, at < far), class = "zuray_value_error")
  expect_error(ray_filter(times, at %in% far), class = "zuray_value_error")
  expect_error(ray_filter(rt, s == bad), class = "zuray_value_error")
  expect_error(ray_filter(rt, s %in% bad), class = "zuray_value_error")
  expect_error(ray_filter(rt, x == 1i), class = "zuray_value_error")
  expect_error(ray_filter(rt, x == NULL), class = "zuray_error")
  expect_error(ray_filter(rt, x == list(1)), class = "zuray_error")
  frame <- data.frame(a = 1)
  expect_error(ray_filter(rt, x == frame), class = "zuray_error")
  expect_error(ray_filter(rt, x %in% rt), class = "zuray_error")
})

test_that("64-bit integers mix with a double only where the answer is exact", {
  skip_if_not_installed("zuint")
  df <- data.frame(y = c(1, 2.5))
  df$x <- zuint::int64(c("1", "9007199254740993"))
  rt <- ray_table(df)
  expect_error(ray_filter(rt, x > y), class = "zuray_argument_error")
  expect_error(ray_filter(rt, y == x), class = "zuray_argument_error")
  wide <- df$x
  expect_error(ray_filter(rt, y %in% wide), class = "zuray_argument_error")
  expect_error(ray_select(rt, z = x + y), class = "zuray_argument_error")
  expect_error(ray_select(rt, z = x * 0.5), class = "zuray_argument_error")
  expect_error(ray_select(rt, z = x + 1e19), class = "zuray_argument_error")
  expect_error(ray_select(rt, z = x^2), class = "zuray_argument_error")
  got <- ray_collect(ray_select(rt, a = x / 1 + y, b = x == 9007199254740992))
  expect_identical(got$a, c(2, 9007199254740992 + 2.5))
  expect_identical(got$b, c(FALSE, FALSE))
})

test_that("a rebound function of the engine is an error that names it", {
  rebound <- function(name) {
    in_process(
      function(name) {
        df <- data.frame(g = c("a", "a", "b"), x = c(1, NA, 3), i = 1:3)
        rt <- ray_table(df)
        # `sum` is called for whether there was an NA, and `first` is only named.
        queries <- list(
          `<` = ray_filter(rt, x < 2 & !is.na(x)),
          sum = ray_group(rt, NULL, x = mean(x)),
          `inner-join` = ray_join(rt, ray_select(rt, g), "g"),
          first = ray_pivot(rt, "x", "g", "x", max),
          `asof-join` = ray_asof_join(rt, ray_select(rt, i), NULL, "i"),
          `window-join1` = ray_window_join(
            rt,
            rt,
            NULL,
            "i",
            c(0, 0),
            m = sd(x)
          )
        )
        queries$window <- queries[["window-join1"]]
        queries$xasc <- queries$deltas <- queries[["asof-join"]]
        queries$select <- queries[["<"]]
        queries[["nil?"]] <- queries[["<"]]
        q <- queries[[name]]
        before <- nrow(ray_collect(q))
        ray_eval(sprintf("(set %s count)", name))
        list(before, tryCatch(ray_collect(q), error = identity))
      },
      list(name)
    )
  }
  rows <- c(
    `<` = 1,
    select = 1,
    `nil?` = 1,
    sum = 1,
    `inner-join` = 5,
    first = 3,
    `asof-join` = 3,
    xasc = 3,
    deltas = 3,
    `window-join1` = 3,
    window = 3
  )
  for (name in names(rows)) {
    got <- rebound(name)
    expect_equal(got[[1]], rows[[name]])
    expect_s3_class(got[[2]], "zuray_engine_error")
    label <- sprintf("`%s`", name)
    expect_match(conditionMessage(got[[2]]), label, fixed = TRUE)
  }
})

test_that("the settings of the session change nothing", {
  code <- function() {
    options(OutDec = ",", scipen = -5, digits = 3)
    df <- data.frame(
      x = c(0.1, 1234567.891, NA, 1e5),
      i = c(1L, 100000L, NA, 7L)
    )
    df$s <- c("\u20ac", "a", NA, "B")
    df$at <- as.POSIXct(c(0.25, 1767605401.123456, NA, 3), tz = "UTC")
    limit <- 1234567.891
    first <- df$at[2]
    rt <- ray_table(df)
    q <- ray_filter(rt, x >= limit | i == 100000L | s == "\u20ac" | at < first)
    q <- ray_select(q, x, s, at, y = x + 1234567.891, up = i + 100000L)
    q <- ray_arrange(q, desc(s))
    text <- ray_explain(q)
    value <- sub(
      "^; v1 = ",
      "",
      grep("^; v1", strsplit(text, "\n")[[1]], value = TRUE)
    )
    ran <- ray_eval(text, t = rt, v1 = eval(parse(text = value)))
    list(ray_collect(q), unname(as.list(ran))[4:5])
  }
  got <- in_process(code, list(), env = c(LC_ALL = "C"))
  expect_identical(got[[1]]$s, c("\u20ac", "a", "B"))
  expect_identical(got[[1]]$x, c(0.1, 1234567.891, 1e5))
  expect_identical(got[[1]]$y, c(0.1, 1234567.891, 1e5) + 1234567.891)
  expect_identical(got[[1]]$up, c(100001L, 200000L, 100007L))
  expect_identical(got[[2]], unname(as.list(got[[1]]))[4:5])
})

test_that("numbers are written with a point where the locale has a comma (#54)", {
  # R warns that this category is best left alone, and people set it.
  set <- function(to) suppressWarnings(Sys.setlocale("LC_NUMERIC", to))
  old <- Sys.getlocale("LC_NUMERIC")
  withr::defer(set(old))
  comma <- function(to) nzchar(set(to)) && sprintf("%.1f", 0.5) == "0,5"
  known <- c("de_DE.UTF-8", "fr_FR.UTF-8", "fr_FR", "German_Germany.1252")
  rt <- ray_table(data.frame(i = 1:4, x = c(1, 1.5, 0.1 + 0.2, 0.3)))
  value <- c(0.1 + 0.2, 1.5)
  run <- function() {
    list(
      ray_collect(ray_filter(rt, x > 1.25)),
      ray_collect(ray_select(rt, y = x * 0.5, z = x == 0.1 + 0.2)),
      ray_collect(ray_pivot(rt, "i", "x", "i", "last")),
      ray_explain(ray_filter(rt, x > 1.25 | x %in% value)),
      as.data.frame(ray_eval("(select {from: t where: (> x 1.25)})", t = rt))
    )
  }
  set("C")
  want <- run()
  expect_identical(want[[1]], data.frame(i = 2L, x = 1.5))
  expect_named(
    want[[3]],
    c("i", "0.29999999999999999", "0.30000000000000004", "1", "1.5")
  )
  expect_match(want[[4]], "I(c(0.30000000000000004, 1.5))", fixed = TRUE)
  if (!any(vapply(known, comma, NA))) {
    skip("no locale with a decimal comma here")
  }
  here <- Sys.getlocale("LC_NUMERIC")
  expect_no_warning(got <- run())
  expect_identical(got, want)
  # It is as it was.
  expect_identical(Sys.getlocale("LC_NUMERIC"), here)
})

test_that("points where a verb differs from R are as documented (#55)", {
  rt <- ray_table(data.frame(
    x = 1:3,
    d = as.difftime(c(1, 60, 120), units = "mins")
  ))
  limit <- 1L
  outer <- function(rt, ...) {
    limit <- 2L
    ray_select(rt, x, ...)
  }
  expect_identical(
    ray_collect(outer(rt, up = x > limit))$up,
    c(FALSE, FALSE, TRUE)
  )
  hours <- as.difftime(1:2, units = "hours")
  expect_identical(ray_collect(ray_filter(rt, d %in% hours))$x, 2:3)
  one <- hours[1]
  expect_identical(ray_collect(ray_filter(rt, d == one))$x, 2L)
  # Half of a sum that is out of range.
  big <- ray_table(data.frame(x = .Machine$double.xmax * c(1, 0.9)))
  got <- ray_collect(ray_group(big, NULL, m = median(x), high = max(x)))
  expect_identical(got, data.frame(m = NA_real_, high = .Machine$double.xmax))
})
