# Validation rules for technician input.
#
# Deliberately free of Shiny: these are plain functions over plain values,
# returning the list of things wrong with an input. That is what makes them
# testable without driving a browser, and it keeps the rules in one place
# rather than scattered through observers.
#
# Every rule returns a message written for a bench scientist: what is wrong,
# what was expected, and -- where the input is nearly right -- what it will be
# stored as. A message like "invalid input" fails the person using the app.
#
# The division of labour with R/canonicalize.R matters. Canonicalization
# reshapes formatting it can reshape unambiguously (case, separators, zero
# padding) and raises on anything else. Validation decides whether a value is
# *acceptable*, which includes questions canonicalization cannot answer: does
# this model exist, is this barcode already registered, do these dates make
# sense in order. See DECISIONS.md A4.

source(file.path(Sys.getenv("PROJECT_ROOT", unset = "."), "R", "canonicalize.R"))

# A reason has to say something. Four characters rejects "" and "x" while
# accepting a terse but real "bubble"; the point is to stop an empty-string
# reason being stored, not to police prose.
MIN_REASON_CHARS <- 4

# How far past "today" a date may sit before it is called impossible. See the
# use site: this absorbs the timezone gap between the container and the bench.
FUTURE_DATE_SLACK_DAYS <- 1

#' Canonicalize without raising, for validation.
#'
#' @return list(ok, value, message)
.try_canonical <- function(fn, x, what, expected) {
  if (is.null(x) || length(x) != 1 || is.na(x) || !nzchar(trimws(x))) {
    return(list(ok = FALSE, value = NA_character_,
                message = sprintf("%s is required.", what)))
  }
  out <- try(fn(x), silent = TRUE)
  if (inherits(out, "try-error") || is.na(out)) {
    return(list(ok = FALSE, value = NA_character_,
                message = sprintf("%s '%s' is not a recognised format. %s",
                                  what, trimws(x), expected)))
  }
  list(ok = TRUE, value = out, message = NA_character_)
}

#' Coerce a date-ish input to Date without raising.
.try_date <- function(x, what) {
  if (is.null(x) || length(x) != 1 || all(is.na(x)) ||
      (is.character(x) && !nzchar(trimws(x)))) {
    return(list(ok = FALSE, value = as.Date(NA),
                message = sprintf("%s is required.", what)))
  }
  # as.Date() on an unrecognised string raises rather than returning NA, and
  # the error is not a warning so suppressWarnings does not catch it. Left
  # unguarded, a typo in a date field crashes the app instead of producing the
  # clear message the input is supposed to get.
  d <- if (inherits(x, "Date")) {
    x
  } else {
    tryCatch(as.Date(trimws(as.character(x))),
             error = function(e) as.Date(NA),
             warning = function(w) as.Date(NA))
  }
  if (length(d) != 1 || is.na(d)) {
    return(list(ok = FALSE, value = as.Date(NA),
                message = sprintf("%s '%s' is not a valid date. Use YYYY-MM-DD.",
                                  what, as.character(x))))
  }
  list(ok = TRUE, value = d, message = NA_character_)
}

#' Validate a new plate run registration.
#'
#' @param fields list with plate_barcode, model_id, layout_id, seeded_date,
#'   treated_date, read_date, operator, notes
#' @param known_models model IDs from the registry
#' @param known_layouts layout IDs from the layouts table
#' @param existing_barcodes barcodes already registered or already present in
#'   the pipeline's data
#' @param today the date to treat as now; injectable so tests do not drift
#' @return list(ok, errors = data.frame(field, message), values = list(...))
validate_run_registration <- function(fields,
                                      known_models = character(0),
                                      known_layouts = character(0),
                                      existing_barcodes = character(0),
                                      today = Sys.Date()) {
  errors <- list()
  values <- list()
  add <- function(field, message) {
    errors[[length(errors) + 1L]] <<- data.frame(
      field = field, message = message, stringsAsFactors = FALSE)
  }

  # --- plate barcode
  bc <- .try_canonical(canonicalize_plate_barcode, fields$plate_barcode,
                       "Plate barcode",
                       "Expected eight digits in the form MC384-10233.")
  if (!bc$ok) {
    add("plate_barcode", bc$message)
  } else {
    values$plate_barcode <- bc$value
    if (bc$value %in% existing_barcodes) {
      # The most likely real mistake: re-registering a plate, which would
      # create two runs for one barcode and make the plate ambiguous
      # everywhere downstream.
      add("plate_barcode",
          sprintf("Plate %s is already registered. Open the existing run instead of creating a second one.",
                  bc$value))
    } else if (!identical(trimws(fields$plate_barcode), bc$value)) {
      # Accepted, but say what will be stored, so a technician is never
      # surprised by a value they did not type.
      values$plate_barcode_note <- sprintf("Stored as %s.", bc$value)
    }
  }

  # --- model
  mid <- .try_canonical(canonicalize_model_id, fields$model_id, "Model ID",
                        "Expected a form like ORG-LU-014.")
  if (!mid$ok) {
    add("model_id", mid$message)
  } else {
    values$model_id <- mid$value
    if (length(known_models) > 0 && !(mid$value %in% known_models)) {
      # Shape is right, identity is not. Refused rather than created: a model
      # the registry has never heard of is either a typo or a missing
      # registration, and both need a person (D5).
      add("model_id",
          sprintf("Model %s is not in the model registry. Check the ID, or have the model registered first.",
                  mid$value))
    }
  }

  # --- layout
  lay <- .try_canonical(canonicalize_layout_id, fields$layout_id, "Layout",
                        "Expected a form like LAYOUT-A.")
  if (!lay$ok) {
    add("layout_id", lay$message)
  } else {
    values$layout_id <- lay$value
    if (length(known_layouts) > 0 && !(lay$value %in% known_layouts)) {
      add("layout_id",
          sprintf("Layout %s is not defined. Known layouts: %s.",
                  lay$value, paste(sort(known_layouts), collapse = ", ")))
    }
  }

  # --- dates
  seeded <- .try_date(fields$seeded_date, "Seeding date")
  treated <- .try_date(fields$treated_date, "Treatment date")
  # The read date is optional: a run is registered before the plate is read.
  read_given <- !is.null(fields$read_date) && length(fields$read_date) == 1 &&
    !all(is.na(fields$read_date)) &&
    !(is.character(fields$read_date) && !nzchar(trimws(fields$read_date)))
  readd <- if (read_given) .try_date(fields$read_date, "Read date")
           else list(ok = TRUE, value = as.Date(NA), message = NA_character_)

  for (d in list(seeded, treated, readd)) {
    if (!d$ok) add("dates", d$message)
  }

  if (seeded$ok) values$seeded_date <- seeded$value
  if (treated$ok) values$treated_date <- treated$value
  if (readd$ok) values$read_date <- readd$value

  # Order is the rule worth having: a plate cannot be treated before it was
  # seeded or read before it was treated. This is the check that caught the
  # run sheet's mixed date formats, so it earns its place.
  if (seeded$ok && treated$ok && treated$value < seeded$value) {
    add("dates", sprintf("Treatment date (%s) is before the seeding date (%s).",
                         treated$value, seeded$value))
  }
  if (treated$ok && readd$ok && !is.na(readd$value) &&
      readd$value < treated$value) {
    add("dates", sprintf("Read date (%s) is before the treatment date (%s).",
                         readd$value, treated$value))
  }
  for (nm in c("Seeding", "Treatment", "Read")) {
    d <- switch(nm, Seeding = seeded, Treatment = treated, Read = readd)
    # One day of slack. The container runs UTC while the technician's
    # calendar is local, so a date that is legitimately "today" at the bench
    # can be tomorrow to the server, or the reverse. Rejecting a correct date
    # as impossible is worse here than accepting one day of drift, which no
    # real mistake fits inside.
    if (d$ok && !is.na(d$value) && d$value > today + FUTURE_DATE_SLACK_DAYS) {
      add("dates", sprintf("%s date (%s) is in the future.", nm, d$value))
    }
  }

  # --- operator
  op <- fields$operator
  if (is.null(op) || length(op) != 1 || is.na(op) || !nzchar(trimws(op))) {
    add("operator", "Operator initials are required.")
  } else {
    values$operator <- trimws(op)
  }

  values$notes <- if (is.null(fields$notes)) "" else trimws(fields$notes)

  errors_df <- if (length(errors) == 0) {
    data.frame(field = character(0), message = character(0),
               stringsAsFactors = FALSE)
  } else {
    do.call(rbind, errors)
  }

  list(ok = nrow(errors_df) == 0, errors = errors_df, values = values)
}

#' Validate a well flag or exclusion.
#'
#' @param fields list with plate_barcode, wells (character vector or
#'   comma/space separated string), action, reason, actor
#' @param known_plates plates present in the data
validate_well_flag <- function(fields, known_plates = character(0)) {
  errors <- list()
  values <- list()
  add <- function(field, message) {
    errors[[length(errors) + 1L]] <<- data.frame(
      field = field, message = message, stringsAsFactors = FALSE)
  }

  bc <- .try_canonical(canonicalize_plate_barcode, fields$plate_barcode,
                       "Plate barcode",
                       "Expected eight digits in the form MC384-10233.")
  if (!bc$ok) {
    add("plate_barcode", bc$message)
  } else {
    values$plate_barcode <- bc$value
    if (length(known_plates) > 0 && !(bc$value %in% known_plates)) {
      add("plate_barcode",
          sprintf("Plate %s has no data to flag. Register and read it first.",
                  bc$value))
    }
  }

  wells <- fields$wells
  if (length(wells) == 1 && is.character(wells)) {
    wells <- trimws(strsplit(wells, "[,;[:space:]]+")[[1]])
    wells <- wells[nzchar(wells)]
  }
  if (length(wells) == 0) {
    add("wells", "Select at least one well.")
  } else {
    wells <- toupper(wells)
    bad <- wells[!grepl("^[A-P](?:[1-9]|1[0-9]|2[0-4])$", wells)]
    if (length(bad) > 0) {
      add("wells", sprintf("Not valid 384-well positions: %s. Wells run A1 to P24.",
                           paste(unique(bad), collapse = ", ")))
    }
    dupes <- unique(wells[duplicated(wells)])
    if (length(dupes) > 0) {
      add("wells", sprintf("Listed more than once: %s.",
                           paste(dupes, collapse = ", ")))
    }
    values$wells <- unique(wells)
  }

  action <- fields$action
  if (is.null(action) || !(action %in% c("flag", "exclude"))) {
    add("action", "Choose whether to flag the well or exclude it from analysis.")
  } else {
    values$action <- action
  }

  # The reason is the requirement, not a courtesy field: an exclusion without
  # one is indistinguishable from data loss six months later (A2).
  reason <- fields$reason
  if (is.null(reason) || length(reason) != 1 || is.na(reason) ||
      !nzchar(trimws(reason))) {
    add("reason", "A reason is required. It is stored with the exclusion and shown in the audit trail.")
  } else if (nchar(trimws(reason)) < MIN_REASON_CHARS) {
    add("reason", sprintf("Give a reason of at least %d characters, so it still means something to someone reading it later.",
                          MIN_REASON_CHARS))
  } else {
    values$reason <- trimws(reason)
  }

  actor <- fields$actor
  if (is.null(actor) || length(actor) != 1 || is.na(actor) ||
      !nzchar(trimws(actor))) {
    add("actor", "Enter your initials so the change can be attributed.")
  } else {
    values$actor <- trimws(actor)
  }

  errors_df <- if (length(errors) == 0) {
    data.frame(field = character(0), message = character(0),
               stringsAsFactors = FALSE)
  } else {
    do.call(rbind, errors)
  }

  list(ok = nrow(errors_df) == 0, errors = errors_df, values = values)
}
