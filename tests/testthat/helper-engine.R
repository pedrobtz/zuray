# Run `text` with R functions called while the query runs (`during`, at most
# every 50 ms, so only for a query that takes longer) and when it has ended
# but its result has not been returned (`after`).
eval_with <- function(text, during = NULL, after = NULL) {
  value_out(eval_handle(text, during = during, after = after), NULL)
}

used_bytes <- function() ray_runtime_info()$used_bytes

# Whether a suggested package is there, for a test that then has more to try. Where all
# tests should run a missing one is an error: the test would pass with less, and nobody
# would see it.
has_package <- function(package) {
  there <- requireNamespace(package, quietly = TRUE)
  if (!there && identical(Sys.getenv("NOT_CRAN"), "true")) {
    stop("a test needs the package ", package, call. = FALSE)
  }
  there
}

int64 <- function(x) {
  skip_if_not_installed("zuint")
  zuint::int64(x)
}

# A query over a million rows, repeated so that it takes about a second here: a
# build for coverage is sixty times as slow as another. Its answer is the sum of
# the values 0 to 999,999.
slow_query <- function(times = slow_times()) {
  paste(
    "(set zt_slow (table [k v]",
    "  (list (% (* (til 1000000) 7919) 100003) (til 1000000))))",
    strrep(
      "(sum (at (select {s: (sum v) m: (med v) from: zt_slow by: k}) 's))\n",
      times
    )
  )
}
slow_times <- function() {
  if (is.null(slow$times)) {
    once <- function() handle_release(eval_handle(slow_query(1)))
    took <- min(replicate(3, system.time(once())[["elapsed"]]))
    slow$times <- repeats(1, took)
  }
  slow$times
}
slow <- new.env()

# How often to run a query that `took` so many seconds, for it to take `seconds`.
# The clock can read 0 for a short one, on Windows above all, and the engine takes
# at most 256 expressions in one text.
repeats <- function(seconds, took) {
  min(250, max(2, ceiling(seconds / max(took, 0.001))))
}
slow_answer <- sum(0:999999)

# The class of the error or interrupt that `expr` raises, or "none". Not
# expect_condition(), which lets an interrupt through.
raised <- function(expr) {
  tryCatch(
    {
      expr
      "none"
    },
    error = function(e) class(e)[1],
    interrupt = function(e) class(e)[1]
  )
}

# A call of every function that reaches the engine, by its name without `ray_`. The
# list is checked in test-fork.R, and the calls in test-handles.R. `dir` is where to write a store. It also runs in a
# fresh process, which has no helpers.
entry_points <- function(dir) {
  h <- zuray:::eval_handle("(til 5)")
  rt <- ray_table(data.frame(x = c("a", "b"), i = 1:2))
  by_x <- ray_table(data.frame(x = c("a", "b"), y = 3:4))
  by_i <- ray_table(data.frame(i = 1:2, y = 3:4))
  q <- ray_filter(rt, x == "b")
  ray_write_splayed(rt, dir)
  list(
    eval = function() ray_eval("(+ 1 2)"),
    table = function() ray_table(data.frame(x = 1)),
    as.data.frame = function() as.data.frame(rt),
    info = function() ray_runtime_info(),
    threads = function() ray_set_threads(1),
    filter = function() ray_filter(rt, x == "b"),
    select = function() ray_select(rt, x),
    arrange = function() ray_arrange(rt, x),
    group = function() ray_group(rt, "x"),
    join = function() ray_join(rt, by_x, "x"),
    asof_join = function() ray_asof_join(rt, by_i, NULL, "i"),
    window_join = function() {
      ray_window_join(rt, rt, NULL, "i", c(0, 0), n = n())
    },
    pivot = function() ray_pivot(rt, "i", "x", "i", "sum"),
    explain = function() ray_explain(rt),
    collect = function() ray_collect(q),
    open = function() ray_open(dir),
    write_splayed = function() ray_write_splayed(rt, dir, overwrite = TRUE),
    format = function() format(h),
    print = function() utils::capture.output(print(h)),
    release = function() zuray:::handle_release(h)
  )
}
