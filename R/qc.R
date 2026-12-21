# Plate-level quality control, and resolution of plates read more than once.
#
# Z' (Zhang's Z-prime factor) measures how cleanly a plate's vehicle controls
# separate from its kill controls, relative to their scatter:
#
#   Z' = 1 - 3 * (sd_vehicle + sd_kill) / |mean_vehicle - mean_kill|
#
# 1.0 is a perfect assay; >= 0.5 is the field's usual threshold for a usable
# screening plate; <= 0 means the control populations overlap so badly that
# the plate cannot distinguish a live well from a dead one.
#
# Standard deviations are the sample estimator (n-1), R's sd() default.

QC_Z_PRIME_MIN <- 0.5

# Minimum control wells per class before Z' means anything. Layout A gives 32
# of each per plate and Layout B gives 16, so this only bites if wells have
# been excluded.
QC_MIN_CONTROL_WELLS <- 6

#' Summarize one plate read's control wells.
#'
#' @param wells one read's wells, joined to a layout (needs well_type, rlu,
#'   well_row)
#' @param exclude_rows plate rows to leave out, e.g. an evaporated row
control_summary <- function(wells, exclude_rows = character(0)) {
  usable <- wells[!is.na(wells$rlu) & !(wells$well_row %in% exclude_rows), ]

  neg <- usable$rlu[usable$well_type == "vehicle"]
  pos <- usable$rlu[usable$well_type == "positive_control"]

  list(
    neg_mean = if (length(neg)) mean(neg) else NA_real_,
    neg_sd   = if (length(neg) > 1) stats::sd(neg) else NA_real_,
    neg_n    = length(neg),
    pos_mean = if (length(pos)) mean(pos) else NA_real_,
    pos_sd   = if (length(pos) > 1) stats::sd(pos) else NA_real_,
    pos_n    = length(pos)
  )
}

#' Z-prime factor from control summary statistics.
z_prime <- function(neg_mean, neg_sd, pos_mean, pos_sd) {
  window <- abs(neg_mean - pos_mean)
  if (!is.finite(window) || window == 0) return(NA_real_)
  1 - 3 * (neg_sd + pos_sd) / window
}

#' QC metrics and verdict for one plate read.
#'
#' @details Control wells from rows with a known spatial artefact are **not**
#'   excluded here, even though they are excluded from the normalization
#'   reference. The two serve different purposes: QC reports what the plate
#'   actually delivered, and a depressed row genuinely did add variance, so
#'   hiding it would flatter the plate. Normalization asks a different
#'   question -- which wells define 100% viability for everything else -- and
#'   there a contaminated reference biases every result. See D3.
plate_qc <- function(wells, context = "") {
  cs <- control_summary(wells)

  z <- z_prime(cs$neg_mean, cs$neg_sd, cs$pos_mean, cs$pos_sd)
  enough <- cs$neg_n >= QC_MIN_CONTROL_WELLS && cs$pos_n >= QC_MIN_CONTROL_WELLS

  reason <- if (!enough) {
    sprintf("too few control wells (%d vehicle, %d kill)", cs$neg_n, cs$pos_n)
  } else if (is.na(z)) {
    "control window is zero or undefined"
  } else if (z < QC_Z_PRIME_MIN) {
    sprintf("Z' %.3f below %.2f", z, QC_Z_PRIME_MIN)
  } else {
    NA_character_
  }

  data.frame(
    z_prime       = z,
    qc_pass       = enough && !is.na(z) && z >= QC_Z_PRIME_MIN,
    qc_reason     = reason,
    neg_mean      = cs$neg_mean,
    neg_cv        = if (is.na(cs$neg_sd)) NA_real_ else cs$neg_sd / cs$neg_mean,
    neg_n         = cs$neg_n,
    pos_mean      = cs$pos_mean,
    pos_cv        = if (is.na(cs$pos_sd)) NA_real_ else cs$pos_sd / cs$pos_mean,
    pos_n         = cs$pos_n,
    signal_window = cs$neg_mean / cs$pos_mean,
    wells_excluded = sum(is.na(wells$rlu)),
    stringsAsFactors = FALSE
  )
}

#' QC every read in a batch.
qc_all_reads <- function(wells) {
  keys <- unique(wells[, c("plate_barcode", "read_time")])
  out <- vector("list", nrow(keys))

  for (i in seq_len(nrow(keys))) {
    one <- wells[wells$plate_barcode == keys$plate_barcode[i] &
                   wells$read_time == keys$read_time[i], ]
    out[[i]] <- cbind(
      data.frame(plate_barcode = keys$plate_barcode[i],
                 read_time = keys$read_time[i],
                 stringsAsFactors = FALSE),
      plate_qc(one, context = paste(keys$plate_barcode[i], keys$read_time[i]))
    )
  }
  do.call(rbind, out)
}

#' Decide which read to use when a plate was read more than once.
#'
#' @details Highest Z' wins. Z' reads the plate's own control wells, so it
#'   needs no bench note and generalizes to a re-read nobody wrote down --
#'   whereas latest-read-wins is only correct when the re-read happened
#'   *because* the first was disowned. Both rules pick the same read here.
#'
#'   The cost, recorded in D2: selecting on Z' conditions the QC verdict on
#'   the outcome, so "passed QC" is weaker evidence for a re-read plate than
#'   for a single-read one. Superseded reads are kept in the database rather
#'   than dropped, partly for that reason. Ties fall back to the later read.
#'
#' @return qc with `superseded` and `superseded_reason` columns added
resolve_duplicate_reads <- function(qc) {
  qc$superseded <- FALSE
  qc$superseded_reason <- NA_character_

  for (bc in unique(qc$plate_barcode)) {
    rows <- which(qc$plate_barcode == bc)
    if (length(rows) < 2) next

    z <- qc$z_prime[rows]
    z[is.na(z)] <- -Inf
    # Ties go to the later read: a plate re-read with no QC difference was
    # most likely re-read because the first was disowned. Sorting read_time
    # ascending here would quietly do the opposite.
    best <- rows[order(-z, -as.numeric(qc$read_time[rows]))][1]

    losers <- setdiff(rows, best)
    qc$superseded[losers] <- TRUE
    qc$superseded_reason[losers] <- sprintf(
      "plate read %d times; kept the read at %s with Z' %.3f against %.3f here",
      length(rows), format(qc$read_time[best]), qc$z_prime[best],
      qc$z_prime[losers][1]
    )
  }
  qc
}

#' Spatial-artefact rows transcribed from the bench notes, by plate.
#'
#' Until a detector exists (DECISIONS.md "If I had more time", item 3), these
#' come from config/annotations.yml rather than from the data.
artefact_rows_from_annotations <- function(annotations) {
  conds <- annotations$plate_conditions
  if (length(conds) == 0) return(list())

  with_rows <- Filter(function(c) length(c$affected_rows) > 0, conds)
  if (length(with_rows) == 0) return(list())

  stats::setNames(
    lapply(with_rows, function(c) as.character(c$affected_rows)),
    vapply(with_rows, `[[`, character(1), "plate_barcode")
  )
}
