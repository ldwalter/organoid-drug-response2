# Tests for the run sheet, the model registry and identifier canonicalization.
#
# The run sheet is the messiest input in the packet: every row but the first
# has a malformed identifier, and its date columns mix three formats. The
# expected dates below come from cross-reading the bench notes and the reader
# exports during exploration, not from the parser.

source_r("parse_runsheet.R")
source_r("parse_reader.R")

run_sheet_path  <- function() project_root("data", "raw", "run_sheet.csv")
registry_path   <- function() project_root("data", "raw", "model_registry.csv")
annotations_path <- function() project_root("config", "annotations.yml")

skip_unless_packet <- function() {
  skip_if_not(file.exists(run_sheet_path()), "run_sheet.csv not mounted")
}

parsed_run_sheet <- local({
  cache <- NULL
  function() {
    if (is.null(cache)) {
      reader <- parse_reader_dir(project_root("data", "raw", "reader_exports"))
      cache <<- parse_run_sheet(
        run_sheet_path(),
        plate_reads = reader$plates,
        annotations = load_annotations(annotations_path()),
        registry = parse_model_registry(registry_path())
      )
    }
    cache
  }
})

# --- Identifier canonicalization --------------------------------------------

test_that("plate barcodes canonicalize from every form in the sheet", {
  expect_equal(canonicalize_plate_barcode("MC384-10233"), "MC384-10233")
  expect_equal(canonicalize_plate_barcode("mc384-10234"), "MC384-10234")
  expect_equal(canonicalize_plate_barcode("MC384 10235"), "MC384-10235")
  expect_equal(canonicalize_plate_barcode("MC38410236"), "MC384-10236")
  expect_equal(canonicalize_plate_barcode("MC384-10237 "), "MC384-10237")
})

test_that("model IDs canonicalize, including zero-padding", {
  expect_equal(canonicalize_model_id("ORG-LU-014"), "ORG-LU-014")
  expect_equal(canonicalize_model_id("org_lu_22"), "ORG-LU-022")
  expect_equal(canonicalize_model_id("ORG-CR-31"), "ORG-CR-031")
  expect_equal(canonicalize_model_id("ORGPA007"), "ORG-PA-007")

  # Padding is formatting, not invention: 31 and 031 are the same number.
  expect_equal(canonicalize_model_id("ORG-CR-031"),
               canonicalize_model_id("ORG-CR-31"))
})

test_that("layout IDs canonicalize from bare letters and mixed case", {
  expect_equal(canonicalize_layout_id("LAYOUT-A"), "LAYOUT-A")
  expect_equal(canonicalize_layout_id("A"), "LAYOUT-A")
  expect_equal(canonicalize_layout_id("Layout A"), "LAYOUT-A")
  expect_equal(canonicalize_layout_id("layout b"), "LAYOUT-B")
  expect_equal(canonicalize_layout_id("B"), "LAYOUT-B")
})

test_that("canonicalization refuses what it cannot reshape", {
  # Reshaping is allowed; inventing is not. A barcode with the wrong number
  # of digits is not a formatting problem.
  expect_error(canonicalize_plate_barcode("MC384-1023"), "does not fit")
  expect_error(canonicalize_plate_barcode("XY999-10233"), "does not fit")
  expect_error(canonicalize_model_id("ORG-LUNG-014"), "does not fit")
  expect_error(canonicalize_model_id("MODEL-14"), "does not fit")
  expect_error(canonicalize_layout_id("LAYOUT-AB"), "does not fit")
})

test_that("blank identifiers stay NA rather than becoming a default", {
  expect_true(is.na(canonicalize_plate_barcode("")))
  expect_true(is.na(canonicalize_model_id(NA)))
  expect_true(is.na(canonicalize_layout_id("")))
})

# --- Date resolution ---------------------------------------------------------

test_that("an unambiguous ISO row needs no evidence", {
  got <- resolve_row_dates(c("2026-11-02", "2026-11-03", "2026-11-06"))
  expect_equal(got$format, "iso")
  expect_equal(got$dates[3], as.Date("2026-11-06"))
})

test_that("the reader timestamp picks month-first over day-first", {
  # "11/2/2026" is 2 November month-first and 11 February day-first. Both are
  # real dates, so the file alone cannot say which.
  got <- resolve_row_dates(
    c("11/2/2026", "11/3/2026", "11/6/2026"),
    reader_read_date = as.Date("2026-11-06")
  )
  expect_equal(got$format, "mdy")
  expect_equal(got$dates, as.Date(c("2026-11-02", "2026-11-03", "2026-11-06")))
  expect_match(got$evidence, "reader export")
})

test_that("the reader timestamp picks day-first over month-first", {
  got <- resolve_row_dates(
    c("02/11/2026", "03/11/2026", "06/11/2026"),
    reader_read_date = as.Date("2026-11-06")
  )
  expect_equal(got$format, "dmy")
  expect_equal(got$dates, as.Date(c("2026-11-02", "2026-11-03", "2026-11-06")))
})

test_that("an ambiguous row with no reader evidence is refused, not guessed", {
  # Guessing a locale here can be wrong by months, which is worse than
  # stopping: 06/11/2026 is either 6 November or 11 June.
  expect_error(
    resolve_row_dates(c("02/11/2026", "03/11/2026", "06/11/2026")),
    "ambiguous between formats"
  )
})

test_that("a row that contradicts the reader export is an error", {
  expect_error(
    resolve_row_dates(c("11/2/2026", "11/3/2026", "11/6/2026"),
                      reader_read_date = as.Date("2026-12-25")),
    "no date format gives a read date matching the reader export"
  )
})

test_that("unparseable dates are an error", {
  expect_error(resolve_row_dates(c("not a date", "", "")), "no date format parses")
})

test_that("a row whose candidate formats agree is accepted", {
  # 05/05/2026 is the same day read either way, so the ambiguity is harmless.
  got <- resolve_row_dates(c("05/05/2026", "", ""))
  expect_equal(got$dates[1], as.Date("2026-05-05"))
  expect_match(got$evidence, "agree")
})

# --- Model registry ----------------------------------------------------------

test_that("the registry parses to eight models", {
  skip_unless_packet()
  reg <- parse_model_registry(registry_path())

  expect_equal(nrow(reg), 8)
  expect_true(all(grepl("^ORG-[A-Z]{2}-[0-9]{3}$", reg$model_id)))
  expect_true("ORG-OV-019" %in% reg$model_id)
  # The ID the run sheet claims for plate 10238 does not exist (D5).
  expect_false("ORG-OV-091" %in% reg$model_id)
  expect_equal(reg$tissue[reg$model_id == "ORG-LU-014"], "Lung")
})

test_that("the undocumented Status column is carried through, not dropped", {
  skip_unless_packet()
  reg <- parse_model_registry(registry_path())
  expect_true("status" %in% names(reg))
  expect_true(all(reg$status == "Active"))
})

# --- Run sheet ----------------------------------------------------------------

test_that("all seven runs parse with canonical identifiers", {
  skip_unless_packet()
  runs <- parsed_run_sheet()$runs

  expect_equal(nrow(runs), 7)
  expect_equal(runs$plate_barcode,
               paste0("MC384-1023", 3:9))
  expect_true(all(grepl("^ORG-[A-Z]{2}-[0-9]{3}$", runs$model_id)))
  expect_true(all(runs$layout_id %in% c("LAYOUT-A", "LAYOUT-B")))
})

test_that("the three date formats all resolve to November dates", {
  skip_unless_packet()
  runs <- parsed_run_sheet()$runs

  # Rows 2, 3 and 6 are written in different formats but describe the same
  # kind of November week; getting this wrong would scatter them into
  # February, March and June.
  expect_equal(runs$date_format,
               c("iso", "mdy", "dmy", "iso", "iso", "dmy", "iso"))
  # c() keeps the Date class; unlist() would strip it to numbers.
  all_dates <- c(runs$seeded_date, runs$treated_date, runs$read_date)
  all_dates <- all_dates[!is.na(all_dates)]
  expect_true(all(format(all_dates, "%Y-%m") == "2026-11"))

  seeded <- stats::setNames(runs$seeded_date, runs$plate_barcode)
  expect_equal(seeded[["MC384-10234"]], as.Date("2026-11-02"))  # 11/2/2026
  expect_equal(seeded[["MC384-10235"]], as.Date("2026-11-02"))  # 02/11/2026
  expect_equal(seeded[["MC384-10238"]], as.Date("2026-11-03"))  # 03/11/2026
})

test_that("read dates agree with the reader exports", {
  skip_unless_packet()
  runs <- parsed_run_sheet()$runs
  reader <- parse_reader_dir(project_root("data", "raw", "reader_exports"))

  for (i in which(!is.na(runs$read_date))) {
    bc <- runs$plate_barcode[i]
    reader_dates <- unique(as.Date(reader$plates$read_time[
      reader$plates$plate_barcode == bc]))
    if (length(reader_dates) > 0) {
      expect_true(runs$read_date[i] %in% reader_dates, info = bc)
    }
  }
})

test_that("the model ID absent from the registry is corrected with evidence", {
  skip_unless_packet()
  got <- parsed_run_sheet()

  expect_equal(got$runs$model_id[got$runs$plate_barcode == "MC384-10238"],
               "ORG-OV-019")

  fix <- got$corrections[got$corrections$field == "model_id" &
                           got$corrections$reason == "model_not_in_registry", ]
  expect_equal(nrow(fix), 1)
  expect_equal(fix$value_from, "ORG-OV-091")
  expect_equal(fix$value_to, "ORG-OV-019")
  # A correction with no evidence is a guess in a configuration file.
  expect_match(fix$evidence, "bench_notes")
  expect_true(nchar(fix$evidence) > 50)
})

test_that("the discarded plate is recorded, not dropped", {
  skip_unless_packet()
  runs <- parsed_run_sheet()$runs
  discarded <- runs[runs$plate_barcode == "MC384-10239", ]

  # A plate that silently vanishes between run sheet and database is
  # indistinguishable from one the pipeline failed to parse (D12).
  expect_equal(nrow(discarded), 1)
  expect_equal(discarded$status, "discarded")
  expect_true(is.na(discarded$read_date))
  expect_true(is.na(discarded$treated_date))
  expect_match(discarded$comments, "discarded")

  expect_equal(sum(runs$status == "read"), 6)
})

test_that("every change is recorded as a correction", {
  skip_unless_packet()
  got <- parsed_run_sheet()
  corr <- got$corrections

  # Four barcodes deviate: lower case, embedded space, no separator, and a
  # trailing space. The last is why originals are compared untrimmed.
  barcode_fixes <- corr[corr$field == "plate_barcode", ]
  expect_equal(nrow(barcode_fixes), 4)
  expect_true("MC384-10237" %in% barcode_fixes$entity_key)
  expect_true(any(grepl(" $", barcode_fixes$value_from)))

  expect_equal(nrow(corr[corr$field == "model_id", ]), 4)   # 3 format + 1 identity
  expect_equal(nrow(corr[corr$field == "layout_id", ]), 4)
  expect_equal(nrow(corr[corr$field == "dates", ]), 3)      # mdy, dmy, dmy

  expect_true(all(nzchar(corr$reason)))
  expect_true(all(!is.na(corr$value_to)))
})

# --- Validation ----------------------------------------------------------------

test_that("an unknown model ID stops the run rather than being repaired", {
  skip_unless_packet()
  # Without the annotations file, ORG-OV-091 has no evidence behind it, so the
  # registry check must reject it instead of snapping it to ORG-OV-019.
  expect_error(
    parse_run_sheet(run_sheet_path(),
                    plate_reads = parse_reader_dir(
                      project_root("data", "raw", "reader_exports"))$plates,
                    annotations = NULL,
                    registry = parse_model_registry(registry_path())),
    "not in the registry"
  )
})

test_that("a correction whose starting value has changed is refused", {
  skip_unless_packet()
  bad <- list(run_sheet_corrections = list(list(
    plate_barcode = "MC384-10238", field = "model_id",
    from = "ORG-XX-999", to = "ORG-OV-019",
    reason = "test", evidence = "test"
  )))
  # The evidence was gathered against a specific value; if the sheet has been
  # edited since, the inference may no longer hold.
  expect_error(
    parse_run_sheet(run_sheet_path(),
                    plate_reads = parse_reader_dir(
                      project_root("data", "raw", "reader_exports"))$plates,
                    annotations = bad,
                    registry = NULL),
    "expects model_id == 'ORG-XX-999'"
  )
})

test_that("a correction naming an unknown plate is refused", {
  skip_unless_packet()
  bad <- list(run_sheet_corrections = list(list(
    plate_barcode = "MC384-00000", field = "model_id",
    from = "x", to = "y", reason = "test", evidence = "test"
  )))
  # plate_reads is needed: dates are resolved before annotations are applied,
  # and without the reader timestamps row 2 is genuinely ambiguous.
  expect_error(
    parse_run_sheet(run_sheet_path(),
                    plate_reads = parse_reader_dir(
                      project_root("data", "raw", "reader_exports"))$plates,
                    annotations = bad, registry = NULL),
    "matches 0 run sheet rows"
  )
})

test_that("without reader timestamps the sheet's own dates are ambiguous", {
  skip_unless_packet()
  # Not a hypothetical: the real sheet cannot be resolved from itself alone.
  # Read day-first, row 2 lands in February, March and June.
  expect_error(
    parse_run_sheet(run_sheet_path(), plate_reads = NULL,
                    annotations = NULL, registry = NULL),
    "ambiguous between formats"
  )
})

# --- Annotations file -----------------------------------------------------------

test_that("every annotation carries quoted evidence", {
  ann <- load_annotations(annotations_path())

  for (fix in ann$run_sheet_corrections) {
    expect_true(nzchar(fix$evidence), info = fix$plate_barcode)
    expect_true(nchar(fix$evidence) > 40, info = fix$plate_barcode)
    expect_true(all(c("plate_barcode", "field", "from", "to", "reason") %in%
                      names(fix)))
  }
  for (cond in ann$plate_conditions) {
    expect_true(nzchar(cond$evidence), info = cond$plate_barcode)
    expect_match(cond$evidence, "bench_notes|run_sheet", info = cond$plate_barcode)
  }
})

test_that("the annotations name only plates that exist", {
  skip_unless_packet()
  ann <- load_annotations(annotations_path())
  runs <- parsed_run_sheet()$runs

  named <- c(
    vapply(ann$run_sheet_corrections, `[[`, character(1), "plate_barcode"),
    vapply(ann$plate_conditions, `[[`, character(1), "plate_barcode")
  )
  expect_true(all(named %in% runs$plate_barcode))
})
