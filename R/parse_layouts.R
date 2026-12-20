# Parser for plate_layouts.xlsx.
#
# The workbook was formatted for people: a title, a CONTROLS block, a
# TREATMENTS block whose row pairs use merged cells, a free-text notes block,
# and a separate visual plate map. Headers are not on row 1 and the two
# layout sheets put their sections on different rows.
#
# Two decisions shape this file:
#
#  1. Sections are located by scanning column A for their heading, not by
#     hard-coded row numbers, because LAYOUT-A and LAYOUT-B differ (LAYOUT-B
#     has five control rows to LAYOUT-A's two, shifting everything below).
#
#  2. Both halves of each sheet are parsed and cross-checked. The TREATMENTS
#     table says which compound each row pair carries and over which columns;
#     the visual plate map says the same thing per well. They are maintained
#     by hand and could disagree, so a mismatch is an error rather than a
#     silent preference for one of them.

# Resolved against PROJECT_ROOT rather than the working directory: the
# pipeline runs from the repo root, testthat runs from tests/testthat, and
# Shiny runs from app/. Each entrypoint sets PROJECT_ROOT; "." is the fallback
# for the repo root itself.
source(file.path(Sys.getenv("PROJECT_ROOT", unset = "."), "R", "canonicalize.R"))

# Which end of each block holds the top concentration. Taken from the Notes
# text on each sheet and hard-coded deliberately: parsing prose is brittle,
# and inferring direction from signal would fail on exactly the flat curves
# that matter most. See DECISIONS.md D9.
LAYOUT_DIRECTION <- list(
  "LAYOUT-A" = list(
    highest_in_first_column = TRUE,
    source_note = paste(
      "Highest concentration in the FIRST column of each block",
      "(col 3 and col 13), then stepping down."
    )
  ),
  "LAYOUT-B" = list(
    highest_in_first_column = FALSE,
    source_note = paste(
      "LOWEST concentration in the first column of each block",
      "(col 2 and col 14); concentration increases left to right."
    )
  )
)

PLATE_ROW_LETTERS <- LETTERS[1:16]

# --- Low-level helpers ------------------------------------------------------

#' Read one worksheet as a character matrix, with no header interpretation.
.read_sheet_matrix <- function(path, sheet) {
  tbl <- readxl::read_excel(path, sheet = sheet, col_names = FALSE,
                            col_types = "text", .name_repair = "minimal",
                            progress = FALSE)
  m <- as.matrix(tbl)
  dimnames(m) <- NULL
  m
}

#' Locate the single row whose column A matches a heading.
.section_row <- function(m, pattern, sheet) {
  col_a <- trimws(m[, 1])
  hits <- which(grepl(pattern, col_a, ignore.case = TRUE) & !is.na(col_a))
  if (length(hits) == 0) {
    stop(sheet, ": no section heading matching /", pattern, "/ in column A",
         call. = FALSE)
  }
  if (length(hits) > 1) {
    stop(sheet, ": section heading /", pattern, "/ found on ", length(hits),
         " rows (", paste(hits, collapse = ", "), ")", call. = FALSE)
  }
  hits
}

#' Rows of a block that starts two rows below `start` and ends at the first
#' blank column A.
.block_rows <- function(m, start) {
  out <- integer(0)
  r <- start + 2
  while (r <= nrow(m)) {
    v <- trimws(m[r, 1])
    if (is.na(v) || !nzchar(v)) break
    out <- c(out, r)
    r <- r + 1
  }
  out
}

#' Turn a header row into a lookup from column label to column index.
.header_index <- function(m, header_row) {
  labs <- trimws(m[header_row, ])
  keep <- !is.na(labs) & nzchar(labs)
  stats::setNames(which(keep), labs[keep])
}

#' Column index for the first header label that matches any of `candidates`.
.col_for <- function(idx, candidates, sheet, what) {
  for (cand in candidates) {
    hit <- which(tolower(names(idx)) == tolower(cand))
    if (length(hit) == 1) return(unname(idx[hit]))
  }
  stop(sheet, ": no column headed any of ",
       paste(sprintf("'%s'", candidates), collapse = ", "),
       " (looking for ", what, ")", call. = FALSE)
}

#' Expand "1-2", "23-24", "12", "A-P", "I-P" into the values they cover.
#'
#' The spreadsheet uses en dashes, which is why they are folded to hyphens
#' before matching.
.parse_range <- function(x) {
  s <- gsub("\u2013|\u2014|\u2212", "-", trimws(as.character(x)))
  s <- gsub("\\s", "", s)

  if (grepl("^[0-9]+-[0-9]+$", s)) {
    p <- as.integer(strsplit(s, "-", fixed = TRUE)[[1]])
    return(p[1]:p[2])
  }
  if (grepl("^[0-9]+$", s)) return(as.integer(s))
  if (grepl("^[A-P]-[A-P]$", s)) {
    p <- strsplit(s, "-", fixed = TRUE)[[1]]
    return(PLATE_ROW_LETTERS[match(p[1], PLATE_ROW_LETTERS):
                             match(p[2], PLATE_ROW_LETTERS)])
  }
  if (grepl("^[A-P]$", s)) return(s)

  stop("Unparseable range: '", x, "'", call. = FALSE)
}

#' Read a dilution written as "3-fold" (Layout A) or "1:3" (Layout B).
.parse_dilution <- function(x) {
  s <- tolower(trimws(as.character(x)))
  if (grepl("^[0-9.]+-fold$", s)) return(as.numeric(sub("-fold$", "", s)))
  if (grepl("^1:[0-9.]+$", s))    return(as.numeric(sub("^1:", "", s)))
  stop("Unparseable dilution: '", x, "'", call. = FALSE)
}

# --- Section parsers --------------------------------------------------------

.parse_controls <- function(m, sheet) {
  start <- .section_row(m, "^CONTROLS$", sheet)
  rows <- .block_rows(m, start)
  idx <- .header_index(m, start + 1)

  c_cols <- .col_for(idx, "Columns", sheet, "control columns")
  c_rows <- .col_for(idx, "Rows", sheet, "control rows")
  c_what <- .col_for(idx, "Content", sheet, "control content")
  c_conc <- .col_for(idx, "Conc", sheet, "control concentration")
  c_unit <- .col_for(idx, "Units", sheet, "control units")

  out <- list()
  for (r in rows) {
    cols <- .parse_range(m[r, c_cols])
    rws  <- .parse_range(m[r, c_rows])
    out[[length(out) + 1]] <- data.frame(
      well_row    = rep(rws, each = length(cols)),
      well_col    = rep(cols, times = length(rws)),
      content_raw = trimws(m[r, c_what]),
      conc_raw    = suppressWarnings(as.numeric(m[r, c_conc])),
      unit_raw    = trimws(m[r, c_unit]),
      stringsAsFactors = FALSE
    )
  }
  do.call(rbind, out)
}

.parse_treatments <- function(m, sheet) {
  start <- .section_row(m, "^TREATMENTS$", sheet)
  rows <- .block_rows(m, start)
  idx <- .header_index(m, start + 1)

  c_rows <- .col_for(idx, "Plate rows", sheet, "treatment plate rows")
  c_cmpd <- .col_for(idx, "Compound", sheet, "compound")
  # Layout A heads this "Top conc"; Layout B heads it "Max conc".
  c_top  <- .col_for(idx, c("Top conc", "Max conc"), sheet, "top concentration")
  c_unit <- .col_for(idx, "Units", sheet, "treatment units")
  c_dil  <- .col_for(idx, "Dilution", sheet, "dilution")
  c_b1   <- .col_for(idx, "Block 1 cols", sheet, "block 1 columns")
  c_b2   <- .col_for(idx, "Block 2 cols", sheet, "block 2 columns")

  raw <- data.frame(
    well_row  = trimws(m[rows, c_rows]),
    compound  = trimws(m[rows, c_cmpd]),
    top_conc  = suppressWarnings(as.numeric(m[rows, c_top])),
    unit_raw  = trimws(m[rows, c_unit]),
    dilution  = trimws(m[rows, c_dil]),
    block1    = trimws(m[rows, c_b1]),
    block2    = trimws(m[rows, c_b2]),
    stringsAsFactors = FALSE
  )

  # Row pairs are merged cells: readxl puts the value in the first row of the
  # pair and NA in the second. Carry the compound and its settings down.
  if (is.na(raw$compound[1]) || !nzchar(raw$compound[1])) {
    stop(sheet, ": first TREATMENTS row has no compound; cannot fill merged ",
         "cells downward", call. = FALSE)
  }
  for (i in seq_len(nrow(raw))) {
    if (is.na(raw$compound[i]) || !nzchar(raw$compound[i])) {
      raw[i, c("compound", "top_conc", "unit_raw", "dilution",
               "block1", "block2")] <-
        raw[i - 1, c("compound", "top_conc", "unit_raw", "dilution",
                     "block1", "block2")]
    }
  }

  if (!identical(raw$well_row, PLATE_ROW_LETTERS)) {
    stop(sheet, ": TREATMENTS block does not cover rows A-P exactly (found ",
         paste(raw$well_row, collapse = ","), ")", call. = FALSE)
  }

  # Each compound should occupy exactly one pair of adjacent rows. A compound
  # appearing on three rows, or on two non-adjacent ones, means the fill-down
  # above crossed a boundary.
  runs <- rle(raw$compound)
  if (any(runs$lengths != 2)) {
    bad <- runs$values[runs$lengths != 2]
    stop(sheet, ": compound(s) not occupying exactly one row pair: ",
         paste(sprintf("%s (%d rows)", bad, runs$lengths[runs$lengths != 2]),
               collapse = ", "), call. = FALSE)
  }
  raw
}

.parse_plate_map <- function(m, sheet) {
  start <- .section_row(m, "^PLATE MAP", sheet)

  col_header <- suppressWarnings(as.integer(trimws(m[start + 1, 2:25])))
  if (!identical(col_header, 1:24)) {
    stop(sheet, ": plate map column header is not 1-24", call. = FALSE)
  }

  map_rows <- (start + 2):(start + 17)
  if (max(map_rows) > nrow(m)) {
    stop(sheet, ": plate map has fewer than 16 rows", call. = FALSE)
  }

  got_letters <- trimws(m[map_rows, 1])
  if (!identical(got_letters, PLATE_ROW_LETTERS)) {
    stop(sheet, ": plate map rows are not A-P (found ",
         paste(got_letters, collapse = ","), ")", call. = FALSE)
  }

  codes <- m[map_rows, 2:25]
  data.frame(
    well_row = rep(PLATE_ROW_LETTERS, times = 24),
    well_col = rep(1:24, each = 16),
    code     = trimws(as.vector(codes)),
    stringsAsFactors = FALSE
  )
}

.parse_revision <- function(m, sheet) {
  line <- trimws(m[2, 1])
  rev <- suppressWarnings(as.integer(sub(".*Rev[ ]*([0-9]+).*", "\\1", line)))
  date <- regmatches(line, regexpr("[0-9]{4}-[0-9]{2}-[0-9]{2}", line))
  data.frame(
    layout_id     = sheet,
    revision      = if (length(rev) && !is.na(rev)) rev else NA_integer_,
    revised_on    = if (length(date)) as.Date(date) else as.Date(NA),
    revision_note = line,
    stringsAsFactors = FALSE
  )
}

# --- Cross-check ------------------------------------------------------------

#' Compare the definition tables against the visual plate map.
#'
#' Pulled out of parse_layout_sheet so it can be tested directly: building a
#' deliberately inconsistent .xlsx fixture would be far more work than
#' fabricating the two data frames it compares.
#'
#' @param wells     well definitions, with well / well_type / compound
#' @param plate_map map-derived wells, with well / map_well_type / map_compound
#' @return the disagreeing rows; zero rows means the two halves agree
crosscheck_plate_map <- function(wells, plate_map) {
  check <- merge(
    wells[, c("well", "well_type", "compound")],
    plate_map[, c("well", "map_well_type", "map_compound")],
    by = "well", all = TRUE
  )

  # NA == NA must count as agreement: media-only wells legitimately have no
  # compound on either side.
  same <- function(a, b) {
    (is.na(a) & is.na(b)) | (!is.na(a) & !is.na(b) & a == b)
  }

  check[!(same(check$compound, check$map_compound) &
          same(check$well_type, check$map_well_type)), ]
}

# --- Assembly ---------------------------------------------------------------

#' Parse one layout sheet into a well-level definition.
#'
#' @return list(wells, revision, n_points)
parse_layout_sheet <- function(path, sheet, aliases = load_compound_aliases()) {
  if (!sheet %in% names(LAYOUT_DIRECTION)) {
    stop("No concentration direction configured for sheet '", sheet,
         "'. Add it to LAYOUT_DIRECTION with the Notes text it came from.",
         call. = FALSE)
  }
  direction <- LAYOUT_DIRECTION[[sheet]]
  m <- .read_sheet_matrix(path, sheet)

  controls   <- .parse_controls(m, sheet)
  treatments <- .parse_treatments(m, sheet)
  plate_map  <- .parse_plate_map(m, sheet)

  # --- Controls, from the controls table ---
  ctrl_ids <- canonicalize_compound(controls$content_raw, aliases)
  control_wells <- data.frame(
    well_row      = controls$well_row,
    well_col      = controls$well_col,
    well_type     = ctrl_ids$well_type,
    compound      = ctrl_ids$compound,
    conc_raw      = controls$conc_raw,
    unit_raw      = controls$unit_raw,
    conc_um       = conc_to_um(controls$conc_raw, controls$unit_raw),
    block         = NA_integer_,
    dose_rank     = NA_integer_,
    dilution      = NA_real_,
    stringsAsFactors = FALSE
  )

  # --- Treatments, expanded across both blocks ---
  n_points <- NULL
  treat_list <- list()
  for (i in seq_len(nrow(treatments))) {
    tr <- treatments[i, ]
    factor_ <- .parse_dilution(tr$dilution)

    for (blk in 1:2) {
      cols <- .parse_range(if (blk == 1) tr$block1 else tr$block2)
      n <- length(cols)

      if (is.null(n_points)) n_points <- n
      if (n != n_points) {
        stop(sheet, ", ", tr$compound, " block ", blk, ": ", n,
             " concentration points but ", n_points,
             " elsewhere on this sheet", call. = FALSE)
      }

      # Position within the block, counted from the top concentration.
      step <- if (direction$highest_in_first_column) {
        seq_len(n) - 1L
      } else {
        rev(seq_len(n) - 1L)
      }

      treat_list[[length(treat_list) + 1]] <- data.frame(
        well_row  = tr$well_row,
        well_col  = cols,
        well_type = "treatment",
        compound  = canonicalize_compound(tr$compound, aliases)$compound,
        conc_raw  = tr$top_conc / factor_^step,
        unit_raw  = tr$unit_raw,
        conc_um   = conc_to_um(tr$top_conc / factor_^step,
                               rep(tr$unit_raw, n)),
        block     = as.integer(blk),
        dose_rank = as.integer(step + 1L),
        dilution  = factor_,
        stringsAsFactors = FALSE
      )
    }
  }
  treatment_wells <- do.call(rbind, treat_list)

  wells <- rbind(control_wells, treatment_wells)
  wells$layout_id <- sheet
  wells$well <- paste0(wells$well_row, wells$well_col)

  # --- Completeness and uniqueness ---
  dupes <- wells$well[duplicated(wells$well)]
  if (length(dupes) > 0) {
    stop(sheet, ": well(s) defined more than once: ",
         paste(sort(unique(dupes)), collapse = ", "), call. = FALSE)
  }
  expected <- paste0(rep(PLATE_ROW_LETTERS, times = 24), rep(1:24, each = 16))
  missing <- setdiff(expected, wells$well)
  if (length(missing) > 0) {
    stop(sheet, ": ", length(missing), " well(s) undefined, e.g. ",
         paste(utils::head(sort(missing), 5), collapse = ", "), call. = FALSE)
  }

  # --- Cross-check against the visual plate map ---
  map_ids <- canonicalize_compound(plate_map$code, aliases)
  plate_map$map_compound  <- map_ids$compound
  plate_map$map_well_type <- map_ids$well_type
  plate_map$well <- paste0(plate_map$well_row, plate_map$well_col)

  disagree <- crosscheck_plate_map(wells, plate_map)

  if (nrow(disagree) > 0) {
    stop(sheet, ": the TREATMENTS/CONTROLS tables and the visual plate map ",
         "disagree on ", nrow(disagree), " well(s), e.g. ",
         paste(sprintf("%s (table: %s/%s, map: %s/%s)",
                       utils::head(disagree$well, 3),
                       utils::head(disagree$well_type, 3),
                       utils::head(disagree$compound, 3),
                       utils::head(disagree$map_well_type, 3),
                       utils::head(disagree$map_compound, 3)),
               collapse = "; "), call. = FALSE)
  }

  wells <- wells[order(match(wells$well_row, PLATE_ROW_LETTERS), wells$well_col), ]
  rownames(wells) <- NULL

  list(
    wells    = wells[, c("layout_id", "well", "well_row", "well_col",
                         "well_type", "compound", "conc_raw", "unit_raw",
                         "conc_um", "block", "dose_rank", "dilution")],
    revision = .parse_revision(m, sheet),
    n_points = n_points,
    direction_note = direction$source_note
  )
}

#' Parse the workbook's change log sheet.
parse_change_log <- function(path, sheet = "Change log") {
  m <- .read_sheet_matrix(path, sheet)
  idx <- .header_index(m, 1)
  rows <- 2:nrow(m)
  keep <- !is.na(trimws(m[rows, 1])) & nzchar(trimws(m[rows, 1]))
  rows <- rows[keep]

  out <- data.frame(
    changed_on = as.Date(trimws(m[rows, unname(idx["Date"])])),
    changed_by = trimws(m[rows, unname(idx["Who"])]),
    change     = trimws(m[rows, unname(idx["Change"])]),
    stringsAsFactors = FALSE
  )
  # The sheet is not in date order, so sorting here stops anyone downstream
  # from treating row order as history.
  out[order(out$changed_on), ]
}

#' Parse every configured layout sheet in the workbook.
parse_layouts <- function(path = "data/raw/plate_layouts.xlsx",
                          aliases = load_compound_aliases()) {
  sheets <- names(LAYOUT_DIRECTION)
  parsed <- lapply(sheets, function(s) parse_layout_sheet(path, s, aliases))
  names(parsed) <- sheets

  revisions <- do.call(rbind, lapply(parsed, `[[`, "revision"))
  revisions$n_points <- unname(vapply(parsed, `[[`, integer(1), "n_points"))
  # Carried into the database so the concentration direction a result was
  # computed under is auditable, rather than living only in this source file.
  revisions$direction_note <- unname(vapply(parsed, `[[`, character(1),
                                            "direction_note"))

  list(
    wells      = do.call(rbind, lapply(parsed, `[[`, "wells")),
    revisions  = revisions,
    change_log = parse_change_log(path),
    n_points   = vapply(parsed, `[[`, integer(1), "n_points")
  )
}
