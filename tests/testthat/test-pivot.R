test_that("a pivot is data.table's dcast(), with missing cells and NA", {
  skip_if_not_installed("data.table")
  withr::local_seed(9)
  # Few rows, so that some cells have none.
  df <- some_trades(30)
  rt <- ray_table(df, strings = "s")
  dt <- data.table::as.data.table(df)
  check <- function(rows, cols, value, fun, f = get(fun)) {
    q <- do.call(ray_pivot, list(rt, rows, cols, value, fun))
    got <- as.list(ray_collect(q))
    wide <- data.table::dcast(
      dt,
      stats::reformulate(cols, paste(rows, collapse = "+")),
      value.var = value,
      fun.aggregate = f
    )
    wide <- as.data.frame(suppressWarnings(wide))
    text <- function(x) do.call(paste, unname(lapply(x[rows], as.character)))
    at <- match(text(wide), text(got))
    label <- paste(fun, value)
    expect_identical(sort(at), seq_len(nrow(wide)), label = label)
    expect_setequal(names(got), names(wide))
    new <- setdiff(names(wide), rows)
    got <- lapply(got[new], function(x) plain_values(x)[at])
    want <- lapply(wide[new], plain_values)
    whole <- vapply(got, is.character, NA) & !vapply(want, is.character, NA)
    want[whole] <- lapply(want[whole], function(x) {
      ifelse(is.na(x), NA_character_, sprintf("%.0f", x))
    })
    expect_equal(got, want, tolerance = 1e-9, label = label)
  }
  # As a double, for dcast() to hold the sum of integers.
  total <- function(x) sum(as.double(x))
  first <- function(x) x[1]
  last <- function(x) if (length(x)) x[length(x)] else x[1]
  none <- function(f) function(x) if (length(x)) f(x) else f(x[1])
  check("sym", "side", "i", "sum", total)
  check("sym", "size", "x", "sum")
  check(c("day", "sym"), "side", "x", "sum")
  check("sym", "side", "l", "sum")
  check("day", "side", "mins", "sum", function(x) sum(as.numeric(x)))
  check("sym", "side", "x", "n", length)
  check(c("sym", "day"), c("side", "size"), "x", "n", length)
  check("sym", "side", "x", "mean")
  check("sym", c("size", "side"), "i", "median", function(x) {
    median(as.double(x))
  })
  check("day", "side", "x", "sd")
  check("day", "side", "x", "var")
  check("sym", "side", "x", "min", none(min))
  check(c("sym", "day"), "side", "i", "max", none(max))
  check("sym", "side", "x", "first", first)
  check("sym", "size", "i", "last", last)
  check("sym", "side", "s", "first", first)
})

test_that("the new columns are sorted by value, and named the same in any session", {
  code <- function() {
    withr::local_options(OutDec = ",", scipen = -5, digits = 3, digits.secs = 6)
    named <- function(x, strings = NULL) {
      df <- data.frame(row = 1L, n = seq_along(x))
      df$x <- x
      rt <- zuray::ray_table(df, strings = strings)
      q <- zuray::ray_pivot(rt, "row", "x", "n", "first")
      got <- as.list(zuray::ray_collect(q))[-1]
      list(names(got), unlist(got, use.names = FALSE))
    }
    utc <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
    list(
      text = named(c("b", "B", NA, "h\u00e9", "a b", "NA."), "x"),
      whole = named(c(100000L, NA, -5L, 3L)),
      double = named(c(1e5, 0.1, 1234567.891, NA, -0.5, 1e-10, 1e20)),
      alike = named(c(0.1 + 0.2, 0.3, 2)),
      logical = named(c(TRUE, FALSE)),
      factor = named(factor(c("lo", "hi", NA), levels = c("lo", "mid", "hi"))),
      date = named(as.Date(c("2026-01-05", "0999-12-31", NA))),
      moment = named(structure(utc + c(0.5, 0, 1e-6), tzone = "Asia/Tokyo")),
      mins = named(as.difftime(c(90, NA, -0.5), units = "mins"))
    )
  }
  expected <- list(
    text = list(
      c("B", "NA.", "a b", "b", "h\u00e9", "NA"),
      c(2L, 6L, 5L, 1L, 4L, 3L)
    ),
    whole = list(c("-5", "3", "100000", "NA"), c(3L, 4L, 1L, 2L)),
    double = list(
      c("-0.5", "1e-10", "0.1", "100000", "1234567.891", "1e+20", "NA"),
      c(5L, 6L, 2L, 1L, 3L, 7L, 4L)
    ),
    alike = list(
      c("0.29999999999999999", "0.30000000000000004", "2"),
      c(2L, 1L, 3L)
    ),
    logical = list(c("FALSE", "TRUE"), 2:1),
    factor = list(c("lo", "hi", "NA"), 1:3),
    date = list(c("0999-12-31", "2026-01-05", "NA"), c(2L, 1L, 3L)),
    moment = list(
      c(
        "2026-01-05T09:30:00Z",
        "2026-01-05T09:30:00.000001Z",
        "2026-01-05T09:30:00.5Z"
      ),
      c(2L, 3L, 1L)
    ),
    mins = list(c("-0.5", "90", "NA"), c(3L, 1L, 2L))
  )
  expect_identical(code(), expected)
  plain <- in_process(code, list(), env = c(LC_ALL = "C", TZ = "Asia/Tokyo"))
  expect_identical(plain, expected)
})

test_that("times of day, int64 and zutempo's types name columns", {
  names_of <- function(x) {
    df <- data.frame(row = 1L, n = seq_along(x))
    df$x <- x
    q <- ray_pivot(ray_table(df), "row", "x", "n", first)
    names(ray_collect(q))[-1]
  }
  if (requireNamespace("hms", quietly = TRUE)) {
    x <- hms::hms(c(34200, 0.5, -1.5, 90000, NA))
    want <- c("-00:00:01.5", "00:00:00.5", "09:30:00", "25:00:00", "NA")
    expect_identical(names_of(x), want)
  }
  if (requireNamespace("zuint", quietly = TRUE)) {
    x <- zuint::int64(c("9007199254740993", "-5", NA))
    expect_identical(names_of(x), c("-5", "9007199254740993", "NA"))
  }
  skip_without_zutempo()
  at <- c("1969-12-31T23:59:59.999999999Z", "2026-01-05T09:30:00Z")
  expect_identical(names_of(zutempo::instant(rev(at))), at)
  day <- zutempo::plain_date("2026-01-05")
  expect_identical(names_of(day), "2026-01-05")
  time <- zutempo::plain_time("09:30:00.25")
  expect_identical(names_of(time), "09:30:00.25")
  span <- zutempo::duration(c("PT1H", "PT1.5S"))
  expect_identical(names_of(span), c("1.5", "3600"))
})

test_that("rows, columns and values of a pivot can be of any type (#66)", {
  withr::local_seed(66)
  types <- column_types()
  text <- function(x) {
    if (is.list(x) || is.complex(x)) format(x) else plain_values(x)
  }
  for (type in unless_torture(names(types), c("character", "secs"))) {
    # Each value once, in the order in which R sorts them, NA last.
    x <- types[[type]]
    x <- values_at(x, which(!duplicated(text(x))))
    rank <- if (is.character(x)) unclass(x) else xtfrm(x) # text by its bytes
    x <- values_at(x, order(rank, na.last = TRUE, method = "radix"))
    n <- count_values(x)
    # Two rows in each cell but one, which has none: there a sum is 0.
    df <- expand.grid(row = seq_len(n), col = seq_len(n), i = 1:2)
    df <- df[!(df$row == 1 & df$col == n), ]
    df <- df[sample(nrow(df)), ]
    df$at <- values_at(x, df$row)
    df$to <- values_at(x, df$col)
    df$n <- as.double(seq_len(nrow(df)))
    rt <- ray_table(df)
    pivot <- function(rows, cols, value, fun) {
      q <- ray_pivot(rt, rows, cols, value, fun)
      q <- do.call(ray_arrange, list(q, as.name(rows)))
      as.data.frame(q, stringsAsFactors = is.factor(x))
    }
    sums <- tapply(df$n, df[c("row", "col")], sum, default = 0)
    dimnames(sums) <- NULL

    got <- pivot("at", "col", "n", "sum")
    expect_identical(got$at, x, label = type)
    expect_identical(unname(as.matrix(got[-1])), sums, label = type)

    got <- pivot("row", "to", "n", "sum")
    expect_identical(unname(as.matrix(got[-1])), sums, label = type)

    got <- pivot("row", "col", "at", "first")
    for (col in seq_len(n)) {
      cells <- ifelse(seq_len(n) == 1 & col == n, NA, seq_len(n))
      expect_identical(got[[col + 1L]], values_at(x, cells), label = type)
    }
  }
})

test_that("a pivot is a query, on a query, and its columns keep their R type", {
  df <- data.frame(
    s = c("a", "b", "a", "b", NA),
    k = c("x", "x", "y", "z", "y"),
    n = 1:5
  )
  df$at <- as.POSIXct("2026-01-05 09:30:00", tz = "Europe/Lisbon") + 1:5
  df$f <- factor(c("u", "v", "u", "v", "u"), levels = c("v", "u"))
  rt <- ray_table(df)
  q <- ray_filter(rt, n < 5L) |> ray_pivot("s", "k", "at", "max")
  got <- ray_collect(ray_arrange(q, s))
  want <- data.frame(s = c("a", "b"), x = df$at[1:2], y = df$at[c(3, NA)])
  want$z <- df$at[c(NA, 4)]
  expect_identical(got, want)
  got <- ray_pivot(rt, "f", "k", "f", first) |> ray_arrange(f)
  got <- as.data.frame(got, stringsAsFactors = TRUE)
  expect_identical(levels(got$x), levels(df$f))
  expect_identical(as.character(got$x), c("v", "u"))
  expect_identical(as.character(got$z), c("v", NA))

  # Verbs after it, a pivot of a pivot, and a join.
  wide <- ray_pivot(rt, "s", "k", "n", sum)
  q <- ray_filter(wide, x > 0L) |>
    ray_select(s, both = x + y) |>
    ray_arrange(desc(s))
  expect_identical(
    ray_collect(q),
    data.frame(s = c("b", "a"), both = int64(c(2, 4)))
  )
  again <- ray_pivot(wide, "x", "s", "y", "sum") |> ray_arrange(x)
  want <- data.frame(
    x = int64(0:2),
    a = int64(c(0, 3, 0)),
    b = int64(c(0, 0, 0))
  )
  want[["NA"]] <- int64(c(5, 0, 0))
  expect_identical(ray_collect(again), want)
  q <- ray_join(wide, ray_group(rt, "s", n = n()), "s") |> ray_arrange(n, s)
  expect_identical(ray_collect(q)$n, c(1L, 2L, 2L))

  # An aggregate by its name, or by a variable that has it.
  wanted <- "sum"
  for (q in list(
    ray_pivot(rt, "s", "k", "n", "sum"),
    ray_pivot(rt, "s", "k", "n", wanted)
  )) {
    expect_identical(ray_explain(q), ray_explain(wide))
  }
})

test_that("a pivot of no rows has the columns of its rows", {
  rt <- ray_table(data.frame(r = 1:2, k = c("a", "b"), v = c(1, 2)))
  for (fun in c("sum", "n", "first")) {
    q <- ray_pivot(ray_filter(rt, r > 2L), "r", "k", "v", fun)
    expect_identical(ray_collect(q), data.frame(r = integer()))
  }
})

test_that("a pivot whose columns cannot be told apart is an error", {
  df <- data.frame(r = 1L, k = c("r", "NA", NA), v = 1, d = c(0.1, 0.1, 1))
  df$j <- c("a_b", "a", "a")
  df$m <- c("c", "b_c", "b")
  df$s <- "text"
  rt <- ray_table(df)
  same <- ray_filter(rt, v == 1 & k != "r" | is.na(k))
  expect_snapshot(error = TRUE, {
    ray_pivot(rt, "r", "k", "v", sum)
    ray_pivot(same, "r", "k", "v", sum)
    ray_pivot(rt, "r", c("j", "m"), "v", sum)
    ray_pivot(rt, "r", "r", "v", sum)
    ray_pivot(rt, "r", "d", c("v", "d"), sum)
    ray_pivot(rt, "r", "d", "s", sum)
    ray_pivot(rt, "r", "d", "v", quantile)
    ray_pivot(rt, "r", "d", "v", "mad")
    ray_pivot(rt, "r", "d", "v", function(x) sum(x))
    ray_pivot(rt, "r", "d", "v")
    ray_pivot(rt, "z", "d", "v", sum)
    ray_pivot(rt, "r", character(), "v", sum)
    ray_pivot(rt, NULL, "d", "v", sum)
    ray_pivot(df, "r", "d", "v", sum)
  })
  expect_error(
    ray_pivot(rt, "r", "k", "v", sum),
    class = "zuray_argument_error"
  )
  expect_error(
    ray_pivot(rt, "r", "r", "v", sum),
    class = "zuray_argument_error"
  )
  expect_error(ray_pivot(rt, "r", "d", "v", 1), class = "zuray_argument_error")
  expect_error(
    ray_pivot(rt, "r", "d", "s", sum),
    class = "zuray_argument_error"
  )
})
