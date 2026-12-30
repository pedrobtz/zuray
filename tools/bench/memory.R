# One engine, size and number of threads in a process of its own:
#   Rscript memory.R <zuray|data.table|duckdb|zutable> <rows> <threads> <runs> <out dir> [check]
# Writes the seconds of every run. With `check`, writes the results instead,
# sorted, for compare.R.
a <- commandArgs(TRUE)
engine <- a[1]
n <- as.numeric(a[2])
threads <- as.integer(a[3])
runs <- as.integer(a[4])
out <- a[5]
check <- identical(a[6], "check")

set.seed(42)
few <- 100L
many <- as.integer(n / 10)
syms <- sprintf("S%04d", 1:1000)
start <- as.POSIXct("2024-01-01", tz = "UTC")
gaps <- function(x, k) {
  x[sample.int(length(x), k)] <- NA
  x
}
d <- data.frame(
  few = sample.int(few, n, TRUE),
  many = sample.int(many, n, TRUE),
  sym = sample(syms, n, TRUE),
  side = sample(letters[1:5], n, TRUE),
  i = gaps(sample.int(1000L, n, TRUE), n / 100),
  x = gaps(runif(n), n / 100),
  y = runif(n)
)
dim_int <- data.frame(many = sample.int(many), rate = runif(many))
dim_text <- data.frame(sym = sample(syms), weight = runif(1000))
# Whole quarters of a second, which all three store exactly. No two quotes have
# one time, so that "the latest" is one row in all of them.
trades <- data.frame(
  sym = sample(syms, n, TRUE),
  time = start + sort(sample.int(n, n, TRUE)) / 4,
  price = runif(n)
)
quotes <- data.frame(
  sym = sample(syms, n, TRUE),
  time = start + seq_len(n) / 4,
  bid = runif(n)
)
tables <- list(
  d = d,
  dim_int = dim_int,
  dim_text = dim_text,
  trades = trades,
  quotes = quotes
)
window <- n <= 1e6

clock <- function(f) {
  gc(FALSE)
  t <- proc.time()[["elapsed"]]
  r <- f()
  s <- proc.time()[["elapsed"]] - t
  list(s = s, r = r)
}

if (engine == "zuray") {
  suppressMessages(library(zuray))
  ray_set_threads(threads)
  load <- function() lapply(tables, ray_table)
  copied <- clock(load)
  t <- copied$r
  q <- list(
    filter_quarter = \() ray_filter(t$d, y > 0.5 & few <= 50L),
    filter_1pct = \() ray_filter(t$d, y > 0.99),
    compute = \() ray_select(t$d, few, i, z = x * y + 1),
    sort = \() ray_arrange(t$d, many, y),
    group_few = \() {
      ray_group(
        t$d,
        "few",
        sum = sum(i, na.rm = TRUE),
        mean = mean(x, na.rm = TRUE),
        min = min(y),
        max = max(y),
        sd = sd(y)
      )
    },
    group_many = \() {
      ray_group(t$d, "many", sum = sum(i, na.rm = TRUE), mean = mean(y))
    },
    group_text = \() {
      ray_group(t$d, "sym", sum = sum(i, na.rm = TRUE), mean = mean(y))
    },
    group_weighted = \() {
      ray_group(t$d, "sym", wmean = sum(i * y, na.rm = TRUE) / sum(y))
    },
    join_int = \() ray_join(t$d, t$dim_int, "many"),
    join_text = \() ray_join(t$d, t$dim_text, "sym"),
    pivot = \() ray_pivot(t$d, "few", "side", "y", sum),
    asof = \() ray_asof_join(t$trades, t$quotes, "sym", "time"),
    window = \() {
      ray_window_join(
        t$trades,
        t$quotes,
        "sym",
        "time",
        as.difftime(c(-2500, 0), units = "secs"),
        mean = mean(bid)
      )
    }
  )
  run <- lapply(q, \(f) \() ray_collect(f()))
  # The engine alone: the result stays in it.
  alone <- lapply(q, \(f) {
    \() {
      zuray:::handle_release(zuray:::query_handle(f(), NULL))
      NULL
    }
  })
} else if (engine == "data.table") {
  suppressMessages(library(data.table))
  setDTthreads(threads)
  copied <- clock(\() lapply(tables, as.data.table))
  t <- copied$r
  run <- list(
    filter_quarter = \() t$d[y > 0.5 & few <= 50L],
    filter_1pct = \() t$d[y > 0.99],
    compute = \() t$d[, .(few, i, z = x * y + 1)],
    sort = \() t$d[order(many, y)],
    group_few = \() {
      t$d[,
        .(
          sum = sum(i, na.rm = TRUE),
          mean = mean(x, na.rm = TRUE),
          min = min(y),
          max = max(y),
          sd = sd(y)
        ),
        by = few
      ]
    },
    group_many = \() {
      t$d[, .(sum = sum(i, na.rm = TRUE), mean = mean(y)), by = many]
    },
    group_text = \() {
      t$d[, .(sum = sum(i, na.rm = TRUE), mean = mean(y)), by = sym]
    },
    # The product as a column first, which is the fast way in data.table.
    group_weighted = \() {
      t$d[, .(sym, iy = i * y, y)][,
        .(a = sum(iy, na.rm = TRUE), b = sum(y)),
        by = sym
      ][,
        .(sym, wmean = a / b)
      ]
    },
    join_int = \() merge(t$d, t$dim_int, by = "many", sort = FALSE),
    join_text = \() merge(t$d, t$dim_text, by = "sym", sort = FALSE),
    pivot = \() {
      dcast(
        t$d[, .(y = sum(y)), by = .(few, side)],
        few ~ side,
        value.var = "y"
      )
    },
    asof = \() t$quotes[t$trades, on = .(sym, time), roll = Inf],
    window = \() {
      w <- t$trades[, .(sym, lo = time - 2500, hi = time)]
      m <- t$quotes[
        w,
        on = .(sym, time >= lo, time <= hi),
        .(mean = mean(bid)),
        by = .EACHI
      ]
      cbind(t$trades, mean = m$mean)
    }
  )
  alone <- NULL
} else if (engine == "zutable") {
  suppressMessages(library(zutable))
  stopifnot(threads == 1L) # it has no more
  copied <- clock(\() lapply(tables, as_zutable))
  t <- copied$r
  # Its aggregates skip NA, and are NA over no values, as in SQL. It has no sd().
  run <- list(
    filter_quarter = \() t$d[where = y > 0.5 & few <= 50L],
    filter_1pct = \() t$d[where = y > 0.99],
    compute = \() t$d[select = .(few, i, z = x * y + 1)],
    sort = \() t$d[order = .(many, y)],
    group_few = \() {
      t$d[
        select = .(
          sum = sum(i),
          mean = mean(x),
          min = min(y),
          max = max(y),
          sd = sqrt((sum(y * y) - sum(y) * mean(y)) / (count() - 1))
        ),
        by = few
      ]
    },
    group_many = \() {
      t$d[select = .(sum = coalesce(sum(i), 0L), mean = mean(y)), by = many]
    },
    group_text = \() t$d[select = .(sum = sum(i), mean = mean(y)), by = sym],
    group_weighted = \() t$d[select = .(wmean = sum(i * y) / sum(y)), by = sym],
    join_int = \() join(t$d, t$dim_int, on = many),
    join_text = \() join(t$d, t$dim_text, on = sym),
    pivot = \() {
      t$d[
        select = .(
          a = sum(ifelse(side == "a", y, NA)),
          b = sum(ifelse(side == "b", y, NA)),
          c = sum(ifelse(side == "c", y, NA)),
          d = sum(ifelse(side == "d", y, NA)),
          e = sum(ifelse(side == "e", y, NA))
        ),
        by = few
      ]
    }
    # It has no joins by time.
  )
  alone <- NULL
} else {
  suppressMessages(library(duckdb))
  con <- dbConnect(duckdb(shared_home = FALSE))
  dbExecute(con, sprintf("set threads = %d", threads))
  dbExecute(con, "set asof_loop_join_threshold = 0")
  copied <- clock(\() {
    for (k in names(tables)) {
      dbWriteTable(con, k, tables[[k]])
    }
  })
  # R has 0 for the sum of no values, SQL has null.
  sql <- c(
    filter_quarter = "select * from d where y > 0.5 and few <= 50",
    filter_1pct = "select * from d where y > 0.99",
    compute = "select few, i, x * y + 1 as z from d",
    sort = "select * from d order by many, y",
    group_few = "select few, sum(i) as sum, avg(x) as mean, min(y) as min,
      max(y) as max, stddev_samp(y) as sd from d group by few",
    group_many = "select many, coalesce(sum(i), 0) as sum, avg(y) as mean from d group by many",
    group_text = "select sym, sum(i) as sum, avg(y) as mean from d group by sym",
    group_weighted = "select sym, sum(i * y) / sum(y) as wmean from d group by sym",
    join_int = "select d.*, rate from d join dim_int using (many)",
    join_text = "select d.*, weight from d join dim_text using (sym)",
    pivot = "select few, sum(y) filter (side = 'a') as a,
      sum(y) filter (side = 'b') as b, sum(y) filter (side = 'c') as c,
      sum(y) filter (side = 'd') as d, sum(y) filter (side = 'e') as e
      from d group by few",
    asof = "select t.*, q.bid from trades t asof left join quotes q
      on t.sym = q.sym and t.time >= q.time",
    window = "with k as (select row_number() over () as id, * from trades),
      m as (select k.id, avg(q.bid) as mean from k join quotes q on k.sym = q.sym
        and q.time between k.time - interval 2500 second and k.time group by k.id)
      select k.sym, k.time, k.price, m.mean from k left join m using (id)"
  )
  run <- lapply(sql, \(s) \() dbGetQuery(con, s))
  alone <- lapply(sql, \(s) {
    \() {
      dbExecute(con, paste("create or replace temp table result as", s))
      NULL
    }
  })
}
rm(tables, d, trades, quotes)
if (!window) {
  run$window <- NULL
  alone$window <- NULL
}

if (check) {
  saveRDS(
    lapply(run, \(f) as.data.frame(f())),
    file.path(out, paste0("result-", engine, ".rds")),
    compress = FALSE
  )
  quit()
}
times <- function(f, what, op) {
  s <- vapply(seq_len(runs + 1L), \(k) clock(f)$s, 0)[-1L]
  data.frame(engine, n, threads, op, what, run = seq_len(runs), seconds = s)
}
res <- do.call(
  rbind,
  c(
    list(data.frame(
      engine,
      n,
      threads,
      op = "copy_in",
      what = "total",
      run = 1L,
      seconds = copied$s
    )),
    Map(\(f, op) times(f, "total", op), run, names(run)),
    Map(\(f, op) times(f, "alone", op), alone, names(alone))
  )
)
write.csv(
  res,
  file.path(out, sprintf("mem-%s-%.0f-%d.csv", engine, n, threads)),
  row.names = FALSE
)
