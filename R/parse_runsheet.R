# Parser for run_sheet.csv and model_registry.csv.
#
# The run sheet was filled in by hand at the bench. Every row but the first
# deviates from the canonical identifier formats, and its three date columns
# mix ISO, day-first and month-first formats -- sometimes within one row's
# column. See DECISIONS.md D5, D6, D7 and D12.
#
# Two rules shape this file:
#
#  1. Formatting is fixed, identity is not. Case, separators and zero-padding
#     are normalized freely; a model ID that normalizes cleanly but names no
#     registry entry is rejected rather than repaired (A4).
#
#  2. Ambiguous dates are resolved against independent evidence, not a
#     guessed locale. The reader export carries its own read timestamp, and
#     the chosen format must agree with it.

source(file.path(Sys.getenv("PROJECT_ROOT", unset = "."), "R", "canonicalize.R"))

# Tried in this order. ISO first because it is unambiguous; day-first before
# month-first only matters when no evidence can separate them, which is itself
# reported rather than silently resolved.
RUN_SHEET_DATE_FORMATS <- c(iso = "%Y-%m-%d", dmy = "%d/%m/%Y", mdy = "%m/%d/%Y")

RUN_SHEET_DATE_COLUMNS <- c(seeded_date = "Seeded",
                            treated_date = "Treated",
                            read_date = "Read")

#' Empty corrections frame, the shape written to the database (A2).
new_corrections <- function() {
  data.frame(
    entity     = character(0),
    entity_key = character(0),
    field      = character(0),
    value_from = character(0),
    value_to   = character(0),
    reason     = character(0),
    evidence   = character(0),
    stringsAsFactors = FALSE
  )
}

add_correction <- function(corrections, entity, entity_key, field,
                           value_from, value_to, reason, evidence = NA_character_) {
  rbind(corrections, data.frame(
    entity = entity, entity_key = entity_key, field = field,
    value_from = as.character(value_from), value_to = as.character(value_to),
    reason = reason, evidence = evidence,
    stringsAsFactors = FALSE
  ))
}

# --- Model registry ---------------------------------------------------------

#' Parse model_registry.csv.
parse_model_registry <- function(path = "data/raw/model_registry.csv") {
  if (!file.exists(path)) stop("Model registry not found: ", path, call. = FALSE)

  raw <- utils::read.csv(path, stringsAsFactors = FALSE, check.names = FALSE,
                         colClasses = "character")
  needed <- c("Model ID", "Tissue", "Diagnosis", "Date Established")
  missing <- setdiff(needed, names(raw))
  if (length(missing) > 0) {
    stop(path, ": missing column(s) ", paste(missing, collapse = ", "),
         call. = FALSE)
  }

  out <- data.frame(
    model_id         = canonicalize_model_id(trimws(raw[["Model ID"]])),
    tissue           = trimws(raw[["Tissue"]]),
    diagnosis        = trimws(raw[["Diagnosis"]]),
    established_date = as.Date(trimws(raw[["Date Established"]])),
    # Not described in docs/data_guide.md; carried through rather than dropped.
    status           = if ("Status" %in% names(raw)) trimws(raw[["Status"]])
                       else NA_character_,
    stringsAsFactors = FALSE
  )

  dupes <- out$model_id[duplicated(out$model_id)]
  if (length(dupes) > 0) {
    stop(path, ": duplicate model ID(s) ", paste(unique(dupes), collapse = ", "),
         call. = FALSE)
  }
  out
}

# --- Date resolution --------------------------------------------------------

#' Which date formats parse every non-empty date in a row?
.viable_date_formats <- function(values) {
  blank <- is.na(values) | !nzchar(trimws(values))
  viable <- list()

  for (nm in names(RUN_SHEET_DATE_FORMATS)) {
    parsed <- as.Date(trimws(values), format = RUN_SHEET_DATE_FORMATS[[nm]])
    if (all(is.na(parsed) == blank)) viable[[nm]] <- parsed
  }
  viable
}

#' Resolve one row's dates to a single format.
#'
#' @param values the row's three date strings
#' @param reader_read_date the read date from the reader export, or NA
#' @return list(format, dates, evidence)
#' @details When more than one format parses -- "11/2/2026" is 2 November
#'   read month-first and 11 February read day-first, and both are real dates
#'   -- the reader export's own timestamp decides. Without that evidence, an
#'   ambiguity whose candidates disagree is an error, because guessing a
#'   locale here can be wrong by months.
resolve_row_dates <- function(values, reader_read_date = as.Date(NA),
                              context = "") {
  viable <- .viable_date_formats(values)

  if (length(viable) == 0) {
    stop(context, ": no date format parses ",
         paste(sprintf("'%s'", values), collapse = ", "), call. = FALSE)
  }

  if (length(viable) == 1) {
    return(list(format = names(viable)[1], dates = viable[[1]],
                evidence = "only format that parses"))
  }

  # More than one format works. Use the reader timestamp if we have one.
  if (!is.na(reader_read_date)) {
    read_idx <- which(names(RUN_SHEET_DATE_COLUMNS) == "read_date")
    agrees <- vapply(viable, function(d) {
      !is.na(d[read_idx]) && d[read_idx] == reader_read_date
    }, logical(1))

    if (sum(agrees) == 1) {
      nm <- names(viable)[agrees]
      return(list(format = nm, dates = viable[[nm]],
                  evidence = paste0("read date agrees with reader export (",
                                    format(reader_read_date), ")")))
    }
    if (sum(agrees) == 0) {
      stop(context, ": no date format gives a read date matching the reader ",
           "export (", format(reader_read_date), "); candidates were ",
           paste(sprintf("%s=%s", names(viable),
                         vapply(viable, function(d) format(d[read_idx]),
                                character(1))),
                 collapse = ", "), call. = FALSE)
    }
  }

  # Several formats remain. If they all give the same dates the ambiguity is
  # harmless; if not, refuse rather than pick.
  distinct <- unique(lapply(viable, function(d) format(d)))
  if (length(distinct) == 1) {
    return(list(format = paste(names(viable), collapse = "|"),
                dates = viable[[1]],
                evidence = "formats agree on the dates"))
  }

  stop(context, ": dates are ambiguous between formats (",
       paste(sprintf("%s=[%s]", names(viable),
                     vapply(viable, function(d) paste(format(d), collapse = ", "),
                            character(1))),
             collapse = "; "),
       ") and no reader export is available to resolve them", call. = FALSE)
}

# --- Run sheet --------------------------------------------------------------

#' Parse run_sheet.csv.
#'
#' @param path run sheet CSV
#' @param plate_reads optional data frame with plate_barcode and read_time,
#'   from parse_reader_dir(); used to resolve ambiguous dates
#' @param annotations optional parsed config/annotations.yml
#' @param registry optional model registry, for identity validation
#' @return list(runs, corrections)
parse_run_sheet <- function(path = "data/raw/run_sheet.csv",
                            plate_reads = NULL,
                            annotations = NULL,
                            registry = NULL) {
  if (!file.exists(path)) stop("Run sheet not found: ", path, call. = FALSE)

  raw <- utils::read.csv(path, stringsAsFactors = FALSE, check.names = FALSE,
                         colClasses = "character")
  needed <- c("Plate Barcode", "Model", "Layout", "Seeded", "Treated", "Read",
              "Operator")
  missing <- setdiff(needed, names(raw))
  if (length(missing) > 0) {
    stop(path, ": missing column(s) ", paste(missing, collapse = ", "),
         call. = FALSE)
  }
  # Kept untrimmed so that whitespace fixes are reported too. Comparing
  # against the trimmed value would hide them: "MC384-10237 " has a trailing
  # space and is otherwise canonical, so trimming first would make that
  # correction invisible, and the brief counts silent fixes against us.
  as_written <- raw
  raw[] <- lapply(raw, trimws)

  corrections <- new_corrections()

  # --- Identifiers ---
  barcode <- canonicalize_plate_barcode(raw[["Plate Barcode"]])
  model   <- canonicalize_model_id(raw[["Model"]])
  layout  <- canonicalize_layout_id(raw[["Layout"]])

  for (i in seq_len(nrow(raw))) {
    for (fld in list(
      list(name = "plate_barcode", from = as_written[["Plate Barcode"]][i], to = barcode[i]),
      list(name = "model_id",      from = as_written[["Model"]][i],         to = model[i]),
      list(name = "layout_id",     from = as_written[["Layout"]][i],        to = layout[i])
    )) {
      if (!identical(fld$from, fld$to)) {
        corrections <- add_correction(
          corrections, "plate_run", barcode[i], fld$name, fld$from, fld$to,
          "identifier_canonicalized",
          "Format only: case, separators, whitespace and zero-padding"
        )
      }
    }
  }

  dup_barcode <- barcode[duplicated(barcode)]
  if (length(dup_barcode) > 0) {
    stop(path, ": duplicate plate barcode(s) after canonicalization: ",
         paste(unique(dup_barcode), collapse = ", "), call. = FALSE)
  }

  # --- Dates ---
  reader_dates <- stats::setNames(rep(as.Date(NA), length(barcode)), barcode)
  if (!is.null(plate_reads) && nrow(plate_reads) > 0) {
    by_plate <- split(as.Date(plate_reads$read_time), plate_reads$plate_barcode)
    for (bc in names(by_plate)) {
      if (bc %in% names(reader_dates)) {
        # A re-read plate has two reads; both fall on the same calendar day
        # here, so any of them settles the format. Insisting on one would make
        # date resolution depend on deduplication, which needs QC metrics.
        reader_dates[[bc]] <- unique(by_plate[[bc]])[1]
      }
    }
  }

  date_values <- as.matrix(raw[, unname(RUN_SHEET_DATE_COLUMNS), drop = FALSE])
  resolved <- vector("list", nrow(raw))
  for (i in seq_len(nrow(raw))) {
    resolved[[i]] <- resolve_row_dates(
      date_values[i, ],
      reader_read_date = reader_dates[[barcode[i]]],
      context = paste0(path, ", plate ", barcode[i])
    )
    if (resolved[[i]]$format != "iso") {
      corrections <- add_correction(
        corrections, "plate_run", barcode[i], "dates",
        paste(date_values[i, ], collapse = " | "),
        paste(format(resolved[[i]]$dates), collapse = " | "),
        paste0("date_format_", resolved[[i]]$format),
        resolved[[i]]$evidence
      )
    }
  }

  dates <- do.call(rbind, lapply(resolved, function(r) {
    stats::setNames(as.data.frame(as.list(r$dates)),
                    names(RUN_SHEET_DATE_COLUMNS))
  }))

  runs <- data.frame(
    plate_barcode = barcode,
    model_id      = model,
    layout_id     = layout,
    dates,
    operator      = raw[["Operator"]],
    comments      = if ("Comments" %in% names(raw)) raw[["Comments"]]
                    else NA_character_,
    date_format   = vapply(resolved, `[[`, character(1), "format"),
    stringsAsFactors = FALSE
  )

  # --- Hand-transcribed corrections (D5, D14) ---
  if (!is.null(annotations) && length(annotations$run_sheet_corrections) > 0) {
    for (fix in annotations$run_sheet_corrections) {
      row <- which(runs$plate_barcode == fix$plate_barcode)
      if (length(row) != 1) {
        stop("annotations.yml: correction names plate ", fix$plate_barcode,
             " which matches ", length(row), " run sheet rows", call. = FALSE)
      }
      current <- runs[[fix$field]][row]
      # Refuse to apply a correction whose starting value has changed: the
      # evidence was gathered against a specific value, and if the sheet has
      # since been edited the inference may no longer hold.
      if (!identical(current, fix$from)) {
        stop("annotations.yml: correction for ", fix$plate_barcode, " expects ",
             fix$field, " == '", fix$from, "' but found '", current, "'",
             call. = FALSE)
      }
      runs[[fix$field]][row] <- fix$to
      corrections <- add_correction(
        corrections, "plate_run", fix$plate_barcode, fix$field,
        fix$from, fix$to, fix$reason, fix$evidence
      )
    }
  }

  # --- Status ---
  discarded <- character(0)
  if (!is.null(annotations) && length(annotations$plate_conditions) > 0) {
    discarded <- vapply(annotations$plate_conditions, function(cond) {
      if (identical(cond$condition, "discarded_before_read")) cond$plate_barcode
      else NA_character_
    }, character(1))
    discarded <- stats::na.omit(discarded)
  }

  runs$status <- ifelse(
    runs$plate_barcode %in% discarded, "discarded",
    ifelse(is.na(runs$read_date), "not_read", "read")
  )

  # --- Validation ---
  # Identity, after formatting is settled. This check is what surfaced
  # ORG-OV-091 in the first place (D5).
  if (!is.null(registry)) {
    unknown <- setdiff(stats::na.omit(runs$model_id), registry$model_id)
    if (length(unknown) > 0) {
      stop(path, ": model ID(s) not in the registry: ",
           paste(unknown, collapse = ", "),
           ". Add a correction to config/annotations.yml with evidence, or ",
           "fix the registry -- this pipeline will not guess.", call. = FALSE)
    }
  }

  out_of_order <- which(
    (!is.na(runs$seeded_date) & !is.na(runs$treated_date) &
       runs$treated_date < runs$seeded_date) |
    (!is.na(runs$treated_date) & !is.na(runs$read_date) &
       runs$read_date < runs$treated_date)
  )
  if (length(out_of_order) > 0) {
    stop(path, ": plate(s) with dates out of order (seeded <= treated <= ",
         "read): ", paste(runs$plate_barcode[out_of_order], collapse = ", "),
         call. = FALSE)
  }

  list(runs = runs, corrections = corrections)
}

#' Read config/annotations.yml.
load_annotations <- function(path = "config/annotations.yml") {
  if (!file.exists(path)) {
    stop("Annotations file not found: ", path, call. = FALSE)
  }
  yaml::read_yaml(path)
}
