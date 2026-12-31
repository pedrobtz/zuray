test_that("Ctrl-C stops a group-by", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  result <- interrupt_query(
    "(set g (table [k v] (list (% zt_i 1000000) zt_i)))",
    "(sum (at (select {s: (sum v) c: (count v) m: (max v) from: g by: k}) 's))"
  )
  expect_interrupted(result, function(n) sum(as.numeric(seq_len(n) - 1)))
})

test_that("Ctrl-C stops a sort", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  result <- interrupt_query(
    "(set p (table [v] (list zt_i)))",
    "(sum (== (til n) (at (xasc p ['v]) 'v)))"
  )
  expect_interrupted(result, function(n) n)
})

test_that("Ctrl-C stops an as-of join", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  # Quotes at even times and trades just after, so trade i takes quote i.
  result <- interrupt_query(
    "(set q (table [s ts b] (list (take 'a n) (* 2 (til n)) (til n))))
     (set r (table [s ts] (list (take 'a n) (+ 1 (* 2 (til n))))))",
    "(sum (at (asof-join [s ts] r q) 'b))"
  )
  expect_interrupted(result, function(n) sum(as.numeric(seq_len(n) - 1)))
})

test_that("Ctrl-C stops a window join, whose table would have wrong rows", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  # Window i has the values i - 40 to i, of which there are i + 1 at the start.
  result <- interrupt_query(
    "(set q (table [s ts b] (list (take 'a n) (til n) (til n))))
     (set r (table [s ts] (list (take 'a n) (til n))))
     (set w (list (- (til n) 40) (til n)))",
    "(sum (at (window-join1 [s ts] w r q {c: (count b)}) 'c))"
  )
  expect_interrupted(result, function(n) 41 * n - 820)
})

test_that("Ctrl-C stops an as-of join while it sorts", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  # As above, but neither table is in order.
  result <- interrupt_query(
    "(set q (table [s ts b] (list (take 'a n) (* 2 zt_i) zt_i)))
     (set r (table [s ts] (list (take 'a n) (+ 1 (* 2 (reverse zt_i))))))",
    "(sum (at (asof-join [s ts] r q) 'b))",
    rows = 3e6
  )
  expect_interrupted(result, function(n) sum(as.numeric(seq_len(n) - 1)))
})

test_that("Ctrl-C stops an as-of join while it sorts one table alone", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  # The second is in order. Then the engine sorts the rows of each key apart.
  result <- interrupt_query(
    "(set q (table [s ts b] (list (take 'a n) (* 2 (til n)) (til n))))
     (set r (table [s ts] (list (take 'a n) (+ 1 (* 2 zt_i)))))",
    "(sum (at (asof-join [s ts] r q) 'b))",
    rows = 1e7
  )
  expect_interrupted(result, function(n) sum(as.numeric(seq_len(n) - 1)))
})

test_that("Ctrl-C stops a window join while it sorts", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  # Few windows, so nearly all of the time is for the sort. Each has 41 rows.
  result <- interrupt_query(
    "(set q (table [s ts b] (list (take 'a n) zt_i (til n))))
     (set r (table [s ts] (list (take 'a 100) (+ 1000 (til 100)))))
     (set w (list (+ 960 (til 100)) (+ 1000 (til 100))))",
    "(sum (at (window-join1 [s ts] w r q {c: (count b)}) 'c))",
    rows = 1e7
  )
  expect_interrupted(result, function(n) 4100)
})

test_that("a stopped as-of or window join returns no table", {
  n <- 50000L
  rt <- ray_table(data.frame(at = seq_len(n), x = as.numeric(seq_len(n))))
  queries <- list(
    asof = ray_asof_join(rt, ray_select(rt, at, y = x), NULL, "at"),
    window = ray_window_join(rt, rt, NULL, "at", c(-200, 0), s = sum(x))
  )
  own <- eval_handle
  # Stopped in the middle, where the engine asks, or when it is done.
  stopped <- function(q, ...) {
    local_mocked_bindings(eval_handle = function(text, values, call) {
      own(text, values, call, ...)
    })
    value <- "none"
    kind <- raised(value <- ray_collect(q))
    list(kind = kind, value = value)
  }
  stop_now <- function() .Call(zuray_test_stop)
  nothing <- list(kind = "zuray_interrupt", value = "none")
  for (q in queries) {
    want <- ray_collect(q)
    expect_identical(stopped(q, during = stop_now), nothing)
    expect_identical(stopped(q, after = stop_now), nothing)
    expect_identical(ray_collect(q), want)
  }
})

test_that("Ctrl-C stops a copy, and leaves nothing of it", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  copies <- expand.grid(
    direction = c("in", "out"),
    exact = c(FALSE, TRUE), # zutempo's times
    stringsAsFactors = FALSE
  )
  for (i in seq_len(nrow(copies))) {
    result <- interrupt_copy(copies$direction[i], copies$exact[i])
    # R's own interrupt where a step of R's was running, which it also is.
    expect_in("interrupt", result$how)
    expect_lt(result$seconds, 1)
    # What the loop held is a whole copy from before, or nothing.
    expect_true(result$whole)
    expect_lt(result$bytes, 1e5)
    expect_true(result$next_copy)
    expect_true(result$table)
  }
})

test_that("a result the engine finished before the interrupt is discarded", {
  gc()
  before <- used_bytes()
  value <- "none"
  stop_now <- function() .Call(zuray_test_stop)
  for (src in c("(til 1000000)", "(+ 1 2)", "zt_no_such_name")) {
    kind <- raised(value <- eval_with(src, after = stop_now))
    expect_identical(kind, "zuray_interrupt")
  }
  expect_identical(value, "none")
  # It is freed at once, not when R collects.
  expect_lt(used_bytes() - before, 1e6)
  expect_identical(ray_eval("(+ 1 2)"), int64(3))
})

test_that("an interrupt is not an error, and carries the class", {
  how <- tryCatch(
    eval_with("1", after = function() .Call(zuray_test_stop)),
    error = function(e) "error",
    interrupt = class
  )
  expect_identical(how, c("zuray_interrupt", "interrupt", "condition"))
})

test_that("an interrupt between queries does not stop the next", {
  .Call(zuray_test_stop)
  expect_identical(ray_eval("(+ 1 2)"), int64(3))
})

test_that("SIGINT is the engine's during a query and R's again after it", {
  skip_on_os("windows") # pskill() ends the process there
  skip_if_not_installed("callr")
  # In a new process: this one may ignore SIGINT, as a background job does.
  seen <- in_process(function() {
    signal <- function() {
      tools::pskill(Sys.getpid(), tools::SIGINT)
      Sys.sleep(0.1)
    }
    query <- function(text, after = NULL) {
      zuray:::eval_handle(text, after = after)
    }
    kind <- function(expr) {
      tryCatch(
        {
          expr
          "none"
        },
        condition = function(e) class(e)[1]
      )
    }
    heard <- c(
      during = kind(query("1", signal)),
      then = kind(signal()),
      failed = kind(query("zt_no_such_name")),
      then = kind(signal())
    )
    .Call(zuray:::zuray_test_hear_ctrl_c, FALSE)
    ignored <- c(during = kind(query("1", signal)), then = kind(signal()))
    list(heard = heard, ignored = ignored)
  })
  expect_identical(
    seen$heard,
    c(
      during = "zuray_interrupt",
      then = "interrupt",
      failed = "zuray_engine_error",
      then = "interrupt"
    )
  )
  # What R was told to ignore, a query ignores.
  expect_identical(seen$ignored, c(during = "none", then = "none"))
})

test_that("what R itself would stop for stops the query too", {
  # R looks at a time limit where it looks for the stop button of a graphical
  # console, which sends no signal. The error is lost to the engine's frames.
  # The query is as long as one can be, for it is stopped. slow_query() is not enough:
  # measured while other processes ran, it was over in less than the limit.
  text <- slow_query(250)
  limited <- function() {
    setTimeLimit(elapsed = 0.2, transient = TRUE)
    on.exit(setTimeLimit())
    ray_eval(text)
  }
  capture.output(kind <- raised(limited()), type = "message")
  expect_identical(kind, "zuray_interrupt")
  expect_identical(ray_eval(slow_query(1)), int64(slow_answer))
})
