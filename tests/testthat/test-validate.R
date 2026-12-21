# Tests for technician input validation and the app's edit store.
#
# These are the app's requirement that can be tested without a browser, which
# is exactly why the rules live in plain functions. Two things are asserted
# throughout: that bad input is refused, and that the refusal says something
# a bench scientist can act on. A rule that rejects correctly with the message
# "invalid input" has failed half its job.

source_r("validate.R")
source_r("app_store.R")

KNOWN_MODELS  <- c("ORG-LU-014", "ORG-LU-022", "ORG-CR-031", "ORG-OV-019")
KNOWN_LAYOUTS <- c("LAYOUT-A", "LAYOUT-B")
EXISTING      <- c("MC384-10233", "MC384-10234")
TODAY         <- as.Date("2026-11-20")

good_run <- function(...) {
  utils::modifyList(list(
    plate_barcode = "MC384-10240",
    model_id = "ORG-LU-014",
    layout_id = "LAYOUT-A",
    seeded_date = as.Date("2026-11-10"),
    treated_date = as.Date("2026-11-14"),
    read_date = as.Date("2026-11-18"),
    operator = "JK",
    notes = ""
  ), list(...))
}

validate_run <- function(fields) {
  validate_run_registration(fields, KNOWN_MODELS, KNOWN_LAYOUTS, EXISTING,
                            today = TODAY)
}

msgs <- function(res) paste(res$errors$message, collapse = " ")

# --- The happy path ----------------------------------------------------------

test_that("a well-formed registration is accepted", {
  res <- validate_run(good_run())

  expect_true(res$ok)
  expect_equal(nrow(res$errors), 0)
  expect_equal(res$values$plate_barcode, "MC384-10240")
  expect_equal(res$values$model_id, "ORG-LU-014")
  expect_equal(res$values$operator, "JK")
})

test_that("a run with no read date yet is accepted", {
  # A run is registered before the plate is read, so this must not be an error.
  res <- validate_run(good_run(read_date = NA))
  expect_true(res$ok)
  expect_true(is.na(res$values$read_date))
})

test_that("identifiers are reshaped and the change is reported back", {
  res <- validate_run(good_run(plate_barcode = " mc38410240 ",
                               model_id = "org_lu_14"))

  expect_true(res$ok)
  expect_equal(res$values$plate_barcode, "MC384-10240")
  expect_equal(res$values$model_id, "ORG-LU-014")
  # The technician typed something else, so the app says what it stored.
  expect_match(res$values$plate_barcode_note, "Stored as MC384-10240")
})

# --- Identifier rules ---------------------------------------------------------

test_that("a barcode that cannot be reshaped is refused with the expected form", {
  res <- validate_run(good_run(plate_barcode = "PLATE-7"))

  expect_false(res$ok)
  expect_match(msgs(res), "not a recognised format")
  expect_match(msgs(res), "MC384-10233")   # the message shows what is expected
})

test_that("a duplicate barcode is refused and says what to do instead", {
  res <- validate_run(good_run(plate_barcode = "MC384-10233"))

  expect_false(res$ok)
  expect_match(msgs(res), "already registered")
  expect_match(msgs(res), "Open the existing run")
})

test_that("a well-formed model that is not in the registry is refused", {
  # The ORG-OV-091 case from the run sheet (D5): the shape is right and the
  # identity is wrong. Snapping it to a near match is what must not happen.
  res <- validate_run(good_run(model_id = "ORG-OV-091"))

  expect_false(res$ok)
  expect_match(msgs(res), "not in the model registry")
  expect_false(grepl("ORG-OV-019", msgs(res)))   # no guessed correction
})

test_that("an unknown layout is refused and lists the known ones", {
  res <- validate_run(good_run(layout_id = "LAYOUT-Z"))

  expect_false(res$ok)
  expect_match(msgs(res), "not defined")
  expect_match(msgs(res), "LAYOUT-A, LAYOUT-B")
})

test_that("blank required fields are named individually", {
  res <- validate_run(good_run(plate_barcode = "", model_id = "",
                               operator = "   "))

  expect_false(res$ok)
  expect_true(all(c("plate_barcode", "model_id", "operator") %in%
                    res$errors$field))
  expect_match(msgs(res), "Plate barcode is required")
  expect_match(msgs(res), "Operator initials are required")
})

# --- Date rules ---------------------------------------------------------------

test_that("dates out of order are refused with both dates shown", {
  res <- validate_run(good_run(seeded_date = as.Date("2026-11-14"),
                               treated_date = as.Date("2026-11-10")))

  expect_false(res$ok)
  expect_match(msgs(res), "Treatment date \\(2026-11-10\\) is before the seeding date")
})

test_that("a read before treatment is refused", {
  res <- validate_run(good_run(treated_date = as.Date("2026-11-14"),
                               read_date = as.Date("2026-11-12")))
  expect_false(res$ok)
  expect_match(msgs(res), "Read date .* is before the treatment date")
})

test_that("a future date is refused", {
  res <- validate_run(good_run(read_date = as.Date("2027-01-01")))
  expect_false(res$ok)
  expect_match(msgs(res), "is in the future")
})

test_that("a date one day ahead is allowed, to absorb the timezone gap", {
  # The container runs UTC and the bench does not. Before this slack existed,
  # an untouched registration form failed validation on its own defaults,
  # because the datepicker used the browser's today and the server used UTC's.
  res <- validate_run(good_run(read_date = TODAY + 1))
  expect_true(res$ok)

  expect_false(validate_run(good_run(read_date = TODAY + 2))$ok)
})

test_that("an unparseable date is refused rather than crashing the app", {
  # as.Date() raises on an unrecognised string instead of returning NA, so the
  # first version of this validator died here rather than producing a message.
  # A date field is exactly where a typo is likely, and a crash is the one
  # response the brief rules out.
  for (bad in list("not a date", "32/13/2026", "yesterday", "2026-13-45")) {
    res <- validate_run(good_run(seeded_date = bad))
    expect_false(res$ok, info = bad)
    expect_match(msgs(res), "Use YYYY-MM-DD", info = bad)
  }
})

test_that("dates typed as ISO strings are accepted", {
  res <- validate_run(good_run(seeded_date = "2026-11-10",
                               treated_date = "2026-11-14",
                               read_date = "2026-11-18"))
  expect_true(res$ok)
  expect_equal(res$values$seeded_date, as.Date("2026-11-10"))
})

test_that("equal dates are allowed", {
  # Seeding and treating on the same day is unusual but not wrong, and the
  # rule is ordering, not strict increase.
  res <- validate_run(good_run(seeded_date = as.Date("2026-11-14"),
                               treated_date = as.Date("2026-11-14"),
                               read_date = as.Date("2026-11-14")))
  expect_true(res$ok)
})

# --- Well flagging ------------------------------------------------------------

good_flag <- function(...) {
  utils::modifyList(list(
    plate_barcode = "MC384-10233",
    wells = "C1, M24",
    action = "exclude",
    reason = "dispense fault confirmed at the bench",
    actor = "LW"
  ), list(...))
}

validate_flag <- function(fields) {
  validate_well_flag(fields, known_plates = EXISTING)
}

test_that("a well-formed exclusion is accepted and wells are parsed", {
  res <- validate_flag(good_flag())

  expect_true(res$ok)
  expect_equal(res$values$wells, c("C1", "M24"))
  expect_equal(res$values$action, "exclude")
})

test_that("wells can be separated by commas or spaces", {
  expect_equal(validate_flag(good_flag(wells = "C1 M24 P3"))$values$wells,
               c("C1", "M24", "P3"))
  expect_equal(validate_flag(good_flag(wells = "c1,m24"))$values$wells,
               c("C1", "M24"))
})

test_that("positions off the plate are refused and named", {
  res <- validate_flag(good_flag(wells = "C1, Q5, A25, M24"))

  expect_false(res$ok)
  # Both bad positions are reported, not just the first.
  expect_match(msgs(res), "Q5")
  expect_match(msgs(res), "A25")
  expect_match(msgs(res), "A1 to P24")
  # And the valid ones are not blamed.
  expect_false(grepl("C1", msgs(res)))
})

test_that("an empty reason is refused, which is the point of the field", {
  res <- validate_flag(good_flag(reason = ""))

  expect_false(res$ok)
  expect_match(msgs(res), "A reason is required")
  expect_match(msgs(res), "audit trail")
})

test_that("a token reason is refused", {
  res <- validate_flag(good_flag(reason = "x"))
  expect_false(res$ok)
  expect_match(msgs(res), "at least 4 characters")
})

test_that("an unattributed change is refused", {
  res <- validate_flag(good_flag(actor = ""))
  expect_false(res$ok)
  expect_match(msgs(res), "initials")
})

test_that("flagging a plate with no data is refused", {
  res <- validate_flag(good_flag(plate_barcode = "MC384-99999"))
  expect_false(res$ok)
  expect_match(msgs(res), "has no data to flag")
})

test_that("a repeated well is refused rather than stored twice", {
  res <- validate_flag(good_flag(wells = "C1, C1, M24"))
  expect_false(res$ok)
  expect_match(msgs(res), "more than once")
})

test_that("an unrecognised action is refused", {
  expect_false(validate_flag(good_flag(action = "delete"))$ok)
  expect_true(validate_flag(good_flag(action = "flag"))$ok)
})

# --- The edit store -------------------------------------------------------------

with_store <- function(code) {
  path <- tempfile(fileext = ".duckdb")
  con <- app_store_connect(path)
  on.exit({
    try(DBI::dbDisconnect(con, shutdown = TRUE), silent = TRUE)
    unlink(path)
  })
  code(con)
}

test_that("registering a run writes the run and an audit entry", {
  with_store(function(con) {
    res <- validate_run(good_run())
    app_register_run(con, res$values, actor = "JK")

    runs <- app_registered_runs(con)
    expect_equal(nrow(runs), 1)
    expect_equal(runs$plate_barcode, "MC384-10240")

    trail <- app_audit_trail(con)
    expect_equal(nrow(trail), 1)
    # who / what / when / why
    expect_equal(trail$Who, "JK")
    expect_equal(trail$What, "register_run")
    expect_equal(trail$Which, "MC384-10240")
    expect_match(trail$Detail, "model ORG-LU-014")
    expect_s3_class(trail$When, "POSIXct")
  })
})

test_that("excluding wells records one audit entry naming every well", {
  with_store(function(con) {
    res <- validate_flag(good_flag(wells = "C1, M24, D1"))
    app_flag_wells(con, res$values)

    state <- well_flag_state(con)
    expect_equal(nrow(state), 3)
    expect_setequal(state$well, c("C1", "M24", "D1"))

    # One act by one person is one line in the trail, not three.
    trail <- app_audit_trail(con)
    expect_equal(nrow(trail), 1)
    expect_equal(trail$What, "exclude_wells")
    expect_match(trail$Why, "dispense fault")
    # Written for a person to read. Appending "ed" to the action gave
    # "excludeed" in the first version.
    expect_equal(trail$Detail, "3 well(s) excluded from the analysis")
    expect_match(trail$Which, "C1")
    expect_match(trail$Which, "M24")
  })
})

test_that("excluded wells are reported as keys the analysis can apply", {
  with_store(function(con) {
    app_flag_wells(con, validate_flag(good_flag(wells = "C1"))$values)
    app_flag_wells(con, validate_flag(
      good_flag(wells = "P3", action = "flag",
                reason = "bubble seen but reading looks fine"))$values)

    # A flag is a note; only an exclusion removes a value from the analysis.
    expect_equal(excluded_well_keys(con), "MC384-10233|C1")
  })
})

test_that("restoring a well is an added row, not a deleted one", {
  with_store(function(con) {
    app_flag_wells(con, validate_flag(good_flag(wells = "C1"))$values)
    expect_length(excluded_well_keys(con), 1)

    app_restore_wells(con, "MC384-10233", "C1",
                      reason = "re-measured and within range", actor = "LW")

    # No longer excluded...
    expect_length(excluded_well_keys(con), 0)
    # ...but the history is intact, which is the property that makes the trail
    # worth anything.
    raw <- DBI::dbGetQuery(con, "SELECT action FROM well_flags ORDER BY row_id")
    expect_equal(raw$action, c("exclude", "restore"))

    trail <- app_audit_trail(con)
    expect_equal(nrow(trail), 2)
    expect_equal(trail$What[1], "restore_wells")     # most recent first
    expect_match(trail$Why[1], "re-measured")
  })
})

test_that("the latest decision about a well wins", {
  with_store(function(con) {
    app_flag_wells(con, validate_flag(
      good_flag(wells = "C1", action = "flag",
                reason = "looks slightly high"))$values)
    app_flag_wells(con, validate_flag(
      good_flag(wells = "C1", action = "exclude",
                reason = "confirmed dispense fault"))$values)

    state <- well_flag_state(con)
    expect_equal(nrow(state), 1)
    expect_equal(state$action, "exclude")
    expect_match(state$reason, "confirmed")
  })
})

test_that("a fresh store is empty rather than missing", {
  with_store(function(con) {
    expect_equal(nrow(app_registered_runs(con)), 0)
    expect_equal(nrow(well_flag_state(con)), 0)
    expect_equal(nrow(app_audit_trail(con)), 0)
    expect_equal(excluded_well_keys(con), character(0))
  })
})

# --- Exclusions reaching the analysis ---------------------------------------------

test_that("applying an exclusion blanks the reading but keeps the well", {
  wells <- data.frame(
    plate_barcode = "MC384-10233",
    well = c("A1", "A2", "A3"),
    rlu = c(100, 200, 300),
    viability_pct = c(50, 60, 70),
    stringsAsFactors = FALSE
  )
  got <- apply_exclusions(wells, "MC384-10233|A2")

  # The row stays, so the well shows on a heatmap as excluded rather than as
  # a hole, and well counts still reconcile between steps.
  expect_equal(nrow(got), 3)
  expect_equal(got$excluded, c(FALSE, TRUE, FALSE))
  expect_true(is.na(got$rlu[2]))
  expect_true(is.na(got$viability_pct[2]))
  expect_equal(got$rlu[c(1, 3)], c(100, 300))
})

test_that("excluding a control well changes the QC verdict it feeds", {
  skip_if_not(file.exists(project_root("data", "raw", "reader_exports")),
              "packet not mounted")
  source_r("qc.R")

  # The end-to-end property the app rests on: an exclusion must actually move
  # the numbers, through the same functions the pipeline uses.
  grid <- expand.grid(well_row = LETTERS[1:16], well_col = 1:24,
                      stringsAsFactors = FALSE)
  grid$well_type <- ifelse(grid$well_col <= 2, "vehicle",
                    ifelse(grid$well_col >= 23, "positive_control", "treatment"))
  grid$rlu <- ifelse(grid$well_type == "vehicle", 200000,
              ifelse(grid$well_type == "positive_control", 5000, 100000))
  grid$well <- paste0(grid$well_row, grid$well_col)
  grid$plate_barcode <- "MC384-10233"
  grid$viability_pct <- NA_real_

  before <- plate_qc(grid)
  # One wild vehicle well is enough to fail a plate that was otherwise clean.
  grid$rlu[grid$well == "A1"] <- 20000
  with_outlier <- plate_qc(grid)
  after <- plate_qc(apply_exclusions(grid, "MC384-10233|A1"))

  expect_true(before$qc_pass)
  expect_false(with_outlier$qc_pass)
  expect_true(after$qc_pass)
  expect_equal(after$wells_excluded, 1)
})
