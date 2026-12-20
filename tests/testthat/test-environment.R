# Environment smoke tests. These exist to prove the container, the data mount
# and the curve-fitting stack work before any pipeline code depends on them.
# They are cheap and should stay in the suite: a failure here points at the
# image, not at the analysis.

test_that("every package the pipeline depends on is installed", {
  required <- c(
    "jsonlite", "yaml", "readr", "readxl", "dplyr", "tidyr", "stringr",
    "purrr", "DBI", "duckdb", "minpack.lm", "ggplot2", "shiny", "DT",
    "testthat"
  )
  for (pkg in required) {
    expect_true(
      requireNamespace(pkg, quietly = TRUE),
      info = paste("missing package:", pkg)
    )
  }
})

test_that("DuckDB round-trips a table", {
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = ":memory:")
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)

  DBI::dbWriteTable(con, "t", data.frame(a = 1:3, b = c("x", "y", "z")))
  got <- DBI::dbGetQuery(con, "SELECT sum(a) AS s, count(*) AS n FROM t")

  expect_equal(got$s, 6)
  expect_equal(got$n, 3)
})

test_that("the Challenge 2 database opens read-only and has the documented tables", {
  db <- project_root("data", "genomics.duckdb")
  skip_if_not(file.exists(db), "genomics.duckdb not mounted")

  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = db, read_only = TRUE)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)

  tables <- DBI::dbListTables(con)
  expect_true(all(c("models", "patients", "variants", "copy_number",
                    "expression", "drug_response") %in% tables))
})

test_that("a 4-parameter log-logistic fit recovers a known IC50", {
  # Noiseless sigmoid: bottom 0, top 100, IC50 0.1 uM, Hill slope 1.
  conc <- 10^seq(-3, 1, length.out = 10)
  viability <- 100 / (1 + (conc / 0.1)^1)
  d <- data.frame(conc = conc, viability = viability)

  # Start values are deliberately wrong, so this tests the optimiser and not
  # just the arithmetic of the model function.
  fit <- minpack.lm::nlsLM(
    viability ~ bottom + (top - bottom) / (1 + (conc / ic50)^hill),
    data = d,
    start = list(bottom = 10, top = 80, ic50 = 1, hill = 0.4),
    control = minpack.lm::nls.lm.control(maxiter = 200)
  )

  expect_equal(unname(coef(fit)[["ic50"]]), 0.1, tolerance = 1e-4)
  expect_equal(unname(coef(fit)[["hill"]]), 1.0, tolerance = 1e-4)
  expect_equal(unname(coef(fit)[["top"]]), 100, tolerance = 1e-4)
})

test_that("log_event emits one parseable JSON object per call", {
  source_r("logging.R")

  line <- log_event("unit_test", plate = "MC384-10233", wells_in = 384L)
  parsed <- jsonlite::fromJSON(line)

  expect_equal(parsed$event, "unit_test")
  expect_equal(parsed$level, "INFO")
  expect_equal(parsed$plate, "MC384-10233")
  expect_equal(parsed$wells_in, 384L)
  expect_match(parsed$ts, "^\\d{4}-\\d{2}-\\d{2}T")
})
