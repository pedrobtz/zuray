# R values to engine vectors and back. The loops are in src/zuray_convert.c;
# this file decides what a vector is, names what cannot be copied, and puts
# classes back on.

# ---- what messages call a value ----------------------------------------------

# `label` is how a message names the value, `name` is the condition's `column`,
# and `fix` says what to do about a value that has a lossy way in.
subject <- function(label, name, fix, call) {
  list(label = label, name = name, fix = fix, call = call)
}

refuse <- function(subject, problem, row = NULL) {
  zuray_abort(
    paste(subject$label, problem),
    "value",
    subject$call,
    column = subject$name,
    row = row
  )
}

# ---- R to engine -------------------------------------------------------------

seconds_per <- c(
  secs = 1,
  mins = 60,
  hours = 3600,
  days = 86400,
  weeks = 604800
)

# zutempo's class for each of the engine's types of time. zuray reads and makes
# their storage itself, as zutempo's design has it in section 4.1, so that they
# need no zutempo.
zutempo_class <- c(
  DATE = "zutempo_plain_date",
  TIME = "zutempo_plain_time",
  TIMESTAMP = "zutempo_instant",
  TIMESPAN = "zutempo_duration"
)

# How a vector goes into the engine: `kind`, one of those in src/zuray.c, the
# plain `data`, and the `scale` in seconds of a unit of time. `template` is what
# the engine does not keep.
column_plan <- function(x, subject, as_string = FALSE) {
  if (!is.null(attr(x, "dim", exact = TRUE))) {
    refuse(subject, "is a matrix or an array, and the engine has only vectors")
  }
  class <- setdiff(oldClass(x), "AsIs")
  kind <- if (length(class)) {
    class_kind(x, class, subject)
  } else {
    plain_kind(x, subject)
  }
  template <- list(attributes = attributes(x), storage = typeof(x))
  scale <- 1
  if (kind == "factor") {
    x <- factor_text(x, subject)
    kind <- "symbol"
  } else if (kind %in% c("duration", "time")) {
    units <- attr(x, "units", exact = TRUE)
    if (!is.character(units) || !isTRUE(units %in% names(seconds_per))) {
      refuse(subject, "is a difftime without units that zuray knows")
    }
    scale <- seconds_per[[units]]
  } else if (kind == "zt_duration") {
    x <- duration_fields(x, subject)
  }
  if (as_string) {
    if (kind != "symbol") {
      message <- sprintf("`strings` names %s, which is not text", subject$label)
      zuray_abort(message, "argument", subject$call)
    }
    kind <- "string"
  }
  list(kind = kind, data = x, scale = scale, template = template)
}

plain_kind <- function(x, subject) {
  switch(
    typeof(x),
    logical = "logical",
    integer = "integer",
    double = "double",
    character = "symbol",
    refuse(
      subject,
      sprintf("is of type %s, which has no engine type", typeof(x))
    )
  )
}

# `inherits()` rather than the first class, so that data.table's IDate is a Date.
class_kind <- function(x, class, subject) {
  number <- typeof(x) %in% c("integer", "double")
  if (any(startsWith(class, "zutempo_"))) {
    zutempo_kind(x, class, subject)
  } else if (inherits(x, "factor")) {
    "factor"
  } else if (inherits(x, "Date") && number) {
    "date"
  } else if (inherits(x, "POSIXct") && number) {
    "datetime"
  } else if (inherits(x, "hms") && number) {
    "time"
  } else if (inherits(x, "difftime") && number) {
    "duration"
  } else if ("integer64" %in% class && typeof(x) == "double") {
    # zuint's int64 is one, and bit64's. Another class on top, such as
    # nanotime's, gives the integer another meaning.
    if (!all(class %in% int64_class)) {
      refuse_class(class, subject)
    }
    "integer64"
  } else if (inherits(x, "POSIXlt")) {
    refuse(subject, "is a POSIXlt; `as.POSIXct()` makes it one zuray can store")
  } else {
    refuse_class(class, subject)
  }
}

zutempo_kind <- function(x, class, subject) {
  if ("zutempo_zoned_date_time" %in% class) {
    problem <- paste(
      "is a zoned_date_time, and the engine has no time zones;",
      "`temporal_to_instant()` keeps the moment"
    )
    refuse(subject, problem)
  }
  if ("zutempo_plain_date_time" %in% class) {
    problem <- paste(
      "is a plain_date_time, which is no moment without a time zone;",
      "make it a zoned_date_time and then an instant"
    )
    refuse(subject, problem)
  }
  known <- intersect(class, zutempo_class)
  if (length(known) == 0) {
    refuse_class(class, subject)
  }
  form <- switch(
    known[1],
    zutempo_plain_date = c("integer", "zt_date"),
    zutempo_plain_time = c("double", "zt_time"),
    zutempo_instant = c("complex", "zt_instant"),
    zutempo_duration = c("list", "zt_duration")
  )
  if (typeof(x) != form[1]) {
    refuse(subject, sprintf("is not a valid %s", known[1]))
  }
  form[2]
}

# The ten vectors of a duration.
duration_fields <- function(x, subject) {
  fields <- unclass(x)
  names <- c("years", "months", "weeks", "days", "hours", "minutes", "seconds")
  names <- c(names, "milliseconds", "microseconds", "nanoseconds")
  ok <- identical(names(fields), names) &&
    all(vapply(fields, is.double, NA)) &&
    length(unique(lengths(fields))) == 1
  if (!ok) {
    refuse(subject, "is not a valid zutempo_duration")
  }
  fields
}

# The number of values in a vector. Not length() alone, which needs zutempo to
# see more in a duration than the list of its fields.
count_values <- function(x) {
  if (is.list(x)) length(unclass(x)[[1]]) else length(x)
}

refuse_class <- function(class, subject) {
  problem <- "has the class \"%s\", which has no engine type; convert it first"
  refuse(subject, sprintf(problem, class[1]))
}

# zuint's, as src/zuray.c sets it on every 64-bit result.
int64_class <- c("zu_int64", "integer64")

# The text of a factor. as.character() stops on a bad code without saying where.
factor_text <- function(x, subject) {
  levels <- attr(x, "levels", exact = TRUE)
  codes <- as.vector(unclass(x))
  ok <- is.integer(codes) && is.character(levels) && !anyDuplicated(levels)
  if (!ok || any(codes < 1L | codes > length(levels), na.rm = TRUE)) {
    refuse(subject, "is not a valid factor")
  }
  levels[codes]
}

# Raise an error for the first value the engine cannot hold, if there is one.
check_column <- function(plan, lossy, subject) {
  bad <- .Call(zuray_column_check, plan$data, plan$kind, plan$scale, lossy)
  if (is.null(bad)) {
    return(invisible())
  }
  where <- sprintf("in row %.0f", bad$row)
  fix <- if (nzchar(subject$fix)) paste0("; ", subject$fix) else ""
  problem <- switch(
    bad$reason,
    na = missing_logical(plan$data, where),
    infinite = sprintf("is infinite %s%s", where, fix),
    empty = sprintf(
      "has an empty string %s, which the engine cannot tell from NA%s",
      where,
      fix
    ),
    fraction = sprintf(
      "has a %s %s",
      if (plan$kind == "date") "part of a day" else "part of a millisecond",
      where
    ),
    range = sprintf("is outside the range of the engine's type %s", where),
    calendar = sprintf(
      "has years, months or weeks %s, which have no fixed length; %s",
      where,
      paste(
        "`temporal_round()` with `largest_unit = \"day\"` and `relative_to`",
        "turns them into days"
      )
    ),
    invalid = sprintf(
      "is not a valid %s %s",
      intersect(plan$template$attributes[["class"]], zutempo_class)[1],
      where
    ),
    encoding = sprintf("has text %s that is not valid UTF-8", where)
  )
  refuse(subject, problem, bad$row)
}

missing_logical <- function(x, where) {
  count <- sum(is.na(as.vector(unclass(x))))
  sprintf(
    "is logical and has %s %s, and the engine's logical type has none; %s",
    if (count == 1) "a missing value" else paste(count, "missing values"),
    if (count == 1) where else paste0("(the first ", where, ")"),
    "`as.integer()` keeps them"
  )
}

# A handle to the engine's copy of a checked column.
copy_in <- function(plan, lossy, subject) {
  handle <- .Call(zuray_column_in, plan$data, plan$kind, plan$scale, lossy)
  engine_value(handle, subject$call, paste0(subject$label, ": "))
}

# ---- engine to R ------------------------------------------------------------

# The engine's types that R has something for, by the engine's names.
vector_types <- c(
  c("B8", "U8", "I16", "I32", "I64", "F32", "F64"),
  c("DATE", "TIME", "TIMESTAMP", "TIMESPAN"),
  c("SYM", "STR", "GUID")
)

# Whether a vector comes back as zutempo's class: when it went in as one, or
# when the user asked for all times so, with `times`.
is_exact <- function(type, template, times) {
  type %in%
    names(zutempo_class) &&
    (times || zutempo_class[[type]] %in% template$attributes[["class"]])
}

# The value a handle holds, or column number `column` of a table. `template` is
# from column_plan(), when the column came from R. `exact` is is_exact()'s answer.
copy_out <- function(
  handle,
  column,
  type,
  subject,
  template = NULL,
  factors = FALSE,
  exact = FALSE
) {
  if (!type %in% vector_types) {
    refuse(
      subject,
      sprintf("has the engine type %s, which R has nothing for", type)
    )
  }
  x <- .Call(zuray_vector_out, handle, column, exact)
  x <- engine_value(x, subject$call)
  if (inherits(x, "zuray_misfit")) {
    row <- x$row
    problem <- if (exact) {
      paste0(
        "has a ",
        if (type == "DATE") "date" else "time",
        " in row %.0f that zutempo's ",
        sub("zutempo_", "", zutempo_class[[type]]),
        " cannot hold"
      )
    } else {
      "has text in row %.0f with a NUL byte, which R cannot hold"
    }
    refuse(subject, sprintf(problem, row), row)
  }
  if (exact) {
    if (zutempo_class[[type]] %in% template$attributes[["class"]]) {
      attributes(x) <- template$attributes
    } else {
      if (type != "TIMESPAN") {
        names(x) <- template$attributes[["names"]]
      }
      class(x) <- zutempo_class[[type]]
    }
    return(x)
  }
  if (is.null(template)) {
    return(with_class(x, type, factors))
  }

  attributes <- template$attributes
  if ("factor" %in% attributes[["class"]]) {
    if (!factors) {
      names(x) <- attributes[["names"]]
      return(x)
    }
    attributes$levels <- levels_with(x, attributes, subject)
    x <- match(x, attributes[["levels"]])
  } else if (
    type %in% c("TIME", "TIMESPAN") && attributes[["units"]] != "secs"
  ) {
    x <- x / seconds_per[[attributes[["units"]]]]
  } else if (type == "I64") {
    # bit64's comes back as zuint's.
    attributes$class <- c(intersect(attributes[["class"]], "AsIs"), int64_class)
  }
  # A time that R had as an integer can have a fraction now, or more than an integer
  # holds: in an aggregate, or in a partition from another day.
  if (template$storage != "integer" || is_whole(x)) {
    storage.mode(x) <- template$storage
  }
  attributes(x) <- attributes
  if (factors && is.character(x) && !is.object(x)) factor(x) else x
}

# Whether R's integers can hold these numbers.
is_whole <- function(x) {
  is.integer(x) ||
    all(x == trunc(x) & abs(x) <= .Machine$integer.max, na.rm = TRUE)
}

# The levels of a factor with those that its text needs besides. A partition of a
# stored table can have text from after the levels were written, and that is not NA.
levels_with <- function(text, attributes, subject) {
  row <- which(!is.na(text) & !text %in% attributes[["levels"]])
  if (length(row) && "ordered" %in% attributes[["class"]]) {
    problem <- "has the text \"%s\" in row %.0f, which is not one of its levels"
    refuse(subject, sprintf(problem, text[row[1]], row[1]), row[1])
  }
  c(attributes[["levels"]], unique(text[row]))
}

# The class of a column that did not come from R.
with_class <- function(x, type, factors) {
  switch(
    type,
    DATE = structure(x, class = "Date"),
    TIME = structure(x, units = "secs", class = c("hms", "difftime")),
    TIMESTAMP = structure(x, class = c("POSIXct", "POSIXt"), tzone = "UTC"),
    TIMESPAN = structure(x, units = "secs", class = "difftime"),
    if (factors && is.character(x)) factor(x) else x
  )
}

# Load the packages whose methods the results need. `exact` says which of them
# are zutempo's. Without hms a time prints as the difftime it also is.
load_methods <- function(types, exact, call) {
  if ("I64" %in% types) {
    need_zuint(call)
  }
  if (any(exact)) {
    need_zutempo(call)
  }
  if ("TIME" %in% types[!exact]) {
    requireNamespace("hms", quietly = TRUE)
  }
}

# To R a 64-bit integer is a double. Only with zuint's methods loaded does it
# print and compute as the integer it is.
need_zuint <- function(call = NULL) {
  if (!has_zuint()) {
    warning(warningCondition(
      paste(
        "R shows 64-bit integers wrongly without the zuint package;",
        "install it from https://pedrobtz.r-universe.dev"
      ),
      class = "zuray_zuint_warning",
      call = call
    ))
  }
}

has_zuint <- function() requireNamespace("zuint", quietly = TRUE)

# Likewise for zutempo's classes, which are complex numbers and lists to R.
need_zutempo <- function(call = NULL) {
  if (!has_zutempo()) {
    warning(warningCondition(
      paste(
        "R shows zutempo's times wrongly without the zutempo package;",
        "install it from https://pedrobtz.r-universe.dev"
      ),
      class = "zuray_zutempo_warning",
      call = call
    ))
  }
}

# Version 0.1.0 is the first whose storage zuray knows. requireNamespace() can
# check that itself, but before R 4.6 not for a package that is loaded already.
has_zutempo <- function() {
  requireNamespace("zutempo", quietly = TRUE) &&
    package_version(getNamespaceVersion("zutempo")) >= "0.1.0"
}
