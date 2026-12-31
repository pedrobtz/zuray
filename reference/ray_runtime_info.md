# The engine: its version, threads and memory

`ray_runtime_info()` describes the engine. It does not start it.
`ray_set_threads()` sets how many threads a query may use.

## Usage

``` r
ray_runtime_info()

ray_set_threads(n)
```

## Arguments

- n:

  The number of threads, the one R runs on included: a whole number from
  1 to 256.

## Value

`ray_runtime_info()` returns a list:

- `rayforce`, `commit`: the engine's version and the commit it was built
  from.

- `running`: whether the engine has started. Until then the sizes are 0.

- `threads`: the number of threads, the one R runs on included.

- `heap_bytes`: the memory the engine holds.

- `used_bytes`: the part of it that values take, rather than memory kept
  for later ones.

- `symbols`, `symbol_bytes`: the number of symbols, and the size of
  their text.

`ray_set_threads()` returns the previous number of threads, invisibly.

## Details

The engine takes its memory from the system itself, so R's
[`gc()`](https://rdrr.io/r/base/gc.html) neither counts nor frees it.
Its table of symbols, the distinct strings it has met, only grows. A
long session with many distinct strings keeps their memory.

By default the engine uses as many threads as the process has CPUs, but
no more than 256, and two under `R CMD check`.

## Examples

``` r
ray_runtime_info()$rayforce
#> [1] "3.6.0"
old <- ray_set_threads(1)
ray_runtime_info()$threads
#> [1] 1
ray_set_threads(old)
```
