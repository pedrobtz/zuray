# What .github/workflows/alloc-failure.yaml runs once for each memory allocation, with
# that one made to fail. It goes through the package's own C: starting the engine,
# copying a table in and out, the text that the engine prints, an error, and a splayed
# and a partitioned table on disk.
#
#   R_ENABLE_JIT=0 Rscript tools/alloc-exercise.R             # all of it
#   R_ENABLE_JIT=0 Rscript tools/alloc-exercise.R --baseline  # what comes before
#
# A failed allocation has to end the run with an error that says so, or change nothing.
# A wrong result ends it with "wrong result", which the workflow does not accept. The
# byte compiler is off, so that its allocations are not among those that fail.
baseline <- "--baseline" %in% commandArgs(trailingOnly = TRUE)
library(zuray)

df <- data.frame(
  date = as.Date("2024-01-01") + c(1, 0, 1),
  s = factor(c("a", "b", "a")),
  t = c("x", NA, "longer than twelve bytes, caf\u00e9"),
  i = c(1L, NA, 3L),
  d = c(1.5, NA, -0.25),
  l = c(TRUE, FALSE, TRUE),
  p = as.POSIXct("2024-01-01 12:00:00", tz = "UTC") + 0:2
)
later <- transform(df, date = date + 1, s = factor(c("c", "b", "a")))
dir <- tempfile()
long <- strrep("0123456789", 60)

check <- function(ok) if (!isTRUE(ok)) stop("wrong result", call. = FALSE)
rows <- function(rt) {
  x <- as.data.frame(rt, stringsAsFactors = TRUE)
  x$t <- as.character(x$t)
  x
}
# The store has the old rows or the new ones, also when writing them failed.
check_store <- function(path, ...) {
  check(any(vapply(list(...), identical, NA, rows(ray_open(path)))))
}
by_date <- function(x) {
  x <- x[order(x$date), ]
  row.names(x) <- NULL
  x
}
both <- by_date(rbind(df[2, ], later))
invisible(as.data.frame(df)) # its method is loaded

if (baseline) {
  quit(save = "no")
}

exercise <- function() {
  rt <- ray_table(df)
  check(identical(rows(rt), df))
  printed <- capture.output(
    value <- ray_eval(sprintf(
      "(do (println \"%s\") (println \"b\") (+ 1.5 2))",
      long
    ))
  )
  check(identical(printed, c(long, "b")) && identical(value, 3.5))
  failed <- tryCatch(ray_eval("(+ 1 \"a\")"), zuray_engine_error = identity)
  check(inherits(failed, "zuray_engine_error"))

  splayed <- file.path(dir, "splayed")
  parted <- file.path(dir, "parted")
  ray_write_splayed(rt, splayed)
  check_store(splayed, df)
  ray_write_splayed(rt, parted, partition_by = "date")
  check_store(parted, by_date(df))
  new <- ray_table(later)
  add <- function() {
    ray_write_splayed(new, parted, partition_by = "date", overwrite = TRUE)
  }
  tryCatch(add(), error = function(e) {
    # One allocation fails, so there is memory to look at what is left. It can be a
    # table that is refused, for a write was cut off, and then the same write mends it.
    tryCatch(
      check_store(parted, by_date(df), both),
      zuray_store_error = function(e) {
        add()
        check_store(parted, both)
      }
    )
    stop(e)
  })
  check_store(parted, both)
}

tryCatch(exercise(), zuray_error = function(e) {
  message("from zuray: ", class(e)[1], ": ", conditionMessage(e))
  quit(save = "no", status = 1)
})
