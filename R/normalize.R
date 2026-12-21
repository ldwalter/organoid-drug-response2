# Normalization of raw luminescence to percent viability.
#
#   viability% = 100 * (rlu - mean_kill) / (mean_vehicle - mean_kill)
#
# Vehicle controls define 100% and kill controls define 0% (DECISIONS.md D13).
# Media-only wells are recorded but not subtracted as background: they sit at
# about 800 RLU against a vehicle well's ~180,000, so subtracting them moves
# viability by well under a percentage point, and Layout A has no media-only
# wells at all, so using them would make the two layouts' numbers
# non-comparable.
#
# Two reference choices matter more than the formula:
#
#  1. Rows with a known spatial artefact are excluded from the plate-level
#     reference. On MC384-10234 row P is evaporated, and leaving its depressed
#     vehicle wells in the plate mean would drag the 100% reference down for
#     all fifteen healthy rows.
#
#  2. Those rows are then normalized against their own row's controls, which
#     works because the suppression is multiplicative -- row P's vehicle wells
#     sit at 0.671 of row O's and its kill controls at 0.657, so both ends of
#     the dynamic range scale by nearly the same factor (D3). Normalized this
#     way, row P reproduces row O's curve to about a percentage point across
#     the informative part. Normalized plate-wide it would plateau at 66-72%
#     instead of ~100%, overstating Emax and pulling IC50 low.

source(file.path(Sys.getenv("PROJECT_ROOT", unset = "."), "R", "qc.R"))

# Row-wise normalization needs enough controls in the row to mean anything.
# Layout A gives each row 2 vehicle and 2 kill wells; Layout B gives 1 of each
# because its controls are split by row half, so a single bad control well
# would corrupt the whole row -- exactly the fault seen at MC384-10237 H24.
# Below this, a flagged row keeps the plate-level reference and says so.
MIN_ROW_CONTROLS <- 2

#' Normalize one plate read to percent viability.
#'
#' @param wells one read's wells, joined to a layout
#' @param artefact_rows rows to normalize against themselves, e.g. "P"
#' @return the wells with viability_pct and norm_basis columns
normalize_read <- function(wells, artefact_rows = character(0), context = "") {
  plate_cs <- control_summary(wells, exclude_rows = artefact_rows)

  if (!is.finite(plate_cs$neg_mean) || !is.finite(plate_cs$pos_mean)) {
    stop(context, ": no usable control wells to normalize against",
         call. = FALSE)
  }
  plate_window <- plate_cs$neg_mean - plate_cs$pos_mean
  if (plate_window <= 0) {
    stop(context, ": vehicle controls do not read above kill controls ",
         "(window ", signif(plate_window, 3), "); refusing to normalize",
         call. = FALSE)
  }

  wells$viability_pct <- 100 * (wells$rlu - plate_cs$pos_mean) / plate_window
  wells$norm_basis <- "plate"

  # Flagged rows, where the row's own controls are the better reference.
  for (row_letter in artefact_rows) {
    in_row <- wells$well_row == row_letter
    if (!any(in_row)) next

    row_cs <- control_summary(wells[in_row, ])
    row_window <- row_cs$neg_mean - row_cs$pos_mean

    usable <- row_cs$neg_n >= MIN_ROW_CONTROLS &&
      row_cs$pos_n >= MIN_ROW_CONTROLS &&
      is.finite(row_window) && row_window > 0

    if (usable) {
      wells$viability_pct[in_row] <-
        100 * (wells$rlu[in_row] - row_cs$pos_mean) / row_window
      wells$norm_basis[in_row] <- "row"
    } else {
      # Said out loud rather than silently falling back: the row is known to
      # be compromised and is now being normalized against a reference that
      # does not account for it.
      wells$norm_basis[in_row] <- "plate_row_controls_insufficient"
      warning(context, ", row ", row_letter,
              ": flagged for row-wise normalization but has only ",
              row_cs$neg_n, " vehicle and ", row_cs$pos_n,
              " kill control well(s); kept the plate reference",
              call. = FALSE)
    }
  }

  # Media-only wells contain no cells, so a viability for them is meaningless.
  media <- wells$well_type == "media_only"
  wells$viability_pct[media] <- NA_real_
  wells$norm_basis[media] <- NA_character_

  wells
}

#' Normalize every read in a batch.
#'
#' @param wells all reads' wells, joined to layouts
#' @param artefact_rows named list: plate barcode -> affected rows
normalize_all <- function(wells, artefact_rows = list()) {
  keys <- unique(wells[, c("plate_barcode", "read_time")])
  out <- vector("list", nrow(keys))

  for (i in seq_len(nrow(keys))) {
    bc <- keys$plate_barcode[i]
    rt <- keys$read_time[i]
    one <- wells[wells$plate_barcode == bc & wells$read_time == rt, ]

    out[[i]] <- normalize_read(
      one,
      artefact_rows = if (!is.null(artefact_rows[[bc]])) artefact_rows[[bc]]
                      else character(0),
      context = paste0("plate ", bc, " read ", format(rt))
    )
  }
  do.call(rbind, out)
}

#' Per-read summary of how normalization was anchored.
#'
#' Exposed so the reference a result rests on is visible, rather than being
#' recoverable only by re-reading the code.
normalization_summary <- function(wells) {
  keys <- unique(wells[, c("plate_barcode", "read_time")])
  out <- vector("list", nrow(keys))

  for (i in seq_len(nrow(keys))) {
    one <- wells[wells$plate_barcode == keys$plate_barcode[i] &
                   wells$read_time == keys$read_time[i], ]
    row_based <- one[!is.na(one$norm_basis) & one$norm_basis == "row", ]

    out[[i]] <- data.frame(
      plate_barcode   = keys$plate_barcode[i],
      read_time       = keys$read_time[i],
      wells_plate_basis = sum(one$norm_basis == "plate", na.rm = TRUE),
      wells_row_basis   = nrow(row_based),
      rows_row_basis    = paste(sort(unique(row_based$well_row)), collapse = ","),
      vehicle_pct_mean  = mean(one$viability_pct[one$well_type == "vehicle"],
                               na.rm = TRUE),
      kill_pct_mean     = mean(one$viability_pct[one$well_type == "positive_control"],
                               na.rm = TRUE),
      stringsAsFactors = FALSE
    )
  }
  do.call(rbind, out)
}
