# The lazy query, and the Rayfall it becomes.
#
# Rayfall is kept as a tree until it runs, so that a verb can add to it. A part of
# a tree is
#   * a string, text as it stands: a column `c3`, a literal `1.5`;
#   * a list, a call, whose first element is the function;
#   * a dictionary, from rayfall_dict();
#   * one of the engine's functions as an argument, from rayfall_function();
#   * a value from R or a table, from rayfall_value(), which gets a name in the
#     text and goes to the engine beside it.

rayfall_dict <- function(entries) structure(entries, class = "rayfall_dict")

# `vector` keeps one value a vector, as I() does in ray_eval(). `columns` are the
# names of a table's columns, and NULL for a value that is no table.
rayfall_value <- function(value, vector = FALSE, columns = NULL) {
  structure(
    list(value = value, vector = vector, columns = columns),
    class = "rayfall_value"
  )
}

# As plain text it would not be among the functions that check_builtins() sees.
rayfall_function <- function(name) structure(name, class = "rayfall_function")

is_rayfall_value <- function(x) inherits(x, "rayfall_value")

# The names of the columns of all tables in a tree.
source_names <- function(tree) {
  if (is_rayfall_value(tree)) {
    tree$columns
  } else if (is.list(tree)) {
    unlist(lapply(tree, source_names), use.names = FALSE)
  }
}

# The text of a tree, the `values` it names, and the engine's functions it calls.
rayfall_text <- function(tree) {
  # A value may not have the name of a column: see check_columns_apart().
  columns <- source_names(tree)
  seen <- new.env(parent = emptyenv())
  seen$values <- list()
  seen$called <- character()
  seen$prefix <- c(t = name_apart("t", columns), v = name_apart("v", columns))
  seen$counts <- c(t = 0L, v = 0L)
  text <- write_tree(tree, 0, seen)
  list(text = text, values = seen$values, called = seen$called)
}

# These two are not inside rayfall_text(), for R would compile them at each call.
# `at` is the column where the part begins, to line up a dictionary's entries.
write_tree <- function(x, at, seen) {
  if (is.character(x)) {
    if (inherits(x, "rayfall_function")) {
      x <- unclass(x)
      seen$called <- union(seen$called, x)
    }
    return(x)
  }
  if (is_rayfall_value(x)) {
    return(name_value(x, seen))
  }
  parts <- character(length(x))
  at <- at + 1
  if (inherits(x, "rayfall_dict")) {
    if (length(x) == 0) {
      return("{}")
    }
    keys <- paste0(names(x), ": ")
    for (i in seq_along(x)) {
      parts[i] <- write_tree(x[[i]], at + nchar(keys[i]), seen)
    }
    between <- paste0("\n", strrep(" ", at))
    return(paste0("{", paste0(keys, parts, collapse = between), "}"))
  }
  name <- x[[1]]
  if (is.character(name) && !name %in% seen$called) {
    seen$called <- c(seen$called, name)
  }
  # A call that comes after one of several lines gets a line of its own, below the
  # first argument.
  below <- at + if (is.character(name)) nchar(name) + 1 else 0
  broken <- FALSE
  for (i in seq_along(x)) {
    before <- if (i > 1) " "
    if (broken && is.list(x[[i]])) {
      before <- paste0("\n", strrep(" ", below))
      at <- below
    }
    part <- write_tree(x[[i]], at, seen)
    parts[i] <- paste0(before, part)
    if (is.list(x[[i]]) && grepl("\n", part, fixed = TRUE)) {
      broken <- TRUE
      part <- sub(".*\n", "", part)
      at <- 0
    }
    at <- at + nchar(part) + 1
  }
  paste0("(", paste(parts, collapse = ""), ")")
}

name_value <- function(x, seen) {
  for (name in names(seen$values)) {
    # By the bits: those of many 64-bit integers are to R one NaN, and 0 is -0.
    if (identical(seen$values[[name]], x, num.eq = FALSE, single.NA = FALSE)) {
      return(name)
    }
  }
  kind <- if (is.null(x$columns)) "v" else "t"
  count <- seen$counts[[kind]] + 1L
  seen$counts[[kind]] <- count
  name <- seen$prefix[[kind]]
  # The first table is `t`, and the next `t2`.
  if (kind == "v" || count > 1L) {
    name <- paste0(name, count)
  }
  seen$values[[name]] <- x
  name
}

# `prefix`, or longer, so that no column is it or it with a number.
name_apart <- function(prefix, columns) {
  while (any(grepl(paste0("^", prefix, "[0-9]*$"), columns))) {
    prefix <- paste0(prefix, "_")
  }
  prefix
}

# ---- the query ----------------------------------------------------------------

# A query reads the table `from`, a tree, keeps the rows where `where`, a tree or
# NULL, and gives `columns`. Each is a list of
#   * name: the name in R, and `id` the one in the query;
#   * type: the engine's type;
#   * template: what the engine does not keep, as column_plan() has it;
#   * value: a tree, or NULL for a column of `from`.
# `ids` counts the names given out, so that no two columns of a query share one.
new_query <- function(from, columns, ids) {
  structure(
    list(from = from, where = NULL, columns = columns, ids = ids),
    class = "zuray_query"
  )
}

# What a verb is given, as a query.
as_query <- function(x, call, arg = ".rt") {
  if (inherits(x, "zuray_query")) {
    return(x)
  }
  if (!inherits(x, "zuray_table")) {
    message <- "`%s` must be a table from `ray_table()`, or a query"
    zuray_abort(sprintf(message, arg), "argument", call)
  }
  info <- table_info(x, call)
  ids <- sprintf("c%d", seq_along(info$names))
  columns <- lapply(seq_along(ids), function(i) {
    list(
      name = info$names[i],
      id = ids[i],
      type = info$types[i],
      template = row_free(info$template$columns[[i]])
    )
  })
  from <- rayfall_value(x, columns = info$names)
  if (length(ids)) {
    from <- list("xcol", from, name_vector(ids))
  }
  new_query(from, columns, length(ids))
}

name_vector <- function(ids) paste0("[", paste(ids, collapse = " "), "]")

# The attributes that hold for the rows of a column, not for the column. The names of a
# duration, which is a list, are those of its fields.
row_attributes <- function(storage) {
  c(if (storage != "list") "names", "dim", "dimnames", "row.names", "tsp")
}

# A template without them.
row_free <- function(template) {
  if (!is.null(template)) {
    for (name in row_attributes(template$storage)) {
      template$attributes[[name]] <- NULL
    }
  }
  template
}

column_ids <- function(columns) vapply(columns, `[[`, "", "id")

column_names <- function(columns) vapply(columns, `[[`, "", "name")

is_projected <- function(q) {
  !all(vapply(q$columns, function(column) is.null(column$value), NA))
}

# The table that a query gives, as a tree.
query_tree <- function(q) {
  clauses <- list(from = q$from)
  clauses$where <- q$where
  if (!is_projected(q)) {
    return(if (length(clauses) == 1) q$from else select_tree(clauses))
  }
  values <- lapply(q$columns, `[[`, "value")
  ids <- column_ids(q$columns)
  names(values) <- ids
  passed <- vapply(
    seq_along(ids),
    function(i) identical(values[[i]], ids[i]),
    NA
  )
  after <- cumsum(passed) > 0 & !passed
  if (any(vapply(values[after], reads_any, NA, ids = ids[passed]))) {
    made_first(clauses, values[!passed], ids)
  } else {
    select_tree(c(clauses, values))
  }
}

select_tree <- function(clauses) list("select", rayfall_dict(clauses))

# A column as a verb passes it on: its value is the one it has.
passed_on <- function(column) {
  column$value <- column$id
  column
}

# Columns that are passed on, as a `select` has them.
by_id <- function(ids) structure(as.list(ids), names = ids)

# A `select` that makes the columns `made`, passes the others of `ids` on, and gives those
# of `ids` in their order. An expression reads the columns that are made before it. Where
# there are no rows, the engine then does not always know the type of what comes of it, and
# gives a list (#53). So the expressions are first.
made_first <- function(clauses, made, ids, sorts = list()) {
  passed <- by_id(setdiff(ids, names(made)))
  tree <- select_tree(c(clauses, made, passed, sorts))
  list("xcols", tree, name_vector(ids))
}

# Whether a tree has one of these names.
reads_any <- function(tree, ids) {
  if (is_rayfall_value(tree)) {
    return(FALSE)
  }
  if (is.character(tree)) {
    return(any(tree %in% ids))
  }
  any(vapply(tree, reads_any, NA, ids = ids))
}

# A query that reads what `q` gives.
nested <- function(q) {
  columns <- lapply(q$columns, function(column) {
    column$value <- NULL
    column
  })
  new_query(query_tree(q), columns, q$ids)
}

# ---- running it ---------------------------------------------------------------

#' Run a query, or see it
#'
#' `ray_collect()` runs a query that the verbs, such as [ray_filter()], have
#' built, and returns its result as a data frame. Until then nothing has run.
#' `ray_explain()` shows the query in Rayfall, the engine's language.
#'
#' A query can be run more than once, and more verbs can be added to it after it
#' has run. It holds its table in the engine's memory, as the table itself does.
#'
#' A column that the verbs only passed on comes back as [as.data.frame()] brings
#' it back from its table: with its time zone, units and class. Other columns
#' have the types of [ray_eval()]'s results. Row names, and names of the elements
#' of a column, are dropped.
#'
#' In the query the columns are called `c1`, `c2` and so on, because Rayfall
#' would take a name such as `by` or `Sepal.Length` for something else. The
#' comments above the query say which is which. They also have the values from R
#' that the query uses, as R code. So [ray_eval()] runs what `ray_explain()`
#' returns, when it is given the table and those values.
#'
#' @param q A query, or a table from [ray_table()].
#' @param times `NULL`, or `"zutempo"` to read all dates and times as zutempo's
#'   types: see "Exact times" in [ray_table()].
#' @param x A query.
#' @param row.names Row names to set.
#' @param optional Ignored.
#' @param ... For `as.data.frame()`, ignored. For `as_tibble()`, passed to
#'   tibble's method for data frames.
#' @param stringsAsFactors Whether text comes back as factors. A column that was
#'   a factor gets its own levels.
#' @return `ray_collect()` and `as.data.frame()` return a data frame, and
#'   `as_tibble()` a tibble. `ray_explain()` returns the text, a string of class
#'   `zuray_rayfall`, which prints as it is.
#' @section Errors:
#' `ray_collect()` raises a `zuray_engine_error` when
#'
#' * one of the engine's functions that the query uses has another meaning,
#'   because Rayfall code such as `(set sum count)` gave it one;
#' * the query uses more than 63 values from R that Rayfall cannot write, such as
#'   dates, times and numbers of over 15 digits. A set after `%in%` is one value.
#'
#' `as_tibble()` refuses a `duration` where zutempo is not installed, as it does
#' for a table.
#' @seealso [zuray-conditions] for the errors.
#' @examples
#' trades <- data.frame(sym = c("a", "b", "a"), price = c(1, 2, 4))
#' rt <- ray_table(trades)
#'
#' q <- ray_arrange(ray_filter(rt, price > 1), desc(price))
#' ray_explain(q)
#' ray_collect(q)
#'
#' ray_eval(ray_explain(q), t = rt)
#' @export
ray_collect <- function(q, times = NULL) {
  call <- sys.call()
  q <- as_query(q, call, "q")
  # Before the query runs, which as an argument it would not be.
  times <- check_times(times, call)
  run_query(q, call, times = times)
}

#' @rdname ray_collect
#' @export
ray_explain <- function(q) {
  q <- as_query(q, sys.call(), "q")
  built <- rayfall_text(query_tree(q))
  structure(
    paste(c(explain_names(q, built), built$text), collapse = "\n"),
    class = c("zuray_rayfall", "character")
  )
}

#' @rdname ray_collect
#' @export
as.data.frame.zuray_query <- function(
  x,
  row.names = NULL,
  optional = FALSE,
  ...,
  stringsAsFactors = FALSE,
  times = NULL
) {
  call <- sys.call()
  times <- check_times(times, call)
  df <- run_query(x, call, isTRUE(stringsAsFactors), times)
  if (!is.null(row.names)) {
    row.names(df) <- row.names
  }
  df
}

# Without this method tibble would take what as.data.frame() makes, unchecked.
#' @rdname ray_collect
#' @exportS3Method tibble::as_tibble
as_tibble.zuray_query <- function(x, ..., times = NULL) {
  if (is.null(times)) {
    templates <- lapply(x$columns, `[[`, "template")
    check_tibble(column_names(x$columns), templates, sys.call())
  }
  tibble::as_tibble(as.data.frame(x, times = times), ...)
}

#' @export
print.zuray_query <- function(x, ...) {
  cat("<zuray query>\n", ray_explain(x), "\n", sep = "")
  invisible(x)
}

#' @export
print.zuray_rayfall <- function(x, ...) {
  cat(x, "\n", sep = "")
  invisible(x)
}

run_query <- function(q, call, factors = FALSE, times = FALSE) {
  handle <- query_handle(q, call)
  on.exit(handle_release(handle))
  frame_out(handle, call, factors, times, q$columns)
}

# A handle to a query's result, whose columns have the names of the query.
query_handle <- function(q, call) {
  built <- rayfall_text(query_tree(q))
  check_builtins(built$called, call)
  values <- lapply(built$values, function(x) {
    if (x$vector) I(x$value) else x$value
  })
  eval_handle(built$text, values, call)
}

# Rayfall code can give one of the engine's functions another meaning. Then a
# query would give wrong answers without a sign.
check_builtins <- function(names, call) {
  for (name in names) {
    problem <- engine_value(.Call(zuray_name_problem, name), call)
    if (!identical(problem, "taken")) {
      message <- paste(
        "the engine's function `%s` has been given another meaning, such as by",
        "`(set %s ...)`; restart R to undo that"
      )
      zuray_abort(sprintf(message, name, name), "engine", call, code = "name")
    }
  }
}

# Comments for the text: what its names stand for.
explain_names <- function(q, built) {
  listed <- function(ids, names) {
    # A line break in a name would end the comment.
    paste(ids, encodeString(names), collapse = ", ")
  }
  line_for <- function(name, x) {
    if (is.null(x$columns)) {
      return(sprintf("; %s = %s", name, value_code(x)))
    }
    ids <- sprintf("c%d", seq_along(x$columns))
    sprintf("; %s: %s", name, listed(ids, x$columns))
  }
  lines <- unlist(Map(line_for, names(built$values), built$values))
  tables <- vapply(built$values, function(x) !is.null(x$columns), NA)
  names <- column_names(q$columns)
  result <- sprintf("; result: %s", listed(column_ids(q$columns), names))
  c(lines[tables], result, lines[!tables])
}

# A value as R code that makes it again to the last bit, if there is a short one.
value_code <- function(x) {
  code <- with_point(exact_code(x$value))
  if (is.null(code)) {
    return(sprintf("(not shown: length %.0f)", count_values(x$value)))
  }
  if (x$vector) sprintf("I(%s)", code) else code
}

exact_code <- function(x) {
  # Many a 64-bit integer has the bits of a NaN, which R code cannot tell apart.
  from <- if (int64_class[1] %in% class(x)) {
    "zuint::int64"
  } else {
    "bit64::as.integer64"
  }
  package <- sub("::.*", "", from)
  if (inherits(x, "integer64") && requireNamespace(package, quietly = TRUE)) {
    text <- paste(deparse(as.character(x), 500L), collapse = " ")
    return(if (nchar(text) <= 500) sprintf("%s(%s)", from, text))
  }
  # 17 digits can be read, but R does not read all of them right everywhere.
  for (numbers in c("digits17", "hexNumeric")) {
    control <- c(
      "keepNA",
      "keepInteger",
      "niceNames",
      "showAttributes",
      numbers
    )
    code <- trimws(deparse(x, 500L, control = control))
    code <- paste(code, collapse = " ")
    if (nchar(code) > 500) {
      return(NULL)
    }
    # An attribute can be something that has no code.
    again <- tryCatch(eval(str2lang(code), baseenv()), error = identity)
    if (identical(again, x, num.eq = FALSE, single.NA = FALSE)) {
      return(code)
    }
  }
}
