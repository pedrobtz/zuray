test_that("native symbols are reached by registration only", {
  dll <- getLoadedDLLs()[["zuray"]]
  expect_false(dll[["dynamicLookup"]])
})
