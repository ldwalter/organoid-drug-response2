# Durable store for technician input, and the audit trail.
#
# Why this is a separate database from outputs/organoid.duckdb:
#
# The pipeline drops and rebuilds its database on every run, so that the
# result is a pure function of data/ and the code (DECISIONS.md A8). That is
# the property worth keeping -- but it means anything a technician types into
# the app would be destroyed by the next pipeline run. Writing manual edits
# into the pipeline's database would either lose them or force the pipeline to
# preserve tables it did not create, which ends the guarantee.
#
# So manual input lives in outputs/app_store.duckdb, which the pipeline never
# touches and the app owns. The app reads the pipeline's results, overlays the
# edits, and recomputes. The store is append-only: an exclusion is withdrawn
# by adding a row that reverses it, never by deleting the original, so the
# audit trail cannot be edited into agreement with the current state.
#
# This also means the two artefacts answer different questions. The pipeline
# database says what the instrument measured. The app store says what people
# decided about it. Keeping them apart is why either can be trusted.

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
})

APP_STORE_PATH <- file.path("outputs", "app_store.duckdb")

#' Open the app store, creating its tables on first use.
app_store_connect <- function(path = APP_STORE_PATH) {
  dir.create(dirname(path), showWarnings = FALSE, recursive = TRUE)
  con <- dbConnect(duckdb::duckdb(), path)

  invisible(dbExecute(con, "
    CREATE TABLE IF NOT EXISTS registered_runs (
      row_id        BIGINT PRIMARY KEY,
      plate_barcode TEXT NOT NULL,
      model_id      TEXT NOT NULL,
      layout_id     TEXT NOT NULL,
      seeded_date   DATE,
      treated_date  DATE,
      read_date     DATE,
      operator      TEXT NOT NULL,
      notes         TEXT,
      created_at    TIMESTAMP NOT NULL,
      created_by    TEXT NOT NULL
    )"))

  # Append-only. `active` is derived by reading the latest row per well, not
  # by updating in place -- see well_flag_state().
  invisible(dbExecute(con, "
    CREATE TABLE IF NOT EXISTS well_flags (
      row_id        BIGINT PRIMARY KEY,
      plate_barcode TEXT NOT NULL,
      well          TEXT NOT NULL,
      action        TEXT NOT NULL,
      reason        TEXT NOT NULL,
      created_at    TIMESTAMP NOT NULL,
      created_by    TEXT NOT NULL
    )"))

  # who / what / when / why, for every manual change.
  invisible(dbExecute(con, "
    CREATE TABLE IF NOT EXISTS audit_log (
      row_id      BIGINT PRIMARY KEY,
      at          TIMESTAMP NOT NULL,
      actor       TEXT NOT NULL,
      action      TEXT NOT NULL,
      entity      TEXT NOT NULL,
      entity_key  TEXT NOT NULL,
      detail      TEXT,
      reason      TEXT
    )"))

  con
}

#' Next row id for a table. DuckDB sequences are awkward to create
#' idempotently, and these tables see a handful of inserts per session.
.next_id <- function(con, table) {
  n <- dbGetQuery(con, sprintf("SELECT coalesce(max(row_id), 0) AS m FROM %s",
                               table))$m
  as.numeric(n) + 1
}

#' Record one audit entry. Called by every writer below.
app_audit <- function(con, actor, action, entity, entity_key,
                      detail = NA_character_, reason = NA_character_,
                      at = Sys.time()) {
  invisible(dbExecute(con,
    "INSERT INTO audit_log VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
    list(.next_id(con, "audit_log"), at, actor, action, entity, entity_key,
         detail, reason)))
}

#' Store a validated run registration.
#'
#' @param values the `values` element of validate_run_registration()
app_register_run <- function(con, values, actor, at = Sys.time()) {
  id <- .next_id(con, "registered_runs")
  invisible(dbExecute(con,
    "INSERT INTO registered_runs VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    list(id, values$plate_barcode, values$model_id, values$layout_id,
         values$seeded_date, values$treated_date,
         if (is.null(values$read_date)) NA else values$read_date,
         values$operator,
         if (is.null(values$notes)) "" else values$notes,
         at, actor)))

  app_audit(con, actor, "register_run", "plate_run", values$plate_barcode,
            detail = sprintf("model %s, layout %s, seeded %s, treated %s, read %s, operator %s",
                             values$model_id, values$layout_id,
                             values$seeded_date, values$treated_date,
                             if (is.null(values$read_date) ||
                                 is.na(values$read_date)) "not yet"
                             else as.character(values$read_date),
                             values$operator),
            reason = if (nzchar(values$notes %||% "")) values$notes else NA,
            at = at)
  id
}

`%||%` <- function(a, b) if (is.null(a)) b else a

#' Store a validated well flag or exclusion, one row per well.
app_flag_wells <- function(con, values, at = Sys.time()) {
  ids <- numeric(0)
  for (w in values$wells) {
    id <- .next_id(con, "well_flags")
    invisible(dbExecute(con,
      "INSERT INTO well_flags VALUES (?, ?, ?, ?, ?, ?, ?)",
      list(id, values$plate_barcode, w, values$action, values$reason,
           at, values$actor)))
    ids <- c(ids, id)
  }

  # One audit entry per action, naming every well it touched, rather than one
  # per well: the technician performed a single act and the trail should read
  # the way the work happened.
  app_audit(con, values$actor,
            paste0(values$action, "_wells"), "wells",
            paste0(values$plate_barcode, " ",
                   paste(values$wells, collapse = ",")),
            # Spell the verbs out. Appending "ed" to the action produces
            # "excludeed", and the audit trail is read by people.
            detail = sprintf("%d well(s) %s", length(values$wells),
                             c(flag = "flagged, kept in the analysis",
                               exclude = "excluded from the analysis")[
                                 values$action]),
            reason = values$reason, at = at)
  ids
}

#' Current state of each flagged well: the most recent row wins.
#'
#' Withdrawals are stored as a 'restore' action, so the history stays intact
#' and the current state is still a single read.
well_flag_state <- function(con) {
  dbGetQuery(con, "
    SELECT plate_barcode, well, action, reason, created_at, created_by
    FROM (
      SELECT well_flags.*,
             row_number() OVER (PARTITION BY plate_barcode, well
                                ORDER BY created_at DESC, row_id DESC) AS rn
      FROM well_flags
    )
    WHERE rn = 1 AND action <> 'restore'
    ORDER BY plate_barcode, well")
}

#' Wells currently excluded from analysis, as 'PLATE|WELL' keys.
excluded_well_keys <- function(con) {
  state <- well_flag_state(con)
  excluded <- state[state$action == "exclude", ]
  if (nrow(excluded) == 0) return(character(0))
  paste(excluded$plate_barcode, excluded$well, sep = "|")
}

#' Withdraw an exclusion by appending its reversal.
app_restore_wells <- function(con, plate_barcode, wells, reason, actor,
                              at = Sys.time()) {
  for (w in wells) {
    invisible(dbExecute(con,
      "INSERT INTO well_flags VALUES (?, ?, ?, ?, ?, ?, ?)",
      list(.next_id(con, "well_flags"), plate_barcode, w, "restore",
           reason, at, actor)))
  }
  app_audit(con, actor, "restore_wells", "wells",
            paste0(plate_barcode, " ", paste(wells, collapse = ",")),
            detail = sprintf("%d well(s) returned to analysis", length(wells)),
            reason = reason, at = at)
}

#' The audit trail, most recent first.
app_audit_trail <- function(con, limit = 500) {
  dbGetQuery(con, sprintf("
    SELECT at AS \"When\", actor AS \"Who\", action AS \"What\",
           entity_key AS \"Which\", detail AS \"Detail\", reason AS \"Why\"
    FROM audit_log ORDER BY at DESC, row_id DESC LIMIT %d", limit))
}

#' Registered runs, most recent first.
app_registered_runs <- function(con) {
  dbGetQuery(con, "
    SELECT plate_barcode, model_id, layout_id, seeded_date, treated_date,
           read_date, operator, notes, created_at, created_by
    FROM registered_runs ORDER BY created_at DESC, row_id DESC")
}

#' Apply the store's exclusions to a well table.
#'
#' Excluded wells have their reading blanked rather than their rows removed,
#' so the well still appears on a heatmap as excluded instead of as a hole,
#' and so counts of wells in and out of each step still reconcile.
apply_exclusions <- function(wells, excluded_keys) {
  wells$excluded <- paste(wells$plate_barcode, wells$well, sep = "|") %in%
    excluded_keys
  wells$rlu[wells$excluded] <- NA_real_
  wells$viability_pct[wells$excluded] <- NA_real_
  wells
}
