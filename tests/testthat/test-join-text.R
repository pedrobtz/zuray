# Rayforce's own joins by time, as text for ray_eval(). The verbs keep away from what
# patches 0018 and 0019 put right (#28), so only text can show it.

test_that("an as-of join reads the time of each table by its own type", {
  skip_if_not_installed("data.table")
  withr::local_seed(28)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  same <- comparable_times()
  joins <- c(
    "(at (asof-join [k at] a b) 'i)",
    "(at (window-join a b [k] 'at) 'i)"
  )
  check <- function(left, right, n, m) {
    a <- list(k = sample(3L, n, TRUE), at = some_times(left, n))
    b <- list(k = sample(3L, m, TRUE), at = some_times(right, m))
    ranks <- time_ranks(a$at, b$at)
    want <- rolled(a$k, ranks[[1]], b$k, ranks[[2]])
    for (join in joins) {
      got <- ray_eval(
        join,
        a = typed_times(a, at = left),
        b = typed_times(c(b, list(i = seq_len(m))), at = right)
      )
      expect_identical(got, want, label = paste(join, left, right, n))
    }
  }
  for (threads in 1:2) {
    ray_set_threads(threads)
    for (left in rownames(same)) {
      for (right in colnames(same)[same[left, ]]) {
        check(left, right, 40, 30)
      }
      n <- unless_torture(3000, 50)
      check(left, left, n, n)
    }
    check("I32", "TIMESTAMP", n, n)
    check("TIME", "I64", n, n)
    check("F32", "F64", n, n)
  }
})

test_that("a window reads the times and its ends by their own types", {
  skip_if_not_installed("data.table")
  withr::local_seed(29)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  same <- comparable_times()
  check <- function(ends, right, n, m) {
    a <- list(
      k = sample(3L, n, TRUE),
      at = integer(n),
      lo = some_times(ends, n),
      hi = some_times(ends, n)
    )
    b <- list(k = sample(3L, m, TRUE), at = some_times(right, m))
    ranks <- time_ranks(a$lo, a$hi, b$at)
    want <- in_windows(a$k, ranks[[1]], ranks[[2]], b$k, ranks[[3]])
    got <- ray_eval(
      "(window-join1 [k at] (list (at a 'lo) (at a 'hi)) a b
         {rows: (count i) first: (first i) last: (last i)})",
      a = typed_times(a, lo = ends, hi = ends),
      b = typed_times(c(b, list(i = seq_len(m))), at = right)
    )
    label <- paste("a window of", ends, "on", right, n)
    expect_identical(
      as.integer(as.character(got$rows)),
      want$rows,
      label = label
    )
    expect_identical(got$first, want$first, label = label)
    expect_identical(got$last, want$last, label = label)
  }
  for (threads in 1:2) {
    ray_set_threads(threads)
    for (ends in rownames(same)) {
      for (right in colnames(same)[same[ends, ]]) {
        check(ends, right, 40, 30)
      }
    }
    n <- unless_torture(2100, 50)
    for (type in c("I16", "TIME", "TIMESTAMP", "F32", "F64")) {
      check(type, type, n, n)
    }
  }
})

test_that("doubles are times in the order of their values", {
  # Each is there twice, and -0 is 0.
  x <- c(-1e308, -1e300, -1.5, -1, -5e-324, -0, 0, 5e-324, 1, 1.5, 1e300, 1e308)
  a <- ray_table(data.frame(k = 1L, at = c(x, -2, 0.5, 2, NA)))
  b <- ray_table(data.frame(k = 1L, at = c(rev(x), x), i = seq_len(24)))
  expect_identical(
    ray_eval("(at (asof-join [k at] a b) 'i)", a = a, b = b),
    c(13:17, 19L, 19:24, 14L, 20L, 22L, NA)
  )
})

test_that("times that do not compare are refused by both joins", {
  same <- comparable_times()
  tables <- function(left, right) {
    a <- list(k = 1:2, at = c(1, 1))
    list(
      a = typed_times(a, at = left),
      b = typed_times(c(a, list(i = 1:2)), at = right)
    )
  }
  texts <- c(
    "(asof-join [k at] a b)",
    "(window-join a b [k] 'at)",
    "(window-join [k at] (list (at a 'at) (at a 'at)) a b {n: (count i)})",
    "(window-join1 [k at] (list (at a 'at) (at a 'at)) a b {n: (count i)})"
  )
  for (left in rownames(same)) {
    for (right in colnames(same)[!same[left, ]]) {
      two <- tables(left, right)
      for (text in texts) {
        e <- expect_error(
          ray_eval(text, a = two$a, b = two$b),
          class = "zuray_engine_error"
        )
        expect_identical(e$code, "type", info = paste(left, right, text))
      }
    }
  }
  # A name is no time, and a table without rows compares with any.
  names <- ray_table(data.frame(k = 1:2, at = c("a", "b"), i = 1:2))
  for (text in texts) {
    e <- expect_error(
      ray_eval(text, a = names, b = names),
      class = "zuray_engine_error"
    )
    expect_identical(e$code, "type", info = text)
  }
  two <- tables("DATE", "TIMESTAMP")
  none <- ray_eval("(take b 0)", b = two$b)
  for (text in texts) {
    expect_identical(nrow(ray_eval(text, a = two$a, b = none)), 2L)
  }
})

test_that("a stored table's times are read by their type, whatever its parts", {
  skip_if_not_installed("data.table")
  withr::local_seed(30)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  n <- unless_torture(6000, 60)
  # Rayforce joins day by day where both tables are in days, so times go up with
  # them. A day has many rows of one time, and zeros of both signs.
  part <- sort(rep_len(0:2, n))
  steps <- part * 40L + sample(-60:-21, n, TRUE)
  zeros <- steps / 4
  zeros[abs(steps) < 4] <- sample(c(-0, 0), sum(abs(steps) < 4), TRUE)
  times <- list(
    integer = steps,
    double = zeros,
    datetime = as.POSIXct("2026-01-05", tz = "UTC") + steps
  )
  days <- "(at (asof-join [k at] (select {k: k at: %s from: a})
             (select {k: k at: %s i: i from: b})) 'i)"
  for (type in names(times)) {
    b <- data.frame(day = as.Date("2026-01-05") + part, k = sample(4L, n, TRUE))
    b$at <- times[[type]]
    b$i <- seq_len(n)
    a <- b[sort(sample(n, n / 2)), c("day", "k", "at")]
    ranks <- time_ranks(as.numeric(a$at), as.numeric(b$at))
    want <- rolled(a$k, ranks[[1]], b$k, ranks[[2]])
    in_days <- lapply(list(a, b), function(df) {
      dir <- local_store()
      ray_write_splayed(ray_table(df), dir, partition_by = "day")
      ray_open(dir)
    })
    dir <- local_store()
    ray_write_splayed(ray_table(b), dir)
    joins <- c("(at (asof-join [k at] a b) 'i)", sprintf(days, "at", "at"))
    if (type == "integer") {
      joins <- c(joins, sprintf(days, "(as 'I16 at)", c("at", "(as 'I64 at)")))
    }
    for (threads in 1:2) {
      ray_set_threads(threads)
      for (join in joins) {
        for (left in list(ray_table(a), in_days[[1]])) {
          for (right in list(ray_table(b), in_days[[2]], ray_open(dir))) {
            got <- ray_eval(join, a = left, b = right)
            expect_identical(got, want, label = paste(type, join))
          }
        }
      }
    }
  }
})

test_that("a window join takes a table in days as it takes any other", {
  skip_if_not_installed("data.table")
  withr::local_seed(32)
  n <- unless_torture(2100, 40)
  b <- data.frame(day = as.Date("2026-01-05") + sort(rep_len(0:2, n)))
  b$k <- sample(4L, n, TRUE)
  b$at <- sample(-50:50, n, TRUE)
  b$v <- sample(c(1:9, NA), n, TRUE)
  dir <- local_store()
  ray_write_splayed(ray_table(b), dir, partition_by = "day")
  tables <- list(ray_table(b), ray_open(dir))
  want <- in_windows(b$k, b$at - 5L, b$at, b$k, b$at)
  text <- "(window-join1 [k at] (list (- (at a 'at) 5i) (at a 'at)) a b
             {rows: (count v) s: (sum v)})"
  plain <- ray_eval(text, a = tables[[1]], b = tables[[1]])
  expect_identical(as.integer(as.character(plain$rows)), want$rows)
  for (a in tables) {
    for (right in tables) {
      got <- ray_eval(text, a = a, b = right)
      expect_identical(got[names(plain)], plain)
    }
  }
})

test_that("a window picks a value of every type, and none where it has no rows", {
  withr::local_seed(31)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  types <- rownames(comparable_times())
  funs <- list(
    min = min,
    max = max,
    first = function(x) x[1],
    last = function(x) x[length(x)]
  )
  text <- "(select {m: (as '%s m) from: (window-join1 [k at]
             (list (at a 'lo) (at a 'hi)) a b {m: (%s v)})})"
  for (threads in 1:2) {
    ray_set_threads(threads)
    # The engine shares out 2,048 rows or more.
    for (n in c(60, unless_torture(2100, 60))) {
      a <- list(
        k = sample(4L, n, TRUE),
        at = integer(n),
        lo = sample(20L, n, TRUE)
      )
      a$hi <- a$lo + sample(-1:3, n, TRUE)
      b <- list(k = sample(3L, 50, TRUE), at = sample(20L, 50, TRUE))
      by_time <- order(b$at)
      rows <- lapply(seq_len(n), function(i) {
        inside <- b$k == a$k[i] & b$at >= a$lo[i] & b$at <= a$hi[i]
        by_time[inside[by_time]]
      })
      expect_setequal(pmin(lengths(rows), 2L), 0:2)
      for (type in types) {
        v <- some_times(type, 50)
        read <- if (type %in% c("F32", "F64")) "F64" else "I32"
        # These two have no missing value: they are FALSE or 0, as from a select of no rows.
        none <- if (type %in% c("BOOL", "U8")) 0 else NA
        for (fun in names(funs)) {
          want <- vapply(
            rows,
            function(i) {
              x <- v[i][!is.na(v[i])]
              as.numeric(if (length(x)) funs[[fun]](x) else none)
            },
            1
          )
          # What is in memory that the result does not write.
          ray_eval("(count (take (as 'U8 [170]) 100000))")
          got <- ray_eval(
            sprintf(text, read, fun),
            a = typed_times(a),
            b = typed_times(c(b, list(v = v)), v = type)
          )
          got <- as.numeric(got$m)
          expect_identical(got, want, label = paste(fun, type, n))
        }
      }
    }
  }
  b <- ray_table(data.frame(k = 1L, at = 1L, l = TRUE))
  for (fun in names(funs)) {
    select <- sprintf("(at (select {m: (%s l) from: (take b 0)}) 'm)", fun)
    window <- sprintf(
      "(at (window-join1 [k at] (list [5i] [6i]) b b {m: (%s l)}) 'm)",
      fun
    )
    expect_identical(ray_eval(select, b = b), FALSE)
    expect_identical(ray_eval(window, b = b), FALSE)
  }
})

test_that("an average or variance in a window does not wrap round or cancel", {
  skip_if_not_installed("zuint")
  withr::local_seed(33)
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  int64 <- function(x) zuint::int64(ifelse(is.na(x), NA, sprintf("%.0f", x)))
  start <- as.POSIXct("2026-01-05", tz = "UTC")
  since <- as.numeric(start) - as.numeric(as.POSIXct("2000-01-01", tz = "UTC"))
  text <- "(window-join1 [k at] (list (take [1i] n) (take [99999i] n)) b b
             {o1: (avg v) o2: (var v) o3: (var_pop v) o4: (stddev v) o5: (dev v)})"
  for (threads in 1:2) {
    ray_set_threads(threads)
    for (n in c(12, unless_torture(2100, 12))) {
      # A key with one value and nothing else, and one with none.
      k <- rep_len(1:4, n)
      s <- sample(c(-9:9, NA), n, TRUE)
      s[k == 4] <- NA
      s[k == 3][-1] <- NA
      s[c(1, 3, 5, 9)] <- c(1, 2, NA, 4)
      # The values are `from` and small whole numbers of steps, so that R computes
      # with those alone. Of the third case two are more than 2^63 apart.
      most <- 2^63 - 1024
      cases <- list(
        list(v = int64(2^62 + s * 2048), from = 2^62, step = 2048),
        list(v = int64(-2^62 + s * 2048), from = -2^62, step = 2048),
        list(v = int64(sign(s) * most), from = 0, step = most, signs = sign(s)),
        list(v = int64(1e10 + s), from = 1e10, step = 1),
        list(v = 2e9L + as.integer(s), from = 2e9, step = 1),
        list(v = start + s, from = since * 1e9, step = 1e9),
        list(v = 1e15 + s, from = 1e15, step = 1),
        list(v = -1e9 + s / 8, from = -1e9, step = 1 / 8)
      )
      for (case in cases) {
        steps <- if (is.null(case$signs)) s else case$signs
        want <- vapply(
          split(steps, k),
          function(x) {
            x <- x[!is.na(x)]
            if (length(x) == 0) {
              return(rep(NA_real_, 5))
            }
            var <- c(stats::var(x), mean((x - mean(x))^2)) * case$step^2
            c(case$from + sum(x) / length(x) * case$step, var, sqrt(var))
          },
          numeric(5)
        )
        want <- unname(want[, k])
        got <- ray_eval(
          text,
          b = typed_times(list(k = k, at = seq_len(n), v = case$v)),
          n = as.integer(n)
        )
        got <- vapply(
          sprintf("o%d", 1:5),
          \(o) as.numeric(got[[o]]),
          numeric(n)
        )
        got <- unname(t(got))
        expect_identical(is.na(got), is.na(want))
        # A variance of equal values is 0, and nothing near it.
        off <- abs(got - want) / ifelse(want == 0, 1, abs(want))
        label <- paste("the distance at", case$from)
        # The average of doubles is of their sum, which is rounded as it grows.
        near <- if (is.object(case$v) || is.integer(case$v)) 3e-16 else 1e-13
        expect_lt(max(off[1, ], na.rm = TRUE), near, label = label)
        expect_lt(max(off[-1, ], na.rm = TRUE), 1e-12, label = label)
      }
    }
  }
})

test_that("a window's sum and average are those of the engine's groups", {
  skip_if_not_installed("zuint")
  withr::local_seed(34)
  digits <- c(
    "9223372036854775807",
    "-9223372036854775807",
    "4611686018427387905"
  )
  for (n in c(30, unless_torture(2100, 30))) {
    b <- typed_times(list(
      k = sample(5L, n, TRUE),
      at = seq_len(n),
      v = zuint::int64(sample(c(digits, "3", "-7", NA), n, TRUE))
    ))
    aggs <- "s: (sum v) p: (prod v) a: (avg v)"
    # A sum and a product of integers wrap round there, and so they do here.
    groups <- ray_eval(sprintf("(select {%s from: b by: k})", aggs), b = b)
    window <- "(window-join1 [k at] (list (take [0i] n) (take [99999i] n)) b b {%s})"
    got <- ray_eval(sprintf(window, aggs), b = b, n = as.integer(n))
    for (name in c("s", "p", "a")) {
      want <- groups[[name]][match(got$k, groups$k)]
      expect_identical(
        format(got[[name]], digits = 17),
        format(want, digits = 17)
      )
    }
  }
})

test_that("a window join refuses what it would leave out or give as null", {
  b <- ray_table(data.frame(k = 1L, at = 1:3, v = c(1L, 5L, 3L)))
  run <- function(aggs) {
    text <- "(window-join1 [k at] (list (at b 'at) (at b 'at)) b b %s)"
    ray_eval(sprintf(text, aggs), b = b)
  }
  code <- function(aggs) {
    e <- expect_error(run(aggs), class = "zuray_engine_error", info = aggs)
    e$code
  }
  # No column and an aggregate, or more than that.
  other <- c(
    "(sum (* v 2))",
    "(+ 1 (sum v))",
    "(sum v v)",
    "(count)",
    "(sum 'v)",
    "(sum 5)",
    "5",
    "'v",
    "[1 2]",
    "(fn [x] x)"
  )
  for (expr in other) {
    expect_identical(code(sprintf("{m: %s}", expr)), "nyi", info = expr)
    expect_identical(code(sprintf("{n: (count v) m: %s}", expr)), "nyi")
  }
  # An aggregate that no window computes.
  for (fun in c("med", "mode", "nope", "neg")) {
    expect_identical(code(sprintf("{m: (%s v)}", fun)), "domain", info = fun)
  }
  for (aggs in c("5", "[1 2]", "v", "(list 1 2)", "(sum v)")) {
    expect_identical(code(aggs), "type", info = aggs)
  }
  expect_identical(nrow(run("{}")), 3L)
  expect_snapshot(error = TRUE, {
    run("{n: (count v) mean2: (avg (* v v))}")
    run("{mid: (med v)}")
    run("(sum v)")
  })
})

test_that("a join that is refused says which types it cannot compare", {
  a <- ray_table(data.frame(k = 1L, at = as.Date("2026-01-05")))
  b <- as.POSIXct("2026-01-05", tz = "UTC")
  b <- ray_table(data.frame(k = 1L, at = b, v = 1L))
  expect_snapshot(error = TRUE, {
    ray_eval("(asof-join [k at] a b)", a = a, b = b)
    ray_eval(
      "(window-join [k at] (list (at a 'at) (at a 'at)) a b {n: (count v)})",
      a = a,
      b = b
    )
  })
})
