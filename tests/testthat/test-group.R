test_that("each aggregate is data.table's, over types, NA and sizes of groups", {
  skip_if_not_installed("data.table")
  skip_if_not_installed("bit64")
  skip_if_not_installed("hms")
  big <- .Machine$integer.max
  start <- as.POSIXct("2026-01-05 09:30:00.123456", tz = "Europe/Lisbon")
  values <- list(
    i = c(3L, -1L, big, big, 0L, 7L),
    ends = c(-big, 0L, big), # the mean of these is all rounding
    x = c(0.1, 1 / 3, NaN, -0, 1e10, -2.5, 5e-324),
    l = c(TRUE, FALSE, FALSE, TRUE),
    s = c("b", "B", "h\u00e9", "longer than twelve bytes", "a"),
    t = c("b", "longer than twelve bytes", "B", "longer than twelve bytez"),
    f = factor(c("lo", "hi", "lo"), levels = c("lo", "mid", "hi")),
    day = as.Date("2026-01-05") + c(3, 0, 1),
    at = start + c(60.5, 0, 1e-6, 7),
    mins = as.difftime(c(1.5, -90, 60, 0), units = "mins"),
    whole_day = .Date(c(20458L, 20455L, 20456L)),
    whole_at = .POSIXct(c(1767605401L, 1767605400L, 1767605407L), "UTC"),
    whole_mins = as.difftime(c(3L, -90L, 60L, 0L), units = "mins"),
    tod = hms::hms(c(3600.5, 0, 60)),
    b = int64(c("9007199254740993", "-5", "9007199254740992"))
  )
  kinds <- c(
    c(i = "number", x = "number", l = "number", s = "text", t = "text"),
    c(ends = "whole", f = "label", day = "day", at = "moment", mins = "span"),
    c(whole_day = "day", whole_at = "moment", whole_mins = "span"),
    c(tod = "time", b = "number")
  )
  df <- in_groups(values)
  expect_groups_like_dt(df, "key", kinds, strings = "t")
  expect_groups_like_dt(df, c("twos", "key"), kinds, strings = c("key", "t"))
  expect_groups_like_dt(df, NULL, kinds, strings = "t")
  expect_groups_like_dt(df[0, ], "key", kinds, strings = "t")
  expect_groups_like_dt(df[0, ], NULL, kinds, strings = "t")
})

# A column of each kind, a key `g` of integers and one row in three missing. The first
# and the last rows of each group are missing in some columns and not in others.
with_gaps <- function(n) {
  pick <- function(x, gap) {
    x <- rep_len(x, n)
    group <- (seq_len(n) - 1L) %% 4L
    turn <- (seq_len(n) - 1L) %/% 4L
    x[(turn + group) %% 3L == gap | turn == gap | n - turn * 4 < 4 * gap] <- NA
    x
  }
  at <- as.POSIXct("2026-01-05 09:30:00.123456", tz = "UTC")
  data.frame(
    g = (seq_len(n) - 1L) %% 4L,
    i = pick(c(3L, -1L, 100L, 0L, 7L), 0L),
    x = pick(c(0.5, -2.25, 1e10, 3), 1L),
    span = pick(as.difftime(c(1.5, -90, 60, 0, 7), units = "mins"), 2L),
    span2 = pick(as.difftime(c(4, 9, -1), units = "secs"), 0L),
    at = pick(at + c(60.5, 0, 7), 1L),
    day = pick(as.Date("2026-01-05") + c(3, 0, 1, 9, 4), 2L),
    l = pick(c(TRUE, FALSE, FALSE, TRUE, TRUE), 1L),
    s = pick(c("b", "B", "longer than twelve bytes"), 0L),
    t = pick(c("b", "longer than twelve bytes", "B"), 2L)
  )
}

test_that("two aggregates are right beside each other, whatever they are (#49)", {
  skip_if_not_installed("data.table")
  kinds <- c(
    c(i = "number", x = "number", span = "span", span2 = "span"),
    c(at = "moment", day = "day", l = "number", s = "text", t = "text")
  )
  df <- with_gaps(48)
  rt <- engine_table(df, "t")
  plan <- aggregate_plan(kinds, na_rm = TRUE)
  # To the engine these two are of a type that another column has.
  ends <- plan$fun %in% c("first", "last")
  plan <- plan[ends | !plan$name %in% c("span2", "l"), ]
  want <- dt_groups(df, "g", plan)
  pairs <- utils::combn(nrow(plan), 2, simplify = FALSE)
  few <- unless_torture(length(pairs), 40)
  pairs <- pairs[unique(round(seq(1, length(pairs), length.out = few)))]
  expect_identical(wrong_queries(rt, "g", plan, pairs, want), character())
  # The engine groups each day of a partitioned table, and then the results.
  dir <- local_store()
  held <- cbind(df[names(df) != "l"], on = as.Date("2026-01-05") + 0:47 %/% 16)
  ray_write_splayed(ray_table(held, strings = "t"), dir, "on")
  end <- vapply(
    pairs,
    function(pair) {
      !"l" %in% plan$name[pair] &&
        all(plan$fun[pair] %in% c("first", "last", "max"))
    },
    NA
  )
  wrong <- wrong_queries(ray_open(dir), "g", plan, pairs[end], want)
  expect_identical(wrong, character())
  # And with what tells whether a value is missing beside them.
  plan <- aggregate_plan(kinds, na_rm = FALSE)
  plan <- plan[plan$fun %in% c("first", "last", "max"), ]
  want <- dt_groups(df, "g", plan)
  pairs <- utils::combn(nrow(plan), 2, simplify = FALSE)
  few <- unless_torture(length(pairs), 20)
  pairs <- pairs[unique(round(seq(1, length(pairs), length.out = few)))]
  expect_identical(wrong_queries(rt, "g", plan, pairs, want), character())
})

test_that("first() and last() on several threads are each their own (#49)", {
  skip_if_not_installed("data.table")
  old <- ray_set_threads(2)
  withr::defer(ray_set_threads(old))
  df <- with_gaps(300000)
  # Missing at one end, in all that a thread takes.
  df$i[1:120000] <- NA
  df$x[180001:300000] <- NA
  kinds <- c(i = "number", x = "number", span = "span", span2 = "span")
  plan <- aggregate_plan(kinds, na_rm = TRUE)
  plan <- plan[plan$fun %in% c("first", "last"), ]
  want <- dt_groups(df, "g", plan)
  rt <- ray_table(df[c("g", names(kinds))])
  # The threads take the rows in no order, so more than once.
  sets <- rep(list(seq_len(nrow(plan)), c(3L, 4L), c(7L, 6L, 5L)), 5)
  expect_identical(wrong_queries(rt, "g", plan, sets, want), character())
})

test_that("every type of key takes every aggregate (#52)", {
  skip_if_not_installed("data.table")
  skip_if_not_installed("bit64")
  kinds <- c(
    c(i = "number", x = "number", span = "span", at = "moment"),
    c(day = "day", s = "text", t = "text", o = "text")
  )
  n <- 24L
  df <- with_gaps(n)[names(kinds)[-8]]
  levels <- c("lo", "mid", "hi")
  df$o <- factor(
    rep_len(c("hi", "lo", NA, "mid", "lo"), n),
    levels,
    ordered = TRUE
  )
  df$two <- rep_len(1:2, n)
  plan <- aggregate_plan(kinds)
  # `na.rm = FALSE` adds only what the other test pairs.
  plan <- plan[plan$na_rm | plan$name == "o", ]
  each <- as.list(seq_len(nrow(plan)))
  text <- function(x) {
    if (is.list(x) || is.complex(x)) format(x) else plain_values(x)
  }
  types <- column_types()
  for (name in unless_torture(names(types), c("character", "secs"))) {
    values <- types[[name]]
    values <- values_at(values, which(!duplicated(text(values))))
    g <- rep_len(seq_len(count_values(values)), n)
    df$key <- values_at(values, g)
    rt <- ray_table(df, strings = "t")
    # data.table has the place of each value for a key, and that of each level.
    held <- function(x) {
      x$key <- match(text(x$key), text(values))
      x
    }
    places <- held(df)
    places$o <- as.integer(places$o)
    for (by in list("key", c("key", "two"), c("two", "key"))) {
      sets <- if (length(by) == 1) each else each[plan$name == "o"]
      want <- dt_groups(places, by, plan)
      of_o <- plan$name == "o"
      want$values[of_o] <- lapply(want$values[of_o], function(i) levels[i])
      wrong <- wrong_queries(rt, by, plan, sets, want, held)
      expect_identical(wrong, character(), label = paste(name, length(by)))
    }
  }
})

test_that("two aggregates of any types are right together, for any key (#66)", {
  withr::local_seed(66)
  n <- 24L
  types <- column_types()
  kinds <- vapply(types, function(x) class(x)[1], "")
  kinds <- c(
    c(logical = "number", integer = "number", numeric = "number"),
    c(zu_int64 = "number", POSIXct = "moment"),
    c(difftime = "span", zutempo_duration = "span", factor = "label")
  )[kinds]
  # The others have an order, and no more: text, dates, times of day and instants.
  kinds[is.na(kinds)] <- "other"
  names(kinds) <- names(types)
  plan <- aggregate_plan(kinds)
  # The mean of these would be cut to a nanosecond.
  plan <- plan[plan$name != "duration" | !plan$fun %in% c("mean", "median"), ]
  plan <- plan[sample(nrow(plan), unless_torture(nrow(plan), 6L)), ]
  df <- lapply(types, function(x) {
    values_at(x, sample(count_values(x), n, replace = TRUE))
  })
  text <- function(x) {
    if (is.list(x) || is.complex(x)) format(x) else plain_values(x)
  }
  # Each aggregate alone, with a number as the key, which data.table has checked. The
  # groups are the same for each type of key.
  alone <- lapply(2:3, function(groups) {
    df$id <- rep_len(seq_len(groups), n)
    rt <- ray_table(structure(df, class = "data.frame", row.names = seq_len(n)))
    lapply(plan$expr, function(expr) {
      got <- ray_collect(do.call(ray_group, list(rt, "id", v = expr)))
      text(got$v)[order(got$id)]
    })
  })
  for (name in unless_torture(names(types), c("character", "secs"))) {
    values <- types[[name]]
    values <- values_at(values, which(!duplicated(text(values))))
    # The last one is NA for most types.
    groups <- min(count_values(values), 3L)
    values <- values_at(values, c(count_values(values), seq_len(groups - 1L)))
    df$key <- values_at(values, rep_len(seq_len(groups), n))
    rt <- ray_table(structure(df, class = "data.frame", row.names = seq_len(n)))
    # Another pairing for each key, in which each aggregate comes once.
    order <- sample(nrow(plan))
    for (i in seq_len(nrow(plan) %/% 2L)) {
      pair <- order[c(2L * i - 1L, 2L * i)]
      exprs <- setNames(plan$expr[pair], c("a", "b"))
      got <- tryCatch(
        ray_collect(do.call(ray_group, c(list(rt, "key"), exprs))),
        zuray_error = conditionMessage
      )
      label <- paste(c(name, vapply(exprs, deparse, "")), collapse = ", ")
      if (is.character(got)) {
        fail(paste0(label, ": ", got))
        next
      }
      at <- match(text(values), text(got$key))
      got <- lapply(unname(got[c("a", "b")]), function(x) text(x)[at])
      want <- alone[[groups - 1L]][pair]
      same <- unlist(Map(like_answer, got, want, plan$fun[pair]))
      expect_identical(same, c(TRUE, TRUE), label = label)
    }
  }
})

test_that("many groups of many rows, on more than one thread, are data.table's", {
  skip_if_not_installed("data.table")
  skip_if_not_installed("bit64")
  withr::local_seed(5)
  n <- 150000
  some <- function(x) sample(c(x, NA), n, replace = TRUE)
  df <- data.frame(
    g = some(1:200),
    h = some(c("a", "b")),
    i = some(-9:9),
    x = some(rnorm(50)),
    s = some(c("p", "q", "longer than twelve bytes"))
  )
  kinds <- c(i = "number", x = "number", s = "text")
  expect_groups_like_dt(df, "g", kinds)
  expect_groups_like_dt(df, c("h", "g"), kinds, strings = "s")
})

test_that("an integer sum is 64-bit, and one too large for that is NA", {
  skip_if_not_installed("zuint")
  sum_of <- function(...) {
    rt <- ray_table(one_column(zuint::int64(c(...))))
    q <- ray_group(rt, NULL, a = sum(x), b = sum(x, na.rm = TRUE))
    vapply(ray_collect(q), as.character, "")
  }
  most <- "9223372036854775807"
  half <- "4611686018427387904"
  expect_identical(sum_of(most, "0"), c(a = most, b = most))
  expect_identical(sum_of("9223372036854775806", "1"), c(a = most, b = most))
  expect_identical(sum_of(most, "1"), c(a = NA_character_, b = NA))
  expect_identical(sum_of(half, half), c(a = NA_character_, b = NA))
  low <- paste0("-", most)
  expect_identical(sum_of(low, "0"), c(a = low, b = low))
  # -2^63 is NA in the engine and in zuint.
  expect_identical(sum_of(low, "-1"), c(a = NA_character_, b = NA))
  expect_identical(sum_of(low, "-2"), c(a = NA_character_, b = NA))
  # More than once around.
  around <- rep(half, 4)
  expect_identical(sum_of(around), c(a = NA_character_, b = NA))
  expect_identical(sum_of(around, around), c(a = NA_character_, b = NA))
  # Too large on the way, but not at the end.
  expect_identical(sum_of(most, most, low, low), c(a = "0", b = "0"))
  expect_identical(sum_of(half, NA), c(a = NA, b = half))
  # As doubles these add up to 1000 less.
  odd <- rep("9007199254740993", 1000)
  total <- "9007199254740993000"
  expect_identical(sum_of(odd), c(a = total, b = total))

  days <- as.difftime(c(60000, 60000), units = "days")
  q <- ray_group(ray_table(one_column(days)), NULL, s = sum(x), m = mean(x))
  got <- ray_collect(q)
  expect_identical(got$s, as.difftime(NA_real_, units = "days"))
  expect_equal(got$m, as.difftime(60000, units = "days"), tolerance = 1e-9)
})

test_that("a number of rows is an integer, or NA if that is too small", {
  # No table can be made with so many rows.
  counts <- "[0 2147483646 2147483647 2147483648 4294967297]"
  got <- ray_eval(
    rayfall_text(as_count("counts"))$text,
    counts = ray_eval(counts)
  )
  expect_identical(got, c(0L, 2147483646L, 2147483647L, NA, NA))
})

test_that("an expression can combine aggregates, keys and values from R", {
  df <- in_groups(list(
    i = c(3L, -1L, 0L, 7L),
    x = c(0.1, 1 / 3, 1e10, -2.5, 4),
    l = c(TRUE, FALSE, NA)
  ))
  limit <- 2
  third <- 1 / 3
  exprs <- expression(
    max(x) - min(x),
    sum(x * i) / sum(i),
    sum(x > limit) / n(),
    mean(is.na(x)),
    sum(is.na(l)),
    sum(l & x > 0, na.rm = TRUE),
    mean(!l, na.rm = TRUE),
    max(i, na.rm = TRUE) > limit & !is.na(first(x)),
    last(x) %in% c(4, NA),
    is.na(sd(x)),
    -max(i) %% 3L,
    min(x + third, na.rm = TRUE),
    first(x == third),
    last(l & NA),
    sum(x == NA),
    sum(x == NA, na.rm = TRUE),
    mean(x %in% NULL),
    sum(!x %in% NULL),
    sum((!x %in% NULL) + 1L),
    key == "some" | n() == 1L,
    key != "one",
    first(twos) * n(),
    first(key) == key
  )
  names(exprs) <- sprintf("e%d", seq_along(exprs))
  env <- environment()
  oracle <- c(
    oracle_operators,
    list(
      first = function(x) x[1],
      last = function(x) x[length(x)]
    )
  )
  for (by in list("key", c("key", "twos"))) {
    q <- do.call(ray_group, c(list(engine_table(df), by), as.list(exprs)))
    got <- ray_collect(do.call(ray_arrange, c(list(q), lapply(by, as.name))))
    groups <- unique(df[by])
    groups <- groups[
      do.call(order, c(unname(groups), method = "radix")),
      ,
      drop = FALSE
    ]
    want <- lapply(seq_len(nrow(groups)), function(at) {
      same <- Map(function(x, y) x %in% y, df[by], groups[at, , drop = FALSE])
      rows <- df[Reduce(`&`, same), ]
      steps <- list2env(oracle, parent = env)
      steps$n <- function() nrow(rows)
      for (name in by) {
        rows[[name]] <- rows[[name]][1]
      }
      answers <- lapply(exprs, function(expr) {
        suppressWarnings(eval(expr, rows, steps))[1]
      })
      as.data.frame(answers)
    })
    want <- do.call(rbind, want)
    expect_identical(lapply(got[by], as.vector), lapply(groups, as.vector))
    for (name in names(exprs)) {
      label <- deparse(exprs[[name]])
      x <- plain_values(want[[name]])
      answer <- plain_values(got[[name]])
      if (inherits(got[[name]], "integer64")) {
        answer <- as.double(answer)
      }
      if (any(all.names(exprs[[name]]) %in% c("sum", "mean"))) {
        expect_equal(answer, x, tolerance = 1e-9, label = label)
      } else {
        expect_identical(answer, x, label = label)
      }
    }
    logical <- vapply(want, is.logical, NA)
    expect_true(all(vapply(got[names(want)[logical]], is.logical, NA)))
  }
})

test_that("a key, and the values that an aggregate picks, keep their R type", {
  types <- column_types()
  for (name in names(types)) {
    df <- one_column(types[[name]])
    df$row <- seq_len(nrow(df))
    df$g <- as.integer(is.na(df$x))
    rt <- ray_table(df)
    factors <- is.factor(df$x)
    collect <- function(q) as.data.frame(q, stringsAsFactors = factors)
    whole <- collect(ray_arrange(rt, row))$x
    # Tested in test-arrange.R.
    sorted <- collect(ray_arrange(rt, x))$x

    keys <- collect(ray_arrange(ray_group(rt, "x", row = min(row)), row))
    seen <- !duplicated(as.character(df$x))
    expect_identical(keys$x, whole[seen], label = paste("the key", name))
    keys <- collect(ray_arrange(ray_group(rt, "x"), x))
    seen <- !duplicated(as.character(sorted))
    expect_identical(keys, one_column(sorted[seen]), label = name)

    ends <- ray_group(rt, "g", a = first(x), b = last(x)) |> ray_arrange(g)
    ends <- collect(ends)
    rows <- split(df$row, df$g)
    first <- vapply(rows, min, 1L)
    expect_identical(ends$a, whole[first], label = paste("the first", name))
    last <- vapply(rows, max, 1L)
    expect_identical(ends$b, whole[last], label = paste("the last", name))

    if (is.logical(df$x) || is.factor(df$x) && !is.ordered(df$x)) {
      next # an integer, and refused
    }
    q <- ray_group(rt, "g", a = min(x), b = max(x)) |> ray_arrange(g)
    known <- sum(!is.na(df$x))
    n <- length(sorted)
    has_na <- if (known < n) n
    least <- sorted[c(1L, has_na)]
    expect_identical(collect(q)$a, least, label = paste("the least", name))
    most <- sorted[c(known, has_na)]
    expect_identical(collect(q)$b, most, label = paste("the most", name))
  }
})

test_that("an aggregate of a time that R has as an integer keeps its fraction (#45)", {
  for (time in integer_times()) {
    stored <- list(time$x, as_doubles(time$x))
    for (x in unless_torture(stored, stored[1])) {
      df <- one_column(x)
      df$i <- seq_along(x)
      df$g <- rep(1:3, each = 2)
      rt <- ray_table(df)
      plan <- expand.grid(
        fun = time$funs,
        na_rm = c(FALSE, TRUE),
        stringsAsFactors = FALSE
      )
      exprs <- Map(
        function(fun, na_rm) call(fun, quote(x), na.rm = na_rm),
        plan$fun,
        plan$na_rm
      )
      names(exprs) <- sprintf("e%d", seq_along(exprs))
      # The rows of each group, and those of each window: a row and the one before.
      groups <- split(df$i, df$g)
      windows <- lapply(df$i, function(i) max(1L, i - 1L):i)
      got <- list(
        group = do.call(ray_group, c(list(rt, "g"), exprs)) |> ray_arrange(g),
        one = do.call(ray_group, c(list(rt, NULL), exprs)),
        window = do.call(
          ray_window_join,
          c(list(rt, rt, NULL, "i", c(-1L, 0L)), exprs[plan$fun != "median"])
        )
      )
      rows <- list(group = groups, one = list(df$i), window = windows)
      for (how in names(got)) {
        answer <- ray_collect(got[[how]])
        for (j in intersect(
          seq_along(exprs),
          match(names(answer), names(exprs))
        )) {
          want <- lapply(rows[[how]], function(i) {
            y <- x[i]
            attributes(y) <- attributes(x)
            time_aggregate(plan$fun[j], y, plan$na_rm[j])
          })
          value <- answer[[names(exprs)[j]]]
          label <- paste(class(x)[1], typeof(x), deparse(exprs[[j]]), how)
          expect_identical(attributes(value), attributes(x), label = label)
          expect_equal(
            as.double(unclass(value)),
            unlist(
              lapply(want, function(x) as.double(unclass(x))),
              FALSE,
              FALSE
            ),
            tolerance = 1e-15,
            label = label
          )
          # One of the values that went in is as it went in.
          if (plan$fun[j] %in% c("min", "max", "first", "last")) {
            expect_type(value, typeof(x))
          }
        }
      }
    }
  }
})

test_that("text that is not in symbols is right beside any other aggregate", {
  # The engine answers some of these group by group, and text was then wrong.
  words <- c("b", "longer than twelve bytes", "B", "longer than twelve bytez")
  df <- data.frame(g = c(1L, 1L, 2L, 2L), h = c("p", "q", "p", "p"), s = words)
  df$i <- c(1L, 2L, 3L, 5L)
  q <- ray_group(
    ray_table(df, strings = "s"),
    c("g", "h"),
    least = min(s),
    most = max(s, na.rm = TRUE),
    middle = median(i),
    product = sum(i * i),
    odd = sum(i %% 2L == 1L)
  )
  got <- ray_collect(ray_arrange(q, g, h))
  expect_identical(got$least, words[1:3])
  expect_identical(got$most, words[c(1, 2, 4)])
  expect_identical(got$middle, c(1, 2, 4))
  expect_identical(as.character(got$product), c("1", "4", "34"))
  expect_identical(got$odd, c(1L, 0L, 2L))
})

test_that("a condition that is the same for all rows is counted for each", {
  rt <- ray_table(data.frame(g = c(1L, 1L, 2L), x = 1:3))
  counts <- function(rt, by) {
    q <- ray_group(
      rt,
      by,
      all = sum(!x %in% NULL),
      twice = sum((!x %in% NULL) + 1L),
      none = sum(x == NA, na.rm = TRUE),
      unknown = sum(is.na(x == NA)),
      first = first(!x %in% NULL),
      share = mean(!x %in% NULL)
    )
    got <- ray_collect(q)
    lapply(got, function(x) {
      if (is.logical(x)) x else as.double(as.character(x))
    })
  }
  got <- counts(rt, NULL)
  want <- list(
    all = 3,
    twice = 6,
    none = 0,
    unknown = 3,
    first = TRUE,
    share = 1
  )
  expect_identical(got, want)
  want <- list(
    all = 0,
    twice = 0,
    none = 0,
    unknown = 0,
    first = NA,
    share = NA_real_
  )
  expect_identical(counts(ray_filter(rt, x > 3L), NULL), want)
  got <- counts(rt, "g")
  expect_setequal(got$all, c(1, 2))
  expect_identical(got$twice, 2 * got$all)
  expect_identical(got$unknown, got$all)
  expect_length(counts(ray_filter(rt, x > 3L), "g")$all, 0)
})

test_that("a group's name is a value, and NA is one", {
  skip_if_not_installed("data.table")
  df <- data.frame(
    s = c("a", NA, "a", NA, "b"),
    x = c(0, -0, NA, NaN, 0),
    f = factor(c("b", NA, "b", NA, "a"), levels = c("b", "unused", "a")),
    l = c(TRUE, NA, FALSE, NA, TRUE),
    n = 1:5
  )
  rt <- engine_table(df)
  sizes <- function(by) {
    q <- ray_group(rt, by, rows = n(), first = min(n))
    ray_collect(ray_arrange(q, first))
  }
  got <- sizes("s")
  expect_identical(got$s, c("a", NA, "b"))
  expect_identical(got$rows, c(2L, 2L, 1L))
  # 0 and -0 are one group, and NaN is the engine's NA.
  expect_identical(sizes("x")$rows, c(3L, 2L))
  got <- sizes("f")
  expect_identical(got$f, c("b", NA, "a"))
  got <- sizes("l")
  expect_identical(got$l, c(TRUE, NA, FALSE))
  expect_identical(got$rows, c(2L, 2L, 1L))
  by_level <- ray_group(rt, "f") |> ray_arrange(f) |> ray_collect()
  expect_identical(by_level, data.frame(f = c("b", "a", NA)))
  # The columns of `.by` in the order given, and a column can be aggregated too.
  got <- ray_group(rt, c("l", "s"), s2 = first(s), n = sum(n)) |> ray_collect()
  expect_named(got, c("l", "s", "s2", "n"))
  expect_identical(got$s2, got$s)
})

test_that("a group's rows are those that the verbs before it left", {
  df <- data.frame(g = c("a", "b", "a", "b", "c"), i = c(5L, 4L, 3L, 2L, 1L))
  rt <- ray_table(df)
  q <- ray_filter(rt, i < 5L) |>
    ray_group("g", total = sum(i), first = first(i)) |>
    ray_filter(total > 1L) |>
    ray_select(g, first, twice = total * 2L) |>
    ray_arrange(desc(g))
  want <- data.frame(
    g = c("b", "a"),
    first = c(4L, 3L),
    twice = int64(c(12, 6))
  )
  expect_identical(ray_collect(q), want)

  # In the order of the rows, whichever that is.
  sorted <- ray_arrange(rt, i)
  q <- ray_group(sorted, "g", low = first(i), high = last(i)) |> ray_arrange(g)
  want <- data.frame(
    g = c("a", "b", "c"),
    low = c(3L, 2L, 1L),
    high = c(5L, 4L, 1L)
  )
  expect_identical(ray_collect(q), want)

  # Groups of groups, and names that the queries use inside.
  q <- ray_select(rt, a1 = g, c1 = i %% 2L, k1 = i) |>
    ray_group(c("c1", "a1"), a2 = max(k1)) |>
    ray_group("c1", a1 = n(), c2 = sum(a2)) |>
    ray_arrange(c1)
  want <- data.frame(c1 = 0:1, a1 = c(1L, 2L), c2 = int64(c(4, 6)))
  expect_identical(ray_collect(q), want)
})

test_that("an aggregate that has no meaning is an error that says so", {
  df <- data.frame(
    i = 1:2,
    s = c("a", "b"),
    f = factor(c("a", "b")),
    day = as.Date("2026-01-05"),
    at = as.POSIXct("2026-01-05", tz = "UTC")
  )
  rt <- ray_table(df)
  x <- 1:3
  flag <- NA
  expect_snapshot(error = TRUE, {
    ray_group(rt, "s", a = sum(s))
    ray_group(rt, "s", a = mean(day))
    ray_group(rt, "s", a = sd(at))
    ray_group(rt, "s", a = max(f))
    ray_group(rt, "s", a = i)
    ray_group(rt, "s", a = sum(i) + i)
    ray_group(rt, "s", a = sum(max(i)))
    ray_group(rt, "s", a = sum(x))
    ray_group(rt, "s", a = sum(i, i))
    ray_group(rt, "s", a = sum(i, na.rm = flag))
    ray_group(rt, "s", a = sum(i, digits = 3))
    ray_group(rt, "s", a = n(i))
    ray_group(rt, "s", a = quantile(i))
    ray_group(rt, "s", a = sum())
    ray_group(rt, "s", a = sum(i, ))
    ray_group(rt, "s", sum(i))
    ray_group(rt, "s", s = n())
    ray_group(rt, "z", n = n())
    ray_group(rt, c("s", "s"), n = n())
    ray_group(rt, c(a = "s"), n = n())
    ray_group(rt, s, n = n())
    ray_group(rt, character(), n = n())
    ray_group(rt, NA_character_, n = n())
    ray_group(rt, n = n())
    ray_group(rt, NULL)
    ray_group(df, "s")
    ray_filter(rt, i > mean(i))
  })
  expect_error(ray_group(rt, "s", a = sum(s)), class = "zuray_argument_error")
  expect_error(ray_group(rt, "s", a = i), class = "zuray_argument_error")
  expect_error(ray_group(rt, "s", s = n()), class = "zuray_argument_error")
  expect_error(ray_group(rt, "z", n = n()), class = "zuray_argument_error")
  expect_error(ray_group(rt, NULL), class = "zuray_argument_error")
})

test_that("zutempo's times are aggregated to the nanosecond, where R can", {
  skip_without_zutempo()
  text <- c("2026-01-05T09:30:00.000000001Z", "2026-01-05T09:30:00.000000003Z")
  df <- data.frame(g = c(1L, 1L, 2L))
  df$at <- zutempo::instant(c(text[2], text[1], NA))
  df$span <- zutempo::duration(c("PT1H0.000000001S", "PT0.000000001S", NA))
  rt <- ray_table(df)
  q <- ray_group(
    rt,
    "g",
    least = min(at),
    last = last(at),
    total = sum(span),
    known = sum(span, na.rm = TRUE)
  )
  got <- ray_collect(ray_arrange(q, g))
  expect_identical(as.character(got$least), c(text[1], NA))
  expect_identical(as.character(got$last), c(text[1], NA))
  expect_identical(as.character(got$total), c("PT1H0.000000002S", NA))
  expect_identical(as.character(got$known), c("PT1H0.000000002S", "PT0S"))
  refused <- function(...) {
    expect_error(ray_group(rt, "g", ...), class = "zuray_argument_error")
  }
  refused(a = mean(at))
  refused(a = median(span))
  refused(a = sd(span))
  refused(a = sum(at))
})
