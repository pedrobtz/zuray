# Window joins. The engine's `window-join1` gives the aggregates of the rows of `y`
# whose time is in a window, one window for each row of `x`. It takes
#   * columns alone, and drops an expression in silence. So each is a column of `y`,
#     `h1`, `h2` and so on, made before;
#   * the two ends of each window as vectors, here the columns `lo` and `hi` of `x`.
# The tables are bound to the names `x` and `y`, for each is read more than once.
# The aggregates `a1`, `a2` and so on become R's answers in a `select` around the
# join, as in a grouped query.

#' Aggregate the rows around a time
#'
#' `ray_window_join()` adds to each row of `.x` aggregates of the rows of `.y` in a
#' window around its time, among those with the same values in the columns named in
#' `.on`. For example the mean quote in the ten seconds before a trade. With one
#' table as both it gives rolling aggregates.
#'
#' @section Window:
#' `.window` has the two ends of the window, relative to the time of the row of `.x`:
#' `as.difftime(c(-10, 0), units = "secs")` is from ten seconds before it to the time
#' itself. **Both ends are included.** A row of `.y` at exactly either end is in the
#' window, and one a nanosecond outside is not.
#'
#' * For date-times, times of day and durations the ends are a `difftime` or
#'   zutempo's `duration`. A `duration` is exact to the nanosecond. A `difftime` is a
#'   double, and is read to the nearest nanosecond.
#' * For dates they can also be numbers, which are days, and for integers they are
#'   numbers.
#' * An end between two times that the column can hold, such as half a day for a date,
#'   takes in nothing beyond it.
#' * An end past the first or last time that the engine has is that time.
#'
#' @section Expressions:
#' The expressions are those of [ray_group()], with the same aggregates but for
#' `median()`, which the engine does not compute in a window. In an aggregate a name
#' is a column of `.y`, and outside one it is a column of `.x`. So
#' `price - mean(bid)` compares the price of a trade with the quotes around it.
#'
#' As in R, an aggregate of values with an `NA` is `NA`, unless it has
#' `na.rm = TRUE`. In a window without rows `n()` and `sum()` are 0, and all others
#' are `NA`. `first()` and `last()` follow the time, and among equal times the order
#' of the rows in `.y`. Where `ray_group()` says that it differs from R, so does this.
#'
#' `sd()` and `var()` are `NA` where the values in a window are over 100,000 times
#' closer to each other than they are to 0 and to the mean of all rows with the same
#' keys, because rounding would leave too few digits right. Equal values give 0.
#'
#' @section Matching:
#' `NA` in a key or in a time matches nothing, not even `NA`, so such a row of `.x` has
#' a window without rows. The types of times and keys are those of [ray_asof_join()],
#' and the tables need no order.
#'
#' @section Speed and Ctrl-C:
#' The engine sorts `.y` before it aggregates, on one thread. With ten million rows of
#' `.y` in no order and few windows, on one computer, a join took five seconds, and less
#' than two when [ray_arrange()] had sorted `.y` by the keys and the time. Ctrl-C stops
#' it at any point, and a join that was stopped never returns a table.
#'
#' @param .x,.y Tables from [ray_table()], or queries. They can be the same table, and
#'   can have columns of the same name.
#' @param .on The names of the columns to match exactly, as strings. `NULL` makes all
#'   rows of `.y` candidates.
#' @param .by_time The name of the column with the time, in both tables.
#' @param .window The first and the last time of the window, relative to the row's.
#' @param ... `name = expression` for each new column, at least one. For a column
#'   whose name begins like one of the arguments above, such as `.w`, write out the
#'   names of those.
#' @return A query, as from [ray_filter()]. It has the rows and columns of `.x`, in
#'   their order, and then the new columns.
#' @seealso [ray_asof_join()] for the latest row alone, and [ray_collect()] to run a
#'   query.
#' @examples
#' start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
#' trades <- ray_table(data.frame(
#'   sym = c("AAA", "BBB", "AAA"),
#'   time = start + c(1, 2, 5),
#'   price = c(10.1, 20.3, 10.2)
#' ))
#' quotes <- ray_table(data.frame(
#'   sym = c("AAA", "AAA", "AAA", "BBB"),
#'   time = start + c(0, 3, 5, 9),
#'   bid = c(10, 10.1, 10.3, 20.2)
#' ))
#'
#' before <- as.difftime(c(-2, 0), units = "secs")
#' ray_window_join(
#'   trades, quotes, "sym", "time", before,
#'   quotes = n(), mean_bid = mean(bid), above = price - max(bid)
#' ) |>
#'   ray_collect()
#'
#' # The number of trades so far in the last three seconds, of any symbol.
#' ray_window_join(
#'   trades, trades, NULL, "time", as.difftime(c(-3, 0), units = "secs"),
#'   recent = n()
#' ) |>
#'   ray_collect()
#' @export
ray_window_join <- function(.x, .y, .on, .by_time, .window, ...) {
  call <- sys.call()
  env <- parent.frame()
  x <- nested(as_query(.x, call, ".x"))
  y <- nested(as_query(.y, call, ".y"))
  args <- c(on = ".on", by_time = ".by_time", x = ".x", y = ".y")
  check_given(missing(.on), missing(.by_time), args, call)
  keys <- time_keys(x, y, .on, .by_time, args, call)
  pairs <- lapply(keys$names, function(name) {
    sides <- lapply(list(x, y), function(q) {
      q$columns[[match(name, column_names(q$columns))]]
    })
    type <- keys$type_of(sides[[1]], sides[[2]], call)
    both <- as_type(sides[[1]], sides[[2]], type)
    if (is.null(both)) {
      both <- lapply(sides, `[[`, "id")
    }
    list(x = both[[1]], y = both[[2]], type = type, column = sides[[1]])
  })
  if (missing(.window)) {
    zuray_abort("`.window` must have the window's two ends", "argument", call)
  }
  time <- pairs[[length(pairs)]]
  ends <- window_ends(.window, time$column, call)
  exprs <- captured(substitute(list(...)), call)
  if (length(exprs) == 0) {
    message <- "`...` must have at least one `name = expression`"
    zuray_abort(message, "argument", call)
  }

  scope <- window_scope(x$columns, y$columns, env, call)
  kept <- lapply(x$columns, function(column) {
    column$value <- column$id
    column
  })
  out <- with_columns(x, exprs, scope, kept)

  ids <- sprintf("k%d", seq_along(pairs))
  names(pairs) <- ids
  if (length(pairs) == 1) {
    # The engine wants a key beside the time.
    ids <- c("k0", ids)
    one <- every_row("1i")
    pairs <- c(list(k0 = list(x = one, y = one)), pairs)
  }
  # Helper columns come first, for an expression reads the columns made before it.
  left <- c(
    list(from = x$from),
    lapply(pairs, `[[`, "x"),
    window_bounds(pairs, time, ends),
    own_values(x$columns)
  )
  right <- c(
    list(from = y$from),
    lapply(pairs, `[[`, "y"),
    scope$groups$inputs
  )
  right <- with_later(list("select", rayfall_dict(right)), ids, scope)
  joined <- list(
    "window-join1",
    name_vector(ids),
    list("list", list("at", "x", "'lo"), list("at", "x", "'hi")),
    "x",
    "y",
    rayfall_dict(scope$groups$values)
  )
  values <- lapply(out$columns, `[[`, "value")
  names(values) <- column_ids(out$columns)
  body <- list("select", rayfall_dict(c(list(from = joined), values)))
  tree <- list(
    list("fn", "[x y]", body),
    list("select", rayfall_dict(left)),
    right
  )
  columns <- lapply(out$columns, function(column) {
    column$value <- NULL
    column
  })
  new_query(tree, columns, out$ids)
}

# One value for all rows, which keeps its type where there are none.
every_row <- function(value) list("if", "true", value, value)

# What an expression can refer to: the columns of `x`, and in an aggregate those of
# `y`, which are in `rows`. `groups` collects the aggregates, as `values`, and the
# columns of `y` that they take: `inputs`, their `means` over all rows with the same
# keys, and `later`, what is made from those two.
window_scope <- function(x, y, env, call) {
  scope <- new_scope(x, env, call)
  scope$rows <- new_scope(y, env, call)
  scope$rows$outside <- setdiff(column_names(x), column_names(y))
  scope$place <- "window"
  scope$groups <- new.env(parent = emptyenv())
  scope$groups$values <- list()
  scope$groups$inputs <- list()
  scope
}

# ---- the window -------------------------------------------------------------------

# Nanoseconds in a unit of the engine's types of time.
time_units <- c(
  TIMESTAMP = "1",
  TIMESPAN = "1",
  TIME = "1000000",
  DATE = "86400000000000"
)

# The two ends of the window as whole numbers of the time's unit, in digits. They
# are never doubles on the way, except for a number that is given as one.
window_ends <- function(window, time, call) {
  fail <- function(message) zuray_abort(message, "argument", call)
  kind <- column_kind(time)
  numeric <- kind %in% c("integer", "int64")
  what <- "a difftime or a duration of two values"
  like <- "as.difftime(c(-10, 0), units = \"secs\")"
  if (numeric || kind == "date") {
    what <- if (numeric) {
      "two numbers"
    } else {
      paste("two numbers of days, or", what)
    }
    like <- "c(-10, 0)"
  }
  wanted <- "`.window` must be %s, such as `%s`, for `%s` is %s"
  wanted <- sprintf(wanted, what, like, time$name, kinds[[kind]])
  if (!is.atomic(window) && !inherits(window, "zutempo_duration")) {
    fail(wanted)
  }
  plan <- column_plan(window, subject("`.window`", NULL, "", call))
  given <- value_kinds[[plan$kind]]
  takes <- c(
    if (numeric || kind == "date") c("integer", "double", "int64"),
    if (!numeric) "duration"
  )
  if (!given %in% takes || count_values(plan$data) != 2) {
    fail(wanted)
  }
  if (any(missing_values(plan$data))) {
    fail("`.window` must have no NA")
  }
  if (is.double(plan$data) && !inherits(plan$data, "integer64")) {
    if (!all(is.finite(plan$data))) {
      fail("`.window` must be finite; an end past the last time stops there")
    }
  }
  if (given == "double") {
    # Inward to the next whole number, so that nothing beyond an end is in.
    whole <- c(ceiling(plan$data[1]), floor(plan$data[2]))
    # At the largest 64-bit integer a window has all that there is.
    limit <- "9223372036854775807"
    digits <- ifelse(abs(whole) >= 2^63, limit, sprintf("%.0f", abs(whole)))
    ordered <- plan$data[1] <= plan$data[2]
  } else {
    check_column(plan, FALSE, subject("`.window`", NULL, "", call))
    unit <- if (given == "duration") time_units[[time$type]] else "1"
    # A number of 64 bits comes to R in two parts, each exact as a double.
    text <- paste(
      "((fn [w u] ((fn [n] (concat (as 'F64 (<= (at w 0) (at w 1)))",
      "(concat (as 'F64 (< n 0))",
      "(concat (as 'F64 (div (abs n) 1000000000))",
      "(as 'F64 (%% (abs n) 1000000000))))))",
      "(concat (- 0 (div (- 0 (at w 0)) u)) (div (at w 1) u))))",
      "(as 'I64 w) %s)"
    )
    handle <- eval_handle(sprintf(text, unit), list(w = I(window)), call)
    parts <- value_out(handle, call)
    ordered <- parts[1] == 1
    whole <- ifelse(parts[2:3] == 1, -1, 1)
    digits <- sprintf("%.0f%09.0f", parts[4:5], parts[6:7])
    digits <- sub("^0+(?=.)", "", digits, perl = TRUE)
  }
  if (!ordered) {
    fail("`.window` must have its earlier end first")
  }
  paste0(ifelse(whole < 0 & digits != "0", "-", ""), digits)
}

# The columns `lo` and `hi` of `x`: the first and last time in each row's window, as
# 64-bit integers. `ends` are digits. An end past what the engine can hold is the
# last value there is. And no time in `y` that is NA, the engine's lowest value, is
# ever between the two.
window_bounds <- function(pairs, time, ends) {
  most <- "9223372036854775807"
  least <- if (time$type %in% c("DATE", "TIME")) {
    "-2147483647" # NA is just below it
  } else {
    paste0("-", most)
  }
  at <- list("as", "'I64", time$column$id)
  known <- lapply(pairs, function(pair) {
    if (is.null(pair$column) || pair$column$type == "B8") {
      "true"
    } else {
      list("not", list("nil?", pair$column$id))
    }
  })
  known <- Reduce(all_of, known)
  # Whether the time and an end come to a value that there is.
  within <- function(end) {
    if (startsWith(end, "-")) {
      list(">=", "t", list("-", least, end))
    } else {
      list("<=", "t", list("-", most, end))
    }
  }
  bound <- function(end, beyond, none) {
    value <- if (end == "0") {
      "t"
    } else {
      list("if", within(end), list("+", "t", end), beyond)
    }
    if (!startsWith(ends[1], "-") && ends[1] != "0") {
      # A window can begin after the last time.
      value <- list("if", within(ends[1]), value, none)
    }
    body <- list("if", "ok", value, none)
    list(list("fn", "[t ok]", body), at, known)
  }
  # An empty window has its first time after its last one.
  list(
    lo = bound(ends[1], least, most),
    hi = bound(ends[2], if (startsWith(ends[2], "-")) "0Nl" else most, "0Nl")
  )
}

# ---- the aggregates ---------------------------------------------------------------

# An aggregate as the engine takes it here: of a column of `y`, made before.
window_aggregate <- function(tree, scope) {
  if (tree[[1]] == "count") {
    return(list("count", "k1")) # of any column
  }
  list(tree[[1]], window_input(tree[[2]], scope))
}

window_input <- function(tree, scope) {
  if (is.character(tree) && !grepl("^c[0-9]+$", tree)) {
    tree <- every_row(tree)
  }
  named_once(tree, "inputs", "h", scope)
}

# A column of `y` made from its inputs. They are not in one `select`, where the
# engine loses the type of such a column if there are no rows.
window_later <- function(tree, scope) named_once(tree, "later", "d", scope)

# An aggregate of `x`, a node on the rows of `y`, as a node on those of `x`: that of
# aggregate_node() but where the engine is wrong in a window, or has no such one.
window_node <- function(name, x, na_rm, scope) {
  add <- function(...) aggregated(list(...), scope)
  ends <- name %in% c("first", "last")
  if (name == "median") {
    refuse_expr("`median()` is not available in a window join", scope)
  }
  if (x$kind == "text" && (ends || is.null(x$levels))) {
    return(picked_text(name, x, na_rm, scope))
  }
  if (x$kind == "duration" && (ends || name %in% c("min", "max"))) {
    # Of a duration the engine keeps one byte of eight.
    whole <- list(kind = "int64", nullable = x$nullable)
    whole$value <- list("as", "'I64", x$value)
    node <- if (ends) {
      window_end(name, whole, na_rm, add)
    } else {
      aggregate_node(name, whole, na_rm, scope)
    }
    node$kind <- "duration"
    node$value <- list("as", "'TIMESPAN", node$value)
    return(like_column(node, x))
  }
  if (ends && x$kind == "logical") {
    # In a window without rows a logical is whatever was in the memory.
    number <- list(kind = "integer", nullable = x$nullable)
    number$value <- three_valued(x)
    value <- window_end(name, number, na_rm, add)$value
    return(logical_node(list("==", value, "1i"), list("==", value, "0i")))
  }
  if (ends) {
    return(window_end(name, x, na_rm, add))
  }
  if (name %in% c("sd", "var")) {
    return(deviation(name, x, na_rm, scope))
  }
  if (name == "mean" && x$kind %in% c("int64", "duration", "datetime")) {
    return(wide_mean(x, na_rm, add))
  }
  if (name == "sum" && x$kind %in% c("int64", "duration")) {
    value <- whole_sum(x, add, function(number) sum_in_parts(number, add))
    node <- like_column(list(kind = x$kind, nullable = TRUE), x)
    return(only_if(if (na_rm) "true" else none_missing(x, add), value, node))
  }
  aggregate_node(name, x, na_rm, scope)
}

# first() and last(), as in end_node(), but with no logical from the engine.
window_end <- function(name, x, na_rm, add) {
  value <- add(name, x$value)
  node <- like_column(list(kind = x$kind, nullable = TRUE), x)
  if (na_rm || !x$nullable) {
    node$value <- value
    return(node)
  }
  missing <- list("as", "'I32", missing_tree(x))
  only_if(list("==", add(name, missing), "0i"), value, node)
}

# A value of a text column, which the engine takes in no window but to count it. So
# this finds its row in `y`.
picked_text <- function(name, x, na_rm, scope) {
  add <- function(...) aggregated(list(...), scope)
  of_y <- function(id, row) list("at", list("at", "y", paste0("'", id)), row)
  column <- function(tree) window_input(tree, scope)
  node <- like_column(list(kind = "text", nullable = TRUE), x)
  node$string <- isTRUE(x$string)
  text <- column(x$value)
  # The numbers in the column `id`, but for the rows without text.
  of_text <- function(id) {
    known <- list("if", list("nil?", text), "0Nl", id)
    named_once(list(name, window_later(known, scope)), "values", "a", scope)
  }
  if (name %in% c("first", "last")) {
    row <- list("til", list("count", x$value))
    node$value <- of_y(
      text,
      if (na_rm) of_text(column(row)) else add(name, row)
    )
    return(node)
  }
  # The place of each value in their order, and the row that has a place.
  order <- column(list("iasc", x$value))
  place <- column(list("iasc", order))
  value <- of_y(text, of_y(order, of_text(place)))
  only_if(if (na_rm) "true" else none_missing(x, add), value, node)
}

# The sum of 64-bit integers, which wraps round when it is put together. In C a sum
# of signed integers must not, and in a window Rayforce's is one but for patch 0019.
# So this has the upper and the lower 32 bits summed, which no table has rows enough
# to overflow.
sum_in_parts <- function(number, add) {
  size <- "4294967296"
  upper <- add("sum", list("div", number, size))
  lower <- add("sum", list("%", number, size))
  list("+", list("*", upper, size), lower)
}

# The engine adds up integers and times in 64 bits, which wrap round.
wide_mean <- function(x, na_rm, add) {
  number <- list("as", "'I64", x$value)
  kind <- if (x$kind == "int64") "double" else x$kind
  node <- like_column(list(kind = kind, nullable = TRUE), x)
  if (x$kind == "datetime") {
    # In two parts, for a sum of doubles this large is not exact.
    day <- time_units[["DATE"]]
    days <- add("avg", list("div", number, day))
    rest <- add("avg", list("as", "'F64", list("%", number, day)))
    value <- list("+", list("*", days, paste0(day, ".0")), rest)
    value <- list("as", "'TIMESTAMP", value)
  } else {
    value <- add("avg", list("as", "'F64", number))
    if (x$kind == "duration") {
      value <- list("as", "'TIMESPAN", value)
    }
  }
  only_if(if (na_rm) "true" else none_missing(x, add), value, node)
}

# sd() and var(). Rayforce's are the mean of the squares less the square of the mean,
# which for values far from 0 has no right digit; patch 0019 mends that, and this does
# not count on it. So the same is computed of the values less their mean over all rows
# with the same keys too, and the one whose mean is nearer to 0 is taken. Rounding is
# left. So the variance of equal values is made 0, and one with too few digits right is
# NA.
deviation <- function(name, x, na_rm, scope) {
  add <- function(...) aggregated(list(...), scope)
  x <- as_number(x)
  number <- if (x$kind == "double") x$value else list("as", "'F64", x$value)
  column <- window_input(number, scope)
  mean <- named_once(list("avg", column), "means", "m", scope)
  near <- window_later(list("-", column, mean), scope)
  of_near <- function(fun) named_once(list(fun, near), "values", "a", scope)
  # The mean `m` and variance `v` of the values, and of those less their mean, which
  # are null where the sum of all rows is too large for a double.
  better <- list("<", list("abs", "m"), list("abs", "m2"))
  better <- list("or", better, list("nil?", "m2"))
  digits <- function(m, v) {
    enough <- list("<=", list("*", m, m), list("*", "10000000000.0", v))
    list("if", enough, v, "0Nf")
  }
  # One value or none has no variance, and values whose sum is too large for a double
  # have none here: null times 0 still says so.
  body <- list(
    "if",
    list("==", "low", "high"),
    list("*", list("+", "v", list("abs", "m")), "0.0"),
    list("if", better, digits("m", "v"), digits("m2", "v2"))
  )
  value <- list(
    list("fn", "[low high m v m2 v2]", body),
    add("min", number),
    add("max", number),
    add("avg", number),
    add("var", number),
    of_near("avg"),
    of_near("var")
  )
  if (name == "sd") {
    value <- list("sqrt", value)
  }
  known <- if (na_rm) "true" else none_missing(x, add)
  only_if(known, value, list(kind = "double", nullable = TRUE))
}

# The table `y`, a tree with the columns `inputs`, with those that are made from them.
# `keys` are its keys and, the last one, its time.
with_later <- function(y, keys, scope) {
  if (length(scope$groups$means)) {
    y <- rayfall_dict(list(
      from = y,
      part = name_vector(keys[-length(keys)]),
      funcs = rayfall_dict(scope$groups$means)
    ))
    y <- list("window", y)
  }
  if (length(scope$groups$later) == 0) {
    return(y)
  }
  ids <- c(keys, names(scope$groups$inputs))
  kept <- structure(as.list(ids), names = ids)
  list("select", rayfall_dict(c(list(from = y), kept, scope$groups$later)))
}
