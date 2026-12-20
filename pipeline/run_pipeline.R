#!/usr/bin/env Rscript
# Pipeline entrypoint: raw files -> curated tables -> DuckDB.
#
# SCAFFOLDING. This currently proves the container, logging and database
# write-path work end to end. The parse / transform / normalize / QC / fit
# steps described in DECISIONS.md land here, one function per step.

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(jsonlite)
})

source("R/logging.R")

OUT_DIR <- "outputs"
DB_PATH <- file.path(OUT_DIR, "organoid.duckdb")

dir.create(OUT_DIR, showWarnings = FALSE, recursive = TRUE)
log_open("pipeline")

log_event("pipeline_start",
          r_version = R.version.string,
          db_path = DB_PATH)

# --- Inputs -----------------------------------------------------------------
# Logged individually: the brief asks for each input file to appear in the log.
raw_files <- list.files("data/raw", recursive = TRUE, full.names = TRUE)
log_event("inputs_discovered", n_files = length(raw_files))
for (f in raw_files) {
  log_event("input_file", path = f, bytes = as.integer(file.size(f)))
}

if (length(raw_files) == 0) {
  log_event("no_inputs", level = "ERROR", dir = "data/raw")
  stop("No raw input files found under data/raw")
}

# --- Database ---------------------------------------------------------------
# Rebuilt from scratch each run, so the pipeline is re-runnable and the
# database is always a pure function of data/ plus annotations.yml.
if (file.exists(DB_PATH)) {
  unlink(DB_PATH)
  log_event("database_reset", path = DB_PATH)
}

con <- dbConnect(duckdb::duckdb(), dbdir = DB_PATH)
on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)

# Wrapped in invisible(): Rscript prints visible top-level results, and
# dbExecute returns an affected-row count that would otherwise land in the
# middle of the JSON log stream.
invisible(dbExecute(con, "
  CREATE TABLE pipeline_runs (
    run_at        TIMESTAMP NOT NULL,
    r_version     TEXT      NOT NULL,
    n_raw_files   INTEGER   NOT NULL
  )"))
invisible(dbExecute(con,
  "INSERT INTO pipeline_runs VALUES (now(), ?, ?)",
  list(R.version.string, length(raw_files))))

log_event("database_written",
          path = DB_PATH,
          tables = paste(dbListTables(con), collapse = ","))

log_event("pipeline_complete", status = "scaffolding_only")
cat("\nPipeline scaffolding completed. Database at", DB_PATH, "\n")
