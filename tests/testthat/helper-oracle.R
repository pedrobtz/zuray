# The oracle for the verbs is base R on the same data.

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
  if (requireNamespace("hms", quietly = TRUE)) {
    values$hms <- hms::hms(c(-1.5, 0, 45296.789, NA))
  }
  if (requireNamespace("zuint", quietly = TRUE)) {
    text <- c(NA, "0", "1", "-1", "2", "7", "-7", "3037000500", "4294967296")
    text <- c(text, "9223372036854775807", "-9223372036854775807")
    values$int64 <- zuint::int64(text)
  }
  values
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
  one_by_one <- function(x) lapply(seq_along(x), function(i) x[i])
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
