# Structured logging: one JSON object per line, to the console and to a file
# under logs/. Written by hand rather than pulled from a logging package so
# that every line has the same keys and the format is easy to reason about.
#
# Usage:
#   log_open("pipeline")
#   log_event("input_file", path = f, rows_in = 384)

.log_state <- new.env(parent = emptyenv())
.log_state$file <- NULL

#' Point the logger at logs/<name>.jsonl, creating logs/ if needed.
log_open <- function(name, dir = "logs") {
  dir.create(dir, showWarnings = FALSE, recursive = TRUE)
  .log_state$file <- file.path(dir, paste0(name, ".jsonl"))
  # Truncate per run, so a log file describes exactly one run.
  cat("", file = .log_state$file)
  invisible(.log_state$file)
}

#' Emit one log record.
#'
#' @param event short machine-readable event name, e.g. "well_excluded"
#' @param level DEBUG, INFO, WARN or ERROR
#' @param ... any additional fields, serialized as JSON scalars
log_event <- function(event, ..., level = c("INFO", "DEBUG", "WARN", "ERROR")) {
  level <- match.arg(level)
  rec <- c(
    list(
      ts = format(as.POSIXct(Sys.time(), tz = "UTC"), "%Y-%m-%dT%H:%M:%OS3Z"),
      level = level,
      event = event
    ),
    list(...)
  )
  line <- as.character(jsonlite::toJSON(rec, auto_unbox = TRUE, null = "null"))
  cat(line, "\n", sep = "")
  if (!is.null(.log_state$file)) {
    cat(line, "\n", sep = "", file = .log_state$file, append = TRUE)
  }
  invisible(line)
}
