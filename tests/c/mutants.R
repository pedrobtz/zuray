# The R tests whose files match a pattern, for tests/c/mutants.sh: they end at the first
# failure.
library(testthat)
test_dir(
  Sys.getenv("ZT_TESTS", "tests/testthat"),
  filter = commandArgs(TRUE)[1],
  package = "zuray",
  load_package = "installed",
  reporter = StopReporter$new()
)
