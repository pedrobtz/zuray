test_that("scalars equal base R's answer to the same arithmetic", {
  # Rayfall's `/` divides in doubles, and its integers have 64 bits.
  expect_identical(ray_eval("(+ 1.5 2)"), 1.5 + 2)
  expect_identical(ray_eval("(/ 1.0 3.0)"), 1 / 3)
  expect_identical(ray_eval("(* 1e300 1e-300)"), 1e300 * 1e-300)
  expect_identical(ray_eval("(- 0.1 0.3)"), 0.1 - 0.3)
  expect_identical(ray_eval("(as 'I32 -7)"), -7L)
  expect_identical(ray_eval("(< 1 2)"), 1 < 2)
  expect_identical(ray_eval("(< 2 1)"), 2 < 1)
  expect_identical(ray_eval("(concat \"as\" \"of\")"), paste0("as", "of"))
  expect_identical(ray_eval("'trade"), "trade")
  expect_identical(ray_eval("(* 6 7)"), int64(6L * 7L))
  expect_identical(ray_eval("(sum (til 1000))"), int64(sum(0:999)))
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
  expect_identical(ray_eval("1.7976931348623157e308"), .Machine$double.xmax)
  expect_identical(1 / ray_eval("-0.0"), -Inf)
  # Above 2^53 a double would lose the last digit.
  skip_if_not_installed("zuint")
  for (text in c("9223372036854775807", "-9223372036854775807")) {
    expect_identical(as.character(ray_eval(text)), text)
  }
})

test_that("a null is NA of the type, and the null object is NULL", {
  expect_identical(ray_eval("0Ni"), NA_integer_)
  expect_identical(ray_eval("0Nf"), NA_real_)
  expect_identical(ray_eval("(as 'SYM \"\")"), NA_character_)
  expect_identical(ray_eval("\"\""), NA_character_)
  expect_null(ray_eval("null"))
  expect_identical(ray_eval("0Nl"), int64(NA))
})

test_that("a 64-bit integer prints as one although nothing loaded zuint", {
  skip_if_not_installed("zuint")
  skip_if_not_installed("callr")
  seen <- in_process(function() {
    before <- isNamespaceLoaded("zuint")
    x <- ray_eval("[9007199254740993 0Nl -9223372036854775807]")
    list(before, format(x), capture.output(print(x)))
  })
  expect_false(seen[[1]])
  # The first is 2^53 + 1, which no double holds.
  text <- c("9007199254740993", "NA", "-9223372036854775807")
  expect_identical(trimws(seen[[2]]), text)
  printed <- strsplit(paste(seen[[3]], collapse = " "), " +")[[1]]
  expect_identical(tail(printed, 3), text)
})

test_that("without zuint a 64-bit integer warns, and is the same", {
  skip_if_not_installed("callr")
  # A broken zuint, found before any that works.
  library <- withr::local_tempdir()
  dir.create(file.path(library, "zuint"))
  writeLines(
    c("Package: zuint", "Version: 0.0"),
    file.path(library, "zuint", "DESCRIPTION")
  )
  seen <- in_process(
    function(library) {
      .libPaths(c(library, .libPaths()))
      stopifnot(!requireNamespace("zuint", quietly = TRUE))
      warned <- list()
      value <- withCallingHandlers(
        ray_eval("[42 0Nl]"),
        warning = function(w) {
          warned[[length(warned) + 1]] <<- w
          invokeRestart("muffleWarning")
        }
      )
      list(
        value = value,
        warned = lapply(warned, class),
        message = conditionMessage(warned[[1]]),
        double = tryCatch(ray_eval("(* 1.5 2)"), warning = class)
      )
    },
    list(library)
  )
  expect_length(seen$warned, 1)
  expect_identical(seen$warned[[1]][1], "zuray_zuint_warning")
  expect_match(seen$message, "zuint")
  expect_identical(seen$double, 3)
  # zuint need not be here either to say what it should be.
  expect_identical(
    attributes(seen$value),
    list(class = c("zu_int64", "integer64"))
  )
  expect_identical(unclass(seen$value)[1], 42 * 2^-1074)
  expect_true(identical(seen$value, ray_eval("[42 0Nl]") |> suppressWarnings()))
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

test_that("text in the encoding of the session arrives as UTF-8", {
  languages <- c("fr_FR", "de_DE", "en_US")
  locales <- c(outer(languages, c(".ISO8859-1", ".iso88591"), paste0))
  withr::local_locale(LC_CTYPE = Sys.getlocale("LC_CTYPE")) # to come back to
  found <- Find(
    function(x) nzchar(suppressWarnings(Sys.setlocale("LC_CTYPE", x))),
    locales
  )
  skip_if(is.null(found), "no locale with latin1 here")
  word <- "\xe9t\xe9 \xfc"
  expect_identical(Encoding(word), "unknown")
  want <- "\u00e9t\u00e9 \u00fc"
  expect_identical(ray_eval(paste0("\"", word, "\"")), want)
  df <- data.frame(x = c(word, "plain", NA, strrep(word, 1000)))
  back <- as.data.frame(ray_table(df))$x
  expect_identical(back, c(want, "plain", NA, strrep(want, 1000)))
  expect_identical(Encoding(back[1]), "UTF-8")
})

test_that("what R has nothing for is a handle that shows it", {
  h <- ray_eval("{a: 1}")
  expect_s3_class(h, "zuray_handle", exact = TRUE)
  expect_identical(format(h), "{a:1}")
  expect_identical(capture.output(print(h)), c("<zuray handle>", "{a:1}"))
  expect_identical(format(ray_eval("(list 1 'a)")), "(1 a)")
  expect_s3_class(ray_eval("(fn [x] x)"), "zuray_handle", exact = TRUE)
  # R's strings hold no NUL.
  expect_identical(format(eval_handle("\"a\\0b\"")), "\"a b\"")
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
  skip_on_os("windows") # its C locale is still a Windows code page
  withr::local_locale(LC_CTYPE = "C")
  expect_error(ray_eval("\xff"), class = "zuray_argument_error")
})

test_that("text is right where the engine takes the groups one by one", {
  skip_if_not_installed("callr")
  # In a process of its own: a wrong cell can end R (#27).
  words <- c("b", "longer than twelve bytes", "B", "longer than twelve bytez")
  df <- data.frame(g = c(1L, 1L, 2L, 2L, 3L), h = c("p", "q", "p", "p", "q"))
  df$s <- c(words, NA)
  df$i <- c(1L, 2L, 3L, 5L, 6L)
  seen <- in_process(
    function(df) {
      rt <- ray_table(df, strings = c("h", "s"))
      nested <- "b: (med (- i (min i)))"
      group <- function(by, columns) {
        # Of the columns only these: a value for each row makes a list.
        text <- "(select {from: (select {from: t by: %s %s}) a: a z: z m: m})"
        ray_eval(sprintf(text, by, paste(columns, collapse = " ")), t = rt)
      }
      a <- c("a: (min s)", "z: (max s)", "m: (mode s)")
      list(
        crash = ray_eval(
          "(select {from: (select {from: t by: {g: g h: h} n: (sum (nil? s))
             c: (min s) b: (med (- i (min i)))}) z: (if (== n 0) c \"\")})",
          t = rt
        ),
        nested = group("{g: g h: h}", c(a, nested)),
        rows = group("{g: g h: h}", c(a, "b: (reverse i)")),
        one = group("h", c(a, nested)),
        few = group("{g: g h: h}", c(a, nested, "take: 2"))
      )
    },
    list(df)
  )
  expect_identical(seen$crash$z, c(words[1:3], NA))
  for (got in seen[c("nested", "rows")]) {
    expect_identical(got$a, c(words[1:3], NA))
    expect_identical(got$z, c(words[c(1, 2, 4)], NA))
    expect_identical(got$m, c(words[1:3], NA))
  }
  expect_identical(seen$one$a, words[c(3, 2)])
  expect_identical(seen$one$z, words[c(4, 2)])
  expect_identical(seen$one$m, words[c(1, 2)])
  expect_identical(seen$few$a, words[1:2])
})

test_that("a fatal error refuses every later call, in one process", {
  skip_if_not_installed("callr")
  dir <- local_store()
  seen <- in_process(
    function(entry_points, dir) {
      class_of <- function(x) tryCatch(x, error = function(e) class(e)[1])
      environment(entry_points) <- globalenv()
      entries <- entry_points(dir)
      files <- function() {
        tools::md5sum(list.files(
          dir,
          all.files = TRUE,
          full.names = TRUE,
          no.. = TRUE
        ))
      }
      before <- files()
      fatal <- function() .Call(zuray:::zuray_test_fatal)
      list(
        during = class_of(
          zuray:::eval_handle("(+ 1 2)", after = fatal)
        ),
        after = lapply(entries, function(f) class_of(f())),
        files = identical(files(), before),
        # The engine is left alone from here on.
        gc = {
          rm(entries)
          gc()
          "alive"
        },
        unload = {
          unloadNamespace("zuray")
          "alive"
        }
      )
    },
    list(entry_points, dir)
  )
  expect_identical(seen$during, "zuray_fatal_error")
  expect_identical(unique(unlist(seen$after)), "zuray_fatal_error")
  expect_length(unlist(seen$after), length(entry_points(local_store())))
  expect_true(seen$files)
  expect_identical(seen$gc, "alive")
  expect_identical(seen$unload, "alive")
})
