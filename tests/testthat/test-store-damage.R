# The files of a store are untrusted: whatever is in them, opening the store is an
# error of its class, or a table that is whole. tests/c/fuzz_store.c does the same
# with changes that nobody thought of.

test_that("a file that is cut anywhere is an error", {
  for (store in damage_stores(local_store())) {
    record <- list.files(store$root, "^[.]zuray", all.files = TRUE)
    record <- setdiff(record, ".zuray.lock")
    files <- c(
      file.path(store$files, c(".d", "sym", "price", "size", "buy", "note")),
      file.path(store$root, c(".sym", record))
    )
    expect_true(all(file.exists(files)))
    for (path in files) {
      whole <- readBin(path, "raw", file.size(path))
      size <- length(whole)
      # A STR column has a second header after its values, before the text.
      ends <- c(header_ends, size - 32, size)
      cuts <- sort(unique(as.vector(outer(c(-1, 0, 1), ends, `+`))))
      expect_true(all(c(size - 1, 31, 33) %in% cuts))
      for (cut in c(0, cuts[cuts > 0 & cuts < size])) {
        change_file(path, function(x) whole[seq_len(cut)])
        how <- if (basename(path) %in% record) {
          "is damaged"
        } else if (cut == 0) {
          "is empty"
        } else if (basename(path) == ".sym") {
          "is (cut short|damaged)" # damaged: in the last text
        } else {
          "is cut short"
        }
        words <- paste(file_label(path), how)
        expect_damaged(store, words, paste(basename(path), cut, "of", size))
      }
      change_file(path, function(x) whole)
    }
    expect_identical(read_store(store$dir), stored_trades())
  }
})

test_that("every cut of a small text column is an error", {
  dir <- local_store()
  df <- data.frame(x = c("longer than twelve bytes", "short", NA))
  ray_write_splayed(ray_table(df, strings = "x"), dir)
  path <- file.path(dir, "x")
  whole <- readBin(path, "raw", file.size(path))
  store <- list(dir = dir)
  for (cut in seq_len(length(whole) - 1)) {
    change_file(path, function(x) whole[seq_len(cut)])
    expect_damaged(store, "column `x` is cut short", cut)
  }
  # More than the values is no harm.
  for (more in c(1, 31, 32, 33)) {
    change_file(path, function(x) c(whole, raw(more)))
    expect_identical(as.data.frame(ray_open(dir)), df)
  }
})

test_that("a file that is missing is an error", {
  for (store in damage_stores(local_store())) {
    files <- file.path(store$files, c("sym", "price", "note"))
    for (path in c(files, file.path(store$root, ".sym"))) {
      whole <- readBin(path, "raw", file.size(path))
      unlink(path)
      words <- paste(file_label(path), "is missing")
      if (basename(path) == ".sym") {
        # It is looked for when a column needs it.
        words <- "the symbol file of (2024.01.01: )?column `sym` is missing"
      }
      expect_damaged(store, words, path)
      # Nor is a directory a file.
      dir.create(path)
      expect_damaged(store, paste(file_label(path), "is not a file"), path)
      unlink(path, recursive = TRUE)
      writeBin(whole, path)
    }
    expect_identical(read_store(store$dir), stored_trades())
  }
})

test_that("a partition or table without its list of columns is an error", {
  stores <- damage_stores(local_store())
  unlink(file.path(stores$splayed$files, ".d"))
  expect_damaged(stores$splayed, "holds no table")
  unlink(file.path(stores$parted$files, ".d"))
  expect_damaged(stores$parted, "2024.01.02: the list of columns is missing")
})

test_that("columns of unequal length are an error", {
  for (store in damage_stores(local_store())) {
    n <- if (basename(store$dir) == "splayed") 30 else 10
    for (name in c("sym", "price", "size", "buy")) {
      path <- file.path(store$files, name)
      for (len in c(0, n - 1, n + 1, .Machine$integer.max)) {
        set_length(path, len)
        # Too many for the file, or not as many as the others.
        words <- if (len > n) {
          sprintf("column `%s` is cut short", name)
        } else {
          "has [0-9]+ values for [0-9]+ rows"
        }
        expect_damaged(store, words, paste(name, len))
      }
      set_length(path, n)
    }
    expect_identical(read_store(store$dir), stored_trades())
    # A length below zero, and one whose size in bytes is too large for 64 bits.
    for (bytes in list(
      rep(0xff, 8),
      c(4, rep(0, 6), 0x20),
      c(4, rep(0, 6), 0x7f)
    )) {
      change_file(file.path(store$files, "price"), function(x) {
        x[25:32] <- as.raw(bytes)
        x
      })
      expect_damaged(store, "column `price` is cut short", bytes)
    }
  }
})

test_that("all columns shorter than they were are one table", {
  dir <- local_store()
  df <- data.frame(a = 1:3, b = c(1, 2, 3))
  ray_write_splayed(ray_table(df), dir)
  set_length(file.path(dir, "a"), 2)
  set_length(file.path(dir, "b"), 2)
  expect_identical(as.data.frame(ray_open(dir)), df[1:2, ])
})

test_that("values that point outside are an error, when they are checked", {
  expect_checked <- function(store, info) {
    expect_error(ray_open(store$dir), class = "zuray_store_error", info = info)
    expect_s3_class(ray_open(store$dir, check = FALSE), "zuray_table")
  }
  for (store in damage_stores(local_store())) {
    n <- if (basename(store$dir) == "splayed") 30 else 10
    at <- function(name, i, width, value) {
      path <- file.path(store$files, name)
      old <- NULL
      change_file(path, function(x) {
        bytes <- 32 + (i - 1) * width + seq_along(value)
        old <<- x[bytes]
        x[bytes] <- as.raw(value)
        x
      })
      old
    }
    # There are 4 symbols: "", b and a, and the null one is the first.
    path <- file.path(store$root, ".sym")
    symbols <- readBin(path, "raw", 12)
    count <- readBin(symbols[5:8], "integer", endian = "little")
    for (i in c(1, n)) {
      old <- at("sym", i, 1, count - 1)
      expect_s3_class(ray_open(store$dir), "zuray_table")
      at("sym", i, 1, count)
      expect_checked(store, paste("symbol", i))
      at("sym", i, 1, old)

      old <- at("buy", i, 1, 2)
      expect_checked(store, paste("logical", i))
      at("buy", i, 1, old)
    }
    expect_identical(read_store(store$dir), stored_trades())
  }
})

test_that("a column that hides its missing values is an error (#62)", {
  # Every type with a value for NA of its own. The engine reads the mark in the header
  # and not the values, and then takes that value for a number.
  source <- local_store()
  text <- paste(
    sprintf('(do (.db.splayed.set "%s/"', source),
    "(table [day i16 i32 i64 f32 f64 date time at span]",
    "(list (as 'DATE [8766 8766 8767 8767]) (as 'I16 [1 2 3 0N])",
    "(as 'I32 [1 2 3 0N]) [1 2 3 0N] (as 'F32 [1.0 2.0 3.0 0Nf])",
    "[1.0 2.0 3.0 0Nf] (as 'DATE [1 2 3 0N]) (as 'TIME [1 2 3 0N])",
    "(as 'TIMESTAMP [1 2 3 0N]) (as 'TIMESPAN [1 2 3 0N])))",
    sprintf('"%s/.sym") 1)', source)
  )
  ray_eval(text)
  hide <- function(path) {
    change_file(path, function(x) {
      expect_identical(x[20], as.raw(0x40))
      x[20] <- as.raw(0)
      x
    })
  }
  columns <- c(
    "i16",
    "i32",
    "i64",
    "f32",
    "f64",
    "date",
    "time",
    "at",
    "span"
  )
  for (by in list(NULL, "day")) {
    for (name in columns) {
      dir <- local_store()
      ray_write_splayed(ray_open(source), dir, by)
      files <- if (is.null(by)) dir else file.path(dir, "2024.01.02", "table")
      expect_no_error(ray_open(dir))
      hide(file.path(files, name))
      e <- expect_store_error(ray_open(dir), dir)
      expect_match(conditionMessage(e), sprintf("`%s` has a missing", name))
      expect_no_error(ray_open(dir, check = FALSE))
    }
  }
})

test_that("a missing value is found wherever the blocks end (#62)", {
  # The check reads 2^20 values at a time.
  n <- 2^20 + 2
  x <- rep(1L, n)
  for (i in c(1, 2^20, 2^20 + 1, n)) {
    dir <- local_store()
    x[i] <- NA
    ray_write_splayed(ray_table(data.frame(x)), dir)
    x[i] <- 1L
    change_file(file.path(dir, "x"), function(bytes) {
      bytes[20] <- as.raw(0)
      bytes
    })
    expect_store_error(ray_open(dir), dir)
  }
})

test_that("a symbol outside is found wherever the blocks end", {
  # They are checked 2^20 at a time. With 301 symbols each takes 2 bytes.
  block <- 2^20
  df <- data.frame(k = gl(300, 1, block + 1, sprintf("s%03d", 1:300)))
  dir <- rayforce_write(df, local_store())
  path <- file.path(dir, "k")
  whole <- readBin(path, "raw", file.size(path))
  expect_length(whole, 32 + 2 * nrow(df))
  put <- function(row, symbol) {
    change_file(path, function(x) {
      whole[32 + 2 * (row - 1) + 1:2] <-
        writeBin(as.integer(symbol), raw(), size = 2, endian = "little")
      whole
    })
  }
  for (row in c(1, block, block + 1)) {
    put(row, 301)
    e <- expect_error(ray_open(dir), class = "zuray_store_error", info = row)
    expect_match(conditionMessage(e), "has symbols that", fixed = TRUE)
    put(row, 300)
    expect_identical(as.data.frame(ray_open(dir))$k[row], "s300")
  }
})

test_that("text outside the file is an error", {
  dir <- local_store()
  text <- c("longer than twelve bytes", "another long text")
  df <- data.frame(x = text)
  ray_write_splayed(ray_table(df, strings = "x"), dir)
  path <- file.path(dir, "x")
  whole <- readBin(path, "raw", file.size(path))
  # A cell is the length, the first four bytes, the place in the pool and a hash.
  pool <- sum(nchar(text))
  try_cell <- function(cell, len = NULL, at = NULL) {
    change_file(path, function(x) {
      x <- whole
      first <- 32 + (cell - 1) * 16
      put <- function(v) writeBin(as.integer(v), raw(), endian = "little")
      if (!is.null(len)) {
        x[first + 1:4] <- put(len)
      }
      if (!is.null(at)) {
        x[first + 9:12] <- put(at)
      }
      x
    })
    opened <- tryCatch(ray_open(dir), zuray_store_error = function(e) NULL)
    if (is.null(opened)) NULL else nchar(as.data.frame(opened)$x[cell])
  }
  # The second text begins where the first ends.
  second <- readBin(whole[32 + 16 + 9:12], "integer", endian = "little")
  expect_identical(second, nchar(text[1]))
  expect_identical(try_cell(2, at = pool - nchar(text[2])), nchar(text[2]))
  expect_null(try_cell(2, at = pool - nchar(text[2]) + 1))
  expect_null(try_cell(2, at = -1))
  expect_null(try_cell(2, len = nchar(text[2]) + 1))
  expect_null(try_cell(1, len = pool + 1))
  expect_null(try_cell(1, len = .Machine$integer.max))

  # Without the check a table opens, but for one that has no hashes: the engine would
  # read all of its text at once. The mark that says so is the count of references.
  expect_identical(rawToChar(whole[21:24]), "HASH")
  expect_s3_class(ray_open(dir, check = FALSE), "zuray_table")
  whole[21:24] <- as.raw(0)
  expect_null(try_cell(1, len = pool + 1))
  expect_damaged(list(dir = dir), "column `x` has text outside the file")
})

test_that("a type that is not known is an error", {
  for (store in damage_stores(local_store())) {
    path <- file.path(store$files, "price")
    whole <- readBin(path, "raw", file.size(path))
    good <- 0
    for (type in 0:255) {
      change_file(path, function(x) {
        whole[19] <- as.raw(type)
        whole
      })
      # Another type of eight bytes or less can be read as it is.
      read <- tryCatch(
        dim(as.data.frame(ray_open(store$dir))),
        zuray_store_error = function(e) NULL,
        zuray_value_error = function(e) NULL
      )
      if (!is.null(read)) {
        good <- good + 1
        expect_identical(read, c(30L, 6L))
      }
    }
    # Refused by its number, before a width is looked up for it.
    for (type in c(0, 60, 127, 128, 255)) {
      change_file(path, function(x) {
        whole[19] <- as.raw(type)
        whole
      })
      e <- expect_store_error(ray_open(store$dir), store$dir)
      expect_match(
        conditionMessage(e),
        "a type that is not known",
        fixed = TRUE
      )
    }
    # The other partitions still have the type that it was.
    if (basename(store$dir) == "parted") {
      expect_identical(good, 1)
    } else {
      expect_gt(good, 1)
      expect_lt(good, 14)
    }
  }
})

test_that("a symbol file that claims more than it has is an error", {
  for (store in damage_stores(local_store())) {
    path <- file.path(store$root, ".sym")
    whole <- readBin(path, "raw", file.size(path))
    # The number of texts is in 8 bytes after the mark. Each takes 4 bytes or more,
    # so the engine is not asked to make room for more than that.
    most <- (length(whole) - 12) %/% 4
    small <- function(n) {
      c(writeBin(as.integer(n), raw(), endian = "little"), raw(4))
    }
    # The texts here are so short that this is their number.
    expect_identical(whole[5:12], small(most))
    counts <- list(
      small(most + 1),
      small(.Machine$integer.max),
      as.raw(rep(0xff, 8))
    )
    for (i in seq_along(counts)) {
      change_file(path, function(x) {
        whole[5:12] <- counts[[i]]
        whole
      })
      gc()
      before <- used_bytes()
      expect_damaged(store, "the symbol file is cut short", i)
      expect_lte(used_bytes(), before)
    }
    # The length of the first text.
    change_file(path, function(x) {
      whole[13:16] <- as.raw(0xff)
      whole
    })
    expect_damaged(store, "the symbol file is damaged")
    change_file(path, function(x) c(charToRaw("NONE"), whole[-(1:4)]))
    expect_damaged(store, "the symbol file is damaged")
    change_file(path, function(x) whole)
    expect_identical(read_store(store$dir), stored_trades())
  }

  # A symbol file without a text is one too, for a table without symbols.
  dir <- local_store()
  df <- data.frame(x = 1:3)
  ray_write_splayed(ray_table(df), dir)
  empty <- c(charToRaw("STRL"), raw(8))
  writeBin(empty, file.path(dir, ".sym"))
  expect_identical(as.data.frame(ray_open(dir)), df)
  change_file(file.path(dir, ".sym"), function(x) empty[1:11])
  expect_damaged(list(dir = dir), "the symbol file is cut short")
})

test_that("each number of texts but the right one is an error", {
  dir <- local_store()
  df <- data.frame(k = c("a text of some length", "b", "another long text"))
  ray_write_splayed(ray_table(df), dir)
  path <- file.path(dir, ".sym")
  whole <- readBin(path, "raw", file.size(path))
  # The three and "", which is always the first.
  expect_identical(whole[5:12], as.raw(c(4, rep(0, 7))))
  for (n in setdiff(0:((length(whole) - 12) %/% 4 + 1), 4)) {
    change_file(path, function(x) {
      whole[5] <- as.raw(n)
      whole
    })
    expect_error(ray_open(dir), class = "zuray_store_error", info = n)
  }
  change_file(path, function(x) whole)
  expect_identical(as.data.frame(ray_open(dir)), df)
})

test_that("a list of columns cannot name a file elsewhere, or one twice", {
  dir <- file.path(local_store(), "store")
  dir.create(dirname(dir))
  bad <- list(
    c("a", "a"),
    c("a", "../a"),
    c("a", "sub/a"),
    c("a", ""),
    c("a", ".hidden"),
    c("a", "sub\\a"),
    # Longer than a file's name can be.
    c("a", strrep("a", 255)),
    c("a", strrep("a", 256)),
    c("a", strrep("a", 5000))
  )
  for (names in bad) {
    unlink(dir, recursive = TRUE)
    ray_write_splayed(ray_table(data.frame(a = 1:2, b = 3:4)), dir)
    ray_write_splayed(
      ray_table(data.frame(n = names), strings = "n", lossy = "null"),
      other <- local_store()
    )
    file.copy(file.path(other, "n"), file.path(dir, ".d"), overwrite = TRUE)
    # The files that they name are there, and good.
    dir.create(file.path(dir, "sub"))
    for (to in file.path(dir, c("../a", "sub/a", ".hidden"))) {
      file.copy(file.path(dir, "a"), to, overwrite = TRUE)
    }
    # Of two columns with one name the engine knows itself.
    words <- if (identical(names, bad[[1]])) {
      "duplicate column name"
    } else if (nchar(names[2]) < 255) {
      "the list of columns is damaged"
    } else if (nchar(names[2]) == 255) {
      "column `a+` (is missing|cannot be read)|the path is too long"
    } else {
      sprintf("a column has a name of %d bytes", nchar(names[2]))
    }
    expect_damaged(list(dir = dir), words, names)
  }
})

test_that("`.current` cannot name a directory elsewhere", {
  dir <- local_store()
  other <- file.path(dir, "other")
  write_trades(other)
  own <- file.path(dir, "own")
  write_trades(own)
  write_trades(own, overwrite = TRUE)
  path <- file.path(own, ".current")
  name <- readLines(path, warn = FALSE)
  for (bad in c("../other", other, "", "g-none", strrep("g", 5000), "a\nb")) {
    change_file(path, function(x) charToRaw(bad))
    e <- tryCatch(ray_open(own), error = identity)
    expect_s3_class(e, "zuray_store_error")
  }
  change_file(path, function(x) charToRaw(paste0(name, "\n")))
  expect_identical(read_store(own), stored_trades())
})

test_that("partitions with other columns are an error", {
  dir <- local_store()
  write_trades(dir, partition_by = "date")
  symbols <- file.path(dir, ".sym")
  day <- file.path(dir, "2024.01.02", "table")
  rows <- stored_trades()[11:20, c("sym", "price", "size", "buy", "note")]
  row.names(rows) <- NULL
  replace <- function(df) {
    unlink(day, recursive = TRUE)
    rayforce_write(df, day, symbols, strings = intersect("note", names(df)))
  }
  replace(rows)
  expect_identical(read_store(dir), stored_trades())
  is_not <- "2024.01.02: column %d is not that of the other partitions"
  replace(rows[c(1, 3, 2, 4:5)])
  expect_damaged(list(dir = dir), sprintf(is_not, 2))
  replace(transform(rows, buy = 1L))
  expect_damaged(list(dir = dir), sprintf(is_not, 4))
  replace(cbind(rows, date = 1))
  words <- "a column has the name of the partitions' key, `date`"
  expect_damaged(list(dir = dir), words)
  # Rayforce leaves the last columns out of old partitions, and they are null there.
  replace(rows[1:3])
  want <- stored_trades()
  want$buy[11:20] <- FALSE
  want$note[11:20] <- NA
  expect_identical(read_store(dir), want)
})

test_that("what Rayforce writes and zuray does not read is refused by its name", {
  dir <- local_store()
  refused <- function(words) {
    for (check in c(TRUE, FALSE)) {
      e <- expect_store_error(ray_open(dir, check = check), dir)
      expect_identical(e$code, "nyi")
      expect_match(conditionMessage(e), words, fixed = TRUE)
    }
  }
  # The engine follows a link from a column to another table.
  write_trades(dir)
  writeLines("other", file.path(dir, "size.link"))
  refused("column `size` links to another table")
  unlink(file.path(dir, "size.link"))
  expect_identical(read_store(dir), stored_trades())
  # A compressed symbol file has another mark.
  change_file(file.path(dir, ".sym"), function(x) {
    x[4] <- charToRaw("Z")
    x
  })
  refused("the symbol file is compressed")

  unlink(dir, recursive = TRUE)
  text <- "(.db.splayed.set \"%s/\" (table [x l] (list [1 2] (list [1] [2 3]))))"
  ray_eval(paste("(do", sprintf(text, dir), "1)"))
  refused("column `l` holds lists")
})

# ---- the version of the format -----------------------------------------------

test_that("this version of the record opens and the next is refused", {
  for (store in damage_stores(local_store())) {
    files <- list.files(
      store$root,
      "^[.]zuray",
      all.files = TRUE,
      full.names = TRUE
    )
    path <- files[basename(files) != ".zuray.lock"]
    whole <- readBin(path, "raw", file.size(path))
    text <- rawToChar(whole)
    expect_match(text, "^zuray-store 1 ")
    expect_match(text, "\nengine 3.6.0\n", fixed = TRUE)
    for (version in c(2, 10, 999999999)) {
      newer <- sub(" 1 ", sprintf(" %.0f ", version), text)
      change_file(path, function(x) charToRaw(newer))
      e <- expect_store_error(ray_open(store$dir), store$dir)
      expect_match(conditionMessage(e), "newer zuray", fixed = TRUE)
    }
    # It is refused for what follows it too, which may have changed in any way.
    change_file(path, function(x) charToRaw("zuray-store 2\nanything\n"))
    e <- expect_store_error(ray_open(store$dir), store$dir)
    expect_match(conditionMessage(e), "newer zuray", fixed = TRUE)
    # And nothing is added to it.
    more <- transform(stored_trades(3), date = date + 100)
    by <- if (basename(store$dir) == "parted") "date"
    write <- function() write_trades(store$dir, more, partition_by = by)
    expect_store_error(write(), store$dir)
    change_file(path, function(x) whole)
    expect_identical(read_store(store$dir), stored_trades())
  }
})

test_that("a column file of a newer format is refused", {
  for (store in damage_stores(local_store())) {
    path <- file.path(store$files, "price")
    whole <- readBin(path, "raw", file.size(path))
    for (order in c(1, 2, 3, 255)) {
      change_file(path, function(x) {
        whole[18] <- as.raw(order)
        whole
      })
      e <- expect_store_error(ray_open(store$dir), store$dir)
      expected <- if (order == 2) "nyi" else "version"
      expect_identical(e$code, expected)
      words <- if (order == 2) {
        "is compressed"
      } else {
        sprintf("has version %d", order)
      }
      expect_match(conditionMessage(e), words, fixed = TRUE)
    }
  }
})

# ---- the record --------------------------------------------------------------

test_that("a record is what it was after writing and reading it", {
  ray_eval("1")
  strange <- c("a b", "%", "%0A", "a\nb\r", "h\u00e9", "", NA)
  attributes <- list(
    levels = strange[1:6],
    class = "factor",
    text = strange,
    whole = c(1L, NA, -.Machine$integer.max),
    real = c(0.1, NA, NaN, Inf, -Inf, -0, .Machine$double.xmin, 5e-324),
    flag = c(TRUE, NA, FALSE),
    none = character()
  )
  attributes[["a name\nwith all"]] <- "x"
  columns <- list(
    list(
      name = strange[4],
      type = "SYM",
      template = list(attributes = attributes, storage = "integer")
    ),
    list(name = "plain", type = "GUID", template = NULL),
    list(
      name = " n ",
      type = "F64",
      template = list(attributes = NULL, storage = "double")
    )
  )
  record <- list(
    columns = columns,
    key = 2L,
    writes = 7L,
    pending = c("2024.01.02", "2024.01.03")
  )
  back <- read_record(record_bytes(record))
  back$columns[2] <- list(c(back$columns[[2]], list(template = NULL)))
  expect_identical(back[names(record)], record)
  real <- back$columns[[1]]$template$attributes$real
  bits <- function(x) {
    identical(x, attributes$real, num.eq = FALSE, single.NA = FALSE)
  }
  expect_true(bits(real))

  # The session's settings change nothing in it.
  bytes <- record_bytes(record)
  withr::local_options(OutDec = ",", scipen = -5, digits = 3)
  expect_identical(record_bytes(record), bytes)
})

test_that("a changed byte anywhere in a record is an error", {
  dir <- local_store()
  write_trades(dir)
  path <- file.path(dir, ".zuray")
  whole <- readBin(path, "raw", file.size(path))
  for (i in seq_along(whole)) {
    bytes <- whole
    bytes[i] <- xor(bytes[i], as.raw(1))
    expect_type(read_record(bytes), "character")
  }
  change_file(path, function(x) bytes)
  expect_damaged(list(dir = dir), paste(file_label(path), "is damaged"))
})

test_that("a record cannot make a column what it is not", {
  ok <- c("engine 3.6.0", "column I32 integer x")
  expect_type(read_record(record_with(ok)), "list")
  # A logical that can be NA (#43).
  expect_type(read_record(record_with("column I32 logical x")), "list")
  bad <- list(
    # Not of the form
    c(ok, "attribute"),
    c(ok, "attribute character 1 units"),
    c(ok, "attribute character 2 units", "=a"),
    c(ok, "attribute character -1 units"),
    c(ok, "attribute character 1.5 units", "=a"),
    c(ok, "attribute character 1e9 units", "=a"),
    c(ok, "attribute character 1 units", "a"),
    c(ok, "attribute integer 1 n", "=x"),
    c(ok, "attribute list 1 n", "=x"),
    c(ok, "attribute symbol 1 n", "=x"),
    c(ok, "attribute language 1 n", "=stop()"),
    c(ok, "=a"),
    c(ok, "column I32 integer x"),
    c("engine", ok),
    c("key 2", ok),
    c("key 0", ok),
    c("key -1", ok),
    c("key 1", "key 1", ok),
    c("writes x", ok),
    c("pending ../..", ok),
    # What would change the vector, or R
    c(ok, "attribute integer 1 dim", "=3"),
    c(ok, "attribute character 1 dimnames", "=3"),
    c(ok, "attribute integer 1 row.names", "=3"),
    c(ok, "attribute double 1 tsp", "=3ff0000000000000"),
    c(ok, "attribute character 1 names", "=a"),
    c(ok, "attribute double 1 n", "=1"),
    c(ok, "attribute double 1 n", "=3ff000000000000x"),
    c(ok, "attribute character 1 class", "=data.frame"),
    c(ok, "attribute character 1 class", "=environment"),
    c(ok, "attribute character 1 class", "=unknown"),
    c("column I32 environment x"),
    c("column I32 closure x"),
    c("column I32 character x"),
    c("column I64 logical x"),
    # A factor without levels, with one twice, or with numbers for them
    c("column SYM integer x", "attribute character 1 class", "=factor"),
    c(
      "column SYM integer x",
      "attribute character 2 levels",
      "=a",
      "=a",
      "attribute character 1 class",
      "=factor"
    ),
    c(
      "column SYM integer x",
      "attribute integer 1 levels",
      "=1",
      "attribute character 1 class",
      "=factor"
    ),
    # A class for another type of the engine's
    c("column F64 double x", "attribute character 1 class", "=Date"),
    c(
      "column DATE double x",
      "attribute character 2 class",
      "=POSIXct",
      "=POSIXt"
    ),
    # Units that are none
    c(
      "column TIMESPAN double x",
      "attribute character 1 units",
      "=years",
      "attribute character 1 class",
      "=difftime"
    )
  )
  for (lines in bad) {
    expect_identical(
      read_record(record_with(lines)),
      "the file of zuray's own beside the columns is damaged",
      info = paste(lines, collapse = " / ")
    )
  }
  for (bytes in list(raw(), as.raw(0), as.raw(10), charToRaw("x"), raw(200))) {
    expect_type(read_record(bytes), "character")
  }
})

test_that("a record that does not fit the files is not used for them", {
  dir <- local_store()
  df <- data.frame(a = as.Date("2024-01-01") + 0:1, b = c(1.5, NA))
  ray_write_splayed(ray_table(df), dir)
  # Right in itself, but `a` is a column of dates and `c` is not there.
  lines <- c(
    "column F64 double a",
    "column F64 double b",
    "column F64 double c"
  )
  change_file(file.path(dir, ".zuray"), function(x) record_with(lines))
  expect_identical(as.data.frame(ray_open(dir)), df)
})

# ---- a write that was cut off ------------------------------------------------

test_that("a store waits for a writer that lives, and not for one that is gone", {
  skip_if_not_installed("callr")
  dir <- local_store()
  write_trades(dir, partition_by = "date")
  path <- file.path(dir, ".zuray-table")
  whole <- readBin(path, "raw", file.size(path))
  # As the record is while partitions are moved in.
  record <- read_record(whole)
  record$pending <- "2024.01.02"
  pending <- record_bytes(record)
  change_file(path, function(x) pending)
  e <- expect_store_error(ray_open(dir), dir)
  expect_match(conditionMessage(e), "cut off")

  writer <- function(whole, seconds) {
    process <- in_process(
      function(path, whole, seconds) {
        lock <- zuray:::store_lock(dirname(path), NULL)
        cat("ready\n")
        flush(stdout())
        Sys.sleep(seconds)
        if (!is.null(whole)) {
          writeBin(whole, paste0(path, ".tmp"))
          file.rename(paste0(path, ".tmp"), path)
        }
      },
      list(path, whole, seconds),
      start = callr::r_bg
    )
    wait_ready(process)
    process
  }
  # One that ends well,
  process <- writer(whole, 1)
  expect_identical(read_store(dir), stored_trades())
  process$wait()
  # one that is stopped before,
  change_file(path, function(x) pending)
  process <- writer(NULL, 1)
  expect_match(
    conditionMessage(expect_store_error(ray_open(dir), dir)),
    "cut off"
  )
  process$wait()
  # and one that takes too long.
  local_mocked_bindings(writer_seconds = 0.2)
  process <- writer(NULL, 60)
  e <- expect_store_error(ray_open(dir), dir)
  expect_match(conditionMessage(e), "still being written")
  process$kill()
  process$wait()

  # Writing the date again mends it.
  day <- stored_trades()[11:20, ]
  row.names(day) <- NULL
  write_trades(dir, day, partition_by = "date", overwrite = TRUE)
  expect_identical(read_store(dir), stored_trades())
})

# ---- indexes -----------------------------------------------------------------

test_that("an index in a file is not used, whatever it says", {
  dir <- local_store()
  dir.create(dir)
  # Sorted by two columns, so that Rayforce puts an index of parts after `k`.
  write <- function(name, times) {
    df <- data.frame(k = rep(c("a", "b", "c"), times), x = 1:1200)
    text <- '(do (.db.splayed.set "%s/%s/" (xasc t [\'k \'x])) 1)'
    ray_eval(sprintf(text, dir, name), t = ray_table(df))
    df
  }
  df <- write("s", c(400, 400, 400))
  write("other", c(200, 700, 300))
  path <- file.path(dir, "s", "k")
  bytes <- function(path) readBin(path, "raw", file.size(path))
  whole <- bytes(path)
  # 32 bytes, a value each, and then the index.
  expect_identical(rawToChar(whole[1:4]), "XIDX")
  values <- seq_len(32 + 1200)
  expect_gt(length(whole), length(values))
  want <- ray_collect(ray_group(ray_table(df), "k", n = n(), s = sum(x)))
  look <- function(index) {
    change_file(path, function(x) c(whole[values], index))
    rt <- ray_open(file.path(dir, "s"))
    expect_identical(as.data.frame(rt), df)
    expect_identical(ray_collect(ray_group(rt, "k", n = n(), s = sum(x))), want)
    expect_identical(ray_collect(ray_filter(rt, k == "b"))$x, 401:800)
    joined <- ray_join(ray_table(data.frame(k = "c")), rt, "k")
    expect_identical(sort(ray_collect(joined)$x), 801:1200)
    last <- ray_table(data.frame(k = c("a", "b", "c"), x = 5000L))
    before <- ray_asof_join(last, ray_select(rt, k, x, at = x), "k", "x")
    expect_identical(ray_collect(before)$at, c(400L, 800L, 1200L))
    # The engine's own functions have more ways to use one.
    text <- '(at (select {n: (count x) from: t by: k}) \'n)'
    expect_identical(as.character(ray_eval(text, t = rt)), rep("400", 3))
  }
  # As it was written, one that fits other rows, none, and bytes that are none.
  look(whole[-values])
  look(bytes(file.path(dir, "other", "k"))[-values])
  look(raw())
  for (byte in c(0x00, 0xff, 0x41)) {
    look(as.raw(rep(byte, length(whole) - length(values))))
  }
  # Rayforce keeps an index of the symbols beside their file too.
  for (name in c(".sym.ix", ".sym.ixh")) {
    writeBin(as.raw(rep(0xff, 5000)), file.path(dir, "s", name))
  }
  look(raw())
})
