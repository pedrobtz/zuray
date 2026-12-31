test_that("a window join is data.table's non-equi join, on 1 and 2 threads", {
  skip_if_not_installed("data.table")
  skip_if_not_installed("bit64")
  skip_if_not_installed("hms")
  withr::local_seed(13)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  big <- .Machine$integer.max
  tables <- function(n, m, times, ids) {
    some <- function(x, n) x[sample(length(x), n, replace = TRUE)]
    a <- data.frame(sym = some(ids, n), venue = some(c(1:2, NA), n))
    a$at <- some(times, n)
    b <- data.frame(sym = some(ids, m), venue = some(c(1:2, NA), m))
    b$at <- some(times, m)
    b$i <- some(c(3L, -1L, big, 0L, 7L, NA), m)
    b$ends <- some(c(-big, 0L, big, NA), m) # their mean is all rounding
    b$x <- some(c(0.1, 1 / 3, -0, 1e10, -2.5, NA), m)
    b$l <- some(c(TRUE, FALSE, NA), m)
    b$s <- some(c("b", "B", "h\u00e9", "longer than twelve bytes", NA), m)
    b$t <- some(c("b", "longer than twelve bytes", "longer ones", NA), m)
    b$f <- factor(some(c("lo", "hi", NA), m), levels = c("lo", "mid", "hi"))
    b$day <- some(as.Date("2026-01-05") + c(3, 0, NA), m)
    b$then <- some(start + c(60.5, 0, 0.25, NA), m)
    b$mins <- as.difftime(some(c(1.5, -90, 60, NA), m), units = "mins")
    b$whole_day <- .Date(some(c(20458L, 20455L, NA), m))
    b$whole_then <- .POSIXct(some(c(1767605401L, 1767605400L, NA), m), "UTC")
    b$whole_mins <- as.difftime(some(c(3L, -90L, 60L, NA), m), units = "mins")
    b$tod <- hms::hms(some(c(3600.5, 0, 60, NA), m))
    list(a = a, b = b)
  }
  kinds <- c(
    c(i = "number", x = "number", l = "number", s = "text", t = "text"),
    c(ends = "whole", f = "label", day = "day", then = "moment", mins = "span"),
    c(whole_day = "day", whole_then = "moment", whole_mins = "span"),
    c(tod = "time", b = "number")
  )
  with_wide <- function(two) {
    text <- c("9007199254740993", "-5", "9007199254740992", NA)
    two$b$b <- int64(text)[sample(4, nrow(two$b), replace = TRUE)]
    two
  }
  syms <- c("AAA", "BBB", NA)
  steps <- c(0:20, NA)
  # Many times are at a window's end, and some windows have no rows.
  two <- with_wide(tables(40, 60, start + steps / 4, syms))
  check <- function(on, window, ends) {
    expect_window_like_dt(two$a, two$b, on, "at", window, ends, kinds, "t")
  }
  check("sym", secs(-0.5, 0.25), c(-0.5, 0.25))
  check(character(), secs(0.25, 0.25), c(0.25, 0.25))
  ray_set_threads(2)
  check(c("venue", "sym"), secs(-1, 0), c(-1, 0))
  # Enough rows for the engine to use both of them.
  n <- unless_torture(2100, 100)
  two <- with_wide(tables(n, 1000, start + 1:2000 / 4, c(1:3, NA)))
  check("sym", secs(-2, 1), c(-2, 1))
  # No rows on one side, and no key that matches.
  for (rows in list(c(0, 9), c(9, 0))) {
    two <- with_wide(tables(rows[1], rows[2], start + steps / 4, syms))
    check("sym", secs(-1, 0), c(-1, 0))
  }
  two <- with_wide(tables(9, 9, start + steps / 4, syms))
  two$a$sym <- "CCC"
  check("sym", secs(-9, 9), c(-9, 9))
})

test_that("a window works on every type of time", {
  skip_if_not_installed("data.table")
  skip_if_not_installed("bit64")
  withr::local_seed(14)
  steps <- c(-4:12, NA)
  days <- as.Date("2026-01-05") + steps
  hours <- function(...) as.difftime(c(...), units = "hours")
  cases <- list(
    list(days, c(-2L, 1L), c(-2, 1)),
    list(days, as.difftime(c(-1, 1), units = "weeks"), c(-7, 7)),
    # A part of a day reaches no other day.
    list(days, hours(-47, 25), c(-1, 1)),
    list(as.difftime(steps, units = "mins"), secs(-60, 90), c(-60, 90)),
    list(steps, c(-3, 0), c(-3, 0)),
    list(steps, c(-2.5, 1.5), c(-2, 1))
  )
  if (requireNamespace("hms", quietly = TRUE)) {
    times <- hms::hms(steps / 1000)
    cases <- c(
      cases,
      list(list(times, secs(-0.0029, 0.0019), c(-0.002, 0.001)))
    )
  }
  if (requireNamespace("zuint", quietly = TRUE)) {
    digits <- sprintf("90071992547409%02d", 90 + 0:9)
    times <- zuint::int64(c("-9223372036854775800", digits, NA))
    ends <- zuint::int64(c("-3", "1"))
    cases <- c(cases, list(list(times, ends, c(-3L, 1L))))
    cases <- c(cases, list(list(times, c(-3, 1), c(-3L, 1L))))
  }
  for (case in cases) {
    pick <- function(n) case[[1]][sample(length(case[[1]]), n, replace = TRUE)]
    a <- data.frame(k = sample(1:2, 25, replace = TRUE), at = pick(25))
    b <- data.frame(k = sample(1:2, 40, replace = TRUE), at = pick(40))
    b$v <- 2^(1:40 %% 30) # a sum tells which rows were in it
    # hms has no exact thousandths, so these compare to within one.
    slack <- if (inherits(case[[1]], "hms")) c(-1e-5, 1e-5) else 0
    ends <- case[[3]] + slack
    expect_window_like_dt(a, b, "k", "at", case[[2]], ends, c(v = "span"))
  }
})

test_that("both ends of a window are in it, to the nanosecond", {
  skip_without_zutempo()
  at <- "2026-01-05T09:30:01Z"
  text <- sprintf(
    "2026-01-05T09:30:%sZ",
    c("00.899999999", "00.9", "00.900000001", "01", "01.199999999")
  )
  text <- c(text, "2026-01-05T09:30:01.2Z", "2026-01-05T09:30:01.200000001Z")
  quotes <- data.frame(sym = "a", n = 2^(0:6))
  quotes$at <- zutempo::instant(text)
  trades <- data.frame(sym = "a")
  trades$at <- zutempo::instant(at)
  rows_in <- function(window) {
    q <- ray_window_join(
      ray_table(trades),
      ray_table(quotes),
      .on = "sym",
      .by_time = "at",
      .window = window,
      rows = sum(n)
    )
    which(bitwAnd(as.integer(ray_collect(q)$rows), 2^(0:6)) > 0)
  }
  expect_identical(rows_in(zutempo::duration(c("-PT0.1S", "PT0.2S"))), 2:6)
  expect_identical(rows_in(secs(-0.1, 0.2)), 2:6)
  narrow <- zutempo::duration(c("-PT0.099999999S", "PT0.199999999S"))
  expect_identical(rows_in(narrow), 3:5)
  wide <- zutempo::duration(c("-PT0.100000001S", "PT0.200000001S"))
  expect_identical(rows_in(wide), 1:7)
  # An end at the row itself, and a window of one moment.
  expect_identical(rows_in(secs(0, 0)), 4L)
  expect_identical(rows_in(secs(-0.1, 0)), 2:4)
  expect_identical(rows_in(zutempo::duration(c("PT0.2S", "PT0.2S"))), 6L)
  # Both ends on one side, and a window with nothing in it.
  after <- zutempo::duration(c("PT0.000000001S", "PT0.2S"))
  expect_identical(rows_in(after), 5:6)
  expect_identical(rows_in(zutempo::duration(c("-PT9S", "-PT8S"))), integer())
})

test_that("a window's width is exact where a double is not", {
  skip_without_zutempo()
  # 200 years and a nanosecond: a double is up to 512 ns off.
  far <- "PT1753200H0.000000001S"
  quotes <- data.frame(n = 1:3)
  quotes$at <- zutempo::instant(c(
    "1826-01-05T00:00:00Z",
    "1826-01-05T00:00:00.000000001Z",
    "1826-01-05T00:00:00.000000002Z"
  ))
  start <- zutempo::instant("1826-01-05T00:00:00.000000002Z")
  trades <- data.frame(id = 1L)
  trades$at <- zutempo::temporal_add(start, zutempo::duration(far))
  window <- zutempo::duration(c(paste0("-", far), "PT0S"))
  q <- ray_window_join(
    ray_table(trades),
    ray_table(quotes),
    NULL,
    "at",
    window,
    first = first(n)
  )
  expect_identical(ray_collect(q)$first, 3L)
})

test_that("a window that reaches past the engine's times ends there", {
  days <- function(...) as.difftime(c(...), units = "days")
  at <- as.POSIXct(c("1708-01-01", "2026-01-05", "2291-12-31", NA), tz = "UTC")
  rt <- ray_table(data.frame(id = 1:4, at = at))
  ids <- ray_select(rt, at, other = id)
  sums <- function(rt, window) {
    q <- ray_window_join(rt, ids, NULL, "at", window, s = sum(2^other), n = n())
    unname(as.list(ray_collect(q)[c("s", "n")]))
  }
  most <- 106751 # days, all that a duration can be
  expect_identical(
    sums(rt, days(-most, most)),
    list(c(2, 12, 12, 0), c(1L, 2L, 2L, 0L))
  )
  expect_identical(
    sums(rt, days(-most, 0)),
    list(c(2, 4, 12, 0), c(1L, 1L, 2L, 0L))
  )
  expect_identical(
    sums(rt, days(1, most)),
    list(c(0, 8, 0, 0), c(0L, 1L, 0L, 0L))
  )
  expect_identical(
    sums(rt, days(-most, -1)),
    list(c(0, 0, 4, 0), c(0L, 0L, 1L, 0L))
  )
  # The very ends. A time of NA is just below the lowest.
  wide <- int64(c("-9223372036854775807", "0", "9223372036854775807", NA))
  ids <- ray_table(structure(
    list(at = wide, other = 1:4),
    class = "data.frame",
    row.names = 1:4
  ))
  rt <- ray_select(ids, id = other, at)
  all <- int64(c("-9223372036854775807", "9223372036854775807"))
  expect_identical(sums(rt, all), list(c(6, 14, 12, 0), c(2:3, 2L, 0L)))
  expect_identical(
    sums(rt, all[c(2, 2)]),
    list(c(4, 8, 0, 0), c(1L, 1L, 0L, 0L))
  )
  expect_identical(
    sums(rt, all[c(1, 1)]),
    list(c(0, 2, 4, 0), c(0L, 1L, 1L, 0L))
  )
  expect_identical(sums(rt, c(-1, -1)), list(c(0, 0, 0, 0), rep(0L, 4)))
  expect_identical(sums(rt, c(1, 1)), list(c(0, 0, 0, 0), rep(0L, 4)))
  ends <- c(-.Machine$integer.max, 0L, .Machine$integer.max, NA)
  days <- ray_table(data.frame(at = .Date(ends + 10957), other = 1:4))
  ids <- days
  rt <- ray_select(days, id = other, at)
  expect_identical(
    sums(rt, c(-1e10, 1e10)),
    list(c(14, 14, 14, 0), c(3L, 3L, 3L, 0L))
  )
  expect_identical(sums(rt, c(-1e10, -1)), list(c(0, 2, 6, 0), c(0:2, 0L)))
})

test_that("the settings of the session change no window", {
  code <- function() {
    options(OutDec = ",", scipen = -5, digits = 3)
    day <- 86400
    at <- as.POSIXct(c(0, 1.5, 1234567.891, 11.5 * day), tz = "UTC")
    rt <- ray_table(data.frame(at = at, i = c(0L, 100000L, 1234567L, 7L)))
    count <- function(by, ...) {
      ray_collect(ray_window_join(rt, rt, NULL, by, c(...), n = n()))$n
    }
    span <- as.difftime(c(-1234567.891, 1.5), units = "secs")
    list(
      time = count("at", span),
      number = count("i", -1134567, 100000),
      double = count("i", -1e5, 99999.9)
    )
  }
  got <- in_process(code, env = c(LC_ALL = "C"))
  want <- list(time = c(2L, 2L, 4L, 3L), number = c(3L, 3L, 2L, 3L))
  expect_identical(got, c(want, list(double = c(2L, 3L, 1L, 3L))))
})

test_that("an expression in a window is the one on a column made before", {
  withr::local_seed(15)
  some <- function(x, n) x[sample(length(x), n, replace = TRUE)]
  a <- data.frame(sym = some(c("a", "b"), 30), at = some(1:20, 30), q = 1:30)
  b <- data.frame(sym = some(c("a", "b"), 50), at = some(1:20, 50))
  b$i <- some(c(1:9, NA, .Machine$integer.max), 50)
  b$x <- some(c(0.5 * 1:9, -2, NA), 50)
  x <- ray_table(a)
  y <- ray_table(b)
  first <- ray_select(
    y,
    sym,
    at,
    e = i * x,
    up = i + 1L,
    big = i > 2L & x < 1,
    away = is.na(x)
  )
  got <- ray_window_join(
    x,
    y,
    "sym",
    "at",
    c(-2, 1),
    s = sum(i * x),
    low = min(i + 1L, na.rm = TRUE),
    last = last(i > 2L & x < 1),
    n = sum(is.na(x)),
    sd = sd(i * x, na.rm = TRUE)
  )
  want <- ray_window_join(
    x,
    first,
    "sym",
    "at",
    c(-2, 1),
    s = sum(e),
    low = min(up, na.rm = TRUE),
    last = last(big),
    n = sum(away),
    sd = sd(e, na.rm = TRUE)
  )
  got <- ray_collect(got)
  expect_identical(got, ray_collect(want))
  expect_true(any(!is.na(got$s)))
  expect_true(any(got$low > 1L, na.rm = TRUE))
})

test_that("an expression combines aggregates, the row's own values and R's", {
  trades <- data.frame(
    sym = c("a", "b", "a"),
    at = c(2L, 2L, 9L),
    price = c(10, 20, 30)
  )
  quotes <- data.frame(
    sym = c("a", "a", "b", "a"),
    at = c(1L, 2L, 2L, 3L),
    price = c(9, 11, 21, 99),
    size = c(1L, 3L, 2L, 5L)
  )
  rt <- ray_table(trades)
  fee <- 0.5
  # In an aggregate `price` is the second table's, and outside it the first's.
  q <- ray_window_join(
    rt,
    ray_table(quotes),
    "sym",
    "at",
    c(-1, 0),
    vwap = sum(price * size) / sum(size),
    above = price - min(price) - fee,
    dear = price > max(price, na.rm = TRUE),
    double = price * 2,
    size = n()
  )
  want <- cbind(
    trades,
    vwap = c(10.5, 21, NA),
    above = c(0.5, -1.5, NA),
    dear = c(FALSE, FALSE, NA),
    double = c(20, 40, 60),
    size = c(2L, 1L, 0L)
  )
  expect_identical(ray_collect(q), want)

  # A table with itself, which gives a rolling sum, and more verbs on the result.
  got <- ray_window_join(rt, rt, NULL, "at", c(-7, 0), total = sum(price)) |>
    ray_filter(total > 30 | price == 30) |>
    ray_select(at, total) |>
    ray_collect()
  expect_identical(got, data.frame(at = 9L, total = 60))
  by_sym <- ray_group(rt, "sym", at = max(at), mean = mean(price))
  got <- ray_select(rt, sym, at) |>
    ray_window_join(by_sym, "sym", "at", c(0, 7), m = first(mean)) |>
    ray_collect()
  expect_identical(got, cbind(trades[1:2], m = c(20, 20, 20)))
})

test_that("a condition that is the same for all rows is counted for each", {
  rt <- ray_table(data.frame(at = 1:3, l = c(TRUE, FALSE, TRUE)))
  got <- ray_window_join(
    rt,
    rt,
    NULL,
    "at",
    c(-1, 0),
    none = sum(is.na(is.na(at))),
    all = sum(!is.na(l)),
    first = first(!is.na(l)),
    last = last(is.na(l)),
    share = mean(!is.na(l)),
    least = min(is.na(l))
  )
  got <- ray_collect(got)[-(1:2)]
  want <- data.frame(none = c(0L, 0L, 0L), all = c(1L, 2L, 2L))
  want <- cbind(want, first = TRUE, last = FALSE, share = 1, least = 0L)
  expect_identical(got, want)
})

test_that("a deviation is right far from zero, and 0 for equal values", {
  withr::local_seed(16)
  n <- 400
  level <- c(a = 1e9, b = -3e5, c = 0.1)
  b <- data.frame(sym = rep_len(names(level), n), at = seq_len(n))
  b$x <- level[b$sym] + stats::rnorm(n)
  b$flat <- unname(level[b$sym])
  b$i <- .Machine$integer.max - sample(9L, n, replace = TRUE)
  rt <- ray_table(b)
  got <- ray_select(rt, sym, at) |>
    ray_window_join(
      rt,
      "sym",
      "at",
      c(-30, 0),
      sd = sd(x),
      var = var(i),
      flat = sd(flat)
    ) |>
    ray_collect()
  in_window <- function(row, x) {
    x[b$sym == b$sym[row] & b$at >= b$at[row] - 30 & b$at <= b$at[row]]
  }
  want <- vapply(seq_len(n), function(i) stats::sd(in_window(i, b$x)), 0)
  expect_equal(got$sd, want, tolerance = 1e-9)
  want <- vapply(seq_len(n), function(i) stats::var(in_window(i, b$i)), 0)
  expect_equal(got$var, want, tolerance = 1e-9)
  expect_identical(got$flat, ifelse(seq_len(n) <= 3, NA, 0))
})

test_that("a deviation of which rounding leaves too little is NA", {
  # Two levels, so that the mean of all is as far from each as 0 is.
  deviations <- function(times) {
    near <- c(0, 1, 2)
    df <- data.frame(at = 1:6, x = c(near, near + 3 * times))
    df$x <- df$x + rep(c(times, 0), each = 3)
    rt <- ray_table(df)
    q <- ray_window_join(rt, rt, NULL, "at", c(-1, 1), v = var(x), s = sd(x))
    ray_collect(q)[c(2, 5), c("v", "s")]
  }
  same <- data.frame(v = c(1, 1), s = c(1, 1), row.names = c(2L, 5L))
  expect_equal(deviations(90000), same, tolerance = 1e-5)
  same[] <- NA_real_
  expect_identical(deviations(110000), same)
})

test_that("a sum of all rows that is too large spoils no window", {
  rt <- ray_table(data.frame(at = 1:5, x = c(1, 2, 4, 1.5e308, 1.5e308)))
  got <- ray_window_join(rt, rt, NULL, "at", c(-1, 0), v = var(x))
  expect_equal(ray_collect(got)$v, c(NA, 0.5, 2, NA, NA))
})

test_that("a sum or mean of 64-bit integers does not wrap round in a window", {
  most <- "9223372036854775807"
  b <- structure(
    list(at = 1:3, b = int64(c(most, "-1", most))),
    class = "data.frame",
    row.names = 1:3
  )
  rt <- ray_table(b)
  q <- ray_window_join(
    ray_select(rt, at),
    ray_select(rt, at, b),
    NULL,
    "at",
    c(-1, 0),
    s = sum(b),
    m = mean(b)
  )
  got <- ray_collect(q)
  expect_identical(as.character(got$s), c(most, rep("9223372036854775806", 2)))
  got <- ray_window_join(rt, rt, NULL, "at", c(-2, 0), s = sum(b), m = mean(b))
  got <- ray_collect(got)
  expect_identical(is.na(got$s), c(FALSE, FALSE, TRUE))
  expect_equal(got$m, c(2^63, 2^62, 2^64 / 3))
})

test_that("a value that a window picks keeps its R type", {
  types <- column_types()
  for (name in names(types)) {
    df <- one_column(types[[name]])
    rows <- nrow(df)
    df$at <- seq_len(rows)
    factors <- is.factor(df$x)
    collect <- function(q) as.data.frame(q, stringsAsFactors = factors)
    rt <- ray_table(df)
    at <- ray_table(data.frame(at = c(seq_len(rows), 99L)))
    whole <- as.data.frame(rt, stringsAsFactors = factors)$x
    q <- ray_window_join(
      at,
      rt,
      NULL,
      "at",
      c(-1, 0),
      first = first(x),
      last = last(x),
      kept = last(x, na.rm = TRUE)
    )
    got <- collect(q)
    seen <- c(1, seq_len(rows - 1), 99)
    expect_identical(
      as.character(got$first),
      as.character(whole[seen]),
      label = name
    )
    seen <- c(seq_len(rows), 99)
    expect_identical(
      as.character(got$last),
      as.character(whole[seen]),
      label = name
    )
    seen <- if (anyNA(df$x)) c(seq_len(rows - 1), rows - 1, 99) else seen
    expect_identical(
      as.character(got$kept),
      as.character(whole[seen]),
      label = name
    )
    for (column in c("first", "last", "kept")) {
      expect_identical(class(got[[column]]), class(whole), label = name)
    }
  }
})

test_that("min() and max() of zutempo's times are right to the nanosecond (#63)", {
  skip_without_zutempo()
  # Each has its values one unit of its type apart, and the least is not the first.
  text <- list(
    instant = c(
      "1969-12-31T23:59:59.999999999Z",
      "1969-12-31T23:59:59.999999998Z",
      "1970-01-01T00:00:00Z"
    ),
    duration = c("PT1H0.000000001S", "PT1H", "PT1H0.000000002S"),
    plain_date = c("2024-02-29", "2024-02-28", "2024-03-01"),
    plain_time = c("12:34:56.789", "12:34:56.788", "12:34:56.79")
  )
  for (type in names(text)) {
    make <- getExportedValue("zutempo", type)
    df <- data.frame(at = 1:5)
    df$x <- make(c(text[[type]], NA, NA))
    rt <- ray_table(df)
    q <- ray_window_join(
      rt,
      rt,
      NULL,
      "at",
      c(-2, 0),
      low = min(x, na.rm = TRUE),
      high = max(x, na.rm = TRUE),
      any = min(x)
    )
    got <- lapply(ray_collect(q)[-(1:2)], identity)
    want <- list(
      low = make(c(text[[type]][c(1, 2, 2, 2, 3)])),
      high = make(c(text[[type]][c(1, 1, 3, 3, 3)])),
      any = make(c(text[[type]][c(1, 2, 2)], NA, NA))
    )
    expect_identical(got, want, label = type)
  }
})

test_that("a window join that has no meaning is an error that says so", {
  start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  x <- ray_table(data.frame(sym = "a", at = start, qty = 1L, n = 1L))
  y <- ray_table(data.frame(
    sym = "a",
    at = start,
    bid = 1,
    n = 1L,
    f = factor("p")
  ))
  join <- function(...) ray_window_join(x, y, "sym", "at", ...)
  back <- secs(-1, 0)
  expect_snapshot(error = TRUE, {
    ray_window_join(x, y, "sym", "at", back, m = median(bid))
    ray_window_join(x, y, "sym", "at", back, m = bid)
    ray_window_join(x, y, "sym", "at", back, m = sum(bid * qty))
    ray_window_join(x, y, "sym", "at", back, m = sum(max(bid)))
    ray_window_join(x, y, "sym", "at", back, m = min(f))
    ray_window_join(x, y, "sym", "at", back, m = sum(at))
    ray_window_join(x, y, "sym", "at", back, n = n())
    ray_window_join(x, y, "sym", "at", back, n())
    ray_window_join(x, y, "sym", "at", back)
    ray_window_join(x, y, "sym", "at", c(-1, 0), m = n())
    ray_window_join(x, y, "sym", "at", secs(0, -1), m = n())
    ray_window_join(x, y, "sym", "at", secs(-1), m = n())
    ray_window_join(x, y, "sym", "at", secs(-1, NA), m = n())
    ray_window_join(x, y, "sym", "at", secs(-Inf, 0), m = n())
    ray_window_join(x, y, "sym", "at", m = n())
    ray_window_join(x, y, "sym", "n", secs(-1, 0), m = n())
    ray_window_join(x, y, "sym", "n", c(-Inf, 0), m = n())
    ray_window_join(x, y, .by_time = "at", .window = back, m = n())
    ray_window_join(x, y, "sym", .window = back, m = n())
    ray_window_join(x, y, "sym", "bid", back, m = n())
    ray_window_join(ray_select(x, sym = at, at), y, "sym", "at", back, m = n())
    ray_window_join(data.frame(a = 1), y, "sym", "at", back, m = n())
  })
  bad <- list(NULL, "1", c("a", "b"), list(1, 2), c(TRUE, FALSE), start + 0:1)
  for (window in bad) {
    expect_error(join(window, m = n()), class = "zuray_argument_error")
  }
  median <- quote(join(back, m = 1 + median(bid)))
  expect_error(eval(median), class = "zuray_argument_error")
})

test_that("a window join without an aggregate has the rows of the first table (#47)", {
  a <- data.frame(k = c("p", "q", NA), t = 1:3, a = c(1L, NA, 3L))
  b <- data.frame(k = c("p", "p", "r"), t = c(1L, 2L, 3L), v = 1:3)
  for (rows in list(1:3, 0L)) {
    x <- ray_table(a[rows, ])
    for (y in list(ray_table(b), ray_table(b[0, ]), x)) {
      for (by in list("k", NULL)) {
        join <- function(...) {
          ray_collect(ray_window_join(x, y, by, "t", c(-1L, 0L), ...))
        }
        want <- a[rows, ]
        rownames(want) <- NULL
        want$z <- want$a + 1L
        expect_identical(join(z = a + 1L), want)
        want$z <- want$t * 2
        want$k2 <- want$k
        expect_identical(join(z = t * 2, k2 = k), want)
        # Beside one that has an aggregate, it is the same.
        got <- join(z = t * 2, k2 = k, n = n())
        expect_identical(got[names(want)], want)
        want$z <- want$k2 <- NULL
        want$one <- rep(1L, nrow(want))
        expect_identical(join(one = 1L), want)
      }
    }
  }
})
