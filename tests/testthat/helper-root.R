# Sourced automatically by testthat before any test file.

#' Build a path relative to the repo root, whatever the test working directory.
project_root <- function(...) {
  file.path(Sys.getenv("PROJECT_ROOT", unset = "."), ...)
}

#' Source a file from R/ by name.
source_r <- function(file) {
  source(project_root("R", file), local = parent.frame())
}
