# zuint and zutempo, which the tests use, are not on CRAN. install.packages() and
# remotes find them through `Additional_repositories` in DESCRIPTION; pak, which CI
# uses, does not read that field. So an R session that starts in this directory gets
# their repository too, after those it has. R reads one profile only, so the user's own
# comes first.
if (file.exists("~/.Rprofile") && getwd() != path.expand("~")) {
  source("~/.Rprofile")
}
local({
  loadNamespace("utils") # sets the option, but not once it is set
  if (!"pedrobtz" %in% names(getOption("repos"))) {
    options(
      repos = c(
        getOption("repos"),
        pedrobtz = "https://pedrobtz.r-universe.dev"
      )
    )
  }
})
