# Parser for LumiScan 9000 reader exports.
#
# One file is one reader session and holds one or more plates. Each plate is a
# "[Plate i of n]" block: key/value metadata lines, a blank line, a tab-
# separated grid header "<>  1 .. 24", then 16 rows A-P of 24 values.
#
# This parser is deliberately dumb about biology. It does not know about
# layouts, controls or rotation; it turns the file into one row per well and
# nothing more. Rotation correction (DECISIONS.md D1) needs layout information
# and happens downstream, so that this step stays testable on its own.

# Non-numeric tokens the reader writes, and what they mean. The two are kept
# distinct on purpose: OVRFLW is a saturated detector (signal above range, so
# genuinely high) while "-" is no measurement at all. Coercing either to 0
# would read as complete kill. See DECISIONS.md D8.
READER_TOKENS <- c(
  "OVRFLW" = "detector_overflow",
  "-"      = "not_measured"
)

PLATE_ROWS <- LETTERS[1:16]   # A-P
PLATE_COLS <- 1:24

#' Split a "Key: value" metadata line.
#' @return named character of length 1, or NULL if the line is not key/value
.parse_kv <- function(line) {
  m <- regmatches(line, regexec("^([^:]+):[ \t]*(.*)$", line))[[1]]
  if (length(m) != 3) return(NULL)
  stats::setNames(trimws(m[3]), trimws(m[2]))
}

#' Parse the reader's two timestamp formats.
#'
#' Session headers use ISO ("2026-11-06 14:02:11"); per-plate read times use
#' US month-first ("11/06/2026 14:05:47"). Both are treated as UTC: the export
#' carries no timezone, and inventing a local one would make read times
#' incomparable between sessions.
.parse_reader_time <- function(x, format = c("iso", "us")) {
  format <- match.arg(format)
  fmt <- if (format == "iso") "%Y-%m-%d %H:%M:%S" else "%m/%d/%Y %H:%M:%S"
  out <- as.POSIXct(x, format = fmt, tz = "UTC")
  if (is.na(out)) {
    stop("Unparseable reader timestamp: '", x, "' (expected ", fmt, ")",
         call. = FALSE)
  }
  out
}

#' Convert one plate's 16 grid lines into a long data frame of wells.
.parse_grid <- function(grid_lines, header_line, context) {
  header <- strsplit(header_line, "\t", fixed = TRUE)[[1]]
  got_cols <- suppressWarnings(as.integer(header[-1]))
  if (length(got_cols) != 24 || !identical(got_cols, PLATE_COLS)) {
    stop(context, ": grid header does not list columns 1-24", call. = FALSE)
  }

  if (length(grid_lines) != 16) {
    stop(context, ": expected 16 grid rows A-P, found ", length(grid_lines),
         call. = FALSE)
  }

  rows <- vector("list", 16)
  for (i in seq_along(grid_lines)) {
    parts <- strsplit(grid_lines[i], "\t", fixed = TRUE)[[1]]
    row_letter <- trimws(parts[1])

    if (!identical(row_letter, PLATE_ROWS[i])) {
      stop(context, ": expected row ", PLATE_ROWS[i], " at grid line ", i,
           ", found '", row_letter, "'", call. = FALSE)
    }
    values <- parts[-1]
    if (length(values) != 24) {
      stop(context, ", row ", row_letter, ": expected 24 values, found ",
           length(values), call. = FALSE)
    }

    values <- trimws(values)
    numeric_value <- suppressWarnings(as.numeric(values))
    is_token <- is.na(numeric_value)

    # An unrecognised non-numeric token is an error, not a silent NA: a new
    # reader firmware could introduce one whose meaning we would be guessing.
    unknown <- setdiff(values[is_token], names(READER_TOKENS))
    if (length(unknown) > 0) {
      stop(context, ", row ", row_letter, ": unrecognised reader token(s): ",
           paste(sprintf("'%s'", unknown), collapse = ", "), call. = FALSE)
    }

    rows[[i]] <- data.frame(
      well_row = row_letter,
      well_col = PLATE_COLS,
      well     = paste0(row_letter, PLATE_COLS),
      rlu      = numeric_value,
      token    = ifelse(is_token, unname(READER_TOKENS[values]), NA_character_),
      stringsAsFactors = FALSE
    )
  }
  do.call(rbind, rows)
}

#' Parse one LumiScan 9000 export file.
#'
#' @param path path to a reader export .txt
#' @return list with three data frames:
#'   session  one row: file, instrument, software, session start/end, operator
#'   plates   one row per plate: barcode, read time, protocol, gain, temp
#'   wells    one row per well per plate: 384 x number of plates
parse_reader_export <- function(path) {
  if (!file.exists(path)) {
    stop("Reader export not found: ", path, call. = FALSE)
  }

  lines <- readLines(path, warn = FALSE)
  lines <- sub("\r$", "", lines)          # tolerate CRLF
  src <- basename(path)

  # --- Session header: key/value lines before the first [Plate ...] block ---
  first_plate <- grep("^\\[Plate ", lines)
  if (length(first_plate) == 0) {
    stop(src, ": no '[Plate i of n]' block found", call. = FALSE)
  }
  header_kv <- character(0)
  for (line in lines[seq_len(first_plate[1] - 1)]) {
    kv <- .parse_kv(line)
    if (!is.null(kv)) header_kv <- c(header_kv, kv)
  }

  session_end <- .parse_kv(grep("^Session End:", lines, value = TRUE)[1])

  session <- data.frame(
    source_file      = src,
    software_version = unname(header_kv["Software Version"]),
    instrument_sn    = unname(header_kv["Instrument S/N"]),
    session_start    = .parse_reader_time(header_kv["Session Start"], "iso"),
    session_end      = if (is.null(session_end)) as.POSIXct(NA, tz = "UTC")
                       else .parse_reader_time(session_end, "iso"),
    operator_reader  = unname(header_kv["Operator"]),
    stringsAsFactors = FALSE
  )

  # --- Plate blocks ---------------------------------------------------------
  starts <- grep("^\\[Plate ", lines)
  ends   <- grep("^\\[End Plate", lines)
  if (length(starts) != length(ends)) {
    stop(src, ": ", length(starts), " plate start marker(s) but ",
         length(ends), " end marker(s)", call. = FALSE)
  }

  plate_list <- vector("list", length(starts))
  well_list  <- vector("list", length(starts))

  for (i in seq_along(starts)) {
    block <- lines[starts[i]:ends[i]]
    declared <- regmatches(block[1],
                           regexec("^\\[Plate ([0-9]+) of ([0-9]+)\\]", block[1]))[[1]]
    if (length(declared) != 3) {
      stop(src, ": malformed plate marker '", block[1], "'", call. = FALSE)
    }

    kv <- character(0)
    for (line in block) {
      parsed <- .parse_kv(line)
      if (!is.null(parsed)) kv <- c(kv, parsed)
    }

    barcode <- unname(kv["Plate ID"])
    read_time <- .parse_reader_time(kv["Read Time"], "us")
    context <- paste0(src, ", plate ", barcode)

    header_idx <- grep("^<>\t", block)
    if (length(header_idx) != 1) {
      stop(context, ": expected exactly one grid header line, found ",
           length(header_idx), call. = FALSE)
    }
    grid_lines <- block[grep("^[A-P]\t", block)]

    wells <- .parse_grid(grid_lines, block[header_idx], context)
    wells$source_file   <- src
    wells$plate_barcode <- barcode
    # Carried so a well row identifies its read on its own: MC384-10236 was
    # read twice (D2), and barcode alone does not separate the two.
    wells$read_time     <- read_time
    well_list[[i]] <- wells

    plate_list[[i]] <- data.frame(
      source_file    = src,
      plate_index    = as.integer(declared[2]),
      n_plates       = as.integer(declared[3]),
      plate_barcode  = barcode,
      read_time      = read_time,
      protocol       = unname(kv["Protocol"]),
      integration_s  = as.numeric(kv["Integration Time (s)"]),
      gain           = unname(kv["Gain"]),
      chamber_temp_c = as.numeric(kv["Chamber Temp (C)"]),
      units          = unname(kv["Units"]),
      stringsAsFactors = FALSE
    )
  }

  plates <- do.call(rbind, plate_list)

  # The file says how many plates it holds; check we found that many.
  if (nrow(plates) != plates$n_plates[1]) {
    stop(src, ": file declares ", plates$n_plates[1], " plates but ",
         nrow(plates), " were parsed", call. = FALSE)
  }

  list(
    session = session,
    plates  = plates,
    wells   = do.call(rbind, well_list)
  )
}

#' Parse every export in a directory and stack the results.
parse_reader_dir <- function(dir = "data/raw/reader_exports") {
  files <- sort(list.files(dir, pattern = "\\.txt$", full.names = TRUE))
  if (length(files) == 0) {
    stop("No reader exports found in ", dir, call. = FALSE)
  }
  parsed <- lapply(files, parse_reader_export)
  list(
    session = do.call(rbind, lapply(parsed, `[[`, "session")),
    plates  = do.call(rbind, lapply(parsed, `[[`, "plates")),
    wells   = do.call(rbind, lapply(parsed, `[[`, "wells"))
  )
}
