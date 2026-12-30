test_that("values from R take part in a query", {
  expect_identical(ray_eval("(+ x y)", x = 1.5, y = 2L), 3.5)
  expect_identical(ray_eval("(+ x 1.5)", x = c(1, NA, 3)), c(1, NA, 3) + 1.5)
  expect_null(ray_eval("x", x = NULL))
  trades <- data.frame(
    sym = c("a", "b", "a", "b"),
    price = c(1, 2, 4, 3),
    day = as.Date("2024-02-28") + c(0, 0, 1, 2)
  )
  high <- "(select {high: (max price) from: t where: (>= day from) by: sym})"
  high <- gsub("day from)", "day start)", high, fixed = TRUE)
  expect_identical(
    ray_eval(high, t = trades, start = as.Date("2024-02-29")),
    data.frame(sym = c("a", "b"), high = c(4, 3))
  )
  rt <- ray_table(trades)
  expect_identical(
    ray_eval(high, t = rt, start = as.Date("2024-03-01")),
    data.frame(sym = "b", high = 3)
  )
  expect_identical(as.data.frame(rt), trades)
  double <- ray_eval("(fn [v] (* 2 v))")
  expect_identical(ray_eval("(double x)", double = double, x = 1.5), 3)
})

test_that("a value of every type arrives as itself, alone or in a vector", {
  types <- column_types()
  for (type in names(types)) {
    x <- types[[type]]
    kind <- table_info(ray_table(one_column(x)))$types
    expect_identical(ray_eval("(type x)", x = x), kind, label = type)
    # One value is a single one, which the engine names in lower case.
    single <- if (type == "as_is") kind else tolower(kind)
    expect_identical(ray_eval("(type x)", x = x[1]), single, label = type)
    expect_identical(ray_eval("(type x)", x = I(x[1])), kind, label = type)
    expect_identical(ray_eval("(type x)", x = x[0]), kind, label = type)
    last <- x[length(x)]
    if (is.na(last) && type != "as_is") {
      expect_true(ray_eval("(nil? x)", x = last), label = type)
    }
  }
})

test_that("a name means the value in this text only", {
  withr::defer(eval_handle("(set zt_v null) (set zt_f null)"))
  eval_handle("(set zt_v 1.5) (set zt_f (fn [] zt_v))")
  expect_identical(ray_eval("zt_v", zt_v = 7), 7)
  # A function that the text calls keeps the variable it was written for.
  expect_identical(ray_eval("(+ zt_v (zt_f))", zt_v = 7), 8.5)
  expect_identical(
    ray_eval("(map (fn [x] (zt_f)) [1 2])", zt_v = 7),
    c(1.5, 1.5)
  )
  expect_identical(ray_eval("zt_v"), 1.5)
  # The text may set the variable, which is not the name.
  expect_identical(ray_eval("(set zt_v 9.5) zt_v", zt_v = 7), 7)
  expect_identical(ray_eval("zt_v"), 9.5)

  gone <- function(src, ...) {
    e <- expect_error(ray_eval(src, ...), class = "zuray_engine_error")
    expect_identical(e$code, "name")
  }
  ray_eval("zt_once", zt_once = 1)
  gone("zt_once")
  # Nor after an error.
  gone("(+ zt_once zt_nothing)", zt_once = 1)
  gone("zt_once")
  # A function made in the text keeps the value, as it would any local.
  keeps <- ray_eval("(fn [] zt_once)", zt_once = 3)
  expect_identical(ray_eval("(keeps)", keeps = keeps), 3)
})

test_that("the text cannot end the function it is run in", {
  for (src in c("(+ x 1)) (+ 1 1", ")", "(+ x (", "", "; only a comment")) {
    e <- expect_error(ray_eval(src, x = 1), class = "zuray_engine_error")
    expect_identical(e$code, "parse")
  }
  expect_identical(ray_eval("(+ x 1) ; ends", x = 1), 2)
  expect_identical(ray_eval("(let y 2)\n(+ x y)", x = 1.5), 3.5)
})

test_that("a name the text could not use, or would misread, is refused", {
  bad <- function(...) {
    expect_error(ray_eval("1", ...), class = "zuray_argument_error")
  }
  bad(1)
  bad(x = 1, 2)
  bad(s = 1) # R takes `s` for `src`
  bad(x = 1, x = 2)
  syntax <- c("a.b", ".a", "1a", "a b", "a)", "'a", "true", "a;b", "[")
  # The parser takes no letter outside ASCII. R itself writes one in the name of
  # an argument as <U+00E9> where the session has no such letter.
  if (l10n_info()$`UTF-8`) {
    syntax <- c(syntax, "\u00e9t\u00e9")
  }
  # Functions, special forms, and words that are neither.
  taken <- c("sum", "+", "select", "if", "set", "let", "fn", "do", "return")
  taken <- c(taken, "try", "quote", "null", "self")
  for (name in c(syntax, taken)) {
    do.call(bad, setNames(list(1), name))
  }
  expect_identical(ray_eval("(sum x)", x = c(1, 2)), 3)
  # In a query the value would hide the column.
  df <- data.frame(price = 1, t = 2)
  bad(d = df, price = 3)
  bad(d = ray_table(df), price = 3)
  bad(t = df)
  # Rayfall's names may have what R's have not.
  expect_identical(ray_eval("a-b?", `a-b?` = 1), 1)
})

test_that("at most 64 values fit a call", {
  values <- setNames(as.list(as.numeric(1:65)), paste0("x", 1:65))
  last_less_first <- function(n) {
    do.call(ray_eval, c(src = sprintf("(- x%d x1)", n), values[1:n]))
  }
  expect_identical(last_less_first(64), 63)
  expect_error(last_less_first(65), class = "zuray_engine_error")
})

test_that("values leave the engine with the call, also after an error", {
  gc()
  ray_eval("1.5")
  before <- used_bytes()
  x <- as.numeric(1:1e6)
  ray_eval("(sum x)", x = x)
  expect_lt(used_bytes() - before, 1e5)
  expect_error(ray_eval("(foo x)", x = x), class = "zuray_engine_error")
  expect_lt(used_bytes() - before, 1e5)
  # The second value is refused when the first is there.
  expect_error(ray_eval("x", x = x, y = Inf), class = "zuray_value_error")
  expect_lt(used_bytes() - before, 1e5)
  # A table of the caller's stays.
  rt <- ray_table(data.frame(a = x))
  ray_eval("(sum (at d 'a))", d = rt)
  expect_identical(as.data.frame(rt)$a, x)
})

test_that("each engine type has its R type, alone and in a vector", {
  same <- function(alone, value, together, vector) {
    expect_identical(ray_eval(alone), value, label = alone)
    expect_identical(ray_eval(together), vector, label = together)
  }
  same("true", TRUE, "[true false]", c(TRUE, FALSE))
  same("0xff", 255L, "(as 'U8 [0 255])", c(0L, 255L))
  same("(as 'I16 -7)", -7L, "(as 'I16 [32767 0Nl])", c(32767L, NA))
  same("0Nh", NA_integer_, "(as 'I16 [])", integer())
  same("(as 'I32 -7)", -7L, "(as 'I32 [1 0Nl])", c(1L, NA))
  # 0.1 as a float, exactly.
  float <- 0.100000001490116119384765625
  same("(as 'F32 1.5)", 1.5, "(as 'F32 [0.1 0Nf])", c(float, NA))
  same("0Ne", NA_real_, "(as 'F32 [])", numeric())
  same("2.5", 2.5, "[2.5 0Nf]", c(2.5, NA))
  same("'a", "a", "['a 'b]", c("a", "b"))
  same("\"a\"", "a", "[\"a\" \"\"]", c("a", NA))
  day <- as.Date("2024-02-29")
  same("2024.02.29", day, "[2024.02.29 0Nd]", c(day, NA))
  same("0Nd", .Date(NA_real_), "(as 'DATE [])", .Date(numeric()))
  now <- as.POSIXct("2024-02-29 12:34:56", tz = "UTC") + 0.5
  stamp <- "2024.02.29D12:34:56.500000000"
  stamps <- .POSIXct(c(as.numeric(now), NA), tz = "UTC")
  same(stamp, now, sprintf("[%s 0Np]", stamp), stamps)
  span <- function(x) as.difftime(x, units = "secs")
  spans <- "(as 'TIMESPAN [1500000000 0Nl])"
  same("(as 'TIMESPAN -1)", span(-1e-9), spans, span(c(1.5, NA)))
  time <- function(x) structure(x, units = "secs", class = c("hms", "difftime"))
  times <- "[00:00:00.001 0Nt]"
  same("12:34:56.789", time(45296.789), times, time(c(0.001, NA)))
  id <- "01234567-89ab-cdef-0123-456789abcdef"
  one <- sprintf("(as 'GUID \"%s\")", id)
  same(one, id, sprintf("(as 'GUID [\"%s\" \"\"])", id), c(id, NA))
  expect_identical(ray_eval("0Ng"), NA_character_)
  same("7", int64(7), "[7 0Nl]", int64(c(7, NA)))
  expect_identical(ray_eval("[]"), int64(numeric()))
})

test_that("random GUIDs come back as the engine prints them", {
  withr::defer(eval_handle("(set zt_id null)"))
  ids <- ray_eval("(set zt_id (guid 5))")
  expect_match(ids, "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$")
  printed <- vapply(
    0:4,
    function(i) format(eval_handle("(at zt_id i)", list(i = i))),
    ""
  )
  expect_identical(ids, printed)
})

test_that("a table from a query is a data frame", {
  back <- ray_eval("(table [k v] (list ['a 'b] [1.5 0Nf]))")
  expect_identical(back, data.frame(k = c("a", "b"), v = c(1.5, NA)))
  expect_identical(ray_eval("(table [] (list))"), data.frame())
  # Part of a column, which the engine may keep as a window on the whole one.
  df <- data.frame(i = 1:10, s = letters[1:10], d = .Date(19773 + 0:9))
  part <- df[3:5, ]
  row.names(part) <- NULL
  expect_identical(ray_eval("(take t [2 3])", t = df), part)
  expect_identical(ray_eval("(at t 'i)", t = df), 1:10)
  # What only R knows of a column is not in a query's result.
  lisbon <- data.frame(t = .POSIXct(0, tz = "Europe/Lisbon"))
  expect_identical(attr(ray_eval("d", d = lisbon)$t, "tzone"), "UTC")
})

test_that("a column of 64-bit integers warns where zuint is missing", {
  local_mocked_bindings(has_zuint = function() FALSE)
  class <- c("zu_int64", "integer64")
  expect_warning(
    back <- ray_eval("(table [a] (list [0]))"),
    class = "zuray_zuint_warning"
  )
  expect_identical(back$a, structure(0, class = class))
  rt <- ray_table(one_column(structure(0, class = "integer64")))
  expect_warning(back <- as.data.frame(rt), class = "zuray_zuint_warning")
  expect_identical(back$x, structure(0, class = class))
})

test_that("text that is not UTF-8 comes back as bytes", {
  # The engine counts bytes, so this is the first half of the letter.
  back <- ray_eval("(take \"\u00e9\" 1)")
  expect_identical(Encoding(back), "bytes")
  expect_identical(charToRaw(back), as.raw(0xc3))
})

test_that("a column name that is not UTF-8 is an error that says which", {
  text <- "(table (list 'ok (as 'SYM (take \"\u00e9\" 1))) (list [1 2] [3 4]))"
  e <- expect_error(ray_eval(text), class = "zuray_value_error")
  expect_match(conditionMessage(e), "the name of column 2", fixed = TRUE)
})

test_that("text with a NUL byte is an error that names its row", {
  path <- withr::local_tempfile()
  writeBin(as.raw(c(0x61, 0x00, 0x62)), path)
  read <- sprintf("(read \"%s\")", normalizePath(path, "/"))
  in_column <- sprintf("(table [a b] (list [1 2] (list \"c\" %s)))", read)
  e <- expect_error(ray_eval(read), class = "zuray_value_error")
  expect_identical(e$row, 1)
  e <- expect_error(ray_eval(in_column), class = "zuray_value_error")
  expect_identical(list(e$column, e$row), list("b", 2))
})
