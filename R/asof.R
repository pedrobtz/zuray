#' Match each row to the latest earlier one
#'
#' `ray_asof_join()` puts beside each row of `x` the last row of `y` at or before
#' its time, among those with the same values in the columns named in `on`. For
#' each trade that is the quote that was in force.
#'
#' @section Result:
#' The rows are those of `x`, in their order, each once. The columns are those of
#' `x` and then those of `y` without its keys. A row without a match has `NA` in the
#' columns of `y`. The time is the one in `x`; to have the other one too, give `y` a
#' copy of it under another name with [ray_select()].
#'
#' A column in both tables that is no key is a `zuray_argument_error`: give one
#' another name with [ray_select()].
#'
#' @section Matching:
#' * The time of a match is the same or earlier, to the nanosecond.
#' * Of several rows of `y` with that time the last one in `y` counts. Neither table
#'   needs to be sorted.
#' * `NA` matches nothing, not even `NA`, in a key or in a time. In [ray_join()] it
#'   does.
#' * A value of `y` that is `NA` is given as `NA`. An earlier one is not looked for;
#'   [ray_filter()] takes such rows of `y` away before.
#'
#' @section Types:
#' The times are date-times, dates, times of day, durations or integers. Keys are
#' compared as [ray_join()] does. But an as-of join takes no double, as a time or as
#' a key, and no text that [ray_table()] has stored with `strings`. These are a
#' `zuray_argument_error`.
#'
#' @section Speed and Ctrl-C:
#' Where the times of `y` are in no order the join makes a sorted copy of it first. So
#' there is no need to sort either table, but the engine takes memory for that copy.
#' With ten million rows in each table, on one computer, a join took half a second for
#' rows in the order of time and two seconds for rows in no order. Ctrl-C stops it at
#' any point.
#'
#' This holds for a `y` from [ray_open()] as well. A store with the rows of each date
#' in order of symbol, and only then of time, is not in the order of time. So the
#' join reads all columns of `y` into memory. [ray_select()] and [ray_filter()] before
#' it leave only the columns and dates that are needed.
#'
#' @param x,y Tables from [ray_table()], or queries. They can be the same table.
#' @param on The names of the columns to match exactly, as strings. `NULL` makes all
#'   rows of `y` candidates.
#' @param by_time The name of the column with the time, in both tables.
#' @return A query, as from [ray_filter()].
#' @seealso [ray_window_join()] for all rows of `y` near a time, [ray_join()] for
#'   equal keys alone, and [ray_collect()] to run a query.
#' @examples
#' start <- as.POSIXct("2026-01-05 09:30:00", tz = "UTC")
#' trades <- ray_table(data.frame(
#'   sym = c("AAA", "BBB", "AAA"),
#'   time = start + c(1, 2, 5),
#'   price = c(10.1, 20.3, 10.2)
#' ))
#' quotes <- ray_table(data.frame(
#'   sym = c("AAA", "AAA", "BBB"),
#'   time = start + c(0, 5, 3),
#'   bid = c(10, 10.1, 20.2)
#' ))
#'
#' ray_asof_join(trades, quotes, on = "sym", by_time = "time") |>
#'   ray_collect()
#'
#' # With the time of the quote.
#' ray_select(quotes, sym, time, bid, quoted = time) |>
#'   ray_asof_join(x = trades, on = "sym", by_time = "time") |>
#'   ray_collect()
#' @export
ray_asof_join <- function(x, y, on, by_time) {
  call <- sys.call()
  x <- as_query(x, call, "x")
  y <- as_query(y, call, "y")
  args <- c(on = "on", by_time = "by_time", x = "x", y = "y")
  check_given(missing(on), missing(by_time), args, call)
  keys <- time_keys(x, y, on, by_time, args, call)
  sides <- join_sides(x, y, keys$names, TRUE, call, keys$type_of)
  # The keys come first, unlike in the engine's other joins.
  y <- in_order("y", sides$keys[length(sides$keys)])
  joined <- list("asof-join", name_vector(sides$keys), sides$x, y)
  tree <- list(list("fn", "[y]", joined), sides$y)
  new_query(tree, sides$columns, sides$ids)
}

# The table `y`, a name, sorted by the column `time` unless it is in order as it is.
# The engine joins far faster then: if the times of a key are in no order, it sorts
# both tables itself, on one thread. The rows matched are the same, for `xasc` keeps
# the order of equal rows, and so the last of them.
#
# Not by the keys too. That is faster for few keys, but `xasc` by two columns or more
# leaves an index on the first, in which the join looks for each symbol from the
# start: for 100,000 of them that took 16 seconds.
in_order <- function(y, time) {
  id <- paste0("'", time)
  times <- list("as", "'I64", list("at", y, id))
  # Of fewer than two times this is null, which is not above 0.
  ordered <- list(">=", list("min", list("deltas", times)), "0")
  list("if", ordered, y, list("xasc", y, id))
}

# `args` are the names of the verb's arguments, for messages.
check_given <- function(no_keys, no_time, args, call) {
  if (no_keys) {
    message <- "`%s` must be column names, or NULL to match by time alone"
    zuray_abort(sprintf(message, args[["on"]]), "argument", call)
  }
  if (no_time) {
    refuse_time_name(args[["by_time"]], call)
  }
}

refuse_time_name <- function(arg, call) {
  message <- "`%s` must be the name of one column, as a string"
  zuray_abort(sprintf(message, arg), "argument", call)
}

# The keys of an as-of or window join, the time last: their `names`, and `type_of`,
# which gives the type to match a pair of them by.
time_keys <- function(x, y, on, by_time, args, call) {
  if (!is.character(by_time) || length(by_time) != 1) {
    refuse_time_name(args[["by_time"]], call)
  }
  in_both <- function(names, arg) {
    where <- sprintf(" in `%s`", args[c("x", "y")])
    columns_named(names, y$columns, arg, call, where[2])
    column_names(columns_named(names, x$columns, arg, call, where[1]))
  }
  time <- in_both(by_time, args[["by_time"]])
  names <- if (length(on) || !(is.null(on) || is.character(on))) {
    in_both(on, args[["on"]])
  }
  if (time %in% names) {
    message <- "`%s` is in `%s` and in `%s`; a time matches an earlier one"
    text <- sprintf(message, time, args[["on"]], args[["by_time"]])
    zuray_abort(text, "argument", call)
  }
  type_of <- function(x, y, call) {
    if (x$name == time) {
      args[["on"]] <- args[["by_time"]]
      time_type(x, y, args, call)
    } else {
      exact_type(x, y, args, call)
    }
  }
  list(names = c(names, time), type_of = type_of)
}

# These joins read a key as an integer. The engine refuses a double, and text that
# is not in symbols.
exact_type <- function(x, y, args, call) {
  type <- common_type(x, y, call, args)
  if (!type %in% c("F64", "STR")) {
    return(type)
  }
  message <- if (type == "F64") {
    "`%s`: `%s` is a double in `%s`, which this join does not match; use an integer"
  } else {
    paste(
      "`%s`: `%s` is stored as strings in `%s`, which this join does not match;",
      "leave it out of `strings` in `ray_table()`"
    )
  }
  side <- if (x$type == type) "x" else "y"
  text <- sprintf(message, args[["on"]], x$name, args[[side]])
  zuray_abort(text, "argument", call)
}

# One type for both times. Rayforce as it is published orders the bits of a double,
# wrongly below 0, and reads an integer of 32 bits as one of 64; patch 0018 mends both.
time_type <- function(x, y, args, call) {
  kinds_taken <- c("datetime", "date", "time", "duration", "integer", "int64")
  for (column in list(x, y)) {
    kind <- column_kind(column)
    if (is.null(kind) || !kind %in% kinds_taken) {
      message <- paste(
        "`%s`: `%s` is %s; a time is a date-time, a date, a time of day,",
        "a duration or an integer"
      )
      type <- if (is.null(kind)) column$type else kinds[[kind]]
      zuray_abort(
        sprintf(message, args[["on"]], x$name, type),
        "argument",
        call
      )
    }
  }
  type <- common_type(x, y, call, args)
  if (type == "I32") "I64" else type
}
