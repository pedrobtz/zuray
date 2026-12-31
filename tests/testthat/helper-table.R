# Into the engine and back. A factor comes back as one.
round_trip <- function(df, ..., factors = FALSE) {
  as.data.frame(ray_table(df, ...), stringsAsFactors = factors)
}

# What the engine prints for a vector.
engine_text <- function(x) {
  format(eval_handle("x", list(x = I(x))))
}

# A data frame with one column `x` of any type, as data.frame() would not make.
one_column <- function(x) {
  structure(
    list(x = x),
    class = "data.frame",
    row.names = .set_row_names(length(x))
  )
}

# The first zutempo whose storage zuray knows. CI has it: see `Suggests`.
skip_without_zutempo <- function() skip_if_not_installed("zutempo", "0.1.0")

# Moments before and after 1970 and 2000.
instants <- function() {
  zutempo::instant(c(
    "1969-12-31T23:59:59.999999999Z",
    "1970-01-01T00:00:00Z",
    "1999-12-31T23:59:59.999999999Z",
    "2000-01-01T00:00:00Z",
    "1800-02-28T01:02:03.000000001Z",
    "2024-02-29T12:34:56.123456789Z",
    NA
  ))
}

# A duration in the form in which one comes back: hours the largest unit.
in_hours <- function(x) zutempo::temporal_round(x, largest_unit = "hour")

# A column of each type in design sections 6 and 6.1, in every way R keeps it. The
# missing value is last, where the type has one.
column_types <- function() {
  secs <- c(-1.5, 0, 951782400.25, 1709210096.123456, NA)
  span <- function(x, units) structure(x, class = "difftime", units = units)
  types <- list(
    logical = c(TRUE, FALSE, TRUE),
    integer = c(1L, 0L, -5L, .Machine$integer.max, NA),
    double = c(1.5, -0.1, 1e300, 5e-324, NA),
    character = c("a", "h\u00e9", "with space", "longer than twelve bytes", NA),
    factor = factor(c("b", "a", "b", NA), levels = c("b", "a", "unused")),
    ordered = factor(c("lo", "hi", NA), levels = c("lo", "hi"), ordered = TRUE),
    date = .Date(c(-1, 0, 10956, 19782, NA)),
    date_integer = .Date(c(-1L, 0L, 19782L, NA)),
    datetime = .POSIXct(secs, tz = "Europe/Lisbon"),
    datetime_local = .POSIXct(secs),
    datetime_integer = .POSIXct(c(-1L, 1709210096L, NA), tz = "UTC"),
    secs = span(c(-1.5, 0, 1e-9, 1e9, NA), "secs"),
    mins = span(c(-1.5, 0.25, NA), "mins"),
    hours = span(c(-1.5, 0.25, NA), "hours"),
    days = span(c(-1.5, 0.25, 30000, NA), "days"),
    weeks = span(c(-1.5, 0.25, NA), "weeks"),
    days_integer = span(c(-1L, 30L, NA), "days"),
    as_is = I(c("a", "b", NA)),
    named = c(a = 1, b = 2, c = NA)
  )
  if (requireNamespace("zuint", quietly = TRUE)) {
    text <- c("9223372036854775807", "-9223372036854775807", "0", NA)
    types$int64 <- zuint::int64(text)
  }
  if (requireNamespace("hms", quietly = TRUE)) {
    types$hms <- hms::hms(c(0, 0.001, 45296.789, 86399.999, 90000, -1.5, NA))
    types$hms_integer <- structure(
      c(0L, 86399L, NA),
      units = "secs",
      class = c("hms", "difftime")
    )
  }
  if (has_zutempo()) {
    at <- c("1969-12-31T23:59:59.999999999Z", "2024-02-29T12:34:56.123456789Z")
    types$instant <- zutempo::instant(c(at, "2000-01-01T00:00Z", NA))
    days <- c("1582-10-15", "1999-12-31", "2024-02-29", NA)
    types$plain_date <- zutempo::plain_date(days)
    times <- c("00:00", "12:34:56.789", "23:59:59.999", NA)
    types$plain_time <- zutempo::plain_time(times)
    spans <- c("PT1H30M", "-PT26H0.000000001S", "PT0S", NA)
    types$duration <- zutempo::duration(spans)
  }
  types
}

# The values of `x` at `i`, without names of elements. A duration is a list of fields.
values_at <- function(x, i) {
  if (inherits(x, "zutempo_duration")) {
    return(structure(lapply(unclass(x), `[`, i), class = class(x)))
  }
  names(x) <- NULL
  x[i]
}

# A data frame of `n` rows with a column of every type.
all_types <- function(n) {
  columns <- lapply(column_types(), function(x) {
    values_at(x, rep_len(seq_len(count_values(x)), n))
  })
  structure(columns, class = "data.frame", row.names = .set_row_names(n))
}

# The error for a column `x` that ray_table() refuses. Nothing may stay in the
# engine, not even the symbols of the good column before it.
refused <- function(x, ..., lossy = "error") {
  word <- basename(tempfile("zt_refuse_"))
  df <- structure(
    list(good = rep(word, length(x)), x = x),
    class = "data.frame",
    row.names = .set_row_names(length(x))
  )
  ray_eval("1.5")
  before <- ray_runtime_info()
  e <- expect_error(
    ray_table(df, ..., lossy = lossy),
    class = "zuray_value_error"
  )
  after <- ray_runtime_info()
  expect_identical(after$symbols, before$symbols)
  # It is less when R happens to collect a handle of an earlier test.
  expect_lte(after$used_bytes, before$used_bytes)
  expect_identical(e$column, "x")
  expect_match(conditionMessage(e), "column `x`", fixed = TRUE)
  e
}

# `good` everywhere but for `bad` at one row: the first, a middle and the last.
expect_refused_rows <- function(good, bad, ...) {
  for (row in c(1, 600, 1000)) {
    x <- rep(good, 1000)
    x[row] <- bad
    # A later one is not the one reported.
    x[1000] <- bad
    expect_identical(refused(x, ...)$row, row)
  }
}

# Keys and times with many ties, and NA in both.
some_quotes <- function(n, times, ids = c("AAA", "BBB", "h\u00e9", NA)) {
  some <- function(x) x[sample(length(x), n, replace = TRUE)]
  data.frame(sym = some(ids), venue = some(c(1:2, NA)), at = some(times))
}

# What an as-of join gives NA for, of each type.
quote_values <- function(n) {
  some <- function(x) x[sample(length(x), n, replace = TRUE)]
  data.frame(
    bid = some(c(0.5, 1, NA)),
    firm = some(c(TRUE, FALSE)),
    word = some(c("x", "longer than twelve bytes", NA)),
    day = some(as.Date("2026-01-05") + 0:3)
  )
}

secs <- function(...) as.difftime(c(...), units = "secs")

# Times and spans that R holds as integers, in pairs of rows, and which of the
# aggregates R defines for each. The mean of a pair has a part of a unit, or its sum is
# too large for an integer.
integer_times <- function() {
  span <- function(x, units) structure(x, class = "difftime", units = units)
  any <- c("min", "max", "first", "last")
  most <- .Machine$integer.max
  list(
    at = list(
      x = .POSIXct(c(1L, 2L, 1709210096L, most, -8L, NA), tz = "UTC"),
      funs = c(any, "mean", "median")
    ),
    day = list(x = .Date(c(1L, 2L, 19782L, -9L, -8L, NA)), funs = any),
    secs = list(
      x = span(c(1L, 2L, 2000000000L, 2000000000L, -8L, NA), "secs"),
      funs = c(any, "mean", "median", "sum")
    ),
    mins = list(
      x = span(c(1L, 2L, 30L, 7L, -90L, NA), "mins"),
      funs = c(any, "mean", "median", "sum")
    ),
    weeks = list(
      x = span(c(1L, 2L, -7L, 4L, 5L, NA), "weeks"),
      funs = c(any, "mean", "median", "sum")
    ),
    tod = list(
      x = structure(
        c(1L, 2L, 86399L, 0L, 7L, NA),
        units = "secs",
        class = c("hms", "difftime")
      ),
      funs = any
    )
  )
}

# The same times as doubles.
as_doubles <- function(x) {
  storage.mode(x) <- "double"
  x
}

# What base R gives for an aggregate of these values, computed in doubles.
time_aggregate <- function(fun, x, na_rm) {
  y <- as.double(unclass(x))
  if (na_rm) {
    y <- y[!is.na(y)]
  }
  y <- if (length(y) == 0) {
    if (fun == "sum") 0 else NA_real_
  } else {
    switch(fun, first = y[1], last = y[length(y)], get(fun)(y))
  }
  attributes(y) <- attributes(x)
  y
}
