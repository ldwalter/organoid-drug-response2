# Canonicalization of units and compound names.
#
# The layout spreadsheet was maintained by hand and spells the same things
# several ways. Nothing here guesses: units are normalized by character, and
# compound names are resolved through an explicit alias table in
# config/compound_aliases.csv. An unknown alias is an error, so a genuinely
# new compound cannot enter the database under a typo. See DECISIONS.md D11.

CANONICAL_CONC_UNIT <- "uM"

# --- Identifiers ------------------------------------------------------------
#
# Canonical formats are from docs/data_guide.md:
#   model    ORG-<2-letter tissue code>-<3 digits>   ORG-LU-014
#   plate    MC384-<5 digits>                        MC384-10233
#   layout   LAYOUT-<letter>                         LAYOUT-B
#
# These were typed by people. Canonicalization is information-preserving --
# case, separators and zero-padding only -- and never invents or changes a
# digit. Identity is checked separately, against the registry: an ID that
# canonicalizes cleanly but names no known model is rejected, not repaired.
# See DECISIONS.md D6 and A4.

#' Strip separators and upper-case, leaving only alphanumerics.
.squash_id <- function(x) {
  toupper(gsub("[^A-Za-z0-9]", "", trimws(as.character(x))))
}

#' Canonicalize a plate barcode.
#'
#' Handles lower case, a space or no separator at all, and trailing
#' whitespace: mc384-10234, "MC384 10235", MC38410236, "MC384-10237 ".
canonicalize_plate_barcode <- function(x) {
  squashed <- .squash_id(x)
  m <- regmatches(squashed, regexec("^MC384([0-9]{5})$", squashed))

  vapply(seq_along(squashed), function(i) {
    if (is.na(squashed[i]) || !nzchar(squashed[i])) return(NA_character_)
    if (length(m[[i]]) != 2) {
      stop("Plate barcode does not fit MC384-<5 digits>: '", x[i], "'",
           call. = FALSE)
    }
    paste0("MC384-", m[[i]][2])
  }, character(1))
}

#' Canonicalize a model identifier.
#'
#' Handles underscores, missing separators and missing zero-padding:
#' org_lu_22 -> ORG-LU-022, ORG-CR-31 -> ORG-CR-031, ORGPA007 -> ORG-PA-007.
canonicalize_model_id <- function(x) {
  squashed <- .squash_id(x)
  m <- regmatches(squashed, regexec("^ORG([A-Z]{2})([0-9]{1,3})$", squashed))

  vapply(seq_along(squashed), function(i) {
    if (is.na(squashed[i]) || !nzchar(squashed[i])) return(NA_character_)
    if (length(m[[i]]) != 3) {
      stop("Model ID does not fit ORG-<tissue>-<digits>: '", x[i], "'",
           call. = FALSE)
    }
    # Zero-padding is a formatting fix, not a guess: ORG-CR-31 and ORG-CR-031
    # are the same three-digit number written two ways.
    sprintf("ORG-%s-%03d", m[[i]][2], as.integer(m[[i]][3]))
  }, character(1))
}

#' Canonicalize a layout identifier.
#'
#' Handles a bare letter and either case: A, "Layout A", "layout b", LAYOUT-B.
canonicalize_layout_id <- function(x) {
  squashed <- .squash_id(x)
  squashed <- sub("^LAYOUT", "", squashed)

  vapply(seq_along(squashed), function(i) {
    if (is.na(squashed[i]) || !nzchar(squashed[i])) return(NA_character_)
    if (!grepl("^[A-Z]$", squashed[i])) {
      stop("Layout ID does not fit LAYOUT-<letter>: '", x[i], "'",
           call. = FALSE)
    }
    paste0("LAYOUT-", squashed[i])
  }, character(1))
}

#' Normalize a unit string.
#'
#' The spreadsheet uses three different characters for "micro": the micro sign
#' U+00B5, ASCII "u", and Greek small letter mu U+03BC. Byte comparison treats
#' those as three distinct units, so they are folded to ASCII "u" first.
normalize_unit <- function(x) {
  u <- trimws(as.character(x))
  u <- gsub("\u00b5", "u", u, fixed = TRUE)   # MICRO SIGN
  u <- gsub("\u03bc", "u", u, fixed = TRUE)   # GREEK SMALL LETTER MU
  u <- gsub("\\s+", " ", u)
  u
}

# Multiplier to convert a concentration into CANONICAL_CONC_UNIT (uM).
# "% v/v" is deliberately absent: it is not a molar unit, and the vehicle
# control's 0.1 % v/v must not be silently reinterpreted as 0.1 uM.
.CONC_FACTORS <- c("mM" = 1000, "uM" = 1, "nM" = 1e-3, "pM" = 1e-6)

#' Is this unit a molar concentration we can convert?
is_molar_unit <- function(unit) {
  normalize_unit(unit) %in% names(.CONC_FACTORS)
}

#' Convert a concentration to uM.
#'
#' @return numeric uM, or NA for a non-molar unit such as "% v/v"
#' @details Errors on an unrecognised unit rather than returning NA, so a new
#'   unit string in the spreadsheet stops the run instead of quietly voiding
#'   every concentration that uses it.
conc_to_um <- function(value, unit) {
  stopifnot(length(value) == length(unit))
  u <- normalize_unit(unit)
  out <- rep(NA_real_, length(value))

  known <- u %in% names(.CONC_FACTORS)
  non_molar <- u %in% c("% v/v", "%v/v", "% V/V")
  unrecognised <- !known & !non_molar & !is.na(u) & nzchar(u)

  if (any(unrecognised)) {
    stop("Unrecognised concentration unit(s): ",
         paste(sprintf("'%s'", unique(u[unrecognised])), collapse = ", "),
         call. = FALSE)
  }

  out[known] <- as.numeric(value[known]) * unname(.CONC_FACTORS[u[known]])
  out
}

#' Load the compound alias table.
load_compound_aliases <- function(path = "config/compound_aliases.csv") {
  if (!file.exists(path)) {
    stop("Compound alias table not found: ", path, call. = FALSE)
  }
  aliases <- utils::read.csv(path, stringsAsFactors = FALSE,
                             colClasses = "character", na.strings = NULL)
  required <- c("alias", "canonical_name", "well_type")
  missing <- setdiff(required, names(aliases))
  if (length(missing) > 0) {
    stop(path, ": missing column(s) ", paste(missing, collapse = ", "),
         call. = FALSE)
  }
  aliases$alias <- trimws(aliases$alias)
  aliases$canonical_name <- trimws(aliases$canonical_name)
  aliases$well_type <- trimws(aliases$well_type)

  dup <- aliases$alias[duplicated(aliases$alias)]
  if (length(dup) > 0) {
    stop(path, ": duplicate alias(es) ", paste(unique(dup), collapse = ", "),
         call. = FALSE)
  }
  aliases
}

#' Resolve raw compound strings to canonical names and well types.
#'
#' @param x character vector of names or plate-map codes as written
#' @return data frame with compound (NA for media-only) and well_type
#' @details Matching is exact after trimming, with a case-insensitive retry.
#'   No fuzzy or nearest-match repair: snapping an unknown string to the
#'   closest known compound is how a screen silently gets attributed to the
#'   wrong drug.
canonicalize_compound <- function(x, aliases = load_compound_aliases()) {
  raw <- trimws(as.character(x))

  idx <- match(raw, aliases$alias)
  retry <- is.na(idx) & !is.na(raw)
  if (any(retry)) {
    idx[retry] <- match(tolower(raw[retry]), tolower(aliases$alias))
  }

  unknown <- unique(raw[is.na(idx) & nzchar(raw) & !is.na(raw)])
  if (length(unknown) > 0) {
    stop("Unknown compound name(s): ",
         paste(sprintf("'%s'", unknown), collapse = ", "),
         ". Add them to config/compound_aliases.csv if they are real.",
         call. = FALSE)
  }

  canonical <- aliases$canonical_name[idx]
  data.frame(
    compound  = ifelse(is.na(canonical) | canonical == "", NA_character_,
                       canonical),
    well_type = aliases$well_type[idx],
    stringsAsFactors = FALSE
  )
}
