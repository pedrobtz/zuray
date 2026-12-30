test_that("any number of threads gives R's grouped sums", {
  rows <- 200000L
  k <- (seq_len(rows) * 7919L) %% 1009L
  v <- seq_len(rows) - 100000L
  sums <- vapply(split(v, k), sum, 0L)
  # How many of the engine's sums, in the order of the groups, are R's.
  agree <- function() {
    ray_eval(sprintf(
      "(set zt_i (+ 1 (til 200000)))
       (set zt_t (table [k v] (list (%% (* zt_i 7919) 1009) (- zt_i 100000))))
       (sum (== [%s] (at (xasc (select {s: (sum v) from: zt_t by: k}) ['k]) 's)))",
      paste(sums, collapse = " ")
    ))
  }
  old <- ray_set_threads(1)
  withr::defer(ray_set_threads(old))
  expect_length(sums, 1009)
  expect_identical(agree(), int64(1009))
  ray_set_threads(2)
  expect_identical(ray_runtime_info()$threads, 2L)
  expect_identical(agree(), int64(1009))
  skip_on_cran() # it allows two cores
  most <- parallel::detectCores()
  ray_set_threads(most)
  expect_identical(ray_runtime_info()$threads, most)
  expect_identical(agree(), int64(1009))
})

test_that("the thread count is held to its limits", {
  old <- ray_runtime_info()$threads
  bad <- list(
    0,
    -1,
    NA,
    NA_integer_,
    NaN,
    257,
    .Machine$integer.max + 1,
    Inf,
    -Inf,
    1.5,
    integer(),
    NULL,
    c(1, 2),
    "2",
    TRUE,
    list(2),
    factor(2)
  )
  for (n in bad) {
    expect_error(ray_set_threads(n), class = "zuray_argument_error")
  }
  expect_identical(ray_runtime_info()$threads, old)
  expect_error(ray_set_threads(), "n")

  withr::defer(ray_set_threads(old))
  expect_identical(ray_set_threads(1), old)
  expect_identical(ray_set_threads(2L), 1L)
  skip_on_cran() # it allows two cores
  for (n in c(255, 256)) {
    ray_set_threads(n)
    expect_identical(ray_runtime_info()$threads, as.integer(n))
    expect_identical(ray_eval("(sum (til 1000000))"), int64(sum(0:999999)))
  }
})

test_that("the runtime reports its version and its memory", {
  gc() # or what another test left is freed while this one counts
  ray_eval("1")
  info <- ray_runtime_info()
  expect_named(
    info,
    c(
      "rayforce",
      "commit",
      "running",
      "threads",
      "heap_bytes",
      "used_bytes",
      "symbols",
      "symbol_bytes"
    )
  )
  expect_identical(info$rayforce, ray_eval("(at (.sys.build) 'version)"))
  expect_true(info$running)

  # A 64-bit integer takes 8 bytes, until it is released. The engine maps a
  # value of 32 MB or more on its own, and counts it apart.
  for (n in c(1e6, 5e6)) {
    h <- eval_handle(sprintf("(til %.0f)", n))
    more <- ray_runtime_info()
    expect_gte(more$used_bytes - info$used_bytes, 8 * n)
    expect_gte(more$heap_bytes, more$used_bytes)
    handle_release(h)
    expect_lt(used_bytes() - info$used_bytes, 1e6)
  }

  # New symbols, and not the same ones again. They are never freed.
  words <- paste0("zt_", basename(tempfile("")), "_", 1:100)
  src <- sprintf("(count [%s])", paste0("'", words, collapse = " "))
  expect_identical(ray_eval(src), int64(100))
  after <- ray_runtime_info()
  expect_gte(after$symbols - more$symbols, 100)
  expect_gte(after$symbol_bytes - more$symbol_bytes, sum(nchar(words)))
  ray_eval(src)
  expect_identical(ray_runtime_info()$symbols, after$symbols)
})

test_that("the engine starts on first use, with the threads asked for", {
  skip_if_not_installed("callr")
  start <- function() {
    before <- ray_runtime_info()
    old <- ray_set_threads(3)
    ray_eval("1")
    list(before, old, after = ray_runtime_info())
  }
  limits <- c("_R_CHECK_LIMIT_CORES_" = "", "_R_CHECK_PACKAGE_NAME_" = "")
  free <- in_process(start, env = limits)
  expect_false(free[[1]]$running)
  expect_identical(free[[1]]$heap_bytes, 0)
  expect_identical(free[[2]], free[[1]]$threads)
  expect_true(free$after$running)
  expect_identical(free$after$threads, 3L)

  # R CMD check says so in one of two ways, and gets two threads.
  threads <- function() {
    ray_eval("1")
    ray_runtime_info()$threads
  }
  limits[["_R_CHECK_LIMIT_CORES_"]] <- "TRUE"
  expect_identical(in_process(threads, env = limits), 2L)
  limits[] <- c("false", "zuray")
  expect_identical(in_process(threads, env = limits), 2L)
  limits[] <- c("false", "")
  expect_identical(in_process(threads, env = limits), free[[1]]$threads)
})

test_that("R's signal handlers do not run on the engine's threads", {
  skip_if_not(dir.exists("/proc/self/task"), "Linux's /proc")
  old <- ray_set_threads(4)
  withr::defer(ray_set_threads(old))
  ray_eval("1")
  tasks <- list.files("/proc/self/task", full.names = TRUE)
  blocks_sigint <- vapply(
    tasks,
    function(task) {
      status <- readLines(file.path(task, "status"))
      mask <- sub("SigBlk:\\s*", "", grep("^SigBlk", status, value = TRUE))
      # SIGINT is 2 and SIGUSR1 is 10: bits 1 and 9.
      last <- strtoi(substring(mask, nchar(mask) - 2), 16L)
      bitwAnd(last, 0x202L) == 0x202L
    },
    NA
  )
  main <- basename(tasks) == Sys.getpid()
  expect_false(blocks_sigint[main])
  expect_gte(sum(blocks_sigint[!main]), 3)
})

test_that("the package stops the engine when it is unloaded, and starts again", {
  skip_if_not_installed("callr")
  seen <- in_process(
    function() {
      loaded <- function() "zuray" %in% names(getLoadedDLLs())
      path <- dirname(getNamespaceInfo("zuray", "path"))
      again <- function() {
        library("zuray", lib.loc = path, character.only = TRUE)
      }
      if (!file.exists(file.path(path, "zuray", "Meta"))) {
        return("source")
      }
      out <- list()
      ray_eval("(set x 5)")
      unloadNamespace("zuray")
      out$library_unloaded <- !loaded()
      for (i in 1:3) {
        again()
        out$new_engine[i] <- tryCatch(ray_eval("x"), error = function(e) e$code)
        out$threads[i] <- ray_runtime_info()$threads
        out$sum[[i]] <- ray_eval("(sum (til 1000000))")
        unloadNamespace("zuray")
      }
      out
    },
    env = c("_R_CHECK_LIMIT_CORES_" = "TRUE")
  )
  if (identical(seen, "source")) {
    skip("the installed package only")
  }
  expect_true(seen$library_unloaded)
  expect_identical(seen$new_engine, rep("name", 3))
  expect_identical(seen$threads, rep(2L, 3))
  expect_identical(seen$sum, rep(list(int64(sum(0:999999))), 3))
})
