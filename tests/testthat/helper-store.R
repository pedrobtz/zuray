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
some_trades <- function(n = 30) {
  data.frame(
    sym = factor(rep_len(c("b", "a", NA), n), levels = c("b", "a", "unused")),
    date = as.Date("2024-01-01") + sort(rep_len(c(0, 1, 3), n)),
    price = rep_len(c(1.5, NA, 3), n),
    size = seq_len(n),
    buy = rep_len(c(TRUE, FALSE), n),
    note = rep_len(c("x", "longer than twelve bytes", NA, "y"), n)
  )
}

write_trades <- function(dir, df = some_trades(), ...) {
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
  before <- tools::md5sum(list.files(
    dir,
    all.files = TRUE,
    recursive = TRUE,
    full.names = TRUE
  ))
  e <- expect_error(expr, class = "zuray_store_error")
  after <- tools::md5sum(list.files(
    dir,
    all.files = TRUE,
    recursive = TRUE,
    full.names = TRUE
  ))
  expect_identical(after, before)
  invisible(e)
}
