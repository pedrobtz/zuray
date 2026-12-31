test_that("sorting is data.table's with NA last, over types, ties and keys", {
  skip_if_not_installed("data.table")
  withr::local_seed(4)
  values <- edge_values()
  # The engine has one missing number, and data.table an order of NaN and NA.
  values$double <- values$double[-2]
  # data.table leaves a column that has both ends of the range as it is.
  values$int64 <- values$int64[-11]
  for (n in c(0, 1, 200)) {
    df <- data.frame(row = seq_len(n))
    for (name in names(values)) {
      df[[name]] <- sample(values[[name]], n, replace = TRUE)
    }
    rt <- engine_table(df)
    # Where NA goes is given to data.table as keys too: with `na.last` it puts
    # that of a descending integer after a double first (1.18.4).
    missing <- lapply(df[names(values)], is.na)
    names(missing) <- paste("no", names(values))
    dt <- data.table::as.data.table(c(df, missing))
    # R's own type for 64 bits, for data.table does not know zuint's.
    if ("int64" %in% names(dt)) {
      oldClass(dt$int64) <- "integer64"
    }
    keys <- c(
      as.list(names(values)),
      lapply(1:40, function(i) {
        sample(names(values), sample(2:4, 1))
      })
    )
    for (key in keys) {
      for (order in list(1L, -1L, sample(c(1L, -1L), length(key), TRUE))) {
        order <- rep_len(order, length(key))
        exprs <- lapply(seq_along(key), function(i) {
          if (order[i] == 1) as.name(key[i]) else call("desc", as.name(key[i]))
        })
        got <- ray_collect(do.call(ray_arrange, c(list(rt), exprs)))$row
        both <- c(rbind(paste("no", key), key))
        want <- data.table::copy(dt)
        data.table::setorderv(want, both, c(rbind(1L, order)), na.last = TRUE)
        label <- paste(vapply(exprs, deparse, ""), collapse = ", ")
        if (!identical(got, want$row)) {
          expect_identical(got, want$row, label = label)
        }
      }
    }
  }
  succeed()
})

test_that("a large table sorts as a small one, and equal rows keep their order", {
  skip_if_not_installed("data.table")
  withr::local_seed(5)
  n <- 300000
  df <- data.frame(
    row = seq_len(n),
    s = sample(c("b", "a", "B", NA), n, replace = TRUE),
    x = sample(c(-0, 0, 1.5, -2, 5e-324, 1e300, NA), n, replace = TRUE),
    i = sample(c(1:50, NA), n, replace = TRUE)
  )
  rt <- ray_table(df)
  sorted <- function(...) {
    dt <- data.table::as.data.table(df)
    data.table::setorderv(dt, ..., na.last = TRUE)
    dt$row
  }
  expect_identical(ray_collect(ray_arrange(rt, x))$row, sorted("x"))
  expect_identical(ray_collect(ray_arrange(rt, desc(s)))$row, sorted("s", -1L))
  expect_identical(
    ray_collect(ray_arrange(rt, s, desc(i), x))$row,
    sorted(c("s", "i", "x"), c(1L, -1L, 1L))
  )
})

test_that("zero and minus zero are equal, and the ends of 64 bits are ends", {
  withr::local_seed(6)
  for (n in c(2, 64, 65, 1000, 70000)) {
    x <- sample(c(-0, 0, 1, NA)[1:sample(2:4, 1)], n, replace = TRUE)
    rt <- ray_table(data.frame(row = seq_len(n), x = x))
    expect_identical(ray_collect(ray_arrange(rt, x))$row, order(x))
    down <- order(x, decreasing = TRUE, method = "radix")
    expect_identical(ray_collect(ray_arrange(rt, desc(x)))$row, down)
  }
  skip_if_not_installed("zuint")
  df <- data.frame(row = 1:5)
  text <- c("9223372036854775807", NA, "-1", "-9223372036854775807", "0")
  df$x <- zuint::int64(text)
  rt <- ray_table(df)
  expect_identical(ray_collect(ray_arrange(rt, x))$row, c(4L, 3L, 5L, 1L, 2L))
  down <- ray_collect(ray_arrange(rt, desc(x)))$row
  expect_identical(down, c(1L, 5L, 3L, 4L, 2L))
})

test_that("a factor sorts by its levels, with either storage of text", {
  f <- factor(
    c("mid", NA, "lo", "hi", "lo"),
    levels = c("lo", "mid", "hi", "no")
  )
  df <- data.frame(row = 1:5, f = f)
  for (strings in list(NULL, "f")) {
    rt <- ray_table(df, strings = strings)
    expect_identical(ray_collect(ray_arrange(rt, f))$row, order(f))
    down <- ray_collect(ray_arrange(rt, desc(f)))$row
    expect_identical(down, order(f, decreasing = TRUE))
    # Levels stay with a column that a verb passes on.
    q <- ray_filter(ray_select(rt, row, g = f), g != "mid")
    expect_identical(ray_collect(ray_arrange(q, g))$row, c(3L, 5L, 4L))
  }
})

test_that("a key can be an expression", {
  df <- data.frame(
    row = 1:6,
    x = c(3, -1, NA, 2, -3, 1),
    i = c(1L, 2L, 1L, NA, 2L, 1L)
  )
  rt <- ray_table(df)
  got <- function(q) ray_collect(q)
  expect_identical(got(ray_arrange(rt, -x)), got(ray_arrange(rt, desc(x))))
  expect_identical(got(ray_arrange(rt, x^2, i))$row, order(df$x^2, df$i))
  # FALSE comes before TRUE, and NA after both.
  up <- got(ray_arrange(rt, x > 0, desc(x)))$row
  expect_identical(up, order(df$x > 0, -df$x))
  down <- got(ray_arrange(rt, desc(x > 0)))$row
  expect_identical(down, order(df$x > 0, decreasing = TRUE))
  expect_identical(got(ray_arrange(rt, !is.na(x)))$row, order(!is.na(df$x)))
  limit <- 1
  expect_identical(got(ray_arrange(rt, x - limit))$row, order(df$x))
  # The columns are those of the table, without what was computed to sort by.
  expect_named(got(ray_arrange(rt, x + 1, i)), names(df))
})

test_that("a sort is kept by the verbs after it, and undone by the next one", {
  df <- data.frame(x = c(2L, 3L, 1L, 2L), y = 1:4)
  sorted <- ray_arrange(ray_table(df), x)
  expect_identical(ray_collect(ray_filter(sorted, y != 1L))$y, c(3L, 4L, 2L))
  expect_identical(ray_collect(ray_select(sorted, y))$y, c(3L, 1L, 4L, 2L))
  again <- ray_arrange(sorted, desc(y))
  expect_identical(ray_collect(again)$y, 4:1)
  # Sorted by y first, then stably by x.
  stable <- ray_arrange(ray_arrange(ray_table(df), desc(y)), x)
  expect_identical(ray_collect(stable)$y, c(3L, 4L, 1L, 2L))
})

test_that("a wrong key is an error that names it", {
  rt <- ray_table(data.frame(x = 1:2, s = c("a", "b")))
  wrong <- function(expr) {
    expect_error(expr, class = "zuray_argument_error")
  }
  expect_snapshot(error = TRUE, {
    ray_arrange(rt)
    ray_arrange(rt, z)
    ray_arrange(rt, 1)
    ray_arrange(rt, k = x)
    ray_arrange(rt, r = x)
    ray_arrange(rt, x, )
    ray_arrange(rt, desc(x, s))
    ray_arrange(rt, rev(x))
    ray_arrange(rt, -s)
    ray_arrange(data.frame(x = 1), x)
  })
  wrong(ray_arrange(rt))
  wrong(ray_arrange(rt, z))
  wrong(ray_arrange(rt, 1))
  wrong(ray_arrange(rt, k = x))
  wrong(ray_arrange(rt, r = x))
  wrong(ray_arrange(rt, rt = x))
  wrong(ray_arrange(rt, x, ))
  wrong(ray_arrange(rt, desc(x, s)))
  wrong(ray_arrange(data.frame(x = 1), x))
})

test_that("a key that is the same for all rows changes no order (#51)", {
  df <- data.frame(b = c(TRUE, FALSE, TRUE), i = c(3L, NA, 1L), at = 1:3)
  keys <- list(
    quote(is.na(b)),
    quote(!is.na(b)),
    quote(i > NA),
    quote(NA & is.na(b)),
    quote(is.na(b) & i > 1L),
    quote(is.na(b) + 1L),
    quote(-is.na(b)),
    quote(desc(is.na(b)))
  )
  for (rows in list(1:3, 0L)) {
    rt <- ray_table(df[rows, ])
    order_of <- function(...) {
      ray_collect(do.call(ray_arrange, list(rt, ...)))$at
    }
    given <- df$at[rows]
    by_i <- given[order(df$i[rows])]
    for (key in keys) {
      label <- deparse(key)
      expect_identical(order_of(key), given, label = label)
      expect_identical(order_of(key, quote(i)), by_i, label = label)
      expect_identical(order_of(quote(i), key), by_i, label = label)
      expect_identical(order_of(key, key, quote(i)), by_i, label = label)
    }
  }
  # A value from R is a mistake still.
  expect_error(ray_arrange(rt, 5L), class = "zuray_argument_error")
  expect_error(ray_arrange(rt, i, NA), class = "zuray_argument_error")
})
