# install-packages.R <package> ...: install R packages that a job of ours needs, from
# the family's r-universe and Posit's mirror, as binaries where it has them for this
# R. cloud.r-project.org is only for what a failed download left out. A package that
# is still missing then is an error: install.packages() only warns.
packages <- commandArgs(trailingOnly = TRUE)
r <- paste(getRversion(), R.version$platform, R.version$arch, R.version$os)
os <- readLines("/etc/os-release")
codename <- sub(".*=", "", grep("^VERSION_CODENAME=", os, value = TRUE))
posit <- "https://packagemanager.posit.co/cran/__linux__/%s/latest"
family <- "https://pedrobtz.r-universe.dev"
options(
  # The mirror chooses a binary by the version of R in this.
  HTTPUserAgent = sprintf("R/%s R (%s)", getRversion(), r),
  Ncpus = 4L
)
wanted <- function() {
  packages[!vapply(packages, requireNamespace, NA, quietly = TRUE)]
}
for (cran in c(sprintf(posit, codename), "https://cloud.r-project.org")) {
  if (length(wanted()) > 0) {
    install.packages(wanted(), repos = c(family, cran))
  }
}
if (length(wanted()) > 0) {
  stop("not installed: ", toString(wanted()))
}
