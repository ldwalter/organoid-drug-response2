# Plate orientation, and the join from reader wells to layout wells.
#
# A plate can go into the reader rotated 180 degrees. When it does, the value
# the reader reports at position A1 is physically well P24, so every well is
# mis-assigned and every dose-response curve for that plate is wrong. One
# plate in this batch (MC384-10235) was read that way.
#
# Orientation is detected from the data rather than from the bench note
# (DECISIONS.md A3): the note exists this time, but the next rotated plate may
# have no note, and detection generalizes where transcription does not. The
# note is recorded as corroborating evidence in config/annotations.yml.
#
# The test is the control geometry. Every layout places vehicle wells and kill
# controls in known columns, and vehicle signal must be far above kill-control
# signal. Assigning the layout under the wrong orientation swaps them, so the
# vehicle:control ratio inverts. That is a large, unambiguous effect -- about
# 40x the right way round against about 0.02 the wrong way on these plates --
# and it does not depend on any treatment well responding, which matters
# because a plate of entirely inactive compounds must still orient correctly.
#
# IMPORTANT LIMITATION, found by running this on the real batch:
#
# The test only works for Layout A. Layout B splits its controls between
# columns 1 and 24 by row half -- vehicle in 1A-1H and 24I-24P, kill control
# in 1I-1P and 24A-24H -- which is exactly symmetric under a 180-degree
# rotation. Vehicle wells map onto vehicle wells, so both orientations give an
# identical ratio (41.1 against 41.1 on MC384-10236) and the control geometry
# carries no orientation information at all. Its media-only columns 12-13 are
# symmetric too.
#
# So the balanced control design that makes Layout B good at exposing edge
# effects also makes a rotated Layout B plate undetectable here. Rather than
# let which.max break the tie silently, a symmetric layout is reported as
# orientation unverified: the plate is taken as read, and the pipeline says
# so. A rotated Layout B plate would be caught only by a bench note. This is
# worth telling the lab, because it is fixable in the layout -- moving a
# single control well, or marking one corner, would break the symmetry.

PLATE_ROWS_16 <- LETTERS[1:16]

# The correct orientation must show vehicle signal at least this many times
# the kill-control signal. Set well below what a working assay gives (the
# plates here run 25-45x) but far above the inverted case, so the decision is
# not sitting near a boundary.
ORIENTATION_MIN_RATIO <- 3

# Two orientations whose control ratios differ by less than this fraction are
# treated as indistinguishable. Layout B's are exactly equal; the tolerance is
# there so a layout that is almost symmetric is not decided by rounding.
ORIENTATION_TIE_TOLERANCE <- 0.02

#' Map reader positions to physical wells under a 180-degree rotation.
#'
#' Row A becomes P, column 1 becomes 24. Self-inverse, which is why the same
#' function both detects and corrects.
rotate_180 <- function(well_row, well_col) {
  idx <- match(well_row, PLATE_ROWS_16)
  if (anyNA(idx)) {
    stop("Unknown plate row(s): ",
         paste(unique(well_row[is.na(idx)]), collapse = ", "), call. = FALSE)
  }
  data.frame(
    well_row = PLATE_ROWS_16[17L - idx],
    well_col = 25L - as.integer(well_col),
    stringsAsFactors = FALSE
  )
}

#' Physical well coordinates for a given orientation.
#'
#' @param orientation "identity" or "rot180"
physical_coords <- function(well_row, well_col, orientation) {
  switch(orientation,
    identity = data.frame(well_row = well_row,
                          well_col = as.integer(well_col),
                          stringsAsFactors = FALSE),
    rot180   = rotate_180(well_row, well_col),
    stop("Unknown orientation: '", orientation, "'", call. = FALSE)
  )
}

#' Vehicle-to-kill-control signal ratio under one orientation.
.control_ratio <- function(wells, layout_wells, orientation) {
  phys <- physical_coords(wells$well_row, wells$well_col, orientation)
  joined <- merge(
    data.frame(well_row = phys$well_row, well_col = phys$well_col,
               rlu = wells$rlu, stringsAsFactors = FALSE),
    layout_wells[, c("well_row", "well_col", "well_type")],
    by = c("well_row", "well_col")
  )

  neg <- mean(joined$rlu[joined$well_type == "vehicle"], na.rm = TRUE)
  pos <- mean(joined$rlu[joined$well_type == "positive_control"], na.rm = TRUE)

  if (!is.finite(neg) || !is.finite(pos) || pos <= 0) return(NA_real_)
  neg / pos
}

#' Work out which way round a plate was read.
#'
#' @param wells one read's wells: well_row, well_col, rlu
#' @param layout_wells that plate's layout: well_row, well_col, well_type
#' @return list(orientation, ratio_identity, ratio_rot180, evidence)
detect_orientation <- function(wells, layout_wells, context = "") {
  if (nrow(wells) != 384) {
    stop(context, ": orientation needs a full plate, got ", nrow(wells),
         " wells", call. = FALSE)
  }

  ratios <- c(
    identity = .control_ratio(wells, layout_wells, "identity"),
    rot180   = .control_ratio(wells, layout_wells, "rot180")
  )

  if (all(is.na(ratios))) {
    stop(context, ": no usable control wells, cannot determine orientation",
         call. = FALSE)
  }

  best <- names(ratios)[which.max(ratios)]

  # Refuse rather than guess when neither orientation looks like a working
  # assay. A plate whose controls have failed completely should be dealt with
  # as a QC problem, not silently assigned an orientation.
  if (!is.finite(ratios[[best]]) || ratios[[best]] < ORIENTATION_MIN_RATIO) {
    stop(context, ": neither orientation gives a credible control ratio ",
         "(identity ", signif(ratios[["identity"]], 3), ", rot180 ",
         signif(ratios[["rot180"]], 3), "; need at least ",
         ORIENTATION_MIN_RATIO, "). Controls may have failed.", call. = FALSE)
  }

  # A rotation-symmetric control layout gives the same ratio either way, so
  # which.max would be picking arbitrarily. Say so instead.
  spread <- abs(ratios[["identity"]] - ratios[["rot180"]]) /
    max(ratios, na.rm = TRUE)
  verifiable <- !is.na(spread) && spread > ORIENTATION_TIE_TOLERANCE

  if (!verifiable) {
    return(list(
      orientation    = "identity",
      verifiable     = FALSE,
      ratio_identity = unname(ratios[["identity"]]),
      ratio_rot180   = unname(ratios[["rot180"]]),
      evidence = sprintf(
        paste("control layout is symmetric under 180-degree rotation",
              "(ratio %.1f either way): orientation cannot be determined",
              "from controls; taken as read"),
        ratios[["identity"]]
      )
    ))
  }

  list(
    orientation    = best,
    verifiable     = TRUE,
    ratio_identity = unname(ratios[["identity"]]),
    ratio_rot180   = unname(ratios[["rot180"]]),
    evidence = sprintf(
      "vehicle:kill-control signal ratio %.1f as read, %.1f rotated 180",
      ratios[["identity"]], ratios[["rot180"]]
    )
  )
}

#' Orientation overrides transcribed from the bench notes.
#'
#' The only way a rotated plate on a symmetric layout can be corrected, since
#' the data cannot reveal it. Returns a named vector: barcode -> orientation.
orientation_overrides_from_annotations <- function(annotations) {
  conds <- annotations$plate_conditions
  if (length(conds) == 0) return(character(0))

  rotated <- Filter(function(c) identical(c$condition, "read_rotated_180"), conds)
  if (length(rotated) == 0) return(character(0))

  stats::setNames(
    rep("rot180", length(rotated)),
    vapply(rotated, `[[`, character(1), "plate_barcode")
  )
}

#' Join one read's wells to its layout, correcting orientation.
#'
#' @return the wells with physical coordinates and layout columns attached.
#'   reader_well keeps the position the instrument reported, so a rotated
#'   plate can still be traced back to the raw file.
join_wells_to_layout <- function(wells, layout_wells, orientation,
                                 context = "") {
  phys <- physical_coords(wells$well_row, wells$well_col, orientation)

  out <- wells
  out$reader_well <- paste0(wells$well_row, wells$well_col)
  out$well_row <- phys$well_row
  out$well_col <- phys$well_col
  out$well <- paste0(phys$well_row, phys$well_col)
  out$orientation <- orientation

  joined <- merge(
    out,
    layout_wells[, c("well_row", "well_col", "well_type", "compound",
                     "conc_raw", "unit_raw", "conc_um", "block", "dose_rank",
                     "dilution")],
    by = c("well_row", "well_col"),
    all.x = TRUE
  )

  unmatched <- sum(is.na(joined$well_type))
  if (unmatched > 0) {
    stop(context, ": ", unmatched,
         " well(s) did not match the layout after orientation", call. = FALSE)
  }
  if (nrow(joined) != nrow(wells)) {
    stop(context, ": join changed the well count from ", nrow(wells), " to ",
         nrow(joined), call. = FALSE)
  }

  joined[order(match(joined$well_row, PLATE_ROWS_16), joined$well_col), ]
}

#' Orient and join every read in a batch.
#'
#' @param wells_raw all reads' wells, with plate_barcode and read_time
#' @param runs plate_runs, giving each plate its layout
#' @param layout_wells all layouts' well definitions
#' @return list(wells, orientations)
orient_and_join <- function(wells_raw, runs, layout_wells,
                            overrides = character(0)) {
  keys <- unique(wells_raw[, c("plate_barcode", "read_time")])
  joined <- vector("list", nrow(keys))
  report <- vector("list", nrow(keys))

  for (i in seq_len(nrow(keys))) {
    bc <- keys$plate_barcode[i]
    rt <- keys$read_time[i]
    context <- paste0("plate ", bc, " read ", format(rt))

    layout_id <- runs$layout_id[runs$plate_barcode == bc]
    if (length(layout_id) != 1) {
      stop(context, ": matches ", length(layout_id), " run sheet rows",
           call. = FALSE)
    }
    lay <- layout_wells[layout_wells$layout_id == layout_id, ]
    if (nrow(lay) != 384) {
      stop(context, ": layout ", layout_id, " defines ", nrow(lay),
           " wells, expected 384", call. = FALSE)
    }

    one <- wells_raw[wells_raw$plate_barcode == bc & wells_raw$read_time == rt, ]
    det <- detect_orientation(one, lay, context)

    # A transcribed note only overrides detection where detection is blind.
    # Letting a note override a confident, contradicting measurement would
    # defeat the point of detecting from data at all (A3).
    source_used <- "detected"
    orientation <- det$orientation
    if (bc %in% names(overrides)) {
      if (!det$verifiable) {
        orientation <- overrides[[bc]]
        source_used <- "annotation"
      } else if (!identical(overrides[[bc]], det$orientation)) {
        stop(context, ": bench note says orientation '", overrides[[bc]],
             "' but the controls say '", det$orientation, "' (",
             det$evidence, "). Resolve before continuing.", call. = FALSE)
      } else {
        source_used <- "detected_and_confirmed_by_note"
      }
    }

    joined[[i]] <- join_wells_to_layout(one, lay, orientation, context)
    joined[[i]]$layout_id <- layout_id

    report[[i]] <- data.frame(
      plate_barcode  = bc,
      read_time      = rt,
      layout_id      = layout_id,
      orientation    = orientation,
      verifiable     = det$verifiable,
      source         = source_used,
      ratio_identity = det$ratio_identity,
      ratio_rot180   = det$ratio_rot180,
      evidence       = det$evidence,
      stringsAsFactors = FALSE
    )
  }

  list(
    wells = do.call(rbind, joined),
    orientations = do.call(rbind, report)
  )
}
