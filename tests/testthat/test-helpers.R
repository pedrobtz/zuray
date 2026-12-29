test_that("in_process() runs this build of the package in another process", {
  skip_if_not_installed("callr")
  seen <- in_process(
    function(x) {
      list(
        x,
        Sys.getpid(),
        getNamespaceInfo("zuray", "path"),
        Sys.getenv("ZURAY_PROBE"),
        ray_runtime_info()$running
      )
    },
    list("h\u00e9"),
    env = c(ZURAY_PROBE = "yes")
  )
  expect_identical(seen[[1]], "h\u00e9")
  expect_false(seen[[2]] == Sys.getpid())
  expect_identical(
    normalizePath(seen[[3]]),
    normalizePath(getNamespaceInfo("zuray", "path"))
  )
  expect_identical(seen[[4]], "yes")
  expect_false(seen[[5]])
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
