# ---- there and back ----------------------------------------------------------

test_that("every type is identical in another session", {
  skip_if_not_installed("callr")
  dir <- local_store()
  types <- column_types()
  tables <- lapply(types, one_column)
  strings <- c(types["character"], types["factor"])
  names(strings) <- paste0(names(strings), "_str")
  tables <- c(tables, lapply(strings, one_column))
  tables$none <- stored_trades(0)
  tables$empty_type <- one_column(types$datetime[0])
  for (name in names(tables)) {
    as_text <- if (endsWith(name, "_str")) "x"
    rt <- ray_table(tables[[name]], strings = as_text)
    expect_identical(
      ray_write_splayed(rt, file.path(dir, name)),
      file.path(dir, name)
    )
  }
  back <- in_process(
    function(dirs) {
      lapply(dirs, function(dir) {
        rt <- ray_open(dir)
        list(as.data.frame(rt), as.data.frame(rt, stringsAsFactors = TRUE))
      })
    },
    list(file.path(dir, names(tables)))
  )
  names(back) <- names(tables)
  # The second is right for factors, and makes one of other text too.
  back <- lapply(names(tables), function(name) {
    factors <- vapply(tables[[name]], is.factor, NA)
    df <- back[[name]][[1]]
    df[factors] <- back[[name]][[2]][factors]
    df
  })
  names(back) <- names(tables)
  # Names belong to the rows, which are not kept.
  names(tables$named$x) <- NULL
  if (!is.null(tables$int64)) {
    class(tables$int64$x) <- c("zu_int64", "integer64")
  }
  for (name in names(tables)) {
    expect_identical(back[[name]], as.data.frame(tables[[name]]), info = name)
  }
})

test_that("a partitioned table is identical in another session", {
  skip_if_not_installed("callr")
  dir <- local_store()
  types <- all_types(12)
  # The first and the last date that a directory can have, too.
  days <- .Date(c(-719528, 0, 19782, 2932896))
  # The column of dates is neither first nor last.
  df <- structure(
    c(types[1:3], list(on = rep(days, each = 3)), types[-(1:3)]),
    class = "data.frame",
    row.names = .set_row_names(12)
  )
  ray_write_splayed(ray_table(df), dir, partition_by = "on", table = "all")
  expect_setequal(
    list.files(dir),
    c("0000.01.01", "1970.01.01", "2024.02.29", "9999.12.31")
  )
  back <- in_process(
    function(dir) {
      rt <- ray_open(dir)
      list(as.data.frame(rt), as.data.frame(rt, stringsAsFactors = TRUE))
    },
    list(dir)
  )
  # Text that was no factor becomes one only where that was asked for.
  text <- c("character", "as_is")
  back[[2]][text] <- back[[1]][text]
  expect_identical(back[[2]], df)
})

test_that("the partitions can be zutempo's dates", {
  skip_without_zutempo()
  dir <- local_store()
  df <- data.frame(x = 1:3)
  df$on <- zutempo::plain_date(c("2024-02-28", "2024-02-29", "2024-02-29"))
  ray_write_splayed(ray_table(df), dir, partition_by = "on")
  expect_identical(as.data.frame(ray_open(dir)), df)
})

test_that("the result of a query is written with what R knows of it", {
  dir <- local_store()
  df <- stored_trades()
  rt <- ray_table(df, strings = "note")
  q <- ray_select(ray_filter(rt, size > 3), sym, date, twice = size * 2L)
  want <- as.data.frame(q, stringsAsFactors = TRUE)
  ray_write_splayed(q, dir)
  expect_identical(read_store(dir), want)

  # Of no rows the engine may give a list, which has no file.
  none <- ray_filter(ray_select(rt, note, on = date, a = size), a > 100)
  ray_write_splayed(none, dir, overwrite = TRUE)
  expect_identical(ray_collect(ray_open(dir)), ray_collect(none))
  types <- table_info(ray_open(dir))$types
  expect_identical(types, c("STR", "DATE", "I32"))
})

test_that("what any verb gives is written and opened, for every type (#43)", {
  skip_on_cran() # it takes long
  df <- all_types(12)
  types <- names(df)
  df$row <- seq_len(nrow(df))
  df$g <- rep_len(1:3, nrow(df))
  df$day <- as.Date("2024-01-01") + rep_len(0:1, nrow(df))
  rt <- ray_table(df)
  # Of the rows of the other table those of one group have a match.
  other <- ray_filter(rt, g == 1L)
  renamed <- lapply(setNames(types, paste0("y_", types)), as.name)
  renamed$missing <- quote(is.na(double))
  other <- do.call(ray_select, c(list(other, quote(g), quote(row)), renamed))
  columns <- lapply(setNames(nm = types), as.name)
  picked <- function(fun, ...) {
    lapply(columns, function(x) as.call(list(as.name(fun), x, ...)))
  }
  # What R has no factor's order for.
  ordered <- setdiff(types, "factor")
  day <- as.difftime(1, units = "days")
  verbs <- list(
    ray_filter = function(t) ray_filter(t, double > 0 | is.na(double)),
    ray_select = function(t) {
      do.call(
        ray_select,
        c(
          list(t, quote(day)),
          setNames(picked("is.na"), paste0("no_", types)),
          setNames(columns, paste0("is_", types)),
          alist(
            logical = integer > 0L,
            unknown = integer > NA,
            none = NA,
            all = TRUE,
            text = "a",
            no_text = NA_character_,
            number = double / 2,
            total = integer + 1L
          )
        )
      )
    },
    constants = function(t) {
      values <- lapply(columns, function(x) {
        x <- df[[as.character(x)]]
        x <- keep_values(x, seq_len(count_values(x)) == 1L)
        call("(", x)
      })
      do.call(ray_select, c(list(t, quote(day)), values))
    },
    ray_arrange = function(t) ray_arrange(t, desc(integer), character),
    ray_group = function(t) {
      ends <- c(
        setNames(picked("first"), paste0("a_", types)),
        setNames(picked("last", na.rm = TRUE), paste0("b_", types)),
        setNames(picked("min")[ordered], paste0("c_", ordered)),
        alist(some = max(double) > 0, none = first(logical) & NA)
      )
      do.call(ray_group, c(list(t, "day"), ends))
    },
    by_any = function(t) ray_group(t, c("day", types)),
    inner = function(t) ray_join(t, other, c("g", "row")),
    left = function(t) ray_join(t, other, c("g", "row"), "left"),
    ray_asof_join = function(t) ray_asof_join(t, other, "g", "row"),
    ray_window_join = function(t) {
      ends <- setNames(picked("first"), paste0("a_", types))
      ends$some <- quote(max(double) > 0)
      do.call(
        ray_window_join,
        c(list(t, t, "g", "row", c(-3L, -1L)), ends)
      )
    }
  )
  for (type in types) {
    verbs[[paste("ray_pivot", type)]] <- local({
      value <- type
      function(t) ray_pivot(t, "day", "row", value, "first")
    })
  }
  # So that the rows are in one order.
  collect <- function(q, factors) {
    df <- as.data.frame(q, stringsAsFactors = factors)
    if (is.null(df$row)) df[order(df$day), ] else df[order(df$row), ]
  }
  # The write is the same for all of them.
  few <- c("ray_select", "ray_group", "left", "ray_pivot character")
  for (name in unless_torture(names(verbs), few)) {
    for (rows in list(rt, ray_filter(rt, row > 12L))) {
      q <- verbs[[name]](rows)
      dir <- local_store()
      ray_write_splayed(q, dir)
      stored <- list(ray_open(dir))
      if (nrow(ray_collect(q)) > 0) {
        ray_write_splayed(q, file.path(dir, "parted"), partition_by = "day")
        stored[[2]] <- ray_open(file.path(dir, "parted"))
      }
      for (back in stored) {
        for (factors in c(FALSE, TRUE)) {
          want <- collect(q, factors)
          got <- collect(back, factors)
          row.names(want) <- row.names(got) <- NULL
          expect_identical(got, want, info = name)
        }
      }
    }
  }
})

test_that("an attribute that has names is stored without them (#43)", {
  named <- list(
    factor = structure(1:2, levels = c(x = "a", y = "b"), class = "factor"),
    span = structure(c(1, 2), class = "difftime", units = c(u = "mins")),
    day = structure(c(1, 2), class = c(x = "Date")),
    at = structure(
      c(1, 2),
      class = c("POSIXct", "POSIXt"),
      tzone = c(x = "Europe/Lisbon")
    )
  )
  plain <- lapply(named, function(x) {
    attributes(x) <- lapply(attributes(x), as.vector)
    x
  })
  dir <- local_store()
  ray_write_splayed(ray_table(as.data.frame(named)), dir)
  expect_identical(read_store(dir), as.data.frame(plain))
})

test_that("an attribute that holds for the rows is not one of a query's (#43)", {
  x <- structure(c(1, 2, 3), tsp = c(1, 3, 1), label = "x")
  y <- structure(1:3, row.names = c("a", "b", "c"))
  df <- structure(
    list(x = x, y = y),
    class = "data.frame",
    row.names = .set_row_names(3L)
  )
  rt <- ray_table(df)
  expect_identical(as.data.frame(rt), df)
  want <- data.frame(x = structure(c(2, 3), label = "x"), y = 2:3)
  expect_identical(ray_collect(ray_filter(rt, y > 1L)), want)
  dir <- local_store()
  ray_write_splayed(rt, dir)
  want <- data.frame(x = structure(c(1, 2, 3), label = "x"), y = 1:3)
  expect_identical(read_store(dir), want)
})

test_that("what cannot be opened does not replace what can (#43)", {
  good <- stored_trades()
  # Two levels that no value has and that are not text: the record would have two
  # that are missing.
  bad <- good
  levels <- c("b", "a", "\xff", "\xfe")
  bad$sym <- structure(as.integer(good$sym), levels = levels, class = "factor")
  for (by in list(NULL, "date")) {
    dir <- local_store()
    write_trades(dir, good, partition_by = by)
    e <- expect_store_error(
      write_trades(dir, bad, partition_by = by, overwrite = TRUE),
      dir
    )
    expect_match(conditionMessage(e), "`sym`", fixed = TRUE)
    expect_identical(read_store(dir), good)
    # And there is no new one.
    new <- local_store()
    expect_store_error(write_trades(new, bad, partition_by = by))
    expect_false(file.exists(new))
  }
})

test_that("new files are opened before they take the place of the old (#43)", {
  # The verbs give no table with a column of lists, which zuray does not read.
  lists <- eval_handle(
    "(table [day l] (list [2024.01.01 2024.01.02] (list [1 2] [3])))"
  )
  good <- stored_trades()
  write <- list(
    splayed = function(dir) {
      .Call(zuray_splayed_write, lists, dir, TRUE, NULL)
    },
    parted = function(dir) {
      path <- parted_record_path(dir, "table")
      record <- if (file.exists(path)) read_bytes(path)
      .Call(
        zuray_parted_write,
        lists,
        1L,
        dir,
        "table",
        c("2024.01.01", "2024.01.02"),
        as.integer(as.Date("2024-01-01")) + 0:1,
        TRUE,
        list(record, as.raw(1), as.raw(2))
      )
    }
  )
  for (kind in names(write)) {
    dir <- local_store()
    write_trades(dir, good, partition_by = if (kind == "parted") "date")
    no <- write[[kind]](dir)
    expect_s3_class(no, "zuray_failure")
    expect_match(no$message, "column `l` holds lists", fixed = TRUE)
    expect_identical(read_store(dir), good)
    # Nor is there a table that cannot be opened where there was none.
    dir <- local_store()
    expect_s3_class(write[[kind]](dir), "zuray_failure")
    e <- expect_store_error(ray_open(dir))
    expect_match(conditionMessage(e), "holds no table", fixed = TRUE)
  }
})

test_that("a table that Rayforce wrote has the types of base R", {
  dir <- local_store()
  df <- stored_trades()
  df$at <- .POSIXct(1.7e9 + df$size, "Europe/Lisbon")
  rayforce_write(df, file.path(dir, "splayed"), strings = "note")
  want <- df
  want$sym <- as.character(df$sym)
  attr(want$at, "tzone") <- "UTC"
  expect_identical(as.data.frame(ray_open(file.path(dir, "splayed"))), want)

  root <- file.path(dir, "parted")
  for (day in unique(df$date)) {
    name <- format(.Date(day), "%Y.%m.%d")
    rows <- df[df$date == day, names(df) != "date"]
    symbols <- file.path(root, ".sym")
    path <- file.path(root, name, "trades")
    rayforce_write(rows, path, symbols, strings = "note")
  }
  back <- as.data.frame(ray_open(root))
  expect_identical(back, want[c("date", setdiff(names(want), "date"))])

  # Rayforce replaces a table of ours: then the record is not the new one's.
  own <- file.path(dir, "own")
  write_trades(own, df)
  rayforce_write(df, own, strings = "note")
  expect_identical(as.data.frame(ray_open(own)), want)
})

test_that("Rayforce reads what was written", {
  dir <- local_store()
  df <- stored_trades()
  want <- as.data.frame(ray_table(df, strings = "note"))
  write_trades(file.path(dir, "splayed"), df)
  text <- sprintf('(.db.splayed.get "%s/splayed/")', dir)
  expect_identical(ray_eval(text), want)
  write_trades(file.path(dir, "parted"), df, partition_by = "date")
  text <- sprintf(
    "(select {from: (.db.parted.get \"%s/parted/\" 'table)})",
    dir
  )
  expect_identical(
    as.data.frame(ray_eval(text)),
    want[c("date", setdiff(names(want), "date"))]
  )
})

# ---- queries -----------------------------------------------------------------

test_that("every verb gives on a stored table what it gives in memory", {
  skip_if_not_installed("hms")
  dir <- local_store()
  withr::local_seed(7)
  n <- 2000
  some <- function(x) x[sample(length(x), n, replace = TRUE)]
  days <- as.Date("2024-01-01") + c(0, 1, 3)
  df <- data.frame(
    sym = some(c("AAA", "BBB", "h\u00e9", NA)),
    price = some(c(1.5, 2.25, NA, 7)),
    date = sort(some(days)),
    qty = some(c(1:9, NA)),
    flag = some(c(TRUE, FALSE)),
    at = as.POSIXct("2024-01-01", tz = "UTC") + sample(1e5, n, TRUE),
    due = some(as.Date("2023-01-01") + 0:9),
    txt = some(c("short", "longer than twelve bytes", NA)),
    wide = some(int64(c("9007199254740993", "-5", "9007199254740992", NA))),
    tod = some(hms::hms(c(3600.5, 0, 60, NA))),
    took = some(as.difftime(c(1.5, -90, 60, NA), units = "mins")),
    side = some(factor(
      c("buy", "sell", NA),
      levels = c("sell", "buy", "none")
    )),
    grade = some(factor(
      c("lo", "hi", NA),
      c("lo", "mid", "hi"),
      ordered = TRUE
    ))
  )
  quotes <- data.frame(
    sym = sample(c("AAA", "BBB", "h\u00e9", NA), 200, TRUE),
    at = as.POSIXct("2024-01-01", tz = "UTC") + sort(sample(1e5, 200)),
    bid = runif(200)
  )
  rt <- ray_table(df, strings = "txt")
  splayed <- file.path(dir, "splayed")
  parted <- file.path(dir, "parted")
  ray_write_splayed(rt, splayed)
  ray_write_splayed(rt, parted, partition_by = "date")
  # A date without rows, and one that only another table has.
  rayforce_write(
    df[0, names(df) != "date"],
    file.path(parted, "2024.01.03", "table"),
    file.path(parted, ".sym"),
    strings = "txt"
  )
  dir.create(file.path(parted, "2023.12.31", "other"), recursive = TRUE)
  other <- ray_table(quotes)
  names <- ray_table(data.frame(
    sym = c("AAA", "BBB", "z"),
    name = c("a", "b", "z")
  ))
  limits <- ray_table(data.frame(date = days[1:2], most = c(1.5, 2)))
  grades <- ray_group(rt, c("grade", "side", "wide", "tod", "took"), of = n())
  back <- as.difftime(c(-100, 0), units = "secs")

  d2 <- days[2]
  empty <- as.Date("2024-01-03")
  gone <- as.Date("2025-01-01")
  last <- days[3]
  both <- c(empty, last)
  # A join gives its rows in no order.
  sorted <- function(x) {
    x <- x[do.call(order, x), ]
    row.names(x) <- NULL
    x
  }
  queries <- list(
    all = function(t) ray_collect(t),
    day = function(t) ray_filter(t, date == d2),
    empty_day = function(t) ray_filter(t, date == empty),
    no_day = function(t) ray_filter(t, date == gone),
    from_empty = function(t) ray_filter(t, date >= empty),
    across = function(t) ray_filter(t, date > d2 & date <= last),
    not_day = function(t) ray_filter(t, date != d2),
    in_days = function(t) ray_filter(t, date %in% both),
    na_day = function(t) ray_filter(t, is.na(date)),
    day_or = function(t) ray_filter(t, date == d2 | price > 2),
    days_apart = function(t) ray_filter(t, date > due & sym == "h\u00e9"),
    text = function(t) ray_filter(t, txt == "short" | is.na(sym)),
    none = function(t) ray_filter(t, price > 200),
    select = function(t) {
      ray_select(t, date, sym, v = price * qty, is = date == d2)
    },
    select_day = function(t) ray_select(ray_filter(t, date == d2), txt, date),
    arrange = function(t) ray_arrange(t, sym, desc(price), txt),
    arrange_day = function(t) ray_arrange(t, desc(date), qty),
    group = function(t) {
      ray_group(
        t,
        "sym",
        n = n(),
        s = sum(price, na.rm = TRUE),
        m = mean(qty),
        md = median(price, na.rm = TRUE),
        d = max(date),
        f = first(qty),
        l = last(txt)
      )
    },
    group_day = function(t) {
      ray_group(t, c("date", "flag"), n = n(), v = var(qty))
    },
    group_all = function(t) ray_group(t, NULL, n = n(), first = min(date)),
    group_types = function(t) {
      ray_group(
        t,
        "flag",
        s = sum(wide, na.rm = TRUE),
        low = min(wide, na.rm = TRUE),
        early = min(tod, na.rm = TRUE),
        t = last(tod),
        long = sum(took, na.rm = TRUE),
        m = median(took, na.rm = TRUE),
        a = first(side),
        b = last(side, na.rm = TRUE),
        best = max(grade, na.rm = TRUE),
        worst = min(grade, na.rm = TRUE),
        g = first(grade)
      )
    },
    by_types = function(t) {
      ray_group(t, c("grade", "side", "tod", "wide", "took"), n = n())
    },
    filter_types = function(t) {
      ray_filter(t, side == "buy" & wide > 0L & !is.na(tod) | grade == "hi")
    },
    select_types = function(t) {
      ray_select(t, date, side, w = wide + 1L, g = grade, tod, d = took)
    },
    arrange_types = function(t) {
      ray_arrange(t, grade, desc(took), wide, side, tod)
    },
    join_types = function(t) {
      ray_join(t, grades, c("grade", "side", "wide", "tod", "took"), "left")
    },
    window_types = function(t) {
      ray_window_join(
        ray_filter(other, bid > 0.5),
        t,
        "sym",
        "at",
        back,
        s = sum(wide, na.rm = TRUE),
        late = max(tod, na.rm = TRUE),
        long = sum(took, na.rm = TRUE),
        a = first(side),
        best = max(grade, na.rm = TRUE)
      )
    },
    pivot_types = function(t) ray_pivot(t, "side", "grade", "took", "sum"),
    join = function(t) ray_join(t, names, "sym"),
    join_day = function(t) ray_join(t, limits, "date"),
    join_to = function(t) sorted(ray_collect(ray_join(names, t, "sym"))),
    asof = function(t) ray_asof_join(t, other, "sym", "at"),
    asof_to = function(t) {
      ray_asof_join(other, ray_select(t, sym, at, price, txt), "sym", "at")
    },
    window = function(t) {
      ray_window_join(
        t,
        other,
        "sym",
        "at",
        back,
        m = mean(bid, na.rm = TRUE),
        n = n()
      )
    },
    window_to = function(t) {
      ray_window_join(
        other,
        t,
        "sym",
        "at",
        back,
        m = mean(price, na.rm = TRUE),
        n = n()
      )
    },
    pivot = function(t) ray_pivot(t, "date", "sym", "qty", sum),
    pivot_day = function(t) ray_pivot(t, "sym", "flag", "qty", sum)
  )
  run <- function(query, t) {
    x <- query(t)
    if (is.data.frame(x)) x else as.data.frame(x, stringsAsFactors = TRUE)
  }
  stored <- list(
    splayed = ray_open(splayed),
    parted = ray_open(parted, "table")
  )
  for (name in names(queries)) {
    want <- run(queries[[name]], rt)
    for (kind in names(stored)) {
      got <- run(queries[[name]], stored[[kind]])
      expect_identical(got, want, info = paste(name, kind))
    }
  }
  # The oracle is not empty itself.
  expect_gt(nrow(run(queries$window, rt)), 0)
  expect_false(all(is.na(run(queries$window, rt)$m)))
  expect_identical(nrow(run(queries$from_empty, rt)), sum(df$date == days[3]))
})

test_that("symbols of two stores and of the session are matched by their text", {
  dir <- local_store()
  # The same text has another place in each symbol file. "z" is only here.
  a <- data.frame(k = c("x", "y", "z"), at = 1:3, a = 1:3)
  b <- data.frame(k = c("w", "v", "y", "x"), at = 0L, b = 1:4)
  sources <- function(df, name) {
    path <- file.path(dir, name)
    ray_write_splayed(ray_table(df), path)
    list(memory = ray_table(df), stored = ray_open(path))
  }
  as <- sources(a, "a")
  bs <- sources(b, "b")
  for (x in names(as)) {
    for (y in names(bs)) {
      info <- paste(x, y)
      left <- as[[x]]
      right <- bs[[y]]
      joined <- ray_collect(ray_join(left, ray_select(right, k, b), "k"))
      joined <- joined[order(joined$k), ]
      expect_identical(joined$k, c("x", "y"), info = info)
      expect_identical(joined$b, 4:3, info = info)
      nearest <- ray_collect(ray_asof_join(left, right, "k", "at"))
      expect_identical(nearest$b, c(4L, 3L, NA), info = info)
      window <- ray_window_join(left, right, "k", "at", c(-9, 0), b = max(b))
      expect_identical(ray_collect(window)$b, c(4L, 3L, NA), info = info)
      # A comparison of two columns, one with the symbols of each table.
      last <- ray_asof_join(left, ray_select(right, at, j = k), NULL, "at")
      same <- ray_select(last, k, same = k == j)
      expect_identical(
        ray_collect(same)$same,
        c(TRUE, FALSE, FALSE),
        info = info
      )
    }
  }
})

test_that("a store that replaced another one at its path has its own symbols", {
  dir <- local_store()
  a <- data.frame(k = c("one", "two", "three"), i = 1:3)
  b <- data.frame(k = c("four", "one", "five", "two"), i = 1:4)
  ray_write_splayed(ray_table(a), dir)
  old <- ray_open(dir)
  unlink(dir, recursive = TRUE)
  ray_write_splayed(ray_table(b), dir)
  new <- ray_open(dir)
  expect_identical(as.data.frame(old), a)
  expect_identical(as.data.frame(new), b)
  both <- ray_collect(ray_join(old, ray_select(new, k, j = i), "k"))
  expect_identical(both[order(both$i), "j"], c(2L, 4L))
})

test_that("opening does not load the table", {
  dir <- local_store()
  n <- 1e6
  df <- data.frame(
    day = as.Date("2024-01-01") + rep(0:9, each = n / 10),
    x = seq_len(n) / 4,
    k = rep_len(c("a", "b"), n),
    note = rep_len(c("short", "longer than twelve bytes"), n)
  )
  rt <- ray_table(df, strings = "note")
  ray_write_splayed(rt, file.path(dir, "splayed"))
  ray_write_splayed(rt, file.path(dir, "parted"), partition_by = "day")
  rm(rt)
  gc()
  for (path in file.path(dir, c("splayed", "parted"))) {
    files <- list.files(path, recursive = TRUE, full.names = TRUE)
    size <- sum(file.size(files))
    expect_gt(size, 2e7)
    before <- ray_runtime_info()
    t <- ray_open(path)
    after <- ray_runtime_info()
    expect_lt(after$heap_bytes - before$heap_bytes, size / 100)
    expect_lt(after$used_bytes - before$used_bytes, size / 100)
    expect_identical(ray_collect(ray_group(t, NULL, n = n()))$n, 1000000L)
  }
})

test_that("a store does not grow by opening it, nor does the engine", {
  dir <- local_store()
  write_trades(file.path(dir, "splayed"))
  write_trades(file.path(dir, "parted"), partition_by = "date")
  files <- list.files(
    dir,
    all.files = TRUE,
    recursive = TRUE,
    full.names = TRUE
  )
  before <- file.info(files)[c("size", "mtime")]
  read <- function() {
    for (name in list.files(dir)) {
      read_store(file.path(dir, name))
    }
  }
  read()
  gc()
  used <- used_bytes()
  for (i in 1:20) {
    read()
  }
  gc()
  expect_lte(used_bytes(), used)
  expect_identical(file.info(files)[c("size", "mtime")], before)
  expect_setequal(
    list.files(dir, all.files = TRUE, recursive = TRUE, full.names = TRUE),
    files
  )
})

# ---- writing again -----------------------------------------------------------

test_that("a table is replaced only when that is asked for", {
  dir <- local_store()
  df <- stored_trades()
  write_trades(dir, df)
  e <- expect_store_error(write_trades(dir, df[1:3, ]), dir)
  expect_match(conditionMessage(e), "overwrite = TRUE", fixed = TRUE)
  expect_identical(read_store(dir), df)

  other <- data.frame(new = c("p", NA), n = 1:2)
  ray_write_splayed(ray_table(other), dir, overwrite = TRUE)
  expect_identical(as.data.frame(ray_open(dir)), other)
  # And again, when its files are already below the directory.
  for (i in 1:3) {
    ray_write_splayed(ray_table(other[i %% 2 + 1, ]), dir, overwrite = TRUE)
  }
  row.names(other) <- NULL
  expect_identical(as.data.frame(ray_open(dir))$new, NA_character_)
})

test_that("a second write that differs in one argument is right, or refused (#66)", {
  df <- stored_trades(12)
  df$date <- as.Date("2024-01-01") + rep(0:1, 6)
  df$other <- df$date + 7
  later <- transform(df, date = date + 30, size = size + 100L)
  both <- rbind(df, later)
  # The rows are stored by date, and in their order within one.
  by_date <- function(df) {
    df <- df[order(df$date), ]
    row.names(df) <- NULL
    df
  }
  parted <- list(
    df = df,
    dir = NULL,
    by = "date",
    table = NULL,
    overwrite = FALSE
  )
  splayed <- replace(parted, "by", list(NULL))
  # What the second write gives, or the word of its refusal.
  cases <- list(
    list(parted, list(), "overwrite"),
    list(parted, list(overwrite = TRUE), by_date(df)),
    list(parted, list(df = later), by_date(both)),
    list(parted, list(df = later, overwrite = TRUE), by_date(both)),
    list(parted, list(by = NULL), "partition"),
    list(parted, list(by = NULL, overwrite = TRUE), "partition"),
    list(parted, list(by = "other"), "partition"),
    list(parted, list(by = "other", overwrite = TRUE), "partition"),
    list(parted, list(table = "second"), by_date(df)),
    list(parted, list(table = "Table"), "has a table called `table`"),
    list(parted, list(df = later[-3]), "column"),
    list(splayed, list(), "overwrite"),
    list(splayed, list(overwrite = TRUE), df),
    list(splayed, list(df = later), "overwrite"),
    list(splayed, list(df = later, overwrite = TRUE), later),
    list(splayed, list(df = later[-3], overwrite = TRUE), later[-3]),
    list(splayed, list(by = "date"), "not partitioned"),
    list(splayed, list(by = "date", overwrite = TRUE), "not partitioned")
  )
  write <- function(args) {
    write_trades(args$dir, args$df, args$by, args$table, args$overwrite)
  }
  for (case in cases) {
    first <- case[[1]]
    first$dir <- local_store()
    write(first)
    second <- first
    second[names(case[[2]])] <- case[[2]]
    label <- paste(names(case[[2]]), case[[2]][-1], collapse = " ")
    want <- case[[3]]
    if (is.character(want)) {
      e <- expect_store_error(write(second), first$dir)
      expect_match(conditionMessage(e), want, label = label)
    } else {
      write(second)
      back <- read_store(first$dir, second$table)
      expect_identical(back[names(want)], want, label = label)
    }
  }
})

test_that("an open table keeps its rows when it is replaced", {
  dir <- local_store()
  # Columns of several pages: the engine keeps a copy of the first one, with the
  # header, so a change of a small file would not show.
  df <- stored_trades(20000)
  for (by in list(NULL, "date")) {
    path <- file.path(dir, if (is.null(by)) "splayed" else "parted")
    write_trades(path, df, partition_by = by)
    old <- ray_open(path)
    q <- ray_filter(old, size > 20)
    want <- ray_collect(q)
    new <- df
    new$price <- 100
    new$sym <- factor("fresh text")
    write_trades(path, new, partition_by = by, overwrite = TRUE)
    # Read for the first time only now.
    expect_identical(as_written(old), df)
    expect_identical(ray_collect(q), want)
    expect_identical(ray_collect(ray_open(path))$price, rep(100, nrow(df)))

    # A table can be written over itself.
    ray_write_splayed(
      ray_filter(ray_open(path), size > 1 | size == 1),
      path,
      partition_by = by,
      overwrite = TRUE
    )
    expect_identical(ray_collect(ray_open(path))$size, df$size)
  }
})

test_that("an open table outlives its files", {
  dir <- local_store()
  df <- stored_trades()
  for (by in list(NULL, "date")) {
    path <- file.path(dir, if (is.null(by)) "splayed" else "parted")
    write_trades(path, df, partition_by = by)
    rt <- ray_open(path)
    unlink(path, recursive = TRUE)
    expect_identical(as_written(rt), df)
    expect_identical(ray_collect(ray_filter(rt, size == 5))$size, 5L)
    # An older Windows keeps them until no table has them open.
    expect_false(dir.exists(path))
    expect_error(ray_open(path), class = "zuray_store_error")
  }
})

test_that("a path that is too long is an error, and leaves no table", {
  skip_on_os("windows") # its own limit is 260
  root <- normalizePath(withr::local_tempdir())
  # An absolute path of `n` bytes, with names of 99 bytes. Of one letter, a short path
  # can be a directory of a longer one, which depends on the length of `root`.
  deep <- function(n, letter = "d") {
    rest <- rep(letter, n - nchar(root, "bytes") - 1)
    i <- seq_along(rest)
    rest[i %% 100 == 0 & i < length(rest)] <- "/"
    paste0(root, "/", paste(rest, collapse = ""))
  }
  df <- data.frame(date = as.Date("2024-01-02") + 0:1, k = c("a", "b"))
  rt <- ray_table(df)
  # The engine takes 1023 bytes, with the longest name that a write needs.
  for (by in list(NULL, "date")) {
    fits <- if (is.null(by)) 1011 else 989
    letter <- if (is.null(by)) "d" else "p"
    dir <- deep(fits, letter)
    expect_identical(nchar(dir, "bytes"), as.integer(fits))
    ray_write_splayed(rt, dir, partition_by = by)
    expect_identical(as.data.frame(ray_open(dir)), df)
    # The files of a new table have longer names than those of the first.
    again <- function() {
      ray_write_splayed(rt, dir, partition_by = by, overwrite = TRUE)
    }
    expect_store_error(again(), dir)
    expect_identical(as.data.frame(ray_open(dir)), df)
    for (n in c(fits + 1, 1012, 1023, 1024, 1100)) {
      dir <- deep(n, letter)
      write <- function() ray_write_splayed(rt, dir, partition_by = by)
      class <- if (n > 1023) "zuray_argument_error" else "zuray_store_error"
      expect_error(write(), class = class)
      expect_error(ray_open(dir), class = class)
    }
  }
  # One that is only too long with the working directory before it.
  withr::local_dir(root)
  dir <- substring(deep(1024), nchar(root) + 2)
  expect_error(ray_write_splayed(rt, dir), class = "zuray_argument_error")
  expect_setequal(list.files(root), strrep(c("d", "p"), 99))
})

test_that("near Windows' limit of 260 bytes a table is whole, or an error", {
  skip_if_not(.Platform$OS.type == "windows", "the limit is that of Windows")
  # Some systems and builds of R have no such limit, and then every write works.
  root <- normalizePath(withr::local_tempdir(), "/")
  day <- as.Date("2024-01-02")
  old <- data.frame(date = day + 0:1, k = c("a", "b"))
  new <- data.frame(date = day + 0:1, k = c("c", "a"))
  for (by in list(NULL, "date")) {
    for (n in seq(196, 264, by = 4)) {
      name <- strrep(if (is.null(by)) "s" else "p", n - nchar(root) - 1)
      dir <- file.path(root, name)
      held <- NULL
      for (df in list(old, new)) {
        write <- ray_write_splayed(
          ray_table(df),
          dir,
          partition_by = by,
          overwrite = TRUE
        ) |>
          tryCatch(error = identity)
        if (inherits(write, "error")) {
          expect_s3_class(write, "zuray_store_error")
        } else {
          held <- df
        }
        if (is.null(held)) {
          expect_error(ray_open(dir), class = "zuray_store_error")
        } else {
          expect_identical(as.data.frame(ray_open(dir)), held)
        }
      }
    }
  }
})

test_that("a store moved to the place of another has its own symbols", {
  dir <- local_store()
  # The symbol files have the same size, and the same numbers mean other text.
  old <- data.frame(date = as.Date("2024-01-02"), k = c("pp", "qq", "rr"))
  new <- data.frame(date = as.Date("2024-01-02"), k = c("rr", "pp", "qq"))
  for (by in list(NULL, "date")) {
    path <- file.path(dir, if (is.null(by)) "splayed" else "parted")
    ray_write_splayed(ray_table(old), path, partition_by = by)
    held <- ray_open(path)
    unlink(path, recursive = TRUE)
    # As another process would leave it: a write from here starts afresh anyway.
    ray_write_splayed(ray_table(new), file.path(dir, "new"), partition_by = by)
    expect_true(file.rename(file.path(dir, "new"), path))
    expect_identical(read_store(path), new)
    expect_identical(as_written(held), old)
    joined <- ray_join(held, ray_select(ray_open(path), k, at = k), "k")
    expect_identical(ray_collect(joined)$at, old$k)
  }
})

test_that("dates are added to a partitioned table", {
  dir <- local_store()
  df <- stored_trades()
  df$at <- .POSIXct(1.7e9 + df$size, "Europe/Lisbon")
  first <- df[df$date < "2024-01-04", ]
  write_trades(dir, first, partition_by = "date")
  # Another time zone, other levels, and a date before the others.
  more <- df[df$date == "2024-01-04", ]
  more$at <- .POSIXct(more$at, "UTC")
  more$sym <- factor(rep_len(c("a", "c", NA), nrow(more)))
  early <- more
  early$date <- as.Date("2023-12-31")
  early$sym <- as.character(early$sym)
  early$sym[1] <- "text and no level"
  write_trades(dir, more, partition_by = "date")
  write_trades(dir, early, partition_by = "date")

  back <- read_store(dir)
  expect_identical(attr(back$at, "tzone"), "Europe/Lisbon")
  levels <- c("b", "a", "unused", "c", "text and no level")
  expect_identical(levels(back$sym), levels)
  text <- function(...) {
    unlist(lapply(list(...), function(x) as.character(x$sym)))
  }
  expect_identical(as.character(back$sym), text(early, first, more))
  expect_identical(back$size, c(early$size, first$size, more$size))

  # Rows of a date that is there are an error, and leave the store as it is.
  e <- expect_store_error(write_trades(dir, df, partition_by = "date"), dir)
  expect_match(conditionMessage(e), "2024.01.01 and 2 more", fixed = TRUE)
  # Or they replace those of that date alone.
  one <- more[1:2, ]
  one$size <- 1000:1001
  write_trades(dir, one, partition_by = "date", overwrite = TRUE)
  again <- read_store(dir)
  expect_identical(again$size, c(early$size, first$size, 1000:1001))
})

test_that("a day of whole times does not cut the fractions of another (#45)", {
  for (time in integer_times()) {
    whole <- one_column(time$x)
    part <- as_doubles(time$x)
    # A date has no part of a day.
    if (!inherits(part, "Date")) {
      part[] <- unclass(part) + 0.5
    }
    part <- one_column(part)
    for (days in list(list(whole, part), list(part, whole))) {
      dir <- local_store()
      for (i in 1:2) {
        days[[i]]$on <- as.Date("2024-01-01") + i
        ray_write_splayed(ray_table(days[[i]]), dir, "on")
      }
      got <- as.data.frame(ray_open(dir))$x
      want <- c(as.double(days[[1]]$x), as.double(days[[2]]$x))
      expect_identical(attributes(got), attributes(time$x))
      expect_identical(as.double(got), want)
      # Those of one day are what they were.
      q <- ray_filter(ray_open(dir), !is.na(on) & on == on)
      expect_identical(as.double(ray_collect(q)$x), want)
    }
  }
})

test_that("only a table with the same columns can be added to another", {
  dir <- local_store()
  df <- stored_trades(2)
  df$rank <- factor(c("lo", "hi"), levels = c("lo", "hi"), ordered = TRUE)
  write_trades(dir, df, partition_by = "date")
  df$date <- df$date + 100
  add <- function(df) {
    e <- expect_store_error(write_trades(dir, df, partition_by = "date"), dir)
    expect_match(conditionMessage(e), "column", fixed = TRUE)
  }
  add(df[-3])
  add(cbind(df, more = 1))
  add(df[c(2, 1, 3:7)])
  add(transform(df, size = as.double(size)))
  add(structure(df, names = sub("size", "qty", names(df))))
  # An ordered factor has no place for another level.
  add(transform(df, rank = factor("mid", ordered = TRUE)))
  add(transform(df, rank = "lo"))
  # The levels that it has are fine in any order, for the store's stay.
  df$rank <- factor(c("hi", "hi"), levels = c("hi", "lo"), ordered = TRUE)
  write_trades(dir, df, partition_by = "date")
  back <- read_store(dir)$rank
  expect_identical(levels(back), c("lo", "hi"))
  expect_identical(as.character(back), c("lo", "hi", "hi", "hi"))
  # When every date is replaced, nothing of the old columns is left.
  all <- data.frame(date = read_store(dir)$date, other = 1:4)
  ray_write_splayed(ray_table(all), dir, "date", overwrite = TRUE)
  expect_identical(as.data.frame(ray_open(dir)), all)
})

test_that("dates are added by the column that the table is partitioned by (#59)", {
  dir <- local_store()
  day <- as.Date("2024-01-02")
  df <- data.frame(d1 = day + 0:1, d2 = day + 100:101, x = 1:2)
  ray_write_splayed(ray_table(df), dir, "d1")
  more <- transform(df, d1 = d1 + 5)
  write <- function(by) {
    ray_write_splayed(ray_table(more), dir, by, overwrite = TRUE)
  }
  # New dates, or one of them is there.
  for (dates in list(day + 105:106, day + c(0, 5))) {
    more$d2 <- dates
    e <- expect_store_error(write("d2"), dir)
    expect_match(conditionMessage(e), "by `d1`, and not by `d2`", fixed = TRUE)
    expect_identical(as.data.frame(ray_open(dir)), df)
  }
  # When every date is replaced, nothing is left of the other ones.
  more$d2 <- day + 0:1
  write("d2")
  expect_identical(as.data.frame(ray_open(dir)), more)
  # Rayforce's own tables are partitioned by `date`.
  rows <- data.frame(day = day + 1, x = 3L)
  dir <- local_store()
  rayforce_write(
    rows["x"],
    file.path(dir, "2024.01.02", "table"),
    file.path(dir, ".sym")
  )
  e <- expect_store_error(ray_write_splayed(ray_table(rows), dir, "day"), dir)
  expect_match(conditionMessage(e), "by `date`, and not by `day`", fixed = TRUE)
  names(rows)[1] <- "date"
  ray_write_splayed(ray_table(rows), dir, "date")
  expect_identical(as.data.frame(ray_open(dir))$x, c(3L, 3L))
})

test_that("a logical that can be NA and an integer are two types of column (#43)", {
  day <- as.Date("2024-01-01")
  rt <- ray_table(data.frame(day = rep(day, 3), x = c(1L, NA, 3L)))
  flags <- ray_select(rt, day, x = x > 1L)
  for (tables in list(list(flags, rt), list(rt, flags))) {
    dir <- local_store()
    ray_write_splayed(tables[[1]], dir, "day")
    q <- do.call(ray_select, list(tables[[2]], day = day + 1, x = quote(x)))
    e <- expect_store_error(ray_write_splayed(q, dir, "day"), dir)
    expect_match(conditionMessage(e), "`x` I32 (logical)", fixed = TRUE)
    q <- do.call(ray_select, list(tables[[1]], day = day + 1, x = quote(x)))
    ray_write_splayed(q, dir, "day")
    want <- rbind(ray_collect(tables[[1]]), ray_collect(q))
    expect_identical(ray_collect(ray_open(dir)), want)
  }
})

test_that("text that is no level of an ordered factor is as NA there (#66)", {
  dir <- local_store()
  levels <- c("lo", "mid", "hi")
  df <- data.frame(d = as.Date("2024-01-01") + c(0, 0, 1, 1), g = c(1:2, 1:2))
  df$f <- factor(c("hi", "lo", "mid", NA), levels, ordered = TRUE)
  ray_write_splayed(ray_table(df), dir, partition_by = "d")
  # Rayforce adds a day, and knows of no levels.
  rayforce_write(
    data.frame(g = c(1L, 3L), f = c("other", "zz")),
    file.path(dir, "2024.01.05", "table"),
    file.path(dir, ".sym")
  )
  rt <- ray_open(dir)
  text <- c("hi", "lo", "mid", NA, "other", "zz")
  expect_identical(as.data.frame(rt)$f, text)
  e <- expect_error(
    as.data.frame(rt, stringsAsFactors = TRUE),
    class = "zuray_value_error"
  )
  expect_match(conditionMessage(e), "\"other\"", fixed = TRUE)
  # What R makes of the text with these levels.
  f <- factor(text, levels, ordered = TRUE)
  g <- c(1L, 2L, 1L, 2L, 1L, 3L)
  for (fun in c("min", "max")) {
    for (na_rm in c(FALSE, TRUE)) {
      expr <- call(fun, quote(f), na.rm = na_rm)
      # Of no values R gives an error, and zuray NA.
      best <- function(x) {
        if (all(is.na(x))) x[1] else do.call(fun, list(x, na.rm = na_rm))
      }
      want <- vapply(split(f, g), function(x) as.character(best(x)), "")
      got <- do.call(ray_group, list(rt, "g", m = expr)) |>
        ray_arrange(g) |>
        ray_collect()
      expect_identical(got$m, unname(want), label = deparse(expr))
      at <- ray_table(data.frame(g = 1:3))
      got <- do.call(
        ray_window_join,
        list(at, rt, NULL, "g", c(0L, 0L), m = expr)
      )
      expect_identical(ray_collect(got)$m, unname(want), label = deparse(expr))
    }
  }
  sorted <- ray_collect(ray_arrange(rt, f))$f
  expect_identical(sorted, c("lo", "mid", "hi", NA, "other", "zz"))
})

test_that("a store has more than one table", {
  dir <- local_store()
  df <- stored_trades()
  quotes <- data.frame(date = as.Date("2024-01-02"), bid = c("p", "q"))
  write_trades(dir, df, partition_by = "date", table = "trades")
  ray_write_splayed(ray_table(quotes), dir, "date", table = "quotes")
  e <- expect_error(ray_open(dir), class = "zuray_argument_error")
  expect_match(conditionMessage(e), "`quotes`, `trades`", fixed = TRUE)
  expect_identical(as.data.frame(ray_open(dir, "quotes")), quotes)
  expect_identical(read_store(dir, "trades"), df)
  expect_store_error(ray_open(dir, "other"), dir)
})

test_that("no two tables have names that differ only in case (#60)", {
  # On some systems the two are one directory, on others not.
  df <- data.frame(date = as.Date("2024-01-02") + 0:1, x = 1:2)
  other <- transform(df, date = date + 5)
  for (names in list(
    c("table", "Table"),
    c("\u00e9t\u00e9", "\u00c9t\u00e9")
  )) {
    dir <- local_store()
    ray_write_splayed(ray_table(df), dir, "date", names[1])
    for (rows in list(df, other)) {
      for (overwrite in c(FALSE, TRUE)) {
        e <- expect_store_error(
          ray_write_splayed(ray_table(rows), dir, "date", names[2], overwrite),
          dir
        )
        called <- sprintf("called `%s`", names[1])
        expect_match(conditionMessage(e), called, fixed = TRUE)
      }
    }
    ray_write_splayed(ray_table(other), dir, "date", names[1])
    expect_identical(as.data.frame(ray_open(dir))$x, c(1:2, 1:2))
  }
})

test_that("a table's name can have letters that are not ASCII (#61)", {
  df <- data.frame(date = as.Date("2024-01-02") + 0:1, x = 1:2)
  more <- transform(df, date = date + 5)
  dir <- local_store()
  name <- "pre\u00e7os"
  ray_write_splayed(ray_table(df), dir, "date", name)
  expect_identical(as.data.frame(ray_open(dir)), df)
  expect_identical(as.data.frame(ray_open(dir, name)), df)
  # Also when it is given in another encoding.
  latin <- iconv(name, "UTF-8", "latin1")
  expect_identical(as.data.frame(ray_open(dir, latin)), df)
  ray_write_splayed(ray_table(more), dir, "date", latin)
  expect_identical(as.data.frame(ray_open(dir)), rbind(df, more))
  # Beside others, before and after it.
  for (other in c("a", "quotes", "\u4ef7\u683c")) {
    ray_write_splayed(ray_table(more), dir, "date", other)
    expect_identical(as.data.frame(ray_open(dir, other)), more)
  }
  e <- expect_error(ray_open(dir), class = "zuray_argument_error")
  listed <- "`a`, `pre\u00e7os`, `quotes`, `\u4ef7\u683c`"
  expect_match(conditionMessage(e), listed, fixed = TRUE)
})

test_that("a name that this session cannot write is refused, not changed", {
  dir <- local_store()
  rt <- ray_table(data.frame(date = as.Date("2024-01-02"), x = 1))
  ray_write_splayed(rt, dir, "date", "plain")
  ray_write_splayed(rt, dir, "date", "pre\u00e7os")
  withr::local_locale(LC_CTYPE = "C")
  skip_if(l10n_info()[["UTF-8"]], "a C locale is UTF-8 here")
  for (call in list(
    quote(ray_write_splayed(rt, dir, "date", "caf\u00e9")),
    quote(ray_open(dir, "pre\u00e7os"))
  )) {
    expect_error(eval(call), class = "zuray_argument_error")
  }
  # Windows does not find a directory whose name the locale does not have.
  if (.Platform$OS.type != "windows") {
    expect_error(ray_open(dir), class = "zuray_argument_error")
  }
  expect_length(list.files(file.path(dir, "2024.01.02")), 2)
  expect_identical(nrow(as.data.frame(ray_open(dir, "plain"))), 1L)
})

test_that("a file whose name is no text is not looked at", {
  dir <- local_store()
  df <- data.frame(date = as.Date("2024-01-02"), x = 1)
  ray_write_splayed(ray_table(df), dir, "date")
  # Not every system has such names. On Windows they are an error.
  strange <- "a\xff"
  for (path in file.path(c(dir, file.path(dir, "2024.01.02")), strange)) {
    try(suppressWarnings(dir.create(path)), silent = TRUE)
  }
  expect_no_warning(got <- as.data.frame(ray_open(dir)))
  expect_identical(got, df)
})

# ---- what is refused ---------------------------------------------------------

test_that("a file in the directory of a date is no table (#44)", {
  dir <- local_store()
  day <- file.path(dir, "2024.01.02")
  dir.create(day, recursive = TRUE)
  no_table <- function(...) {
    e <- expect_store_error(ray_open(dir, ...), dir)
    expect_match(conditionMessage(e), "no table", fixed = TRUE)
  }
  no_table()
  writeLines("a,b", file.path(day, "foo"))
  no_table()
  no_table("foo")

  # Beside a good table it is left alone.
  trades <- stored_trades()
  write_trades(dir, trades, partition_by = "date")
  writeLines("x", file.path(dir, "README"))
  for (name in c("README", "Thumbs.db", "TABLE.csv")) {
    writeLines("x", file.path(dir, "2024.01.01", name))
  }
  expect_identical(read_store(dir), trades)
  expect_identical(read_store(dir, "table"), trades)
  no_table("README")
  later <- trades[1:2, ]
  later$date <- as.Date("2024-02-01") + 0:1
  write_trades(dir, later, partition_by = "date")
  expect_identical(nrow(read_store(dir)), nrow(trades) + 2L)
  # A second table is one still.
  write_trades(dir, later, partition_by = "date", table = "other")
  expect_error(
    ray_open(dir),
    "`other`, `table`",
    class = "zuray_argument_error"
  )
})

test_that("a table whose partitions vanish while it is opened is an error (#44)", {
  dir <- local_store()
  write_trades(dir, partition_by = "date")
  # Another process deletes them when their dates have been read.
  local_mocked_bindings(read_bytes = function(path) {
    unlink(Sys.glob(file.path(dir, "*", "table")), recursive = TRUE)
    NULL
  })
  e <- expect_error(ray_open(dir), class = "zuray_store_error")
  expect_match(conditionMessage(e), "has no table `table`", fixed = TRUE)
  # And the engine is not asked for a table of no parts.
  keys <- eval_handle("(as 'DATE [])")
  no <- .Call(
    zuray_parted_open,
    dir,
    "table",
    character(),
    keys,
    "date",
    0L,
    TRUE
  )
  expect_s3_class(no, "zuray_failure")
  expect_identical(no$code, "io")
})

test_that("a table is opened whole, whenever another one replaces it (#57)", {
  old <- data.frame(date = as.Date("2024-01-02") + 0:1, v = 1:2)
  # One call that replaces a date and adds two.
  more <- data.frame(date = as.Date("2024-01-02") + c(0, 2, 3), v = 11:13)
  for (by in list(NULL, "date")) {
    new <- if (is.null(by)) more else rbind(more[1, ], old[2, ], more[2:3, ])
    row.names(new) <- NULL
    for (k in 1:100) {
      dir <- local_store()
      ray_write_splayed(ray_table(old), dir, by)
      got <- with_other_write(
        k,
        dir,
        function() as.data.frame(ray_open(dir)),
        function() ray_write_splayed(ray_table(more), dir, by, overwrite = TRUE)
      )
      if (is.null(got)) {
        break
      }
      expect_false(inherits(got$other, "error"))
      expect_in(list(got$run), list(old, new))
    }
    expect_gt(k, 2)
  }
})

test_that("of two writes that do not fit, one is refused, whenever it comes (#58)", {
  day <- as.Date("2024-01-02")
  whole <- data.frame(date = day + 1, price = 1:2)
  other <- data.frame(date = day, price = c(1.5, 2.5))
  keys <- data.frame(date = day + 2, day = day + 7:8, price = 3:4)
  write <- function(df, by = NULL, ...) {
    force(df)
    function(dir) ray_write_splayed(ray_table(df), dir, by, ...)
  }
  # Each is list(what is there before, two writes); the rows they write are `data`.
  pairs <- list(
    types = list(NULL, write(whole, "date"), write(other, "date")),
    keys = list(NULL, write(keys, "date"), write(keys, "day")),
    splayed = list(NULL, write(whole), write(other, "date")),
    parted = list(NULL, write(whole, "date"), write(other)),
    names = list(
      NULL,
      write(whole, "date"),
      write(transform(whole, date = day), "date", "Table")
    ),
    replaced = list(
      write(other, "date"),
      write(transform(whole, date = day), "date", overwrite = TRUE),
      write(transform(other, date = day + 5), "date")
    )
  )
  for (name in names(pairs)) {
    pair <- pairs[[name]]
    # What each of them leaves when it is alone.
    alone <- lapply(pair[2:3], function(second) {
      dir <- local_store()
      if (!is.null(pair[[1]])) {
        pair[[1]](dir)
      }
      second(dir)
      as.data.frame(ray_open(dir))
    })
    for (k in 1:100) {
      dir <- local_store()
      if (!is.null(pair[[1]])) {
        pair[[1]](dir)
      }
      got <- with_other_write(
        k,
        dir,
        function() pair[[2]](dir),
        function() pair[[3]](dir)
      )
      if (is.null(got)) {
        break
      }
      failed <- vapply(got, inherits, NA, "zuray_store_error")
      label <- paste(name, k)
      expect_identical(sum(failed), 1L, label = label)
      rows <- tryCatch(as.data.frame(ray_open(dir)), error = conditionMessage)
      expect_identical(rows, alone[[which(!failed)[1]]], label = label)
    }
    expect_gt(k, 2)
  }
})

test_that("of two writes that fit both count, whenever the other one comes (#66)", {
  day <- as.Date("2024-01-02")
  old <- data.frame(date = day, v = 1:2)
  mine <- data.frame(date = day + 1, v = 3:4)
  other <- data.frame(date = day + 2, v = 5:6)
  # Each is list(partition_by, my rows, the other's, all that is there then).
  cases <- list(
    splayed = list(NULL, mine, other, mine),
    added = list("date", mine, other, rbind(old, mine, other)),
    replaced = list("date", mine, transform(mine, v = 7:8), rbind(old, mine))
  )
  for (name in names(cases)) {
    case <- cases[[name]]
    write <- function(df, dir) {
      ray_write_splayed(ray_table(df), dir, case[[1]], overwrite = TRUE)
    }
    for (k in 1:100) {
      dir <- local_store()
      write(old, dir)
      got <- with_other_write(
        k,
        dir,
        function() write(case[[2]], dir),
        function() write(case[[3]], dir)
      )
      if (is.null(got)) {
        break
      }
      label <- paste(name, k)
      expect_false(inherits(got$run, "error"), label = label)
      expect_false(inherits(got$other, "error"), label = label)
      back <- as.data.frame(ray_open(dir))
      expect_identical(back, case[[4]], label = label)
    }
    expect_gt(k, 2)
  }
})

test_that("arguments are checked before anything is written", {
  dir <- local_store()
  rt <- ray_table(stored_trades(), strings = "note")
  refused <- function(expr, class = "zuray_argument_error") {
    expect_error(expr, class = class)
    expect_false(file.exists(dir))
  }
  refused(ray_write_splayed(stored_trades(), dir))
  refused(ray_write_splayed(rt, NA_character_))
  refused(ray_write_splayed(rt, ""))
  refused(ray_write_splayed(rt, dir, overwrite = NA))
  refused(ray_write_splayed(rt, dir, table = "x"))
  refused(ray_write_splayed(rt, dir, "nothing"))
  refused(ray_write_splayed(rt, dir, "size"))
  refused(ray_write_splayed(rt, dir, "date", table = "a/b"))
  refused(ray_write_splayed(rt, dir, "date", table = ".hidden"))
  refused(ray_write_splayed(ray_filter(rt, size > 99), dir, "date"))
  refused(ray_write_splayed(ray_select(rt, date), dir, "date"))
  refused(ray_open(1))
  refused(ray_open(dir, check = "yes"))
  refused(ray_open(dir), "zuray_store_error")

  # The years with four digits are the ones with a directory.
  for (bad in list(NA, -719529, 2932897)) {
    for (row in 1:3) {
      df <- data.frame(on = .Date(replace(numeric(3), row, bad)), x = 1)
      rt <- ray_table(df)
      e <- tryCatch(ray_write_splayed(rt, dir, "on"), error = identity)
      expect_s3_class(e, "zuray_value_error")
      expect_identical(e$column, "on")
      expect_equal(e$row, row)
    }
  }
  expect_false(file.exists(dir))
})

test_that("a column's name has to be good for a file on every system", {
  dir <- local_store()
  write <- function(names) {
    df <- structure(as.list(seq_along(names)), names = names)
    df <- structure(df, class = "data.frame", row.names = 1L)
    ray_write_splayed(ray_table(df), dir)
    df
  }
  bad <- list(
    ".d",
    ".x",
    "a/b",
    "a\\b",
    "a:b",
    "a*",
    "a?",
    "a\"b",
    "<",
    ">",
    "|",
    "a\nb",
    "a.",
    "a ",
    "con",
    "NUL",
    "com1.x",
    "LPT9",
    strrep("n", 201),
    c("price", "Price"),
    c("x", "x.link"),
    c("x.tmp", "X")
  )
  for (names in bad) {
    e <- expect_error(write(names), class = "zuray_argument_error")
    expect_match(conditionMessage(e), "is stored in a file with its name")
    expect_false(file.exists(dir))
  }
  good <- c(
    "a b",
    "Sepal.Length",
    "h\u00e9",
    "\u4e2d",
    "%",
    "a'b",
    "`",
    strrep("n", 200)
  )
  df <- write(good)
  expect_identical(as.data.frame(ray_open(dir)), df)
})

test_that("a directory can have a name that is not ASCII (#66)", {
  skip_if_not(l10n_info()[["UTF-8"]], "this session is not in UTF-8")
  df <- stored_trades()
  for (by in list(NULL, "date")) {
    dir <- file.path(local_store(), "h\u00e9 \u4e2d", "\u00fc")
    for (i in 1:2) {
      write_trades(dir, df, by, overwrite = i == 2)
      expect_true(dir.exists(dir))
      expect_identical(read_store(dir), df)
    }
    # A message about it has its name.
    unlink(file.path(dir, ".sym"))
    e <- expect_error(ray_open(dir), class = "zuray_store_error")
    expect_match(conditionMessage(e), "h\u00e9 \u4e2d", fixed = TRUE)
  }
})

test_that("two names that are one file here do not become one column", {
  dir <- local_store()
  # An e with an accent, as one character and as two.
  names <- c("h\u00e9", "he\u0301")
  df <- structure(
    list(1, 2),
    names = names,
    class = "data.frame",
    row.names = 1L
  )
  # Whether this disk takes one for the other, as that of macOS does.
  probe <- local_store()
  dir.create(probe)
  file.create(file.path(probe, names[1]))
  if (file.exists(file.path(probe, names[2]))) {
    expect_store_error(ray_write_splayed(ray_table(df), dir))
    expect_store_error(ray_open(dir))
  } else {
    ray_write_splayed(ray_table(df), dir)
    expect_identical(as.data.frame(ray_open(dir)), df)
  }
})

test_that("a directory with something else in it is left alone", {
  dir <- local_store()
  dir.create(dir)
  rt <- ray_table(data.frame(date = as.Date("2024-01-01"), x = 1))
  writeLines("mine", file.path(dir, "notes.txt"))
  expect_store_error(ray_write_splayed(rt, dir), dir)
  expect_store_error(ray_write_splayed(rt, dir, "date"), dir)
  expect_store_error(ray_write_splayed(rt, file.path(dir, "notes.txt")), dir)
  expect_store_error(ray_open(dir), dir)

  # Nor does one kind of store become the other.
  splayed <- file.path(dir, "splayed")
  parted <- file.path(dir, "parted")
  ray_write_splayed(rt, splayed)
  ray_write_splayed(rt, parted, "date")
  for (overwrite in c(TRUE, FALSE)) {
    expect_store_error(
      ray_write_splayed(rt, splayed, "date", overwrite = overwrite),
      dir
    )
    expect_store_error(
      ray_write_splayed(rt, parted, overwrite = overwrite),
      dir
    )
  }
  expect_error(ray_open(splayed, "table"), class = "zuray_argument_error")

  # Rayforce has partitions by other things.
  dir.create(file.path(parted, "2024.02"))
  expect_store_error(ray_open(parted), dir)
  unlink(file.path(parted, "2024.02"), recursive = TRUE)
  dir.create(file.path(parted, "2024.02.30"))
  expect_store_error(ray_open(parted), dir)
})

# ---- writes that do not end ---------------------------------------------------

test_that("a write that fails leaves the table that was there, or none", {
  skip_on_os("windows") # it has no such permissions
  skip_if(Sys.info()[["user"]] == "root", "root can write anywhere")
  dir <- local_store()
  dir.create(dir)
  rt <- ray_table(stored_trades())
  Sys.chmod(dir, "0555")
  withr::defer(Sys.chmod(dir, "0755"))
  expect_store_error(ray_write_splayed(rt, dir), dir)
  expect_store_error(ray_write_splayed(rt, dir, "date"), dir)
  expect_store_error(ray_write_splayed(rt, file.path(dir, "new")), dir)
  Sys.chmod(dir, "0755")

  # When the first of three partitions cannot be moved in, all is as it was.
  ray_write_splayed(rt, dir, "date")
  day <- file.path(dir, "2024.01.01", "table")
  Sys.chmod(day, "0555")
  withr::defer(Sys.chmod(day, "0755"))
  other <- ray_select(rt, sym, date, price = 0, size, buy, note)
  write <- function() ray_write_splayed(other, dir, "date", overwrite = TRUE)
  expect_store_error(write(), dir)
  Sys.chmod(day, "0755")
  expect_identical(read_store(dir), as_written(rt))

  # The last of three partitions cannot be moved in. Two are, and so the table is
  # refused until all three are written.
  day <- file.path(dir, "2024.01.04", "table")
  Sys.chmod(day, "0555")
  withr::defer(Sys.chmod(day, "0755"))
  expect_error(
    ray_write_splayed(rt, dir, "date", overwrite = TRUE),
    class = "zuray_store_error"
  )
  e <- expect_store_error(ray_open(dir), dir)
  expect_match(conditionMessage(e), "2024.01.01 and 2 more", fixed = TRUE)
  Sys.chmod(day, "0755")
  one <- ray_filter(rt, size == 1)
  expect_store_error(ray_write_splayed(one, dir, "date", overwrite = TRUE), dir)
  ray_write_splayed(rt, dir, "date", overwrite = TRUE)
  expect_identical(read_store(dir), as_written(rt))
})

test_that("Ctrl-C leaves a whole table", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  for (by in list(NULL, "date")) {
    dir <- local_store()
    result <- stop_writing(dir, by, function(process) {
      wait_until(process, function() is_written(dir))
      send_ctrl_c(process)
    })
    expect_true("interrupt" %in% result$how)
    expect_lt(result$seconds, 5)
    expect_whole(dir)
    # Nothing of the write that was stopped is left.
    expect_false(dir.exists(file.path(dir, ".zuray.tmp")))
    expect_lte(length(list.files(file.path(dir, ".generations"))), 1)
  }
})

test_that("Ctrl-C while the dates are moved in waits for the last one", {
  df <- data.frame(date = as.Date("2024-01-01") + 0:3, k = letters[1:4])
  dir <- local_store()
  ray_write_splayed(ray_table(df), dir, partition_by = "date")
  df$k <- LETTERS[1:4]
  .Call(zuray_test_stop_held)
  how <- tryCatch(
    ray_write_splayed(
      ray_table(df),
      dir,
      partition_by = "date",
      overwrite = TRUE
    ),
    interrupt = class
  )
  expect_contains(how, "zuray_interrupt")
  expect_identical(read_store(dir), df)
  # The next call hears nothing of it.
  expect_identical(ray_collect(ray_filter(ray_open(dir), k == "B"))$k, "B")
})

test_that("a process that is killed leaves a whole table, or one that is refused", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  for (by in list(NULL, "date")) {
    dir <- local_store()
    for (i in 1:3) {
      stop_writing(dir, by, function(process) {
        # Before there is a table, a kill leaves none, which is no test.
        wait_until(process, function() is_written(dir))
        Sys.sleep(i / 10)
        process$kill()
        process$wait()
      })
      refused <- tryCatch(
        {
          ray_open(dir)
          NA
        },
        zuray_store_error = conditionMessage
      )
      if (is.na(refused)) {
        expect_whole(dir)
      } else {
        # A splayed table is replaced in one step, so only partitions can be.
        expect_identical(by, "date")
        expect_match(refused, "cut off")
      }
    }
    # The next write goes on from there.
    df <- stored_trades()
    df$date <- as.Date("2024-01-01") + rep(0:2, each = 10)
    write_trades(dir, df, partition_by = by, overwrite = TRUE)
    expect_identical(read_store(dir), df)
    expect_false(dir.exists(file.path(dir, ".zuray.tmp")))
  }
})

test_that("a table can be opened while another process replaces it", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  for (by in list(NULL, "date")) {
    dir <- local_store()
    seen <- integer()
    watch <- function(process) {
      wait_until(process, function() is_written(dir))
      start <- Sys.time()
      took <- function() as.numeric(Sys.time() - start, units = "secs")
      # Longer where one table takes that long to read.
      while (took() < 3 || (length(unique(seen)) < 2 && took() < 60)) {
        expect_whole(dir)
        seen <<- c(seen, ray_collect(ray_filter(ray_open(dir), k == "s1"))$i[1])
      }
      # The reading did not stop the writer.
      expect_true(process$is_alive())
      process$kill()
      process$wait()
    }
    stop_writing(dir, by, watch, reader_pause(by))
    expect_false(is.unsorted(seen))
    expect_gt(length(unique(seen)), 1)
  }
})

test_that("dates that two processes add are there whole, or not yet (#66)", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  dir <- local_store()
  n <- 1e4
  first <- data.frame(date = as.Date("2000-01-01"), new = "first", i = 0L)
  ray_write_splayed(ray_table(first), dir, "date")
  add <- function(dir, n, start, pause) {
    cat("ready\n")
    flush(stdout())
    for (i in 1:1000) {
      # Text that is new, so that the symbol file that all dates share grows.
      new <- paste(start, i, seq_len(n) %% 50)
      df <- data.frame(date = as.Date(start) + i, new = new, i = i)
      repeat {
        done <- tryCatch(
          is.null(ray_write_splayed(ray_table(df), dir, "date")),
          zuray_store_error = function(e) {
            if (e$code == "locked") NA else stop(e)
          }
        )
        if (!is.na(done)) break
      }
      # So that the other one has its turn, and the reader too.
      Sys.sleep(pause)
    }
  }
  starts <- c("2010-01-01", "2030-01-01")
  pause <- max(0.01, reader_pause("date"))
  processes <- lapply(starts, function(start) {
    in_process(add, list(dir, n, start, pause), start = callr::r_bg)
  })
  withr::defer(lapply(processes, function(process) process$kill()))
  for (process in processes) {
    wait_ready(process)
  }
  begun <- Sys.time()
  took <- function() as.numeric(Sys.time() - begun, units = "secs")
  seen <- c(0L, 0L)
  while ((took() < 3 || any(seen < 3)) && took() < 60) {
    df <- as.data.frame(ray_open(dir))
    for (w in 1:2) {
      of_w <- df[startsWith(df$new, starts[w]), ]
      if (nrow(of_w) == 0) {
        expect_identical(seen[w], 0L)
        next
      }
      # Those of one process come in turn, each with all its rows.
      days <- rep(seq_len(max(of_w$i)), each = n)
      expect_identical(of_w$i, days)
      expect_identical(of_w$date, as.Date(starts[w]) + days)
      expect_identical(of_w$new, paste(starts[w], days, seq_len(n) %% 50))
      expect_gte(max(days), seen[w])
      seen[w] <- max(days)
    }
  }
  expect_true(all(seen >= 3))
  for (process in processes) {
    expect_true(process$is_alive())
  }
})

test_that("a table that is replaced at each try is given up after twenty", {
  read <- read_bytes
  for (by in list(NULL, "date")) {
    dir <- local_store()
    write_trades(dir, partition_by = by)
    # The record is read once in a try, and with partitions once more at its end.
    reads <- if (is.null(by)) 1 else 2
    open_replaced <- function(tries) {
      calls <- 0
      writing <- FALSE
      local_mocked_bindings(read_bytes = function(path) {
        bytes <- read(path)
        if (!writing) {
          first <- calls %% reads == 0
          calls <<- calls + 1
          if (first && calls <= tries * reads) {
            writing <<- TRUE
            write_trades(dir, partition_by = by, overwrite = TRUE)
            writing <<- FALSE
          }
        }
        bytes
      })
      read_store(dir)
    }
    expect_identical(open_replaced(19), stored_trades())
    e <- expect_error(open_replaced(20), class = "zuray_store_error")
    expect_identical(e$code, "changed")
    expect_identical(read_store(dir), stored_trades())
  }
})

test_that("a file that is replaced while it is read comes whole", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  dir <- withr::local_tempdir()
  path <- file.path(dir, "record")
  kinds <- list(as.raw(rep(1, 100)), as.raw(rep(2, 200000)))
  writeBin(kinds[[1]], path)
  process <- in_process(
    function(dir, kinds) {
      cat("ready\n")
      flush(stdout())
      repeat {
        for (bytes in kinds) {
          writeBin(bytes, file.path(dir, "next"))
          # Windows can refuse it while the file is read.
          suppressWarnings(file.rename(
            file.path(dir, "next"),
            file.path(dir, "record")
          ))
        }
      }
    },
    list(dir, kinds),
    start = callr::r_bg
  )
  withr::defer(process$kill())
  wait_ready(process)
  seen <- integer()
  until <- Sys.time() + 2
  # Longer where few reads are made in that time.
  while (
    Sys.time() < until || (!all(1:2 %in% seen) && Sys.time() < until + 60)
  ) {
    bytes <- read_bytes(path)
    seen <- c(seen, if (is.null(bytes)) 0L else match(list(bytes), kinds))
  }
  # Both kinds, and nothing between them.
  expect_setequal(seen, 1:2)
  expect_true(process$is_alive())
  expect_null(read_bytes(file.path(dir, "none")))
})

test_that("a table that appears just before the write is not replaced", {
  # R has looked by then, so this asks the C code, which looks again.
  dir <- local_store()
  df <- stored_trades()
  write_trades(file.path(dir, "splayed"), df)
  write_trades(file.path(dir, "parted"), df, partition_by = "date")
  source <- stored_source(ray_table(df[1:3, ], strings = "note"), quote(test()))
  bytes <- raw(1)
  path <- file.path(dir, "splayed")
  done <- .Call(zuray_splayed_write, source$handle, path, FALSE, bytes)
  expect_true(is_code(done, "exists"))

  write <- function(old) {
    path <- file.path(dir, "parted")
    days <- .Call(zuray_table_days, source$handle, 2L)
    dates <- date_dirs(days)
    records <- list(old, bytes, bytes)
    args <- list(source$handle, 2L, path, "table", dates, days, FALSE, records)
    do.call(.Call, c(list(zuray_parted_write), args))
  }
  # The record is not the one that R has read, or it is.
  expect_true(is_code(write(NULL), "changed"))
  record <- parted_record_path(file.path(dir, "parted"), "table")
  expect_true(is_code(write(read_bytes(record)), "exists"))
  for (name in c("splayed", "parted")) {
    expect_identical(read_store(file.path(dir, name)), df)
  }
})

test_that("a write waits for a lock that is soon let go", {
  skip_on_cran() # it needs a machine that is not busy
  skip_if_not_installed("callr")
  dir <- local_store()
  write_trades(dir, partition_by = "date")
  # A process that opens the table has it for an instant, to see whether a writer does.
  process <- in_process(
    function(dir) {
      lock <- zuray:::store_lock(dir, NULL)
      cat("ready\n")
      flush(stdout())
      Sys.sleep(0.4)
      zuray:::store_unlock(lock)
    },
    list(dir),
    start = callr::r_bg
  )
  wait_ready(process)
  expect_no_error(write_trades(dir, partition_by = "date", overwrite = TRUE))
  process$wait()
  expect_null(process$get_result())
  expect_identical(read_store(dir), stored_trades())
})

test_that("one process at a time writes to a store", {
  skip_if_not_installed("callr")
  for (by in list(NULL, "date")) {
    dir <- local_store()
    write_trades(dir, partition_by = by)
    process <- in_process(
      function(dir, done) {
        # A write that waits for this file when it has the lock.
        lock <- zuray:::store_lock(dir, NULL)
        cat("ready\n")
        flush(stdout())
        while (!file.exists(done)) {
          Sys.sleep(0.02)
        }
        zuray:::store_unlock(lock)
      },
      list(dir, done <- withr::local_tempfile()),
      start = callr::r_bg
    )
    wait_ready(process)
    write <- function() write_trades(dir, partition_by = by, overwrite = TRUE)
    e <- expect_store_error(write(), dir)
    expect_identical(e$code, "locked")
    expect_match(conditionMessage(e), "another process")
    # The table can be read meanwhile.
    expect_identical(read_store(dir), stored_trades())
    file.create(done)
    process$wait()
    expect_null(process$get_result())
    write()
    expect_identical(read_store(dir), stored_trades())
  }
})

test_that("a fork that lets a store go does not do so for its parent", {
  skip_on_os("windows") # it has no fork()
  skip_if_not_installed("callr")
  # In a process of its own: once callr has started one, parallel does not hear of its
  # children's end any more.
  seen <- in_process(
    function(dir) {
      lock <- zuray:::store_lock(dir, quote(test()))
      busy <- function() .Call(zuray:::zuray_parted_busy, dir)
      # The fork has the lock's file open too.
      let_go <- function(i) zuray:::store_unlock(lock)
      parallel::mclapply(1:2, let_go, mc.cores = 2)
      held <- busy()
      zuray:::store_unlock(lock)
      c(held, busy())
    },
    list(local_store())
  )
  expect_identical(seen, c(TRUE, FALSE))
})

test_that("a store is let go although a fork has its lock open", {
  skip_on_os("windows") # it has no fork()
  skip_if_not_installed("callr")
  seen <- in_process(
    function(dir) {
      lock <- zuray:::store_lock(dir, quote(test()))
      child <- parallel::mcparallel(Sys.sleep(60))
      on.exit(tools::pskill(child$pid, tools::SIGKILL))
      zuray:::store_unlock(lock)
      .Call(zuray:::zuray_parted_busy, dir)
    },
    list(local_store())
  )
  expect_false(seen)
})

test_that("a store is let go after any end", {
  dir <- local_store()
  busy <- function() .Call(zuray_parted_busy, dir)
  lock <- store_lock(dir, quote(test()))
  expect_true(busy())
  again <- tryCatch(store_lock(dir, quote(test())), error = identity)
  expect_identical(again$code, "locked")
  store_unlock(lock)
  store_unlock(lock)
  expect_false(busy())
  # A write that is refused when it has the lock, and one that nobody lets go.
  write_trades(dir, partition_by = "date")
  expect_store_error(write_trades(dir, partition_by = "date"), dir)
  expect_false(busy())
  store_lock(dir, quote(test()))
  gc()
  expect_false(busy())
})
