test_that("the query that is shown gives the rows that ray_collect() gives", {
  withr::local_seed(8)
  n <- 50
  some <- function(x) sample(c(x, NA), n, replace = TRUE)
  start <- as.POSIXct("2026-01-05 09:30:00.123456", tz = "UTC")
  df <- data.frame(
    Sepal.Length = some(c(0.1, 1 / 3, 2.5)),
    by = some(-2:2),
    s = some(c("a", "b", "h\u00e9", "q\"\\\n;")),
    at = some(start + 0:3 / 7)
  )
  rt <- ray_table(df)
  third <- 1 / 3
  later <- start + 1 / 7
  odd <- "q\"\\\n;"
  queries <- list(
    ray_filter(rt, by > 0L),
    ray_filter(rt, Sepal.Length == third | at > later),
    ray_filter(rt, s %in% c("a", odd, NA) & at %in% later),
    ray_filter(rt, s == odd),
    ray_select(rt, s, twice = by * 2L, at),
    ray_select(ray_filter(rt, by >= 0L), up = Sepal.Length + third, k = later),
    ray_arrange(rt, by, desc(at), s),
    ray_filter(rt, by != 1L) |>
      ray_select(s, by, x = Sepal.Length / by) |>
      ray_filter(x > third) |>
      ray_arrange(desc(x), s),
    ray_group(rt, c("s", "by"), n = n(), up = max(Sepal.Length + third)) |>
      ray_arrange(s, by),
    ray_group(rt, NULL, last = max(at), below = sum(at < later)),
    ray_join(rt, ray_group(rt, "s", total = sum(by)), "s", "left") |>
      ray_arrange(s, by, at, Sepal.Length),
    ray_pivot(rt, "s", "by", "Sepal.Length", sum) |> ray_arrange(s),
    ray_pivot(rt, "by", "s", "at", "first") |> ray_arrange(by),
    ray_asof_join(rt, ray_group(rt, c("s", "at"), n = n()), "s", "at"),
    ray_window_join(
      rt,
      ray_filter(rt, by > 0L),
      "by",
      "at",
      as.difftime(c(-1 / 7, 0), units = "secs"),
      n = n(),
      up = max(Sepal.Length + third, na.rm = TRUE),
      last = last(s)
    )
  )
  if (requireNamespace("zuint", quietly = TRUE)) {
    wide <- zuint::int64(c("-1", "-2", "9223372036854775807"))
    big <- one_column(wide)
    second <- wide[2]
    q <- ray_filter(ray_table(big), x != second & x %in% wide)
    got <- run_explained(q, t = ray_table(big))
    expect_identical(as.character(got[[1]]), as.character(wide[c(1, 3)]))
  }
  bare <- function(df) unname(lapply(as.list(df), as.vector))
  for (q in queries) {
    want <- ray_collect(q)
    expect_gt(nrow(want), 0)
    expect_identical(bare(run_explained(q, t = rt)), bare(want))
  }
})

test_that("a query and its text print as Rayfall with the names it stands for", {
  start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
  df <- data.frame(Symbol = "a", Price = 1.5, Qty = 2L, Time = start)
  names(df)[2] <- "a\nb"
  rt <- ray_table(df)
  many <- c(1:200, 300L)
  q <- ray_filter(rt, Qty >= 75L & !is.na(`a\nb`) & Time > start)
  expect_snapshot({
    ray_explain(rt)
    print(q)
    ray_explain(ray_select(q, Symbol, big = Qty > 1000L))
    ray_explain(ray_arrange(rt, Symbol, desc(Qty)))
    ray_explain(ray_filter(rt, Qty %in% many))
  })
  small <- ray_table(data.frame(sym = "a", side = "b", qty = 1L, price = 1.5))
  names <- ray_table(data.frame(sym = "a", name = "Aa"))
  grouped <- ray_group(small, "sym", qty = sum(qty), mean = mean(price))
  joined <- ray_join(small, names, "sym", "left")
  expect_snapshot({
    ray_explain(grouped)
    ray_explain(joined)
    ray_explain(ray_pivot(small, "sym", "side", "price", max))
    ray_explain(ray_pivot(small, "sym", "side", "qty", sum))
  })
  near <- ray_window_join(
    small,
    small,
    "sym",
    "qty",
    c(-1, 0),
    low = min(price)
  )
  expect_snapshot({
    ray_explain(ray_asof_join(
      small,
      ray_select(names, sym, qty = 1L),
      "sym",
      "qty"
    ))
    ray_explain(near)
  })
  want <- data.frame(sym = "a", side = "b", qty = 1L, price = 1.5, name = "Aa")
  got <- run_explained(joined, t = small, t2 = names)
  expect_identical(unname(as.list(got)), unname(as.list(want)))
  expect_s3_class(ray_explain(q), c("zuray_rayfall", "character"), exact = TRUE)
  expect_output(expect_invisible(print(ray_explain(q))))
  expect_output(expect_invisible(print(q)))
})

test_that("a value is shown as code that makes it again, or not at all", {
  again <- function(x) eval(str2lang(value_code(rayfall_value(x))))
  values <- list(
    1 / 3,
    c(0.1, NA, NaN, -0, 1e-300),
    c("a", NA, "h\u00e9\n\"\\"),
    as.Date("2026-01-05"),
    as.POSIXct(1767605401.123457, tz = "Europe/Lisbon"),
    as.difftime(1 / 3, units = "hours"),
    factor("b", levels = c("a", "b"))
  )
  if (has_zutempo()) {
    values <- c(
      values,
      list(zutempo::instant("2024-02-29T12:34:56.123456789Z"))
    )
    values <- c(values, list(zutempo::duration(c("PT1H", NA))))
  }
  for (x in values) {
    expect_true(identical(again(x), x, num.eq = FALSE, single.NA = FALSE))
  }
  if (requireNamespace("bit64", quietly = TRUE)) {
    x <- bit64::as.integer64(c("-1", "9223372036854775807", NA))
    expect_identical(as.character(again(x)), as.character(x))
  }
  # An attribute without code, and a long value.
  odd <- structure(1, note = new.env())
  expect_identical(value_code(rayfall_value(odd)), "(not shown: length 1)")
  long <- rayfall_value(stats::rnorm(100), vector = TRUE)
  expect_identical(value_code(long), "(not shown: length 100)")
})

test_that("ray_explain() takes a query or a table", {
  for (wrong in list(NULL, NA, 1, "x", data.frame(x = 1), list())) {
    expect_error(ray_explain(wrong), class = "zuray_argument_error")
    expect_error(ray_collect(wrong), class = "zuray_argument_error")
    expect_error(ray_filter(wrong, x > 1), class = "zuray_argument_error")
    expect_error(ray_select(wrong, x), class = "zuray_argument_error")
    expect_error(ray_arrange(wrong, x), class = "zuray_argument_error")
  }
})
