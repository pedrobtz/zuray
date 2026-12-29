# Fresh R processes with this build of zuray attached: the installed package,
# or the source package when the tests run from one (devtools, and the CI jobs
# that call testthat::test_local()).
#
# `fun` runs in the global environment of the new process, so it reaches
# internal functions as zuray:::name.
in_process <- function(
  fun,
  args = list(),
  env = character(),
  start = callr::r
) {
  ns <- asNamespace("zuray")
  path <- getNamespaceInfo(ns, "path")
  source <- !file.exists(file.path(path, "Meta"))
  wrapper <- function(fun, args, path, source) {
    if (source) {
      # Not pkgload::load_all(): the package does not suggest pkgload, which is
      # there whenever this branch is taken.
      load_all <- getExportedValue("pkgload", "load_all")
      load_all(path, compile = FALSE, quiet = TRUE, helpers = FALSE)
    } else {
      library("zuray", lib.loc = dirname(path), character.only = TRUE)
    }
    environment(fun) <- globalenv()
    do.call(fun, args)
  }
  start(
    wrapper,
    list(fun, args, path, source),
    env = c(callr::rcmd_safe_env(), env)
  )
}

# Send Ctrl-C to a fresh R process while it runs `query`. Returns what became
# of the query there, the seconds until R had control again, and the answer to
# the same query run once afterwards.
#
# The query is repeated until it takes three seconds on this machine. So an
# interrupt that the engine did not hear shows as a delay, even though the
# result is discarded in the end.
interrupt_query <- function(setup, query) {
  process <- in_process(
    function(setup, query) {
      .Call(zuray:::zuray_test_hear_ctrl_c, TRUE)
      ray_eval(setup)
      ray_eval(query)
      took <- system.time(ray_eval(query))[["elapsed"]]
      text <- strrep(paste0(query, "\n"), ceiling(3 / max(took, 1e-3)))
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
        how = how,
        value = value,
        stopped = stopped,
        answer = ray_eval(query)
      )
    },
    list(setup, query),
    start = callr::r_bg
  )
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

# Rayfall that defines `n`, five million, and `zt_i`, a permutation of the row
# numbers 0 to n - 1, and then what `tables` says.
interrupt_tables <- function(tables) {
  sprintf("(set n 5000000) (set zt_i (%% (* (til n) 7919) n)) %s", tables)
}

expect_interrupted <- function(result, answer) {
  cat(
    sprintf("\n[Ctrl-C to R's control: %.2f s]\n", result$seconds),
    file = stderr()
  )
  expect_identical(result$how, c("zuray_interrupt", "interrupt", "condition"))
  expect_identical(result$value, "none")
  expect_lt(result$seconds, 1)
  expect_identical(result$answer, int64(answer))
}

# Run `fun` in a process that may map only `spare` bytes more than it has when
# `ready` has run.
with_little_memory <- function(ready, fun, spare) {
  in_process(
    function(ready, fun, spare) {
      environment(ready) <- environment(fun) <- globalenv()
      ready()
      status <- readLines("/proc/self/status")
      size <- as.numeric(gsub(
        "[^0-9]",
        "",
        grep("^VmSize", status, value = TRUE)
      ))
      limit <- sprintf("--as=%.0f:", size * 1024 + spare)
      stopifnot(system2("prlimit", c("--pid", Sys.getpid(), limit)) == 0)
      fun()
    },
    list(ready, fun, spare)
  )
}
skip_unless_limits_work <- function() {
  skip_on_os(c("windows", "mac", "solaris")) # no limit on the address space
  skip_if_not_installed("callr")
  skip_if_not(nzchar(Sys.which("prlimit")), "util-linux's prlimit")
}
