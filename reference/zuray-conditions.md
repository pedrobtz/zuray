# Conditions zuray signals

Every error zuray raises has the class `zuray_error` and one of the
classes below. The classes are safe to test for; the message text is
not.

## Details

- `zuray_engine_error`: the engine refused the query or could not finish
  it. The condition's `code` is the engine's name for the kind of error,
  such as `"type"`, `"name"` or `"oom"` (out of memory). The engine
  shortens codes to seven characters. The next query is not affected.

- `zuray_fatal_error`: the engine cannot go on, and refuses every later
  call. Restart R.

- `zuray_fork_error`: the engine was called in a forked process, such as
  a worker of
  [`parallel::mclapply()`](https://rdrr.io/r/parallel/mclapply.html).
  Its threads do not exist there. Use a separate R process instead, such
  as one from
  [`parallel::makePSOCKcluster()`](https://rdrr.io/r/parallel/makeCluster.html).

- `zuray_busy_error`: the engine was called while it runs a query. This
  happens only to code that R runs meanwhile, such as an event handler.

- `zuray_handle_error`: an engine handle that can no longer be used. It
  is from another session, for example read from a file, or its engine
  has stopped.

- `zuray_argument_error`: an argument that is not what the function
  takes.

- `zuray_value_error`: a value that the engine cannot hold, on the way
  in, or that R or zutempo's type cannot hold, on the way out. The
  condition's `column` names the column and its `row` the first row with
  such a value; `row` is `NULL` when the whole column is refused.

- `zuray_store_error`: files on disk that hold no table, or a damaged
  one, or that cannot be written. See
  [`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
  and
  [`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md).

A query stopped with Ctrl-C is not an error. It raises an R interrupt, a
condition of the classes `zuray_interrupt` and `interrupt`, which goes
to the top level unless something catches it.

`zuray_zuint_warning` says that a result holds 64-bit integers and the
zuint package, which R needs to show them, is not installed.
`zuray_zutempo_warning` says the same of zutempo's times and the zutempo
package. Neither package is on CRAN. This installs both:

    install.packages(
      c("zuint", "zutempo"),
      repos = c("https://pedrobtz.r-universe.dev", "https://cloud.r-project.org")
    )

## Examples

``` r
tryCatch(ray_eval("(+ 1 'a)"), zuray_engine_error = function(e) e$code)
#> [1] "type"
```
