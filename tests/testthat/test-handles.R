test_that("a handle released twice gives its memory back once", {
  gc()
  h <- eval_handle("(til 1000000)")
  other <- eval_handle("(til 1000000)")
  before <- used_bytes()
  expect_true(handle_release(h))
  freed <- before - used_bytes()
  expect_gte(freed, 8e6)
  expect_false(handle_release(h))
  expect_identical(before - used_bytes(), freed)
  expect_error(format(h), class = "zuray_handle_error")
  expect_error(print(h), class = "zuray_handle_error")
  # The other one is untouched.
  expect_match(format(other), "^\\[0 1 2 3 ")
})

test_that("a handle R has collected is released", {
  gc()
  before <- used_bytes()
  h <- eval_handle("(til 1000000)")
  expect_gte(used_bytes() - before, 8e6)
  rm(h)
  gc()
  expect_lt(used_bytes() - before, 1e6)
})

test_that("a handle collected during a query is released after it", {
  gc()
  before <- used_bytes()
  held <- new.env()
  held$h <- eval_handle("(til 1000000)")
  seen <- numeric()
  collect <- function() {
    if (length(seen) == 0) {
      seen[1] <<- used_bytes()
      rm("h", envir = held)
      gc()
      seen[2] <<- used_bytes()
    }
  }
  answer <- eval_with(slow_query(), during = collect)
  expect_length(seen, 2)
  expect_lt(abs(seen[2] - seen[1]), 1e6)
  expect_identical(answer, int64(slow_answer))
  ray_eval("(set zt_slow null)")
  expect_lt(used_bytes() - before, 1e6)
})

test_that("no function enters the engine while it runs a query", {
  dir <- local_store()
  entries <- entry_points(dir)
  old <- ray_runtime_info()$threads
  withr::defer(ray_set_threads(old))
  # Without a query there is nothing wrong with any of them.
  now <- setdiff(names(entries), "release")
  expect_identical(
    unique(vapply(entries[now], function(f) raised(f()), "")),
    "none"
  )
  ray_set_threads(2)
  seen <- list()
  enter <- function() {
    seen[[length(seen) + 1]] <<- vapply(entries, function(f) raised(f()), "")
  }
  answer <- eval_with(slow_query(), during = enter, after = enter)
  expect_gte(length(seen), 2)
  busy <- vapply(entries, function(f) "zuray_busy_error", "")
  # Of the engine only its version, threads and sizes; and a handle is let go after.
  busy[c("info", "release")] <- "none"
  expect_identical(unique(seen), list(busy))
  expect_identical(answer, int64(slow_answer))
  # All is as it was, but for the handle.
  expect_identical(ray_runtime_info()$threads, 2L)
  after <- vapply(entries, function(f) raised(f()), "")
  expect_identical(names(which(after != "none")), c("format", "print"))
  expect_identical(
    as.data.frame(ray_open(dir)),
    data.frame(x = c("a", "b"), i = 1:2)
  )
})

test_that("a handle from a file is refused", {
  path <- withr::local_tempfile(tmpdir = tempdir())
  h <- eval_handle("(til 5)")
  saveRDS(h, path)
  stale <- readRDS(path)
  expect_error(format(stale), class = "zuray_handle_error")
  expect_false(handle_release(stale))
  expect_identical(format(h), "[0 1 2 3 4]")
})

test_that("a handle used after the package was unloaded is refused", {
  skip_if_not_installed("callr")
  seen <- in_process(function() {
    kind <- function(x) {
      tryCatch(
        {
          x
          "none"
        },
        error = function(e) class(e)[1]
      )
    }
    h <- zuray:::eval_handle("(til 10)")
    format_handle <- zuray:::format.zuray_handle
    release <- zuray:::handle_release
    query <- zuray:::eval_handle
    unloadNamespace("zuray")
    out <- c(stopped = kind(format_handle(h)), released = release(h))
    out["library_kept"] <- "zuray" %in% names(getLoadedDLLs())
    # A second engine does not take the first one's handle for its own.
    new <- query("(til 3)")
    out["stale"] <- kind(format_handle(h))
    # Nor does the finaliser, which runs in the library that was kept.
    rm(h)
    gc()
    out["new"] <- format_handle(new)
    out
  })
  expect_identical(
    seen,
    c(
      stopped = "zuray_handle_error",
      released = "FALSE",
      library_kept = "TRUE",
      stale = "zuray_handle_error",
      new = "[0 1 2]"
    )
  )
})
