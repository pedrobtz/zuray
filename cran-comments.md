## Submission

This is a first submission.

## R CMD check results

0 errors | 0 warnings | 1 note

* This is a new submission.
* zuint and zutempo, in Suggests, are not on CRAN. `Additional_repositories` names the
  repository that has them. The package works without them. Its examples and vignette
  run without them, and the tests that need them are skipped.

## Test environments

`R CMD check --as-cran` on GitHub Actions (pedrobtz/r-actions):

* macOS, Windows and Ubuntu, R release
* Windows, R-devel
* Ubuntu, R oldrel-1
* R-hub containers with R-devel: clang23, ubuntu-clang and ubuntu-gcc16
* R-hub container without suggested packages: nosuggests
* R-hub container without long double: nold

The compiled code also runs under AddressSanitizer, UndefinedBehaviorSanitizer,
valgrind, rchk, link-time optimisation, gcc's -fanalyzer and gctorture.

## Installed size

The compiled library is large: about 7 MB of code, for the engine is 122 C files. On
Linux it is 30 MB where R compiles with `-g`, and the rest is debug information.

## Bundled sources

`src/vendor/rayforce/` is Rayforce 3.6.0, MIT licence, without its server, network and
console code. Its copyright holder is in `Authors@R`, as is the author of
wyhash, on which one file is based. `inst/COPYRIGHTS` has the details. It is changed so that it does not end the R session, does not write to
standard output or error, and compiles on Windows.

## Method references

There are no published references for the methods in this package.
