# The same tables in every format: Rscript disk-write.R <store dir>
dir <- commandArgs(TRUE)[1]
suppressMessages({
  library(zuray)
  library(data.table)
  library(duckdb)
})
set.seed(42)
days <- as.Date("2024-01-01") + 0:19
syms <- sprintf("S%04d", 1:1000)
make <- function(n, value) {
  rbindlist(lapply(days, \(day) {
    x <- data.table(
      date = day,
      sym = sample(syms, n, TRUE),
      # Quotes at distinct quarters of milliseconds of the day's 86,400 seconds
      time = as.POSIXct(day, tz = "UTC") +
        sort(sample.int(86400L * 16L, n)) / 16,
      v = runif(n),
      size = sample.int(1000L, n, TRUE)
    )
    setnames(x, "v", value)
    x
  }))
}
dir.create(file.path(dir, "parquet"), FALSE, TRUE)
quotes <- make(1e6, "bid")
trades <- make(1e5, "price")
setnames(trades, "size", "qty")
con <- dbConnect(duckdb(file.path(dir, "duck.db"), shared_home = FALSE))
sec <- function(e) system.time(e)[["elapsed"]]
w <- list()
for (k in c("quotes", "trades")) {
  x <- get(k)
  f <- file.path(dir, "fst", k)
  dir.create(f, recursive = TRUE)
  w[[k]] <- c(
    zuray = sec(ray_write_splayed(
      ray_table(as.data.frame(x)),
      file.path(dir, "zuray"),
      partition_by = "date",
      table = k
    )),
    duckdb = sec({
      dbWriteTable(con, k, as.data.frame(x))
      dbExecute(con, "checkpoint")
    }),
    parquet = sec(dbExecute(
      con,
      sprintf(
        "copy %s to '%s' (format parquet, partition_by (date))",
        k,
        file.path(dir, "parquet", k)
      )
    )),
    fst = sec(
      for (day in as.character(days)) {
        fst::write_fst(x[date == as.Date(day)], file.path(f, day))
      }
    )
  )
}
print(w)
dbDisconnect(con, shutdown = TRUE)
for (k in c("zuray", "duck.db", "parquet", "fst")) {
  system2("du", c("-sm", file.path(dir, k)))
}
