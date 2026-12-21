# Tests for plate QC and percent-viability normalization.
#
# The arithmetic is checked twice: once on constructed plates where the answer
# is known from the numbers put in, and once on the real batch where the
# expected values were computed by hand during exploration. Several tests
# below do their own arithmetic rather than comparing the pipeline to itself.

source_r("qc.R")
source_r("normalize.R")
source_r("orient.R")
source_r("parse_reader.R")
source_r("parse_layouts.R")
source_r("parse_runsheet.R")

#' A plate with controls at chosen levels and treatment wells at `treat`.
fake_plate <- function(vehicle, kill, treat = 100000, vehicle_sd = 0,
                       kill_sd = 0, seed = 1) {
  set.seed(seed)
  grid <- expand.grid(well_row = LETTERS[1:16], well_col = 1:24,
                      stringsAsFactors = FALSE)
  grid$well_type <- ifelse(grid$well_col <= 2, "vehicle",
                    ifelse(grid$well_col >= 23, "positive_control", "treatment"))
  grid$rlu <- ifelse(
    grid$well_type == "vehicle",
    vehicle + stats::rnorm(nrow(grid), 0, vehicle_sd),
    ifelse(grid$well_type == "positive_control",
           kill + stats::rnorm(nrow(grid), 0, kill_sd),
           treat)
  )
  grid$token <- NA_character_
  grid$well <- paste0(grid$well_row, grid$well_col)
  grid
}

# --- Z-prime arithmetic ------------------------------------------------------

test_that("z_prime matches the formula computed by hand", {
  # Z' = 1 - 3(sd_neg + sd_kill)/|mean_neg - mean_kill|
  #    = 1 - 3(1000 + 500)/(200000 - 5000)
  #    = 1 - 4500/195000 = 0.976923...
  expect_equal(z_prime(200000, 1000, 5000, 500), 1 - 4500 / 195000,
               tolerance = 1e-12)
  expect_equal(round(z_prime(200000, 1000, 5000, 500), 4), 0.9769)
})

test_that("noiseless controls give a perfect Z-prime", {
  expect_equal(z_prime(100, 0, 0, 0), 1)
})

test_that("control populations that overlap give Z-prime at or below zero", {
  # Scatter as large as the window itself: the assay cannot tell a live well
  # from a dead one.
  expect_lte(z_prime(100, 20, 0, 20), 0)
})

test_that("a zero control window gives NA rather than a division blow-up", {
  expect_true(is.na(z_prime(5000, 100, 5000, 100)))
})

test_that("standard deviations use the sample estimator", {
  p <- fake_plate(vehicle = 200000, kill = 5000, vehicle_sd = 5000, seed = 42)
  cs <- control_summary(p)
  neg <- p$rlu[p$well_type == "vehicle"]
  # R's sd() is the n-1 estimator; asserting it so the convention is pinned.
  expect_equal(cs$neg_sd, stats::sd(neg))
  expect_equal(cs$neg_n, 32)
})

# --- QC verdict --------------------------------------------------------------

test_that("a clean plate passes and a noisy one fails", {
  clean <- plate_qc(fake_plate(200000, 5000, vehicle_sd = 2000, kill_sd = 200))
  expect_true(clean$qc_pass)
  expect_gt(clean$z_prime, 0.5)
  expect_true(is.na(clean$qc_reason))

  noisy <- plate_qc(fake_plate(200000, 5000, vehicle_sd = 60000,
                               kill_sd = 2000, seed = 7))
  expect_false(noisy$qc_pass)
  expect_match(noisy$qc_reason, "below 0.5")
})

test_that("a plate with too few control wells fails with that reason", {
  p <- fake_plate(200000, 5000)
  p$rlu[p$well_type == "vehicle"][1:30] <- NA   # leave 2
  got <- plate_qc(p)

  expect_false(got$qc_pass)
  expect_match(got$qc_reason, "too few control wells")
})

test_that("QC reports control CVs and the signal window", {
  got <- plate_qc(fake_plate(200000, 5000, vehicle_sd = 20000, seed = 3))
  expect_equal(got$signal_window, 200000 / 5000, tolerance = 0.02)
  expect_gt(got$neg_cv, 0.05)
  expect_lt(got$neg_cv, 0.2)
})

# --- Duplicate reads ---------------------------------------------------------

test_that("the higher Z-prime read wins and the other is kept as superseded", {
  qc <- data.frame(
    plate_barcode = c("P1", "P1", "P2"),
    read_time = as.POSIXct(c("2026-11-07 10:17:05", "2026-11-07 10:50:14",
                             "2026-11-07 11:00:00"), tz = "UTC"),
    z_prime = c(0.10, 0.85, 0.70),
    stringsAsFactors = FALSE
  )
  got <- resolve_duplicate_reads(qc)

  expect_equal(got$superseded, c(TRUE, FALSE, FALSE))
  expect_match(got$superseded_reason[1], "kept the read at")
  # Superseded reads are kept, not dropped, so the discard stays auditable.
  expect_equal(nrow(got), 3)
})

test_that("a tie falls back to the later read", {
  qc <- data.frame(
    plate_barcode = c("P1", "P1"),
    read_time = as.POSIXct(c("2026-11-07 10:00:00", "2026-11-07 11:00:00"),
                           tz = "UTC"),
    z_prime = c(0.80, 0.80),
    stringsAsFactors = FALSE
  )
  got <- resolve_duplicate_reads(qc)
  expect_true(got$superseded[1])
  expect_false(got$superseded[2])
})

test_that("a read with no Z-prime never beats one that has it", {
  qc <- data.frame(
    plate_barcode = c("P1", "P1"),
    read_time = as.POSIXct(c("2026-11-07 10:00:00", "2026-11-07 11:00:00"),
                           tz = "UTC"),
    z_prime = c(0.40, NA_real_),
    stringsAsFactors = FALSE
  )
  got <- resolve_duplicate_reads(qc)
  expect_false(got$superseded[1])
  expect_true(got$superseded[2])
})

# --- Normalization -----------------------------------------------------------

test_that("controls normalize to their definitions", {
  got <- normalize_read(fake_plate(200000, 5000))
  # This is what the two anchors mean, so it must hold exactly.
  expect_equal(mean(got$viability_pct[got$well_type == "vehicle"]), 100)
  expect_equal(mean(got$viability_pct[got$well_type == "positive_control"]), 0)
})

test_that("a well halfway between the anchors reads 50 percent", {
  # vehicle 1000, kill 0, treatment 500 -> 100*(500-0)/(1000-0) = 50
  got <- normalize_read(fake_plate(vehicle = 1000, kill = 0, treat = 500))
  expect_equal(unique(got$viability_pct[got$well_type == "treatment"]), 50)
})

test_that("the kill-control floor is subtracted, not ignored", {
  # vehicle 200000, kill 5000, treatment 103000
  #   -> 100*(103000-5000)/(200000-5000) = 50.256...
  # Treating kill as 0 would give 51.5, so this distinguishes the two.
  got <- normalize_read(fake_plate(200000, 5000, treat = 103000))
  expect_equal(unique(got$viability_pct[got$well_type == "treatment"]),
               100 * 98000 / 195000, tolerance = 1e-10)
})

test_that("normalization is refused when vehicle does not exceed kill", {
  # Inverted controls mean something is badly wrong; producing numbers anyway
  # would hide it behind plausible-looking viabilities.
  expect_error(
    normalize_read(fake_plate(vehicle = 5000, kill = 200000), context = "bad"),
    "do not read above kill controls"
  )
})

test_that("media-only wells get no viability", {
  p <- fake_plate(200000, 5000)
  p$well_type[p$well_col %in% 12:13] <- "media_only"
  p$rlu[p$well_col %in% 12:13] <- 800

  got <- normalize_read(p)
  media <- got[got$well_type == "media_only", ]
  # No cells, so a percent viability for them is meaningless -- and they are
  # not subtracted as background either (D13).
  expect_true(all(is.na(media$viability_pct)))
  expect_true(all(is.na(media$norm_basis)))
})

test_that("unmeasured wells stay unmeasured", {
  p <- fake_plate(200000, 5000)
  p$rlu[p$well == "F17"] <- NA
  p$token[p$well == "F17"] <- "detector_overflow"

  got <- normalize_read(p)
  expect_true(is.na(got$viability_pct[got$well == "F17"]))
})

# --- Row-wise normalization ---------------------------------------------------

test_that("a flagged row is normalized against its own controls", {
  p <- fake_plate(200000, 5000)
  # Suppress row P multiplicatively, controls included, as evaporation does.
  in_p <- p$well_row == "P"
  p$rlu[in_p] <- p$rlu[in_p] * 0.67

  got <- normalize_read(p, artefact_rows = "P")

  expect_true(all(got$norm_basis[got$well_row == "P"] == "row"))
  expect_true(all(got$norm_basis[got$well_row != "P"] == "plate"))

  # Scaled by a constant, the row's treatment wells must normalize to the same
  # viability as the unscaled rows -- that is what makes the row recoverable.
  row_p <- got$viability_pct[in_p & got$well_type == "treatment"]
  row_o <- got$viability_pct[got$well_row == "O" & got$well_type == "treatment"]
  expect_equal(mean(row_p), mean(row_o), tolerance = 1e-8)
})

test_that("a flagged row is excluded from the plate-level reference", {
  p <- fake_plate(200000, 5000)
  in_p <- p$well_row == "P"
  p$rlu[in_p] <- p$rlu[in_p] * 0.67

  with_flag <- normalize_read(p, artefact_rows = "P")
  without <- normalize_read(p)

  # Leaving row P's depressed vehicle wells in the plate mean drags the 100%
  # reference down for the fifteen healthy rows, inflating their viability.
  healthy <- p$well_row == "A" & p$well_type == "treatment"
  expect_lt(mean(with_flag$viability_pct[healthy]),
            mean(without$viability_pct[healthy]))
})

test_that("a flagged row with too few controls keeps the plate reference and says so", {
  # Layout B gives each row one vehicle and one kill well, below
  # MIN_ROW_CONTROLS, so row-wise normalization is not safe there (D3).
  p <- fake_plate(200000, 5000)
  p$well_type[p$well_col == 1 & p$well_row == "P"] <- "vehicle"
  p$well_type[p$well_col == 2 & p$well_row == "P"] <- "treatment"
  p$well_type[p$well_col == 23 & p$well_row == "P"] <- "treatment"

  expect_warning(
    got <- normalize_read(p, artefact_rows = "P", context = "layout-b-like"),
    "kept the plate reference"
  )
  expect_true(all(got$norm_basis[got$well_row == "P"] ==
                    "plate_row_controls_insufficient"))
})

# --- The real batch ------------------------------------------------------------

real <- local({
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
          project_root("data", "raw", "model_registry.csv")))$runs
      j <- orient_and_join(reader$wells, runs, lay$wells,
                           orientation_overrides_from_annotations(ann))
      wells <- normalize_all(j$wells, artefact_rows_from_annotations(ann))
      cache <<- list(wells = wells,
                     qc = resolve_duplicate_reads(qc_all_reads(j$wells)))
    }
    cache
  }
})

skip_unless_packet <- function() {
  skip_if_not(file.exists(project_root("data", "raw", "run_sheet.csv")),
              "packet not mounted")
}

test_that("the two QC failures are the cold read and the dispense-fault plate", {
  skip_unless_packet()
  qc <- real()$qc
  failed <- qc[!qc$qc_pass, ]

  expect_equal(nrow(failed), 2)
  expect_setequal(failed$plate_barcode, c("MC384-10236", "MC384-10237"))

  # The cold read: 19.4 C, a left-right gradient, Z' near zero.
  cold <- qc[qc$plate_barcode == "MC384-10236" &
               format(qc$read_time, "%H:%M") == "10:17", ]
  expect_lt(cold$z_prime, 0.2)
  expect_gt(cold$neg_cv, 0.2)

  # MC384-10237 fails on scattered dispense faults and has no re-read, so it
  # is reported behind a flag rather than dropped (D4).
  dispense <- qc[qc$plate_barcode == "MC384-10237", ]
  expect_lt(dispense$z_prime, 0.5)
  expect_false(dispense$superseded)
})

test_that("the cold read of 10236 is superseded by its re-read", {
  skip_unless_packet()
  qc <- real()$qc
  both <- qc[qc$plate_barcode == "MC384-10236", ]

  expect_equal(nrow(both), 2)
  expect_equal(sum(both$superseded), 1)
  kept <- both[!both$superseded, ]
  expect_true(kept$qc_pass)
  expect_equal(format(kept$read_time, "%H:%M"), "10:50")
})

test_that("the five kept plates all pass QC", {
  skip_unless_packet()
  qc <- real()$qc
  kept <- qc[!qc$superseded, ]

  expect_equal(nrow(kept), 6)
  expect_equal(sum(kept$qc_pass), 5)
  expect_equal(kept$plate_barcode[!kept$qc_pass], "MC384-10237")
})

test_that("every read's controls normalize to 100 and 0 percent", {
  skip_unless_packet()
  w <- real()$wells

  for (bc in unique(w$plate_barcode)) {
    one <- w[w$plate_barcode == bc, ]
    expect_equal(mean(one$viability_pct[one$well_type == "vehicle"],
                      na.rm = TRUE), 100, tolerance = 1e-6, info = bc)
    expect_equal(mean(one$viability_pct[one$well_type == "positive_control"],
                      na.rm = TRUE), 0, tolerance = 1e-6, info = bc)
  }
})

test_that("a known well normalizes to a hand-computed viability", {
  skip_unless_packet()
  w <- real()$wells
  p <- w[w$plate_barcode == "MC384-10233", ]

  # A3 is the top trametinib dose on a KRAS G12C model, raw 40793 RLU.
  # The arithmetic is redone here from the control wells rather than taken
  # from the pipeline, so this is an independent check of the formula.
  neg <- mean(p$rlu[p$well_type == "vehicle"])
  pos <- mean(p$rlu[p$well_type == "positive_control"])
  expected <- 100 * (40793 - pos) / (neg - pos)

  expect_equal(p$rlu[p$well == "A3"], 40793)
  expect_equal(p$viability_pct[p$well == "A3"], expected, tolerance = 1e-9)
  # Sanity: a strong response, around 15%.
  expect_lt(p$viability_pct[p$well == "A3"], 20)
  expect_gt(p$viability_pct[p$well == "A3"], 10)
})

test_that("row P of 10234 is the only row normalized against itself", {
  skip_unless_packet()
  w <- real()$wells
  row_based <- w[!is.na(w$norm_basis) & w$norm_basis == "row", ]

  expect_equal(unique(row_based$plate_barcode), "MC384-10234")
  expect_equal(unique(row_based$well_row), "P")
  expect_equal(nrow(row_based), 24)
})

test_that("row-wise normalization makes row P agree with row O", {
  skip_unless_packet()
  w <- real()$wells
  osi <- w[w$plate_barcode == "MC384-10234" & !is.na(w$compound) &
             w$compound == "Osimertinib" & w$block == 1, ]

  o <- osi[osi$well_row == "O", ]
  p <- osi[osi$well_row == "P", ]
  o <- o[order(o$dose_rank), ]
  p <- p[order(p$dose_rank), ]

  # Row P is evaporated but its suppression is multiplicative, so against its
  # own controls it reproduces row O's curve. Agreement is close across the
  # informative part (dose ranks 1-5) and looser on the upper plateau, which
  # carries little weight in a fit (D3).
  expect_equal(p$viability_pct[1:5], o$viability_pct[1:5], tolerance = 0.25)
  expect_lt(max(abs(p$viability_pct[1:3] - o$viability_pct[1:3])), 1)

  # Both must trace a real response: osimertinib on an EGFR L858R model.
  expect_lt(o$viability_pct[1], 15)
  expect_gt(o$viability_pct[10], 85)
})

test_that("plate-wide normalization of row P would misplace its plateau", {
  skip_unless_packet()
  # The counterfactual that makes the decision legible: keeping row P but
  # normalizing it plate-wide leaves its curve never returning to baseline,
  # overstating Emax and pulling IC50 low.
  w <- real()$wells
  p <- w[w$plate_barcode == "MC384-10234", ]

  plate_neg <- mean(p$rlu[p$well_type == "vehicle" & p$well_row != "P"])
  plate_pos <- mean(p$rlu[p$well_type == "positive_control" & p$well_row != "P"])

  bottom_dose <- p[!is.na(p$compound) & p$compound == "Osimertinib" &
                     p$well_row == "P" & p$block == 1 & p$dose_rank == 10, ]
  plate_wide <- 100 * (bottom_dose$rlu - plate_pos) / (plate_neg - plate_pos)

  expect_lt(plate_wide, 75)                        # nowhere near baseline
  expect_gt(bottom_dose$viability_pct, 90)         # row-wise: back at baseline
})
