# The three engines' results are the same: Rscript compare.R <out dir>
out <- commandArgs(TRUE)[1]
suppressMessages({
  library(data.table)
  library(zuint)
})
r <- lapply(c(z = "zuray", t = "data.table", d = "duckdb"), \(e) {
  readRDS(file.path(out, paste0("result-", e, ".rds")))
})
tidy <- function(x, cols) {
  x <- as.data.table(x)[, ..cols]
  for (k in cols) {
    v <- x[[k]]
    set(
      x,
      j = k,
      value = if (is.character(v) || is.factor(v)) {
        as.character(v)
      } else if (inherits(v, "zu_int64")) {
        as.numeric(as.character(v))
      } else {
        as.numeric(v)
      }
    )
  }
  setorderv(x, cols)
  x
}
for (op in names(r$z)) {
  cols <- names(r$z[[op]])
  z <- tidy(r$z[[op]], cols)
  ok <- vapply(
    r[c("t", "d")],
    \(o) {
      stopifnot(setequal(names(o[[op]]), cols))
      isTRUE(all.equal(
        z,
        tidy(o[[op]], cols),
        check.attributes = FALSE,
        tolerance = 1e-9
      ))
    },
    NA
  )
  cat(sprintf(
    "%-15s %9d rows  data.table %s  duckdb %s\n",
    op,
    nrow(z),
    ok[1],
    ok[2]
  ))
}
