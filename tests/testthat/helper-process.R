# Fresh R processes with this build of zuray attached.
#
# `fun` runs in the global environment of the new process, so it reaches
# internal functions as zuray:::name.
in_process <- function(
  fun,
  args = list(),
  env = character(),
  start = callr::r
) {
  wrapper <- function(fun, args) {
    library("zuray", character.only = TRUE)
    environment(fun) <- globalenv()
    do.call(fun, args)
  }
  # `fun` can come with zuray's namespace, and then zuray is loaded before `wrapper`
  # runs. So the process has the library from its start.
  start(
    wrapper,
    list(fun, args),
    libpath = c(this_library(), .libPaths()),
    env = c(callr::rcmd_safe_env(), env)
  )
}

# The library that has this build. Tests that run from the source package
# (devtools, and the CI jobs that call testthat::test_local()) have none, so it is
# installed, once. That compiles nothing, for the shared library is in src/, and a
# process starts in a third of the time that pkgload::load_all() takes in each.
this_library <- function() {
  path <- getNamespaceInfo(asNamespace("zuray"), "path")
  if (file.exists(file.path(path, "Meta"))) {
    return(dirname(path))
  }
  if (is.null(installed$library)) {
    library <- file.path(tempdir(), "zt_library")
    dir.create(library, showWarnings = FALSE)
    how <- c("--no-docs", "--no-test-load", "--no-byte-compile")
    how <- c(how, paste0("--library=", library), path)
    callr::rcmd("INSTALL", how, fail_on_status = TRUE)
    installed$library <- library
  }
  installed$library
}
installed <- new.env()

# Send Ctrl-C to a fresh R process while it runs `query`. Returns what became
# of the query there, the seconds until R had control again, and the answer to
# the same query run once afterwards.
#
# `tables` is Rayfall that may use `n`, the number of rows, and `zt_i`, a
# permutation of 0 to n - 1. There are five million rows, or fewer where one
# query would take over half a second: a build for coverage is that slow, and
# the engine does not look for an interrupt all the time. It starts with few, for
# there a query with five million takes a minute.
#
# The query is repeated until it takes three seconds on this machine. So an
# interrupt that the engine did not hear shows as a delay, even though the
# result is discarded in the end. But the engine hears one between two queries.
# For a step that it once did not listen in, give as `rows` so many that one
# query takes well over a second.
interrupt_query <- function(tables, query, rows = NULL) {
  environment(repeats) <- globalenv()
  process <- in_process(
    function(tables, query, given, repeats) {
      .Call(zuray:::zuray_test_hear_ctrl_c, TRUE)
      rows <- if (is.null(given)) 5e6 / 32 else given
      repeat {
        i <- sprintf("(set n %.0f) (set zt_i (%% (* (til n) 7919) n))", rows)
        ray_eval(paste(i, tables))
        if (!is.null(given)) {
          took <- 1
          break
        }
        ray_eval(query)
        took <- system.time(ray_eval(query))[["elapsed"]]
        if (took > 0.25 || rows >= 5e6) {
          break
        }
        rows <- rows * 2
      }
      text <- strrep(paste0(query, "\n"), repeats(3, took))
      cat("ready\n")
      flush(stdout())
      value <- "none"
      how <- tryCatch(
        {
          value <- ray_eval(text)
          "returned"
        },
        interrupt = class
      )
      stopped <- as.numeric(Sys.time())
      list(
        rows = rows,
        how = how,
        value = value,
        stopped = stopped,
        answer = ray_eval(query)
      )
    },
    list(tables, query, rows, repeats),
    start = callr::r_bg
  )
  send_ctrl_c(process)
}

# Wait for `done()`, for as long as `process` runs, but not for ever.
wait_until <- function(process, done, seconds = 60) {
  until <- Sys.time() + seconds
  while (!done()) {
    if (!process$is_alive() || Sys.time() > until) {
      stop("the other process did not come so far")
    }
    Sys.sleep(0.02)
  }
}

wait_ready <- function(process) {
  wait_until(process, function() {
    process$poll_io(100)
    "ready" %in% process$read_output_lines()
  })
}

# Send Ctrl-C to a process from in_process() soon after it has printed "ready".
# Its function returns a list with `stopped`, the time it had control again.
send_ctrl_c <- function(process) {
  on.exit(process$kill())
  while (process$is_alive() && !"ready" %in% process$read_output_lines()) {
    process$poll_io(1000)
  }
  Sys.sleep(0.3)
  sent <- as.numeric(Sys.time())
  process$interrupt()
  process$wait(60000)
  result <- process$get_result()
  result$seconds <- result$stopped - sent
  result
}

# Send Ctrl-C to a fresh R process while it copies a table again and again,
# "in" to the engine or "out" of it. With `exact`, the table has zutempo's times
# alone, for which the process needs no zutempo. Returns what became of the copy,
# and what the process still held and answered afterwards.
interrupt_copy <- function(direction, exact = FALSE) {
  process <- in_process(
    function(direction, exact) {
      .Call(zuray:::zuray_test_hear_ctrl_c, TRUE)
      n <- 2e6
      df <- data.frame(
        time = .POSIXct(1.7e9 + seq_len(n) / 1000, tz = "UTC"),
        sym = rep_len(sprintf("s%d", 1:5000), n),
        price = seq_len(n) / 4
      )
      if (exact) {
        at <- complex(real = seq_len(n), imaginary = seq_len(n))
        span <- rep(list(numeric(n)), 10)
        names(span) <- c(
          c("years", "months", "weeks", "days", "hours", "minutes", "seconds"),
          c("milliseconds", "microseconds", "nanoseconds")
        )
        span$hours <- as.numeric(seq_len(n))
        df <- structure(
          list(
            at = structure(at, class = "zutempo_instant"),
            span = structure(span, class = "zutempo_duration")
          ),
          class = "data.frame",
          row.names = .set_row_names(n)
        )
      }
      as_frame <- function(x) suppressWarnings(as.data.frame(x))
      rt <- ray_table(df)
      copy <- list(
        "in" = function() ray_table(df),
        out = function() as_frame(rt)
      )[[direction]]
      # Twice, for what the engine keeps after its first.
      copy()
      copy()
      gc()
      before <- ray_runtime_info()
      # On its own a copy is over too soon to be hit.
      until <- Sys.time() + 10
      cat("ready\n")
      flush(stdout())
      value <- "none"
      how <- tryCatch(
        {
          while (Sys.time() < until) {
            value <- NULL
            value <- copy()
          }
          "returned"
        },
        interrupt = function(e) class(e)
      )
      stopped <- as.numeric(Sys.time())
      whole <- is.null(value) || identical(as_frame(value), df)
      value <- NULL
      gc()
      after <- ray_runtime_info()
      list(
        how = how,
        stopped = stopped,
        whole = whole,
        bytes = after$used_bytes - before$used_bytes,
        next_copy = identical(as_frame(ray_table(df)), df),
        table = identical(as_frame(rt), df)
      )
    },
    list(direction, exact),
    start = callr::r_bg
  )
  send_ctrl_c(process)
}

# `answer` gives the query's answer for a number of rows.
expect_interrupted <- function(result, answer) {
  cat(
    sprintf(
      "\n[Ctrl-C to R's control: %.2f s, %.1f million rows]\n",
      result$seconds,
      result$rows / 1e6
    ),
    file = stderr()
  )
  expect_identical(result$how, c("zuray_interrupt", "interrupt", "condition"))
  expect_identical(result$value, "none")
  expect_lt(result$seconds, 1)
  expect_identical(result$answer, int64(answer(result$rows)))
}

# Run `fun` in a process that may map only `spare` bytes more than it has when
# `ready` has run. There, more_memory() lifts the limit.
with_little_memory <- function(ready, fun, spare) {
  in_process(
    function(ready, fun, spare, address_space) {
      environment(ready) <- environment(fun) <- globalenv()
      ready()
      # Without memory R cannot start a process, so one that lifts the limit
      # waits from now on. It ends with this process.
      asked <- tempfile()
      pid <- Sys.getpid()
      # In parentheses, for system() puts a `&` after it.
      lift <- paste(
        "(while kill -0 %d 2>/dev/null && [ ! -e '%s' ]; do sleep 0.05; done;",
        "prlimit --pid %d --as=unlimited: 2>/dev/null)"
      )
      system(sprintf(lift, pid, asked, pid), wait = FALSE)
      limited <- function() {
        limits <- readLines("/proc/self/limits")
        !grepl("space +unlimited", grep("^Max address", limits, value = TRUE))
      }
      more_memory <- function() {
        file.create(asked)
        while (limited()) {
          Sys.sleep(0.01)
        }
      }
      assign("more_memory", more_memory, globalenv())

      limit <- sprintf("--as=%.0f:", address_space() + spare)
      stopifnot(system2("prlimit", c("--pid", pid, limit)) == 0, limited())
      fun()
    },
    list(ready, fun, spare, address_space)
  )
}

# Bytes of address space this process has mapped (Linux).
address_space <- function() {
  size <- grep("^VmSize", readLines("/proc/self/status"), value = TRUE)
  as.numeric(gsub("[^0-9]", "", size)) * 1024
}

skip_unless_limits_work <- function() {
  skip_on_os(c("windows", "mac", "solaris")) # no limit on the address space
  skip_if_not_installed("callr")
  skip_if_not(nzchar(Sys.which("prlimit")), "util-linux's prlimit")
  # ASan ends a process that is refused memory. It also maps terabytes. Its
  # full name here would look like a report of its own in CI's log.
  skip_if(address_space() > 2^40, "a build with ASan")
}
