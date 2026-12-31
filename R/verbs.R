#' Choose rows, columns and their order
#'
#' `ray_filter()` keeps the rows where a condition is `TRUE`. `ray_select()` keeps
#' columns, and computes new ones. `ray_arrange()` sorts the rows.
#'
#' Each adds a step to a query, and [ray_collect()] runs it. A mistake in an
#' expression is an error at once. A value from R is the one it is now, not the
#' one it is when the query runs.
#'
#' @section Expressions:
#' An expression is R code. It is translated to Rayfall, the engine's language,
#' and gives the answer that R would give. These functions have a translation:
#'
#' * `+`, `-`, `*`, `/`, `^`, `%%` and `%/%`, for numbers and logicals. `^` takes no
#'   `int64`; `x / 1` is a double;
#' * `==`, `!=`, `<`, `<=`, `>` and `>=`, for two values of the same type or two
#'   numbers;
#' * `&`, `|` and `!`, for logicals and numbers;
#' * `is.na()`;
#' * `%in%`, with values from R on its right, such as `c("a", "b")` or `1:5`.
#'
#' Any other function is a `zuray_argument_error` that names it. A part that needs
#' no column can be computed before: `from <- as.Date("2026-01-05")`, then
#' `ray_filter(rt, day >= from)`.
#'
#' A name is a column, or else a variable of the function that calls the verb. In a
#' function of yours that passes its `...` on to a verb, that is this function and
#' not its caller. The variable must be one value, except after `%in%`.
#'
#' As in R, a comparison with `NA` is `NA`, and an integer result out of range is
#' `NA`, though without R's warning. These points differ:
#'
#' * The engine has no infinite number. A result that would be infinite, such as
#'   `x / 0`, is `NA`. `Inf` in an expression is a `zuray_value_error`. So is
#'   `1 / 0`: a part that has no column is computed by R. And so is `""` as a new
#'   column, which the engine cannot tell from `NA`; `x == ""` works.
#' * Text is compared and sorted by its bytes in UTF-8, as R does in the C locale:
#'   `"B"` comes before `"a"`. A factor is compared as text, and only for
#'   equality.
#' * An `int64` mixes with a double only when that is one whole number from R.
#'   `x / 1` turns an `int64` into a double.
#' * `%in%` compares a `difftime` as a duration, as `==` does: 60 minutes are in
#'   `as.difftime(1, units = "hours")`. R's `%in%` compares only the numbers.
#' * `%in%` looks at each value in turn for a column stored as `STR`, so a long
#'   set is slow there. See `strings` in [ray_table()].
#' * `^` can differ from R in the last digit.
#' * `%%` of doubles is the exact remainder. R rounds on the way, differently on
#'   each kind of machine, so its last digits can differ. As in R, `%/%` is not
#'   reliable where the quotient of two doubles is beyond 2^53.
#'
#' @param .rt A table from [ray_table()], or a query. The dot leaves other names
#'   free for new columns. For one called `.`, `.r` or `.rt`, write `.rt = ` before
#'   the table.
#' @param expr A condition on the columns. Rows where it is `NA` are dropped.
#' @param ... For `ray_select()`, columns to keep and `name = expression` for new
#'   ones, in the order of the result. All expressions see the columns of
#'   `.rt`, not each other.
#'
#'   For `ray_arrange()`, what to sort by: columns or expressions, the first the
#'   most important. `desc()` around one sorts from high to low. Rows with equal
#'   keys keep their order. `NA` comes last, also with `desc()`. A factor sorts by
#'   its levels.
#' @return A query, an object of class `zuray_query`. Printing one shows its
#'   Rayfall.
#' @seealso [ray_collect()] to run a query and [ray_explain()] to see it.
#' @examples
#' trades <- data.frame(
#'   sym = c("AAA", "BBB", "AAA", "CCC"),
#'   price = c(10.1, 20.3, NA, 7),
#'   qty = c(100L, 50L, 200L, 75L)
#' )
#' rt <- ray_table(trades)
#'
#' limit <- 60
#' ray_collect(ray_filter(rt, qty > limit & !is.na(price)))
#' ray_collect(ray_select(rt, sym, value = price * qty))
#' ray_collect(ray_arrange(rt, sym, desc(qty)))
#'
#' try(ray_filter(rt, startsWith(sym, "A")))
#' @export
ray_filter <- function(.rt, expr) {
  call <- sys.call()
  env <- parent.frame()
  q <- as_query(.rt, call)
  if (missing(expr)) {
    zuray_abort("`expr` must be a condition on the columns", "argument", call)
  }
  scope <- new_scope(q$columns, env, call)
  node <- as_node(translate(substitute(expr), scope), scope)
  if (node$kind != "logical") {
    message <- "the condition must be logical, and `%s` is %s"
    refuse_expr(sprintf(message, shown(node$expr), kinds[[node$kind]]), scope)
  }
  if (is_projected(q)) {
    q <- nested(q)
  }
  where <- all_of(q$where, node$yes)
  q$where <- if (!identical(where, "true")) where
  q
}

#' @rdname ray_filter
#' @export
ray_select <- function(.rt, ...) {
  call <- sys.call()
  env <- parent.frame()
  q <- as_query(.rt, call)
  exprs <- captured(substitute(list(...)), call)
  if (length(exprs) == 0) {
    zuray_abort("`...` must name at least one column", "argument", call)
  }
  if (is_projected(q)) {
    q <- nested(q)
  }
  with_columns(q, exprs, new_scope(q$columns, env, call))
}

# `q` with the columns that a verb's expressions give, after those in `before`.
with_columns <- function(q, exprs, scope, before = list()) {
  given <- names(exprs)
  columns <- before
  for (i in seq_along(exprs)) {
    node <- as_node(translate(exprs[[i]], scope), scope)
    name <- if (!is.null(given) && nzchar(given[i])) {
      given[i]
    } else {
      node$column$name
    }
    if (is.null(name)) {
      message <- "a new column needs a name: `name = %s`"
      refuse_expr(sprintf(message, shown(exprs[[i]])), scope)
    }
    if (isTRUE(node$empty)) {
      refuse(
        subject(sprintf("column `%s`", name), name, "", scope$call),
        "is an empty string, which the engine cannot tell from NA; use NA instead"
      )
    }
    column <- output(node)
    column$name <- name
    # A column that is passed on keeps its name in the query. Each has its own, for
    # in a `select` the engine reads a name as the column just made, if there is one.
    if (is.null(column$id) || column$id %in% column_ids(columns)) {
      q$ids <- q$ids + 1L
      column$id <- sprintf("c%d", q$ids)
    }
    columns <- c(columns, list(column))
  }
  names <- check_names(column_names(columns), "", scope$call)
  q$columns <- renamed(columns, names)
  q
}

renamed <- function(columns, names) {
  for (i in seq_along(columns)) {
    columns[[i]]$name <- names[i]
  }
  columns
}

# The expressions in `...`.
captured <- function(dots, call) {
  exprs <- as.list(dots)[-1]
  if (has_empty(exprs)) {
    zuray_abort("`...` has an empty argument", "argument", call)
  }
  exprs
}

kind_types <- c(
  logical = "B8",
  integer = "I32",
  double = "F64",
  int64 = "I64",
  text = "SYM",
  date = "DATE",
  datetime = "TIMESTAMP",
  time = "TIME",
  duration = "TIMESPAN"
)

# What says of the engine's integers that they are logicals with NA.
logical_template <- list(attributes = NULL, storage = "logical")

# A node as a column of a query's result.
output <- function(node) {
  if (!is.null(node$column)) {
    column <- node$column
    column$value <- column$id
    return(column)
  }
  value <- node$value
  template <- row_free(node$template)
  type <- kind_types[[node$kind]]
  if (node$kind == "logical") {
    value <- node$yes
    if (node$nullable) {
      # The engine's logical has no null.
      value <- three_valued(node)
      type <- "I32"
      template <- logical_template
    }
  } else if (isTRUE(node$string)) {
    type <- "STR"
  } else if (identical(node$string, NA)) {
    # Text from R, which as the engine writes it is a string.
    value <- list("as", "'SYM", value)
  }
  if (isTRUE(node$fixed)) {
    # One value for all rows. On its own it loses its type where there are none.
    value <- list("if", "true", value, value)
  }
  list(value = value, type = type, template = template)
}

#' @rdname ray_filter
#' @export
ray_arrange <- function(.rt, ...) {
  call <- sys.call()
  env <- parent.frame()
  q <- nested(as_query(.rt, call))
  exprs <- captured(substitute(list(...)), call)
  if (length(exprs) == 0) {
    zuray_abort("`...` must have at least one key to sort by", "argument", call)
  }
  if (!is.null(names(exprs))) {
    message <- "a key to sort by takes no name: `%s`"
    given <- names(exprs)[nzchar(names(exprs))][1]
    zuray_abort(sprintf(message, given), "argument", call)
  }
  scope <- new_scope(q$columns, env, call)
  keys <- lapply(exprs, function(expr) {
    order <- "asc"
    if (
      is.call(expr) && identical(expr[[1]], quote(desc)) && length(expr) == 2
    ) {
      order <- "desc"
      expr <- expr[[2]]
    }
    node <- translate(expr, scope)
    if (is_const(node)) {
      message <- "`%s` is the same for all rows; sort by a column"
      refuse_expr(sprintf(message, shown(expr)), scope)
    }
    c(sort_key(node), order = order)
  })
  # One that reads no column, such as `is.na(x)` where `x` has no NA, is one value to
  # the engine, which it cannot sort by.
  ids <- column_ids(q$columns)
  keys <- Filter(function(key) reads_any(key$value, ids), keys)
  if (length(keys)) sorted(q, keys) else q
}

# `q` sorted by `keys`, each a sort_key() with its `order`.
sorted <- function(q, keys) {
  helpers <- list()
  sorts <- list()
  # `value` may be a column's name or need a helper column, for the engine sorts
  # by columns alone.
  sort_by <- function(value, order) {
    if (!is.character(value)) {
      name <- sprintf("k%d", length(helpers) + 1L)
      helpers[[name]] <<- value
      value <- name
    }
    sorts <<- c(sorts, structure(list(value), names = order))
  }
  for (key in keys) {
    # To the engine null is below every value: first, unless from high to low.
    if (key$nullable && key$order == "asc") {
      sort_by(list("nil?", key$value), "asc")
    }
    sort_by(key$value, key$order)
  }
  ids <- column_ids(q$columns)
  from <- list(from = q$from)
  q$from <- if (length(helpers)) {
    made_first(from, helpers, ids, sorts)
  } else {
    select_tree(c(from, sorts))
  }
  q
}

# What the engine is to sort by, for a node.
sort_key <- function(node) {
  if (node$kind == "logical") {
    value <- if (node$nullable) three_valued(node) else node$yes
    return(list(value = value, nullable = node$nullable))
  }
  if (!is.null(node$levels)) {
    return(list(value = level_number(node), nullable = TRUE))
  }
  value <- node$value
  if (node$kind == "double") {
    # The engine puts -0 before 0, and this makes 0 of both.
    value <- list("+", value, "0.0")
  }
  list(value = value, nullable = node$nullable)
}

# The levels of a factor in the engine, and the place in them of each value.
level_vector <- function(node) {
  levels <- rayfall_value(node$levels, vector = TRUE)
  if (isTRUE(node$string)) list("as", "'STR", levels) else levels
}

level_number <- function(node) list("find", level_vector(node), node$value)
