# Rscript tests/c/exchange/store.R <write|read> <dir>
#
# Stores that zuray and an unpatched Rayforce write for each other, checked on both
# sides against values that are written out here and in the .rfl files, not against
# what the other side says. tools/ci/upstream-suite.sh runs the four steps:
#
#   write       zuray writes <dir>/ours,
#   ours.rfl    Rayforce reads it;
#   theirs.rfl  Rayforce writes <dir>/theirs,
#   read        zuray reads it.
args <- commandArgs(trailingOnly = TRUE)
dir <- args[[2]]
library(zuray)

days <- as.Date("2024-01-01") + c(0, 0, 1, 3)
at <- 1709210096.123456 # 2024-02-29T12:34:56.123456Z
at <- .POSIXct(c(at, NA, at - 86400 * 365.25 * 60, at), "UTC")
long <- "longer than twelve bytes"

if (args[[1]] == "write") {
  df <- data.frame(
    s = factor(
      c("b", "a", NA, "h\u00e9"),
      levels = c("unused", "b", "a", "h\u00e9")
    ),
    date = days,
    t = c("x", NA, long, "h\u00e9"),
    b = c(TRUE, FALSE, TRUE, TRUE),
    i = c(1L, NA, -3L, .Machine$integer.max),
    f = c(1.5, NA, -0.25, 123456.75),
    d = as.Date(c("1999-12-31", NA, "2000-01-01", "2024-02-29")),
    p = at,
    n = as.difftime(c(1.5, NA, -1, 90000), units = "secs")
  )
  rt <- ray_table(df, strings = "t")
  ray_write_splayed(rt, file.path(dir, "ours", "splayed"))
  # And one that has replaced another, whose files are in a directory below.
  again <- file.path(dir, "ours", "again")
  ray_write_splayed(ray_table(data.frame(s = "old")), again)
  ray_write_splayed(rt, again, overwrite = TRUE)
  parted <- file.path(dir, "ours", "parted")
  ray_write_splayed(rt, parted, partition_by = "date", table = "trades")
  day <- days[3]
  one <- ray_filter(rt, date == day)
  ray_write_splayed(one, parted, "date", table = "trades", overwrite = TRUE)
} else {
  want <- data.frame(
    s = c("b", "a", NA, "h\u00e9"),
    t = c("x", NA, long, "h\u00e9"),
    b = c(TRUE, FALSE, TRUE, TRUE),
    i = c(1L, NA, -3L, .Machine$integer.max),
    f = c(1.5, NA, -0.25, 123456.75),
    d = as.Date(c("1999-12-31", NA, "2000-01-01", "2024-02-29")),
    p = at,
    n = as.difftime(c(1.5, NA, -1, 90000), units = "secs"),
    u = c(1L, 2L, 3L, 255L),
    h = c(1L, NA, -3L, 32767L),
    e = c(1.5, NA, -0.25, 0.5),
    g = "00000000-0000-0001-0000-000000000002"
  )
  same <- function(name, df, want) {
    difference <- all.equal(df, want, tolerance = 0)
    if (!isTRUE(difference)) {
      stop(name, ": ", paste(difference, collapse = "; "))
    }
    cat("OK:", name, "\n")
  }
  open <- function(name) ray_open(file.path(dir, "theirs", name))
  same("splayed", as.data.frame(open("splayed")), want)
  sorted <- want[order(want$i, na.last = FALSE), ]
  row.names(sorted) <- NULL
  same("indexed", as.data.frame(open("indexed")), sorted)
  parted <- as.data.frame(open("parted"))
  same("parted", parted, cbind(date = days, want))
  day <- days[3]
  rows <- ray_collect(ray_filter(open("parted"), date == day))
  third <- cbind(date = day, want[3, ])
  row.names(third) <- NULL
  same("one partition", as.data.frame(rows), third)
}
