#!/usr/bin/env Rscript
# Pipeline entrypoint: raw files -> curated tables -> DuckDB.
#
# Implemented so far: parse the reader exports into raw well-level tables.
# Still to come: layouts, run sheet, registry, bench-note annotations,
# identifier canonicalization, rotation correction, normalization, QC and
# curve fitting. See DECISIONS.md.

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(jsonlite)
})

source("R/logging.R")
source("R/parse_reader.R")

OUT_DIR  <- "outputs"
DB_PATH  <- file.path(OUT_DIR, "organoid.duckdb")
READER_DIR <- "data/raw/reader_exports"

dir.create(OUT_DIR, showWarnings = FALSE, recursive = TRUE)
log_open("pipeline")

log_event("pipeline_start",
          r_version = R.version.string,
          db_path = DB_PATH)

# --- Inputs -----------------------------------------------------------------
raw_files <- list.files("data/raw", recursive = TRUE, full.names = TRUE)
log_event("inputs_discovered", n_files = length(raw_files))
for (f in raw_files) {
  log_event("input_file", path = f, bytes = as.integer(file.size(f)))
}

if (length(raw_files) == 0) {
  log_event("no_inputs", level = "ERROR", dir = "data/raw")
  stop("No raw input files found under data/raw")
}

# --- Step 1: parse reader exports -------------------------------------------
# Row counts in and out of the step are logged per file, as the brief asks.
reader_files <- sort(list.files(READER_DIR, pattern = "\\.txt$", full.names = TRUE))

parsed_each <- lapply(reader_files, function(path) {
  got <- parse_reader_export(path)
  log_event("reader_export_parsed",
            file = basename(path),
            plates_out = nrow(got$plates),
            wells_out = nrow(got$wells),
            barcodes = paste(got$plates$plate_barcode, collapse = ","))
  got
})

reader <- list(
  session = do.call(rbind, lapply(parsed_each, `[[`, "session")),
  plates  = do.call(rbind, lapply(parsed_each, `[[`, "plates")),
  wells   = do.call(rbind, lapply(parsed_each, `[[`, "wells"))
)

log_event("reader_parse_complete",
          files_in = length(reader_files),
          sessions_out = nrow(reader$session),
          plate_reads_out = nrow(reader$plates),
          wells_out = nrow(reader$wells),
          distinct_plates = length(unique(reader$plates$plate_barcode)))

# Wells the reader could not measure. Logged individually: each one is a well
# that will be absent from a curve fit, and a scientist should be able to find
# out which without opening the raw file.
unmeasured <- reader$wells[!is.na(reader$wells$token), ]
for (i in seq_len(nrow(unmeasured))) {
  log_event("well_not_measured",
            level = "WARN",
            plate = unmeasured$plate_barcode[i],
            well = unmeasured$well[i],
            reason = unmeasured$token[i],
            file = unmeasured$source_file[i])
}

# Duplicate reads of one plate. Not resolved here: the deduplication step
# (D2, highest Z' wins) needs QC metrics that do not exist yet.
read_counts <- table(reader$plates$plate_barcode)
for (barcode in names(read_counts[read_counts > 1])) {
  reads <- reader$plates[reader$plates$plate_barcode == barcode, ]
  log_event("plate_read_more_than_once",
            level = "WARN",
            plate = barcode,
            n_reads = nrow(reads),
            read_times = paste(format(reads$read_time, "%Y-%m-%dT%H:%M:%SZ"),
                               collapse = ","),
            chamber_temps = paste(reads$chamber_temp_c, collapse = ","))
}

# --- Load -------------------------------------------------------------------
# The database is rebuilt from scratch each run, so it is a pure function of
# data/ and the pipeline code (A8).
if (file.exists(DB_PATH)) {
  unlink(DB_PATH)
  log_event("database_reset", path = DB_PATH)
}

con <- dbConnect(duckdb::duckdb(), dbdir = DB_PATH)
on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)

invisible(dbExecute(con, "
  CREATE TABLE reader_sessions (
    source_file       TEXT PRIMARY KEY,
    software_version  TEXT,
    instrument_sn     TEXT,
    session_start     TIMESTAMP,
    session_end       TIMESTAMP,
    operator_reader   TEXT
  )"))

invisible(dbExecute(con, "
  CREATE TABLE plate_reads (
    plate_barcode   TEXT      NOT NULL,
    read_time       TIMESTAMP NOT NULL,
    source_file     TEXT      NOT NULL REFERENCES reader_sessions(source_file),
    plate_index     INTEGER   NOT NULL,
    n_plates        INTEGER   NOT NULL,
    protocol        TEXT,
    integration_s   DOUBLE,
    gain            TEXT,
    chamber_temp_c  DOUBLE,
    units           TEXT,
    PRIMARY KEY (plate_barcode, read_time)
  )"))

# Raw, pre-normalization signal: one row per well per read. Named _raw because
# a curated wells table with compound, concentration and viability joins onto
# this once the layouts are parsed.
invisible(dbExecute(con, "
  CREATE TABLE wells_raw (
    plate_barcode   TEXT      NOT NULL,
    read_time       TIMESTAMP NOT NULL,
    well            TEXT      NOT NULL,
    well_row        TEXT      NOT NULL,
    well_col        INTEGER   NOT NULL,
    rlu             DOUBLE,
    token           TEXT,
    source_file     TEXT      NOT NULL,
    PRIMARY KEY (plate_barcode, read_time, well),
    FOREIGN KEY (plate_barcode, read_time)
      REFERENCES plate_reads(plate_barcode, read_time)
  )"))

invisible(dbExecute(con, "
  CREATE TABLE pipeline_runs (
    run_at        TIMESTAMP NOT NULL,
    r_version     TEXT      NOT NULL,
    n_raw_files   INTEGER   NOT NULL,
    n_wells       INTEGER   NOT NULL
  )"))

dbAppendTable(con, "reader_sessions", reader$session)
dbAppendTable(con, "plate_reads",
              reader$plates[, c("plate_barcode", "read_time", "source_file",
                                "plate_index", "n_plates", "protocol",
                                "integration_s", "gain", "chamber_temp_c",
                                "units")])
dbAppendTable(con, "wells_raw",
              reader$wells[, c("plate_barcode", "read_time", "well", "well_row",
                               "well_col", "rlu", "token", "source_file")])
invisible(dbExecute(con,
  "INSERT INTO pipeline_runs VALUES (now(), ?, ?, ?)",
  list(R.version.string, length(raw_files), nrow(reader$wells))))

# Read the counts back out of the database rather than reporting what we
# believe we inserted, so the log reflects what actually landed.
loaded <- dbGetQuery(con, "
  SELECT (SELECT count(*) FROM reader_sessions) AS sessions,
         (SELECT count(*) FROM plate_reads)     AS plate_reads,
         (SELECT count(*) FROM wells_raw)       AS wells")

log_event("database_written",
          path = DB_PATH,
          tables = paste(sort(dbListTables(con)), collapse = ","),
          sessions = loaded$sessions,
          plate_reads = loaded$plate_reads,
          wells = loaded$wells)

log_event("pipeline_complete", status = "reader_parse_only")

cat("\nParsed", nrow(reader$plates), "plate reads /",
    nrow(reader$wells), "wells into", DB_PATH, "\n")
