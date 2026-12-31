# Groups, and the aggregates that give one value for each.
#
# A grouped query is two of the engine's `select`s. The inner one has `by` and the
# plain aggregates `a1`, `a2` and so on. The outer one reads those as columns and
# computes with them what R's answer needs: an NA where a value was missing, and
# what the expression does with the aggregates. In one `select` the engine takes
# ten times as long for that.

#' Aggregate groups of rows
#'
#' `ray_group()` gives one row for each group, with the values of the columns in
#' `.by` and one new column for each expression in `...`.
#'
#' @section Aggregates:
#' An expression is R code as in [ray_filter()], with these aggregates:
#'
#' | | Takes | Gives |
#' | --- | --- | --- |
#' | `n()` | nothing | the number of rows, an integer |
#' | `sum()` | numbers, logicals, durations | `int64` for an integer, an integer for a logical, else the same type |
#' | `mean()`, `median()` | numbers, logicals, durations, date-times | a double, or a duration or date-time |
#' | `sd()`, `var()` | numbers, logicals | a double |
#' | `min()`, `max()` | anything but a factor that is not ordered | the same type; an integer for a logical |
#' | `first()`, `last()` | anything | the same type |
#'
#' An aggregate takes one column or an expression on the columns, such as
#' `sum(price * qty)`, and can be part of a larger expression, such as
#' `max(price) - min(price)`. Outside an aggregate only the columns in `.by` have
#' one value for a group. A duration is a `difftime` or zutempo's `duration`.
#'
#' As in R, an aggregate of values with an `NA` is `NA`, unless it has
#' `na.rm = TRUE`. `first()` and `last()` are `NA` only when that value is, and
#' with `na.rm = TRUE` they give the first or last value that is not.
#'
#' These points differ from R:
#'
#' * The engine has no infinite number, so `min()` and `max()` of no values are
#'   `NA`, without R's warning. So is `mean()` of none, which is `NaN` in R. And so
#'   is a sum of doubles that is too large for one, or a mean or a median that needs
#'   it.
#' * A sum of doubles, and what needs one, can differ from R's in the last digits, and
#'   for the same rows between a partitioned table and one that is not.
#' * `sd()` and `var()` lose digits where the values are far from 0 beside their
#'   spread. At 1e12 times the spread about eight digits are right, at 1e14 times
#'   about four. Subtract a number near the values first.
#' * `sum()` of an integer is a 64-bit integer, the `int64` of the zuint package.
#'   One too large for that is `NA`.
#' * `median()` of numbers is always a double.
#' * Text is compared by its bytes, as [ray_arrange()] sorts it. An ordered factor is
#'   compared by its levels. Text that is none of them, which a partition that
#'   Rayforce wrote can have, is as `NA` there.
#' * The sum, mean and median of a date or a time of day are refused: a mean can be
#'   a part of a day or of a millisecond, which the engine's types cannot hold. So
#'   are the mean and median of zutempo's types, which zutempo does not define.
#'
#' @section Groups:
#' `NA` in a column of `.by` is a group of its own. A factor's levels that have no
#' rows give no group. The groups are in no particular order; [ray_arrange()] sorts
#' them. `first()` and `last()` follow the order of the rows in `.rt`.
#'
#' @param .rt A table from [ray_table()], or a query.
#' @param .by The names of the columns to group by, as strings. `NULL` makes one
#'   group of all rows, which there is also when the table has none.
#' @param ... `name = expression` for each new column. None gives the distinct
#'   values of the columns in `.by`. For a column called `.b` or `.by`, write
#'   `.by = ` before the names.
#' @return A query, as from [ray_filter()].
#' @seealso [ray_collect()] to run a query and [ray_pivot()] to put groups side by
#'   side.
#' @examples
#' trades <- data.frame(
#'   sym = c("AAA", "BBB", "AAA", "BBB"),
#'   side = c("buy", "buy", "sell", "buy"),
#'   price = c(10.1, 20.3, NA, 20.1),
#'   qty = c(100L, 50L, 200L, 75L)
#' )
#' rt <- ray_table(trades)
#'
#' ray_group(rt, "sym", qty = sum(qty), high = max(price, na.rm = TRUE)) |>
#'   ray_collect()
#' ray_group(rt, c("sym", "side"), trades = n(), mean_qty = sum(qty) / n()) |>
#'   ray_arrange(sym, side) |>
#'   ray_collect()
#' ray_group(rt, NULL, missing = sum(is.na(price))) |> ray_collect()
#' @export
ray_group <- function(.rt, .by, ...) {
  call <- sys.call()
  env <- parent.frame()
  q <- as_query(.rt, call)
  if (missing(.by)) {
    message <- "`.by` must be column names, or NULL for one group of all rows"
    zuray_abort(message, "argument", call)
  }
  keys <- if (is.null(.by)) {
    list()
  } else {
    columns_named(.by, q$columns, ".by", call)
  }
  exprs <- captured(substitute(list(...)), call)
  if (length(keys) == 0 && length(exprs) == 0) {
    message <- "without `.by`, `...` must have at least one aggregate"
    zuray_abort(message, "argument", call)
  }
  grouped(q, keys, exprs, env, call)
}

# The columns of a query that an argument names, at least one. `where` says which
# table they are of, if there are two.
columns_named <- function(names, columns, arg, call, where = "") {
  if (!is.character(names) || length(names) == 0 || anyNA(names)) {
    message <- sprintf("`%s` must be column names, as strings", arg)
    zuray_abort(message, "argument", call)
  }
  if (!is.null(names(names))) {
    message <- "`%s` takes no names; `ray_select()` gives a column another one"
    zuray_abort(sprintf(message, arg), "argument", call)
  }
  names <- to_utf8(names)
  at <- match(names, column_names(columns))
  message <- if (anyNA(at)) {
    absent <- names[is.na(at)][1]
    sprintf("`%s`: there is no column `%s`%s", arg, absent, where)
  } else if (anyDuplicated(names)) {
    sprintf("`%s` has `%s` twice", arg, names[anyDuplicated(names)])
  }
  if (!is.null(message)) {
    zuray_abort(message, "argument", call)
  }
  columns[at]
}

# A query for `q` in groups by the columns `keys`, with what `exprs` give.
grouped <- function(q, keys, exprs, env, call) {
  if (is_projected(q)) {
    q <- nested(q)
  }
  if (length(q$columns) == 0) {
    zuray_abort("a table without columns has no groups", "argument", call)
  }
  scope <- group_scope(q$columns, keys, env, call)
  kept <- lapply(keys, passed_on)
  out <- with_columns(q, exprs, scope, kept)
  if (length(scope$groups$values) == 0) {
    # Without an aggregate the engine reads all columns, for their first values.
    translate_aggregate("n", quote(n()), scope)
  }
  clauses <- list(from = q$from)
  clauses$where <- q$where
  values <- scope$groups$values
  ahead <- scope$groups$ahead
  if (length(ahead)) {
    # Symbols as text. The engine makes that row by row, and an aggregate of it has no
    # type where there are no rows (#53).
    ids <- column_ids(q$columns)
    read <- c(column_ids(keys), Filter(function(id) reads_any(values, id), ids))
    clauses <- list(from = select_tree(c(clauses, ahead, by_id(unique(read)))))
  }
  if (length(keys)) {
    clauses$by <- rayfall_dict(own_values(keys))
  }
  new_query(select_tree(c(clauses, values)), out$columns, out$ids)
}

# What an expression on groups can refer to: the keys, outside an aggregate, and in
# one all columns, which are in `rows`. `groups` collects the aggregates, and what they
# need made ahead of the groups.
group_scope <- function(columns, keys, env, call) {
  scope <- new_scope(keys, env, call)
  scope$rows <- new_scope(columns, env, call)
  scope$place <- "group"
  scope$groups <- new.env(parent = emptyenv())
  scope$groups$values <- list()
  scope$rows$ahead <- function(tree) named_once(tree, "ahead", "s", scope)
  scope
}

# The name of an aggregate in the inner select.
aggregated <- function(tree, scope) {
  if (!is.null(scope$groups$inputs)) {
    tree <- window_aggregate(tree, scope)
  }
  named_once(tree, "values", "a", scope)
}

# A function that takes an aggregate and what it is of, and gives its name.
adder <- function(scope) function(...) aggregated(list(...), scope)

# The name of a tree among those in `field`. One that is there is used again.
named_once <- function(tree, field, prefix, scope) {
  trees <- scope$groups[[field]]
  for (id in names(trees)) {
    if (identical(trees[[id]], tree, num.eq = FALSE, single.NA = FALSE)) {
      return(id)
    }
  }
  id <- sprintf("%s%d", prefix, length(trees) + 1L)
  trees[[id]] <- tree
  scope$groups[[field]] <- trees
  id
}

# ---- the aggregates -------------------------------------------------------------

translate_aggregate <- function(name, expr, scope) {
  args <- as.list(expr)[-1]
  if (has_empty(args)) {
    refuse_expr(sprintf("%s has an empty argument", called(name)), scope)
  }
  if (name == "n") {
    if (length(args)) {
      refuse_expr("`n()` takes no argument", scope)
    }
    count <- aggregated(list("count", scope$rows$columns[[1]]$id), scope)
    node <- list(kind = "integer", value = as_count(count), nullable = TRUE)
    node$expr <- expr
    return(node)
  }
  given <- if (is.null(names(args))) character(length(args)) else names(args)
  flag <- given == "na.rm"
  if (sum(!flag) != 1 || sum(flag) > 1 || !given[!flag] %in% c("", "x")) {
    message <- "%s takes one column or expression, and `na.rm`"
    refuse_expr(sprintf(message, called(name)), scope)
  }
  na_rm <- FALSE
  if (any(flag)) {
    na_rm <- translate(args[[which(flag)]], scope)$const
    if (!isTRUE(na_rm) && !isFALSE(na_rm)) {
      refuse_expr("`na.rm` must be TRUE or FALSE", scope)
    }
  }
  rows <- scope$rows
  rows$taker <- called(name)
  x <- translate(args[[which(!flag)]], rows)
  if (is_const(x)) {
    message <- "%s takes a column, and `%s` has none"
    refuse_expr(sprintf(message, called(name), shown(x$expr)), scope)
  }
  check_aggregate(name, x, scope)
  node <- if (is.null(scope$groups$inputs)) {
    aggregate_node(name, x, na_rm, scope)
  } else {
    window_node(name, x, na_rm, scope)
  }
  node$expr <- expr
  node
}

check_aggregate <- function(name, x, scope) {
  if (!x$kind %in% aggregates[[name]]) {
    message <- "%s does not take %s: `%s`"
    text <- sprintf(message, called(name), kinds[[x$kind]], shown(x$expr))
    refuse_expr(text, scope)
  }
  class <- x$column$template$attributes[["class"]]
  if (name %in% c("min", "max") && "factor" %in% class) {
    if (!"ordered" %in% class) {
      message <- "%s has no meaning for the factor `%s`, which is not ordered"
      refuse_expr(sprintf(message, called(name), shown(x$expr)), scope)
    }
  }
  if (name %in% c("mean", "median") && any(zutempo_class %in% class)) {
    message <- "%s is not defined for zutempo's types: `%s`"
    refuse_expr(sprintf(message, called(name), shown(x$expr)), scope)
  }
}

# An aggregate of `x`, a node on the rows, as a node on the groups.
aggregate_node <- function(name, x, na_rm, scope) {
  add <- adder(scope)
  if (name %in% c("first", "last")) {
    return(end_node(name, x, na_rm, add))
  }
  known <- if (na_rm) "true" else none_missing(x, add)
  node <- list(kind = x$kind, nullable = TRUE)
  if (name == "sum") {
    if (x$kind == "logical") {
      node$kind <- "integer"
      value <- as_count(add("sum", x$yes))
    } else if (x$kind == "double") {
      value <- add("sum", x$value)
    } else {
      node$kind <- if (x$kind == "duration") "duration" else "int64"
      value <- whole_sum(x, add)
    }
  } else {
    if (x$kind == "logical") {
      x <- as_number(x)
      x$column <- NULL # what it is there, it is not here
    }
    if (name %in% c("min", "max")) {
      node$kind <- x$kind
      value <- if (is.null(x$levels)) {
        add(name, x$value)
      } else {
        # The levels are in order, and not their text.
        list("at", level_vector(x), add(name, level_number(x)))
      }
    } else {
      engine <- c(mean = "avg", median = "med", sd = "stddev", var = "var")
      value <- add(engine[[name]], x$value)
      if (x$kind == "datetime") {
        # The engine's is a double, up to 64 nanoseconds off. A POSIXct is no finer.
        value <- list("as", "'TIMESTAMP", value)
      } else if (x$kind != "duration") {
        node$kind <- "double"
      }
    }
  }
  only_if(known, value, like_column(node, x))
}

# Whether no value was missing. The engine passes over those. In a factor so is text
# that is none of its levels, which a partition that Rayforce wrote can have (#66).
none_missing <- function(x, add) {
  if (!x$nullable) {
    return("true")
  }
  missing <- if (is.null(x$levels)) {
    missing_tree(x)
  } else {
    list("nil?", level_number(x))
  }
  list("==", add("sum", missing), "0")
}

# `node` with `value`, or NA where not all are `known`.
only_if <- function(known, value, node) {
  node$value <- if (identical(known, "true")) {
    value
  } else {
    list("if", known, value, null_literal(node))
  }
  node
}

# What R knows of the column that `x` is, for a node of the same kind.
like_column <- function(node, x) {
  if (node$kind == x$kind) {
    node$string <- x$string
    node$levels <- x$levels
    node$template <- x$column$template
  }
  node
}

null_literal <- function(node) {
  if (node$kind == "text") {
    return(if (isTRUE(node$string)) "\"\"" else list("as", "'SYM", "\"\""))
  }
  c(
    integer = "0Ni",
    int64 = "0Nl",
    double = "0Nf",
    date = "0Nd",
    datetime = "0Np",
    time = "0Nt",
    duration = "0Nn"
  )[[node$kind]]
}

# first() and last(). The engine's pass over nulls, but not over `false`: so they
# find out whether the first value is one.
end_node <- function(name, x, na_rm, add) {
  if (x$kind == "logical") {
    if (na_rm) {
      number <- add(name, three_valued(x))
      return(logical_node(list("==", number, "1i"), list("==", number, "0i")))
    }
    return(logical_node(add(name, x$yes), add(name, x$no)))
  }
  value <- add(name, x$value)
  node <- like_column(list(kind = x$kind, nullable = TRUE), x)
  if (!na_rm && x$nullable) {
    missing <- add(name, missing_tree(x))
    value <- list("if", missing, null_literal(node), value)
  }
  node$value <- value
  node
}

# A number of rows as R's integer.
as_count <- function(count) {
  list("as", "'I32", list("/", count, list("<=", count, "2147483647")))
}

# The sum of 64-bit integers, or NA if they cannot hold it. The engine's wraps
# round, and is then 2^64 or more from the same sum in doubles. `summed` gives the
# one that wraps round.
whole_sum <- function(x, add, summed = function(number) add("sum", number)) {
  if (x$kind == "integer") {
    return(add("sum", x$value)) # no table has rows enough
  }
  number <- if (x$kind == "duration") list("as", "'I64", x$value) else x$value
  total <- summed(number)
  double <- add("sum", list("as", "'F64", number))
  near <- list("<", list("abs", list("-", total, double)), "9e18")
  value <- list("if", near, total, "0Nl")
  if (x$kind == "duration") list("as", "'TIMESPAN", value) else value
}
