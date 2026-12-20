#!/usr/bin/env Rscript
# Challenge 2 runner: executes every sql/q*.sql against data/genomics.duckdb
# and writes one CSV per query to outputs/sql/.
#
# data/ is mounted read-only, so the connection is opened read_only to stop
# DuckDB trying to create a write-ahead log beside the database file.

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(jsonlite)
})

source("R/logging.R")

DB <- "data/genomics.duckdb"
OUT <- "outputs/sql"

dir.create(OUT, showWarnings = FALSE, recursive = TRUE)
log_open("sql")

if (!file.exists(DB)) {
  log_event("database_missing", level = "ERROR", path = DB)
  stop("Challenge 2 database not found at ", DB)
}

con <- dbConnect(duckdb::duckdb(), dbdir = DB, read_only = TRUE)
on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)

log_event("database_opened",
          path = DB,
          duckdb_version = as.character(utils::packageVersion("duckdb")),
          tables = paste(sort(dbListTables(con)), collapse = ","))

query_files <- sort(Sys.glob("sql/q*.sql"))

if (length(query_files) == 0) {
  log_event("no_queries", level = "WARN",
            hint = "expected sql/q1.sql .. sql/q4.sql")
  cat("No queries yet. Database opened successfully; tables listed in logs/sql.jsonl\n")
} else {
  for (f in query_files) {
    sql_text <- paste(readLines(f, warn = FALSE), collapse = "\n")
    result <- tryCatch(dbGetQuery(con, sql_text), error = function(e) {
      log_event("query_failed", level = "ERROR",
                query = basename(f), message = conditionMessage(e))
      stop(e)
    })
    out_path <- file.path(OUT, sub("\\.sql$", ".csv", basename(f)))
    write.csv(result, out_path, row.names = FALSE)
    log_event("query_written",
              query = basename(f),
              rows = nrow(result),
              cols = ncol(result),
              path = out_path)
  }
  cat("Wrote", length(query_files), "query results to", OUT, "\n")
}
