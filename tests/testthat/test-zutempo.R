# zutempo's classes are read and made by their storage, so these tests compare
# with values that zutempo's own functions make and read. "fields" is what
# unclass() shows.

test_that("zutempo stores its times as zuray reads them", {
  skip_without_zutempo()
  # If this fails, zutempo has changed its design, section 4.1, and zuray must
  # follow: src/zuray_convert.h, and R/convert.R.
  expect_identical(
    unclass(instants()[c(1, 2, 7)]),
    complex(real = c(-1, 0, NA), imaginary = c(999999999, 0, NA))
  )
  days <- zutempo::plain_date(c("1970-01-02", "-271821-04-19", NA))
  expect_identical(unclass(days), c(1L, -100000001L, NA))
  times <- zutempo::plain_time(c(
    "00:00:00.000000001",
    "23:59:59.999999999",
    NA
  ))
  expect_identical(unclass(times), c(1, 86399999999999, NA))
  spans <- zutempo::duration(c("P1Y2M3W4DT5H6M7.008009010S", "-PT1M", NA))
  fields <- list(
    years = c(1, 0, NA),
    months = c(2, 0, NA),
    weeks = c(3, 0, NA),
    days = c(4, 0, NA),
    hours = c(5, 0, NA),
    minutes = c(6, -1, NA),
    seconds = c(7, 0, NA),
    milliseconds = c(8, 0, NA),
    microseconds = c(9, 0, NA),
    nanoseconds = c(10, 0, NA)
  )
  expect_identical(unclass(spans), fields)
  expect_identical(
    lapply(list(instants(), days, times, spans), class),
    list(
      "zutempo_instant",
      "zutempo_plain_date",
      "zutempo_plain_time",
      "zutempo_duration"
    )
  )
})

test_that("zutempo's times come back identical, whatever rows are missing", {
  skip_without_zutempo()
  types <- list(
    TIMESTAMP = instants(),
    DATE = zutempo::plain_date(c(
      "1582-10-15",
      "1969-12-31",
      "1999-12-31",
      "2024-02-29",
      NA
    )),
    TIME = zutempo::plain_time(c("00:00", "12:34:56.789", "23:59:59.999", NA)),
    TIMESPAN = zutempo::duration(c(
      "PT1H30M",
      "-PT26H0.000000001S",
      "PT0S",
      "PT59M59.999999999S",
      NA
    ))
  )
  for (type in names(types)) {
    x <- types[[type]]
    n <- length(x)
    for (rows in list(seq_len(n), integer(), 1L, n, n:1, rep_len(1:n, 70000))) {
      df <- one_column(x[rows])
      rt <- ray_table(df)
      expect_identical(table_info(rt)$types, type)
      expect_identical(as.data.frame(rt), df, label = type)
      expect_identical(ray_eval("t", t = df, times = "zutempo"), df)
    }
    expect_identical(round_trip(one_column(I(x))), one_column(I(x)))
    expect_identical(ray_eval("x", x = x, times = "zutempo"), x)
    expect_identical(ray_eval("x", x = x[1], times = "zutempo"), x[1])
    expect_identical(ray_eval("x", x = x[n], times = "zutempo"), x[n])
  }
  named <- instants()
  names(named) <- letters[1:7]
  expect_identical(round_trip(one_column(named)), one_column(named))
})

test_that("a duration keeps its length, and comes back in hours", {
  skip_without_zutempo()
  form <- c(
    PT90M = "PT1H30M",
    P1DT2H = "PT26H",
    "-P400DT1S" = "-PT9600H1S",
    PT3600.5S = "PT1H0.5S",
    "-PT0.001S" = "-PT0.001S",
    PT0S = "PT0S"
  )
  x <- zutempo::duration(names(form))
  back <- round_trip(one_column(x))$x
  expect_identical(as.character(back), unname(form))
  expect_identical(zutempo::duration_compare(back, x), rep(0L, length(x)))
  expect_identical(zutempo::hours(back)[1:2], c(1, 26))
  expect_identical(zutempo::minutes(back)[1:2], c(30, 0))

  withr::local_seed(20261229)
  n <- 10000
  whole <- function(most) floor(runif(n, 0, most)) * sample(0:1, n, TRUE)
  sign <- sample(c(-1, 1), n, TRUE)
  # Fields past the next unit, and nanoseconds past 2^53.
  x <- zutempo::duration(
    days = sign * whole(1e4),
    hours = sign * whole(1e5),
    minutes = sign * whole(1e6),
    seconds = sign * whole(1e8),
    milliseconds = sign * whole(1e11),
    microseconds = sign * whole(1e14),
    nanoseconds = sign * whole(1e18)
  )
  back <- round_trip(one_column(x))$x
  expect_identical(back, in_hours(x))
  expect_identical(zutempo::duration_compare(back, x), integer(n))
})

test_that("the engine holds the time zutempo means", {
  skip_without_zutempo()
  expect_identical(
    vapply(1:7, function(i) engine_text(instants()[i]), ""),
    c(
      "[1969.12.31D23:59:59.999999999]",
      "[1970.01.01D00:00:00.000000000]",
      "[1999.12.31D23:59:59.999999999]",
      "[2000.01.01D00:00:00.000000000]",
      "[1800.02.28D01:02:03.000000001]",
      "[2024.02.29D12:34:56.123456789]",
      "[0Np]"
    )
  )
  days <- zutempo::plain_date(c("1582-10-15", "1999-12-31", "2024-02-29", NA))
  expect_identical(
    engine_text(days),
    "[1582.10.15 1999.12.31 2024.02.29 0Nd]"
  )
  times <- zutempo::plain_time(c("00:00", "12:34:56.789", "23:59:59.999", NA))
  expect_identical(
    engine_text(times),
    "[00:00:00.000 12:34:56.789 23:59:59.999 0Nt]"
  )
  spans <- zutempo::duration(c("P1DT2H3M4.005006007S", "-PT90M", NA))
  expect_identical(
    engine_text(spans),
    "[1D02:03:04.005006007 -0D01:30:00.000000000 0Nn]"
  )
  # And zutempo reads what the engine makes.
  exact <- function(src) as.character(ray_eval(src, times = "zutempo"))
  expect_identical(
    exact("[1969.12.31D23:59:59.999999999 0Np]"),
    c("1969-12-31T23:59:59.999999999Z", NA)
  )
  expect_identical(exact("[2024.02.29 0Nd]"), c("2024-02-29", NA))
  expect_identical(exact("[12:34:56.789 0Nt]"), c("12:34:56.789", NA))
  expect_identical(
    exact("(as 'TIMESPAN [-93784005006007 0Nl])"),
    c("-PT26H3M4.005006007S", NA)
  )
})

test_that("100,000 random nanoseconds come back equal, and are zutempo's", {
  skip_without_zutempo()
  withr::local_seed(20261229)
  n <- 100000
  # The engine's range, less a second at either end.
  secs <- floor(runif(n, -8276687235, 10170056835))
  ns <- zutempo::duration(nanoseconds = floor(runif(n, 0, 1e9)))
  x <- zutempo::instant_from_epoch_milliseconds(secs * 1000)
  x <- zutempo::temporal_add(x, ns)
  df <- one_column(x)
  back <- round_trip(df)
  expect_identical(back, df)
  text <- zutempo::epoch_nanoseconds(x)
  expect_identical(zutempo::epoch_nanoseconds(back$x), text)
  # The engine's own integers, which count from 2000.
  skip_if_not_installed("zuint")
  held <- ray_eval("(as 'I64 x)", x = x)
  since_2000 <- zuint::int128(text) - zuint::int128("946684800000000000")
  expect_identical(as.character(held), as.character(since_2000))
})

test_that("the ends of the engine's range pass, and one nanosecond more does not", {
  skip_without_zutempo()
  ends <- zutempo::instant(c(
    "1707-09-22T00:12:43.145224193Z",
    "2292-04-10T23:47:16.854775807Z"
  ))
  expect_identical(round_trip(one_column(ends))$x, ends)
  expect_identical(
    ray_eval("(as 'I64 x)", x = ends),
    int64(c("-9223372036854775807", "9223372036854775807"))
  )
  now <- zutempo::instant("2024-02-29T12:34:56Z")
  expect_refused_rows(now, zutempo::instant("1707-09-22T00:12:43.145224192Z"))
  expect_refused_rows(now, zutempo::instant("2292-04-10T23:47:16.854775808Z"))
  expect_refused_rows(now, zutempo::instant("-271821-04-20T00:00Z"))

  most <- "PT2562047H47M16.854775807S"
  ends <- zutempo::duration(c(most, paste0("-", most)))
  expect_identical(round_trip(one_column(ends))$x, ends)
  hour <- zutempo::duration("PT1H")
  over <- "PT2562047H47M16.854775808S"
  expect_refused_rows(hour, zutempo::duration(over))
  expect_refused_rows(hour, zutempo::duration(paste0("-", over)))
  expect_refused_rows(hour, zutempo::duration(nanoseconds = 2^63))

  # The engine has more dates than zutempo.
  ends <- zutempo::plain_date(c("-271821-04-19", "+275760-09-13"))
  expect_identical(round_trip(one_column(ends))$x, ends)
  exact <- function(days) {
    ray_eval("(as 'DATE x)", x = days, times = "zutempo")
  }
  expect_identical(exact(c(-100010958L, 99989043L)), ends)
  for (day in c(-100010959L, 99989044L)) {
    e <- expect_error(exact(c(0L, NA, day)), class = "zuray_value_error")
    expect_identical(e$row, 3)
  }
})

test_that("a time of zutempo's that the engine cannot hold is refused", {
  skip_without_zutempo()
  hour <- zutempo::duration("PT1H")
  for (bad in c("P1Y", "-P1M", "P1W", "P1Y2M3W4DT5H")) {
    expect_refused_rows(hour, zutempo::duration(bad))
  }
  noon <- zutempo::plain_time("12:00")
  expect_refused_rows(noon, zutempo::plain_time("12:00:00.0005"))
  expect_refused_rows(noon, zutempo::plain_time("23:59:59.999999999"))
  for (lossy in c("error", "null")) {
    refused(zutempo::duration("P1M"), lossy = lossy)
  }
  e <- expect_error(
    ray_eval("x", x = zutempo::duration(c("PT1H", "P1M"))),
    class = "zuray_value_error"
  )
  expect_identical(e[c("column", "row")], list(column = "x", row = 2))
})

test_that("a result that zutempo cannot hold is refused in any row", {
  skip_without_zutempo()
  row_of <- function(type, values) {
    text <- sprintf("(as '%s [%s])", type, paste(values, collapse = " "))
    e <- expect_error(
      ray_eval(text, times = "zutempo"),
      class = "zuray_value_error"
    )
    e$row
  }
  for (bad in list(
    c("DATE", "2147483647"),
    c("TIME", "-1"),
    c("TIME", "86400000")
  )) {
    expect_identical(row_of(bad[1], c(bad[2], 1, 1)), 1)
    expect_identical(row_of(bad[1], c(1, bad[2], bad[2])), 2)
    expect_identical(row_of(bad[1], c(1, 1, bad[2])), 3)
  }
  last <- ray_eval("(as 'TIME [86399999 0])", times = "zutempo")
  expect_identical(as.character(last), c("23:59:59.999", "00:00:00"))
})

test_that("zutempo's types without an engine type are refused", {
  skip_without_zutempo()
  types <- list(
    zoned = zutempo::zoned_date_time("2026-03-07T12:00[America/New_York]"),
    date_time = zutempo::plain_date_time("2026-03-07T12:00"),
    year_month = zutempo::plain_year_month("2026-03"),
    month_day = zutempo::plain_month_day("03-07")
  )
  for (type in names(types)) {
    x <- types[[type]]
    for (column in list(x, I(x), x[0], x[NA_integer_])) {
      e <- refused(column)
      expect_match(conditionMessage(e), type)
      expect_null(e$row)
    }
    expect_error(ray_eval("x", x = x), class = "zuray_value_error")
  }
})

test_that("a value that no zutempo makes is refused, never read as bits", {
  # These need no zutempo. The good value is in rows 1 and 3.
  broken <- function(x, class, row = 2) {
    x <- structure(x, class = class)
    df <- structure(list(good = c("a", "b", "c"), x = x), class = "data.frame")
    attr(df, "row.names") <- 1:3
    e <- expect_error(ray_table(df), class = "zuray_value_error")
    expect_match(conditionMessage(e), paste("column `x` is not a valid", class))
    expect_identical(e$row, row)
  }
  instant <- function(s, ns) {
    x <- complex(real = c(0, s, 0), imaginary = c(5, ns, 5))
    broken(x, "zutempo_instant")
  }
  instant(0.5, 0)
  instant(Inf, 0)
  instant(0, 0.5)
  instant(0, -1)
  instant(0, 1e9)
  instant(0, Inf)
  for (ns in c(0.5, -1, 864e11, Inf)) {
    broken(c(0, ns, 0), "zutempo_plain_time")
  }
  for (day in c(-100000002L, 100000001L)) {
    broken(c(0L, day, 0L), "zutempo_plain_date")
  }
  fields <- c("years", "months", "weeks", "days", "hours", "minutes", "seconds")
  fields <- c(fields, "milliseconds", "microseconds", "nanoseconds")
  zeros <- setNames(rep(list(c(0, 0, 0)), 10), fields)
  span <- function(..., row = 2) {
    broken(utils::modifyList(zeros, list(...)), "zutempo_duration", row)
  }
  span(hours = c(1, 0.5, 1))
  span(hours = c(1, Inf, 1))
  span(hours = c(1, 1, 1), nanoseconds = c(1, -1, 1))
  span(hours = c(1, NA, 1))
  # The whole column.
  span(hours = c(1, 1), row = NULL)
  span(nanoseconds = c(1, 1, 1, 1), row = NULL)
  span(hours = 1:3, row = NULL)
  span(hours = NULL, row = NULL)
  broken(unname(zeros), "zutempo_duration", NULL)
  broken(c(zeros, list(extra = c(0, 0, 0))), "zutempo_duration", NULL)
  broken(list(), "zutempo_duration", NULL)
  broken(c(0, 0, 0), "zutempo_duration", NULL)
  broken(c(0, 0, 0), "zutempo_instant", NULL)
  broken(c(0, 0, 0), "zutempo_plain_date", NULL)
  broken(1:3, "zutempo_plain_time", NULL)
})

test_that("`times` reads any result as zutempo's, and changes nothing else", {
  skip_without_zutempo()
  start <- as.POSIXct("2024-02-29 12:34:56", tz = "Europe/Lisbon") + 0.123456
  df <- data.frame(
    n = 1:3,
    at = start + c(0, 86400.5, NA),
    day = as.Date("2024-02-29") + c(0, NA, 1),
    span = as.difftime(c(-90, 0.5, NA), units = "mins"),
    text = c("a", NA, "b")
  )
  rt <- ray_table(df)
  exact <- as.data.frame(rt, times = "zutempo")
  expect_identical(
    lapply(exact, class),
    list(
      n = "integer",
      at = "zutempo_instant",
      day = "zutempo_plain_date",
      span = "zutempo_duration",
      text = "character"
    )
  )
  # To the microsecond that the double means, in UTC.
  expect_identical(
    as.character(exact$at),
    c("2024-02-29T12:34:56.123456Z", "2024-03-01T12:34:56.623456Z", NA)
  )
  expect_identical(as.character(exact$day), c("2024-02-29", NA, "2024-03-01"))
  expect_identical(as.character(exact$span), c("-PT1H30M", "PT30S", NA))
  expect_identical(exact[c("n", "text")], df[c("n", "text")])

  # What a double can hold of them is what comes without `times`.
  query <- "(select {n: n next: (+ at 1000000001) day: day gap: (- at at) from: t})"
  exact <- ray_eval(query, t = rt, times = "zutempo")
  base <- ray_eval(query, t = rt)
  expect_identical(base, ray_eval(query, t = rt, times = NULL))
  expect_s3_class(base$`next`, "POSIXct")
  expect_s3_class(base$day, "Date")
  expect_s3_class(base$gap, "difftime")
  expect_identical(base$n, exact$n)
  expect_equal(
    as.numeric(base$`next`),
    as.numeric(as.POSIXct(exact$`next`)),
    tolerance = 1e-15
  )
  expect_identical(base$day, as.Date(exact$day))
  expect_identical(
    as.numeric(base$gap),
    zutempo::temporal_total(exact$gap, "second")
  )

  # A single value, a vector, and what is not a time.
  one <- ray_eval("2024.02.29D12:34:56.123456789", times = "zutempo")
  expect_identical(one, zutempo::instant("2024-02-29T12:34:56.123456789Z"))
  expect_identical(ray_eval("[1.5 0Nf]", times = "zutempo"), c(1.5, NA))
  expect_null(ray_eval("null", times = "zutempo"))
  expect_s3_class(ray_eval("{a: 1}", times = "zutempo"), "zuray_handle")

  # A column that went in as zutempo's needs no `times`, and one next to it is
  # as it was.
  df$exact <- instants()[5:7]
  expect_identical(as.data.frame(ray_table(df)), df)

  names <- one_column(c(a = as.Date("2024-02-29"), b = NA))
  back <- as.data.frame(ray_table(names), times = "zutempo")$x
  expect_identical(names(back), c("a", "b"))
})

test_that("`times` reads an hms as a plain_time, if there is one", {
  skip_without_zutempo()
  skip_if_not_installed("hms")
  read <- function(secs) {
    as.data.frame(ray_table(one_column(hms::hms(secs))), times = "zutempo")$x
  }
  ends <- zutempo::plain_time(c("00:00", "23:59:59.999", NA))
  expect_identical(read(c(0, 86399.999, NA)), ends)
  # The engine has times before midnight and after a day.
  for (secs in c(-0.001, 86400, 90000)) {
    e <- expect_error(read(c(0, NA, secs, -1)), class = "zuray_value_error")
    expect_identical(e[c("column", "row")], list(column = "x", row = 3))
    expect_match(conditionMessage(e), "plain_time")
  }
  late <- "(table [k t] (list [1 2] (+ [10:00:00.000 23:00:00.000] 7200000)))"
  e <- expect_error(
    ray_eval(late, times = "zutempo"),
    class = "zuray_value_error"
  )
  expect_identical(e[c("column", "row")], list(column = "t", row = 2))
  expect_identical(as.numeric(ray_eval(late)$t), c(43200, 90000))
})

test_that("a tibble holds zutempo's times", {
  skip_without_zutempo()
  skip_if_not_installed("tibble")
  span <- zutempo::duration(c("PT1H30M", NA))
  tbl <- tibble::tibble(at = instants()[6:7], span = span)
  rt <- ray_table(tbl)
  expect_identical(tibble::as_tibble(rt), tbl)
  days <- ray_table(data.frame(day = as.Date(c("2024-02-29", NA))))
  expect_identical(
    tibble::as_tibble(days, times = "zutempo"),
    tibble::tibble(day = zutempo::plain_date(c("2024-02-29", NA)))
  )
  expect_error(
    tibble::as_tibble(days, times = "hms"),
    class = "zuray_argument_error"
  )
})

test_that("`times` takes NULL and \"zutempo\" only", {
  rt <- ray_table(data.frame(x = 1))
  # It is refused before the text runs.
  withr::defer(eval_handle("(set zt_ran null)"))
  eval_handle("(set zt_ran 0.5)")
  others <- list(
    "base",
    "",
    NA,
    NA_character_,
    1,
    TRUE,
    list("zutempo"),
    "Zutempo"
  )
  for (times in c(others, list(c("zutempo", "zutempo"), character()))) {
    expect_error(
      as.data.frame(rt, times = times),
      class = "zuray_argument_error"
    )
    expect_error(
      ray_eval("(set zt_ran 1.5)", times = times),
      class = "zuray_argument_error"
    )
  }
  expect_identical(ray_eval("zt_ran"), 0.5)
  # Written in part, it is a name in the text.
  expect_identical(ray_eval("(sum tim)", tim = c(1, 2)), 3)
})

test_that("without zutempo its times pass, with a warning, and `times` does not", {
  skip_if_not_installed("callr")
  # Made here without zutempo, to show that zuray needs it for nothing else.
  fields <- c("years", "months", "weeks", "days", "hours", "minutes", "seconds")
  fields <- c(fields, "milliseconds", "microseconds", "nanoseconds")
  span <- setNames(rep(list(c(0, NA)), 10), fields)
  span$hours[1] <- 1
  df <- structure(
    list(
      at = structure(
        complex(real = c(-1, NA), imaginary = c(999999999, NA)),
        class = "zutempo_instant"
      ),
      day = structure(c(19782L, NA), class = "zutempo_plain_date"),
      time = structure(c(45296789e6, NA), class = "zutempo_plain_time"),
      span = structure(span, class = "zutempo_duration")
    ),
    class = "data.frame",
    row.names = 1:2
  )
  result <- in_process(
    function(df) {
      ray_eval("(set zt_ran 0.5)")
      # No package can be loaded from here on, wherever the library is.
      assign(".lib.loc", tempfile(), environment(.libPaths))
      seen <- function(expr) {
        warned <- NULL
        value <- withCallingHandlers(
          tryCatch(expr, error = identity),
          warning = function(w) {
            warned <<- c(warned, class(w)[1], conditionMessage(w))
            invokeRestart("muffleWarning")
          }
        )
        list(value = value, warned = warned)
      }
      list(
        there = requireNamespace("zutempo", quietly = TRUE),
        table = seen(as.data.frame(ray_table(df))),
        text = format(ray_table(df[c("at", "span")])),
        single = seen(ray_eval("(type x)", x = df$span)),
        plain = seen(as.data.frame(ray_table(data.frame(x = 1)))),
        date = seen(ray_eval("2024.02.29")),
        eval = seen(ray_eval("(set zt_ran 1.5)", times = "zutempo")),
        frame = seen(as.data.frame(ray_table(df), times = "zutempo")),
        ran = ray_eval("zt_ran")
      )
    },
    list(df)
  )
  expect_false(result$there)
  expect_identical(result$table$value, df)
  expect_identical(result$table$warned[1], "zuray_zutempo_warning")
  expect_match(result$table$warned[2], "zutempo package")
  expect_length(result$table$warned, 2)
  expect_match(result$text, "1969.12.31D23:59:59.999999999", fixed = TRUE)
  expect_match(result$text, "0D01:00:00.000000000", fixed = TRUE)
  expect_identical(result$single$value, "TIMESPAN")
  expect_identical(result$plain, list(value = data.frame(x = 1), warned = NULL))
  expect_identical(result$date$value, as.Date("2024-02-29"))
  expect_null(result$date$warned)
  for (e in list(result$eval$value, result$frame$value)) {
    expect_s3_class(e, "zuray_argument_error")
    expect_match(conditionMessage(e), "zutempo package")
  }
  # The text did not run.
  expect_identical(result$ran, 0.5)
})

test_that("without zutempo a duration is refused in a tibble, by name (#23)", {
  skip_if_not_installed("callr")
  skip_if_not_installed("tibble")
  fields <- c("years", "months", "weeks", "days", "hours", "minutes", "seconds")
  fields <- c(fields, "milliseconds", "microseconds", "nanoseconds")
  # Ten rows, as many as a duration has fields: the lengths then agree.
  span <- setNames(rep(list(c(NA, numeric(9))), 10), fields)
  span$hours <- c(NA, as.numeric(1:9))
  none <- structure(lapply(span, `[`, 0), class = "zutempo_duration")
  span <- structure(span, class = "zutempo_duration")
  others <- list(
    at = structure(
      complex(real = c(NA, 1:9), imaginary = c(NA, 1:9)),
      class = "zutempo_instant"
    ),
    day = structure(c(NA, 1:9), class = "zutempo_plain_date"),
    time = structure(c(NA, 1:9) * 1e6, class = "zutempo_plain_time")
  )
  frame <- function(..., rows = 1:10) {
    structure(list(...), class = "data.frame", row.names = rows)
  }
  spans <- list(
    frame(at = others$at, span = span),
    frame(span = I(span)),
    frame(span = none, rows = integer())
  )
  result <- in_process(
    function(others, spans) {
      loadNamespace("tibble")
      # No package can be loaded from here on, wherever the library is.
      assign(".lib.loc", tempfile(), environment(.libPaths))
      seen <- function(expr) {
        warned <- NULL
        value <- withCallingHandlers(
          tryCatch(expr, error = identity),
          warning = function(w) {
            warned <<- c(warned, class(w)[1])
            invokeRestart("muffleWarning")
          }
        )
        list(value = value, warned = warned)
      }
      tibble <- function(df, ...) seen(tibble::as_tibble(ray_table(df), ...))
      list(
        there = requireNamespace("zutempo", quietly = TRUE),
        others = tibble(others),
        rows = seen(tibble::as_tibble(ray_table(others))[2:3, ]),
        spans = lapply(spans, tibble),
        exact = tibble(spans[[1]], times = "zutempo"),
        eval = seen(tibble::as_tibble(ray_eval("x", x = spans[[1]]["span"]))),
        frame = seen(as.data.frame(ray_table(spans[[1]])))
      )
    },
    list(do.call(frame, others), spans)
  )
  expect_false(result$there)
  for (e in result$spans) {
    expect_s3_class(e$value, c("zuray_value_error", "zuray_error"))
    expect_identical(e$value$column, "span")
    expect_null(e$value$row)
    expect_match(conditionMessage(e$value), "`span`.*zutempo package")
    # The error says it all.
    expect_null(e$warned)
  }
  # zutempo's other types are plain vectors, and tibble takes those.
  tbl <- tibble::new_tibble(others, nrow = 10L)
  expect_identical(result$others$value, tbl)
  expect_identical(result$others$warned, "zuray_zutempo_warning")
  rows <- lapply(others, function(x) {
    structure(unclass(x)[2:3], class = class(x))
  })
  expect_identical(result$rows$value, tibble::new_tibble(rows, nrow = 2L))
  # ray_eval() gives base R's types unless `times` asks for others.
  hours <- as.difftime(c(NA, 1:9) * 3600, units = "secs")
  expect_identical(result$eval$value, tibble::tibble(span = hours))
  expect_null(result$eval$warned)
  # `times` without zutempo is an error of its own, and a data frame is given.
  expect_s3_class(result$exact$value, "zuray_argument_error")
  expect_identical(result$frame$value, spans[[1]])
  expect_identical(result$frame$warned, "zuray_zutempo_warning")
})

test_that("a zutempo from before 0.1.0 counts as none", {
  skip_on_cran() # it installs a package, in a library of its own
  skip_if_not_installed("callr")
  dir <- withr::local_tempdir()
  source <- file.path(dir, "zutempo")
  dir.create(source)
  file.create(file.path(source, "NAMESPACE"))
  counts <- function(version) {
    fields <- c(
      "Package: zutempo",
      paste("Version:", version),
      "Title: An Empty Package",
      "Description: It has a version and nothing else.",
      "Author: Nobody",
      "Maintainer: Nobody <nobody@example.org>",
      "License: MIT"
    )
    writeLines(fields, file.path(source, "DESCRIPTION"))
    lib <- file.path(dir, version)
    dir.create(lib)
    install.packages(source, lib, repos = NULL, type = "source", quiet = TRUE)
    in_process(
      function(lib) {
        .libPaths(c(lib, .libPaths()))
        c(
          before = zuray:::has_zutempo(),
          loaded = {
            loadNamespace("zutempo")
            zuray:::has_zutempo()
          },
          ours = dirname(getNamespaceInfo("zutempo", "path")) == .libPaths()[1]
        )
      },
      list(lib)
    )
  }
  expect_identical(
    counts("0.0.9.9000"),
    c(before = FALSE, loaded = FALSE, ours = TRUE)
  )
  expect_identical(
    counts("0.1.0"),
    c(before = TRUE, loaded = TRUE, ours = TRUE)
  )
})

test_that("a refusal of zutempo's times says what to do", {
  skip_without_zutempo()
  expect_snapshot(error = TRUE, {
    ray_table(data.frame(x = zutempo::duration(c("PT1H", "P1M"))))
    ray_table(data.frame(x = zutempo::duration(hours = 3e6)))
    ray_table(data.frame(x = zutempo::plain_time("12:00:00.0005")))
    ray_table(data.frame(x = zutempo::instant("2300-01-01T00:00Z")))
    ray_table(data.frame(
      x = zutempo::zoned_date_time("2026-03-07T12:00[America/New_York]")
    ))
    ray_table(data.frame(x = zutempo::plain_date_time("2026-03-07T12:00")))
    ray_table(data.frame(x = zutempo::plain_year_month("2026-03")))
    ray_table(data.frame(
      x = structure(1i, class = "zutempo_plain_date")
    ))
    ray_eval("(as 'TIME [0 -1])", times = "zutempo")
    ray_eval("(as 'DATE 2147483647)", times = "zutempo")
    ray_eval("(sum times)", times = c(1, 2))
    as.data.frame(ray_table(data.frame(x = 1)), times = "base")
  })
})
