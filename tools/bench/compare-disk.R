# The on-disk results are the same: Rscript compare-disk.R, after disk.R has
# written out/d-<format>-<query>.rds for each.
suppressMessages({
  library(data.table)
  library(zuint)
})
for (o in c("day_group", "all_group", "one_sym", "day_asof")) {
  r <- lapply(c("zuray", "fst", "duckdb", "parquet"), \(f) {
    as.data.table(readRDS(sprintf("out/d-%s-%s.rds", f, o)))
  })
  k <- names(r[[1]])
  r <- lapply(r, \(x) {
    x <- x[, ..k]
    for (j in k) {
      v <- x[[j]]
      set(
        x,
        j = j,
        value = if (is.character(v) || is.factor(v)) {
          as.character(v)
        } else if (inherits(v, "zu_int64") || inherits(v, "integer64")) {
          as.numeric(as.character(v))
        } else {
          as.numeric(v)
        }
      )
    }
    setorderv(x, k)
    x
  })
  cat(
    o,
    nrow(r[[1]]),
    sapply(r[-1], \(x) {
      isTRUE(all.equal(r[[1]], x, check.attributes = FALSE, tolerance = 1e-9))
    }),
    "\n"
  )
}
