# Tables on disk for the tests.

# A path for a store, which is removed when the test ends.
local_store <- function(env = parent.frame()) {
  path <- withr::local_tempfile(pattern = "zt_store_", .local_envir = env)
  normalizePath(path, "/", mustWork = FALSE)
}

# Write `df` as Rayforce itself does, without zuray's record.
rayforce_write <- function(df, dir, symbols = file.path(dir, ".sym"), ...) {
  dir.create(dirname(dir), showWarnings = FALSE, recursive = TRUE)
  text <- '(do (.db.splayed.set "%s/" t "%s") 1)'
  ray_eval(sprintf(text, dir, symbols), t = ray_table(df, ...))
  invisible(dir)
}

# The directory with a splayed table's files.
files_of <- function(dir) engine_value(.Call(zuray_splayed_dir, dir))

# Change the bytes of a file. As a new file, for the old one may be mapped.
change_file <- function(path, change) {
  bytes <- change(readBin(path, "raw", file.size(path)))
  unlink(path)
  writeBin(bytes, path)
}

# A table with a column of each kind of file, in three dates.
stored_trades <- function(n = 30) {
  data.frame(
    sym = factor(rep_len(c("b", "a", NA), n), levels = c("b", "a", "unused")),
    date = as.Date("2024-01-01") + sort(rep_len(c(0, 1, 3), n)),
    price = rep_len(c(1.5, NA, 3), n),
    size = seq_len(n),
    buy = rep_len(c(TRUE, FALSE), n),
    note = rep_len(c("x", "longer than twelve bytes", NA, "y"), n)
  )
}

write_trades <- function(dir, df = stored_trades(), ...) {
  ray_write_splayed(ray_table(df, strings = "note"), dir, ...)
}

# A stored table as it was written: what was a factor is one.
as_written <- function(rt) {
  df <- as.data.frame(rt)
  templates <- table_info(rt)$template$columns
  were <- vapply(templates, function(x) "factor" %in% x$attributes$class, NA)
  df[were] <- as.data.frame(rt, stringsAsFactors = TRUE)[were]
  df
}

read_store <- function(dir, ...) as_written(ray_open(dir, ...))

# A call that is refused, and leaves the store as it was.
expect_store_error <- function(expr, dir = NULL) {
  contents <- function() {
    files <- list.files(dir, all.files = TRUE, recursive = TRUE)
    # Windows lets no one read a file that is locked.
    files <- files[basename(files) != ".zuray.lock"]
    tools::md5sum(file.path(dir, files))
  }
  before <- if (!is.null(dir)) contents()
  e <- expect_error(expr, class = "zuray_store_error")
  if (!is.null(dir)) {
    expect_identical(contents(), before)
  }
  invisible(e)
}

# A store of each kind, with a column of every kind of file: fixed width, symbols,
# logicals, and text in and outside its 16 bytes. The path of a table's files too.
damage_stores <- function(dir) {
  splayed <- file.path(dir, "splayed")
  parted <- file.path(dir, "parted")
  write_trades(splayed)
  write_trades(parted, partition_by = "date")
  list(
    splayed = list(dir = splayed, files = splayed, root = splayed),
    parted = list(
      dir = parted,
      files = file.path(parted, "2024.01.02", "table"),
      root = parted
    )
  )
}

# Where a field of a column file begins or ends: the header is mark, unused, mmod,
# order, type, attributes, count of references, number of values.
header_ends <- c(4, 16, 17, 18, 19, 20, 24, 32)

# What the checks in src/zuray_store.c and R/record.R call a file of a store.
file_label <- function(path) {
  name <- basename(path)
  if (startsWith(name, ".zuray")) {
    return("the file of zuray's own beside the columns")
  }
  switch(
    name,
    .d = "the list of columns",
    .sym = "the symbol file",
    sprintf("column `%s`", name)
  )
}

# Opening the store is an error, with these `words`, a pattern. They say which of our
# checks refused it. The engine refuses many of these files too, but not all, and only
# after it has mapped them.
expect_damaged <- function(store, words, info = NULL) {
  for (check in c(TRUE, FALSE)) {
    e <- tryCatch(ray_open(store$dir, check = check), error = identity)
    said <- if (inherits(e, "error")) conditionMessage(e) else ""
    # The message names the store, not a place in the engine.
    named <- grepl(basename(store$dir), said, fixed = TRUE)
    # One expectation, unless something is wrong: there are thousands.
    if (inherits(e, "zuray_store_error") && grepl(words, said) && named) {
      succeed()
      next
    }
    expect_s3_class(e, "zuray_store_error")
    expect_match(said, words, info = paste(info, check))
    fail(sprintf(
      "%s (%s, check = %s)",
      said,
      paste(info, collapse = " "),
      check
    ))
  }
}

# Change the number of values in a column's header.
set_length <- function(path, n) {
  change_file(path, function(x) {
    x[25:32] <- c(writeBin(as.integer(n), raw(), endian = "little"), raw(4))
    x
  })
}

# A record with these lines, and the right checksum.
record_with <- function(lines) {
  body <- charToRaw(paste0(lines, "\n", collapse = ""))
  first <- sprintf("zuray-store 1 %s\n", checksum(body))
  c(charToRaw(first), body)
}

# Run `run()`, and `other()`, a write as of another process, just before its step `k`. A
# step is a look at the disk, or the query. Gives what both returned, or NULL when
# `run()` has fewer steps before it has the store's lock. From there on no other write
# can come in, so every step only looks whether the lock is held.
with_other_write <- function(k, dir, run, other) {
  steps <- c(
    "look_store",
    "stored_source",
    "read_bytes",
    "dates_with",
    "store_tables",
    "open_dates"
  )
  before <- 0
  locked <- FALSE
  written <- NULL
  inside <- FALSE
  try_store <- function(f) {
    tryCatch(f(), zuray_store_error = identity)
  }
  hook <- function(f) {
    force(f)
    function(...) {
      if (locked) {
        expect_true(.Call(zuray_parted_busy, dir))
      } else if (!inside) {
        before <<- before + 1
        if (before == k) {
          inside <<- TRUE
          written <<- list(try_store(other))
          inside <<- FALSE
        }
      }
      f(...)
    }
  }
  mocks <- lapply(mget(steps, asNamespace("zuray")), hook)
  take <- store_lock
  mocks$store_lock <- function(...) {
    lock <- take(...)
    locked <<- !inside
    lock
  }
  do.call(local_mocked_bindings, c(mocks, .package = "zuray"))
  value <- try_store(run)
  expect_false(.Call(zuray_parted_busy, dir))
  if (!is.null(written)) list(run = value, other = written[[1]])
}

# Whether a write has ended, for a store that is written to all the time. To open it
# would be a race with the writer, which a slow process loses.
is_written <- function(dir) {
  if (file.exists(file.path(dir, ".current"))) {
    return(TRUE) # a splayed table, from its second write on
  }
  bytes <- read_bytes(parted_record_path(dir, "table"))
  !is.null(bytes) && length(read_record(bytes)$pending) == 0
}

# A table is written again and again in another process, which Ctrl-C or a kill then
# stops. `dir` afterwards has one of the tables that it writes, or none. It rests for
# `pause` seconds after each.
stop_writing <- function(dir, by, stop, pause = 0) {
  process <- in_process(
    function(dir, by, pause) {
      .Call(zuray:::zuray_test_hear_ctrl_c, TRUE)
      n <- 3e5
      df <- data.frame(
        date = as.Date("2024-01-01") + rep(0:2, each = n / 3),
        i = 0L,
        k = rep_len(sprintf("s%d", 1:1000), n),
        new = ""
      )
      cat("ready\n")
      flush(stdout())
      how <- "returned"
      tryCatch(
        for (i in 1:10000) {
          df$i <- i
          df$new <- paste("write", i) # so that the symbol file grows
          ray_write_splayed(ray_table(df), dir, by, overwrite = TRUE)
          Sys.sleep(pause)
        },
        interrupt = function(e) how <<- class(e)
      )
      list(how = how, stopped = as.numeric(Sys.time()))
    },
    list(dir, by, pause),
    start = callr::r_bg
  )
  stop(process)
}

# The pause for a writer that a reader here can keep up with: five times what it takes to
# open a small table. That is little, unless valgrind or gctorture slows this process
# down, for they leave the other one as fast as it is.
reader_pause <- function(by) {
  dir <- local_store()
  write_trades(dir, partition_by = by)
  # The first time R compiles the functions too.
  5 * min(replicate(3, system.time(ray_open(dir))[["elapsed"]]))
}

expect_whole <- function(dir) {
  df <- as.data.frame(ray_open(dir))
  expect_identical(nrow(df), 300000L)
  expect_length(unique(df$i), 1)
  expect_identical(unique(df$new), paste("write", df$i[1]))
  expect_identical(df$k, rep_len(sprintf("s%d", 1:1000), 3e5))
}
