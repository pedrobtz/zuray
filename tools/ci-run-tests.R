# The R suite as CI runs it, shuffled, against the installed package: run from
# the package root after `R CMD INSTALL .`, as `Rscript tools/ci-run-tests.R`.
# A file, not `Rscript -e`, because a multi-line `-e` dies on Windows before
# it runs anything. Needs testthat 3.3.0 or later for `shuffle`.
#
# Coverage: the `native` job of coverage.yaml installs the package with gcov
# instrumentation and runs this file, so what it reports is what this suite
# reaches.
#
# The tests run in the package's namespace, as under R CMD check, so internal
# functions are visible to them. The tests in each file run in a random order,
# so one that leans on another's leftovers fails here. The seed is printed;
# set ZURAY_TEST_SEED to replay an order.
#
# All tests run, also those that skip_on_cran() is for.
if (!nzchar(Sys.getenv("NOT_CRAN"))) {
  Sys.setenv(NOT_CRAN = "true")
}
library(testthat)
library(zuray)
seed <- suppressWarnings(as.integer(Sys.getenv("ZURAY_TEST_SEED")))
if (is.na(seed)) {
  seed <- as.integer(Sys.time()) %% 100000L
}
cat("test order seed:", seed, "(ZURAY_TEST_SEED to replay)\n")
set.seed(seed)
test_dir(
  "tests/testthat",
  package = "zuray",
  load_package = "installed",
  reporter = "summary",
  stop_on_failure = TRUE,
  shuffle = TRUE
)
