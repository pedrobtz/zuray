test_that("a query without memory is a classed error, and the next is right", {
  skip_unless_limits_work()
  seen <- with_little_memory(
    function() {
      ray_set_threads(2)
      ray_eval("(sum (til 1000))")
    },
    function() {
      code <- function(src) {
        tryCatch(
          {
            ray_eval(src)
            "none"
          },
          zuray_engine_error = function(e) e$code
        )
      }
      list(
        vector = code("(til 200000000)"),
        group = code(
          "(select {s: (sum v) from: (table [k v]
             (list (til 200000000) (til 200000000))) by: k})"
        ),
        threads = tryCatch(
          ray_set_threads(256),
          zuray_engine_error = function(e) e$code
        ),
        left = ray_runtime_info()$threads,
        answer = ray_eval("(sum (til 1000))"),
        r = sum(1:10)
      )
    },
    spare = 200 * 1024^2
  )
  expect_identical(seen$vector, "oom")
  expect_identical(seen$group, "oom")
  expect_identical(seen$threads, "oom")
  expect_identical(seen$left, 1L)
  expect_identical(seen$answer, int64(sum(0:999)))
  expect_identical(seen$r, 55L)
})

test_that("an engine that cannot start is a classed error, and starts later", {
  skip_unless_limits_work()
  # Room for the engine, but not for the stacks of 256 threads.
  seen <- with_little_memory(
    function() ray_set_threads(256),
    function() {
      code <- function() {
        tryCatch(ray_eval("(+ 1 2)"), zuray_engine_error = function(e) e$code)
      }
      out <- list(first = code(), second = code())
      out$running <- ray_runtime_info()$running
      ray_set_threads(1)
      out$answer <- code()
      out
    },
    spare = 400 * 1024^2
  )
  expect_identical(seen$first, "oom")
  expect_identical(seen$second, "oom")
  expect_false(seen$running)
  expect_identical(seen$answer, int64(3))
})

test_that("a start that runs out of memory part of the way ends well too", {
  skip_unless_limits_work()
  # Where the memory runs out differs from run to run. The engine calls it
  # fatal when it cannot finish its table of functions, and then nothing works.
  # Otherwise it starts once there is memory.
  for (spare in c(4, 8, 20, 40, 80, 120, 160)) {
    seen <- with_little_memory(
      function() stopifnot(!ray_runtime_info()$running),
      function() {
        outcome <- function() {
          tryCatch(
            format(ray_eval("(til 3)")),
            zuray_engine_error = function(e) e$code,
            zuray_fatal_error = function(e) "fatal"
          )
        }
        utils::capture.output(short <- c(outcome(), outcome()))
        stopifnot(
          system2("prlimit", c("--pid", Sys.getpid(), "--as=unlimited:")) == 0
        )
        c(short, outcome())
      },
      spare = spare * 1024^2
    )
    expect_in(seen[1:2], c("[0 1 2]", "oom", "fatal"))
    broken <- "fatal" %in% seen[1:2]
    expect_identical(seen[3], if (broken) "fatal" else "[0 1 2]")
  }
})
