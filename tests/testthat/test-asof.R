test_that("an as-of join is data.table's rolling join, on 1 and 2 threads", {
  skip_if_not_installed("data.table")
  withr::local_seed(11)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  steps <- c(-3:12, NA)
  times <- list(
    datetime = start + steps / 4,
    date = as.Date("2026-01-05") + steps,
    duration = as.difftime(steps / 4, units = "mins"),
    integer = steps
  )
  if (requireNamespace("hms", quietly = TRUE)) {
    times$time <- hms::hms(steps / 4)
  }
  # data.table has 64-bit integers only as bit64's.
  if (
    requireNamespace("zuint", quietly = TRUE) &&
      requireNamespace("bit64", quietly = TRUE)
  ) {
    # Next to each other above 2^53, where a double has no room for all.
    digits <- sprintf("90071992547409%02d", 90 + 0:9)
    times$int64 <- zuint::int64(c("-5", "0", digits, NA))
  }
  for (threads in 1:2) {
    ray_set_threads(threads)
    for (name in names(times)) {
      # Some of the first table come before all of the second.
      a <- some_quotes(60, times[[name]])
      b <- some_quotes(40, times[[name]][-(1:2)])
      b <- cbind(quote_values(40), b)
      expect_asof_like_dt(a, b[-6], "sym", "at")
      expect_asof_like_dt(a, b, c("venue", "sym"), "at")
      expect_asof_like_dt(a, b[-(5:6)], character(), "at")
    }
    n <- 20000
    a <- some_quotes(n, c(start + sample(n) / 8, NA), c(1:50, NA))
    b <- some_quotes(n, c(start + sample(n) / 8, NA), c(1:50, NA))
    b <- cbind(b, quote_values(n))
    expect_asof_like_dt(a, b[-2], "sym", "at")
    expect_asof_like_dt(a, b, c("sym", "venue"), "at")
  }
  # No rows on one side or both, and keys that are all NA or never match.
  expect_asof_like_dt(a[0, ], b, c("sym", "venue"), "at")
  expect_asof_like_dt(a[1:5, ], b[0, ], c("sym", "venue"), "at")
  expect_asof_like_dt(a[0, ], b[0, ], c("sym", "venue"), "at")
  for (id in c(NA, 99L)) {
    a$sym <- id
    expect_asof_like_dt(a[1:50, ], b, c("sym", "venue"), "at")
  }
})

test_that("the order of the second table does not change an as-of join", {
  skip_if_not_installed("data.table")
  withr::local_seed(13)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  # Ten rows of each time and key, of which the last one counts. The engine sorts
  # and joins so many rows another way than a few.
  n <- 7e4
  days <- as.Date("2026-01-05") + c(1:140, NA)
  a <- some_quotes(n, days, c(1:50, NA))
  b <- some_quotes(n, days, c(1:50, NA))
  b$row <- seq_len(n)
  orders <- list(
    none = seq_len(n),
    time = order(b$at, na.last = FALSE),
    keys = order(b$sym, b$at),
    # In order within each key alone.
    parts = order(b$sym %% 7, b$sym, b$at),
    # And latest first, so that nothing is in order.
    back = order(b$at, decreasing = TRUE)
  )
  for (threads in 1:2) {
    ray_set_threads(threads)
    for (name in names(orders)) {
      sorted <- b[orders[[name]], c("sym", "at", "row")]
      row.names(sorted) <- NULL
      expect_asof_like_dt(a, sorted, "sym", "at")
      expect_asof_like_dt(a["at"], sorted[-1], character(), "at")
    }
    expect_asof_like_dt(a[order(a$at), ], b[c("sym", "at", "row")], "sym", "at")
  }
  # Nearly as many keys as rows, as text.
  a$sym <- sprintf("K%d", sample.int(5e4, n, TRUE))
  b$sym <- sprintf("K%d", sample.int(5e4, n, TRUE))
  expect_asof_like_dt(a, b[c("sym", "at", "row")], "sym", "at")
})

test_that("a row gets the last one at or before its time", {
  df <- data.frame(
    # In no order, with two quotes at 3 and one at no time.
    at = c(5L, 3L, 1L, 3L, NA),
    bid = c(50, 31, 10, 32, 99)
  )
  quotes <- ray_table(cbind(sym = "a", df))
  at <- c(3L, 0L, 4L, 5L, NA, 1L, 9L, 2L)
  trades <- ray_table(data.frame(sym = c(rep("a", 7), "b"), at = at))
  want <- data.frame(sym = c(rep("a", 7), "b"), at = at)
  want$bid <- c(32, NA, 32, 50, NA, 10, 50, NA)
  got <- ray_collect(ray_asof_join(trades, quotes, "sym", "at"))
  expect_identical(got, want)
  # Without keys all rows of the second table count.
  got <- ray_asof_join(trades, ray_table(df), NULL, "at") |> ray_collect()
  want$bid[8] <- 10
  expect_identical(got, want)
})

test_that("nanoseconds decide in an as-of join of zutempo's instants", {
  skip_without_zutempo()
  skip_if_not_installed("data.table")
  skip_if_not_installed("bit64")
  withr::local_seed(12)
  text <- sprintf("2026-01-05T09:30:00.12345678%dZ", 0:9)
  times <- zutempo::instant(c(text, NA))
  a <- data.frame(sym = sample(c("a", "b"), 30, TRUE))
  a$at <- times[sample(11, 30, TRUE)]
  b <- data.frame(sym = sample(c("a", "b"), 9, TRUE), bid = 1:9)
  b$at <- times[sample(3:11, 9, TRUE)]
  expect_asof_like_dt(a, b, "sym", "at")

  # A POSIXct and an instant are one type, and the result has the first's.
  second <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  a <- data.frame(at = structure(second, tzone = "Asia/Tokyo") + 0:1)
  b <- data.frame(n = 1:2)
  moments <- c("2026-01-05T09:30:00Z", "2026-01-05T09:30:01.000000001Z")
  b$at <- zutempo::instant(moments)
  got <- ray_collect(ray_asof_join(ray_table(a), ray_table(b), NULL, "at"))
  expect_identical(got, cbind(a, n = c(1L, 1L)))
  got <- ray_collect(ray_asof_join(ray_table(b), ray_table(a), NULL, "at"))
  expect_identical(as.character(got$at), moments)
  span <- as.difftime(c(1, NA), units = "secs")
  a <- data.frame(at = span)
  b <- data.frame(n = 1:2)
  b$at <- zutempo::duration(c("PT0.999999999S", "PT1.000000001S"))
  got <- ray_collect(ray_asof_join(ray_table(a), ray_table(b), NULL, "at"))
  expect_identical(got, cbind(a, n = c(1L, NA)))
})

test_that("a column that an as-of join passes on keeps its R type", {
  types <- column_types()
  at <- data.frame(at = c(0L, 2L, 3L))
  for (name in names(types)) {
    df <- one_column(types[[name]])
    df$at <- seq_len(nrow(df))
    factors <- is.factor(df$x)
    collect <- function(q) as.data.frame(q, stringsAsFactors = factors)
    whole <- as.data.frame(ray_table(df), stringsAsFactors = factors)$x
    got <- collect(ray_asof_join(ray_table(at), ray_table(df), NULL, "at"))
    # A row number past the end gives NA, for a type that has one.
    want <- if (is.logical(whole)) whole[c(NA, 2, 3)] else whole[c(99, 2, 3)]
    expect_identical(as.character(got$x), as.character(want), label = name)
    expect_identical(class(got$x), class(whole), label = name)
    kept <- collect(ray_asof_join(ray_table(df), ray_table(at), NULL, "at"))
    expect_identical(kept$x, unname(whole), label = name)
  }
})

test_that("keys match by value, and the first table's come back", {
  up <- factor(c("a", "b", NA), levels = c("b", "a"))
  a <- data.frame(k = up, i = 1:3, l = c(TRUE, FALSE, TRUE), at = 3L)
  b <- data.frame(k = c("b", "a", "c"), l = c(0L, 1L, 1L), n = 1:3)
  b$at <- int64(1:3)
  q <- ray_asof_join(ray_table(a), ray_table(b), c("k", "l"), "at")
  got <- as.data.frame(q, stringsAsFactors = TRUE)
  expect_identical(got, cbind(a, n = c(2L, 1L, NA)))
})

test_that("an as-of join takes queries, and a verb takes its result", {
  df <- data.frame(id = c("a", "a", "b"), at = c(1L, 5L, 3L), v = c(1, 2, 3))
  rt <- ray_table(df)
  # The row before of the same table.
  earlier <- ray_select(rt, id, at = at + 1L, before = v, then = at)
  got <- ray_filter(rt, v < 3) |>
    ray_asof_join(earlier, "id", "at") |>
    ray_select(id, change = v - before, then) |>
    ray_filter(!is.na(change)) |>
    ray_collect()
  expect_identical(got, data.frame(id = "a", change = 1, then = 1L))
  # On a result of a join and of groups.
  last <- ray_group(rt, "id", at = max(at), top = max(v))
  q <- ray_asof_join(rt, last, "id", "at") |>
    ray_asof_join(ray_select(earlier, at, then), NULL, "at")
  got <- ray_collect(q)
  expect_identical(got, cbind(df, top = c(NA, 2, 3), then = c(NA, 3L, 1L)))
})

test_that("an as-of join that the engine cannot do is an error that says why", {
  start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  df <- data.frame(s = "a", d = 0.5, at = start, l = TRUE)
  x <- ray_table(df)
  y <- ray_table(cbind(df, v = 1))
  z <- ray_table(data.frame(s = "a", at = start, v = 1), strings = "s")
  expect_snapshot(error = TRUE, {
    ray_asof_join(x, y, "s", "at")
    ray_asof_join(ray_select(x, s, at), z, "s", "at")
    ray_asof_join(ray_select(x, d, at), ray_select(y, d, at), "d", "at")
    ray_asof_join(ray_select(x, d), ray_select(y, d), NULL, "d")
    ray_asof_join(ray_select(x, l), ray_select(y, l), NULL, "l")
    ray_asof_join(ray_select(x, s), ray_select(y, s), NULL, "s")
    ray_asof_join(ray_select(x, at = 1L), ray_select(y, at), NULL, "at")
    ray_asof_join(x, y, c("s", "at"), "at")
    ray_asof_join(x, y, "s", c("at", "d"))
    ray_asof_join(x, y, "s", "z")
    ray_asof_join(x, y, "z", "at")
    ray_asof_join(x, y, "s")
    ray_asof_join(x, y, by_time = "at")
    ray_asof_join(df, y, "s", "at")
  })
  for (bad in list(1, NA_character_, NULL, character(), c(a = "at"))) {
    expect_error(ray_asof_join(x, y, "s", bad), class = "zuray_argument_error")
  }
  expect_error(ray_asof_join(x, y, 1, "at"), class = "zuray_argument_error")
  expect_error(ray_asof_join(x, y, "s"), class = "zuray_argument_error")
})
