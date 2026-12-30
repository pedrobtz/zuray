# Medians: Rscript summary.R <out dir>
out <- commandArgs(TRUE)[1]
suppressMessages(library(data.table))
options(width = 150)
x <- rbindlist(lapply(list.files(out, "^mem-.*csv$", full.names = TRUE), fread))
m <- x[,
  .(s = median(seconds), lo = min(seconds), hi = max(seconds)),
  by = .(engine, n, threads, op, what)
]
m[, k := paste0(engine, fifelse(what == "alone", "_alone", ""))]
m[, op := factor(op, unique(x[engine == "zuray"]$op))]
w <- dcast(m, n + threads + op ~ k, value.var = "s")
w[, dt_ratio := round(data.table / zuray, 2)][,
  duck_ratio := round(duckdb / zuray, 2)
]
print(w, nrows = 200)
cat("widest spread, max/min:\n")
print(m[s > .02][order(-hi / lo)][1:8])
d <- fread(file.path(out, "disk.csv"), header = FALSE)[V1 > 0]
print(dcast(d, V3 ~ V2, value.var = "V4", fun.aggregate = median))
