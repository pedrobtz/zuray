#' The engine: its version, threads and memory
#'
#' `ray_runtime_info()` describes the engine. It does not start it.
#' `ray_set_threads()` sets how many threads a query may use.
#'
#' The engine takes its memory from the system itself, so R's [gc()] neither
#' counts nor frees it. Its table of symbols, the distinct strings it has met,
#' only grows. A long session with many distinct strings keeps their memory.
#'
#' By default the engine uses as many threads as the process has CPUs, but no more
#' than 256, and two under `R CMD check`.
#'
#' @param n The number of threads, the one R runs on included: a whole number
#'   from 1 to 256.
#' @return `ray_runtime_info()` returns a list:
#'
#'   * `rayforce`, `commit`: the engine's version and the commit it was built
#'     from.
#'   * `running`: whether the engine has started. Until then the sizes are 0.
#'   * `threads`: the number of threads, the one R runs on included.
#'   * `heap_bytes`: the memory the engine holds.
#'   * `used_bytes`: the part of it that values take, rather than memory kept
#'     for later ones.
#'   * `symbols`, `symbol_bytes`: the number of symbols, and the size of their
#'     text.
#'
#'   `ray_set_threads()` returns the previous number of threads, invisibly.
#' @examples
#' ray_runtime_info()$rayforce
#' old <- ray_set_threads(1)
#' ray_runtime_info()$threads
#' ray_set_threads(old)
#' @export
ray_runtime_info <- function() {
  engine_value(.Call(zuray_info), sys.call())
}

# The engine keeps counters for this many threads.
max_threads <- 256L

#' @rdname ray_runtime_info
#' @export
ray_set_threads <- function(n) {
  call <- sys.call()
  n <- check_count(n, max_threads, "n", call)
  invisible(engine_value(.Call(zuray_set_threads, n), call))
}

# CRAN allows a package two cores while it is checked.
under_check <- function() {
  limit <- tolower(Sys.getenv("_R_CHECK_LIMIT_CORES_"))
  nzchar(Sys.getenv("_R_CHECK_PACKAGE_NAME_")) || !limit %in% c("", "false")
}

.onLoad <- function(libname, pkgname) {
  if (under_check()) {
    .Call(zuray_set_threads, 2L)
  }
}

# The library stays loaded while there are handles, whose finalisers are in it.
# gc() leaves only those that something still holds.
.onUnload <- function(libpath) {
  gc()
  if (.Call(zuray_stop)) {
    library.dynam.unload("zuray", libpath)
  }
}
