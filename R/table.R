#' Data frames in the engine
#'
#' `ray_table()` copies a data frame into the engine. `as.data.frame()` copies
#' it back.
#'
#' A copied table comes back as it went in, or `ray_table()` refuses it with a
#' `zuray_value_error` that names the column, and leaves nothing in the engine.
#' These are the types:
#'
#' | R | Engine | Refused |
#' | --- | --- | --- |
#' | logical | `B8` | `NA`; convert the column with [as.integer()] |
#' | integer | `I32` | |
#' | double | `F64` | `Inf`, `-Inf` |
#' | `int64` of zuint, `integer64` of bit64 | `I64` | |
#' | character | `SYM`, or `STR` if named in `strings` | `""` |
#' | factor | as character | `""` |
#' | [Date] | `DATE` | a part of a day |
#' | [POSIXct] | `TIMESTAMP` | before 1707-09-22 or after 2292-04-10 |
#' | [difftime] | `TIMESPAN` | more than 292 years |
#' | `hms::hms` | `TIME` | a part of a millisecond, more than 24 days |
#' | `instant` of zutempo | `TIMESTAMP` | as [POSIXct] |
#' | `plain_date` of zutempo | `DATE` | |
#' | `plain_time` of zutempo | `TIME` | a part of a millisecond |
#' | `duration` of zutempo | `TIMESPAN` | years, months, weeks; more than 292 years |
#'
#' Text that is not valid in its encoding is refused, and so are all other
#' types, such as lists, complex numbers, matrices and classes not in the table.
#'
#' The engine has one null for each type, and so:
#'
#' * `NaN` comes back as `NA`.
#' * `Inf` is refused, because the engine turns it into a null when it computes
#'   with it. `""` is refused because the engine cannot tell it from `NA`. With
#'   `lossy = "null"` both are stored as `NA`.
#'
#' Times of base R are stored to the nearest nanosecond. That is finer than a
#' `POSIXct` of today, which comes back equal. A `difftime` in another unit than
#' seconds is converted to seconds, and its last digit can change.
#'
#' A 64-bit integer column comes back as zuint's `int64`, also one that went in
#' as bit64's `integer64`: the values are the same, the class is not. zuint's
#' unsigned, 128-bit and decimal types have no engine type and are refused.
#'
#' The time zone of a `POSIXct`, the levels of a factor, the units of a
#' `difftime`, and row names stay on the R side, in the object `ray_table()`
#' returns. Attributes of the data frame itself, such as the groups of a grouped
#' tibble, are dropped.
#'
#' `character` columns are stored as symbols, each distinct string once for the
#' session. The engine joins on symbols only. Name columns of free text, with
#' few repeats, in `strings`: the engine frees that text with the table.
#'
#' @section Exact times:
#' Base R's times are doubles, and a double cannot hold a nanosecond of today.
#' Those of the [zutempo](https://pedrobtz.github.io/zutempo/) package are whole
#' nanoseconds, as the engine's are, so they pass without rounding.
#'
#' * A column that went in as one of zutempo's types comes back as that type.
#'   `times = "zutempo"` reads the others so too: a date as a `plain_date`, a
#'   time of day as a `plain_time`, a `POSIXct` as an `instant` and a `difftime`
#'   as a `duration`. An `instant` has no time zone.
#' * A `duration` keeps its length and not its fields. The engine stores one
#'   number, so `PT90M` comes back as `PT1H30M`, and `P1D` as `PT24H`.
#' * Where zutempo is not installed, zutempo's columns come back with a
#'   `zuray_zutempo_warning`. A tibble cannot hold a `duration` there, so
#'   `as_tibble()` stops with a `zuray_value_error`.
#' * The engine has times of day before midnight and after 24 hours, and dates
#'   outside the years -271,821 to 275,760. Read as zutempo's, they are a
#'   `zuray_value_error`.
#' * zutempo's `zoned_date_time` and `plain_date_time` are refused, because the
#'   engine stores no time zone. Its `plain_year_month` and `plain_month_day` have
#'   no engine type.
#'
#' @param df A data frame. Column names must be unique.
#' @param strings The names of character or factor columns to store as `STR`.
#' @param lossy `"error"`, or `"null"` to store `""` and infinite values as
#'   `NA`.
#' @param x A table from `ray_table()`.
#' @param row.names Row names to set. By default a table has those it came with.
#' @param optional Ignored.
#' @param ... For `as.data.frame()`, ignored. For `as_tibble()`, passed to
#'   tibble's method for data frames.
#' @param stringsAsFactors Whether text comes back as factors. One that was a
#'   factor gets its own levels.
#' @param times `NULL`, or `"zutempo"` to read all dates and times as zutempo's
#'   types, which needs that package. By default they come back as they went in.
#' @return `ray_table()` returns an engine handle. It keeps the table in the
#'   engine's memory until R collects it, and cannot be saved to a file.
#'   `as.data.frame()` returns a data frame, and `as_tibble()` a tibble.
#' @seealso [ray_eval()] to query a table with Rayfall.
#' @examples
#' trades <- data.frame(
#'   sym = c("AAPL", "MSFT", NA),
#'   price = c(187.2, 411.5, 188),
#'   time = as.POSIXct("2024-02-29 09:30:00", tz = "UTC") + 0:2
#' )
#' rt <- ray_table(trades)
#' rt
#' identical(as.data.frame(rt), trades)
#'
#' try(ray_table(data.frame(ok = c(TRUE, NA))))
#'
#' @examplesIf requireNamespace("zutempo", quietly = TRUE)
#' # To the nanosecond
#' exact <- data.frame(at = zutempo::instant("2024-02-29T09:30:00.123456789Z"))
#' as.data.frame(ray_table(exact))
#' as.data.frame(rt, times = "zutempo")
#' @export
ray_table <- function(df, strings = NULL, lossy = "error") {
  call <- sys.call()
  if (!is.data.frame(df)) {
    zuray_abort("`df` must be a data frame", "argument", call)
  }
  lossy <- check_choice(lossy, c("error", "null"), "lossy", call)
  frame_in(df, strings, lossy == "null", call)
}

# `of` names the data frame in messages when it is not the only one.
frame_in <- function(df, strings, lossy, call, of = "") {
  names <- check_names(attr(df, "names", exact = TRUE), of, call)
  strings <- check_strings(strings, names, call)
  rows <- .row_names_info(df, 2L)
  fix <- if (of == "") {
    "`lossy = \"null\"` stores it as NA"
  } else {
    "`ray_table()` with `lossy = \"null\"` stores it as NA"
  }
  subjects <- lapply(names, function(name) {
    subject(sprintf("column `%s`%s", name, of), name, fix, call)
  })
  if (length(names) == 0 && rows > 0) {
    message <- paste0("a table without columns has no rows", of)
    zuray_abort(message, "argument", call)
  }

  # Every column passes before the first one is copied: a refused table leaves
  # nothing in the engine, not even symbols.
  plans <- vector("list", length(names))
  for (i in seq_along(names)) {
    x <- .subset2(df, i)
    plan <- column_plan(x, subjects[[i]], names[i] %in% strings)
    count <- count_values(plan$data)
    if (count != rows) {
      problem <- "has %.0f values for %.0f rows"
      refuse(subjects[[i]], sprintf(problem, count, rows))
    }
    check_column(plan, lossy, subjects[[i]])
    plans[[i]] <- plan
  }

  columns <- list()
  on.exit(lapply(columns, handle_release))
  for (i in seq_along(plans)) {
    columns[[i]] <- copy_in(plans[[i]], lossy, subjects[[i]])
  }
  template <- list(
    columns = lapply(plans, `[[`, "template"),
    row_names = if (.row_names_info(df) > 0) attr(df, "row.names")
  )
  engine_value(.Call(zuray_table_new, columns, names, template), call)
}

#' @rdname ray_table
#' @export
as.data.frame.zuray_table <- function(
  x,
  row.names = NULL,
  optional = FALSE,
  ...,
  stringsAsFactors = FALSE,
  times = NULL
) {
  call <- sys.call()
  times <- check_times(times, call)
  df <- frame_out(x, call, isTRUE(stringsAsFactors), times)
  if (!is.null(row.names)) {
    attr(df, "row.names") <- .set_row_names(nrow(df))
    row.names(df) <- row.names
  }
  df
}

#' @rdname ray_table
#' @exportS3Method tibble::as_tibble
as_tibble.zuray_table <- function(x, ..., times = NULL) {
  if (is.null(times)) {
    call <- sys.call()
    info <- table_info(x, call)
    check_tibble(info$names, info$template$columns, call)
  }
  tibble::as_tibble(as.data.frame(x, times = times), ...)
}

# A duration is a list of ten vectors. Without zutempo's methods tibble does not
# take it, or inside I() takes the ten for rows. `templates` are the columns'.
check_tibble <- function(names, templates, call) {
  for (i in seq_along(names)) {
    class <- templates[[i]]$attributes[["class"]]
    if (zutempo_class[["TIMESPAN"]] %in% class && !has_zutempo()) {
      name <- names[i]
      problem <- paste(
        "is a duration, which a tibble cannot hold without the zutempo package,",
        "version 0.1.0 or later; install it from https://pedrobtz.r-universe.dev,",
        "or use `as.data.frame()`"
      )
      refuse(subject(sprintf("column `%s`", name), name, "", call), problem)
    }
  }
}

#' @export
print.zuray_table <- function(x, ...) {
  cat("<zuray table>\n", format(x), "\n", sep = "")
  invisible(x)
}

# The column names, engine types, number of rows and template of a table's
# handle.
table_info <- function(x, call = NULL) {
  info <- engine_value(.Call(zuray_table_info, x), call)
  refuse_name <- function(at, problem) {
    label <- sprintf("the name of column %.0f", at)
    refuse(subject(label, NULL, "", call), problem)
  }
  if (inherits(info, "zuray_misfit")) {
    # The row is the column's place here.
    refuse_name(info$row, "has a NUL byte, which R cannot hold")
  }
  # R has functions, sprintf() for one, that take no string of bytes.
  bytes <- which(Encoding(info$names) == "bytes")
  if (length(bytes)) {
    refuse_name(bytes[1], "is not valid text")
  }
  info
}

# table_info() of a query's result. That has no template of its own, so `columns`
# are the query's: see new_query(). `empty` says which are to be made anew.
result_info <- function(x, call, columns = NULL) {
  info <- table_info(x, call)
  info$empty <- logical(length(info$types))
  if (!is.null(columns)) {
    # Where the engine computes row by row, no rows give a list.
    info$empty <- info$rows == 0 & info$types == "LIST"
    info$types[info$empty] <- vapply(columns[info$empty], `[[`, "", "type")
    info$names <- column_names(columns)
    # What R knew of one type says nothing of another.
    templates <- Map(
      function(column, type) if (column$type == type) column$template,
      columns,
      info$types
    )
    info$template <- list(columns = unname(templates))
  }
  info
}

# The data frame of a table's handle. `times` is check_times()'s answer, and
# `columns` are result_info()'s.
frame_out <- function(x, call, factors = FALSE, times = FALSE, columns = NULL) {
  info <- result_info(x, call, columns)
  empty <- info$empty
  if (info$rows > .Machine$integer.max) {
    message <- "a data frame cannot have the %.0f rows of the table"
    zuray_abort(sprintf(message, info$rows), "value", call, column = NULL)
  }
  templates <- info$template$columns
  exact <- vapply(
    seq_along(info$types),
    function(i) is_exact(info$types[i], templates[[i]], times),
    NA
  )
  columns <- lapply(seq_along(info$names), function(i) {
    name <- info$names[i]
    subject <- subject(sprintf("column `%s`", name), name, "", call)
    type <- info$types[i]
    at <- i
    if (empty[i]) {
      x <- eval_handle(sprintf("(as '%s [])", type), call = call)
      at <- 0L # a vector, not a column
    }
    copy_out(x, at, type, subject, templates[[i]], factors, exact[i])
  })
  load_methods(info$types, exact, call)
  names(columns) <- info$names
  rows <- info$template$row_names
  attr(columns, "row.names") <- if (is.null(rows)) {
    .set_row_names(info$rows)
  } else {
    rows
  }
  class(columns) <- "data.frame"
  columns
}
