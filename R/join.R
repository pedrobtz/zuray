#' Join two tables
#'
#' `ray_join()` puts beside each row of `x` the rows of `y` that have the same
#' values in the columns named in `on`.
#'
#' An inner join keeps the rows of `x` that have a match, and a left join all of
#' them, with `NA` in the columns of `y` where there is none. A row with more than
#' one match is repeated for each.
#'
#' @section Keys:
#' The columns in `on` have the same name in both tables; [ray_select()] can give
#' one another name. `NA` matches `NA`, as in [merge()]. A key is taken from `x`,
#' with its type, time zone and levels, and is compared as R would:
#'
#' * An integer matches the equal double or `int64`, and `TRUE` matches 1. An
#'   `int64` and a double are a `zuray_argument_error`, because a double is not
#'   exact above 2^53. `ray_select(x, k = k / 1)` makes a double of an `int64`.
#' * A factor is compared by its text, with text or a factor of any levels.
#' * Date-times match when they are the same moment, in any time zone, and also one
#'   of zutempo's `instant`s, to the nanosecond.
#' * Keys of two other types, such as a date and a date-time, are a
#'   `zuray_argument_error`.
#'
#' @section Result:
#' The columns are those of `x` and then those of `y` without its keys. A column in
#' both tables that is no key is a `zuray_argument_error`: give one another name
#' with [ray_select()]. The rows are in no particular order; [ray_arrange()] sorts
#' them.
#'
#' @param x,y Tables from [ray_table()], or queries. They can be the same table.
#' @param on The names of the columns to match, as strings.
#' @param how `"inner"` or `"left"`.
#' @return A query, as from [ray_filter()].
#' @seealso [ray_collect()] to run a query.
#' @examples
#' trades <- ray_table(data.frame(sym = c("AAA", "BBB", "CCC"), qty = 1:3))
#' names <- ray_table(data.frame(sym = c("AAA", "BBB"), name = c("Aa", "Bb")))
#'
#' ray_join(trades, names, on = "sym") |> ray_collect()
#' ray_join(trades, names, on = "sym", how = "left") |>
#'   ray_arrange(sym) |>
#'   ray_collect()
#' @export
ray_join <- function(x, y, on, how = c("inner", "left")) {
  call <- sys.call()
  x <- as_query(x, call, "x")
  y <- as_query(y, call, "y")
  if (missing(on)) {
    zuray_abort("`on` must be column names, as strings", "argument", call)
  }
  how <- if (missing(how)) {
    "inner"
  } else {
    check_choice(how, c("inner", "left"), "how", call)
  }
  sides <- join_sides(x, y, on, how == "left", call)
  tree <- list(paste0(how, "-join"), sides$x, sides$y, name_vector(sides$keys))
  new_query(tree, sides$columns, sides$ids)
}

# Two queries as the engine's joins take them, which match columns of one name:
#   * x, y: the tables, as trees. The keys have the same names in both, `keys`, and
#     no other name is in both.
#   * columns, ids: those of a query on the joined table, for new_query().
# `gaps` is whether a row of `x` can be without a match, so that `y` needs nulls.
# `type_of` gives the type to match two keys by, or refuses them.
join_sides <- function(x, y, on, gaps, call, type_of = common_type) {
  x_keys <- columns_named(on, x$columns, "on", call, " in `x`")
  columns_named(on, y$columns, "on", call, " in `y`")
  names <- column_names(x_keys)
  rest <- setdiff(column_names(y$columns), names)
  both <- intersect(rest, column_names(x$columns))
  if (length(both)) {
    message <- paste(
      "`%s` is a column of both tables and not in `on`; `ray_select()` gives one",
      "of them another name"
    )
    zuray_abort(sprintf(message, both[1]), "argument", call)
  }

  # Both queries begin with `c1`. So the columns of `y` get the names after those of
  # `x`, but for a key, which gets the one that it has there.
  y <- nested(y)
  ids <- x$ids
  y$columns <- lapply(y$columns, function(column) {
    key <- match(column$name, names)
    if (is.na(key)) {
      ids <<- ids + 1L
      column$id <- sprintf("c%d", ids)
    } else {
      column$id <- x_keys[[key]]$id
    }
    column
  })
  if (identical(y$from[[1]], "xcol")) {
    y$from <- y$from[[2]] # it gives names too
  }
  y$from <- list("xcol", y$from, name_vector(column_ids(y$columns)))

  x <- nested(x)
  x_values <- own_values(x$columns)
  y_values <- own_values(y$columns)
  keys <- column_ids(x_keys)
  for (i in seq_along(keys)) {
    y_key <- y$columns[[match(names[i], column_names(y$columns))]]
    pair <- as_type(x_keys[[i]], y_key, type_of(x_keys[[i]], y_key, call))
    if (!is.null(pair)) {
      # Columns of one type to match by, beside the key of `x`. They come first: of
      # a column made before it in a `select`, the engine's `as` gives a list where
      # there are no rows.
      helper <- sprintf("k%d", i)
      x_values <- c(structure(pair[1], names = helper), x_values)
      y_values[[keys[i]]] <- NULL
      y_values <- c(structure(pair[2], names = helper), y_values)
      keys[i] <- helper
    }
  }
  added <- Filter(function(column) !column$name %in% names, y$columns)
  if (gaps) {
    for (i in seq_along(added)) {
      # A logical has no null, and nor has a byte.
      if (added[[i]]$type %in% c("B8", "U8")) {
        id <- added[[i]]$id
        y_values[[id]] <- list("as", "'I32", id)
        if (added[[i]]$type == "B8" && is.null(added[[i]]$template)) {
          # From a query or from Rayforce, so only its type said what it is.
          added[[i]]$template <- logical_template
        }
        added[[i]]$type <- "I32"
      }
    }
  }
  columns <- lapply(c(x$columns, added), function(column) {
    column$value <- column$id
    column
  })
  list(
    x = with_values(x$from, x$columns, x_values),
    y = with_values(y$from, y$columns, y_values),
    keys = keys,
    columns = columns,
    ids = ids
  )
}

# For each column its own name, as a `select` has it.
own_values <- function(columns) {
  ids <- column_ids(columns)
  structure(as.list(ids), names = ids)
}

# The table `from` with `values`, unless those are what it has.
with_values <- function(from, columns, values) {
  if (identical(values, own_values(columns))) {
    return(from)
  }
  list("select", rayfall_dict(c(list(from = from), values)))
}

# The type to match the keys `x` and `y` by, two columns. `args` are the names of
# the verb's arguments, for messages.
common_type <- function(x, y, call, args = c(on = "on", x = "x", y = "y")) {
  given <- list(column_kind(x), column_kind(y))
  known <- !vapply(given, is.null, NA)
  numeric <- all(known) && all(unlist(given) %in% numbers)
  if (!all(known) || !numeric && given[[1]] != given[[2]]) {
    type <- function(column, kind) {
      if (is.null(kind)) {
        paste("of the engine type", column$type)
      } else {
        kinds[[kind]]
      }
    }
    message <- "`%s`: `%s` is %s in `%s` and %s in `%s`, which do not match"
    text <- sprintf(
      message,
      args[["on"]],
      x$name,
      type(x, given[[1]]),
      args[["x"]],
      type(y, given[[2]]),
      args[["y"]]
    )
    zuray_abort(text, "argument", call)
  }
  types <- c(x$type, y$type)
  if (types[1] == types[2]) {
    return(types[1])
  }
  if (all(c("I64", "F64") %in% types)) {
    message <- paste(
      "`%s`: `%s` is an int64 in one table and a double in the other;",
      "`ray_select()` makes a double of it with `%s / 1`"
    )
    zuray_abort(
      sprintf(message, args[["on"]], x$name, x$name),
      "argument",
      call
    )
  }
  # The wider of the two. Text that is not in symbols does not become one, for
  # those stay in the engine for good.
  intersect(c("STR", "F64", "I64", "I32"), types)[1]
}

# Two columns as trees of one type. NULL when both have it.
as_type <- function(x, y, type) {
  if (x$type == type && y$type == type) {
    return(NULL)
  }
  lapply(list(x, y), function(column) {
    if (column$type == type) {
      column$id
    } else {
      list("as", paste0("'", type), column$id)
    }
  })
}
