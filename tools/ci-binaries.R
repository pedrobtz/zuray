# Run by the R-CMD-check and native-checks workflows (`pre-install`) before
# they install the dependencies. R-devel on Linux builds those from source,
# and `sass`, which the vignette's rmarkdown needs, takes one to two minutes
# alone. callr brings processx and ps, bit64 brings bit, and tibble and hms
# bring vctrs, which are C too. zuint and zutempo are not on CRAN: pak builds them
# from source, from the repository that .Rprofile adds, in a few seconds.
# cran.r-universe.dev publishes binaries of CRAN's releases for R-devel;
# install those first and the dependency step keeps them. Anywhere else this
# does nothing.
if (
  R.version$status != "Under development (unstable)" ||
    Sys.info()[["sysname"]] != "Linux"
) {
  quit(save = "no")
}
os <- readLines("/etc/os-release")
codename <- grep("^VERSION_CODENAME=[a-z]+$", os, value = TRUE)
if (length(codename) != 1) {
  quit(save = "no") # Fedora, which R-hub's GCC images use, has none
}
codename <- sub(".*=", "", codename)
rv <- paste(R.version$major, sub("[.].*", "", R.version$minor), sep = ".")
repo <- sprintf(
  "https://cran.r-universe.dev/bin/linux/%s-%s/%s/",
  codename,
  R.version$arch,
  rv
)
packages <- c("testthat", "knitr", "rmarkdown", "callr", "bit64", "withr")
packages <- c(packages, "data.table", "hms", "tibble")
install.packages(packages, repos = repo)
