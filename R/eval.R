#' Run Rayfall source
#'
#' Rayfall is the query language of the Rayforce engine, a Lisp with prefix
#' calls such as `(+ 1 2)`. The engine starts on first use and stays until the
#' package is unloaded, and so do the variables that Rayfall code sets.
#'
#' Ctrl-C stops a running query. Its result is then always discarded, and R
#' gets an ordinary interrupt.
#'
#' Rayfall's `.sys.exec` and `.sys.cmd` do not run shell commands here; use
#' [system2()]. `exit` and `quit` are errors too. Other functions that touch
#' files, such as `.csv.write`, do work, so do not run source you do not trust.
#'
#' ## Values from R
#'
#' `...` gives up to 64 values names that the text can use. A data frame becomes a table,
#' a vector becomes a vector, and a vector of length one becomes a single value;
#' wrap it in [I()] to keep it a vector. `NULL` becomes the engine's null object.
#' A table from [ray_table()] is used as it is, without a copy, as is an engine
#' handle. The types, and what is refused, are those of [ray_table()].
#'
#' A name has its value in this text only. A variable that Rayfall code has set
#' under the same name keeps its own, also in the functions the text calls. A
#' name cannot be that of one of the engine's functions, nor that of a column of
#' a table in `...`: it would hide the column. A variable set with `let` ends
#' with the call too; `set` makes one that stays. `src` and `times` are arguments
#' of `ray_eval()`, so a value needs another name than those.
#'
#' Text becomes a symbol. Where Rayfall wants a string, such as a pattern for
#' `like`, convert it in the text: `(as 'STR x)`.
#'
#' @param src Rayfall source text, one string.
#' @param ... Values for the text, each with a name.
#' @param times `NULL`, or `"zutempo"` to read all dates and times of the result
#'   as the types of the zutempo package, to the nanosecond: see "Exact times" in
#'   [ray_table()].
#' @return The value of the last expression, as an R object:
#'
#'   * A table is a data frame, and a vector or a single value a vector. The
#'     types are those of [ray_table()], in the other direction. A date or time
#'     is base R's or an `hms`, unless `times` says otherwise. A `TIMESTAMP` has
#'     the time zone UTC, and a `TIMESPAN` the unit seconds.
#'   * Types that only the engine makes: `U8` and `I16` are integers, `F32` is
#'     double, and `GUID` is text.
#'   * A null is `NA`, and so is the empty string, which the engine does not
#'     tell from a null. The engine's null object is `NULL`.
#'   * Text that is not UTF-8 is marked as bytes, see [Encoding()].
#'
#'   Rayfall's integers have 64 bits, and so has the result of `(+ 1 2)`. In R
#'   these are the `int64` of the
#'   [zuint](https://pedrobtz.github.io/zuint/) package, which is also an
#'   `integer64` to the packages that know bit64. zuint prints them and computes
#'   with them exactly. Without it R shows wrong numbers, and `ray_eval()` warns.
#'
#'   Anything else, such as a dictionary or a list, comes back as an engine
#'   handle. It keeps the value in the engine's memory until R collects the
#'   handle. Printing one shows the value.
#'
#'   A table with a column that R has nothing for, such as a list of vectors, is
#'   a `zuray_value_error`, as is text with a NUL byte.
#' @seealso [zuray-conditions] for the errors.
#' @examples
#' ray_eval("(+ 1.5 2)")
#' ray_eval("(+ x 1)", x = c(1.5, NA, 3))
#' ray_eval("{a: 1 b: 2}")
#'
#' trades <- data.frame(sym = c("a", "b", "a"), price = c(1, 2, 4))
#' ray_eval("(select {high: (max price) from: t by: sym})", t = trades)
#'
#' @examplesIf requireNamespace("zutempo", quietly = TRUE)
#' ray_eval("2024.02.29D09:30:00.123456789", times = "zutempo")
#' @export
ray_eval <- function(src, ..., times = NULL) {
  call <- sys.call()
  values <- list(...)
  # First, for `ray_eval("(+ s 1)", s = 1)` has 1 for `src`.
  check_named(values, call)
  note <- "; a value for the text needs another name"
  times <- check_times(times, call, note)
  handle <- eval_handle(check_text(src, "src", call), values, call)
  value_out(handle, call, times)
}

# A handle to what the text gives. `during` and `after` are the tests' way into a
# running query: see zuray_eval() in src/zuray.c.
eval_handle <- function(
  text,
  values = list(),
  call = NULL,
  during = NULL,
  after = NULL
) {
  names <- check_value_names(values, call)
  check_columns_apart(values, names, call)
  bound <- list()
  on.exit(lapply(bound, handle_release))
  handles <- vector("list", length(values))
  for (i in seq_along(values)) {
    handle <- value_in(values[[i]], names[i], call)
    # One that the caller made stays the caller's.
    if (!is.null(handle)) {
      handles[[i]] <- handle
      if (!inherits(values[[i]], "zuray_handle")) {
        bound <- c(bound, list(handle))
      }
    }
  }
  single <- vapply(values, is_single, logical(1), USE.NAMES = FALSE)
  # See eval_text() in src/zuray.c. The line break ends a comment in the text.
  inner <- paste0("zuray-", seq_along(names))
  body <- paste0("(fn [", paste(names, collapse = " "), "] ", text, "\n)")
  whole <- paste0("(", body, " ", paste(inner, collapse = " "), ")")
  result <- .Call(
    zuray_eval,
    text,
    whole,
    inner,
    handles,
    single,
    during,
    after
  )
  engine_value(result, call)
}

check_named <- function(values, call) {
  names <- names(values)
  if (length(values) && (is.null(names) || anyNA(names) || any(names == ""))) {
    message <- paste(
      "every value in `...` needs a name; an argument that starts like `src`,",
      "such as `s = 1`, is taken for `src` unless that is written out"
    )
    zuray_abort(message, "argument", call)
  }
}

# The names of the values, as Rayfall text can refer to them.
check_value_names <- function(values, call) {
  names <- enc2utf8(as.character(names(values)))
  if (anyDuplicated(names)) {
    repeated <- names[anyDuplicated(names)]
    message <- sprintf("there are two values named `%s`", repeated)
    zuray_abort(message, "argument", call)
  }
  for (name in names) {
    problem <- engine_value(.Call(zuray_name_problem, name), call)
    if (!is.null(problem)) {
      message <- switch(
        problem,
        taken = "`%s` already means something in Rayfall; use another name",
        syntax = "Rayfall cannot read `%s` as a name; use another"
      )
      zuray_abort(sprintf(message, name), "argument", call)
    }
  }
  names
}

# In a query a name of the call hides a column of the same name, where a variable
# would not. Whichever the text means, half of its readers would be wrong.
check_columns_apart <- function(values, names, call) {
  for (i in seq_along(values)) {
    columns <- if (inherits(values[[i]], "zuray_table")) {
      table_info(values[[i]], call)$names
    } else if (is.data.frame(values[[i]])) {
      names(values[[i]])
    }
    both <- intersect(names, columns)
    if (length(both)) {
      message <- "`%s` is also a column of `%s`; give the value another name"
      zuray_abort(sprintf(message, both[1], names[i]), "argument", call)
    }
  }
}

# A handle to the engine's copy of a value, or NULL for NULL.
value_in <- function(x, name, call) {
  if (is.null(x) || inherits(x, "zuray_handle")) {
    return(x)
  }
  if (is.data.frame(x)) {
    return(frame_in(x, NULL, FALSE, call, sprintf(" of `%s`", name)))
  }
  subject <- subject(sprintf("`%s`", name), name, "use NA instead", call)
  plan <- column_plan(x, subject)
  check_column(plan, FALSE, subject)
  copy_in(plan, FALSE, subject)
}

# A vector of length one is a single value to Rayfall, unless it is in I().
is_single <- function(x) {
  vector <- is.atomic(x) || inherits(x, "zutempo_duration")
  vector && !inherits(x, "AsIs") && count_values(x) == 1
}

# What a handle holds, in R: the handle itself when R has nothing for it.
# `times` is check_times()'s answer.
value_out <- function(handle, call, times = FALSE) {
  type <- engine_value(.Call(zuray_value_type, handle), call)
  if (!type %in% c("NULL", "TABLE", vector_types)) {
    return(handle)
  }
  on.exit(handle_release(handle))
  if (type == "NULL") {
    return(NULL)
  }
  if (type == "TABLE") {
    return(frame_out(handle, call, times = times))
  }
  subject <- subject("the result", NULL, "", call)
  exact <- is_exact(type, NULL, times)
  value <- copy_out(handle, 0L, type, subject, exact = exact)
  load_methods(type, exact, call)
  value
}

#' @export
format.zuray_handle <- function(x, ...) {
  engine_value(.Call(zuray_handle_format, x), sys.call())
}

#' @export
print.zuray_handle <- function(x, ...) {
  cat("<zuray handle>\n", format(x), "\n", sep = "")
  invisible(x)
}

# Gives the value up before R collects the handle. TRUE when there was one.
handle_release <- function(x) {
  engine_value(.Call(zuray_handle_release, x))
}
