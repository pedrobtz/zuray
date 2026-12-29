# Rscript tests/c/rfl-compare.R <platform> <patched> [<unpatched>]
#
# Compare results of tests/c/rfl-suite.sh with tests/c/rfl-known.txt.
#
# With results of the unpatched build: every file that passes only there must
# be listed. Without (Windows, where upstream does not build): every file that
# does not pass must be listed. Either way a listed file that passes, or stops
# at another line, is an error too, so the list stays true.
args <- commandArgs(trailingOnly = TRUE)
platform <- args[[1]]

read_results <- function(path) {
  x <- readLines(path, encoding = "UTF-8", warn = FALSE)
  at <- sub("^[A-Z]+ ([^ ]+).*$", "\\1", x)
  file <- sub(":[0-9]+$", "", at)
  if (anyDuplicated(file)) {
    stop("a file is listed twice in ", path)
  }
  data.frame(file = file, at = at, status = sub(" .*$", "", x), line = x)
}

known <- readLines("tests/c/rfl-known.txt")
known <- strsplit(known[!grepl("^#|^$", known)], " +")
known <- data.frame(
  platform = vapply(known, `[[`, "", 1),
  at = vapply(known, `[[`, "", 2),
  reason = vapply(known, function(x) paste(x[-(1:2)], collapse = " "), "")
)
if (any(known$reason == "")) {
  stop("no reason given for ", known$at[known$reason == ""][[1]])
}
known <- known$at[known$platform %in% c("all", platform)]
known_file <- sub(":[0-9]+$", "", known)

patched <- read_results(args[[2]])
cat("patched:\n")
print(table(patched$status))

ok <- c("PASS", "SKIP")
bad <- patched[!patched$status %in% ok, ]
if (length(args) > 2) {
  base <- read_results(args[[3]])
  cat("\nunpatched:\n")
  print(table(base$status))
  if (!setequal(base$file, patched$file)) {
    stop("the two builds did not run the same files")
  }
  both <- bad$file %in% base$file[!base$status %in% ok]
  cat("\nnot passing in either build:\n")
  writeLines(base$line[base$file %in% bad$file[both]])
  bad <- bad[!both, ]
}

cat("\nto be explained by rfl-known.txt:\n")
writeLines(bad$line)
new <- setdiff(bad$at, known)
stale <- intersect(known_file, patched$file[patched$status == "PASS"])
gone <- setdiff(known_file, patched$file)
if (length(new)) {
  cat("\nNOT LISTED:", new, sep = "\n  ")
}
if (length(stale)) {
  cat("\nLISTED BUT PASSING:", stale, sep = "\n  ")
}
if (length(gone)) {
  cat("\nLISTED BUT ABSENT:", gone, sep = "\n  ")
}
if (length(c(new, stale, gone))) {
  quit(status = 1)
}
# A run that did not run is not a pass. v3.6.0 has 1,417 files.
if (nrow(patched) < 1400 || sum(patched$status == "PASS") < 1000) {
  stop("too few files ran")
}
cat("\nOK: every exception is listed\n")
