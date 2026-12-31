# Checks of arguments. Each returns the value as C takes it, or raises
# `zuray_argument_error`. `arg` is the argument's name.

check_text <- function(x, arg, call) {
  if (!is.character(x) || length(x) != 1 || is.na(x)) {
    zuray_abort(sprintf("`%s` must be one string", arg), "argument", call)
  }
  x <- to_utf8(x)
  if (is.na(x)) {
    zuray_abort(sprintf("`%s` is not valid text", arg), "argument", call)
  }
  x
}

check_count <- function(x, max, arg, call) {
  ok <- is.numeric(x) && length(x) == 1 && !is.na(x) && x >= 1 && x <= max
  if (!ok || x != trunc(x)) {
    message <- sprintf("`%s` must be a whole number from 1 to %d", arg, max)
    zuray_abort(message, "argument", call)
  }
  as.integer(x)
}

check_flag <- function(x, arg, call) {
  if (!is.logical(x) || length(x) != 1 || is.na(x)) {
    message <- sprintf("`%s` must be TRUE or FALSE", arg)
    zuray_abort(message, "argument", call)
  }
  as.vector(x)
}

check_choice <- function(x, choices, arg, call) {
  if (!is.character(x) || length(x) != 1 || !x %in% choices) {
    options <- paste0("\"", choices, "\"", collapse = " or ")
    zuray_abort(sprintf("`%s` must be %s", arg, options), "argument", call)
  }
  x
}

# What a message says of zutempo where it is missing.
from_universe <-
  "version 0.1.0 or later; install it from https://pedrobtz.r-universe.dev"

# Whether all times are to be zutempo's. Without zutempo that is refused here,
# before anything runs. `note` ends the message.
check_times <- function(times, call, note = "") {
  if (is.null(times)) {
    return(FALSE)
  }
  if (!identical(times, "zutempo")) {
    message <- "`times` must be NULL or \"zutempo\""
    zuray_abort(paste0(message, note), "argument", call)
  }
  if (!has_zutempo()) {
    message <- paste(
      "`times = \"zutempo\"` needs the zutempo package,",
      from_universe
    )
    zuray_abort(message, "argument", call)
  }
  TRUE
}

# Run code that writes or reads numbers as text, with a point in every locale. R itself
# keeps this category at "C", and warns who sets it.
with_point <- function(code) {
  locale <- Sys.getlocale("LC_NUMERIC")
  if (!locale %in% c("C", "POSIX")) {
    on.exit(suppressWarnings(Sys.setlocale("LC_NUMERIC", locale)))
    Sys.setlocale("LC_NUMERIC", "C")
  }
  code
}

# Text in UTF-8, or NA. Not with enc2utf8() alone: in a session that has no
# character for the byte ff, that gives the four characters "<ff>".
to_utf8 <- function(x) {
  native <- !is.na(x) & Encoding(x) == "unknown"
  x[native] <- iconv(x[native], "", "UTF-8")
  x[Encoding(x) == "bytes"] <- NA
  x <- enc2utf8(x)
  x[!validUTF8(x)] <- NA
  x
}

# Column names, in UTF-8. `of` says of what, or is "".
check_names <- function(names, of, call) {
  given <- as.character(names)
  unnamed <- which(is.na(given) | given == "")
  names <- to_utf8(given)
  invalid <- which(is.na(names))
  repeated <- anyDuplicated(names)
  message <- if (length(unnamed)) {
    sprintf("column %d%s has no name", unnamed[1], of)
  } else if (length(invalid)) {
    sprintf("the name of column %d%s is not valid text", invalid[1], of)
  } else if (repeated) {
    sprintf("two columns%s are named `%s`", of, names[repeated])
  }
  if (!is.null(message)) {
    zuray_abort(message, "argument", call)
  }
  names
}

check_strings <- function(strings, names, call) {
  if (is.null(strings)) {
    return(character())
  }
  if (!is.character(strings) || anyNA(strings)) {
    zuray_abort("`strings` must be column names", "argument", call)
  }
  strings <- to_utf8(strings)
  unknown <- setdiff(strings, names)
  if (length(unknown)) {
    message <- sprintf("`strings`: there is no column `%s`", unknown[1])
    zuray_abort(message, "argument", call)
  }
  strings
}
