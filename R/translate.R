# R expressions as Rayfall ones that give R's answers (design sections 5.1, 5.2).
#
# translate() turns each part of an expression into a node, a list with
#   * kind: what it is in R, one of the names of `kinds`;
#   * value: the Rayfall for it, a tree as R/query.R has them;
#   * nullable: whether it can be NA;
#   * expr: the R expression, for messages.
# A logical has two trees instead of a value, both of the engine's B8, which has
# no null: `yes` is true where the value is TRUE and `no` where it is FALSE, so
# neither is where it is NA. That keeps `&`, `|` and `!` as short as their
# operands.
#
# A value from R is a node with `const`, the R value. It becomes Rayfall only
# where it meets a column: what depends on no column is computed by R.

kinds <- c(
  logical = "logical",
  integer = "an integer",
  double = "a double",
  int64 = "an int64",
  text = "text",
  date = "a date",
  datetime = "a date-time",
  time = "a time of day",
  duration = "a duration"
)

numbers <- c("logical", "integer", "double", "int64")

# The aggregates of ray_group(), by the name in R, and the kinds that each takes.
aggregates <- list(
  n = character(),
  sum = c(numbers, "duration"),
  mean = c(numbers, "duration", "datetime"),
  median = c(numbers, "duration", "datetime"),
  sd = numbers,
  var = numbers,
  min = names(kinds),
  max = names(kinds),
  first = names(kinds),
  last = names(kinds)
)

# What an expression can refer to: the columns of a query, then the variables of
# `env`, the caller's. `taker` is what refuses an aggregate, in messages. The scopes
# of ray_group() and ray_window_join() have more: see group_scope() in R/group.R and
# window_scope() in R/window.R.
new_scope <- function(columns, env, call, taker = "this verb") {
  names(columns) <- column_names(columns)
  list(columns = columns, env = env, call = call, taker = taker)
}

translate <- function(expr, scope) {
  if (is.symbol(expr)) {
    return(translate_name(expr, scope))
  }
  if (!is.call(expr)) {
    return(list(const = expr, expr = expr))
  }
  head <- expr[[1]]
  name <- if (is.symbol(head)) as.character(head) else ""
  fn <- if (nzchar(name)) translators[[name]]
  if (is.null(fn)) {
    if (name %in% names(aggregates) && !is.null(scope$groups)) {
      return(translate_aggregate(name, expr, scope))
    }
    refuse_function(head, scope)
  }
  parts <- unname(as.list(expr)[-1])
  if (has_empty(parts)) {
    refuse_expr(sprintf("%s has an empty argument", called(name)), scope)
  }
  args <- lapply(parts, translate, scope = scope)
  fixed <- vapply(args, is_const, NA)
  if (all(fixed)) {
    return(list(const = compute(name, args, scope), expr = expr))
  }
  if (!length(args) %in% fn$args) {
    message <- "%s takes %s, not %d"
    count <- paste(paste(fn$args, collapse = " or "), "arguments")
    if (identical(fn$args, 1L)) {
      count <- "one argument"
    }
    refuse_expr(sprintf(message, called(name), count, length(args)), scope)
  }
  node <- fn$translate(name, args, scope)
  node$expr <- expr
  node
}

# An argument left out, as in `f(x, )`.
has_empty <- function(exprs) {
  any(vapply(exprs, identical, NA, quote(expr = )))
}

# ---- messages -----------------------------------------------------------------

refuse_expr <- function(message, scope) {
  zuray_abort(message, "argument", scope$call)
}

shown <- function(expr) {
  text <- deparse(expr, nlines = 1L)[1]
  if (nchar(text) > 40) paste0(substr(text, 1, 37), "...") else text
}

# A function's name as a message has it: `+`, `sum()`.
called <- function(name) {
  operator <- !identical(make.names(name), name)
  sprintf(if (operator) "`%s`" else "`%s()`", name)
}

refuse_function <- function(head, scope) {
  name <- called(if (is.symbol(head)) as.character(head) else shown(head))
  message <- if (is.symbol(head) && as.character(head) %in% names(aggregates)) {
    message <- "%s gives one value for many rows, which %s does not take"
    sprintf(message, name, scope$taker)
  } else {
    paste(
      name,
      "has no translation to Rayfall; if it needs no column, compute it",
      "before the query and use its name"
    )
  }
  refuse_expr(message, scope)
}

refuse_kinds <- function(name, x, y, scope) {
  message <- "%s does not take %s and %s: `%s`, `%s`"
  text <- sprintf(
    message,
    called(name),
    kinds[[x$kind]],
    kinds[[y$kind]],
    shown(x$expr),
    shown(y$expr)
  )
  refuse_expr(text, scope)
}

# ---- columns and values from R -----------------------------------------------

# As in R's own data masking, a column comes before a variable.
translate_name <- function(expr, scope) {
  name <- enc2utf8(as.character(expr))
  column <- scope$columns[[name]]
  if (!is.null(column)) {
    return(column_node(column, expr, scope))
  }
  if (name %in% names(scope$rows$columns)) {
    message <- paste(
      "`%s` has many values in a %s; an aggregate, such as `first(%s)`,",
      "gives one"
    )
    refuse_expr(sprintf(message, name, scope$place, name), scope)
  }
  if (name %in% scope$outside) {
    message <- "`%s` is a column of `.x`, and an aggregate takes those of `.y`"
    refuse_expr(sprintf(message, name), scope)
  }
  found <- exists(name, envir = scope$env)
  value <- if (found) get(name, envir = scope$env)
  # A misspelled column is often the name of a function.
  if (!found || is.function(value)) {
    refuse_expr(sprintf("there is no column or value `%s`", name), scope)
  }
  list(const = value, expr = expr)
}

# The kind of a column: from its type, but for a logical with NA, which the
# engine holds as an integer.
column_kind <- function(column) {
  if (identical(column$template$storage, "logical")) {
    return("logical")
  }
  switch(
    column$type,
    B8 = "logical",
    I32 = "integer",
    I64 = "int64",
    F64 = "double",
    SYM = ,
    STR = "text",
    DATE = "date",
    TIMESTAMP = "datetime",
    TIME = "time",
    TIMESPAN = "duration"
  )
}

column_node <- function(column, expr, scope) {
  kind <- column_kind(column)
  if (is.null(kind)) {
    message <- "column `%s` has the engine type %s, which no expression takes"
    refuse_expr(sprintf(message, column$name, column$type), scope)
  }
  id <- column$id
  node <- if (kind != "logical") {
    list(kind = kind, value = id, nullable = TRUE)
  } else if (column$type == "B8") {
    logical_node(id, list("not", id), nullable = FALSE)
  } else {
    logical_node(list("==", id, "1i"), list("==", id, "0i"))
  }
  node$column <- column
  node$expr <- expr
  if (kind == "text") {
    node$string <- column$type == "STR"
    node$levels <- column$template$attributes[["levels"]]
  }
  node
}

is_const <- function(node) "const" %in% names(node)

# What R gives for a function of values from R alone.
compute <- function(name, args, scope) {
  values <- lapply(args, `[[`, "const")
  tryCatch(
    do.call(get(name, baseenv()), values, quote = TRUE),
    error = function(e) {
      refuse_expr(paste0(called(name), ": ", conditionMessage(e)), scope)
    }
  )
}

# zuray's own answer to which values are NA, for that of a class needs its
# package. In an integer64 it has the bits of -0, and other values those of NaN.
missing_values <- function(x) {
  wide <- inherits(x, "integer64")
  x <- unclass(x)
  if (is.list(x)) {
    x <- x[[1]]
  }
  if (wide) !is.na(x) & x == 0 & 1 / x < 0 else is.na(x)
}

keep_values <- function(x, keep) {
  attributes <- attributes(x)
  y <- unclass(x)
  y <- if (is.list(y)) lapply(y, `[`, keep) else as.vector(y)[keep]
  if (!is.list(y)) {
    attributes$names <- NULL
  }
  attributes(y) <- attributes
  y
}

value_kinds <- c(
  logical = "logical",
  integer = "integer",
  double = "double",
  integer64 = "int64",
  symbol = "text",
  date = "date",
  zt_date = "date",
  datetime = "datetime",
  zt_instant = "datetime",
  time = "time",
  zt_time = "time",
  duration = "duration",
  zt_duration = "duration"
)

value_subject <- function(node, scope) {
  subject(sprintf("`%s`", shown(node$expr)), NULL, "", scope$call)
}

# A value from R as a node like the others.
as_node <- function(node, scope) {
  if (!is_const(node)) {
    return(node)
  }
  x <- node$const
  subject <- value_subject(node, scope)
  plan <- column_plan(x, subject)
  kind <- value_kinds[[plan$kind]]
  count <- count_values(plan$data)
  if (count != 1) {
    message <- "`%s` has %.0f values, where one is needed"
    refuse_expr(sprintf(message, shown(node$expr), count), scope)
  }
  missing <- missing_values(plan$data)
  # The engine has no NA for a logical, and "" is one for text: see below.
  if (!missing && kind != "text") {
    check_column(plan, FALSE, subject)
  }
  data <- if (kind != "duration") as.vector(unclass(plan$data))
  out <- switch(
    kind,
    logical = logical_node(
      if (isTRUE(data)) "true" else "false",
      if (isFALSE(data)) "true" else "false",
      nullable = missing
    ),
    integer = list(value = if (missing) "0Ni" else sprintf("%di", data)),
    double = list(value = if (missing) "0Nf" else double_literal(data)),
    text = text_literal(data, missing, subject),
    list(value = rayfall_value(single(x)))
  )
  out$kind <- kind
  out$nullable <- missing
  out$missing <- missing
  out$fixed <- TRUE
  out$number <- if (kind %in% c("integer", "double")) data
  out$template <- plan$template
  if (kind == "text") {
    out$levels <- plan$template$attributes[["levels"]]
  }
  out$expr <- node$expr
  out
}

# Without I(), which would make a vector of one value: see ray_eval().
single <- function(x) {
  if (inherits(x, "AsIs")) {
    oldClass(x) <- setdiff(oldClass(x), "AsIs")
  }
  x
}

# Rayfall reads a number of 15 digits as R does while its power of ten is exact.
# Any other goes in as a value.
double_literal <- function(x) {
  text <- with_point(sprintf("%.15g", x))
  size <- abs(x)
  if ((size != 0 && (size < 1e-7 || size >= 1e15)) || as.numeric(text) != x) {
    return(rayfall_value(single(x)))
  }
  if (grepl("[.e]", text)) text else paste0(text, ".0")
}

text_literal <- function(x, missing, subject) {
  if (missing) {
    return(list(value = "\"\"", string = NA))
  }
  x <- to_utf8(x)
  if (is.na(x)) {
    refuse(subject, "is not valid text")
  }
  # No column has an empty string, but to the engine it is NA.
  list(value = text_quote(x), string = NA, empty = x == "")
}

text_quote <- function(x) {
  special <- c(
    "\\" = "\\\\",
    "\"" = "\\\"",
    "\n" = "\\n",
    "\r" = "\\r",
    "\t" = "\\t"
  )
  for (i in seq_along(special)) {
    x <- gsub(names(special)[i], special[[i]], x, fixed = TRUE)
  }
  paste0("\"", x, "\"")
}

# ---- logic --------------------------------------------------------------------

logical_node <- function(yes, no, nullable = TRUE) {
  list(kind = "logical", yes = yes, no = no, nullable = nullable)
}

all_of <- function(x, y) {
  if (identical(x, "false") || identical(y, "false")) {
    return("false")
  }
  if (is.null(x) || identical(x, "true")) {
    return(y)
  }
  if (is.null(y) || identical(y, "true")) x else list("and", x, y)
}

any_of <- function(x, y) {
  if (identical(x, "true") || identical(y, "true")) {
    return("true")
  }
  if (identical(x, "false")) {
    return(y)
  }
  if (identical(y, "false")) x else list("or", x, y)
}

none_of <- function(x) {
  if (identical(x, "true")) {
    "false"
  } else if (identical(x, "false")) {
    "true"
  } else if (is.list(x) && identical(x[[1]], "not")) {
    x[[2]]
  } else {
    list("not", x)
  }
}

translate_logic <- function(name, args, scope) {
  args <- lapply(args, as_logical_node, name = name, scope = scope)
  x <- args[[1]]
  if (name == "!") {
    return(logical_node(x$no, x$yes, x$nullable))
  }
  y <- args[[2]]
  nullable <- x$nullable || y$nullable
  if (name == "&") {
    logical_node(all_of(x$yes, y$yes), any_of(x$no, y$no), nullable)
  } else {
    logical_node(any_of(x$yes, y$yes), all_of(x$no, y$no), nullable)
  }
}

# R takes a number for whether it is not zero.
as_logical_node <- function(node, name, scope) {
  node <- as_node(node, scope)
  if (node$kind == "logical") {
    return(node)
  }
  if (!node$kind %in% numbers) {
    message <- "%s takes no %s: `%s`"
    kind <- sub("^an? ", "", kinds[[node$kind]])
    refuse_expr(sprintf(message, called(name), kind, shown(node$expr)), scope)
  }
  compare("!=", node, as_node(list(const = 0L, expr = 0L), scope), scope)
}

# A logical as the engine's integer, with nulls. Division by false is null.
three_valued <- function(node) {
  if (identical(node$yes, "true") || identical(node$no, "true")) {
    return(if (identical(node$yes, "true")) "1i" else "0i")
  }
  if (!node$nullable) {
    return(list("as", "'I32", node$yes))
  }
  if (identical(node$yes, "false") && identical(node$no, "false")) {
    return("0Ni")
  }
  body <- list("as", "'I32", list("/", "y", list("or", "y", "n")))
  list(list("fn", "[y n]", body), node$yes, node$no)
}

# ---- comparison ---------------------------------------------------------------

opposite <- c(
  "<" = ">=",
  "<=" = ">",
  ">" = "<=",
  ">=" = "<",
  "==" = "!=",
  "!=" = "=="
)

translate_comparison <- function(name, args, scope) {
  compare(name, as_node(args[[1]], scope), as_node(args[[2]], scope), scope)
}

compare <- function(name, x, y, scope) {
  if (isTRUE(x$missing) || isTRUE(y$missing)) {
    return(logical_node("false", "false"))
  }
  numeric <- x$kind %in% numbers && y$kind %in% numbers
  if (!numeric && x$kind != y$kind) {
    refuse_kinds(name, x, y, scope)
  }
  if (!name %in% c("==", "!=")) {
    for (node in list(x, y)) {
      if (!is.null(node$levels)) {
        message <- "%s has no meaning for the factor `%s`"
        refuse_expr(sprintf(message, called(name), shown(node$expr)), scope)
      }
    }
  }
  if (numeric) {
    x <- as_number(x)
    y <- as_number(y)
    pair <- match_wide(name, x, y, scope, exact = FALSE)
    x <- pair[[1]]
    y <- pair[[2]]
  } else if (x$kind == "text" && isTRUE(x$string) != isTRUE(y$string)) {
    x <- as_string(x, scope)
    y <- as_string(y, scope)
  }
  logical_node(
    guarded(name, x, y),
    guarded(opposite[[name]], x, y),
    x$nullable || y$nullable
  )
}

# The comparison, false where a side is NA. To the engine null is below every
# value and equal to itself, so only these sides need a look.
guarded <- function(name, x, y) {
  look_x <- name %in% c("<", "<=", "!=")
  look_y <- name %in% c(">", ">=", "!=")
  if (name == "==") {
    look_x <- x$nullable && y$nullable
  }
  # An empty string is the engine's null, and here a value.
  look_x <- look_x || isTRUE(y$empty)
  look_y <- look_y || isTRUE(x$empty)
  guard <- all_of(
    if (look_x) present(x),
    if (look_y) present(y)
  )
  all_of(guard, list(name, x$value, y$value))
}

present <- function(node) {
  if (node$nullable) list("not", list("nil?", node$value)) else "true"
}

# The engine compares no symbol with a string. Text from the expression is both.
as_string <- function(node, scope) {
  if (identical(node$string, FALSE)) {
    text <- list("as", "'STR", node$value)
    # In an aggregate it is made before the groups: see grouped().
    node$value <- if (is.null(scope$ahead)) text else scope$ahead(text)
  }
  node
}

translate_is_na <- function(name, args, scope) {
  x <- as_node(args[[1]], scope)
  missing <- missing_tree(x)
  logical_node(missing, none_of(missing), nullable = FALSE)
}

# Where a node is NA.
missing_tree <- function(node) {
  if (!node$nullable) {
    "false"
  } else if (node$kind == "logical") {
    none_of(any_of(node$yes, node$no))
  } else {
    list("nil?", node$value)
  }
}

# ---- membership ---------------------------------------------------------------

translate_in <- function(name, args, scope) {
  if (is_const(args[[1]]) || !is_const(args[[2]])) {
    message <- "`%%in%%` takes a column on the left and values from R on the right: `%s`"
    refuse_expr(sprintf(message, shown(args[[2]]$expr)), scope)
  }
  x <- args[[1]]
  if (x$kind == "logical") {
    x <- as_number(x)
  }
  set <- args[[2]]$const
  if (length(set) == 0 || count_values(set) == 0) {
    return(logical_node("false", "true", nullable = FALSE))
  }
  subject <- value_subject(args[[2]], scope)
  plan <- column_plan(set, subject)
  y <- list(kind = value_kinds[[plan$kind]], expr = args[[2]]$expr)
  if (y$kind == "text") {
    set <- plan$data # of a factor, its text
  }
  # NA is apart: what the engine makes of a null in the set differs by type.
  missing <- missing_values(set)
  yes <- if (any(missing)) list("nil?", x$value) else "false"
  # NA alone is a logical in R, and is in a set for any type.
  if (all(missing)) {
    return(logical_node(yes, none_of(yes), nullable = FALSE))
  }
  if (x$kind != y$kind && !all(c(x$kind, y$kind) %in% numbers)) {
    refuse_kinds(name, x, y, scope)
  }
  set <- keep_values(set, !missing)
  if (y$kind %in% numbers) {
    pair <- number_set(name, x, set, y, scope)
    x <- pair$x
    set <- pair$set
  } else if (y$kind == "text") {
    set <- to_utf8(as.vector(unclass(set)))
    if (anyNA(set)) {
      refuse(subject, "has text that is not valid")
    }
    set <- set[set != ""] # no column has one
  }
  if (count_values(set)) {
    check_column(column_plan(set, subject), FALSE, subject)
    value <- rayfall_value(set, vector = TRUE)
    if (isTRUE(x$string)) {
      yes <- any_of(yes, equal_to_any(x$value, set))
    } else {
      if (x$kind == "int64") {
        value <- list("as", "'I64", value)
      }
      yes <- any_of(yes, list("in", x$value, value))
    }
  }
  logical_node(yes, none_of(yes), nullable = FALSE)
}

# The engine's `in` takes 20 times as long as this for strings, and as symbols
# they would stay in the engine for good. In pairs, for a deep tree is an error.
equal_to_any <- function(value, set) {
  trees <- lapply(unique(set), function(x) list("==", value, text_quote(x)))
  while (length(trees) > 1) {
    first <- seq(1, length(trees), by = 2)
    trees <- lapply(first, function(i) {
      if (i == length(trees)) trees[[i]] else any_of(trees[[i]], trees[[i + 1]])
    })
  }
  trees[[1]]
}

# Numbers of the type of `x`, without those that no value of it equals.
number_set <- function(name, x, set, y, scope) {
  if (y$kind == "int64") {
    if (x$kind == "double") {
      refuse_kinds(name, x, y, scope)
    }
    x$value <- wide(x)
    x$kind <- "int64"
    return(list(x = x, set = set))
  }
  set <- as.vector(unclass(set))
  if (x$kind == "double") {
    set <- as.double(set)
    set <- set[is.finite(set)]
  } else if (is.double(set)) {
    limit <- if (x$kind == "integer") .Machine$integer.max else 2^63 - 1024
    set <- set[abs(set) <= limit & set == trunc(set)]
    if (x$kind == "integer") {
      set <- as.integer(set)
    }
  } else {
    set <- as.integer(set)
  }
  list(x = x, set = set)
}

# ---- arithmetic ---------------------------------------------------------------

translate_arithmetic <- function(name, args, scope) {
  args <- lapply(args, as_node, scope = scope)
  for (node in args) {
    if (!node$kind %in% numbers) {
      message <- "%s takes numbers, and `%s` is %s"
      text <- sprintf(
        message,
        called(name),
        shown(node$expr),
        kinds[[node$kind]]
      )
      refuse_expr(text, scope)
    }
  }
  args <- lapply(args, as_number)
  if (length(args) == 1) {
    return(sign_of(name, args[[1]]))
  }
  x <- args[[1]]
  y <- args[[2]]
  if (name == "/") {
    return(double_node(list("/", x$value, y$value)))
  }
  if (name == "^") {
    return(power(x, y, scope))
  }
  pair <- match_wide(name, x, y, scope, exact = TRUE)
  x <- pair[[1]]
  y <- pair[[2]]
  double <- "double" %in% c(x$kind, y$kind)
  int64 <- "int64" %in% c(x$kind, y$kind)
  if (name %in% c("+", "-", "*")) {
    if (double) {
      return(double_node(list(name, x$value, y$value)))
    }
    value <- if (int64) {
      checked_int64(name, x, y)
    } else {
      checked_integer(name, x, y)
    }
  } else if (name == "%%") {
    value <- list("%", x$value, y$value)
    if (double) {
      value <- positive_zero(value)
    }
  } else if (double) {
    value <- positive_zero(whole_quotient(x$value, y$value))
  } else {
    value <- list("div", x$value, y$value)
  }
  kind <- if (double) {
    "double"
  } else if (int64) {
    "int64"
  } else {
    "integer"
  }
  list(kind = kind, value = value, nullable = TRUE)
}

# The engine's `div` is one too high where rounding has brought the quotient up to
# a whole number, as in 1 / 0.1. The quotient without the remainder is right there,
# but one too high for a tiny `x` of the other sign, whose remainder rounds to `y`
# and so is 0. Neither is ever too low, so the lower one is right.
whole_quotient <- function(x, y) {
  rest <- list("-", "x", list("%", "x", "y"))
  by_rest <- list("round", list("/", rest, "y"))
  lower <- list("fn", "[a b]", list("if", list("<", "a", "b"), "a", "b"))
  body <- list(lower, by_rest, list("div", "x", "y"))
  list(list("fn", "[x y]", body), x, y)
}

# A zero of R's `%%` and `%/%` has no sign, and one of the engine's can have.
positive_zero <- function(value) list("+", value, "0.0")

double_node <- function(value) {
  list(kind = "double", value = value, nullable = TRUE)
}

as_number <- function(node) {
  if (node$kind != "logical") {
    return(node)
  }
  node$value <- three_valued(node)
  node$kind <- "integer"
  node
}

wide <- function(node) {
  if (node$kind == "int64") node$value else list("as", "'I64", node$value)
}

# An int64 and a double. zuint computes with the two when the double is whole,
# and compares them exactly. The engine makes a double of both, which is exact
# only up to 2^53. So a whole double becomes an int64, and a column is refused.
match_wide <- function(name, x, y, scope, exact) {
  given <- list(x, y)
  kind <- c(x$kind, y$kind)
  if (!all(c("int64", "double") %in% kind)) {
    return(given)
  }
  i <- match("double", kind)
  number <- given[[i]]$number
  if (length(number) && !is.na(number)) {
    if (number == trunc(number) && abs(number) < 2^63) {
      given[[i]]$value <- sprintf("%.0f", number)
      given[[i]]$kind <- "int64"
      return(given)
    }
    if (!exact) {
      # The largest int64 is 2^63 as a double, and so equal to it.
      if (abs(number) == 2^63) {
        given[[i]]$value <- rayfall_value(number * (1 + 2^-52))
      }
      return(given)
    }
  } else if (length(number) && exact) {
    given[[i]]$value <- "0Nl"
    given[[i]]$kind <- "int64"
    return(given)
  }
  message <- "%s does not mix an int64 and a double: `%s`, `%s`; `x / 1` is a double"
  text <- sprintf(message, called(name), shown(x$expr), shown(y$expr))
  refuse_expr(text, scope)
}

# R's result is NA where an integer cannot hold it; the engine would wrap round.
# So it is computed in 64 bits. Division by false is null, and takes a sixth of
# the time of an `if`.
checked_integer <- function(name, x, y) {
  inside <- list("within", "x", "[-2147483647 2147483647]")
  body <- list("as", "'I32", list("/", "x", inside))
  list(list("fn", "[x]", body), list(name, wide(x), y$value))
}

# There is no wider type for 64 bits. The same in doubles is close to the result,
# unless that has wrapped round: then it is 2^64 away or more.
checked_int64 <- function(name, x, y) {
  result <- list(name, "x", "y")
  double <- list(name, list("as", "'F64", "x"), "y")
  near <- list("<", list("abs", list("-", result, double)), "9e18")
  body <- list("+", result, list("div", "0", near))
  list(list("fn", "[x y]", body), wide(x), wide(y))
}

# What three_valued() writes for a logical that is the same for all rows, and its
# negative. The engine's `neg` of one 32-bit integer has 64 bits.
negative <- c("0i" = "0i", "1i" = "-1i", "-1i" = "1i", "0Ni" = "0Ni")

sign_of <- function(name, x) {
  value <- x$value
  if (name == "-") {
    single <- is.character(value) && value %in% names(negative)
    value <- if (single) negative[[value]] else list("neg", value)
  }
  list(kind = x$kind, value = value, nullable = x$nullable)
}

# In R 1^NA and NA^0 are 1, and x^2 is x * x to the last digit.
power <- function(x, y, scope) {
  if ("int64" %in% c(x$kind, y$kind)) {
    refuse_expr("`^` takes no int64; `x / 1` is a double", scope)
  }
  if (isTRUE(y$number == 2)) {
    square <- list("fn", "[x]", list("*", list("as", "'F64", "x"), "x"))
    return(double_node(list(square, x$value)))
  }
  one <- list("or", list("==", "x", "1.0"), list("==", "y", "0.0"))
  body <- list("if", one, "1.0", list("pow", "x", "y"))
  double_node(list(list("fn", "[x y]", body), x$value, y$value))
}

# ---- the functions --------------------------------------------------------------

translate_same <- function(name, args, scope) args[[1]]

# c() and `:` write down values for `%in%`. compute() has done that when all of
# their arguments are values.
translate_values <- function(name, args, scope) {
  refuse_expr(
    sprintf("%s takes values from R, not columns", called(name)),
    scope
  )
}

# By the name in R: the numbers of arguments, and what makes a node of them.
translators <- c(
  lapply(
    c("+" = "+", "-" = "-"),
    function(name) list(args = 1:2, translate = translate_arithmetic)
  ),
  lapply(
    c("*" = "*", "/" = "/", "^" = "^", "%%" = "%%", "%/%" = "%/%"),
    function(name) list(args = 2L, translate = translate_arithmetic)
  ),
  lapply(
    opposite,
    function(name) list(args = 2L, translate = translate_comparison)
  ),
  list(
    "&" = list(args = 2L, translate = translate_logic),
    "|" = list(args = 2L, translate = translate_logic),
    "!" = list(args = 1L, translate = translate_logic),
    "is.na" = list(args = 1L, translate = translate_is_na),
    "%in%" = list(args = 2L, translate = translate_in),
    "(" = list(args = 1L, translate = translate_same),
    "c" = list(args = 1:255, translate = translate_values),
    ":" = list(args = 2L, translate = translate_values)
  )
)
