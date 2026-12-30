# Run `text` with R functions called while the query runs (`during`, at most
# every 50 ms, so only for a query that takes longer) and when it has ended
# but its result has not been returned (`after`).
eval_with <- function(text, during = NULL, after = NULL) {
  value_out(eval_handle(text, during = during, after = after), NULL)
}

used_bytes <- function() ray_runtime_info()$used_bytes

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
