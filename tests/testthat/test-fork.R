test_that("a forked child is refused, and the parent goes on", {
  skip_on_os("windows") # it has no fork()
  h <- eval_handle("(til 5)")
  rt <- ray_table(data.frame(x = c("a", "b"), i = 1:2))
  q <- ray_filter(rt, x == "b")
  entries <- entry_points(local_store())
  # Every function that reaches the engine is one of them.
  expect_setequal(
    setdiff(names(entries), c("print", "release")),
    c(
      sub(
        "^ray_(runtime_|set_)?",
        "",
        grep("^ray_", getNamespaceExports("zuray"), value = TRUE)
      ),
      "format",
      "as.data.frame"
    )
  )
  classes <- parallel::mclapply(
    1:2,
    function(i) {
      out <- vapply(
        entries,
        function(f) raised(f()),
        ""
      )
      # Its finalisers and the unloading leave the parent's engine alone.
      rm(h, rt, q, entries, inherits = TRUE)
      gc()
      unloadNamespace("zuray")
      out
    },
    mc.cores = 2
  )
  refused <- vapply(entries, function(f) "zuray_fork_error", "")
  expect_identical(classes, list(refused, refused))

  # The parent's engine, threads and values are as they were.
  expect_identical(format(h), "[0 1 2 3 4]")
  expect_identical(as.data.frame(rt), data.frame(x = c("a", "b"), i = 1:2))
  expect_identical(ray_collect(q), data.frame(x = "b", i = 2L))
  expect_identical(ray_eval(slow_query(1)), int64(slow_answer))
})

test_that("a handle that a child collects gives no memory back there", {
  skip_on_os("windows") # it has no fork()
  skip_if_not_installed("callr")
  # In a process of its own, as the fork that lets go of a store in test-store.R.
  seen <- in_process(function() {
    used <- function() .Call(zuray:::zuray_test_used)
    held <- new.env()
    held$h <- zuray:::eval_handle("(til 1000000)")
    collected <- function(i) {
      before <- used()
      rm("h", envir = held)
      gc()
      used() - before
    }
    children <- parallel::mclapply(1:2, collected, mc.cores = 2)
    c(unlist(children), collected())
  })
  expect_identical(seen[1:2], c(0, 0))
  expect_lt(seen[3], -8e6)
})

test_that("a child is refused although its parent never used the engine", {
  skip_on_os("windows") # it has no fork()
  skip_if_not_installed("callr")
  seen <- in_process(function() {
    child <- function(i) {
      tryCatch(ray_eval("1"), error = function(e) class(e)[1])
    }
    list(
      children = unlist(parallel::mclapply(1:2, child, mc.cores = 2)),
      running = ray_runtime_info()$running,
      answer = ray_eval("(+ 1 2)")
    )
  })
  expect_identical(seen$children, rep("zuray_fork_error", 2))
  expect_false(seen$running)
  expect_identical(seen$answer, int64(3))
})
