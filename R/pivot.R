#' Put groups side by side
#'
#' `ray_pivot()` makes a wide table: one row for each group of `rows`, one new column
#' for each value of `cols`, and in the cells `fun` of `value`.
#'
#' It gives what `ray_group(rt, c(rows, cols), fun(value))` gives, in another shape.
#' An aggregate is `NA` where a value is `NA`, as there. To leave those out, take
#' them away before: `ray_filter(rt, !is.na(price))`.
#'
#' A cell for which there are no rows has what `fun` gives for no values: 0 for
#' `sum` and `n`, and `NA` for the others.
#'
#' @section New columns:
#' The new columns come after those in `rows`, sorted by the values of `cols` as
#' [ray_arrange()] sorts them: a factor by its levels, and `NA` last. The names are
#' the values, written the same way in every session:
#'
#' * text and factors as they are, `NA` as `NA`, and logicals as `TRUE` and `FALSE`;
#' * numbers with the digits that they need, such as `100000` and `0.1`;
#' * a date as `2026-01-05`, a time of day as `09:30:00`, and a date-time in UTC as
#'   `2026-01-05T09:30:00Z`;
#' * a duration as a number, in the column's units, or in seconds if it is zutempo's.
#'
#' With more than one column in `cols` there is a new column for each combination
#' that the table has, and `_` joins the parts of its name. Two new columns of one
#' name, or one named like a column in `rows`, are a `zuray_argument_error`.
#'
#' The other verbs only add to a query. To know its columns, `ray_pivot()` reads the
#' distinct values of `cols` when it is called, and for that runs the query it is
#' given. The cells are computed by [ray_collect()].
#'
#' @param rt A table from [ray_table()], or a query.
#' @param rows The names of the columns whose groups are the rows, as strings.
#' @param cols The names of the columns whose values are the new columns, as strings.
#' @param value The name of the column to aggregate, a string.
#' @param fun One of the aggregates of [ray_group()], as its name: `sum` or `"sum"`.
#'   `n` counts the rows.
#' @return A query, as from [ray_filter()]. Its rows are in no particular order;
#'   [ray_arrange()] sorts them.
#' @seealso [ray_collect()] to run a query.
#' @examples
#' trades <- data.frame(
#'   sym = c("AAA", "BBB", "AAA", "BBB"),
#'   side = c("buy", "buy", "sell", "buy"),
#'   qty = c(100L, 50L, 200L, 75L)
#' )
#' rt <- ray_table(trades)
#'
#' ray_pivot(rt, rows = "sym", cols = "side", value = "qty", fun = sum) |>
#'   ray_arrange(sym) |>
#'   ray_collect()
#' @export
ray_pivot <- function(rt, rows, cols, value, fun) {
  call <- sys.call()
  env <- parent.frame()
  q <- as_query(rt, call, "rt")
  absent <- c(missing(rows), missing(cols), missing(value), missing(fun))
  if (any(absent)) {
    arg <- c("rows", "cols", "value", "fun")[absent][1]
    zuray_abort(sprintf("`%s` is missing", arg), "argument", call)
  }
  rows <- columns_named(rows, q$columns, "rows", call)
  cols <- columns_named(cols, q$columns, "cols", call)
  both <- intersect(column_names(rows), column_names(cols))
  if (length(both)) {
    message <- sprintf("`%s` is in both `rows` and `cols`", both[1])
    zuray_abort(message, "argument", call)
  }
  value <- columns_named(value, q$columns, "value", call)
  if (length(value) != 1) {
    zuray_abort("`value` must be one column name", "argument", call)
  }
  fun <- aggregate_named(substitute(fun), env, call)

  names <- pivot_names(q, cols, call)
  of <- " of the result"
  names <- check_names(c(column_names(rows), names), of, call)
  if (length(names) == length(rows)) {
    return(grouped(q, rows, list(), env, call)) # there are no rows
  }

  # One row for each cell that has any.
  cell <- if (fun == "n") {
    quote(n())
  } else {
    as.call(list(as.name(fun), as.name(value[[1]]$name)))
  }
  # Named apart from `cell`, for that is one name too.
  keys <- c(rows, cols)
  keys <- renamed(keys, as.character(seq_along(keys)))
  cells <- grouped(q, keys, list(cell = cell), env, call)
  spread(cells, length(rows), names, fun, call)
}

# The name of an aggregate, given as that or as something that has it.
aggregate_named <- function(expr, env, call) {
  name <- if (is.symbol(expr)) as.character(expr) else ""
  if (!name %in% names(aggregates)) {
    name <- eval(expr, env)
  }
  if (!is.character(name) || !isTRUE(name %in% names(aggregates))) {
    names <- paste0("`", names(aggregates), "`", collapse = ", ")
    message <- paste("`fun` must be the name of an aggregate:", names)
    zuray_abort(message, "argument", call)
  }
  name
}

# The names of the new columns, in their order.
pivot_names <- function(q, cols, call) {
  q <- nested(distinct_rows(q, cols, call))
  kinds <- vapply(q$columns, column_kind, "")
  q$columns <- lapply(q$columns, function(column) {
    kind <- column_kind(column)
    column <- passed_on(column)
    if (kind %in% c("integer", "int64", "datetime", "time")) {
      # The engine writes these exactly, and in one way.
      column$value <- list("as", "'STR", column$id)
      column$type <- "STR"
      column$template <- NULL
    } else if (any(zutempo_class %in% column$template$attributes[["class"]])) {
      column$template <- NULL
    }
    column
  })
  values <- run_query(q, call)
  parts <- Map(value_names, as.list(values), kinds)
  do.call(paste, c(unname(parts), sep = "_"))
}

# The distinct values of columns, sorted, NA last.
distinct_rows <- function(q, columns, call) {
  q <- nested(grouped(q, columns, list(), emptyenv(), call))
  scope <- list(call = call)
  keys <- lapply(q$columns, function(column) {
    node <- column_node(column, as.name(column$name), scope)
    c(sort_key(node), order = "asc")
  })
  sorted(q, keys)
}

# Values as text that is the same in every session. format() and as.character()
# follow options, the locale or the time zone.
value_names <- function(x, kind) {
  text <- switch(
    kind,
    double = ,
    duration = number_names(as.vector(unclass(x))),
    date = {
      day <- as.POSIXlt(x)
      year <- as.integer(day$year) + 1900L
      sprintf("%04d-%02d-%02d", year, as.integer(day$mon) + 1L, day$mday)
    },
    # From `2026.01.05D09:30:00.000000000`.
    datetime = paste0(
      gsub(".", "-", substr(x, 1, 10), fixed = TRUE),
      "T",
      sub("[.]?0+$", "", substring(x, 12)),
      "Z"
    ),
    time = sub("[.]?0+$", "", x),
    as.character(x)
  )
  text[is.na(x)] <- "NA"
  text
}

# With 15 digits, or 17 where two numbers would look the same.
number_names <- function(x) {
  x <- x + 0 # not -0
  values <- unique(x)
  text <- with_point(sprintf("%.15g", values))
  alike <- text %in% text[duplicated(text)]
  text[alike] <- with_point(sprintf("%.17g", values[alike]))
  text[match(x, values)]
}

# ---- the wide table -------------------------------------------------------------

# `cells` has one row for each cell: the first `rows` columns are those of the
# result, the last one is the value, and those between have the values in `names`.
# These are the names of the result.
spread <- function(cells, rows, names, fun, call) {
  columns <- cells$columns
  cell <- columns[[length(columns)]]
  kept <- columns[seq_len(rows)]
  cols <- columns[-c(seq_len(rows), length(columns))]
  new <- sprintf("c%d", cells$ids + seq_len(length(names) - rows))

  # `x` is the table of the cells. The distinct values of `cols` are in the order of
  # `names`, so beside them, as the column `p`, goes the id of the new column that each
  # makes. A join with this table gives every cell the column it belongs in.
  x <- nested(cells)
  x$from <- "x"
  header <- c(
    list(from = distinct_rows(x, cols, call)$from),
    own_values(cols),
    list(p = name_vector(new))
  )
  value <- cell$id
  fill <- function(id) id
  if (fun == "n") {
    fill <- function(id) list("if", list("nil?", id), "0i", id)
  }
  if (fun == "sum") {
    # An empty cell is null, and so is one that is NA. So each has a zero beside
    # it, in a column `n`, which is null only where the cell is empty.
    zero <- list(
      I32 = "0i",
      I64 = "0",
      F64 = "0.0",
      TIMESPAN = list("as", "'TIMESPAN", "0")
    )[[cell$type]]
    header$z <- name_vector(sub("c", "n", new))
    fill <- function(id) {
      empty <- list("and", list("nil?", id), list("nil?", sub("c", "n", id)))
      list("if", empty, zero, id)
    }
  }
  header <- select_tree(header)
  long <- list("inner-join", "x", header, name_vector(column_ids(cols)))
  if (fun == "sum") {
    part <- function(name, value) {
      entries <- c(list(from = "y"), own_values(kept), p = name)
      entries$v <- value
      select_tree(entries)
    }
    zeros <- part("z", list("if", "true", zero, zero))
    both <- list("union-all", part("p", value), zeros)
    long <- list(list("fn", "[y]", both), long)
    value <- "v"
  }
  wide <- list(
    "pivot",
    long,
    name_vector(column_ids(kept)),
    "'p",
    paste0("'", value),
    rayfall_function("first")
  )
  wide <- list(list("fn", "[x]", wide), query_tree(cells))

  cell$value <- NULL
  added <- lapply(new, function(id) {
    cell$id <- id
    cell$value <- fill(id)
    cell
  })
  columns <- renamed(c(kept, added), names)
  new_query(wide, columns, cells$ids + length(new))
}
