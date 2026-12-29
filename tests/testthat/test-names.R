test_that("columns with any name give what plain names give", {
  odd <- odd_names()
  bound <- as.Date("2026-01-06")
  run <- function(p, q, r) {
    df <- data.frame(c(3L, NA, 1L, 2L), c("a", "b", NA, "a"), 4:1 / 2)
    df[[4]] <- bound + 0:3
    names(df) <- c(p, q, r, "day")
    p <- as.name(p)
    q <- as.name(q)
    r <- as.name(r)
    rt <- ray_table(df)
    kept <- eval(bquote(ray_filter(rt, .(p) > 1L | .(q) == "b" | day == bound)))
    new <- eval(bquote(ray_select(kept, .(q), .(p), .(r), up = .(p) + .(r))))
    sorted <- eval(bquote(ray_arrange(new, desc(.(q)), .(p) - .(r))))
    list(
      ray_collect(sorted),
      ray_collect(kept),
      ray_collect(ray_select(rt, day))
    )
  }
  want <- lapply(run("p", "q", "r"), function(x) unname(as.list(x)))
  for (i in seq_along(odd)) {
    # Each name in each place, beside two others.
    names <- odd[(c(i, i + 1, i + 5) - 1) %% length(odd) + 1]
    got <- run(names[1], names[2], names[3])
    expect_named(got[[1]], c(names[c(2, 1, 3)], "up"))
    expect_named(got[[2]], c(names, "day"))
    label <- paste(encodeString(names, quote = "'"), collapse = ", ")
    expect_identical(
      lapply(got, function(x) unname(as.list(x))),
      want,
      label = label
    )
  }
})

test_that("groups, joins and pivots take columns with any name", {
  odd <- odd_names()
  run <- function(names) {
    columns <- lapply(seq_along(names), function(i) c(1L, 2L, 1L, NA) + i)
    df <- structure(
      columns,
      names = names,
      class = "data.frame",
      row.names = 1:4
    )
    rt <- ray_table(df)
    lapply(c(1, 13, 25, 37), function(at) {
      keys <- names[at + 0:1]
      rest <- setdiff(names, keys)
      sums <- lapply(setNames(nm = rest), function(x) call("sum", as.name(x)))
      sorted <- function(q) {
        ray_collect(do.call(ray_arrange, c(list(q), lapply(keys[1], as.name))))
      }
      grouped <- do.call(ray_group, c(list(rt, keys), sums))
      one <- do.call(ray_select, c(list(rt), lapply(keys, as.name)))
      two <- do.call(ray_select, c(list(rt), lapply(c(keys, rest), as.name)))
      wide <- ray_pivot(rt, keys[1], keys[2], rest[1], "last")
      window <- list(one, rt, keys[1], keys[2], c(-1, 1))
      window <- do.call(ray_window_join, c(window, setNames(sums[1], "new")))
      got <- list(
        sorted(grouped),
        sorted(ray_join(one, two, keys)),
        sorted(wide),
        ray_collect(ray_asof_join(one, two, keys[1], keys[2])),
        ray_collect(window)
      )
      expect_named(got[[1]], c(keys, rest))
      expect_named(got[[2]], c(keys, rest))
      expect_named(got[[3]], c(keys[1], paste(c(1, 2, NA) + at + 1)))
      lapply(got, function(x) unname(lapply(x, as.character)))
    })
  }
  expect_identical(run(odd), run(paste0("plain", seq_along(odd))))
})

test_that("a new column can take a name that is in use", {
  rt <- ray_table(data.frame(x = 1:3, y = c("a", "b", "c")))
  got <- ray_collect(ray_select(rt, x = y, y = x, by = x * 2L))
  expect_identical(
    got,
    data.frame(x = c("a", "b", "c"), y = 1:3, by = 2:4 * 2L - 2L)
  )
  # An expression sees the columns of the table, not the new ones.
  got <- ray_collect(ray_select(rt, x = x + 1L, z = x))
  expect_identical(got, data.frame(x = 2:4, z = 1:3))
  # The next verb sees what this one made.
  got <- ray_collect(ray_filter(ray_select(rt, x = x + 1L), x > 3L))
  expect_identical(got, data.frame(x = 4L))
})

test_that("a name in another encoding is the same name", {
  latin1 <- "h\xe9"
  Encoding(latin1) <- "latin1"
  df <- data.frame(1:2)
  names(df) <- latin1
  for (name in c(latin1, "h\u00e9")) {
    q <- do.call(ray_select, list(ray_table(df), as.name(name)))
    expect_named(ray_collect(q), "h\u00e9")
  }
})

test_that("a new column can have a name that starts like an argument", {
  rt <- ray_table(data.frame(price = c(1, 2.5)))
  # R matches the start of an argument's name when that comes before `...`.
  for (name in c("r", "rt", "e", "expr", "x")) {
    call <- as.call(list(quote(ray_select), quote(rt), quote(price * 2)))
    names(call) <- c("", "", name)
    want <- structure(data.frame(c(2, 5)), names = name)
    expect_identical(ray_collect(eval(call)), want)
  }
  got <- ray_select(rt, r = price, rt = price * 2, e = -price, x = price > 1)
  want <- data.frame(r = c(1, 2.5), rt = c(2, 5), e = c(-1, -2.5))
  want$x <- c(FALSE, TRUE)
  expect_identical(ray_collect(got), want)
  # The names that are left start with a dot, and need the argument's own.
  got <- ray_select(.rt = rt, .r = price, . = price * 2)
  want <- structure(data.frame(c(1, 2.5), c(2, 5)), names = c(".r", "."))
  expect_identical(ray_collect(got), want)

  rt <- ray_table(data.frame(at = 1:2))
  got <- ray_window_join(
    rt,
    rt,
    NULL,
    "at",
    c(-1, 0),
    x = n(),
    on = n(),
    by = n(),
    window = n()
  )
  same <- ray_window_join(
    .x = rt,
    .y = rt,
    .on = NULL,
    .by_time = "at",
    .window = c(-1, 0),
    .w = n(),
    . = n()
  )
  got <- ray_collect(got)
  expect_named(got, c("at", "x", "on", "by", "window"))
  expect_identical(got$window, 1:2)
  same <- ray_collect(same)
  expect_named(same, c("at", ".w", "."))
  expect_identical(same$.w, 1:2)
})
