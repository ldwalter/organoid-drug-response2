#!/usr/bin/env Rscript
# Test entrypoint: docker compose run --rm tests
#
# testthat runs with the working directory set to tests/testthat, so the
# project root is passed through the environment and resolved by the
# project_root() helper in helper-root.R.

library(testthat)

Sys.setenv(PROJECT_ROOT = normalizePath("."))

cat("Running test suite from", Sys.getenv("PROJECT_ROOT"), "\n\n")

test_dir("tests/testthat", stop_on_failure = TRUE)
