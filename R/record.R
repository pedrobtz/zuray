# The record: what R knows of a stored table and the engine's files do not say. It
# is text in UTF-8, a file `.zuray` beside the columns:
#
#   zuray-store 1 7a3f01c2        the version of the format, and a checksum of the rest
#   engine 3.6.0
#   writes 4                      a partitioned table's only: counts the writes to it,
#   key 1                         the place of the partitions' column,
#   pending 2024.01.02            and the partitions that a write is moving in now
#   column TIMESTAMP double at    a column: type, storage (- if nothing more), name
#   attribute character 1 tzone   an attribute of it: storage, length, name
#   =UTC                          and each of its values, a double by its bits
#
# The file may be damaged, or made to do harm. So nothing in it is R code, and what
# it says of a column has to be what column_plan() takes for that type.

record_version <- 1L

# A line break would end the line.
escape_text <- function(x) {
  out <- gsub("%", "%25", x, fixed = TRUE)
  out <- gsub("\n", "%0A", out, fixed = TRUE)
  out <- gsub("\r", "%0D", out, fixed = TRUE)
  out[is.na(x)] <- "%"
  out
}

unescape_text <- function(x) {
  out <- gsub("%0A", "\n", x, fixed = TRUE)
  out <- gsub("%0D", "\r", out, fixed = TRUE)
  out <- gsub("%25", "%", out, fixed = TRUE)
  out[x == "%"] <- NA
  out
}

# ---- writing it --------------------------------------------------------------

# A record is a list of `columns`, each with a `name`, `type` and `template`, and
# for a partitioned table the `key`, `writes` and `pending`.
record_bytes <- function(record) {
  lines <- c(
    paste("engine", ray_runtime_info()$rayforce),
    if (!is.null(record$key)) {
      c(
        sprintf("writes %.0f", record$writes),
        sprintf("key %d", record$key),
        if (length(record$pending)) paste("pending", record$pending)
      )
    },
    unlist(lapply(record$columns, column_lines))
  )
  text <- enc2utf8(paste0(lines, "\n", collapse = ""))
  body <- charToRaw(text)
  first <- sprintf("zuray-store %d %s\n", record_version, checksum(body))
  c(charToRaw(first), body)
}

checksum <- function(bytes) .Call(zuray_checksum, bytes)

# The bytes of a record that ray_open() will take. A table that cannot be opened may
# not replace one that can, so this is found out before anything is written.
checked_record <- function(record, dir, call) {
  for (column in record$columns) {
    lines <- column_lines(column)
    again <- tryCatch(parse_column(lines), record_error = function(e) NULL)
    if (is.null(again)) {
      problem <- "cannot be written: the attributes of column `%s` cannot be stored"
      store_abort(dir, sprintf(problem, column$name), call)
    }
  }
  bytes <- record_bytes(record)
  problem <- read_record(bytes)
  if (is.character(problem)) {
    store_abort(dir, paste("cannot be written:", problem), call)
  }
  bytes
}

column_lines <- function(column) {
  template <- column$template
  storage <- if (is.null(template)) "-" else template$storage
  attributes <- template$attributes
  # These say what the values are, with names or without.
  needed <- names(attributes) %in% c("class", "levels", "units", "tzone")
  attributes[needed] <- lapply(attributes[needed], as.vector)
  attributes <- Filter(is_kept, attributes)
  c(
    paste("column", column$type, storage, escape_text(column$name)),
    unlist(Map(attribute_lines, names(attributes), attributes), FALSE, FALSE)
  )
}

# An attribute that is more than a plain vector is dropped.
is_kept <- function(x) {
  is.null(attributes(x)) &&
    typeof(x) %in% c("logical", "integer", "double", "character")
}

attribute_lines <- function(name, x) {
  values <- switch(
    typeof(x),
    character = to_utf8(x),
    double = double_bits(x),
    as.character(x)
  )
  c(
    sprintf("attribute %s %.0f %s", typeof(x), length(x), escape_text(name)),
    if (length(x)) paste0("=", escape_text(values))
  )
}

# Doubles as 16 hexadecimal digits: R does not read every number back that it prints.
double_bits <- function(x) {
  digits <- matrix(as.character(writeBin(x, raw(), endian = "big")), 8L)
  do.call(paste0, lapply(1:8, function(i) digits[i, ]))
}

from_double_bits <- function(text) {
  expect_record(all(grepl("^[0-9a-f]{16}$", text)))
  digits <- substring(rep(text, each = 8L), 1:8 * 2L - 1L, 1:8 * 2L)
  bytes <- as.raw(strtoi(digits, 16L))
  readBin(bytes, "double", length(text), endian = "big")
}

# ---- reading it --------------------------------------------------------------

# A record, or a string that says what is wrong.
read_record <- function(bytes) {
  damaged <- "the file of zuray's own beside the columns is damaged"
  end <- match(as.raw(10L), bytes)
  first <- if (!is.na(end) && end < 100) plain_text(bytes[seq_len(end - 1L)])
  if (is.null(first) || !grepl("^zuray-store [1-9][0-9]{0,8}( |$)", first)) {
    return(damaged)
  }
  words <- strsplit(first, " ", fixed = TRUE)[[1]]
  if (as.integer(words[2]) > record_version) {
    message <- paste(
      "it was written by a newer zuray, in version %s of the format, and this",
      "one knows version %d"
    )
    return(sprintf(message, words[2], record_version))
  }
  body <- bytes[-seq_len(end)]
  if (length(words) != 3 || !identical(words[3], checksum(body))) {
    return(damaged)
  }
  text <- plain_text(body)
  record <- if (!is.null(text)) {
    lines <- strsplit(text, "\n", fixed = TRUE)[[1]]
    tryCatch(parse_record(lines), record_error = function(e) NULL)
  }
  if (is.null(record)) damaged else record
}

plain_text <- function(bytes) {
  if (any(bytes == as.raw(0L))) {
    return(NULL)
  }
  text <- rawToChar(bytes)
  Encoding(text) <- "UTF-8"
  if (validUTF8(text)) text
}

expect_record <- function(ok) {
  if (!isTRUE(ok)) {
    stop(errorCondition("", class = "record_error"))
  }
}

parse_record <- function(lines) {
  record <- list(columns = list(), pending = character())
  starts <- grep("^column ", lines)
  rest <- if (length(starts)) lines[seq_len(starts[1] - 1L)] else lines
  words <- regmatches(rest, regexpr(" ", rest), invert = TRUE)
  expect_record(all(lengths(words) == 2))
  keys <- vapply(words, `[[`, "", 1L)
  values <- vapply(words, `[[`, "", 2L)
  record$pending <- values[keys == "pending"]
  expect_record(all(grepl(date_dir, record$pending)))
  record$writes <- whole_number(values[keys == "writes"])
  record$key <- whole_number(values[keys == "key"])
  ends <- c(starts[-1] - 1L, length(lines))
  for (i in seq_along(starts)) {
    record$columns[[i]] <- parse_column(lines[starts[i]:ends[i]])
  }
  expect_record(!anyDuplicated(column_names(record$columns)))
  expect_record(is.null(record$key) || record$key <= length(starts))
  record
}

whole_number <- function(text) {
  if (length(text) == 0) {
    return(NULL)
  }
  expect_record(length(text) == 1 && grepl("^[1-9][0-9]{0,8}$", text))
  as.integer(text)
}

parse_column <- function(lines) {
  words <- split_line(lines[1])
  column <- list(name = unescape_text(words[4]), type = words[2])
  expect_record(!is.na(column$name))
  storage <- words[3]
  attributes <- list()
  at <- 2L
  while (at <= length(lines)) {
    words <- split_line(lines[at])
    expect_record(words[1] == "attribute" && grepl("^[0-9]{1,9}$", words[3]))
    n <- as.integer(words[3])
    expect_record(n <= length(lines) - at)
    values <- lines[at + seq_len(n)]
    expect_record(all(startsWith(values, "=")))
    name <- unescape_text(words[4])
    unfit <- c(row_attributes(storage), names(attributes))
    expect_record(!is.na(name) && !name %in% unfit)
    attributes[[name]] <- parse_values(substring(values, 2L), words[2])
    at <- at + n + 1L
  }
  if (storage == "-") {
    expect_record(length(attributes) == 0)
  } else {
    template <- list(
      attributes = if (length(attributes)) attributes,
      storage = storage
    )
    expect_record(is_template(template, column$type))
    column$template <- template
  }
  column
}

# Four words, of which the last can have spaces.
split_line <- function(line) {
  parts <- regmatches(line, regexec("^([a-z]+) ([^ ]+) ([^ ]+) (.*)$", line))
  expect_record(length(parts[[1]]) == 5)
  parts[[1]][-1]
}

parse_values <- function(text, storage) {
  text <- unescape_text(text)
  if (storage == "character") {
    return(text)
  }
  if (storage == "double") {
    return(from_double_bits(text))
  }
  expect_record(storage %in% c("logical", "integer"))
  values <- suppressWarnings(as.vector(text, storage))
  expect_record(identical(is.na(values), is.na(text)))
  values
}

# The engine's types for the kinds of column_plan(). A logical that a query made can be
# NA, which only an integer can.
plan_types <- list(
  logical = c("B8", "I32"),
  integer = "I32",
  double = "F64",
  integer64 = "I64",
  date = "DATE",
  datetime = "TIMESTAMP",
  duration = "TIMESPAN",
  time = "TIME",
  symbol = c("SYM", "STR"),
  zt_date = "DATE",
  zt_instant = "TIMESTAMP",
  zt_time = "TIME",
  zt_duration = "TIMESPAN"
)

# Whether an R column can have this template and that engine type.
is_template <- function(template, type) {
  storages <- c("logical", "integer", "double", "character", "complex", "list")
  if (!template$storage %in% storages) {
    return(FALSE)
  }
  kind <- tryCatch(
    {
      x <- vector(template$storage, 0)
      if (template$storage == "list") {
        x <- rep(list(double()), 10)
      }
      attributes(x) <- template$attributes
      column_plan(x, subject("", NULL, "", NULL))$kind
    },
    error = function(e) NULL
  )
  !is.null(kind) && type %in% plan_types[[kind]]
}
