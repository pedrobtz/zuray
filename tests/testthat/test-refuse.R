test_that("a value the engine cannot hold is refused, wherever it is", {
  day <- .Date(19782)
  now <- .POSIXct(1709210096, tz = "UTC")
  hour <- as.difftime(1, units = "hours")
  expect_refused_rows(TRUE, NA)
  expect_refused_rows("a", "")
  expect_refused_rows(NA_character_, "")
  expect_refused_rows(factor("a", levels = c("a", "")), "")
  expect_refused_rows(1, Inf)
  expect_refused_rows(1, -Inf)
  expect_refused_rows(day, day + 0.5)
  expect_refused_rows(day, .Date(Inf))
  expect_refused_rows(now, .POSIXct(Inf))
  expect_refused_rows(hour, as.difftime(-Inf, units = "hours"))
  # One past the ends that test-types.R shows to pass.
  expect_refused_rows(day, .Date(10957 + 2^31))
  expect_refused_rows(day, .Date(10957 - 2^31))
  expect_refused_rows(now, .POSIXct(946684800 + 9223372037))
  expect_refused_rows(now, .POSIXct(946684800 - 9223372037))
  expect_refused_rows(hour, as.difftime(9223372037 / 3600, units = "hours"))
  expect_refused_rows(hour, as.difftime(-9223372037 / 3600, units = "hours"))
  skip_if_not_installed("hms")
  noon <- hms::hms(43200)
  expect_refused_rows(noon, hms::hms(43200.0005))
  expect_refused_rows(noon, hms::hms(1e-6))
  expect_refused_rows(noon, hms::hms(2147483.648))
  expect_refused_rows(noon, hms::hms(-2147483.648))
  expect_refused_rows(noon, hms::hms(Inf))
})

test_that("a long column is checked to its last row, and no further", {
  # A million rows at a time, so that Ctrl-C is heard.
  x <- .Date(numeric(1e6 + 1))
  expect_identical(as.data.frame(ray_table(data.frame(x)))$x, x)
  for (row in c(1e6, 1e6 + 1)) {
    bad <- x
    bad[c(row, 1e6 + 1)] <- Inf
    e <- expect_error(
      ray_table(data.frame(x = bad)),
      class = "zuray_value_error"
    )
    expect_equal(e$row, row)
  }
})

test_that("text that is not text is refused", {
  expect_refused_rows("a", "\xff\xfe")
  expect_refused_rows("a", `Encoding<-`("caf\xc3\xa9", "bytes"))
  expect_refused_rows("a", `Encoding<-`("caf\xe9", "UTF-8"))
  expect_refused_rows("a", "\xff\xfe", strings = "x")
})

test_that("text that the session has no encoding for is refused", {
  skip_on_os("windows") # its C locale is still a Windows code page
  withr::local_locale(LC_CTYPE = "C")
  expect_refused_rows("a", "caf\xe9")
})

test_that("`lossy = \"null\"` stores NA for `\"\"` and infinity", {
  bad <- data.frame(
    text = c("", "a", ""),
    free = c("b", "", NA),
    number = c(Inf, 1, -Inf),
    day = .Date(c(1, Inf, NA)),
    time = .POSIXct(c(-Inf, 0, 1), tz = "UTC"),
    span = as.difftime(c(1, 2, Inf), units = "mins"),
    level = factor(c("", "x", ""))
  )
  good <- data.frame(
    text = c(NA, "a", NA),
    free = c("b", NA, NA),
    number = c(NA, 1, NA),
    day = .Date(c(1, NA, NA)),
    time = .POSIXct(c(NA, 0, 1), tz = "UTC"),
    span = as.difftime(c(1, 2, NA), units = "mins"),
    level = c(NA, "x", NA)
  )
  expect_error(ray_table(bad), class = "zuray_value_error")
  rt <- ray_table(bad, strings = "free", lossy = "null")
  expect_identical(as.data.frame(rt), good)
  # In the engine too they are the same.
  with_na <- ray_table(good, strings = "free")
  expect_identical(format(rt), format(with_na))
  # It is for those two alone.
  for (x in list(c(TRUE, NA), .Date(0.5), "\xff", .Date(1e10))) {
    refused(x, lossy = "null")
  }
})

test_that("a type the engine has not is refused, and the column named", {
  types <- list(
    list = list(1, 2),
    complex = 1i,
    raw = as.raw(1),
    matrix = matrix(1:4, 2),
    array = array(1:2, 2),
    posixlt = as.POSIXlt("2024-02-29", tz = "UTC"),
    frame = data.frame(a = 1),
    class = structure(1, class = "zt_class"),
    text_date = structure("2024-02-29", class = "Date"),
    integer_integer64 = structure(1L, class = "integer64"),
    # The same bits, and another meaning.
    nanotime = structure(1, class = c("nanotime", "integer64")),
    expression = expression(a)
  )
  for (type in names(types)) {
    x <- types[[type]]
    df <- structure(list(x = x), class = "data.frame", row.names = 1L)
    e <- expect_error(ray_table(df), class = "zuray_value_error")
    expect_identical(e$column, "x", label = type)
    expect_null(e$row)
    if (type != "frame") {
      expect_error(ray_eval("x", x = x), class = "zuray_value_error")
    }
  }
})

test_that("zuint's types without an engine type are refused, never read as bits", {
  skip_if_not_installed("zuint", "0.1.0") # the first with decimal128()
  types <- list(
    zu_uint64 = zuint::uint64(5),
    zu_int128 = zuint::int128(5),
    zu_uint128 = zuint::uint128(5),
    zu_decimal128 = zuint::decimal128("1.25")
  )
  for (type in names(types)) {
    x <- types[[type]]
    expect_s3_class(x, type)
    for (column in list(x, I(x), x[0], x[NA_integer_])) {
      e <- refused(column)
      expect_match(conditionMessage(e), type, fixed = TRUE)
      expect_null(e$row)
    }
    expect_error(ray_eval("x", x = x), class = "zuray_value_error")
  }
})

test_that("a column that is broken is refused", {
  broken <- list(
    code = structure(3L, levels = c("a", "b"), class = "factor"),
    zero = structure(0L, levels = "a", class = "factor"),
    twice = structure(1L, levels = c("a", "a"), class = "factor"),
    numbers = structure(1L, levels = 1, class = "factor"),
    bare = structure(1L, class = "factor"),
    units = structure(1, class = "difftime"),
    years = structure(1, class = "difftime", units = "years")
  )
  for (x in broken) {
    refused(x)
  }
  short <- structure(list(x = 1:2), class = "data.frame", row.names = 1:3)
  e <- expect_error(ray_table(short), class = "zuray_value_error")
  expect_identical(e$column, "x")
})

test_that("arguments that are not what ray_table() takes are refused", {
  bad <- function(...) {
    expect_error(ray_table(...), class = "zuray_argument_error")
  }
  df <- data.frame(x = 1, s = "a")
  for (x in list(1, "a", NULL, list(x = 1), matrix(1))) {
    bad(x)
  }
  for (x in list("y", c("s", "y"), NA_character_, 1, TRUE, "x", list("s"))) {
    bad(df, strings = x)
  }
  for (x in list("nul", "", NA_character_, NULL, 1, c("error", "null"), TRUE)) {
    bad(df, lossy = x)
  }
  names <- list(
    c("a", "a"),
    c("a", ""),
    c("a", NA),
    c("a", "\xff"),
    c("caf\u00e9", iconv("caf\u00e9", "UTF-8", "latin1"))
  )
  for (n in names) {
    bad(structure(df, names = n))
  }
  no_columns <- structure(list(), names = character(), class = "data.frame")
  bad(structure(no_columns, row.names = 1:3))
  expect_error(ray_table(), "df")
})

test_that("a column name that the session has no encoding for is refused", {
  skip_on_os("windows") # its C locale is still a Windows code page
  withr::local_locale(LC_CTYPE = "C")
  df <- structure(list(1), names = "\xff", class = "data.frame", row.names = 1L)
  expect_error(ray_table(df), class = "zuray_argument_error")
})

test_that("what a query returns and R has nothing for is refused", {
  e <- expect_error(ray_eval("\"a\\0b\""), class = "zuray_value_error")
  expect_identical(e$row, 1)
  e <- expect_error(
    ray_eval("(table [a b] (list [1 2] [\"x\" \"y\\0z\"]))"),
    class = "zuray_value_error"
  )
  expect_identical(e$column, "b")
  expect_identical(e$row, 2)
  e <- expect_error(
    ray_eval(
      "(select {v: v by: k from: (table [k v] (list [1 1 2] [1 2 3]))})"
    ),
    class = "zuray_value_error"
  )
  expect_identical(e$column, "v")
  # More rows than a data frame can have, without making them.
  local_mocked_bindings(table_info = function(...) list(rows = 2^31))
  expect_error(ray_eval("(table [a] (list [1]))"), class = "zuray_value_error")
})

test_that("an empty string is no value of a new column (#50)", {
  df <- data.frame(g = 1:2, x = c("a", NA), t = c("b", NA))
  rt <- ray_table(df, strings = "t")
  none <- ""
  exprs <- list("", quote(none), quote(("")), factor(""), I(""))
  start <- list(
    select = list(ray_select, rt, quote(g)),
    group = list(ray_group, rt, "g"),
    window = list(ray_window_join, rt, rt, NULL, "g", 0:1)
  )
  for (expr in exprs) {
    for (verb in names(start)) {
      args <- c(start[[verb]][-1], list(note = expr))
      e <- expect_error(
        do.call(start[[verb]][[1]], args),
        class = "zuray_value_error"
      )
      expect_identical(e$column, "note", label = verb)
    }
  }
  # NA is one, and other text.
  got <- ray_collect(ray_select(rt, note = NA_character_, one = " "))
  expect_identical(got, data.frame(note = NA_character_, one = c(" ", " ")))
  # And in a comparison an empty string is a value as any other.
  got <- ray_collect(ray_select(rt, a = x == "", b = t != none, c = x > ""))
  expect_identical(
    got,
    data.frame(a = c(FALSE, NA), b = c(TRUE, NA), c = c(TRUE, NA))
  )
})

test_that("a refusal says what to do", {
  expect_snapshot(error = TRUE, {
    ray_table(data.frame(up = c(TRUE, NA, NA)))
    ray_table(data.frame(up = NA))
    ray_table(data.frame(sym = c("a", "")))
    ray_table(data.frame(price = c(1, Inf)))
    ray_table(data.frame(day = as.Date("2024-02-29") + 0.5))
    ray_table(data.frame(day = as.POSIXct(1e12)))
    ray_table(data.frame(z = 1i))
    ray_table(data.frame(x = 1), strings = "x")
    ray_table(data.frame(x = 1), strings = "y")
    ray_table(data.frame(x = 1), lossy = "yes")
    ray_table(setNames(data.frame(1, 2), c("a", "a")))
    ray_eval("x", x = "")
    ray_eval("t", t = data.frame(x = Inf))
    ray_eval("(+ s 1)", s = 1)
    ray_eval("x", sum = 1)
    ray_eval("x", a.b = 1)
    ray_eval("d", d = data.frame(x = 1), x = 2)
    ray_select(ray_table(data.frame(x = 1)), note = "")
    ray_filter(ray_table(data.frame(x = 1)), x < 1 / 0)
  })
})
