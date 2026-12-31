# Tables on disk. The files are the engine's, src/zuray_store.c checks them, and the
# record beside them says what R knows of the columns: see R/record.R.
#
# A splayed table is a directory with a file for each column. After it was replaced,
# its files are in a directory below that, which `.current` names. A partitioned
# table is a splayed table in each of the directories `2024.01.02` of a store. The
# store can have several tables, and has one file of symbols for all of them.

# ---- paths and names ---------------------------------------------------------

date_dir <- "^[0-9]{4}[.][0-9]{2}[.][0-9]{2}$"

# A path that stays the same after setwd().
check_dir <- function(dir, call) {
  # R's own functions cut a longer path, which then is that of another directory.
  check_length <- function(dir) {
    if (nchar(dir, "bytes") > 1023) {
      message <- "`dir` is longer than the 1023 bytes that a path can have"
      zuray_abort(message, "argument", call)
    }
    dir
  }
  dir <- path.expand(check_length(check_text(dir, "dir", call)))
  if (dir == "") {
    zuray_abort("`dir` must be the path of a directory", "argument", call)
  }
  if (!grepl("^([A-Za-z]:|[/\\\\])", dir)) {
    dir <- file.path(getwd(), dir)
  }
  normalizePath(check_length(dir), "/", mustWork = FALSE)
}

store_abort <- function(dir, problem, call, ...) {
  zuray_abort(sprintf("`%s` %s", dir, problem), "store", call, ...)
}

# What is wrong with names of files, or NA. They have to be good on every system,
# for a store can be copied to another.
file_name_problems <- function(names) {
  problems <- rep(NA_character_, length(names))
  first <- function(is, problem) {
    problems[is & is.na(problems)] <<- problem
  }
  first(startsWith(names, "."), "begins with a dot")
  first(
    grepl("[/\\\\:*?\"<>|[:cntrl:]]", names),
    "has one of the characters / \\ : * ? \" < > |, or a control character"
  )
  first(grepl("[. ]$", names), "ends with a dot or a space")
  devices <- "^(con|prn|aux|nul|com[0-9]|lpt[0-9])([.]|$)"
  first(grepl(devices, tolower(names)), "is a device on Windows")
  first(nchar(names, "bytes") > 200, "is longer than 200 bytes")
  problems
}

# The columns' names are those of their files.
check_column_files <- function(names, call) {
  problems <- file_name_problems(names)
  lower <- tolower(names)
  problems[is.na(problems) & duplicated(lower)] <-
    "differs from another only in upper and lower case"
  taken <- c(paste0(lower, ".link"), paste0(lower, ".tmp"))
  problems[is.na(problems) & lower %in% taken] <-
    "is what the engine calls a file beside that of another column"
  bad <- which(!is.na(problems))[1]
  if (!is.na(bad)) {
    message <- paste(
      "a column is stored in a file with its name, and `%s` %s;",
      "rename it, for example with `ray_select()`"
    )
    zuray_abort(sprintf(message, names[bad], problems[bad]), "argument", call)
  }
}

check_table_name <- function(table, call) {
  table <- check_text(table, "table", call)
  problem <- if (table == "") {
    "is empty"
  } else if (enc2utf8(enc2native(table)) != enc2utf8(table)) {
    "has a letter that the encoding of this session does not have"
  } else {
    file_name_problems(table)
  }
  if (!is.na(problem)) {
    message <- "`table` is the name of a directory, and `%s` %s"
    zuray_abort(sprintf(message, table, problem), "argument", call)
  }
  table
}

# The directories of dates. format() does not write the year 1 as 0001 everywhere.
date_dirs <- function(days) {
  parts <- as.POSIXlt(structure(as.double(days), class = "Date"))
  sprintf("%04d.%02d.%02d", parts$year + 1900L, parts$mon + 1L, parts$mday)
}

# ---- what is in a directory --------------------------------------------------

# list(kind, dates, others): `kind` is "none", "splayed" or "parted", and `others` is
# whether files are there that are no part of a table.
look_store <- function(dir, call) {
  if (!dir.exists(dir)) {
    if (file.exists(dir)) {
      store_abort(dir, "is a file, not a directory", call)
    }
    return(list(kind = "none", dates = character(), others = FALSE))
  }
  files <- list.files(dir, all.files = TRUE, no.. = TRUE)
  if (any(c(".d", ".current") %in% files)) {
    return(list(kind = "splayed", dates = character(), others = FALSE))
  }
  plain <- files[!startsWith(files, ".")]
  # As bytes, for a name need not be text.
  parts <- plain[grepl("^[0-9.]+$", plain, useBytes = TRUE)]
  parts <- parts[dir.exists(file.path(dir, parts))]
  dates <- grepl(date_dir, parts)
  dates[dates] <- !is.na(as_days(parts[dates]))
  if (!all(dates)) {
    problem <- paste(
      "is not partitioned by date, for it has a directory `%s`; zuray reads and",
      "writes no other partitions"
    )
    store_abort(dir, sprintf(problem, parts[!dates][1]), call)
  }
  list(
    kind = if (length(parts)) "parted" else "none",
    dates = sort(parts, method = "radix"),
    others = length(plain) > length(parts)
  )
}

as_days <- function(dirs) {
  as.Date(gsub(".", "-", dirs, fixed = TRUE), "%Y-%m-%d")
}

# The dates that have the table.
dates_with <- function(dir, table, dates) {
  dates[dir.exists(file.path(dir, dates, table))]
}

# The names of a store's tables, which are directories. A date can have files too.
store_tables <- function(dir, dates) {
  paths <- list.files(file.path(dir, dates), full.names = TRUE)
  # R does not mark their encoding, and sort() needs it. One that is no text is none of
  # a table.
  names <- enc2utf8(basename(paths[dir.exists(paths)]))
  sort(unique(names[validUTF8(names)]), method = "radix")
}

record_path <- function(files) file.path(files, ".zuray")

parted_record_path <- function(dir, table) {
  file.path(dir, paste0(".zuray-", table))
}

# The bytes of a file, or NULL where there is none. Another process can put a new file
# in its place at any time. So it is read to its end, and not for the size it had.
# Windows may not open it just then, but its name is listed.
read_bytes <- function(path) {
  try_to_read <- function() {
    tryCatch(read_to_end(path), error = function(e) NULL)
  }
  is_listed <- function() {
    tryCatch(
      basename(path) %in% list.files(dirname(path), all.files = TRUE),
      error = function(e) FALSE # the path is too long
    )
  }
  suppressWarnings(
    for (i in 1:100) {
      bytes <- try_to_read()
      if (!is.null(bytes)) {
        return(bytes)
      }
      if (!is_listed()) {
        return(NULL)
      }
      Sys.sleep(0.01)
    }
  )
  raw()
}

read_to_end <- function(path) {
  con <- file(path, "rb")
  on.exit(close(con))
  parts <- list()
  repeat {
    part <- readBin(con, "raw", 2^20)
    if (!length(part)) {
      return(unlist(c(list(raw()), parts)))
    }
    parts <- c(parts, list(part))
  }
}

# The record in a file, or NULL where Rayforce itself has written the table.
record_at <- function(bytes, dir, call) {
  if (is.null(bytes)) {
    return(NULL)
  }
  record <- read_record(bytes)
  if (is.character(record)) {
    store_abort(dir, paste("holds a table that cannot be used:", record), call)
  }
  record
}

# An answer of src/zuray_store.c. A failure there is the store's, not the engine's.
store_value <- function(x, dir, what, call) {
  if (!inherits(x, "zuray_failure") || x$kind != "engine" || x$code == "oom") {
    return(engine_value(x, call))
  }
  message <- iconv(x$message, "UTF-8", "UTF-8", sub = "")
  problem <- if (message == "") x$code else message
  store_abort(dir, paste0(what, ": ", problem), call, code = x$code)
}

is_code <- function(x, code) inherits(x, "zuray_failure") && x$code == code

# ---- opening -----------------------------------------------------------------

#' Open a table on disk
#'
#' `ray_open()` opens a table that [ray_write_splayed()] or Rayforce has written,
#' in this session or another one. It does not load the table. The verbs, such as
#' [ray_filter()], work on it as on one from [ray_table()], and only the parts of
#' the files that a query needs are read, when it runs.
#'
#' @section What comes back:
#' [as.data.frame()] and [ray_collect()] give each column the type it had when it
#' was written: its class, time zone, units and levels. zuray keeps these in a file
#' of its own beside the columns. A table that Rayforce has written has no such file.
#' Its columns come back as the results of [ray_eval()] do: times in UTC, and text as
#' character.
#'
#' A partitioned table has its rows in the order of their dates. The column of dates
#' is where it was, or the first one, called `date`, when Rayforce has written the
#' table.
#'
#' @section Which files are trusted:
#' A file can be damaged, or made to do harm, and the engine reads files without
#' looking twice. So `ray_open()` first checks that every file has the length it
#' claims. With `check = TRUE` it also reads the values. Those of text, factors and
#' logicals point somewhere, and a column that says it has no `NA` must have none. That
#' reads most of the files once, which takes some time for a large table. Use
#' `check = FALSE` only for files that you trust.
#'
#' A changed number, or a changed letter in a text, is not noticed.
#'
#' These are not opened: compressed columns, columns of lists, columns that link to
#' another table, and partitions by something other than a date. Rayforce can write
#' all of them. An index in a file is ignored.
#'
#' @section When the files change:
#' An open table keeps the files it was opened with. When [ray_write_splayed()]
#' replaces the table, on this or another system process, the open one still has the
#' old rows; open it again to see the new ones. A new table never changes files that
#' are in place. The same holds for partitions that are added.
#'
#' Deleting the directory of an open table is safe: the files are only gone when no
#' table has them open. An older Windows does not delete them until then. There,
#' remove the table with [rm()] and call [gc()] first.
#'
#' Do not edit or cut the files of an open table in place, with any program. That can
#' crash R.
#'
#' @param dir The directory of a splayed table, or the store that has the partitions.
#' @param table The name of a table in a partitioned store. It is needed only when
#'   the store has more than one.
#' @param check Whether to check the values too: see "Which files are trusted".
#' @return A table, like one from [ray_table()].
#' @section Errors:
#' `ray_open()` raises a `zuray_store_error` when there is no table in `dir`, when a
#' file is missing or damaged, when a newer version of zuray or Rayforce has written
#' it in a form that this one does not know, and when a write to a partitioned
#' table was cut off while it moved partitions in. It also raises one when other
#' processes write to the table faster than it can be opened, after twenty tries, or
#' when one is still moving partitions in after 60 seconds.
#' @seealso [ray_write_splayed()] to write one, [zuray-conditions] for the errors.
#' @examples
#' dir <- tempfile()
#' trades <- data.frame(
#'   date = as.Date("2024-01-02") + c(0, 0, 1),
#'   sym = factor(c("a", "b", "a")),
#'   price = c(1, 2, 4)
#' )
#' ray_write_splayed(ray_table(trades), dir, partition_by = "date")
#'
#' rt <- ray_open(dir)
#' day <- as.Date("2024-01-02")
#' ray_collect(ray_filter(rt, date == day))
#' identical(as.data.frame(rt, stringsAsFactors = TRUE), trades)
#' @export
ray_open <- function(dir, table = NULL, check = TRUE) {
  call <- sys.call()
  dir <- check_dir(dir, call)
  check <- check_flag(check, "check", call)
  if (!is.null(table)) {
    table <- check_table_name(table, call)
  }
  store <- look_store(dir, call)
  if (store$kind == "none") {
    store_abort(dir, "holds no table", call)
  }
  if (store$kind == "splayed") {
    if (!is.null(table)) {
      message <- "`table` is for a partitioned store, and `%s` is one table"
      zuray_abort(sprintf(message, dir), "argument", call)
    }
    return(open_splayed(dir, check, call))
  }
  open_parted(dir, table, check, call)
}

cannot_open <- "holds a table that cannot be opened"

# Another process can replace the table while it is opened. Then ray_open() looks
# again, so many times in all.
most_tries <- 20

abort_changing <- function(dir, call) {
  store_abort(
    dir,
    "changes while it is opened; try again",
    call,
    code = "changed"
  )
}

open_splayed <- function(dir, check, call) {
  for (i in seq_len(most_tries)) {
    files <- .Call(zuray_splayed_dir, dir)
    files <- store_value(files, dir, cannot_open, call)
    bytes <- read_bytes(record_path(files))
    # The record first: what it refuses, the engine need not see.
    record <- record_at(bytes, dir, call)
    x <- .Call(zuray_splayed_open, dir, files, check)
    if (!is_code(x, "changed")) {
      return(with_record(store_value(x, dir, cannot_open, call), record, call))
    }
  }
  abort_changing(dir, call)
}

# The longest that ray_open() waits for a write that is moving partitions in.
writer_seconds <- 60

open_parted <- function(dir, table, check, call) {
  tries <- 0
  until <- Sys.time() + writer_seconds
  repeat {
    table <- choose_table(dir, table, look_store(dir, call)$dates, call)
    path <- parted_record_path(dir, table)
    bytes <- read_bytes(path)
    record <- record_at(bytes, dir, call)
    if (length(record$pending)) {
      # A writer has the lock until it has moved them all in. When nothing has it, and
      # the record is still the same, the writer is gone.
      busy <- .Call(zuray_parted_busy, dir)
      if (!busy && identical(read_bytes(path), bytes)) {
        abort_cut_off(dir, table, record$pending, call)
      }
      if (Sys.time() > until) {
        store_abort(dir, "is still being written to; try again", call)
      }
      Sys.sleep(0.05)
      next
    }
    # Listed after the record was read, and before it is read again: so a write in
    # between is noticed, and one before has all of its dates here.
    dates <- dates_with(dir, table, look_store(dir, call)$dates)
    if (length(dates) == 0) {
      abort_no_table(dir, table, call)
    }
    x <- open_dates(dir, table, dates, record, check, call)
    if (!is_code(x, "changed") && identical(read_bytes(path), bytes)) {
      return(with_record(store_value(x, dir, cannot_open, call), record, call))
    }
    tries <- tries + 1
    if (tries == most_tries) {
      abort_changing(dir, call)
    }
  }
}

abort_cut_off <- function(dir, table, pending, call) {
  problem <- paste(
    "has a table `%s` of which a write was cut off, with the partition %s%s; write",
    "these dates again, with `overwrite = TRUE`"
  )
  problem <- sprintf(problem, table, pending[1], and_more(pending))
  store_abort(dir, problem, call)
}

# " and 2 more" after the first of three.
and_more <- function(x) {
  if (length(x) > 1) sprintf(" and %d more", length(x) - 1L) else ""
}

abort_no_table <- function(dir, table, call) {
  store_abort(dir, sprintf("has no table `%s`", table), call)
}

choose_table <- function(dir, table, dates, call) {
  if (!is.null(table)) {
    if (length(dates_with(dir, table, dates)) == 0) {
      abort_no_table(dir, table, call)
    }
    return(table)
  }
  tables <- store_tables(dir, dates)
  if (length(tables) == 0) {
    store_abort(dir, "holds no table", call)
  }
  if (length(tables) > 1) {
    message <- "`%s` has more than one table; `table` must be one of %s"
    options <- paste0("`", tables, "`", collapse = ", ")
    zuray_abort(sprintf(message, dir, options), "argument", call)
  }
  tables
}

# A handle to the table over these dates, or a failure.
open_dates <- function(dir, table, dates, record, check, call) {
  what <- subject("the dates", NULL, "", call)
  keys <- copy_in(column_plan(as_days(dates), what), FALSE, what)
  on.exit(handle_release(keys))
  key <- key_name(record)
  place <- if (is.null(record$key)) 0L else record$key - 1L
  .Call(zuray_parted_open, dir, table, dates, keys, key, place, check)
}

# The column that a table is partitioned by. Rayforce calls it `date`.
key_name <- function(record) {
  if (is.null(record$key)) "date" else record$columns[[record$key]]$name
}

# The table with what the record knows of its columns. It says nothing of a column
# that has another type now, which Rayforce may have written.
with_record <- function(x, record, call) {
  info <- table_info(x, call)
  known <- match(info$names, column_names(record$columns))
  templates <- Map(
    function(type, i) {
      column <- if (!is.na(i)) record$columns[[i]]
      if (identical(column$type, type)) column$template
    },
    info$types,
    known
  )
  .Call(zuray_table_template, x, list(columns = unname(templates)))
}

# ---- writing -----------------------------------------------------------------

#' Write a table to disk
#'
#' `ray_write_splayed()` writes a table, or the result of a query, to files that
#' [ray_open()] opens again without loading them. A splayed table is a directory
#' with one file for each column. With `partition_by`, the rows of each date go to a
#' directory of their own, and a query for some dates reads only the files of those.
#'
#' @section Partitions:
#' `partition_by` names a column of dates. The table then is in
#' `dir/2024.01.02/table` and so on, and `dir` can have more tables beside it. The
#' dates are in the names of the directories, so their column has no file. This is
#' how kdb+ and Rayforce lay out a store.
#'
#' Writing to a store that is there adds dates to the table. It must have the same
#' columns in the same order. They keep the classes and time zones that they have in
#' the store, and a factor gets the levels that are new. With `overwrite = TRUE` the
#' rows of a date that is there are replaced, and all other dates stay.
#'
#' The rows of a date keep their order.
#'
#' @section When it fails:
#' A write that fails, or that is stopped with Ctrl-C, leaves the table that was
#' there, or none. This holds for all partitions of one call together. The new files
#' are opened before they take the place of the old ones. Once the
#' partitions are being moved into their place, Ctrl-C waits until all of them are.
#' If R is killed or the disk fails just then, [ray_open()] refuses the table until
#' these dates are written again.
#'
#' Two processes cannot write to one directory at a time: the second gets an error
#' after it has waited for a second. Others can read the table meanwhile. A query
#' runs before that. If another process has written a table by its end that this one
#' does not fit, the write is refused.
#'
#' @section What is stored:
#' * The names of the columns become names of files. So a name such as `a/b` or
#'   `con`, which some system does not take, is refused.
#' * Classes, time zones, units and levels are stored, and other attributes of a
#'   column if they are plain vectors. Row names and names of elements are not.
#' * A logical column that a query computed can have `NA`, which the engine's logical
#'   type cannot. It is stored as an integer and comes back as a logical. Dates are
#'   added to such a column only from another one like it.
#' * The symbols of a store, its distinct strings, are in one file that only grows.
#'   Text that no row has any more stays in it.
#'
#' @param rt A table from [ray_table()] or [ray_open()], or a query.
#' @param dir The directory to write to. It is created if it is not there.
#' @param partition_by `NULL`, or the name of the column of dates to partition by.
#' @param table The name of the table in a partitioned store. By default it is
#'   `"table"`, also where the store has a table of another name: this then is a
#'   second one. Two tables of a store cannot have names that differ only in case.
#' @param overwrite Whether to replace a table that is there, or its partitions of
#'   the same dates. By default they are an error.
#' @return `dir`, invisibly.
#' @section Errors:
#' `ray_write_splayed()` raises
#'
#' * a `zuray_store_error` when there is a table already, when `dir` has other files
#'   in it, when the columns are not those of the table to add to, when a file
#'   cannot be written, or when [ray_open()] would refuse what was;
#' * a `zuray_value_error` when a date is missing or outside the years 0 to 9999;
#' * a `zuray_argument_error` when a column's name cannot be that of a file.
#' @seealso [ray_open()].
#' @examples
#' trades <- data.frame(sym = c("a", "b", "a"), price = c(1, 2, 4))
#' rt <- ray_table(trades)
#'
#' dir <- tempfile()
#' ray_write_splayed(rt, dir)
#' list.files(dir)
#' ray_open(dir)
#'
#' # A query can be written too, and can read the table it replaces
#' dear <- ray_filter(ray_open(dir), price > 1)
#' ray_write_splayed(dear, dir, overwrite = TRUE)
#' ray_collect(ray_open(dir))
#' @export
ray_write_splayed <- function(
  rt,
  dir,
  partition_by = NULL,
  table = NULL,
  overwrite = FALSE
) {
  call <- sys.call()
  if (!inherits(rt, c("zuray_query", "zuray_table"))) {
    message <- "`rt` must be a table from `ray_table()`, or a query"
    zuray_abort(message, "argument", call)
  }
  dir <- check_dir(dir, call)
  overwrite <- check_flag(overwrite, "overwrite", call)
  if (is.null(partition_by)) {
    if (!is.null(table)) {
      message <- "`table` names a table in a partitioned store; use `partition_by`"
      zuray_abort(message, "argument", call)
    }
  } else {
    partition_by <- check_text(partition_by, "partition_by", call)
    table <- check_table_name(if (is.null(table)) "table" else table, call)
  }
  parted <- !is.null(partition_by)
  # Before the query runs, which can take long.
  check_place(look_store(dir, call), dir, parted, overwrite, call)
  source <- stored_source(rt, call)
  on.exit(handle_release(source$handle))
  days <- if (parted) partition_days(source, partition_by, call)
  bytes <- checked_record(list(columns = source$columns), dir, call)

  # What is there decides what may be written. So look again, now that no other process
  # can write (#58).
  lock <- store_lock(dir, call)
  on.exit(store_unlock(lock), add = TRUE)
  store <- look_store(dir, call)
  check_place(store, dir, parted, overwrite, call)
  if (parted) {
    dates <- store$dates
    write_parted(source, days, dir, table, partition_by, dates, overwrite, call)
  } else {
    done <- .Call(zuray_splayed_write, source$handle, dir, overwrite, bytes)
    store_value(done, dir, cannot_write, call)
  }
  invisible(dir)
}

# Only one process at a time has the lock of a store. It creates the directory.
store_lock <- function(dir, call) {
  store_value(.Call(zuray_store_lock, dir), dir, cannot_write, call)
}

store_unlock <- function(lock) .Call(zuray_store_unlock, lock)

check_place <- function(store, dir, parted, overwrite, call) {
  if (store$kind == "splayed") {
    if (parted) {
      store_abort(dir, "holds a table that is not partitioned", call)
    }
    if (!overwrite) {
      problem <- "holds a table already; `overwrite = TRUE` replaces it"
      store_abort(dir, problem, call)
    }
  } else if (store$kind == "parted") {
    if (!parted) {
      store_abort(dir, "holds partitions; `partition_by` adds to them", call)
    }
  } else if (store$others) {
    store_abort(dir, "holds other files, and no table", call)
  }
}

# What is written: a handle to a table with plain columns, whose names in the engine
# are those in R, and what the record says of each.
stored_source <- function(rt, call) {
  columns <- NULL
  handle <- rt
  if (inherits(rt, "zuray_query")) {
    handle <- query_handle(rt, call)
    on.exit(handle_release(handle), add = TRUE)
    columns <- rt$columns
  }
  info <- result_info(handle, call, columns)
  if (any(info$empty)) {
    # No rows, so this is no copy to speak of.
    df <- frame_out(handle, call, TRUE, FALSE, columns)
    empty <- frame_in(df, info$names[info$types == "STR"], FALSE, call)
    on.exit(handle_release(empty), add = TRUE)
    handle <- empty
    info <- result_info(handle, call)
  }
  strange <- which(!info$types %in% vector_types)[1]
  if (!is.na(strange)) {
    name <- info$names[strange]
    problem <- "has the engine type %s, which zuray does not store"
    refuse(
      subject(sprintf("column `%s`", name), name, "", call),
      sprintf(problem, info$types[strange])
    )
  }
  check_column_files(info$names, call)
  described <- lapply(seq_along(info$names), function(i) {
    list(
      name = info$names[i],
      type = info$types[i],
      template = row_free(info$template$columns[[i]])
    )
  })
  named <- engine_value(.Call(zuray_table_named, handle, info$names), call)
  list(handle = named, columns = described, rows = info$rows)
}

cannot_write <- "cannot be written"

# The days of the column to partition by.
partition_days <- function(source, by, call) {
  at <- match(by, column_names(source$columns))
  if (is.na(at)) {
    message <- sprintf("`partition_by`: there is no column `%s`", by)
    zuray_abort(message, "argument", call)
  }
  if (source$columns[[at]]$type != "DATE") {
    message <- "`partition_by`: column `%s` is not one of dates"
    zuray_abort(sprintf(message, by), "argument", call)
  }
  if (length(source$columns) == 1) {
    message <- "a partitioned table needs a column besides the one of dates"
    zuray_abort(message, "argument", call)
  }
  if (source$rows == 0) {
    message <- "a table without rows has no dates to partition by"
    zuray_abort(message, "argument", call)
  }
  days <- engine_value(.Call(zuray_table_days, source$handle, at), call)
  if (inherits(days, "zuray_misfit")) {
    problem <- "has no date from the year 0 to 9999 in row %.0f"
    where <- subject(sprintf("column `%s`", by), by, "", call)
    refuse(where, sprintf(problem, days$row), days$row)
  }
  days
}

# `there` are the dates of the store, which is locked.
write_parted <- function(
  source,
  days,
  dir,
  table,
  by,
  there,
  overwrite,
  call
) {
  dates <- date_dirs(days)

  bytes <- read_bytes(parted_record_path(dir, table))
  old <- record_at(bytes, dir, call)
  check_table_case(dir, table, there, call)
  had <- dates_with(dir, table, there)
  check_dates(dir, table, old, had, dates, overwrite, call)
  columns <- source$columns
  at <- match(by, column_names(columns))
  kept <- setdiff(had, dates)
  if (length(kept)) {
    if (by != key_name(old)) {
      problem <- "has a table `%s` that is partitioned by `%s`, and not by `%s`"
      problem <- sprintf(problem, table, key_name(old), by)
      store_abort(dir, problem, call)
    }
    x <- open_dates(dir, table, kept, old, FALSE, call)
    x <- with_record(store_value(x, dir, cannot_open, call), old, call)
    on.exit(handle_release(x))
    columns <- added_columns(table_info(x, call), columns, at, dir, table, call)
  }
  record <- list(
    columns = columns,
    key = at,
    writes = if (is.null(old$writes)) 1L else old$writes %% 999999999L + 1L
  )
  records <- list(
    bytes,
    checked_record(c(record, list(pending = dates)), dir, call),
    checked_record(record, dir, call)
  )
  done <- .Call(
    zuray_parted_write,
    source$handle,
    at,
    dir,
    table,
    dates,
    days,
    overwrite,
    records
  )
  store_value(done, dir, cannot_write, call)
}

# Two tables cannot differ in case alone, for then they are one on some systems. There
# dir.exists() takes one name for the other, so this compares with those in the directories.
check_table_case <- function(dir, table, dates, call) {
  tables <- store_tables(dir, dates)
  same <- tables[tolower(tables) == tolower(table)]
  if (length(same) && !table %in% same) {
    store_abort(dir, sprintf("has a table called `%s`", same[1]), call)
  }
}

# `had` are the dates that the table has, and `dates` those to write.
check_dates <- function(dir, table, record, had, dates, overwrite, call) {
  both <- intersect(dates, had)
  if (length(both) && !overwrite) {
    problem <- "has rows of `%s` for %s%s; `overwrite = TRUE` replaces them"
    store_abort(dir, sprintf(problem, table, both[1], and_more(both)), call)
  }
  left <- setdiff(record$pending, dates)
  if (length(left)) {
    problem <- paste(
      "has a table `%s` of which a write was cut off, with the partition %s; write",
      "that date too"
    )
    store_abort(dir, sprintf(problem, table, left[1]), call)
  }
}

# What the record says of the columns when dates are added to a table that has some.
# `info` is that table's.
added_columns <- function(info, columns, at, dir, table, call) {
  names <- column_names(columns)
  new <- described_types(
    vapply(columns, `[[`, "", "type"),
    lapply(columns, `[[`, "template")
  )
  old <- described_types(info$types, info$template$columns)
  if (!identical(names, info$names) || !identical(new, old)) {
    listed <- function(names, types) {
      paste(sprintf("`%s` %s", names, types), collapse = ", ")
    }
    problem <- "has a table `%s` with other columns: %s, and not %s"
    problem <- sprintf(
      problem,
      table,
      listed(info$names, old),
      listed(names, new)
    )
    store_abort(dir, problem, call)
  }
  for (i in seq_along(columns)) {
    old <- info$template$columns[[i]]
    new <- columns[[i]]$template
    levels <- all_levels(old$attributes, new$attributes)
    if (is.null(levels) && "factor" %in% old$attributes[["class"]]) {
      problem <- paste(
        "has a table `%s` whose column `%s` is an ordered factor with other",
        "levels"
      )
      store_abort(dir, sprintf(problem, table, names[i]), call)
    }
    if (!is.null(levels)) {
      old$attributes$levels <- levels
    }
    # Not with `$<-`, which would take NULL for no element.
    columns[[i]]["template"] <- list(old)
  }
  columns
}

# The engine's types of columns. One of integers can have the logicals of a query, which
# are not the same.
described_types <- function(types, templates) {
  logical <- vapply(
    templates,
    function(x) identical(x$storage, "logical"),
    NA
  )
  types[logical & types == "I32"] <- "I32 (logical)"
  types
}

# The levels that a factor in a store has after rows of another column are added, and
# NULL when there is no factor or the rows do not fit. `$` would match a part of a name.
all_levels <- function(old, new) {
  if (!"factor" %in% old[["class"]]) {
    return(NULL)
  }
  if (!"ordered" %in% old[["class"]]) {
    return(union(old[["levels"]], new[["levels"]]))
  }
  if (
    all(new[["levels"]] %in% old[["levels"]]) && "factor" %in% new[["class"]]
  ) {
    old[["levels"]]
  }
}
