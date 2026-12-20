# Tests for the LumiScan 9000 export parser.
#
# The expected values below were read out of the raw files with awk during the
# exploration pass, before this parser existed. They are independent of the
# code under test, which is the point: a test that only agrees with the
# parser's own output would pass just as happily if the parser were wrong.

source_r("parse_reader.R")

export_path <- function(name) {
  project_root("data", "raw", "reader_exports", name)
}

FILE_1 <- "LS9_20261106_1402.txt"   # plates 10233, 10234, 10235
FILE_2 <- "LS9_20261107_1015.txt"   # plates 10236 (first read), 10237
FILE_3 <- "LS9_20261107_1048.txt"   # plates 10236 (re-read), 10238

# --- Structure --------------------------------------------------------------

test_that("a session file holding three plates yields three plates and 1152 wells", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")
  got <- parse_reader_export(export_path(FILE_1))

  expect_equal(nrow(got$plates), 3)
  expect_equal(nrow(got$wells), 3 * 384)
  expect_equal(got$plates$plate_barcode,
               c("MC384-10233", "MC384-10234", "MC384-10235"))
  expect_equal(got$plates$plate_index, 1:3)
  expect_true(all(got$plates$n_plates == 3))
})

test_that("each plate has exactly the 384 wells A1 to P24", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")
  wells <- parse_reader_export(export_path(FILE_1))$wells
  one <- wells[wells$plate_barcode == "MC384-10233", ]

  expect_equal(nrow(one), 384)
  expect_equal(length(unique(one$well)), 384)
  expect_equal(sort(unique(one$well_row)), LETTERS[1:16])
  expect_equal(sort(unique(one$well_col)), 1:24)
  expect_true(all(c("A1", "P24", "F17") %in% one$well))
})

# --- Metadata ---------------------------------------------------------------

test_that("session and per-plate timestamps are parsed from their two formats", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")
  got <- parse_reader_export(export_path(FILE_1))

  # Session header is ISO; read times are US month-first. Both must land on
  # 6 November 2026 -- the cross-check that resolves the run sheet's
  # ambiguous dates (DECISIONS.md D7).
  expect_equal(got$session$session_start,
               as.POSIXct("2026-11-06 14:02:11", tz = "UTC"))
  expect_equal(got$session$session_end,
               as.POSIXct("2026-11-06 14:21:40", tz = "UTC"))
  expect_equal(got$plates$read_time[1],
               as.POSIXct("2026-11-06 14:05:47", tz = "UTC"))
  expect_equal(as.Date(got$plates$read_time), rep(as.Date("2026-11-06"), 3))
})

test_that("chamber temperature is parsed, including the cold read of 10236", {
  skip_if_not(file.exists(export_path(FILE_2)), "reader exports not mounted")

  f2 <- parse_reader_export(export_path(FILE_2))$plates
  f3 <- parse_reader_export(export_path(FILE_3))$plates

  # 19.4 C on the first read of 10236 against 23.6 C on the re-read is the
  # instrument's own corroboration of the missed equilibration (D2).
  expect_equal(f2$chamber_temp_c[f2$plate_barcode == "MC384-10236"], 19.4)
  expect_equal(f3$chamber_temp_c[f3$plate_barcode == "MC384-10236"], 23.6)
  expect_equal(f2$chamber_temp_c[f2$plate_barcode == "MC384-10237"], 23.2)
})

test_that("instrument and protocol metadata survive parsing", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")
  got <- parse_reader_export(export_path(FILE_1))

  expect_equal(got$session$instrument_sn, "LS9-00412")
  expect_equal(got$session$software_version, "2.3.1")
  expect_equal(got$session$operator_reader, "jkim")
  expect_true(all(got$plates$units == "RLU"))
  expect_true(all(got$plates$integration_s == 0.5))
  expect_true(all(got$plates$gain == "AUTO"))
})

# --- Values -----------------------------------------------------------------

test_that("well values match the raw file", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")
  wells <- parse_reader_export(export_path(FILE_1))$wells

  value_at <- function(barcode, w) {
    wells$rlu[wells$plate_barcode == barcode & wells$well == w]
  }

  # Row A of 10233, both ends of the plate.
  expect_equal(value_at("MC384-10233", "A1"), 268614)
  expect_equal(value_at("MC384-10233", "A2"), 231030)
  expect_equal(value_at("MC384-10233", "A23"), 6130)
  expect_equal(value_at("MC384-10233", "A24"), 5550)

  # Row P of 10234: the evaporated row (D3). Its controls read far below the
  # plate average, and the parser must not quietly repair that.
  expect_equal(value_at("MC384-10234", "P1"), 153036)
  expect_equal(value_at("MC384-10234", "P2"), 155714)
  expect_equal(value_at("MC384-10234", "P23"), 3940)
  expect_equal(value_at("MC384-10234", "P24"), 3141)
})

test_that("the rotated plate is returned as written, not silently corrected", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")
  wells <- parse_reader_export(export_path(FILE_1))$wells
  p <- wells[wells$plate_barcode == "MC384-10235", ]

  # MC384-10235 was read 180 degrees rotated (D1), so its low control values
  # sit in columns 1-2 where Layout A expects vehicle controls. Correcting
  # that needs layout information and belongs downstream; this parser must
  # hand the orientation problem on untouched.
  expect_lt(mean(p$rlu[p$well_col <= 2], na.rm = TRUE), 10000)
  expect_gt(mean(p$rlu[p$well_col >= 23], na.rm = TRUE), 200000)
})

# --- Special tokens ---------------------------------------------------------

test_that("OVRFLW and '-' become NA with their meaning preserved", {
  skip_if_not(file.exists(export_path(FILE_1)), "reader exports not mounted")

  f1 <- parse_reader_export(export_path(FILE_1))$wells
  f3 <- parse_reader_export(export_path(FILE_3))$wells

  overflow <- f1[f1$plate_barcode == "MC384-10233" & f1$well %in% c("F17", "F18"), ]
  expect_equal(nrow(overflow), 2)
  expect_true(all(is.na(overflow$rlu)))
  expect_true(all(overflow$token == "detector_overflow"))

  dash <- f3[f3$plate_barcode == "MC384-10238" & f3$well == "K7", ]
  expect_equal(nrow(dash), 1)
  expect_true(is.na(dash$rlu))
  expect_equal(dash$token, "not_measured")

  # The two tokens must stay distinguishable: overflow is signal above range,
  # a dash is no measurement. Collapsing them loses that.
  expect_false(identical(overflow$token[1], dash$token))
})

test_that("those are the only non-numeric wells in the batch", {
  skip_if_not(dir.exists(project_root("data", "raw", "reader_exports")),
              "reader exports not mounted")
  all_wells <- parse_reader_dir(project_root("data", "raw", "reader_exports"))$wells

  tokened <- all_wells[!is.na(all_wells$token), ]
  expect_equal(nrow(tokened), 3)
  expect_equal(sort(table(tokened$token)),
               sort(table(c("detector_overflow", "detector_overflow",
                            "not_measured"))))
  expect_true(all(is.na(all_wells$rlu) == !is.na(all_wells$token)))
})

# --- Whole batch ------------------------------------------------------------

test_that("the batch contains seven reads of six distinct plates", {
  skip_if_not(dir.exists(project_root("data", "raw", "reader_exports")),
              "reader exports not mounted")
  got <- parse_reader_dir(project_root("data", "raw", "reader_exports"))

  expect_equal(nrow(got$session), 3)
  expect_equal(nrow(got$plates), 7)
  expect_equal(nrow(got$wells), 7 * 384)

  # MC384-10236 is read twice, in two different files. The parser surfaces the
  # duplicate rather than resolving it; that is the deduplication step's job.
  dupes <- names(which(table(got$plates$plate_barcode) > 1))
  expect_equal(dupes, "MC384-10236")
  expect_equal(length(unique(got$plates$plate_barcode)), 6)

  # MC384-10239 was dropped before reading (D12), so it must be absent here.
  expect_false("MC384-10239" %in% got$plates$plate_barcode)
})

# --- Malformed input --------------------------------------------------------

# Minimal valid export, mutated per test. Grid values are constant; these
# tests are about structure, not numbers.
fake_export <- function(path, rows = LETTERS[1:16], first_value = "1000",
                        n_values = 24, plate_marker = "[Plate 1 of 1]") {
  header <- c(
    "LumiScan 9000 Data Export",
    "Software Version: 2.3.1",
    "Instrument S/N: LS9-00412",
    "Session Start: 2026-11-06 14:02:11",
    "Operator: test",
    "",
    plate_marker,
    "Plate ID: MC384-99999",
    "Read Time: 11/06/2026 14:05:47",
    "Protocol: CTG_384_LUM_0.5s",
    "Integration Time (s): 0.50",
    "Gain: AUTO",
    "Chamber Temp (C): 23.9",
    "Units: RLU",
    "",
    paste(c("<>", 1:24), collapse = "\t")
  )
  body <- vapply(rows, function(r) {
    vals <- rep("1000", n_values)
    if (r == "A") vals[1] <- first_value
    paste(c(r, vals), collapse = "\t")
  }, character(1))
  writeLines(c(header, body, "[End Plate 1]", "",
               "Session End: 2026-11-06 14:21:40"), path)
  path
}

test_that("the synthetic fixture itself parses, so the failure tests mean something", {
  f <- fake_export(tempfile(fileext = ".txt"))
  on.exit(unlink(f), add = TRUE)

  got <- parse_reader_export(f)
  expect_equal(nrow(got$wells), 384)
  expect_equal(got$plates$plate_barcode, "MC384-99999")
  expect_true(all(is.na(got$wells$token)))
})

test_that("an unrecognised reader token is an error, not a silent NA", {
  f <- fake_export(tempfile(fileext = ".txt"), first_value = "ERR!")
  on.exit(unlink(f), add = TRUE)

  # A future firmware token whose meaning we would be guessing must stop the
  # run rather than quietly disappear into the NA pile.
  expect_error(parse_reader_export(f), "unrecognised reader token")
})

test_that("a short grid is an error", {
  f <- fake_export(tempfile(fileext = ".txt"), rows = LETTERS[1:15])
  on.exit(unlink(f), add = TRUE)
  expect_error(parse_reader_export(f), "expected 16 grid rows")
})

test_that("a row with the wrong number of values is an error", {
  f <- fake_export(tempfile(fileext = ".txt"), n_values = 23)
  on.exit(unlink(f), add = TRUE)
  expect_error(parse_reader_export(f), "expected 24 values")
})

test_that("a file with no plate block is an error", {
  f <- tempfile(fileext = ".txt")
  on.exit(unlink(f), add = TRUE)
  writeLines(c("LumiScan 9000 Data Export", "Session Start: 2026-11-06 14:02:11"), f)
  expect_error(parse_reader_export(f), "no '\\[Plate i of n\\]' block")
})

test_that("a plate count that disagrees with the blocks found is an error", {
  f <- fake_export(tempfile(fileext = ".txt"), plate_marker = "[Plate 1 of 2]")
  on.exit(unlink(f), add = TRUE)
  expect_error(parse_reader_export(f), "declares 2 plates")
})

test_that("a missing file is an error naming the path", {
  expect_error(parse_reader_export("data/raw/reader_exports/nope.txt"),
               "Reader export not found")
})
