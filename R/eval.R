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
#' @param src Rayfall source text, one string.
#' @return A scalar comes back as an R vector of length one: `logical`,
#'   `integer`, `double` or `character`, or `integer64` for the engine's 64-bit
#'   integers, which are what `(+ 1 2)` gives. The bit64 package prints those
#'   and computes with them; without it R shows wrong numbers, and `ray_eval()`
#'   warns. A null is `NA`, and so is the empty string, which the engine does
#'   not tell from a null. The engine's null object is `NULL`.
#'
#'   Anything else comes back as an engine handle. It keeps the value in the
#'   engine's memory until R collects the handle. Printing one shows the value.
#' @seealso [zuray-conditions] for the errors.
#' @examples
#' ray_eval("(+ 1.5 2)")
#' ray_eval("(concat \"as\" \"of\")")
#' ray_eval("(til 5)")
#' @export
ray_eval <- function(src) {
  call <- sys.call()
  value <- engine_value(eval_text(check_text(src, "src", call)), call)
  if (inherits(value, "integer64")) {
    need_bit64(call)
  }
  value
}

# To R an integer64 is a double. Only with bit64's methods loaded does it print
# and compute as the integer it is.
need_bit64 <- function(call = NULL) {
  if (!has_bit64()) {
    warning(warningCondition(
      "R shows 64-bit integers wrongly without the bit64 package; install it",
      class = "zuray_bit64_warning",
      call = call
    ))
  }
}

has_bit64 <- function() requireNamespace("bit64", quietly = TRUE)

# `during` and `after` are the tests' way into a running query: see
# zuray_eval() in src/zuray.c.
eval_text <- function(text, during = NULL, after = NULL) {
  .Call(zuray_eval, text, during, after)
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
