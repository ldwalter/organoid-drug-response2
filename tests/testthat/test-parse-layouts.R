# Tests for the plate layout parser and for unit / compound canonicalization.
#
# The expected concentrations below were computed by hand from the sheet's own
# stated top concentration, dilution factor and direction, not read out of the
# parser. Two of them would be silently wrong under a plausible mistake:
# Layout B runs in the opposite direction to Layout A (D9), and palbociclib
# uses a 1:2 dilution where everything else on its sheet uses 1:3 (D10).

source_r("parse_layouts.R")

layout_path <- function() project_root("data", "raw", "plate_layouts.xlsx")
aliases_path <- function() project_root("config", "compound_aliases.csv")

skip_unless_workbook <- function() {
  skip_if_not(file.exists(layout_path()), "plate_layouts.xlsx not mounted")
}

# Memoized: reading the workbook takes about a second, and roughly twenty
# tests below need it. Parsing once keeps the suite quick enough to run on
# every change, which is the point of having it.
parsed_layouts <- local({
  cache <- NULL
  function() {
    if (is.null(cache)) {
      cache <<- parse_layouts(layout_path(), load_compound_aliases(aliases_path()))
    }
    cache
  }
})

# A 3-fold, 10-point series spans 3^9 between top and bottom.
THIRD_9 <- 1 / 3^9        # 5.080526e-05
HALF_9  <- 1 / 2^9        # 1.953125e-03

# --- Unit canonicalization --------------------------------------------------

test_that("all three micro characters fold to one unit", {
  # U+00B5 MICRO SIGN, ASCII u, U+03BC GREEK SMALL LETTER MU. The workbook
  # uses all three for the same unit; byte comparison would see three units.
  expect_equal(normalize_unit("\u00b5M"), "uM")
  expect_equal(normalize_unit("uM"), "uM")
  expect_equal(normalize_unit("\u03bcM"), "uM")
  expect_equal(length(unique(normalize_unit(c("\u00b5M", "uM", "\u03bcM")))), 1)
})

test_that("concentrations convert to uM and non-molar units do not", {
  expect_equal(conc_to_um(1, "\u00b5M"), 1)
  expect_equal(conc_to_um(1, "\u03bcM"), 1)
  expect_equal(conc_to_um(100, "nM"), 0.1)
  expect_equal(conc_to_um(1000, "nM"), 1)
  expect_equal(conc_to_um(1, "mM"), 1000)

  # 0.1 % v/v is the vehicle control. Treating it as 0.1 uM would invent a
  # dose for a well that has no drug in it.
  expect_true(is.na(conc_to_um(0.1, "% v/v")))
  expect_false(is_molar_unit("% v/v"))
})

test_that("an unrecognised unit is an error, not a silent NA", {
  expect_error(conc_to_um(1, "mg/mL"), "Unrecognised concentration unit")
})

# --- Compound canonicalization ----------------------------------------------

test_that("spelling variants resolve to one compound", {
  al <- load_compound_aliases(aliases_path())

  # Same compound under two names across the two sheets. Without this, 5-FU
  # would appear as two compounds and never be compared across layouts.
  expect_equal(canonicalize_compound("5-FU", al)$compound, "Fluorouracil")
  expect_equal(canonicalize_compound("5-Fluorouracil", al)$compound, "Fluorouracil")
  expect_equal(canonicalize_compound("5FU", al)$compound, "Fluorouracil")

  # Misspelled in the Layout A treatments table.
  expect_equal(canonicalize_compound("Trametinb", al)$compound, "Trametinib")
  expect_equal(canonicalize_compound("TRA", al)$compound, "Trametinib")

  # Lower-cased in the sheet.
  expect_equal(canonicalize_compound("osimertinib", al)$compound, "Osimertinib")
})

test_that("controls and media resolve to well types, not to a drug", {
  al <- load_compound_aliases(aliases_path())

  expect_equal(canonicalize_compound("DMSO", al)$well_type, "vehicle")
  expect_equal(canonicalize_compound("STS", al)$well_type, "positive_control")
  expect_equal(canonicalize_compound("Staurosporine", al)$compound, "Staurosporine")

  media <- canonicalize_compound("media", al)
  expect_equal(media$well_type, "media_only")
  expect_true(is.na(media$compound))
})

test_that("an unknown compound is an error rather than a guess", {
  al <- load_compound_aliases(aliases_path())
  # No fuzzy matching: "Trametnib" must not be snapped onto "Trametinib".
  expect_error(canonicalize_compound("Trametnib", al), "Unknown compound name")
  expect_error(canonicalize_compound("Erlotinib", al), "Unknown compound name")
})

# --- Structure ---------------------------------------------------------------

test_that("both layouts define all 384 wells exactly once", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells

  expect_equal(nrow(w), 768)
  for (lay in c("LAYOUT-A", "LAYOUT-B")) {
    one <- w[w$layout_id == lay, ]
    expect_equal(nrow(one), 384, info = lay)
    expect_equal(length(unique(one$well)), 384, info = lay)
  }
})

test_that("well types match each layout's control design", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  counts <- table(w$layout_id, w$well_type)

  # Layout A: columns 1-2 vehicle, 23-24 kill control, 3-22 treatment.
  expect_equal(unname(counts["LAYOUT-A", "vehicle"]), 32)           # 2 cols x 16
  expect_equal(unname(counts["LAYOUT-A", "positive_control"]), 32)  # 2 cols x 16
  expect_equal(unname(counts["LAYOUT-A", "treatment"]), 320)        # 20 cols x 16
  expect_equal(unname(counts["LAYOUT-A", "media_only"]), 0)

  # Layout B splits controls between columns 1 and 24 by row half, and adds
  # media-only background in 12-13.
  expect_equal(unname(counts["LAYOUT-B", "vehicle"]), 16)           # 8 + 8
  expect_equal(unname(counts["LAYOUT-B", "positive_control"]), 16)  # 8 + 8
  expect_equal(unname(counts["LAYOUT-B", "media_only"]), 32)        # 2 cols x 16
  expect_equal(unname(counts["LAYOUT-B", "treatment"]), 320)
})

test_that("Layout B's controls are split across columns 1 and 24 by row half", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  b <- w[w$layout_id == "LAYOUT-B", ]

  type_at <- function(row, col) b$well_type[b$well_row == row & b$well_col == col]

  # This is the design that exposes edge effects: a left-right gradient shows
  # up as inflated control CV rather than hiding (D2).
  expect_equal(type_at("A", 1), "vehicle")
  expect_equal(type_at("H", 1), "vehicle")
  expect_equal(type_at("I", 1), "positive_control")
  expect_equal(type_at("P", 1), "positive_control")
  expect_equal(type_at("A", 24), "positive_control")
  expect_equal(type_at("H", 24), "positive_control")
  expect_equal(type_at("I", 24), "vehicle")
  expect_equal(type_at("P", 24), "vehicle")
})

test_that("media-only wells exist only in Layout B, in columns 12-13", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  media <- w[w$well_type == "media_only", ]

  expect_true(all(media$layout_id == "LAYOUT-B"))
  expect_equal(sort(unique(media$well_col)), 12:13)
  expect_true(all(is.na(media$compound)))
  expect_true(all(is.na(media$conc_um)))
})

test_that("each sheet is a ten-point series in two blocks", {
  skip_unless_workbook()
  got <- parsed_layouts()
  expect_equal(unname(got$n_points), c(10, 10))

  w <- got$wells
  treat <- w[w$well_type == "treatment", ]
  expect_equal(sort(unique(treat$dose_rank)), 1:10)
  expect_equal(sort(unique(treat$block)), 1:2)

  # Four replicate wells per compound per concentration: two rows x two blocks.
  reps <- table(treat$layout_id, treat$compound, treat$dose_rank)
  expect_true(all(reps[reps > 0] == 4))
})

# --- Concentration assignment ------------------------------------------------

test_that("Layout A puts the top concentration in the first column of each block", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  at <- function(well) w$conc_um[w$layout_id == "LAYOUT-A" & w$well == well]

  # Trametinib, top 1 uM, 3-fold, rows A/B, blocks 3-12 and 13-22.
  expect_equal(at("A3"), 1)
  expect_equal(at("A4"), 1 / 3)
  expect_equal(at("A12"), THIRD_9)
  # Block 2 restarts at the top concentration rather than continuing down.
  expect_equal(at("A13"), 1)
  expect_equal(at("A22"), THIRD_9)

  expect_equal(w$dose_rank[w$layout_id == "LAYOUT-A" & w$well == "A3"], 1L)
  expect_equal(w$dose_rank[w$layout_id == "LAYOUT-A" & w$well == "A12"], 10L)
})

test_that("Layout B runs the opposite way, with the lowest concentration first", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  at <- function(well) w$conc_um[w$layout_id == "LAYOUT-B" & w$well == well]

  # Trametinib again, max 1 uM, 1:3, but blocks 2-11 and 14-23 ascending.
  # Reading this sheet with Layout A's direction would invert every curve
  # while leaving nothing visibly broken.
  expect_equal(at("A2"), THIRD_9)
  expect_equal(at("A11"), 1)
  expect_equal(at("A14"), THIRD_9)
  expect_equal(at("A23"), 1)

  expect_equal(w$dose_rank[w$layout_id == "LAYOUT-B" & w$well == "A2"], 10L)
  expect_equal(w$dose_rank[w$layout_id == "LAYOUT-B" & w$well == "A11"], 1L)
})

test_that("palbociclib halves where its neighbours third", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  b <- w[w$layout_id == "LAYOUT-B", ]
  at <- function(well) b$conc_um[b$well == well]

  # Palbociclib: rows I/J, max 10 uM, 1:2.
  expect_equal(at("I11"), 10)
  expect_equal(at("I10"), 5)
  expect_equal(at("I2"), 10 * HALF_9)
  expect_equal(unique(b$dilution[!is.na(b$compound) & b$compound == "Palbociclib"]), 2)

  # Docetaxel on the next row pair is 1:3, so the two must differ at the
  # bottom of the series by much more than rounding.
  expect_equal(unique(b$dilution[!is.na(b$compound) & b$compound == "Docetaxel"]), 3)
  expect_gt(at("I2") / at("K2"), 20)
})

test_that("nM compounds are converted, not stored as bare numbers", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  a <- w[w$layout_id == "LAYOUT-A", ]

  # Paclitaxel's top concentration was changed to 100 nM in rev 3; stored as
  # 100 nM it would be a thousand-fold higher than olaparib's 30 uM neighbour.
  expect_equal(a$conc_raw[a$well == "K3"], 100)
  expect_equal(a$unit_raw[a$well == "K3"], "nM")
  expect_equal(a$conc_um[a$well == "K3"], 0.1)

  expect_equal(a$conc_um[a$well == "O3"], 1)    # osimertinib 1000 nM
})

test_that("the Greek-mu compound converts like the others", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  # Olaparib is the one Layout A row pair written with U+03BC.
  expect_equal(w$conc_um[w$layout_id == "LAYOUT-A" & w$well == "M3"], 30)
  expect_equal(w$conc_um[w$layout_id == "LAYOUT-A" & w$well == "M12"], 30 * THIRD_9)
})

test_that("control concentrations keep their units straight", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells

  vehicle <- w[w$well_type == "vehicle", ]
  expect_true(all(vehicle$conc_raw == 0.1))
  expect_true(all(is.na(vehicle$conc_um)))     # % v/v is not molar

  pos <- w[w$well_type == "positive_control", ]
  expect_true(all(pos$conc_um == 10))          # 10 uM in both sheets
  # One sheet writes the micro sign, the other ASCII "u": same answer.
  expect_gt(length(unique(pos$unit_raw)), 1)
})

test_that("every treatment well has a concentration", {
  skip_unless_workbook()
  w <- parsed_layouts()$wells
  treat <- w[w$well_type == "treatment", ]
  expect_false(any(is.na(treat$conc_um)))
  expect_true(all(treat$conc_um > 0))
  expect_false(any(is.na(treat$compound)))
})

# --- Revision and change log -------------------------------------------------

test_that("sheet revisions are captured", {
  skip_unless_workbook()
  rev <- parsed_layouts()$revisions

  expect_equal(rev$revision[rev$layout_id == "LAYOUT-A"], 3L)
  expect_equal(rev$revised_on[rev$layout_id == "LAYOUT-A"], as.Date("2026-10-21"))
  expect_equal(rev$revision[rev$layout_id == "LAYOUT-B"], 1L)
  expect_equal(rev$revised_on[rev$layout_id == "LAYOUT-B"], as.Date("2026-09-30"))
})

test_that("the change log is returned in date order", {
  skip_unless_workbook()
  log <- parsed_layouts()$change_log

  # The sheet itself lists 2026-03-02, 2026-10-21, 2026-09-30 in that order,
  # so row order there is not history.
  expect_equal(nrow(log), 3)
  expect_false(is.unsorted(log$changed_on))
  expect_equal(log$changed_on[1], as.Date("2026-03-02"))
  expect_equal(log$changed_on[3], as.Date("2026-10-21"))
})

# --- Cross-check -------------------------------------------------------------

test_that("the real workbook's table and plate map agree", {
  skip_unless_workbook()
  # parse_layout_sheet raises on disagreement, so reaching here is the check.
  expect_silent(suppressMessages(parsed_layouts()))
})

test_that("crosscheck_plate_map accepts agreeing halves, NA compounds included", {
  wells <- data.frame(
    well = c("A1", "A2", "A12"),
    well_type = c("vehicle", "treatment", "media_only"),
    compound = c("DMSO", "Trametinib", NA),
    stringsAsFactors = FALSE
  )
  plate_map <- data.frame(
    well = c("A1", "A2", "A12"),
    map_well_type = c("vehicle", "treatment", "media_only"),
    map_compound = c("DMSO", "Trametinib", NA),
    stringsAsFactors = FALSE
  )
  expect_equal(nrow(crosscheck_plate_map(wells, plate_map)), 0)
})

test_that("crosscheck_plate_map catches a compound disagreement", {
  wells <- data.frame(
    well = c("A1", "A2"),
    well_type = c("treatment", "treatment"),
    compound = c("Trametinib", "Sotorasib"),
    stringsAsFactors = FALSE
  )
  plate_map <- data.frame(
    well = c("A1", "A2"),
    map_well_type = c("treatment", "treatment"),
    map_compound = c("Trametinib", "Gemcitabine"),   # A2 disagrees
    stringsAsFactors = FALSE
  )
  bad <- crosscheck_plate_map(wells, plate_map)
  expect_equal(nrow(bad), 1)
  expect_equal(bad$well, "A2")
})

test_that("crosscheck_plate_map catches a well-type disagreement", {
  wells <- data.frame(
    well = "A1", well_type = "vehicle", compound = "DMSO",
    stringsAsFactors = FALSE
  )
  plate_map <- data.frame(
    well = "A1", map_well_type = "positive_control", map_compound = "DMSO",
    stringsAsFactors = FALSE
  )
  expect_equal(nrow(crosscheck_plate_map(wells, plate_map)), 1)
})

test_that("crosscheck_plate_map catches a well present on only one side", {
  wells <- data.frame(
    well = c("A1", "A2"), well_type = c("treatment", "treatment"),
    compound = c("Trametinib", "Trametinib"), stringsAsFactors = FALSE
  )
  plate_map <- data.frame(
    well = "A1", map_well_type = "treatment", map_compound = "Trametinib",
    stringsAsFactors = FALSE
  )
  bad <- crosscheck_plate_map(wells, plate_map)
  expect_equal(bad$well, "A2")
})

# --- Malformed input ----------------------------------------------------------

test_that("a sheet with no configured direction is refused", {
  skip_unless_workbook()
  # Rather than guessing which end of the block is the top concentration.
  expect_error(
    parse_layout_sheet(layout_path(), "Change log"),
    "No concentration direction configured"
  )
})

test_that("ranges and dilutions parse in both notations", {
  expect_equal(.parse_range("3\u201312"), 3:12)    # en dash
  expect_equal(.parse_range("23-24"), 23:24)       # hyphen
  expect_equal(.parse_range("1"), 1L)
  expect_equal(.parse_range("A\u2013P"), LETTERS[1:16])
  expect_equal(.parse_range("I\u2013P"), LETTERS[9:16])
  expect_error(.parse_range("3 to 12"), "Unparseable range")

  expect_equal(.parse_dilution("3-fold"), 3)       # Layout A notation
  expect_equal(.parse_dilution("1:3"), 3)          # Layout B notation
  expect_equal(.parse_dilution("1:2"), 2)
  expect_error(.parse_dilution("halving"), "Unparseable dilution")
})

test_that("a duplicate alias in the lookup table is an error", {
  f <- tempfile(fileext = ".csv")
  on.exit(unlink(f), add = TRUE)
  writeLines(c("alias,canonical_name,well_type,note",
               "TRA,Trametinib,treatment,",
               "TRA,Sotorasib,treatment,"), f)
  expect_error(load_compound_aliases(f), "duplicate alias")
})
