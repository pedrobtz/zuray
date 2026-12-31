test_that("a column that verbs pass on comes back as from its table", {
  types <- column_types()
  # Row names, and names of elements, go.
  types$named <- unname(types$named)
  exact <- if (has_package("zutempo")) list(NULL, "zutempo") else list(NULL)
  for (times in exact) {
    if (!is.null(times)) {
      # The others are no time of day.
      types$hms <- types$hms[c(1:4, 7)]
    }
    for (name in names(types)) {
      df <- one_column(types[[name]])
      df$row <- seq_len(.row_names_info(df, 2L))
      rt <- ray_table(df)
      q <- ray_filter(rt, row != 2L) |>
        ray_select(y = x, row, x) |>
        ray_filter(row > 0L) |>
        ray_arrange(desc(row))
      rows <- rev(setdiff(df$row, 2L))
      # Text that was no factor gets the levels that the result has.
      for (factors in c(FALSE, if (is.factor(types[[name]])) TRUE)) {
        back <- function(x) {
          as.data.frame(x, stringsAsFactors = factors, times = times)
        }
        whole <- back(rt)
        got <- back(q)
        expect_identical(got$x, whole$x[rows], label = name)
        expect_identical(got$y, whole$x[rows], label = name)
        none <- back(ray_filter(rt, FALSE))
        expect_identical(none$x, whole$x[0], label = name)
      }
      expect_identical(
        ray_collect(q, times = times),
        as.data.frame(q, times = times),
        label = name
      )
    }
  }
})

test_that("row names and names of elements do not go through a query", {
  df <- data.frame(row.names = c("p", "q", "r"), i = 1:3)
  df$x <- c(a = 1, b = 2, c = 3)
  df$day <- c(a = .Date(1), b = .Date(2), c = .Date(3))
  got <- ray_collect(ray_filter(ray_table(df), i > 1L))
  expect_identical(got, data.frame(i = 2:3, x = c(2, 3), day = .Date(c(2, 3))))
  expect_null(names(got$x))
  # A value's name is not one of the column.
  one <- c(a = 5)
  got <- ray_collect(ray_select(ray_table(df), one = one))
  expect_identical(got, data.frame(one = c(5, 5, 5)))
})

test_that("a computed column does not take the class of one it replaces", {
  df <- data.frame(day = as.Date("2026-01-05") + 0:1, x = 1:2)
  df$at <- as.POSIXct(c(0, 60), tz = "Europe/Lisbon")
  noon <- as.POSIXct("2026-01-05 12:00", tz = "Asia/Tokyo")
  q <- ray_select(ray_table(df), day = x + 1L, at = day, x = at, noon = noon)
  want <- data.frame(day = 2:3, at = df$day, x = df$at, noon = rep(noon, 2))
  expect_identical(ray_collect(q), want)
  # Nor when the engine gives another type than the query expects.
  q$columns[[2]]$type <- "TIMESTAMP"
  expect_identical(ray_collect(q)$at, df$day)
  q$columns[[1]]$type <- "B8"
  q$columns[[1]]$template <- list(attributes = NULL, storage = "logical")
  expect_identical(ray_collect(q)$day, 2:3)
})

test_that("a value from R becomes a column of its type, also without rows", {
  types <- column_types()
  for (rows in c(0, 3)) {
    rt <- ray_table(data.frame(x = seq_len(rows)))
    for (name in setdiff(names(types), "named")) {
      x <- types[[name]]
      last <- if (is.list(x)) length(x$hours) else length(x)
      for (value in list(x[1], x[last])) {
        got <- as.data.frame(
          ray_select(rt, value = value),
          stringsAsFactors = is.factor(x)
        )
        expect_identical(got$value, value[rep(1, rows)], label = name)
      }
    }
  }
  rt <- ray_table(data.frame(x = 1:2))
  got <- ray_collect(ray_select(
    rt,
    a = NA,
    b = TRUE,
    c = "a\"b",
    d = 1 / 3,
    e = -2L
  ))
  want <- data.frame(a = NA, b = TRUE, c = "a\"b", d = 1 / 3, e = -2L)[
    c(1, 1),
  ]
  rownames(want) <- NULL
  expect_identical(got, want)
})

test_that("filters, selections and sorts add up in the order they are given", {
  df <- data.frame(x = 1:10, y = 10:1, s = rep(c("a", "b"), 5))
  rt <- ray_table(df)
  step <- ray_filter(rt, x > 2L)
  both <- ray_filter(step, y > 2L)
  expect_identical(ray_collect(both)$x, 3:8)
  # Adding to a query leaves it as it was.
  expect_identical(ray_collect(step)$x, 3:10)
  # A filter after a selection sees what that made, and only that.
  half <- ray_select(both, s, z = x * 2L)
  expect_identical(ray_collect(ray_filter(half, z > 12L))$z, c(14L, 16L))
  expect_error(ray_filter(half, x > 1L), class = "zuray_argument_error")
  again <- ray_select(half, z = z + 1L)
  expect_identical(ray_collect(again), data.frame(z = 3:8 * 2L + 1L))
  # NA in a condition drops the row, in one filter and over two.
  some <- ray_table(data.frame(x = c(1L, NA, 3L), y = c(NA, 2L, 3L)))
  expect_identical(ray_collect(ray_filter(some, x > 0L & y > 0L))$x, 3L)
  twice <- ray_filter(ray_filter(some, x > 0L), y > 0L)
  expect_identical(ray_collect(twice)$x, 3L)
  # A condition that no column decides.
  expect_identical(nrow(ray_collect(ray_filter(rt, TRUE))), 10L)
  expect_identical(nrow(ray_collect(ray_filter(rt, FALSE))), 0L)
  expect_identical(nrow(ray_collect(ray_filter(rt, NA))), 0L)
})

test_that("a query can have many steps, and 63 values beside its table", {
  rt <- ray_table(data.frame(x = c(3, 1, 2)))
  q <- rt
  for (i in 1:40) {
    q <- ray_arrange(ray_select(ray_filter(q, x > 0), x = x + 1), x)
  }
  expect_identical(ray_collect(q)$x, c(41, 42, 43))
  # No third can be written in Rayfall, so each is a value.
  thirds <- function(n) {
    exprs <- lapply(seq_len(n), function(i) call("<", quote(x), i + 1 / 3))
    names(exprs) <- sprintf("e%d", seq_len(n))
    ray_collect(do.call(ray_select, c(list(rt), exprs)))
  }
  got <- thirds(63)
  expect_identical(got$e1, c(FALSE, TRUE, FALSE))
  expect_identical(got$e63, rep(TRUE, 3))
  expect_error(thirds(64), class = "zuray_engine_error")
})

test_that("a table without rows or without columns goes through the verbs", {
  empty <- ray_table(data.frame(x = integer(), s = character()))
  q <- ray_filter(empty, x > 1L & s == "a") |>
    ray_select(s, y = x + 1L, z = x / 2, l = x > 1L) |>
    ray_arrange(desc(y), s)
  want <- data.frame(
    s = character(),
    y = integer(),
    z = double(),
    l = logical()
  )
  expect_identical(ray_collect(q), want)
  # A filter that keeps nothing, and what the engine computes row by row then.
  rt <- ray_table(data.frame(x = 1:2, s = c("a", NA)))
  one <- "a"
  q <- ray_select(ray_filter(rt, x > 9L), s, k = one, n = is.na(s))
  want <- data.frame(s = character(), k = character(), n = logical())
  expect_identical(ray_collect(q), want)
  q <- ray_arrange(ray_filter(q, n | s == k), n, desc(s))
  expect_identical(ray_collect(q), want)
  none <- ray_table(data.frame())
  expect_identical(ray_collect(none), data.frame())
  expect_identical(ray_collect(ray_filter(none, FALSE)), data.frame())
})

test_that("a value from R is the same as a column of it, in every verb (#66)", {
  skip_on_cran() # it takes long
  # Each on a table with a column `x`, once with `value` as a column too, `v`.
  value <- NULL
  verbs <- list(
    equal = alist(ray_filter(rt, x == value), ray_filter(rt, x == v)),
    unequal = alist(ray_filter(rt, value != x), ray_filter(rt, v != x)),
    select = alist(
      ray_select(rt, i, w = value, m = is.na(value)),
      ray_select(rt, i, w = v, m = is.na(v))
    ),
    arrange = alist(
      ray_arrange(ray_select(rt, i, x, w = value), w, desc(i)),
      ray_arrange(ray_select(rt, i, x, w = v), w, desc(i))
    ),
    keys = alist(
      ray_group(ray_select(rt, i, w = value), "w", n = n()),
      ray_group(ray_select(rt, i, w = v), "w", n = n())
    ),
    group = alist(
      ray_group(rt, "i", n = sum(x == value), w = value),
      ray_group(rt, "i", n = sum(x == v), w = first(v))
    ),
    join = alist(
      ray_join(rt, ray_select(rt, i, w = value), "i", "left"),
      ray_join(rt, ray_select(rt, i, w = v), "i", "left")
    ),
    matched = alist(
      ray_join(ray_select(rt, i, x = value), ray_select(rt, x, j = i), "x"),
      ray_join(ray_select(rt, i, x = v), ray_select(rt, x, j = i), "x")
    ),
    asof = alist(
      ray_asof_join(rt, ray_select(rt, i, w = value), NULL, "i"),
      ray_asof_join(rt, ray_select(rt, i, w = v), NULL, "i")
    ),
    window = alist(
      ray_window_join(rt, rt, NULL, "i", c(-1L, 1L), n = sum(x == value)),
      ray_window_join(rt, rt, NULL, "i", c(-1L, 1L), n = sum(x == v))
    ),
    pivot = alist(
      ray_pivot(ray_select(rt, i, j = i, w = value), "i", "j", "w", "first"),
      ray_pivot(ray_select(rt, i, j = i, w = v), "i", "j", "w", "first")
    )
  )
  types <- column_types()
  for (type in unless_torture(names(types), "character")) {
    x <- types[[type]]
    n <- count_values(x)
    # The value with rows that are equal to it, and NA.
    for (at in c(1L, n)) {
      value <- values_at(x, at)
      df <- data.frame(i = seq_len(n))
      df$x <- values_at(x, seq_len(n))
      df$v <- values_at(x, rep(at, n))
      full <- ray_table(df)
      for (rt in list(full, ray_filter(full, i > n), ray_table(df[0, ]))) {
        for (verb in names(verbs)) {
          got <- lapply(verbs[[verb]], function(expr) {
            q <- eval(expr)
            got <- tryCatch(
              as.data.frame(q, stringsAsFactors = TRUE),
              zuray_error = conditionMessage
            )
            got$v <- NULL
            got
          })
          expect_s3_class(got[[2]], "data.frame")
          expect_identical(got[[1]], got[[2]], label = paste(type, at, verb))
        }
      }
    }
  }
})

test_that("a column computed from no rows has its type for the next verb (#53)", {
  df <- data.frame(
    a = c("x", "y"),
    b = c("y", "x"),
    c = c("y", "y"),
    f = factor(c("x", "y")),
    o = factor(c("x", "y"), ordered = TRUE),
    l = c(TRUE, FALSE),
    i = 1:2,
    x = c(1.5, -2),
    day = as.Date("2024-01-01") + 0:1,
    at = .POSIXct(1:2, "UTC"),
    span = as.difftime(1:2, units = "mins")
  )
  full <- ray_table(df, strings = c("b", "o"))
  tables <- list(
    ray_table(df[0, ], strings = c("b", "o")),
    ray_filter(full, i > 5L)
  )
  # Text as symbols (`a` and `c`) and as strings, in each pair.
  exprs <- c(
    list(quote(a < b), quote(a == b), quote(b > a), quote(!(a == b))),
    list(quote(f == b), quote(a == c), quote(b == "x"), quote(a < b & l)),
    list(quote(a %in% "x"), quote(b %in% "x"), quote(is.na(a)), quote(i > x)),
    list(quote(-i), quote(i + 1L), quote(i / 2L), quote(x %% 2), quote(x^2)),
    list(quote(l | i > 1L), quote(is.na(i) + 1L), "k", TRUE, NA, 1.5, 2L),
    list(quote(a), quote(b), quote(f), quote(o), quote(l), quote(x)),
    list(quote(day), quote(at), quote(span), quote(day > at))[-4]
  )
  keep <- lapply(c("a", "b", "f", "l", "i", "x"), as.name)
  select <- function(rt, expr) {
    do.call(ray_select, c(list(rt), keep, list(new = expr)))
  }
  verbs <- list(
    select = select,
    is.na = function(rt, expr) ray_select(select(rt, expr), w = is.na(new)),
    same = function(rt, expr) ray_select(select(rt, expr), w = new == new),
    filter = function(rt, expr) ray_filter(select(rt, expr), !is.na(new)),
    arrange = function(rt, expr) ray_arrange(select(rt, expr), new, desc(i)),
    keys = function(rt, expr) ray_group(select(rt, expr), "new", n = n()),
    ends = function(rt, expr) {
      ray_group(select(rt, expr), "a", s = first(new), e = last(new))
    },
    join = function(rt, expr) {
      y <- ray_select(select(rt, expr), a, new)
      ray_select(ray_join(rt, y, "a"), a, w = new == new)
    },
    asof = function(rt, expr) {
      y <- ray_select(select(rt, expr), a, i, new)
      ray_select(ray_asof_join(rt, y, "a", "i"), a, w = is.na(new))
    }
  )
  aggregate <- function(fn) {
    force(fn)
    function(rt, expr) {
      do.call(ray_group, list(rt, "i", w = call(fn, expr), n = quote(n())))
    }
  }
  verbs <- c(verbs, lapply(c(first = "first", last = "last"), aggregate))
  for (expr in exprs[seq_len(unless_torture(length(exprs), 3))]) {
    for (verb in names(verbs)) {
      # What it is with rows, or that there is no such query.
      want <- tryCatch(
        ray_collect(verbs[[verb]](full, expr))[0, , drop = FALSE],
        zuray_argument_error = identity
      )
      if (inherits(want, "error")) {
        next
      }
      row.names(want) <- NULL
      for (rt in tables) {
        got <- ray_collect(verbs[[verb]](rt, expr))
        expect_identical(got, want, label = paste(verb, deparse(expr)))
      }
    }
  }
})

test_that("an aggregate of a comparison of two kinds of text has a type (#53)", {
  df <- data.frame(a = c("x", "y"), b = c("y", "y"), i = 1:2)
  full <- ray_table(df, strings = "b")
  none <- ray_filter(full, i > 5L)
  for (fn in c("max", "min", "first", "last", "sum", "mean")) {
    for (by in list(NULL, "a", "b", c("a", "i"))) {
      group <- function(rt) {
        w <- call(fn, quote(a == b))
        ray_collect(do.call(ray_group, list(rt, by, w = w, n = quote(n()))))
      }
      got <- group(none)
      want <- group(full)
      label <- paste(fn, paste(by, collapse = " "))
      expect_identical(lapply(got, class), lapply(want, class), label = label)
      expect_identical(nrow(got), if (is.null(by)) 1L else 0L, label = label)
      if (is.null(by)) {
        same <- df$a == df$b
        r <- switch(
          fn,
          first = same[1],
          last = same[2],
          do.call(fn, list(same))
        )
        expect_equal(want$w, r, ignore_attr = TRUE, label = label)
      }
    }
  }
})

test_that("ray_select() refuses what gives no column, or two of one name", {
  rt <- ray_table(data.frame(x = 1:2, s = c("a", "b")))
  expect_snapshot(error = TRUE, {
    ray_select(rt)
    ray_select(rt, z)
    ray_select(rt, x + 1L)
    ray_select(rt, 1L)
    ray_select(rt, x, x)
    ray_select(rt, s = x, s)
    ray_select(rt, x, )
    ray_select(rt, y = s + 1)
    ray_filter(rt)
    ray_filter(rt, )
    ray_select(1:3, x)
    ray_filter(1:3, x)
  })
  wrong <- function(expr) expect_error(expr, class = "zuray_argument_error")
  wrong(ray_select(rt))
  wrong(ray_select(rt, z))
  wrong(ray_select(rt, x + 1L))
  wrong(ray_select(rt, x, x))
  wrong(ray_select(rt, s = x, s))
  wrong(ray_select(rt, x, ))
  wrong(ray_filter(rt))
  expect_error(ray_select(rt, y = NULL), class = "zuray_value_error")
})

test_that("ray_collect() checks `times` before the query runs", {
  q <- ray_filter(ray_table(data.frame(x = 1)), x > 0)
  q$from <- "no_such_table"
  for (times in list("base", NA, c("zutempo", "zutempo"), 1, character())) {
    expect_error(ray_collect(q, times = times), class = "zuray_argument_error")
    expect_error(
      as.data.frame(q, times = times),
      class = "zuray_argument_error"
    )
  }
  expect_error(ray_collect(q), class = "zuray_engine_error")
})

test_that("a query is run again, also when its table is gone from R", {
  withr::local_seed(1)
  x <- sample(1e5)
  rt <- ray_table(data.frame(x = x))
  q <- ray_filter(rt, x > 5000L)
  want <- x[x > 5000L]
  expect_identical(ray_collect(q)$x, want)
  rm(rt)
  gc()
  expect_identical(ray_collect(q)$x, want)
  # A query that is added to, after it has run.
  expect_identical(ray_collect(ray_arrange(q, x))$x, sort(want))
  # Running it leaves nothing behind in the engine.
  gc()
  before <- used_bytes()
  for (i in 1:20) {
    ray_collect(q)
  }
  expect_lte(used_bytes(), before)
})

test_that("a query stopped half-way gives nothing and can be run again", {
  withr::local_seed(2)
  rt <- ray_table(data.frame(x = stats::runif(3e5)))
  q <- ray_arrange(ray_filter(rt, x > 0.1), x %% 0.01, desc(x))
  want <- ray_collect(q)
  gc()
  before <- used_bytes()
  # Stopped by a call and not by a clock, which would also run during R's part.
  stopped <- function(during = FALSE, after = FALSE) {
    calls <- 0
    stop_now <- function() {
      calls <<- calls + 1
      .Call(zuray_test_stop)
    }
    own <- eval_handle
    local_mocked_bindings(eval_handle = function(text, values, call) {
      hook <- function(wanted) if (wanted) stop_now
      own(text, values, call, during = hook(during), after = hook(after))
    })
    value <- "none"
    kind <- raised(value <- ray_collect(q))
    list(kind = kind, value = value, called = calls > 0)
  }
  nothing <- list(kind = "zuray_interrupt", value = "none", called = TRUE)
  expect_identical(stopped(during = TRUE), nothing)
  expect_identical(stopped(after = TRUE), nothing)
  expect_lte(used_bytes(), before)
  expect_identical(ray_collect(q), want)
})

test_that("a query from a file or of an unloaded engine is refused", {
  q <- ray_filter(ray_table(data.frame(x = 1:3)), x > 1L)
  path <- withr::local_tempfile()
  saveRDS(q, path)
  stale <- readRDS(path)
  expect_error(ray_collect(stale), class = "zuray_handle_error")
  expect_error(ray_collect(ray_select(stale, x)), class = "zuray_handle_error")
  # Its text needs no engine.
  expect_identical(ray_explain(stale), ray_explain(q))
  skip_if_not_installed("callr")
  kind <- in_process(function() {
    q <- ray_filter(ray_table(data.frame(x = 1:3)), x > 1L)
    collect <- ray_collect
    unloadNamespace("zuray")
    tryCatch(collect(q), error = function(e) class(e)[1])
  })
  expect_identical(kind, "zuray_handle_error")
})

test_that("as.data.frame() and as_tibble() run a query", {
  df <- data.frame(s = c("a", "b", "a"), x = c(1, 2, 3))
  q <- ray_filter(ray_table(df), x > 1)
  got <- as.data.frame(q, row.names = c("p", "q"), stringsAsFactors = TRUE)
  want <- data.frame(
    s = factor(c("b", "a")),
    x = c(2, 3),
    row.names = c("p", "q")
  )
  expect_identical(got, want)
  skip_if_not_installed("tibble")
  tbl <- tibble::as_tibble(q)
  expect_identical(tbl, tibble::tibble(s = c("b", "a"), x = c(2, 3)))
  skip_without_zutempo()
  at <- zutempo::instant("2024-02-29T12:34:56.123456789Z")
  q <- ray_select(ray_table(one_column(at)), x)
  expect_identical(tibble::as_tibble(q)$x, at)
  day <- data.frame(day = as.Date("2024-02-29"))
  tbl <- tibble::as_tibble(ray_select(ray_table(day), day), times = "zutempo")
  expect_identical(tbl$day, zutempo::plain_date("2024-02-29"))
})

test_that("without zutempo a query's duration is refused in a tibble (#23)", {
  skip_if_not_installed("callr")
  skip_if_not_installed("tibble")
  fields <- c("years", "months", "weeks", "days", "hours", "minutes", "seconds")
  fields <- c(fields, "milliseconds", "microseconds", "nanoseconds")
  span <- setNames(rep(list(numeric(10)), 10), fields)
  span$hours <- as.numeric(1:10)
  span <- structure(span, class = "zutempo_duration")
  result <- in_process(
    function(df) {
      loadNamespace("tibble")
      # No package can be loaded from here on, wherever the library is.
      assign(".lib.loc", tempfile(), environment(.libPaths))
      tibble_of <- function(q) {
        tryCatch(suppressWarnings(tibble::as_tibble(q)), error = identity)
      }
      rt <- ray_table(df)
      list(
        there = requireNamespace("zutempo", quietly = TRUE),
        passed = tibble_of(ray_select(rt, renamed = span)),
        filtered = tibble_of(ray_filter(rt, x > 1L)),
        without = tibble_of(ray_select(rt, x)),
        frame = suppressWarnings(ray_collect(rt))
      )
    },
    list(structure(
      list(x = 1:10, span = span),
      class = "data.frame",
      row.names = 1:10
    ))
  )
  expect_false(result$there)
  expect_s3_class(result$passed, "zuray_value_error")
  expect_identical(result$passed$column, "renamed")
  expect_s3_class(result$filtered, "zuray_value_error")
  expect_identical(result$filtered$column, "span")
  expect_identical(result$without, tibble::tibble(x = 1:10))
  expect_identical(result$frame$span, span)
})
