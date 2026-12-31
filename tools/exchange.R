# Tables on disk between systems: exchange.yaml has each system and R version write
# them, and then every one read those of all.
#
#   Rscript tools/exchange.R write <dir>        write this one's stores to <dir>
#   Rscript tools/exchange.R check <dir> ...    read those in each <dir>
#
# The values are written out here, so that both sides are held to the same ones. The
# classes of hms, zuint and zutempo are made from how they are stored: zuray needs no
# more, and zuint is not there for the oldest R.
args <- commandArgs(trailingOnly = TRUE)
library(zuray)

# A double with these bits, which zuint's 64-bit integers are.
bits <- function(hex) {
  byte <- function(i) strtoi(substring(hex, 2 * i - 1, 2 * i), 16L)
  bytes <- unlist(lapply(1:8, byte))
  readBin(
    as.raw(t(matrix(bytes, ncol = 8))),
    "double",
    length(hex),
    endian = "big"
  )
}
span <- function(x, units, class = "difftime") {
  structure(x, units = units, class = class)
}
text <- c("b", "h\u00e9", NA, "longer than twelve bytes", "\u4e2d\u6587", "b")
# R reads text such as "1e300" to another last digit on arm64, where it has no long
# double. A quotient of two whole numbers and a power of two are the same everywhere.
at <- c(0, 1709210096123456 / 1e6, NA, -86400.5, 4102444800, 1)
fields <- c("years", "months", "weeks", "days", "hours", "minutes", "seconds")
fields <- c(fields, "milliseconds", "microseconds", "nanoseconds")
none <- c(0, 0, NA, 0, 0, 0)
duration <- setNames(rep(list(none), 10), fields)
duration$hours <- c(1, -26, NA, 0, 0, 100)
duration$nanoseconds <- c(0, -1, NA, 1, 0, 999)

columns <- list(
  day = as.Date("2024-02-28") + c(0, 0, 1, 1, 2, 2),
  logical = c(TRUE, FALSE, TRUE, TRUE, FALSE, FALSE),
  integer = c(1L, -5L, NA, .Machine$integer.max, 0L, -.Machine$integer.max),
  double = c(1.5, -1 / 10, NA, 2^996, 2^-1074, 1 / 3),
  symbol = text,
  string = text,
  factor = factor(text, c("unused", "b", "h\u00e9", text[4:5])),
  ordered = factor(
    c("lo", "hi", NA, "lo", "hi", "hi"),
    c("lo", "hi"),
    ordered = TRUE
  ),
  date = as.Date(c(
    "1582-10-15",
    "1970-01-01",
    NA,
    "1999-12-31",
    "2024-02-29",
    "9999-12-31"
  )),
  date_integer = structure(c(-1L, 0L, NA, 19782L, 1L, 2L), class = "Date"),
  datetime = .POSIXct(at, "Europe/Lisbon"),
  datetime_integer = .POSIXct(c(-1L, 1709210096L, NA, 0L, 1L, 2L), "UTC"),
  secs = span(c(-1.5, 0, NA, 1 / 1e9, 1e9, 1), "secs"),
  weeks = span(c(-1.5, 0.25, NA, 1, 2, 3), "weeks"),
  days_integer = span(c(-1L, 30L, NA, 0L, 1L, 2L), "days"),
  time = span(
    c(0, 1 / 1000, NA, 86399999 / 1000, 90000, -1.5),
    "secs",
    c("hms", "difftime")
  ),
  int64 = structure(
    bits(c(
      c("7fffffffffffffff", "8000000000000001", "8000000000000000"),
      c("0000000000000000", "0020000000000001", "ffffffffffffffff")
    )),
    class = c("zu_int64", "integer64")
  ),
  instant = structure(
    complex(
      real = c(0, 1709210096, NA, -86401, 4102444800, 1),
      imaginary = c(1, 123456789, NA, 999999999, 0, 0)
    ),
    class = "zutempo_instant"
  ),
  plain_date = structure(
    c(-1L, 0L, NA, 19782L, 1L, 2L),
    class = "zutempo_plain_date"
  ),
  plain_time = structure(
    c(0, 45296789000000, NA, 86399999000000, 1e6, 2e6),
    class = "zutempo_plain_time"
  ),
  duration = structure(duration, class = "zutempo_duration")
)
frame <- function(columns, n) {
  structure(columns, class = "data.frame", row.names = seq_len(n))
}
df <- frame(columns, 6)

# Some rows. The classes whose package is not there have no `[` of their own.
rows <- function(df, i, names = base::names(df)) {
  pick <- function(x) {
    values <- unclass(x)
    values <- if (is.list(x)) lapply(values, `[`, i) else values[i]
    attributes(values) <- attributes(x)
    values
  }
  frame(lapply(unclass(df)[names], pick), length(i))
}

write_store <- function(df, ...) {
  ray_write_splayed(
    ray_table(df, strings = intersect("string", names(df))),
    ...
  )
}

# With what is not equal, for the log.
expect_same <- function(got, want, what) {
  same <- function(x, y) {
    if (inherits(x, "integer64")) {
      # To identical() many of these are one NaN.
      x <- structure(writeBin(as.vector(unclass(x)), raw()), class = class(x))
      y <- structure(writeBin(as.vector(unclass(y)), raw()), class = class(y))
    }
    identical(x, y, num.eq = FALSE)
  }
  wrong <- names(want)[!mapply(same, unclass(got)[names(want)], unclass(want))]
  if (!identical(names(got), names(want)) || length(wrong)) {
    str(got[wrong])
    stop(
      what,
      ": not as written: ",
      paste(wrong, collapse = ", "),
      call. = FALSE
    )
  }
  cat("OK:", what, "\n")
}

collect <- function(rt) {
  got <- as.data.frame(rt, stringsAsFactors = TRUE)
  for (name in intersect(c("symbol", "string"), names(got))) {
    got[[name]] <- as.character(got[[name]])
  }
  got
}

if (args[[1]] == "write") {
  write_store(df, file.path(args[[2]], "splayed"))
  # One that has replaced another has its files in a directory below.
  again <- file.path(args[[2]], "again")
  write_store(rows(df, 1:2, c("symbol", "double")), again)
  write_store(df, again, overwrite = TRUE)
  # And one with a date that is added, and one that is replaced.
  parted <- file.path(args[[2]], "parted")
  write_store(rows(df, c(1, 2, 4)), parted, partition_by = "day")
  write_store(rows(df, 5:6), parted, partition_by = "day")
  write_store(rows(df, 3:4), parted, partition_by = "day", overwrite = TRUE)
} else {
  cat(R.version.string, "on", R.version$platform, "\n")
  for (dir in args[-1]) {
    for (name in c("splayed", "again", "parted")) {
      what <- file.path(basename(dir), name)
      store <- file.path(dir, name)
      rt <- ray_open(store, check = TRUE)
      expect_same(collect(rt), df, what)
      # Text and numbers from the files are found by what they are.
      found <- ray_filter(rt, symbol == "h\u00e9" | string == "\u4e2d\u6587")
      expect_same(
        collect(found)["integer"],
        rows(df, c(2, 5), "integer"),
        what
      )

      # This system writes to the store of the other one.
      copy <- file.path(tempfile(), name)
      dir.create(dirname(copy))
      stopifnot(file.copy(store, dirname(copy), recursive = TRUE))
      if (name == "parted") {
        # A date with new text, which goes in the symbol file that all dates share.
        more <- rows(df, 1:2)
        more$day <- more$day + 10
        more$symbol <- c("new here", "h\u00e9")
        write_store(more, copy, partition_by = "day")
        got <- collect(ray_open(copy))
        added <- collect(ray_filter(ray_open(copy), symbol == "new here"))
        expect_same(added, rows(more, 1), paste(what, "added to"))
        got <- rows(got, 1:6)
        want <- df
      } else {
        want <- rows(df, c(3, 1))
        write_store(want, copy, overwrite = TRUE)
        got <- collect(ray_open(copy))
      }
      expect_same(got, want, paste(what, "written to"))
    }
  }
}
