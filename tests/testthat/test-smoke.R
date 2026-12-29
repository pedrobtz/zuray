test_that("a grouped sum equals base R's", {
  g <- rep(c("a", "b", "c"), 40)
  v <- seq_along(g)
  sums <- tapply(v, g, sum)
  src <- sprintf(
    "(select {from: (table [g v] (list [%s] [%s])) by: g s: (sum v)})",
    paste(g, collapse = " "),
    paste(v, collapse = " ")
  )
  expect_identical(
    smoke(src),
    sprintf(
      "(table [g s] (list [%s] [%s]))",
      paste(names(sums), collapse = " "),
      paste(sums, collapse = " ")
    )
  )
})

test_that("the engine starts again after it was stopped", {
  expect_identical(smoke("(sum (til 1000))"), format(sum(0:999)))
  expect_identical(smoke("(set x 5)"), "5")
  # A new engine: the variable is gone.
  expect_identical(smoke_error("x"), "error: name")
})

test_that("what a query prints goes through R's output, once", {
  out <- capture.output(res <- smoke("(do (println \"h\u00e9 %\" 1) 7)"))
  expect_identical(enc2utf8(out), "h\u00e9 1")
  expect_identical(res, "7")
  # Nothing is left over for the next call.
  expect_identical(capture.output(smoke("1")), "[1] \"1\"")
})

test_that("an engine error is an R error, and `exit` is one", {
  expect_identical(smoke_error("(+ 1 'a)"), "error: type")
  expect_identical(smoke_error("(exit 3)"), "error: restric")
  expect_identical(smoke("(+ 1 2)"), "3")
})

test_that("anything but one string is refused", {
  for (x in list(1, NULL, character(), c("1", "2"), NA_character_)) {
    expect_identical(smoke_error(x), "`src` must be one string")
  }
})
