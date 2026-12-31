test_that("joins are data.table's, over duplicate, missing and NA keys", {
  skip_if_not_installed("data.table")
  withr::local_seed(6)
  start <- as.POSIXct("2026-01-05 09:30:00.5", tz = "UTC")
  ids <- c(1:4, NA)
  keys <- list(
    integer = ids,
    double = c(-0, 0, 0.5, 2, NA),
    text = c("a", "B", "h\u00e9", "longer than twelve bytes", NA),
    date = as.Date("2026-01-05") + ids,
    datetime = start + ids,
    duration = as.difftime(ids / 2, units = "mins"),
    logical = c(TRUE, FALSE, NA)
  )
  if (requireNamespace("hms", quietly = TRUE)) {
    keys$time <- hms::hms(ids / 2)
  }
  if (requireNamespace("zuint", quietly = TRUE)) {
    keys$int64 <- zuint::int64(c(
      "9007199254740993",
      "9007199254740992",
      "1",
      NA
    ))
  }
  some <- function(x, n) x[sample(length(x), n, replace = TRUE)]
  # `b` has what a join gives NA for: of each type, a logical among them.
  b_columns <- function(n) {
    data.frame(
      flag = some(c(TRUE, FALSE), n),
      word = some(c("x", "y"), n),
      when = some(start + 1:3, n),
      number = some(c(0.5, 1), n)
    )
  }
  for (name in names(keys)) {
    key <- keys[[name]]
    a <- data.frame(k = some(key, 12), side = some(c("p", NA), 12))
    b <- cbind(b_columns(7), k = some(key[-1], 7))
    expect_joins_like_dt(a, b, "k")
    expect_joins_like_dt(b, a, "k")
  }
  # Two and three keys, in another order in the other table.
  a <- data.frame(k = some(keys$integer, 40), l = some(keys$text, 40))
  a$m <- some(keys$date, 40)
  b <- cbind(b_columns(30), m = some(keys$date, 30), l = some(keys$text, 30))
  b$k <- some(keys$integer, 30)
  expect_joins_like_dt(a[-3], b[-5], c("l", "k"))
  expect_joins_like_dt(a, b, c("k", "l", "m"), list("l", NULL))
  # No rows on one side or both, and nothing that matches.
  for (strings in list(list(NULL, NULL), list("l", NULL), list(NULL, "l"))) {
    expect_joins_like_dt(a[0, -3], b[-5], c("l", "k"), strings)
    expect_joins_like_dt(a[-3], b[0, -5], c("l", "k"), strings)
    expect_joins_like_dt(a[0, -3], b[0, -5], c("l", "k"), strings)
  }
  a$k <- 9L
  expect_joins_like_dt(a[-3], b[-5], c("l", "k"))
})

test_that("a large join, on more than one thread, is data.table's", {
  skip_if_not_installed("data.table")
  withr::local_seed(7)
  n <- 100000
  a <- data.frame(k = c(NA, sample(n, n - 1, replace = TRUE)) / 2)
  b <- data.frame(k = c(NA, -0, sample(n / 2, n / 2)), v = rnorm(n / 2 + 2))
  a$k[2] <- 0
  expect_joins_like_dt(a, b, "k")
  a$k <- paste0("key ", a$k)
  b$k <- paste0("key ", b$k)
  expect_joins_like_dt(a, b, "k", list("k", NULL))
})

test_that("keys of two types match as R compares them, or are refused", {
  skip_if_not_installed("data.table")
  start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  tokyo <- structure(start, tzone = "Asia/Tokyo")
  up <- factor(c("a", "b", NA, "c"), levels = c("a", "b", "c", "d"))
  down <- factor(c("a", "c", NA), levels = c("c", "b", "a"))
  text <- c("a", "c", NA, "longer than twelve bytes")
  wide <- if (requireNamespace("zuint", quietly = TRUE)) {
    zuint::int64(c("1", "0", NA, "4294967297"))
  }
  pairs <- list(
    list(c(1L, 0L, NA, 3L), c(1, 0.5, NA, 3)),
    list(c(1L, 0L, 1L), c(TRUE, FALSE, NA)),
    list(c(0.5, 1, NA), c(TRUE, FALSE, NA)),
    list(up, down),
    list(up, text),
    list(start + c(0, 60, NA), tokyo + c(60, 0, NA)),
    list(as.Date("2026-01-05") + 0:1, .Date(c(20458L, NA))),
    list(
      as.difftime(c(1, 90, NA), units = "mins"),
      as.difftime(c(60, 5400, NA), units = "secs")
    ),
    if (!is.null(wide)) list(wide, c(1L, 0L, NA, 5L)),
    if (!is.null(wide)) list(wide, c(TRUE, NA))
  )
  for (pair in Filter(length, pairs)) {
    a <- one_column(pair[[1]])
    b <- one_column(pair[[2]])
    expect_joins_like_dt(a, b, "x")
    expect_joins_like_dt(b, a, "x")
    if (is.character(pair[[2]])) {
      expect_joins_like_dt(a, b, "x", list(NULL, "x"))
      expect_joins_like_dt(a, b, "x", list("x", NULL))
      expect_joins_like_dt(b, a, "x", list("x", NULL))
    }
  }

  df <- data.frame(
    i = 1L,
    x = 1,
    s = "1",
    day = as.Date("2026-01-05"),
    at = start
  )
  if (!is.null(wide)) {
    df$b <- wide[1]
  }
  rt <- ray_table(df)
  side <- function(name) do.call(ray_select, list(rt, k = as.name(name)))
  bad <- list(c("i", "s"), c("day", "at"), c("x", "day"), c("s", "x"))
  if (!is.null(wide)) {
    bad <- c(bad, list(c("b", "x"), c("x", "b"), c("b", "s")))
  }
  for (pair in bad) {
    x <- side(pair[1])
    y <- side(pair[2])
    expect_error(ray_join(x, y, "k"), class = "zuray_argument_error")
  }
  # What the message about the int64 says to do.
  if (!is.null(wide)) {
    q <- ray_join(side("x"), ray_select(rt, k = b / 1, s), "k")
    expect_identical(ray_collect(q), data.frame(k = 1, s = "1"))
  }
})

test_that("a joined column keeps its R type, and a key is the first table's", {
  types <- column_types()
  other <- data.frame(row = 2:4)
  for (name in names(types)) {
    df <- one_column(types[[name]])
    df$row <- seq_len(nrow(df))
    factors <- is.factor(df$x)
    collect <- function(q) as.data.frame(q, stringsAsFactors = factors)
    whole <- collect(ray_arrange(ray_table(df), row))$x

    q <- ray_join(ray_table(other), ray_table(df), "row", "left")
    got <- collect(ray_arrange(q, row))
    expect_identical(got, data.frame(row = 2:4, x = whole[2:4]), label = name)

    twice <- data.frame(x = types[[name]], copy = df$row)
    q <- ray_join(ray_table(df), ray_table(twice), "x")
    got <- collect(ray_arrange(q, row, copy))
    expect_identical(got$x, whole[got$row], label = paste("the key", name))
    expect_true(all(df$row %in% got$copy))
  }

  # The time zone, the levels and the units of the key in `x`, for the same values.
  at <- as.POSIXct("2026-01-05 09:30:00", tz = "Europe/Lisbon")
  a <- data.frame(at = at, f = factor("b", levels = c("b", "a")))
  a$span <- as.difftime(90, units = "mins")
  b <- data.frame(at = structure(at, tzone = "UTC"), f = factor("b"))
  b$span <- as.difftime(1.5, units = "hours")
  q <- ray_join(ray_table(a), ray_table(b), c("span", "f", "at"))
  expect_identical(as.data.frame(q, stringsAsFactors = TRUE), a)
})

test_that("a moment of zutempo's is a date-time to a join", {
  skip_without_zutempo()
  text <- c("2026-01-05T09:30:00.000000001Z", "2026-01-05T09:30:00Z", NA)
  a <- data.frame(n = 1:3)
  a$at <- zutempo::instant(text)
  b <- data.frame(at = as.POSIXct("2026-01-05 09:30:00", tz = "UTC"), m = 1L)
  q <- ray_join(ray_table(a), ray_table(b), "at", "left") |> ray_arrange(n)
  got <- ray_collect(q)
  expect_identical(got$m, c(NA, 1L, NA))
  expect_identical(as.character(got$at), text)
  q <- ray_join(ray_table(b), ray_table(a), "at")
  expect_identical(ray_collect(q), data.frame(b, n = 2L))
})

test_that("a join takes queries, and a table with itself", {
  df <- data.frame(id = 1:4, boss = c(NA, 1L, 1L, 2L), pay = c(9, 5, 4, 3))
  rt <- ray_table(df)
  bosses <- ray_select(rt, boss = id, more = pay)
  q <- ray_join(rt, bosses, "boss", how = "left") |>
    ray_select(id, less = more - pay) |>
    ray_arrange(id)
  want <- data.frame(id = 1:4, less = c(NA, 4, 5, 2))
  expect_identical(ray_collect(q), want)
  expect_identical(
    ray_collect(ray_arrange(ray_join(rt, rt, names(df)), id)),
    df
  )

  # Queries of every kind on both sides, and of a join.
  paid <- ray_filter(rt, pay > 3)
  teams <- ray_filter(rt, !is.na(boss)) |>
    ray_group("boss", size = n(), pay = sum(pay)) |>
    ray_select(id = boss, size, team = pay)
  q <- ray_join(paid, teams, "id", "left") |>
    ray_join(ray_select(paid, id, k1 = pay * 2), "id") |>
    ray_filter(size > 0L | is.na(team)) |>
    ray_arrange(desc(id))
  want <- data.frame(
    id = 3:1,
    boss = c(1L, 1L, NA),
    pay = c(4, 5, 9),
    size = c(NA, 1L, 2L),
    team = c(NA, 3, 9),
    k1 = c(8, 10, 18)
  )
  expect_identical(ray_collect(q), want)
  # All columns can be keys.
  q <- ray_join(rt, ray_select(paid, id), "id") |> ray_arrange(id)
  expect_identical(ray_collect(q), df[1:3, ])
})

test_that("a join that has no one answer is an error that says why", {
  a <- data.frame(k = 1L, v = 1, s = "a")
  b <- data.frame(k = 1L, v = 2, s = as.Date("2026-01-05"))
  x <- ray_table(a)
  y <- ray_table(b)
  expect_snapshot(error = TRUE, {
    ray_join(x, y, "k")
    ray_join(ray_select(x, s), ray_select(y, s), "s")
    ray_join(x, y, "z")
    ray_join(x, ray_select(y, w = v), "k")
    ray_join(x, y, c("k", "k"))
    ray_join(x, y, c(k = "v"))
    ray_join(x, y, character())
    ray_join(x, y, 1)
    ray_join(x, y)
    ray_join(x, y, "k", "full")
    ray_join(a, y, "k")
    ray_join(x, b, "k")
  })
  expect_error(ray_join(x, y, "k"), class = "zuray_argument_error")
  expect_error(ray_join(x, y, "z"), class = "zuray_argument_error")
  expect_error(ray_join(x, y), class = "zuray_argument_error")
  expect_error(ray_join(x, y, "k", "full"), class = "zuray_argument_error")
})

test_that("a logical without a match is NA, wherever it is from (#46)", {
  a <- data.frame(k = 1:3, at = 1:3)
  b <- data.frame(k = 1:2, at = 1:2, x = c(1, NA))
  y <- ray_table(b)
  dir <- local_store()
  # Rayforce writes no record that says what a column is in R.
  rayforce_write(cbind(b, missing = is.na(b$x)), dir)
  tables <- list(
    computed = ray_select(y, k, at, missing = is.na(x)),
    in_groups = ray_select(
      ray_group(y, c("k", "at"), n = sum(is.na(x))),
      k,
      at,
      missing = !is.na(n) & n %in% 1
    ),
    stored = ray_select(ray_open(dir), k, at, missing),
    table = ray_table(data.frame(b[1:2], missing = is.na(b$x)))
  )
  x <- ray_table(a)
  want <- data.frame(a, missing = c(FALSE, TRUE, NA))
  for (name in names(tables)) {
    y <- tables[[name]]
    joined <- list(
      left = ray_arrange(ray_join(x, y, c("k", "at"), "left"), k),
      asof = ray_asof_join(x, y, "k", "at"),
      twice = ray_select(x, k, at) |>
        ray_join(ray_join(x, y, c("k", "at"), "left"), c("k", "at"), "left") |>
        ray_arrange(k)
    )
    for (how in names(joined)) {
      q <- joined[[how]]
      label <- paste(name, how)
      expect_identical(ray_collect(q), want, label = label)
      # And the next verb takes it for one.
      got <- ray_collect(ray_filter(q, missing))
      expect_identical(got$k, 2L, label = label)
      got <- ray_collect(ray_select(q, no = !missing))
      expect_identical(got$no, c(TRUE, FALSE, NA), label = label)
      none <- ray_collect(ray_filter(q, k > 3L))
      expect_identical(none, want[0, ], label = label)
    }
  }
})

test_that("a row without a match is NA for every type that Rayforce stores (#65)", {
  dir <- local_store()
  utc <- as.POSIXct("2000-01-01", tz = "UTC")
  # As Rayfall, and what each is in R. A logical and a byte have no null.
  stored <- list(
    b8 = list("(as 'B8 [true false])", c(TRUE, FALSE)),
    u8 = list("(as 'U8 [7 0])", c(7L, 0L)),
    i16 = list("(as 'I16 [1 0])", 1:0),
    i32 = list("(as 'I32 [1 0])", 1:0),
    i64 = list("[1 0]", int64(1:0)),
    f32 = list("(as 'F32 [1.5 0.0])", c(1.5, 0)),
    f64 = list("[1.5 0.0]", c(1.5, 0)),
    date = list("(as 'DATE [1 0])", as.Date("2000-01-01") + 1:0),
    time = list("(as 'TIME [1000 0])", c(1, 0)),
    moment = list("(as 'TIMESTAMP [1000000000 0])", utc + 1:0),
    span = list(
      "(as 'TIMESPAN [1000000000 0])",
      as.difftime(c(1, 0), units = "secs")
    ),
    sym = list("['a 'b]", c("a", "b")),
    str = list("[\"x\" \"y\"]", c("x", "y")),
    guid = list(
      "(as 'GUID [\"00000000-0000-0000-0000-000000000001\" \"ffffffff-0000-0000-0000-000000000000\"])",
      c(
        "00000000-0000-0000-0000-000000000001",
        "ffffffff-0000-0000-0000-000000000000"
      )
    )
  )
  text <- sprintf(
    "(do (.db.splayed.set \"%s/\" (table [k at %s] (list %s %s)) \"%s\") 1)",
    dir,
    paste(names(stored), collapse = " "),
    "['a 'b] (as 'I32 [1 1])",
    paste(vapply(stored, `[[`, "", 1), collapse = " "),
    file.path(dir, ".sym")
  )
  ray_eval(text)
  y <- ray_open(dir)
  x <- ray_table(data.frame(k = c("b", "zz", "a"), at = 1L))
  joins <- list(
    left = ray_join(x, y, c("k", "at"), "left"),
    asof = ray_asof_join(x, y, "k", "at")
  )
  for (join in names(joins)) {
    got <- ray_collect(joins[[join]])
    expect_identical(got$k, c("b", "zz", "a"))
    for (type in names(stored)) {
      # A time of day is hms's class, or a difftime.
      same <- if (type == "time") as.vector else identity
      want <- stored[[type]][[2]][c(2, NA, 1)]
      expect_identical(same(got[[type]]), want, label = paste(join, type))
    }
  }
})
