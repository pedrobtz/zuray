# Checks of arguments. Each returns the value as C takes it, or raises
# `zuray_argument_error`. `arg` is the argument's name.

check_text <- function(x, arg, call) {
  if (!is.character(x) || length(x) != 1 || is.na(x)) {
    zuray_abort(sprintf("`%s` must be one string", arg), "argument", call)
  }
  if (Encoding(x) == "bytes" || !validUTF8(enc2utf8(x))) {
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
