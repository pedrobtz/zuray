test_that("a forked child is refused, and the parent goes on", {
  skip_on_os("windows") # it has no fork()
  h <- eval_handle("(til 5)")
  rt <- ray_table(data.frame(x = c("a", "b"), i = 1:2))
  q <- ray_filter(rt, x == "b")
  dir <- local_store()
  ray_write_splayed(rt, dir)
  entries <- list(
    eval = function() ray_eval("(+ 1 2)"),
    table = function() ray_table(data.frame(x = 1)),
    as.data.frame = function() as.data.frame(rt),
    info = function() ray_runtime_info(),
    threads = function() ray_set_threads(1),
    filter = function() ray_filter(rt, x == "b"),
    select = function() ray_select(rt, x),
    arrange = function() ray_arrange(rt, x),
    group = function() ray_group(rt, "x"),
    join = function() ray_join(rt, rt, "x"),
    asof_join = function() ray_asof_join(rt, rt, NULL, "i"),
    window_join = function() {
      ray_window_join(rt, rt, NULL, "i", c(0, 0), n = n())
    },
    pivot = function() ray_pivot(rt, "x", "x", "x", "n"),
    explain = function() ray_explain(rt),
    collect = function() ray_collect(q),
    open = function() ray_open(dir),
    write_splayed = function() ray_write_splayed(rt, dir, overwrite = TRUE),
    format = function() format(h),
    print = function() print(h),
    release = function() handle_release(h)
  )
  # Every function that reaches the engine is above.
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
