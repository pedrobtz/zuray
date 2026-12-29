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

test_that("a copy without memory, on either side, is an error and no more", {
  skip_unless_limits_work()
  seen <- with_little_memory(
    function() {
      ray_set_threads(2)
      # A copy takes 270 MB in the engine and 360 in R, most of it for `big`.
      zt_df <<- data.frame(small = c(TRUE, FALSE), big = numeric(3e7))
      zt_df$big[3e7] <<- 1.5
      zt_rt <<- ray_table(zt_df)
      ray_eval("(sum (at d 'big))", d = zt_rt)
    },
    function() {
      # Copy and keep the copies, until one fails. The first may find memory
      # that was used before.
      until_full <- function(copy) {
        kept <- list()
        for (i in 1:5) {
          gc()
          before <- ray_runtime_info()$used_bytes
          copied <- "none"
          error <- tryCatch(
            {
              copied <- copy()
              NULL
            },
            error = function(e) e
          )
          if (!is.null(error)) {
            break
          }
          kept[[i]] <- copied
        }
        gc()
        left <- ray_runtime_info()$used_bytes - before
        list(error = error, copied = copied, left = left)
      }
      list(
        into = until_full(function() ray_table(zt_df)),
        out = until_full(function() as.data.frame(zt_rt)),
        sum = ray_eval("(sum (at d 'big))", d = zt_rt),
        small = ray_eval("(take (at d 'small) 3)", d = zt_rt)
      )
    },
    spare = 200 * 1024^2
  )
  expect_s3_class(seen$into$error, "zuray_engine_error")
  expect_identical(seen$into$error$code, "oom")
  expect_match(conditionMessage(seen$into$error), "column `", fixed = TRUE)
  # R has no class for its own.
  expect_s3_class(seen$out$error, "error")
  expect_false(inherits(seen$out$error, "zuray_error"))
  for (side in seen[c("into", "out")]) {
    expect_identical(side$copied, "none")
    expect_lt(side$left, 1e5)
  }
  expect_identical(seen$sum, 1.5)
  expect_identical(seen$small, c(TRUE, FALSE, TRUE))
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
            format(zuray:::eval_handle("(til 3)")),
            zuray_engine_error = function(e) e$code,
            zuray_fatal_error = function(e) "fatal"
          )
        }
        utils::capture.output(short <- c(outcome(), outcome()))
        more_memory()
        c(short, outcome())
      },
      spare = spare * 1024^2
    )
    expect_in(seen[1:2], c("[0 1 2]", "oom", "fatal"))
    broken <- "fatal" %in% seen[1:2]
    expect_identical(seen[3], if (broken) "fatal" else "[0 1 2]")
  }
})
