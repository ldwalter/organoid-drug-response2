# Tests for plate orientation detection and the layout join.
#
# Orientation is the highest-consequence silent failure in the pipeline: get
# it wrong and every well on the plate is attributed to the wrong compound and
# concentration, while the plate's controls, QC and curve shapes all still
# look plausible.

source_r("orient.R")
source_r("parse_reader.R")
source_r("parse_layouts.R")
source_r("parse_runsheet.R")

# --- Synthetic plates -------------------------------------------------------
# Built here rather than read from the packet so the expected orientation is
# known by construction rather than by trusting the detector.

#' Layout A control geometry: vehicle in columns 1-2, kill control in 23-24.
fake_layout_a <- function() {
  grid <- expand.grid(well_row = LETTERS[1:16], well_col = 1:24,
                      stringsAsFactors = FALSE)
  grid$well_type <- ifelse(grid$well_col <= 2, "vehicle",
                    ifelse(grid$well_col >= 23, "positive_control", "treatment"))
  grid$compound <- ifelse(grid$well_type == "vehicle", "DMSO",
                   ifelse(grid$well_type == "positive_control",
                          "Staurosporine", "Trametinib"))
  grid$conc_raw <- 1; grid$unit_raw <- "uM"; grid$conc_um <- 1
  grid$block <- 1L; grid$dose_rank <- 1L; grid$dilution <- 3
  grid$layout_id <- "LAYOUT-A"
  grid
}

#' Layout B control geometry: controls split between columns 1 and 24 by row
#' half, which is what makes it rotation-symmetric.
fake_layout_b <- function() {
  grid <- expand.grid(well_row = LETTERS[1:16], well_col = 1:24,
                      stringsAsFactors = FALSE)
  top <- match(grid$well_row, LETTERS) <= 8
  grid$well_type <- "treatment"
  grid$well_type[grid$well_col == 1 & top] <- "vehicle"
  grid$well_type[grid$well_col == 1 & !top] <- "positive_control"
  grid$well_type[grid$well_col == 24 & top] <- "positive_control"
  grid$well_type[grid$well_col == 24 & !top] <- "vehicle"
  grid$compound <- "Trametinib"
  grid$conc_raw <- 1; grid$unit_raw <- "uM"; grid$conc_um <- 1
  grid$block <- 1L; grid$dose_rank <- 1L; grid$dilution <- 3
  grid$layout_id <- "LAYOUT-B"
  grid
}

#' Signal consistent with a layout, optionally written rotated.
fake_read <- function(layout, rotated = FALSE, vehicle = 200000, kill = 5000) {
  signal <- ifelse(layout$well_type == "vehicle", vehicle,
            ifelse(layout$well_type == "positive_control", kill, 100000))

  pos <- if (rotated) {
    rotate_180(layout$well_row, layout$well_col)
  } else {
    data.frame(well_row = layout$well_row, well_col = layout$well_col,
               stringsAsFactors = FALSE)
  }
  data.frame(well_row = pos$well_row, well_col = pos$well_col,
             rlu = signal, token = NA_character_, stringsAsFactors = FALSE)
}

# --- Coordinate mapping ------------------------------------------------------

test_that("a 180-degree rotation maps opposite corners onto each other", {
  got <- rotate_180(c("A", "P", "H", "I"), c(1L, 24L, 12L, 13L))
  expect_equal(got$well_row, c("P", "A", "I", "H"))
  expect_equal(got$well_col, c(24L, 1L, 13L, 12L))
})

test_that("rotating twice returns the original well", {
  grid <- expand.grid(well_row = LETTERS[1:16], well_col = 1:24,
                      stringsAsFactors = FALSE)
  once <- rotate_180(grid$well_row, grid$well_col)
  twice <- rotate_180(once$well_row, once$well_col)

  expect_equal(twice$well_row, grid$well_row)
  expect_equal(twice$well_col, as.integer(grid$well_col))
})

test_that("an unknown plate row is an error", {
  expect_error(rotate_180("Q", 1), "Unknown plate row")
})

# --- Detection on constructed plates -----------------------------------------

test_that("an upright Layout A plate is detected as upright", {
  lay <- fake_layout_a()
  got <- detect_orientation(fake_read(lay, rotated = FALSE), lay)

  expect_equal(got$orientation, "identity")
  expect_true(got$verifiable)
  expect_gt(got$ratio_identity, got$ratio_rot180)
})

test_that("a rotated Layout A plate is detected as rotated", {
  lay <- fake_layout_a()
  got <- detect_orientation(fake_read(lay, rotated = TRUE), lay)

  expect_equal(got$orientation, "rot180")
  expect_true(got$verifiable)
  expect_gt(got$ratio_rot180, got$ratio_identity)
})

test_that("Layout B's balanced controls make orientation undetectable", {
  # The design that makes Layout B good at exposing edge effects is exactly
  # symmetric under rotation: vehicle wells map onto vehicle wells. Both
  # orientations therefore score identically and the plate is reported as
  # taken-as-read rather than decided by a tie-break.
  lay <- fake_layout_b()
  got <- detect_orientation(fake_read(lay, rotated = FALSE), lay)

  expect_false(got$verifiable)
  expect_equal(got$orientation, "identity")
  expect_equal(got$ratio_identity, got$ratio_rot180)
  expect_match(got$evidence, "symmetric")
})

test_that("a genuinely rotated Layout B plate is NOT detected", {
  # Documented as a limitation rather than fixed: nothing in the control
  # geometry distinguishes the two cases. A test asserts the blind spot so it
  # cannot be mistaken for working detection.
  lay <- fake_layout_b()
  got <- detect_orientation(fake_read(lay, rotated = TRUE), lay)

  expect_false(got$verifiable)
  expect_equal(got$orientation, "identity")   # wrong, and knowably so
})

test_that("a plate whose controls have failed is refused, not oriented", {
  lay <- fake_layout_a()
  # Vehicle and kill controls indistinguishable: no credible ratio either way.
  flat <- fake_read(lay, vehicle = 5000, kill = 5000)
  expect_error(detect_orientation(flat, lay, "flat plate"),
               "neither orientation gives a credible control ratio")
})

test_that("orientation needs a complete plate", {
  lay <- fake_layout_a()
  short <- fake_read(lay)[1:100, ]
  expect_error(detect_orientation(short, lay, "short"), "needs a full plate")
})

# --- Join --------------------------------------------------------------------

test_that("joining upright keeps every well where the reader put it", {
  lay <- fake_layout_a()
  wells <- fake_read(lay)
  got <- join_wells_to_layout(wells, lay, "identity")

  expect_equal(nrow(got), 384)
  expect_true(all(got$well == got$reader_well))
  expect_false(any(is.na(got$well_type)))
})

test_that("joining a rotated plate moves wells and keeps the reader position", {
  lay <- fake_layout_a()
  wells <- fake_read(lay, rotated = TRUE)
  got <- join_wells_to_layout(wells, lay, "rot180")

  expect_equal(nrow(got), 384)
  # The reader position is retained so a value can still be traced to the
  # raw file even though its well label has changed.
  expect_true("reader_well" %in% names(got))
  expect_equal(got$well[got$reader_well == "A1"], "P24")

  # Having corrected the rotation, the controls must land on control wells.
  expect_true(all(got$well_type[got$well_col <= 2] == "vehicle"))
  expect_true(all(got$rlu[got$well_col <= 2] == 200000))
})

# --- The real batch ----------------------------------------------------------

real_batch <- local({
  cache <- NULL
  function() {
    if (is.null(cache)) {
      reader <- parse_reader_dir(project_root("data", "raw", "reader_exports"))
      lay <- parse_layouts(project_root("data", "raw", "plate_layouts.xlsx"),
                           load_compound_aliases(
                             project_root("config", "compound_aliases.csv")))
      ann <- load_annotations(project_root("config", "annotations.yml"))
      runs <- parse_run_sheet(
        project_root("data", "raw", "run_sheet.csv"),
        plate_reads = reader$plates, annotations = ann,
        registry = parse_model_registry(
          project_root("data", "raw", "model_registry.csv"))
      )$runs
      cache <<- orient_and_join(reader$wells, runs, lay$wells,
                                orientation_overrides_from_annotations(ann))
    }
    cache
  }
})

skip_unless_packet <- function() {
  skip_if_not(file.exists(project_root("data", "raw", "run_sheet.csv")),
              "packet not mounted")
}

test_that("MC384-10235 is detected as rotated from the data alone", {
  skip_unless_packet()
  o <- real_batch()$orientations
  one <- o[o$plate_barcode == "MC384-10235", ]

  expect_equal(one$orientation, "rot180")
  expect_true(one$verifiable)
  # Detection stands on its own; the bench note only agrees with it.
  expect_equal(one$source, "detected_and_confirmed_by_note")
  expect_gt(one$ratio_rot180, 30)
  expect_lt(one$ratio_identity, 1)
})

test_that("the other Layout A plates are upright", {
  skip_unless_packet()
  o <- real_batch()$orientations
  upright <- o[o$plate_barcode %in% c("MC384-10233", "MC384-10234"), ]

  expect_true(all(upright$orientation == "identity"))
  expect_true(all(upright$verifiable))
  expect_true(all(upright$ratio_identity > 30))
})

test_that("every Layout B read is flagged as unverifiable", {
  skip_unless_packet()
  o <- real_batch()$orientations
  b <- o[o$layout_id == "LAYOUT-B", ]

  expect_equal(nrow(b), 4)
  expect_false(any(b$verifiable))
  expect_equal(b$ratio_identity, b$ratio_rot180)
})

test_that("correcting 10235 puts its controls back where the layout expects", {
  skip_unless_packet()
  w <- real_batch()$wells
  p <- w[w$plate_barcode == "MC384-10235", ]

  # Reader position A1 is physically P24, a kill-control well in Layout A.
  a1 <- p[p$reader_well == "A1", ]
  expect_equal(a1$well, "P24")
  expect_equal(a1$well_type, "positive_control")

  # After correction, vehicle wells read high and kill controls read low --
  # the reverse of how the raw file looks.
  expect_gt(mean(p$rlu[p$well_type == "vehicle"]), 200000)
  expect_lt(mean(p$rlu[p$well_type == "positive_control"]), 10000)
})

test_that("the top trametinib dose on 10235 lands on its lowest signal", {
  skip_unless_packet()
  w <- real_batch()$wells
  p <- w[w$plate_barcode == "MC384-10235" & !is.na(w$compound) &
           w$compound == "Trametinib" & w$well_row == "A", ]

  top <- p[p$dose_rank == 1, ]
  bottom <- p[p$dose_rank == 10, ]
  # ORG-CR-031 responds only partially to trametinib in this batch, so this
  # is a modest difference rather than a dramatic one -- but it must have the
  # right sign, which it would not under the uncorrected orientation.
  expect_lt(mean(top$rlu), mean(bottom$rlu))
})

test_that("the join preserves every well of every read", {
  skip_unless_packet()
  got <- real_batch()
  expect_equal(nrow(got$wells), 7 * 384)
  expect_false(any(is.na(got$wells$well_type)))
  expect_equal(nrow(got$orientations), 7)

  # Each read still has 384 distinct wells after being moved around.
  per_read <- table(paste(got$wells$plate_barcode, got$wells$read_time))
  expect_true(all(per_read == 384))
})

# --- Overrides ----------------------------------------------------------------

test_that("a note cannot override a confident measurement that contradicts it", {
  lay <- fake_layout_a()
  wells <- fake_read(lay, rotated = FALSE)
  wells$plate_barcode <- "MC384-99999"
  wells$read_time <- as.POSIXct("2026-11-06 14:00:00", tz = "UTC")

  runs <- data.frame(plate_barcode = "MC384-99999", layout_id = "LAYOUT-A",
                     stringsAsFactors = FALSE)

  # Allowing prose to overrule a clear signal would defeat the point of
  # detecting from the data.
  expect_error(
    orient_and_join(wells, runs, lay, c("MC384-99999" = "rot180")),
    "bench note says orientation"
  )
})

test_that("a note does apply where detection is blind", {
  lay <- fake_layout_b()
  wells <- fake_read(lay, rotated = TRUE)
  wells$plate_barcode <- "MC384-99999"
  wells$read_time <- as.POSIXct("2026-11-06 14:00:00", tz = "UTC")

  runs <- data.frame(plate_barcode = "MC384-99999", layout_id = "LAYOUT-B",
                     stringsAsFactors = FALSE)

  got <- orient_and_join(wells, runs, lay, c("MC384-99999" = "rot180"))
  expect_equal(got$orientations$orientation, "rot180")
  expect_equal(got$orientations$source, "annotation")
  expect_false(got$orientations$verifiable)
})

test_that("the annotations yield exactly one orientation override", {
  ann <- load_annotations(project_root("config", "annotations.yml"))
  ov <- orientation_overrides_from_annotations(ann)

  expect_equal(length(ov), 1)
  expect_equal(names(ov), "MC384-10235")
  expect_equal(unname(ov), "rot180")
})
