#!/usr/bin/env Rscript
# Pipeline entrypoint: raw files -> curated tables -> DuckDB.
#
# Five steps, in order: reader exports, plate layouts, run sheet, registry and
# bench-note annotations parsed into curated tables; identifiers and dates
# canonicalized; plate orientation detected and corrected; plate QC with
# duplicate reads resolved; normalization to percent viability; and 4PL curve
# fitting (IC50, Emax, AUC).
#
# The database is dropped and rebuilt on every run, so its contents are a
# function of data/ and this code alone (DECISIONS.md A8). Every automatic
# change to the input data is recorded in the corrections table with its
# evidence; nothing is cleaned silently. See DECISIONS.md for the judgment
# calls behind each step.

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(jsonlite)
})

source("R/logging.R")
source("R/parse_reader.R")
source("R/parse_layouts.R")
source("R/parse_runsheet.R")
source("R/orient.R")
source("R/qc.R")
source("R/normalize.R")
source("R/fit.R")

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

# --- Step 2: parse plate layouts --------------------------------------------
layouts <- parse_layouts()

for (lay in unique(layouts$wells$layout_id)) {
  one <- layouts$wells[layouts$wells$layout_id == lay, ]
  rev <- layouts$revisions[layouts$revisions$layout_id == lay, ]
  log_event("layout_parsed",
            layout = lay,
            revision = rev$revision,
            revised_on = format(rev$revised_on),
            wells_out = nrow(one),
            n_points = unname(layouts$n_points[lay]),
            compounds = length(unique(stats::na.omit(one$compound))),
            treatment_wells = sum(one$well_type == "treatment"),
            control_wells = sum(one$well_type %in% c("vehicle", "positive_control")),
            media_wells = sum(one$well_type == "media_only"))
}

# Compounds screened under more than one layout. Worth logging because the
# alias table is what makes them comparable: 5-FU and 5-Fluorouracil are the
# same drug written two ways (D11), and a change there silently splits or
# merges results.
shared <- table(unique(layouts$wells[, c("layout_id", "compound")])$compound)
for (cmpd in names(shared[shared > 1])) {
  log_event("compound_in_multiple_layouts", compound = cmpd,
            n_layouts = unname(shared[cmpd]))
}

log_event("layout_parse_complete",
          layouts_out = nrow(layouts$revisions),
          wells_out = nrow(layouts$wells),
          change_log_entries = nrow(layouts$change_log))

# --- Step 3: registry, annotations and run sheet ----------------------------
registry <- parse_model_registry()
log_event("registry_parsed",
          models_out = nrow(registry),
          tissues = paste(sort(unique(registry$tissue)), collapse = ","))

annotations <- load_annotations()
log_event("annotations_loaded",
          corrections = length(annotations$run_sheet_corrections),
          plate_conditions = length(annotations$plate_conditions),
          noted_not_actioned = length(annotations$noted_not_actioned))

# Conditions transcribed from the bench notes. Logged whether or not the
# pipeline acts on them yet, so the record shows what was known at run time.
for (cond in annotations$plate_conditions) {
  log_event("plate_condition_noted",
            level = "WARN",
            plate = cond$plate_barcode,
            condition = cond$condition,
            detected_from_data = isTRUE(cond$detected_from_data))
}

run_sheet <- parse_run_sheet(plate_reads = reader$plates,
                             annotations = annotations,
                             registry = registry)
runs <- run_sheet$runs

log_event("run_sheet_parsed",
          runs_out = nrow(runs),
          read = sum(runs$status == "read"),
          discarded = sum(runs$status == "discarded"),
          date_formats = paste(sort(unique(runs$date_format)), collapse = ","))

# Every change to input data, individually. The brief counts silent fixes
# against us even when the result is correct (A2).
for (i in seq_len(nrow(run_sheet$corrections))) {
  cr <- run_sheet$corrections[i, ]
  log_event("data_corrected",
            level = if (cr$reason == "identifier_canonicalized") "INFO" else "WARN",
            entity = cr$entity,
            key = cr$entity_key,
            field = cr$field,
            from = cr$value_from,
            to = cr$value_to,
            reason = cr$reason)
}

# Registry models with no run in this batch, surfaced so a scientist is not
# left wondering where a model went.
unscreened <- setdiff(registry$model_id, runs$model_id[runs$status == "read"])
for (m in unscreened) {
  log_event("model_not_screened", model = m,
            reason = if (m %in% runs$model_id) "only_on_discarded_plate"
                     else "no_run_in_batch")
}

# Plates named on the run sheet with no reader data, and vice versa.
read_barcodes <- unique(reader$plates$plate_barcode)
for (bc in setdiff(runs$plate_barcode[runs$status == "read"], read_barcodes)) {
  log_event("run_without_reader_data", level = "ERROR", plate = bc)
}
for (bc in setdiff(read_barcodes, runs$plate_barcode)) {
  log_event("reader_data_without_run", level = "ERROR", plate = bc)
}

# --- Step 4: orientation, QC, duplicate reads, normalization ----------------

orientation_overrides <- orientation_overrides_from_annotations(annotations)
oriented <- orient_and_join(reader$wells, runs, layouts$wells,
                            orientation_overrides)

for (i in seq_len(nrow(oriented$orientations))) {
  o <- oriented$orientations[i, ]
  # A rotated plate is a correction to the data, so it is logged at WARN and
  # written to the corrections table alongside the identifier fixes.
  # An unverifiable orientation is logged too: silence would imply it was
  # checked (D15).
  log_event(
    if (o$orientation != "identity") "plate_orientation_corrected"
    else if (!o$verifiable) "plate_orientation_unverifiable"
    else "plate_orientation_confirmed",
    level = if (o$orientation != "identity" || !o$verifiable) "WARN" else "INFO",
    plate = o$plate_barcode, read_time = format(o$read_time),
    layout = o$layout_id, orientation = o$orientation,
    verifiable = o$verifiable, source = o$source, evidence = o$evidence)
}

orientation_corrections <- do.call(rbind, lapply(
  split(oriented$orientations, seq_len(nrow(oriented$orientations))),
  function(o) {
    if (o$orientation == "identity") return(NULL)
    data.frame(entity = "plate_read", entity_key = o$plate_barcode,
               field = "orientation", value_from = "identity",
               value_to = o$orientation,
               reason = "plate_read_rotated_180", evidence = o$evidence,
               stringsAsFactors = FALSE)
  }))

qc <- resolve_duplicate_reads(qc_all_reads(oriented$wells))

for (i in seq_len(nrow(qc))) {
  q <- qc[i, ]
  log_event("plate_qc",
            level = if (!q$qc_pass) "WARN" else "INFO",
            plate = q$plate_barcode, read_time = format(q$read_time),
            z_prime = round(q$z_prime, 4), qc_pass = q$qc_pass,
            qc_reason = q$qc_reason,
            neg_cv = round(q$neg_cv, 4), pos_cv = round(q$pos_cv, 4),
            signal_window = round(q$signal_window, 1),
            superseded = q$superseded)
}
for (i in which(qc$superseded)) {
  log_event("plate_read_superseded", level = "WARN",
            plate = qc$plate_barcode[i], read_time = format(qc$read_time[i]),
            reason = qc$superseded_reason[i])
}

# MC384-10237 fails and has no re-read: reported behind a flag, not dropped
# (D4). Nothing downstream silently filters on qc_pass.
log_event("qc_summary",
          reads = nrow(qc),
          kept = sum(!qc$superseded),
          superseded = sum(qc$superseded),
          failing_kept = paste(qc$plate_barcode[!qc$superseded & !qc$qc_pass],
                               collapse = ","))

artefact_rows <- artefact_rows_from_annotations(annotations)
wells <- normalize_all(oriented$wells, artefact_rows)
norm_summary <- normalization_summary(wells)

for (i in seq_len(nrow(norm_summary))) {
  n <- norm_summary[i, ]
  log_event("normalized",
            level = if (n$wells_row_basis > 0) "WARN" else "INFO",
            plate = n$plate_barcode, read_time = format(n$read_time),
            wells_plate_basis = n$wells_plate_basis,
            wells_row_basis = n$wells_row_basis,
            rows_row_basis = n$rows_row_basis,
            # + 0 turns IEEE negative zero back into 0, which would otherwise
            # print as "-0" in the log for every plate.
            vehicle_pct = round(n$vehicle_pct_mean, 3) + 0,
            kill_pct = round(n$kill_pct_mean, 3) + 0)
}

# The two anchors are definitional, so this must hold to rounding. Checking it
# here means a future change to the reference wells cannot pass unnoticed.
stopifnot(
  all(abs(norm_summary$vehicle_pct_mean - 100) < 1e-6),
  all(abs(norm_summary$kill_pct_mean) < 1e-6)
)

row_basis_corrections <- do.call(rbind, lapply(
  split(norm_summary, seq_len(nrow(norm_summary))),
  function(n) {
    if (n$wells_row_basis == 0) return(NULL)
    data.frame(entity = "plate_read", entity_key = n$plate_barcode,
               field = "norm_basis", value_from = "plate", value_to = "row",
               reason = "row_normalized_against_own_controls",
               evidence = sprintf(
                 "row(s) %s flagged for a spatial artefact; %d wells normalized against their own row's controls",
                 n$rows_row_basis, n$wells_row_basis),
               stringsAsFactors = FALSE)
  }))

all_corrections <- rbind(run_sheet$corrections, orientation_corrections,
                         row_basis_corrections)

# --- Step 5: dose-response curves -------------------------------------------

curves <- fit_all_curves(wells)

for (i in seq_len(nrow(curves))) {
  cv <- curves[i, ]
  log_event("curve_fit",
            level = if (cv$fit_status != "converged" ||
                        !is.na(cv$params_at_bound)) "WARN" else "INFO",
            plate = cv$plate_barcode, read_time = format(cv$read_time),
            compound = cv$compound, status = cv$fit_status,
            ic50_um = if (is.na(cv$ic50_um)) NULL else signif(cv$ic50_um, 4),
            ic50_censored = cv$ic50_censored,
            ic50_bound_um = if (is.na(cv$ic50_bound_um)) NULL
                            else signif(cv$ic50_bound_um, 4),
            ec50_um = signif(cv$ec50_um, 4),
            hill = round(cv$hill, 3),
            emax_observed_pct = round(cv$emax_observed_pct, 1),
            min_observed_pct = round(cv$min_observed_pct, 1),
            auc_pct = round(cv$auc_pct, 1),
            params_at_bound = cv$params_at_bound,
            start_attempt = cv$start_attempt)
}

log_event("curve_fit_summary",
          curves = nrow(curves),
          converged = sum(curves$fit_status == "converged"),
          not_converged = sum(curves$fit_status != "converged"),
          # The headline caveat: an IC50 is only a measurement where the
          # response actually crossed 50% viability (D16).
          ic50_measured = sum(is.na(curves$ic50_censored) &
                                curves$fit_status == "converged"),
          ic50_not_reached = sum(curves$ic50_censored == "not_reached",
                                 na.rm = TRUE),
          params_at_bound = sum(!is.na(curves$params_at_bound)),
          needed_start_ladder = sum(curves$start_attempt > 1, na.rm = TRUE))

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
  CREATE TABLE layouts (
    layout_id       TEXT PRIMARY KEY,
    revision        INTEGER,
    revised_on      DATE,
    revision_note   TEXT,
    n_points        INTEGER,
    direction_note  TEXT
  )"))

# One row per well per layout: what a well contains and at what concentration,
# before any plate is matched to it. conc_um is NULL for vehicle wells, whose
# 0.1 % v/v is not a molar concentration (D11), and for media-only wells.
invisible(dbExecute(con, "
  CREATE TABLE layout_wells (
    layout_id   TEXT    NOT NULL REFERENCES layouts(layout_id),
    well        TEXT    NOT NULL,
    well_row    TEXT    NOT NULL,
    well_col    INTEGER NOT NULL,
    well_type   TEXT    NOT NULL,
    compound    TEXT,
    conc_raw    DOUBLE,
    unit_raw    TEXT,
    conc_um     DOUBLE,
    block       INTEGER,
    dose_rank   INTEGER,
    dilution    DOUBLE,
    PRIMARY KEY (layout_id, well)
  )"))

invisible(dbExecute(con, "
  CREATE TABLE layout_change_log (
    changed_on  DATE,
    changed_by  TEXT,
    change      TEXT
  )"))

invisible(dbExecute(con, "
  CREATE TABLE models (
    model_id          TEXT PRIMARY KEY,
    tissue            TEXT,
    diagnosis         TEXT,
    established_date  DATE,
    status            TEXT
  )"))

# One row per plate run. MC384-10239 is here with status 'discarded' rather
# than omitted: a plate that vanishes between the run sheet and the database
# is indistinguishable from one the pipeline failed to parse (D12).
# date_format records how each row's ambiguous dates were read (D7).
invisible(dbExecute(con, "
  CREATE TABLE plate_runs (
    plate_barcode  TEXT PRIMARY KEY,
    model_id       TEXT NOT NULL REFERENCES models(model_id),
    layout_id      TEXT NOT NULL REFERENCES layouts(layout_id),
    seeded_date    DATE,
    treated_date   DATE,
    read_date      DATE,
    operator       TEXT,
    comments       TEXT,
    date_format    TEXT,
    status         TEXT NOT NULL
  )"))

# Every change the pipeline made to input data, with the evidence behind it.
# A log file is read once by whoever runs the pipeline; this table answers the
# scientist who asks six months later why ORG-OV-019 has a screen the run
# sheet attributes to a model that does not exist (A2, D5).
invisible(dbExecute(con, "
  CREATE TABLE corrections (
    entity      TEXT NOT NULL,
    entity_key  TEXT NOT NULL,
    field       TEXT NOT NULL,
    value_from  TEXT,
    value_to    TEXT,
    reason      TEXT NOT NULL,
    evidence    TEXT
  )"))

# How each plate read was oriented, with both candidate ratios kept so the
# margin is inspectable and the Layout B blind spot is visible rather than
# inferred from an absence (D1, D15).
invisible(dbExecute(con, "
  CREATE TABLE plate_orientation (
    plate_barcode   TEXT NOT NULL,
    read_time       TIMESTAMP NOT NULL,
    layout_id       TEXT NOT NULL REFERENCES layouts(layout_id),
    orientation     TEXT NOT NULL,
    verifiable      BOOLEAN NOT NULL,
    source          TEXT NOT NULL,
    ratio_identity  DOUBLE,
    ratio_rot180    DOUBLE,
    evidence        TEXT,
    PRIMARY KEY (plate_barcode, read_time)
  )"))

# QC per read, not per plate: a plate read twice has two verdicts, and the
# superseded flag records which one analysis uses (D2).
invisible(dbExecute(con, "
  CREATE TABLE plate_qc (
    plate_barcode     TEXT NOT NULL,
    read_time         TIMESTAMP NOT NULL,
    z_prime           DOUBLE,
    qc_pass           BOOLEAN NOT NULL,
    qc_reason         TEXT,
    neg_mean          DOUBLE,
    neg_cv            DOUBLE,
    neg_n             INTEGER,
    pos_mean          DOUBLE,
    pos_cv            DOUBLE,
    pos_n             INTEGER,
    signal_window     DOUBLE,
    wells_excluded    INTEGER,
    superseded        BOOLEAN NOT NULL,
    superseded_reason TEXT,
    PRIMARY KEY (plate_barcode, read_time)
  )"))

# Well-level results. `well` is the physical well after any orientation
# correction and `reader_well` the position the instrument reported, so a
# value can always be traced back to the raw file. `norm_basis` says which
# control set defined this well's 100% (D3).
invisible(dbExecute(con, "
  CREATE TABLE wells_normalized (
    plate_barcode  TEXT NOT NULL,
    read_time      TIMESTAMP NOT NULL,
    well           TEXT NOT NULL,
    reader_well    TEXT NOT NULL,
    well_row       TEXT NOT NULL,
    well_col       INTEGER NOT NULL,
    layout_id      TEXT NOT NULL REFERENCES layouts(layout_id),
    well_type      TEXT NOT NULL,
    compound       TEXT,
    conc_raw       DOUBLE,
    unit_raw       TEXT,
    conc_um        DOUBLE,
    block          INTEGER,
    dose_rank      INTEGER,
    dilution       DOUBLE,
    rlu            DOUBLE,
    token          TEXT,
    viability_pct  DOUBLE,
    norm_basis     TEXT,
    orientation    TEXT NOT NULL,
    PRIMARY KEY (plate_barcode, read_time, well)
  )"))

# One row per compound per plate read. ic50_um is populated only where the
# response actually crossed 50% viability; where it did not, ic50_censored
# says 'not_reached' and ic50_bound_um carries the top dose tested, so the
# reportable answer is "> bound". ec50_um is the 4PL's own inflection
# parameter, which is not the same quantity (D16).
invisible(dbExecute(con, "
  CREATE TABLE curve_fits (
    plate_barcode     TEXT NOT NULL,
    read_time         TIMESTAMP NOT NULL,
    compound          TEXT NOT NULL,
    n_wells           INTEGER NOT NULL,
    n_excluded_wells  INTEGER NOT NULL,
    dilution          DOUBLE,
    fit_status        TEXT NOT NULL,
    fit_message       TEXT,
    params_at_bound   TEXT,
    ic50_um           DOUBLE,
    ic50_censored     TEXT,
    ic50_bound_um     DOUBLE,
    ec50_um           DOUBLE,
    min_observed_pct  DOUBLE,
    hill              DOUBLE,
    top_pct           DOUBLE,
    bottom_pct        DOUBLE,
    ic50_se_log10     DOUBLE,
    hill_se           DOUBLE,
    emax_fitted_pct   DOUBLE,
    emax_observed_pct DOUBLE,
    auc_pct           DOUBLE,
    conc_min_um       DOUBLE,
    conc_max_um       DOUBLE,
    n_conc            INTEGER,
    n_points          INTEGER,
    rss               DOUBLE,
    start_attempt     INTEGER,
    PRIMARY KEY (plate_barcode, read_time, compound)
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
dbAppendTable(con, "layouts",
              layouts$revisions[, c("layout_id", "revision", "revised_on",
                                    "revision_note", "n_points",
                                    "direction_note")])
dbAppendTable(con, "layout_wells", layouts$wells)
dbAppendTable(con, "layout_change_log", layouts$change_log)
dbAppendTable(con, "models", registry)
dbAppendTable(con, "plate_runs", runs)
dbAppendTable(con, "corrections", all_corrections)
dbAppendTable(con, "plate_orientation",
              oriented$orientations[, c("plate_barcode", "read_time",
                                        "layout_id", "orientation",
                                        "verifiable", "source",
                                        "ratio_identity", "ratio_rot180",
                                        "evidence")])
dbAppendTable(con, "plate_qc",
              qc[, c("plate_barcode", "read_time", "z_prime", "qc_pass",
                     "qc_reason", "neg_mean", "neg_cv", "neg_n", "pos_mean",
                     "pos_cv", "pos_n", "signal_window", "wells_excluded",
                     "superseded", "superseded_reason")])
dbAppendTable(con, "curve_fits", curves)
dbAppendTable(con, "wells_normalized",
              wells[, c("plate_barcode", "read_time", "well", "reader_well",
                        "well_row", "well_col", "layout_id", "well_type",
                        "compound", "conc_raw", "unit_raw", "conc_um", "block",
                        "dose_rank", "dilution", "rlu", "token",
                        "viability_pct", "norm_basis", "orientation")])

invisible(dbExecute(con,
  "INSERT INTO pipeline_runs VALUES (now(), ?, ?, ?)",
  list(R.version.string, length(raw_files), nrow(reader$wells))))

# Read the counts back out of the database rather than reporting what we
# believe we inserted, so the log reflects what actually landed.
loaded <- dbGetQuery(con, "
  SELECT (SELECT count(*) FROM reader_sessions) AS sessions,
         (SELECT count(*) FROM plate_reads)     AS plate_reads,
         (SELECT count(*) FROM wells_raw)       AS wells,
         (SELECT count(*) FROM layouts)         AS layouts,
         (SELECT count(*) FROM layout_wells)    AS layout_wells,
         (SELECT count(*) FROM models)          AS models,
         (SELECT count(*) FROM plate_runs)      AS plate_runs,
         (SELECT count(*) FROM corrections)     AS corrections,
         (SELECT count(*) FROM plate_qc)        AS plate_qc,
         (SELECT count(*) FROM wells_normalized) AS wells_normalized,
         (SELECT count(*) FROM plate_qc WHERE qc_pass AND NOT superseded)
           AS reads_kept_passing,
         (SELECT count(*) FROM curve_fits) AS curve_fits,
         (SELECT count(*) FROM curve_fits WHERE ic50_um IS NOT NULL)
           AS ic50_measured")

log_event("database_written",
          path = DB_PATH,
          tables = paste(sort(dbListTables(con)), collapse = ","),
          sessions = loaded$sessions,
          plate_reads = loaded$plate_reads,
          wells = loaded$wells,
          layouts = loaded$layouts,
          layout_wells = loaded$layout_wells,
          models = loaded$models,
          plate_runs = loaded$plate_runs,
          corrections = loaded$corrections,
          plate_qc = loaded$plate_qc,
          wells_normalized = loaded$wells_normalized,
          curve_fits = loaded$curve_fits)

log_event("pipeline_complete",
          status = "curves_fitted",
          corrections_total = nrow(all_corrections),
          reads_kept_passing = loaded$reads_kept_passing)

cat("\nParsed", nrow(reader$plates), "plate reads /", nrow(reader$wells),
    "wells,", nrow(layouts$revisions), "layouts,", nrow(runs), "runs and",
    nrow(registry), "models into", DB_PATH, "\n")
cat("Normalized", loaded$wells_normalized, "wells;",
    loaded$reads_kept_passing, "of", sum(!qc$superseded),
    "kept reads pass QC (Z' >=", QC_Z_PRIME_MIN, ")\n")
cat("Fitted", loaded$curve_fits, "dose-response curves;",
    loaded$ic50_measured, "have a measured IC50,",
    loaded$curve_fits - loaded$ic50_measured,
    "did not reach 50% viability\n")
cat("Recorded", nrow(all_corrections), "data corrections.",
    "See the corrections table and logs/pipeline.jsonl\n")
