test_that("in_process() runs this build of the package in another process", {
  skip_if_not_installed("callr")
  # From a source package it is an installed copy, with the same compiled code.
  compiled <- function() {
    unname(tools::md5sum(getLoadedDLLs()[["zuray"]][["path"]]))
  }
  seen <- in_process(
    function(x, compiled) {
      environment(compiled) <- globalenv()
      list(
        x,
        Sys.getpid(),
        compiled(),
        Sys.getenv("ZURAY_PROBE"),
        ray_runtime_info()$running
      )
    },
    list("h\u00e9", compiled),
    env = c(ZURAY_PROBE = "yes")
  )
  expect_identical(seen[[1]], "h\u00e9")
  expect_false(seen[[2]] == Sys.getpid())
  expect_identical(seen[[3]], compiled())
  expect_identical(seen[[4]], "yes")
  expect_false(seen[[5]])
})

test_that("a missing package is an error where all tests should run (#67)", {
  withr::local_envvar(NOT_CRAN = "true")
  expect_true(has_package("stats"))
  expect_error(has_package("zuray.none"), "zuray.none")
  withr::local_envvar(NOT_CRAN = NA)
  expect_false(has_package("zuray.none"))
})

test_that("with_little_memory() leaves no more than it says", {
  skip_unless_limits_work()
  seen <- with_little_memory(
    function() NULL,
    function() {
      # In bytes: well over the room there is, and well under it.
      fits <- function(n) is.raw(tryCatch(raw(n), error = function(e) NULL))
      before <- c(fits(200e6), fits(10e6))
      more_memory()
      c(before, fits(200e6))
    },
    spare = 100 * 1024^2
  )
  expect_identical(seen, c(FALSE, TRUE, TRUE))
})

test_that("a query is repeated as often as it has to be, and no more than the engine takes", {
  expect_identical(repeats(1, 0.02), 50)
  expect_identical(repeats(1, 10), 2)
  # What a clock says that has not moved. slow_query() has an expression of its own.
  text <- paste("(set zt_one 1)", strrep("zt_one\n", repeats(1, 0)))
  expect_identical(ray_eval(text), int64(1))
})
