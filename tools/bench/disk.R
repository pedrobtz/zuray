# One query in a new session: Rscript disk.R <store dir> <format> <query> [result file]
# The seconds are for opening and querying, with packages loaded already.
a <- commandArgs(TRUE)
dir <- a[1]
format <- a[2]
op <- a[3]
day <- as.Date("2024-01-10")
if (startsWith(format, "zuray")) {
  suppressMessages(library(zuray))
  ray_set_threads(8)
  f <- function() {
    open <- \(k) ray_open(file.path(dir, "zuray"), k, check = format == "zuray")
    q <- open("quotes")
    ray_collect(switch(
      op,
      day_group = ray_filter(q, date == day) |>
        ray_group("sym", n = n(), mean = mean(bid)),
      all_group = ray_group(q, "sym", n = n(), mean = mean(bid)),
      one_sym = ray_filter(q, sym == "S0500"),
      day_asof = ray_asof_join(
        ray_select(ray_filter(open("trades"), date == day), sym, time, price),
        ray_select(ray_filter(q, date == day), sym, time, bid),
        "sym",
        "time"
      )
    ))
  }
} else if (format == "fst") {
  suppressMessages(library(data.table))
  setDTthreads(8)
  fst::threads_fst(8)
  f <- function() {
    at <- \(k, d = "") file.path(dir, "fst", k, d)
    rd <- \(f, cols = NULL) fst::read_fst(f, cols, as.data.table = TRUE)
    switch(
      op,
      day_group = rd(at("quotes", day), c("sym", "bid"))[,
        .(n = .N, mean = mean(bid)),
        by = sym
      ],
      all_group = rbindlist(lapply(
        list.files(at("quotes"), full.names = TRUE),
        rd,
        c("sym", "bid")
      ))[, .(n = .N, mean = mean(bid)), by = sym],
      one_sym = rbindlist(lapply(
        list.files(at("quotes"), full.names = TRUE),
        \(p) rd(p)[sym == "S0500"]
      )),
      day_asof = rd(at("quotes", day), c("sym", "time", "bid"))[
        rd(at("trades", day), c("sym", "time", "price")),
        on = .(sym, time),
        roll = Inf
      ]
    )
  }
} else {
  suppressMessages(library(duckdb))
  f <- function() {
    con <- if (format == "duckdb") {
      dbConnect(duckdb(
        file.path(dir, "duck.db"),
        read_only = TRUE,
        shared_home = FALSE
      ))
    } else {
      dbConnect(duckdb(shared_home = FALSE))
    }
    dbExecute(con, "set threads = 8")
    dbExecute(con, "set asof_loop_join_threshold = 0")
    from <- \(k) {
      if (format == "duckdb") {
        k
      } else {
        sprintf(
          "read_parquet('%s/*/*.parquet', hive_partitioning = true)",
          file.path(dir, "parquet", k)
        )
      }
    }
    q <- from("quotes")
    dbGetQuery(
      con,
      switch(
        op,
        day_group = sprintf(
          "select sym, count(*) as n, avg(bid) as mean from %s where date = '%s' group by sym",
          q,
          day
        ),
        all_group = sprintf(
          "select sym, count(*) as n, avg(bid) as mean from %s group by sym",
          q
        ),
        one_sym = sprintf(
          "select date, sym, time, bid, size from %s where sym = 'S0500'",
          q
        ),
        day_asof = sprintf(
          "with t as (select sym, time, price from %s where date = '%s'),
        q as (select sym, time, bid from %s where date = '%s')
        select t.*, q.bid from t asof left join q on t.sym = q.sym and t.time >= q.time",
          from("trades"),
          day,
          q,
          day
        )
      )
    )
  }
}
t <- proc.time()[["elapsed"]]
r <- f()
s <- proc.time()[["elapsed"]] - t
cat(format, op, sprintf("%.3f", s), nrow(r), "\n", sep = ",")
if (length(a) > 3) {
  saveRDS(as.data.frame(r), a[4])
}
