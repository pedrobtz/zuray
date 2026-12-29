# The vendored engine as built into the package: start it, run one text, stop
# it, and return what the engine prints for the result.
smoke <- function(src) .Call(zuray_smoke, src)

# The message of the error it raises. The engine's own errors have no class
# yet (Stage 2), and their message is upstream's error code.
smoke_error <- function(src) {
  tryCatch(
    {
      smoke(src)
      "no error"
    },
    error = conditionMessage
  )
}
