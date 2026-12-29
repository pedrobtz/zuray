test_that("scalars equal base R's answer to the same arithmetic", {
  # Rayfall's `/` divides in doubles, and its integers have 64 bits.
  expect_identical(ray_eval("(+ 1.5 2)"), 1.5 + 2)
  expect_identical(ray_eval("(/ 1.0 3.0)"), 1 / 3)
  expect_identical(ray_eval("(* 1e300 1e-300)"), 1e300 * 1e-300)
  expect_identical(ray_eval("(- 0.1 0.3)"), 0.1 - 0.3)
  expect_identical(ray_eval("(* 6 7)"), int64(6L * 7L))
  expect_identical(ray_eval("(sum (til 1000))"), int64(sum(0:999)))
  expect_identical(ray_eval("(as 'I32 -7)"), -7L)
  expect_identical(ray_eval("(< 1 2)"), 1 < 2)
  expect_identical(ray_eval("(< 2 1)"), 2 < 1)
  expect_identical(ray_eval("(concat \"as\" \"of\")"), paste0("as", "of"))
  expect_identical(ray_eval("'trade"), "trade")
})

test_that("the ends of each number type come back whole", {
  expect_identical(
    ray_eval("(as 'I32 2147483647)"),
    .Machine$integer.max
  )
  expect_identical(
    ray_eval("(as 'I32 -2147483647)"),
    -.Machine$integer.max
  )
  # Above 2^53 a double would lose the last digit.
  expect_identical(
    as.character(ray_eval("9223372036854775807")),
    "9223372036854775807"
  )
  expect_identical(
    as.character(ray_eval("-9223372036854775807")),
    "-9223372036854775807"
  )
  expect_identical(ray_eval("1.7976931348623157e308"), .Machine$double.xmax)
  expect_identical(1 / ray_eval("-0.0"), -Inf)
})

test_that("a null is NA of the type, and the null object is NULL", {
  expect_identical(ray_eval("0Nl"), bit64::NA_integer64_)
  expect_identical(ray_eval("0Ni"), NA_integer_)
  expect_identical(ray_eval("0Nf"), NA_real_)
  expect_identical(ray_eval("(as 'SYM \"\")"), NA_character_)
  expect_identical(ray_eval("\"\""), NA_character_)
  expect_null(ray_eval("null"))
})

test_that("a 64-bit integer prints as one although nothing loaded bit64", {
  skip_if_not_installed("bit64")
  skip_if_not_installed("callr")
  seen <- in_process(function() {
    before <- isNamespaceLoaded("bit64")
    c(before, format(ray_eval("(* 6 7)")))
  })
  expect_identical(seen, c("FALSE", "42"))
})

test_that("a 64-bit integer comes with a warning where bit64 is missing", {
  local_mocked_bindings(has_bit64 = function() FALSE)
  expect_warning(ray_eval("(* 6 7)"), class = "zuray_bit64_warning")
  expect_no_warning(ray_eval("(* 1.5 2)"))
})

test_that("text arrives in the engine and comes back as UTF-8", {
  word <- "Z\u00fcrich \u20ac \U0001F40E"
  back <- ray_eval(sprintf("\"%s\"", word))
  expect_identical(back, word)
  expect_identical(Encoding(back), "UTF-8")
  # The engine counts characters or bytes, but not those of latin1.
  latin1 <- iconv("\"caf\u00e9\"", "UTF-8", "latin1")
  expect_identical(Encoding(latin1), "latin1")
  expect_identical(ray_eval(latin1), "caf\u00e9")
})

test_that("anything but a scalar R can hold is a handle that shows it", {
  h <- ray_eval("(* 2 (til 4))")
  expect_s3_class(h, "zuray_handle", exact = TRUE)
  expect_identical(format(h), "[0 2 4 6]")
  expect_identical(capture.output(print(h)), c("<zuray handle>", "[0 2 4 6]"))
  # A date waits for Stage 3's conversions, and R's strings hold no NUL.
  expect_identical(format(ray_eval("2024.02.29")), "2024.02.29")
  expect_identical(format(ray_eval("\"a\\0b\"")), "\"a b\"")
  expect_identical(format(ray_eval("{a: 1}")), "{a:1}")
})

test_that("several expressions run in order, and variables stay", {
  withr::defer(ray_eval("(set zt_x null)"))
  expect_identical(ray_eval("(set zt_x 5)\n(* zt_x 2) ; twice"), int64(10))
  expect_identical(ray_eval("zt_x"), int64(5))
})

test_that("what a query prints goes through R's output, once", {
  out <- capture.output(res <- ray_eval("(do (println \"h\u00e9 %\" 1) 7)"))
  expect_identical(enc2utf8(out), "h\u00e9 1")
  expect_identical(res, int64(7))
  # Nothing is left over for the next call.
  expect_identical(capture.output(x <- ray_eval("1")), character())
})

test_that("a jump out of the printing loses neither the engine nor memory", {
  skip_if_not_installed("callr")
  seen <- in_process(function() {
    ray_eval("1")
    gc()
    before <- ray_runtime_info()$used_bytes
    broken <- file(tempfile(), "w")
    sink(broken)
    close(broken)
    # R's output now goes to a connection that is not there, so printing fails.
    kind <- tryCatch(
      ray_eval("(do (println \"lost\") (til 1000000))"),
      error = function(e) class(e)[1]
    )
    try(sink(), silent = TRUE)
    gc()
    list(
      kind = kind,
      kept = ray_runtime_info()$used_bytes - before,
      answer = ray_eval("(+ 1 2)")
    )
  })
  expect_identical(seen$kind, "simpleError")
  expect_lt(seen$kept, 1e6)
  expect_identical(seen$answer, int64(3))
})

test_that("an engine error is classed, and the next query is right", {
  e <- expect_error(ray_eval("(+ 1 'a)"), class = "zuray_engine_error")
  expect_s3_class(e, c("zuray_engine_error", "zuray_error", "error"))
  expect_identical(e$code, "type")
  expect_identical(conditionCall(e), quote(ray_eval("(+ 1 'a)")))
  expect_identical(ray_eval("(+ 1 2)"), int64(3))

  code <- function(src) {
    expect_error(ray_eval(src), class = "zuray_engine_error")$code
  }
  expect_identical(code("zt_no_such_name"), "name")
  expect_identical(code("(+ 1"), "parse")
  expect_identical(code(""), "parse")
  expect_identical(code(strrep("(", 1e5)), "parse")
  expect_identical(code("(set zt_f (fn [x] (zt_f x))) (zt_f 1)"), "limit")
  expect_identical(ray_eval("(+ 1 2)"), int64(3))
})

test_that("an error carries the engine's message", {
  # Upstream's words; the package adds the code in brackets.
  expect_snapshot(error = TRUE, {
    ray_eval("(+ 1 'a)")
    ray_eval("zt_no_such_name")
    ray_eval("(raise 'zt)")
  })
})

test_that("a message the engine cut inside a character is still text", {
  cut <- structure(
    list(kind = "engine", code = "io", message = "no file caf\xc3"),
    class = "zuray_failure"
  )
  e <- expect_error(engine_value(cut), class = "zuray_engine_error")
  expect_identical(conditionMessage(e), "no file caf [io]")
})

test_that("no shell command runs, and R does not exit", {
  path <- withr::local_tempfile(tmpdir = tempdir())
  command <- sprintf("echo x > %s", basename(path))
  withr::local_dir(tempdir())
  # The command works, so what follows shows that it did not run.
  shell <- if (.Platform$OS.type == "windows") base::shell else system
  shell(command)
  expect_true(file.exists(path))
  unlink(path)

  for (call in c(
    "(.sys.exec \"%s\")",
    "(.sys.exec \"%s\" 'out)",
    "(.sys.cmd \"%s\")"
  )) {
    e <- expect_error(
      ray_eval(sprintf(call, command)),
      class = "zuray_engine_error"
    )
    expect_identical(e$code, "restric")
    expect_false(file.exists(path))
  }
  for (call in c("(exit 3)", "(.sys.cmd \"q\")")) {
    expect_error(ray_eval(call), class = "zuray_engine_error")
  }
})

test_that("anything but one string is refused", {
  bad <- list(
    1,
    NULL,
    NA,
    TRUE,
    quote(x),
    list("1"),
    character(),
    c("1", "2"),
    NA_character_,
    "\xff",
    `Encoding<-`("caf\u00e9", "bytes")
  )
  for (x in bad) {
    expect_error(ray_eval(x), class = "zuray_argument_error")
  }
  expect_error(ray_eval(), "src")
})

test_that("a fatal error refuses every later call, in one process", {
  skip_if_not_installed("callr")
  seen <- in_process(function() {
    class_of <- function(x) tryCatch(x, error = function(e) class(e)[1])
    h <- ray_eval("(til 10)")
    fatal <- function() .Call(zuray:::zuray_test_fatal)
    list(
      during = class_of(
        zuray:::engine_value(zuray:::eval_text("(+ 1 2)", after = fatal))
      ),
      after = c(
        class_of(ray_eval("1")),
        class_of(ray_runtime_info()),
        class_of(ray_set_threads(1)),
        class_of(format(h)),
        class_of(zuray:::handle_release(h))
      ),
      # The engine is left alone from here on.
      gc = {
        rm(h)
        gc()
        "alive"
      },
      unload = {
        unloadNamespace("zuray")
        "alive"
      }
    )
  })
  expect_identical(seen$during, "zuray_fatal_error")
  expect_identical(seen$after, rep("zuray_fatal_error", 5))
  expect_identical(seen$gc, "alive")
  expect_identical(seen$unload, "alive")
})
