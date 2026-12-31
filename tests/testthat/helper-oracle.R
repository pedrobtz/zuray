# The oracle for the verbs is base R on the same data.

# `n`, or `few` while gctorture() is on (.github/workflows/gctorture.yaml): for the
# number of rows or values where more of them take the same way through the package's C.
unless_torture <- function(n, few) {
  step <- gctorture2(0)
  gctorture2(step)
  if (step > 0) few else n
}

# A table of the engine's with the values of `df`. A logical column with NA goes
# in as an integer and is made a logical by a query, for the engine has no other
# way to hold one.
engine_table <- function(df, strings = NULL) {
  nullable <- vapply(df, function(x) is.logical(x) && anyNA(x), NA)
  held <- df
  held[nullable] <- lapply(df[nullable], as.integer)
  rt <- ray_table(held, strings = strings)
  if (!any(nullable)) {
    return(rt)
  }
  exprs <- lapply(names(df), function(name) {
    if (nullable[[name]]) bquote(.(as.name(name)) == 1L) else as.name(name)
  })
  do.call(ray_select, c(list(rt), setNames(exprs, names(df))))
}

# `x %/% y` and `x %% y` of doubles, without rounding on the way. R's own go
# through `long double`, so with R on x86_64, on arm64 or built without that type
# the last digits differ, and even `1 %/% 0.1` does.
exact_division <- function(x, y) {
  size <- max(length(x), length(y)) * (length(x) > 0 && length(y) > 0)
  x <- rep_len(as.double(x), size)
  y <- rep_len(as.double(y), size)
  valid <- is.finite(x) & is.finite(y) & y != 0
  rest <- ifelse(valid, abs(x), NA)
  by <- ifelse(valid, abs(y), NA)
  times <- ifelse(valid, 0, NA)
  # The largest `by * 2^k` that fits is taken off, which is exact.
  while (length(at <- which(rest >= by))) {
    k <- 2^floor(log2(rest[at] / by[at]))
    k <- ifelse(by[at] * k > rest[at], k / 2, k)
    k <- ifelse(by[at] * k * 2 <= rest[at], k * 2, k)
    rest[at] <- rest[at] - by[at] * k
    times[at] <- times[at] + k
  }
  # Down, not toward zero. A remainder that rounds to `y` itself is 0.
  below <- which((x < 0) != (y < 0) & rest > 0)
  rest[below] <- by[below] - rest[below]
  rest[which(rest == by)] <- 0
  times[below] <- times[below] + 1
  sign <- ifelse((x < 0) != (y < 0), -1, 1)
  # Adding 0 makes 0 of -0.
  list(rest = rest * ifelse(y < 0, -1, 1) + 0, times = times * sign + 0)
}

# The operators of base R as the engine has them. It has no infinite numbers and
# one missing value, so an infinite result of any step is NA, and so is NaN.
engine_operators <- function() {
  finite <- function(f) {
    function(...) {
      x <- f(...)
      if (is.double(x) && !is.object(x)) {
        x[!is.finite(x)] <- NA
      }
      x
    }
  }
  divide <- function(f, part) {
    force(f) # it is replaced below
    function(x, y) {
      plain <- !is.object(x) && !is.object(y)
      if (plain && (is.double(x) || is.double(y))) {
        exact_division(x, y)[[part]]
      } else {
        f(x, y)
      }
    }
  }
  names <- c("+", "-", "*", "/", "^", "%%", "%/%")
  steps <- lapply(setNames(nm = names), function(f) finite(get(f)))
  steps$`%%` <- divide(steps$`%%`, "rest")
  steps$`%/%` <- divide(steps$`%/%`, "times")
  # R tells NaN from NA. And it compares an hms as text, with as many decimals as
  # the longest in each vector has.
  steps$`%in%` <- function(x, table) {
    if (inherits(x, "hms") || !is.object(x) && is.double(c(x[0], table))) {
      x <- as.numeric(x)
      x[is.na(x)] <- NA
      table <- as.numeric(table)
      table[is.na(table)] <- NA
    }
    x %in% table
  }
  steps
}

# Made once, for R compiles a function anew each time it is made.
oracle_operators <- engine_operators()

# What base R gives for an expression.
base_answer <- function(expr, df, env = parent.frame()) {
  steps <- list2env(oracle_operators, parent = env)
  suppressWarnings(eval(expr, df, steps))
}

# Each expression in the engine, as a new column and, if it is a condition, as a
# filter, against base R. `digits` is for `^`, whose last digit can differ. One
# expectation for all of them, unless one fails: there are thousands.
expect_like_r <- function(
  exprs,
  df,
  strings = NULL,
  digits = FALSE,
  env = parent.frame()
) {
  df$row <- seq_len(nrow(df))
  rt <- engine_table(df, strings)
  names(exprs) <- sprintf("e%d", seq_along(exprs))
  got <- do.call(ray_select, c(list(rt), exprs), envir = env)
  got <- as.list(ray_collect(got))
  want <- lapply(exprs, function(expr) {
    x <- base_answer(expr, df, env)
    if (is.double(x) && !is.object(x)) {
      x[is.na(x)] <- NA
    }
    if (length(x) == 1) rep(x, nrow(df)) else x
  })
  # To identical() the bits of many 64-bit integers are one NaN.
  digits_of <- function(x) if (inherits(x, "integer64")) as.character(x) else x
  got <- lapply(got, digits_of)
  want <- lapply(want, digits_of)
  for (name in names(exprs)[vapply(want, is.logical, NA)]) {
    kept <- do.call(ray_filter, list(rt, exprs[[name]]), envir = env)
    filter <- paste(name, "as a filter")
    exprs[[filter]] <- exprs[[name]]
    got[[filter]] <- ray_collect(kept)$row
    want[[filter]] <- which(want[[name]])
  }
  if (digits) {
    for (name in names(want)) {
      near <- abs(got[[name]] - want[[name]]) <=
        4 * .Machine$double.eps * abs(want[[name]])
      got[[name]][which(near)] <- want[[name]][which(near)]
    }
  }
  # With the sign of a zero.
  same <- function(x, y) identical(x, y, num.eq = FALSE)
  if (same(got, want)) {
    return(testthat::succeed())
  }
  for (name in names(want)[!mapply(same, got, want)]) {
    label <- paste(deparse(exprs[[name]]), collapse = " ")
    label <- sprintf("%s (%s)", label, name)
    testthat::expect_identical(got[[name]], want[[name]], label = label)
    testthat::fail(paste(label, "differs, if only in the sign of a zero"))
  }
}

# Values of each kind that a translation is likely to get wrong, NA among them.
edge_values <- function() {
  max <- .Machine$integer.max
  values <- list(
    logical = c(TRUE, FALSE, NA),
    integer = c(NA, 0L, 1L, -1L, 2L, 7L, -7L, 46341L, max, max - 1L, -max),
    double = c(NA, NaN, 0, -0, 1, -1, 2.5, -2.5, 7, 0.1, 1e10, -2147483648),
    character = c(
      c("a", "B", "b", "ab", "h\u00e9", "\u20ac", " ", NA),
      # The engine keeps a string of over twelve bytes in another place.
      c("twelve bytes", "twelve bytes+", "twelve bytes,")
    ),
    factor = factor(c("lo", "hi", NA), levels = c("lo", "mid", "hi")),
    Date = .Date(c(-1, 0, 10957, 20458, NA)),
    POSIXct = .POSIXct(c(-1.5, 0, 951782400.25, 1767605401, NA), tz = "UTC"),
    difftime = as.difftime(c(-90, 0, 0.5, 60, NA), units = "mins")
  )
  if (has_package("hms")) {
    values$hms <- hms::hms(c(-1.5, 0, 45296.789, NA))
  }
  if (has_package("zuint")) {
    text <- c(NA, "0", "1", "-1", "2", "7", "-7", "3037000500", "4294967296")
    text <- c(text, "9223372036854775807", "-9223372036854775807")
    values$int64 <- zuint::int64(text)
  }
  values
}

# Names that mean something to Rayfall, to R or to zuray's own queries.
odd_names <- function() {
  c(
    c("by", "where", "sum", "Sepal.Length", "from", "select", "asc", "desc"),
    c("c1", "c2", "t", "v", "v1", "v_1", "k1", "x", "y", "if", "TRUE", "NA"),
    c(
      "a b",
      " ",
      "h\u00e9",
      "'sym",
      "\"",
      "\\",
      "(",
      "nil?",
      ";",
      "a\nb",
      "1i"
    ),
    c("names", "I32", "count", "`", "set", "fn", "}")
  )
}

# Every pair of the values of `x` and `y`, as columns.
all_pairs <- function(x, y) {
  at <- expand.grid(x = seq_along(x), y = seq_along(y))
  structure(
    list(x = x[at$x], y = y[at$y]),
    class = "data.frame",
    row.names = .set_row_names(nrow(at))
  )
}

# `x op y` for two columns, also without rows, and for a column and each value of
# the other.
expect_pairs_like_r <- function(ops, x, y, ...) {
  calls <- function(xs, ys) {
    unlist(lapply(ops, function(op) Map(call, op, xs, ys)), use.names = FALSE)
  }
  df <- all_pairs(x, y)
  expect_like_r(calls(list(quote(x)), list(quote(y))), df, ...)
  expect_like_r(calls(list(quote(x)), list(quote(y))), df[0, ], ...)
  one_by_one <- function(x) {
    lapply(seq_len(unless_torture(length(x), 3)), function(i) x[i])
  }
  rows <- seq_along(x)
  expect_like_r(calls(list(quote(x)), one_by_one(y)), df[rows, ], ...)
  rows <- (seq_along(y) - 1) * length(x) + 1
  expect_like_r(calls(one_by_one(x), list(quote(y))), df[rows, ], ...)
}

comparisons <- function() c("==", "!=", "<", "<=", ">", ">=")

# A random expression on the columns `i` and `j` (integer), `x` and `y` (double),
# `l` and `m` (logical) and `s` (text). `^` is in it only as a square, for the
# last digit of another power can grow into a large difference.
random_expr <- function(kind, depth) {
  one_of <- function(...) sample(list(...), 1)[[1]]
  part <- function(kind) random_expr(kind, depth - 1)
  if (kind == "number" && depth == 0) {
    column <- as.name(sample(c("i", "j", "x", "y", "l"), 1))
    return(one_of(column, column, 2L, -3L, 0.5, 10, NA_integer_, TRUE))
  }
  if (kind == "logical" && depth == 0) {
    return(one_of(
      quote(l),
      quote(m),
      quote(is.na(x)),
      quote(is.na(s)),
      quote(s == "a"),
      quote(s != "b"),
      quote(s < "b"),
      quote("B" <= s),
      quote(s %in% c("a", NA)),
      quote(!s %in% "b"),
      quote(i %in% c(1L, 7L, NA)),
      quote(x %in% c(0, 3)),
      NA
    ))
  }
  if (kind == "number") {
    op <- one_of("+", "-", "*", "/", "%%", "%/%", "minus", "square", "leaf")
    expr <- switch(
      op,
      minus = call("-", part("number")),
      square = call("^", part("number"), 2),
      leaf = random_expr("number", 0),
      call(op, part("number"), part("number"))
    )
    # R computes what has no column, and an infinite value is refused.
    return(if (length(all.vars(expr))) expr else quote(j))
  }
  op <- one_of("&", "|", "!", "is.na", "compare", "compare", "leaf")
  switch(
    op,
    "!" = call("!", part("logical")),
    is.na = call("is.na", part(one_of("number", "logical"))),
    compare = call(
      sample(comparisons(), 1),
      part("number"),
      part("number")
    ),
    leaf = random_expr("logical", 0),
    call(op, part("logical"), part("logical"))
  )
}

# What `ray_explain()` says, run as its reader would run it.
run_explained <- function(q, ...) {
  text <- ray_explain(q)
  lines <- strsplit(text, "\n", fixed = TRUE)[[1]]
  bound <- regmatches(lines, regexec("^; (v[0-9]+) = (.*)$", lines))
  bound <- Filter(length, bound)
  values <- lapply(bound, function(x) eval(parse(text = x[3])))
  names(values) <- vapply(bound, `[`, "", 2)
  do.call(ray_eval, c(list(text), list(...), values))
}

# The aggregates that the columns of each kind take.
kind_aggregates <- function(kind) {
  any <- c("min", "max", "first", "last")
  of_numbers <- c("sum", "mean", "median", "sd", "var")
  switch(
    kind,
    number = c(any, of_numbers),
    span = c(any, "sum", "mean", "median"),
    moment = c(any, "mean", "median"),
    label = c("first", "last"),
    any
  )
}

# A column's values as they can be compared with data.table's: without a class, a
# 64-bit integer as its digits, and NA for what the engine has no other value for.
plain_values <- function(x) {
  if (is.factor(x) || inherits(x, "integer64")) {
    return(as.character(x))
  }
  if (is.character(x)) {
    return(x)
  }
  x <- as.numeric(unclass(x))
  x[!is.finite(x)] <- NA
  x
}

# `dt[, j, by = by]`. From a package that does not import it, data.table takes that
# for the `[` of a data frame, so it is evaluated outside of one.
by_groups <- function(dt, j, by) {
  env <- list2env(list(dt = dt, by = by), parent = globalenv())
  suppressWarnings(eval(bquote(dt[, .(j), by = by]), env))
}

# Groups of the rows of `values`, by name: all of the values, all NA, some NA, one
# row, one row that is NA, and one whose key is NA.
in_groups <- function(values) {
  sizes <- c(all = 8, none = 3, some = 6, one = 1, na = 1)
  key <- c(rep(names(sizes), sizes), NA, NA)
  key <- key[order(rep_len(1:5, length(key)), method = "radix")]
  columns <- lapply(values, function(x) {
    x <- rep_len(x, length(key))
    x[which(key %in% c("none", "na"))] <- NA
    x[which(key %in% "some")[c(1, 4, 6)]] <- NA
    x
  })
  data.frame(key = key, twos = rep_len(c(2L, NA, 1L), length(key)), columns)
}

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

# An aggregate of the column `name`, whose values are `held`, as data.table is to
# compute it: from 64-bit integers where the engine's is, and NA where bit64 has
# none.
dt_aggregate <- function(fun, name, held, na_rm) {
  x <- as.name(name)
  if (fun == "sum" && is.integer(held) && !is.object(held)) {
    x <- bquote(bit64::as.integer64(.(x)))
  } else if (!fun %in% c("sum", "min", "max", "first", "last")) {
    if (!is.double(held) || bit64::is.integer64(held)) {
      x <- call("as.double", x)
    }
  }
  if (fun == "first") {
    if (na_rm) bquote(.(x)[!is.na(.(x))][1L]) else bquote(.(x)[1L])
  } else if (fun == "last") {
    if (na_rm) {
      bquote(rev(.(x)[!is.na(.(x))])[1L])
    } else {
      bquote(.(x)[max(.N, 1L)])
    }
  } else if (fun %in% c("min", "max")) {
    # Of no values R gives an infinite number, and bit64 its largest or least integer.
    if (is.logical(held)) {
      x <- call("as.integer", x)
    }
    bquote(
      if (all(is.na(.(x)))) {
        .(x)[NA_integer_][1L]
      } else {
        .(call(fun, x, na.rm = na_rm))
      }
    )
  } else {
    call(fun, x, na.rm = na_rm)
  }
}

# Every aggregate that the columns in `kinds` take: a data frame with the `name` of the
# column, `fun` and `na_rm`, and in `expr` the call. `kinds` has the kind of each column.
aggregate_plan <- function(kinds, na_rm = c(FALSE, TRUE)) {
  plan <- expand.grid(
    name = names(kinds),
    fun = kind_aggregates("number"),
    na_rm = na_rm,
    stringsAsFactors = FALSE
  )
  takes <- lapply(kinds, kind_aggregates)
  plan <- plan[mapply(function(x, f) f %in% takes[[x]], plan$name, plan$fun), ]
  plan$expr <- lapply(seq_len(nrow(plan)), function(i) {
    call(plan$fun[i], as.name(plan$name[i]), na.rm = plan$na_rm[i])
  })
  plan
}

# The keys of each row as one text.
group_text <- function(x, by) {
  parts <- lapply(by, function(name) plain_values(x[[name]]))
  do.call(paste, c(parts, sep = "\r"))
}

# What data.table gives for each row of `plan`, on the groups of `by`: `values`, and
# the `key` and number of `rows` of each group.
dt_groups <- function(df, by, plan) {
  dt <- data.table::as.data.table(df)
  # data.table sums an integer as one, and does not know zuint's class.
  wide <- names(dt)[vapply(dt, inherits, NA, what = "zu_int64")]
  for (name in wide) {
    text <- as.character(dt[[name]])
    data.table::set(dt, j = name, value = bit64::as.integer64(text))
  }
  sizes <- by_groups(dt, quote(list(rows = .N)), by)
  values <- lapply(seq_len(nrow(plan)), function(i) {
    held <- dt[[plan$name[i]]]
    expr <- dt_aggregate(plan$fun[i], plan$name[i], held, plan$na_rm[i])
    if (nrow(df) == 0 && is.null(by)) {
      # data.table gives no row for no rows, and R's functions give one value.
      .N <- 0L
      return(plain_values(suppressWarnings(eval(expr, dt))))
    }
    plain_values(by_groups(dt, bquote(list(v = .(expr))), by)$v)
  })
  key <- if (!is.null(by)) group_text(sizes, by)
  list(values = values, key = key, rows = sizes$rows)
}

# Whether `got` is `want`, the answer to `fun`. Only sums, means and deviations have a
# tolerance (relative, `1e-9`): R's own differ by platform.
like_answer <- function(got, want, fun) {
  if (fun %in% c("sum", "mean", "sd", "var") && is.double(want)) {
    near <- abs(got - want) <= 1e-9 * abs(want)
    got[which(near)] <- want[which(near)]
  }
  identical(got, want)
}

# Each aggregate of the columns in `kinds`, with `na.rm` false and true, in one
# query, against data.table on the same groups.
expect_groups_like_dt <- function(df, by, kinds, strings = NULL) {
  plan <- aggregate_plan(kinds)
  exprs <- setNames(plan$expr, sprintf("e%d", seq_len(nrow(plan))))
  want <- dt_groups(df, by, plan)
  rt <- engine_table(df, strings)
  got <- do.call(ray_group, c(list(rt, by), exprs, list(rows = quote(n()))))
  got <- ray_collect(got)
  if (is.null(by)) {
    testthat::expect_identical(got$rows, nrow(df))
    at <- 1L
  } else {
    at <- match(want$key, group_text(got, by))
    testthat::expect_identical(sort(at), seq_len(nrow(got)))
    testthat::expect_identical(got$rows[at], want$rows)
  }
  for (i in seq_along(exprs)) {
    value <- plain_values(got[[names(exprs)[i]]])[at]
    if (!like_answer(value, want$values[[i]], plan$fun[i])) {
      label <- paste(deparse(exprs[[i]]), "by", paste(by, collapse = ", "))
      testthat::expect_identical(value, want$values[[i]], label = label)
    }
  }
  testthat::succeed()
}

# Each set of rows of `plan` in `sets` as a query of its own, with the groups of `by`
# in the engine's table `rt`. `want` is from dt_groups(). What is in a query decides
# which way the engine takes. `held` makes of a result what data.table had. Returns the
# queries with a wrong answer, as text.
wrong_queries <- function(rt, by, plan, sets, want, held = identity) {
  wrong <- lapply(sets, function(set) {
    exprs <- setNames(plan$expr[set], paste0("e", seq_along(set)))
    q <- do.call(ray_group, c(list(rt, by), exprs))
    got <- tryCatch(ray_collect(q), zuray_error = conditionMessage)
    text <- paste(vapply(exprs, deparse, ""), collapse = ", ")
    if (is.character(got)) {
      return(paste0(text, ": ", got))
    }
    got <- held(got)
    at <- match(want$key, group_text(got, by))
    right <- identical(sort(at), seq_len(nrow(got)))
    for (i in seq_along(set)) {
      value <- plain_values(got[[length(by) + i]])[at]
      right <- right &&
        like_answer(value, want$values[[set[i]]], plan$fun[set[i]])
    }
    if (!right) text
  })
  as.character(unlist(wrong))
}

# Keys as text, so that data.table compares those of two types as R does.
key_text <- function(x) {
  if (inherits(x, "difftime")) {
    units(x) <- "secs"
  }
  x <- plain_values(x)
  if (is.character(x)) {
    return(x)
  }
  text <- sprintf("%.17g", x + 0)
  text[is.na(x)] <- NA
  text
}

# Tables of trades: `sym` and `day` are for rows, `side` and `size` for columns.
some_trades <- function(n) {
  some <- function(x) sample(x, n, replace = TRUE)
  data.frame(
    sym = some(c("AAA", "BBB", "CCC", NA)),
    day = some(as.Date("2026-01-05") + 0:2),
    side = some(c("buy", "sell", "Buy", NA)),
    size = some(c(100L, -5L, 100000L, NA)),
    i = some(c(1:3, .Machine$integer.max, NA)),
    x = some(c(0.5, 1 / 3, -2, NA)),
    l = some(c(TRUE, FALSE)),
    s = some(c("p", "Q", NA)),
    mins = as.difftime(some(c(1, 30, NA)), units = "mins")
  )
}

# Both joins of `a` and `b`, two data frames without columns called `r` and `s`,
# against merge() of data.table. The rows are compared by their numbers, and then the
# columns with what the two tables have in those rows.
expect_joins_like_dt <- function(a, b, on, strings = list(NULL, NULL)) {
  a$r <- seq_len(nrow(a))
  b$s <- seq_len(nrow(b))
  x <- engine_table(a, strings[[1]])
  y <- engine_table(b, strings[[2]])
  keys <- function(df, row) {
    data.table::as.data.table(c(lapply(df[on], key_text), df[row]))
  }
  rest <- setdiff(names(b), on)
  sides <- list(a = ray_collect(ray_filter(x, r > 0L)))
  sides$b <- ray_collect(ray_filter(y, s > 0L))[rest]
  label <- paste(
    vapply(c(a[on], b[on]), function(x) class(x)[1], ""),
    collapse = " "
  )
  for (how in c("inner", "left")) {
    got <- ray_collect(ray_arrange(ray_join(x, y, on, how), r, s))
    want <- merge(
      keys(a, "r"),
      keys(b, "s"),
      by = on,
      all.x = how == "left",
      allow.cartesian = TRUE
    )
    want <- as.data.frame(want)[order(want$r, want$s), c("r", "s")]
    rows <- cbind(
      sides$a[want$r, , drop = FALSE],
      sides$b[want$s, , drop = FALSE]
    )
    row.names(rows) <- NULL
    testthat::expect_identical(got, rows, label = paste(how, "join by", label))
  }
}

# A time as data.table can order it and add to it exactly: whole nanoseconds for
# zutempo's instants, and 64-bit integers as bit64's.
time_number <- function(x) {
  if (inherits(x, "zutempo_instant")) {
    x <- as.character(zutempo::epoch_nanoseconds(x))
    return(bit64::as.integer64(x))
  }
  if (inherits(x, "integer64")) {
    return(bit64::as.integer64(as.character(x)))
  }
  if (inherits(x, "difftime")) {
    units(x) <- "secs"
  }
  as.numeric(unclass(x))
}

# The keys of a table for data.table, and whether each row has all of them: one
# with an NA matches nothing here, and to data.table NA is a value like another.
ordered_keys <- function(df, on, by_time) {
  keys <- lapply(unname(df[on]), key_text)
  names(keys) <- sprintf("k%d", seq_along(on))
  keys <- data.table::as.data.table(c(
    keys,
    list(at = time_number(df[[by_time]]), row = seq_len(nrow(df)))
  ))
  # To anything but bit64 the NA of a 64-bit integer is -0.
  missing <- lapply(as.list(keys), function(x) {
    if (inherits(x, "integer64")) bit64::is.na.integer64(x) else is.na(x)
  })
  keys$known <- !Reduce(`|`, missing)
  keys
}

# An as-of join of two data frames without columns called `r` and `s`, against the
# rolling join of data.table.
expect_asof_like_dt <- function(a, b, on, by_time) {
  x <- ordered_keys(a, on, by_time)
  y <- ordered_keys(b, on, by_time)
  y <- y[y$known, ]
  env <- list2env(
    list(
      x = x,
      y = y,
      on = c(setdiff(names(x), c("at", "row", "known")), "at")
    ),
    parent = globalenv()
  )
  rows <- quote(y[x, on = on, roll = TRUE, mult = "last", which = TRUE])
  rows <- y$row[eval(rows, env)]
  rows[!x$known] <- NA

  a$r <- seq_len(nrow(a))
  b$s <- seq_len(nrow(b))
  x <- engine_table(a)
  y <- engine_table(b)
  got <- ray_collect(ray_asof_join(x, y, on, by_time))
  want <- cbind(
    ray_collect(ray_filter(x, r > 0L)),
    ray_collect(ray_filter(y, s > 0L))[rows, setdiff(names(b), c(on, by_time))]
  )
  row.names(want) <- NULL
  label <- vapply(c(a[c(on, by_time)]), function(x) class(x)[1], "")
  label <- paste("as-of join by", paste(label, collapse = " "))
  testthat::expect_identical(got, want, label = label)
}

# Every aggregate of the columns in `kinds` over a window, against the non-equi join
# of data.table, one group for each row of `a`. `window` is what the verb gets, and
# `ends` the same in the units of time_number().
expect_window_like_dt <- function(
  a,
  b,
  on,
  by_time,
  window,
  ends,
  kinds,
  strings = NULL
) {
  x <- ordered_keys(a, on, by_time)
  y <- ordered_keys(b, on, by_time)
  held <- lapply(b[names(kinds)], function(x) {
    if (inherits(x, "zu_int64")) bit64::as.integer64(as.character(x)) else x
  })
  y <- cbind(y, data.table::as.data.table(held))
  # In the order of the time, and rows of one time in their own.
  y <- y[y$known, ][order(y$at[y$known]), ]
  x$from <- x$at + ends[1]
  x$to <- x$at + ends[2]

  plan <- expand.grid(
    name = names(kinds),
    fun = setdiff(kind_aggregates("number"), "median"),
    na_rm = c(FALSE, TRUE),
    stringsAsFactors = FALSE
  )
  takes <- lapply(kinds, kind_aggregates)
  plan <- plan[mapply(function(x, f) f %in% takes[[x]], plan$name, plan$fun), ]
  exprs <- lapply(seq_len(nrow(plan)), function(i) {
    call(plan$fun[i], as.name(plan$name[i]), na.rm = plan$na_rm[i])
  })
  names(exprs) <- sprintf("e%d", seq_along(exprs))
  theirs <- lapply(seq_len(nrow(plan)), function(i) {
    name <- plan$name[i]
    dt_aggregate(plan$fun[i], name, held[[name]], plan$na_rm[i])
  })
  names(theirs) <- names(exprs)

  keys <- setdiff(names(x), c("at", "row", "known", "from", "to"))
  env <- list2env(
    list(x = x[x$known, ], y = y, on = c(keys, "at>=from", "at<=to")),
    parent = globalenv()
  )
  j <- as.call(c(quote(list), theirs, list(rows = quote(.N))))
  found <- bquote(y[x, .(j), on = on, by = .EACHI, allow.cartesian = TRUE])
  found <- suppressWarnings(eval(found, env))
  # What data.table gives for a row without a match is not what R gives for no
  # values.
  none <- c(as.list(y[0, ]), .N = 0L)
  none <- suppressWarnings(lapply(theirs, eval, none))

  rt <- engine_table(b, strings)
  got <- do.call(
    ray_window_join,
    c(list(engine_table(a), rt, on, by_time, window), exprs, rows = quote(n()))
  )
  got <- ray_collect(got)
  testthat::expect_identical(got[names(a)], ray_collect(engine_table(a)))
  rows <- integer(nrow(a))
  rows[x$known] <- found$rows
  testthat::expect_identical(got$rows, rows)
  for (i in seq_along(exprs)) {
    want <- rep(plain_values(none[[i]]), nrow(a))
    want[x$known] <- plain_values(found[[names(exprs)[i]]])
    want[rows == 0] <- plain_values(none[[i]])
    have <- plain_values(got[[names(exprs)[i]]])
    if (plan$fun[i] %in% c("sum", "mean", "sd", "var") && is.double(want)) {
      near <- abs(have - want) <= 1e-9 * abs(want)
      have[which(near)] <- want[which(near)]
    }
    if (!identical(have, want)) {
      label <- paste(deparse(exprs[[i]]), "in a window")
      testthat::expect_identical(have, want, label = label)
    }
  }
  testthat::succeed()
}

# Which types of time Rayforce's joins compare, on the left and on the right: an
# integer with anything but a float, and else two of one unit.
comparable_times <- function() {
  units <- c(
    c(BOOL = 1, U8 = 1, I16 = 1, I32 = 1, I64 = 1, F32 = 2, F64 = 2),
    c(DATE = 3, TIME = 4, TIMESPAN = 5, TIMESTAMP = 5)
  )
  outer(units, units, function(a, b) {
    a == b | (a == 1 & b != 2) | (b == 1 & a != 2)
  })
}

# `n` numbers around 0 that a column of `type` can hold.
some_times <- function(type, n) {
  values <- switch(
    type,
    BOOL = 0:1,
    U8 = 0:12,
    F32 = ,
    F64 = c((-12:12) / 4, -0, -2^99, 2^99, NA),
    c(-12:12, NA)
  )
  sample(values, n, replace = TRUE)
}

# A handle to a table with the columns `.values`, some of them of the types in `...`,
# of which R does not have all. A missing value stays one.
typed_times <- function(.values, ...) {
  types <- list(...)
  # A column's name can mean something in the text, as `at` does.
  ids <- sprintf("zt_%d", seq_along(.values))
  exprs <- lapply(seq_along(.values), function(i) {
    type <- types[[names(.values)[i]]]
    if (is.null(type)) ids[i] else sprintf("(as '%s %s)", type, ids[i])
  })
  text <- sprintf(
    "(table [%s] (list %s))",
    paste(names(.values), collapse = " "),
    paste(exprs, collapse = " ")
  )
  eval_handle(text, setNames(.values, ids))
}

# Times as their ranks among all in `...`, which for Rayforce's joins has -0 at 0. A
# missing one is 0, below all others.
time_ranks <- function(...) {
  times <- lapply(list(...), function(x) x + 0)
  among <- sort(unique(unlist(times)))
  lapply(times, match, table = among, nomatch = 0L)
}

# The rows of a second table, with keys `k2` and times `at2`, that those of a first
# one get in an as-of join by data.table. A row without a time gets none, and no other
# gets it.
rolled <- function(k, at, k2, at2) {
  known <- at2 > 0
  y <- data.frame(k = k2, at = at2, i = seq_along(k2))[known, ]
  env <- list2env(
    list(
      x = data.table::data.table(k = k, at = at),
      y = data.table::as.data.table(y)
    ),
    parent = globalenv()
  )
  join <- quote(y[x, on = c("k", "at"), roll = TRUE, mult = "last"]$i)
  replace(eval(join, env), at == 0, NA)
}

# How many rows of the second table are in the window of each of the first, and the
# first and last of them by time, by data.table. Here a row without a time is one before
# all others, which a window from a missing time on has too.
in_windows <- function(k, lo, hi, k2, at2) {
  y <- data.frame(k = k2, at = at2, i = seq_along(k2))[order(at2), ]
  env <- list2env(
    list(
      x = data.table::data.table(k = k, lo = lo, hi = hi),
      y = data.table::as.data.table(y)
    ),
    parent = globalenv()
  )
  join <- quote(y[
    x,
    list(rows = .N, first = i[1], last = i[.N]),
    on = c("k", "at>=lo", "at<=hi"),
    by = .EACHI,
    allow.cartesian = TRUE
  ])
  found <- as.data.frame(eval(join, env))
  found[found$rows == 0, c("first", "last")] <- NA
  found
}
