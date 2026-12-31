test_that("every type comes back identical, whatever rows are missing", {
  types <- column_types()
  for (type in names(types)) {
    x <- types[[type]]
    n <- length(x)
    rows <- list(
      all = seq_len(n),
      none = integer(),
      one = 1L,
      last = n,
      reversed = rev(seq_len(n)),
      # More rows than are copied at a time.
      many = rep_len(seq_len(n), 70000)
    )
    for (i in names(rows)) {
      df <- one_column(x[rows[[i]]])
      back <- round_trip(df, factors = is.factor(x))
      expect_identical(back, df, label = paste(type, i))
    }
  }
})

test_that("columns of all types come back together, in order", {
  types <- column_types()
  df <- lapply(types, function(x) x[c(1:3, length(x))])
  df <- structure(df, class = "data.frame", row.names = .set_row_names(4L))
  factors <- c("factor", "ordered")
  expect_identical(round_trip(df, factors = TRUE)[factors], df[factors])
  # The engine does not keep factors: they are text unless asked for.
  df[factors] <- lapply(df[factors], as.character)
  expect_identical(round_trip(df), df)
})

test_that("the engine holds the date and time R means", {
  # Rayfall's own printing, so that two opposite errors cannot cancel.
  dates <- c("1582-10-15", "1969-12-31", "1970-01-01", "1999-12-31", NA)
  expect_identical(
    engine_text(as.Date(c(dates, "2000-01-01", "2000-02-29", "2100-03-01"))),
    paste(
      "[1582.10.15 1969.12.31 1970.01.01 1999.12.31 0Nd",
      "2000.01.01 2000.02.29 2100.03.01]"
    )
  )
  day <- function(x) as.POSIXct(x, tz = "UTC")
  stamps <- c(day("1970-01-01") - 0.75, day("2000-01-01") - c(1, 0), NA)
  # Two at a time: the engine prints the start of a longer line.
  expect_identical(
    c(engine_text(stamps[1:2]), engine_text(stamps[3:4])),
    c(
      "[1969.12.31D23:59:59.250000000 1999.12.31D23:59:59.000000000]",
      "[2000.01.01D00:00:00.000000000 0Np]"
    )
  )
  # The instant, not the clock of the time zone: 02:30 in Sydney is the day
  # before in UTC.
  sydney <- as.POSIXct("2024-03-01 02:30:00", tz = "Australia/Sydney")
  expect_identical(engine_text(sydney), "[2024.02.29D15:30:00.000000000]")
  # To the microsecond, although no double is exactly this one.
  micro <- as.POSIXct("2024-02-29 12:34:56", tz = "UTC") + 0.123456
  expect_identical(engine_text(micro), "[2024.02.29D12:34:56.123456000]")

  expect_identical(
    engine_text(as.difftime(c(-1.5, 26, NA), units = "hours")),
    "[-0D01:30:00.000000000 1D02:00:00.000000000 0Nn]"
  )
  skip_if_not_installed("hms")
  expect_identical(
    engine_text(hms::hms(c(45296.789, -1.5, 90000, NA))),
    "[12:34:56.789 -00:00:01.500 25:00:00.000 0Nt]"
  )
})

test_that("the engine holds the numbers and the text R means", {
  expect_identical(engine_text(c(TRUE, FALSE)), "[true false]")
  expect_identical(engine_text(c(1L, NA, -5L)), "[1i 0Ni -5i]")
  expect_identical(engine_text(c(1.5, NaN, NA, -2)), "[1.5 0Nf 0Nf -2.0]")
  expect_identical(engine_text(c("a", NA, "b c")), "[a ' b c]")
  expect_identical(engine_text(factor(c("y", "x", NA))), "[y x ']")
  expect_identical(
    engine_text(int64(c("9223372036854775807", NA, "-1"))),
    "[9223372036854775807 0Nl -1]"
  )
})

test_that("64-bit integers go in as zuint's or bit64's, and come out as zuint's", {
  text <- c("9223372036854775807", "-9223372036854775807", NA)
  # Next to 2^53, where doubles begin to skip integers.
  text <- c(text, "9007199254740991", "9007199254740992", "9007199254740993")
  x <- int64(text)
  back <- round_trip(one_column(x))$x
  expect_identical(back, x)
  expect_identical(as.character(back), text)
  expect_identical(ray_eval("x", x = x), x)

  skip_if_not_installed("bit64")
  old <- bit64::as.integer64(text)
  expect_identical(class(old), "integer64")
  rt <- ray_table(one_column(old))
  expect_identical(table_info(rt)$types, "I64")
  back <- as.data.frame(rt)$x
  expect_identical(class(back), c("zu_int64", "integer64"))
  expect_identical(back, x)
  expect_identical(as.character(back), text)
  expect_identical(ray_eval("x", x = old), x)
  expect_identical(class(round_trip(one_column(I(old)))$x), c("AsIs", class(x)))
})

test_that("100,000 random microseconds come back equal, and are whole ones", {
  withr::local_seed(20261229)
  n <- 100000
  from <- as.numeric(as.POSIXct("1900-01-01", tz = "UTC"))
  to <- as.numeric(as.POSIXct("2200-01-01", tz = "UTC"))
  secs <- floor(runif(n, from, to)) + floor(runif(n, 0, 1e6)) / 1e6
  df <- data.frame(t = .POSIXct(secs, tz = "UTC"))
  rt <- ray_table(df)
  expect_identical(as.data.frame(rt), df)
  # As doubles, seconds that far from 1970 are up to 954 ns apart.
  part <- ray_eval("(as 'F64 (sum (% (as 'I64 (at d 't)) 1000)))", d = rt)
  expect_identical(part, 0)
})

test_that("the ends of each type's range pass", {
  most <- .Machine$integer.max
  expect_identical(engine_text(c(most, -most)), "[2147483647i -2147483647i]")
  df <- data.frame(
    integer = c(-most, most),
    # 292 years to either side of 2000, less a second.
    datetime = .POSIXct(946684800 + c(-1, 1) * 9223372036, tz = "UTC"),
    duration = as.difftime(c(-1, 1) * 9223372036, units = "secs"),
    # int32 days to either side of 2000.
    date = .Date(10957 + c(-1, 1) * most),
    double = c(-1, 1) * .Machine$double.xmax
  )
  expect_identical(round_trip(df), df)
  expect_identical(
    engine_text(df$datetime),
    "[1707.09.22D00:12:44.000000000 2292.04.10D23:47:16.000000000]"
  )
  expect_identical(1 / round_trip(data.frame(x = -0.0))$x, -Inf)
  skip_if_not_installed("hms")
  times <- one_column(hms::hms(c(-1, 1) * 2147483.647))
  expect_identical(round_trip(times), times)
})

test_that("every NaN is NA", {
  back <- round_trip(data.frame(x = c(NaN, -NaN, NA, 0 / 0, Inf - Inf)))$x
  expect_identical(back, rep(NA_real_, 5))
  expect_false(any(is.nan(back)))
})

test_that("times finer than the engine's are rounded as documented", {
  # Near 1970 a double is finer than a nanosecond.
  fine <- data.frame(t = .POSIXct(1 + c(1.4e-9, 1.6e-9), tz = "UTC"))
  expect_identical(as.numeric(round_trip(fine)$t), 1 + c(1e-9, 2e-9))
  # A sum of doubles that is 0.3 s but for its last digit.
  skip_if_not_installed("hms")
  sum <- hms::hms(0.1 + 0.2)
  expect_identical(as.numeric(round_trip(one_column(sum))$x), 0.3)
})

test_that("text of any encoding goes in, and UTF-8 comes back", {
  words <- c("caf\u00e9", "\u20ac 5", "\u65e5\u672c\u8a9e, \U0001F40E", "plain")
  back <- round_trip(data.frame(x = words))$x
  expect_identical(back, words)
  expect_identical(Encoding(back), c(rep("UTF-8", 3), "unknown"))

  latin1 <- iconv(c("caf\u00e9", "\u00fcber", "caf\u00e9"), "UTF-8", "latin1")
  expect_identical(Encoding(latin1), rep("latin1", 3))
  back <- round_trip(data.frame(x = latin1))$x
  expect_identical(Encoding(back), rep("UTF-8", 3))
  expect_identical(charToRaw(back[2]), charToRaw(enc2utf8("\u00fcber")))
  # The same word in two encodings is one symbol.
  both <- data.frame(x = c(latin1[1], "caf\u00e9"))
  same <- ray_eval("(== (at (at d 'x) 0) (at (at d 'x) 1))", d = both)
  expect_true(same)
})

test_that("many distinct strings come back in place", {
  # More than are looked up at a time, each twice.
  x <- sprintf("zt%06d", c(1:70000, 70000:1))
  df <- data.frame(sym = x, str = paste(x, "longer than twelve bytes"))
  expect_identical(round_trip(df, strings = "str"), df)
  # Translated text, which is kept in memory used again for later rows.
  accented <- iconv(paste0(x, "\u00e9"), "UTF-8", "latin1")
  back <- round_trip(data.frame(x = accented))$x
  expect_identical(back, paste0(x, "\u00e9"))
})

test_that("a column of a whole number of steps comes back, and a row either side", {
  # Rows are copied 65,536 at a time.
  for (n in 65536 * c(1, 1, 1, 2) + c(-1, 0, 1, 0)) {
    x <- seq_len(n)
    df <- data.frame(
      x = x + 0.5,
      sym = sprintf("s%d", x %% 100L),
      str = sprintf("longer than twelve %d", x)
    )
    expect_identical(round_trip(df, strings = "str"), df)
    df$x[n] <- NA
    df$sym[n] <- NA
    expect_identical(round_trip(df, strings = "str"), df)
  }
})

test_that("any column names pass", {
  names <- c(
    "Sepal.Length",
    "by",
    "where",
    "a b",
    "\u00e9t\u00e9",
    "1",
    "'",
    "NA"
  )
  df <- as.data.frame(as.list(seq_along(names)))
  names(df) <- names
  expect_identical(round_trip(df), df)
  latin1 <- iconv("\u00e9t\u00e9", "UTF-8", "latin1")
  back <- names(round_trip(setNames(data.frame(1), latin1)))
  expect_identical(back, "\u00e9t\u00e9")
  expect_identical(Encoding(back), "UTF-8")
})

test_that("columns named in `strings` are STR in the engine", {
  df <- data.frame(
    sym = c("a", NA, "b"),
    note = c("short", NA, "longer than twelve bytes"),
    level = factor(c("x", NA, "y"))
  )
  rt <- ray_table(df, strings = c("note", "level"))
  expect_identical(table_info(rt)$types, c("SYM", "STR", "STR"))
  expect_identical(as.data.frame(rt, stringsAsFactors = TRUE)$level, df$level)
  expect_identical(as.data.frame(rt)$note, df$note)
  # Free text does not stay in the engine's table of symbols.
  before <- ray_runtime_info()$symbols
  words <- sprintf("zt %d %s", 1:1000, basename(tempfile()))
  rt <- ray_table(data.frame(note = words), strings = "note")
  expect_lt(ray_runtime_info()$symbols - before, 10)
})

test_that("the session's locale and options change nothing", {
  types <- column_types()
  df <- lapply(types, function(x) if (is.factor(x)) as.character(x) else x)
  df <- lapply(df, function(x) x[1:3])
  df <- structure(df, class = "data.frame", row.names = .set_row_names(3L))
  text <- vapply(df, engine_text, "")
  withr::local_options(OutDec = ",", scipen = -5, digits = 3, digits.secs = 0)
  withr::local_locale(LC_COLLATE = "C", LC_CTYPE = "C", LC_TIME = "C")
  withr::local_timezone("Asia/Kolkata")
  expect_identical(round_trip(df), df)
  expect_identical(vapply(df, engine_text, ""), text)
  latin1 <- iconv("caf\u00e9", "UTF-8", "latin1")
  expect_identical(round_trip(data.frame(x = latin1))$x, "caf\u00e9")
})

test_that("a tibble, a grouped one and a data.table go in", {
  df <- data.frame(g = c("a", "b", "a"), x = c(1, 2, NA))
  grouped <- structure(
    df,
    class = c("grouped_df", "tbl_df", "tbl", "data.frame"),
    groups = data.frame(g = c("a", "b"))
  )
  expect_identical(round_trip(grouped), df)
  skip_if_not_installed("tibble")
  tbl <- tibble::as_tibble(df)
  rt <- ray_table(tbl)
  expect_identical(tibble::as_tibble(rt), tbl)
  # Registered when tibble was loaded; its default method would do as well.
  tibble <- asNamespace("tibble")
  method <- utils::getS3method("as_tibble", "zuray_table", TRUE, tibble)
  expect_identical(method, as_tibble.zuray_table)
  expect_identical(as.data.frame(rt), df)
  skip_if_not_installed("data.table")
  dt <- data.table::as.data.table(df)
  dt$day <- data.table::as.IDate("2024-02-29") + 0:2
  back <- round_trip(dt)
  expect_identical(back$day, dt$day)
  expect_identical(back[1:2], df)
})

test_that("vectors that R has not worked out yet go in", {
  # 1:n and its text are computed on demand (ALTREP).
  n <- 70000L
  df <- one_column(1:n)
  df$text <- as.character(1:n)
  df$double <- as.numeric(1:n)
  df$sorted <- sort(rev(as.numeric(1:n)))
  whole <- as.integer(vapply(seq_len(n), function(i) i + 0, 0))
  expect_identical(
    round_trip(df),
    data.frame(
      x = whole,
      text = sprintf("%d", whole),
      double = whole + 0,
      sorted = whole + 0
    )
  )
})

test_that("row names and empty frames come back", {
  named <- data.frame(x = 1:3, row.names = c("a", "b", "\u00e9"))
  expect_identical(round_trip(named), named)
  part <- data.frame(x = 1:5)[c(2, 4), , drop = FALSE]
  expect_identical(round_trip(part), part)
  other <- as.data.frame(ray_table(named), row.names = c("p", "q", "r"))
  expect_identical(row.names(other), c("p", "q", "r"))
  expect_identical(other$x, 1:3)

  expect_identical(round_trip(data.frame()), data.frame())
  empty <- data.frame(x = 1:3, y = letters[1:3])[0, ]
  expect_identical(round_trip(empty), empty)
})

test_that("text comes back as factors when asked", {
  df <- data.frame(
    level = factor(c("b", "a", NA), levels = c("b", "c", "a")),
    text = c("y", "x", NA)
  )
  back <- as.data.frame(ray_table(df), stringsAsFactors = TRUE)
  expect_identical(back$level, df$level)
  expect_identical(back$text, factor(df$text))
  # NA as a level, which the engine cannot tell from no level.
  level <- addNA(factor(c("a", NA)))
  expect_identical(round_trip(one_column(level), factors = TRUE)$x, level)
  expect_identical(round_trip(one_column(level))$x, c("a", NA))
})

test_that("a table prints as the engine shows it", {
  skip_if_not(l10n_info()[["UTF-8"]], "this session is not in UTF-8")
  expect_snapshot(
    ray_table(data.frame(
      sym = c("AAPL", NA),
      price = c(187.2, NA),
      day = as.Date(c("2024-02-29", NA))
    ))
  )
})

test_that("an attribute whose name begins like one of R's is not taken for it (#48)", {
  more <- list(
    classes = "factor",
    levels_note = c("q", "p"),
    names_of = "x",
    units_note = "weeks",
    tzone_note = "Asia/Tokyo",
    storage_note = 1
  )
  with_more <- function(x) {
    attributes(x) <- c(attributes(x), more)
    x
  }
  frame <- function(x) {
    n <- count_values(x)
    structure(
      list(x = x, i = seq_len(n)),
      class = "data.frame",
      row.names = .set_row_names(n)
    )
  }
  types <- column_types()
  for (name in names(types)) {
    x <- types[[name]]
    names(x) <- if (is.list(x)) names(x)
    df <- frame(x)
    other <- frame(with_more(x))
    answers <- function(df) {
      rt <- ray_table(df)
      take <- function(...) as.list(ray_collect(...))
      ordered <- !is.factor(x) || is.ordered(x)
      list(
        same = as.list(as.data.frame(rt)),
        with_factors = as.list(as.data.frame(rt, stringsAsFactors = TRUE)),
        sorted = take(ray_arrange(rt, x)),
        filtered = take(ray_filter(rt, !is.na(x) & x == x)),
        ends = take(ray_group(rt, NULL, x = first(x), y = last(x))),
        most = if (ordered) take(ray_group(rt, NULL, x = max(x, na.rm = TRUE))),
        joined = take(ray_arrange(
          ray_join(rt, ray_select(rt, i, y = x), "i", "left"),
          i
        ))
      )
    }
    # The same values, and the attributes besides.
    given <- if (is.factor(x)) "with_factors" else "same"
    kept <- attributes(answers(other)[[given]]$x)
    expect_identical(kept[names(more)], more, label = name)
    plain <- function(answers) {
      lapply(answers, lapply, function(column) {
        attributes(column)[names(more)] <- NULL
        column
      })
    }
    expect_identical(plain(answers(other)), plain(answers(df)), label = name)
  }

  # Text is compared and sorted as text.
  rt <- ray_table(one_column(with_more(c("z", "p", "q"))))
  expect_identical(
    as.vector(ray_collect(ray_arrange(rt, x))$x),
    c("p", "q", "z")
  )
  expect_identical(nrow(ray_collect(ray_filter(rt, x < "z"))), 2L)

  # And a day is added to a table of days as text too.
  dir <- local_store()
  for (day in 1:2) {
    df <- one_column(with_more(c("z", "p")))
    df$on <- as.Date("2024-01-01") + day
    ray_write_splayed(ray_table(df), dir, "on")
  }
  got <- as.data.frame(ray_open(dir))$x
  expect_identical(attributes(got), more)
  expect_identical(as.vector(got), c("z", "p", "z", "p"))
})
