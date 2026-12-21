# Organoid drug-response review app.
#
# Audience: bench scientists, not programmers. Two consequences run through
# the whole file. Every number that rests on a judgement call carries the
# judgement next to it -- a QC verdict shows its reason, an IC50 that was never
# reached shows "> top dose" rather than a figure, a normalized row says which
# controls it was normalized against. And nothing is silently filtered: a
# failing plate is shown with its flag, because hiding it would delete the
# only record that a problem occurred (DECISIONS.md D4).
#
# The app reads the pipeline's database read-only and keeps technician input
# in its own store (R/app_store.R). On any edit it re-runs normalization, QC
# and curve fitting over the affected data using the same functions the
# pipeline uses, so "the outputs reflect the change" is true by construction
# rather than by a parallel implementation that might drift.

suppressPackageStartupMessages({
  library(shiny)
  library(DBI)
  library(duckdb)
  library(ggplot2)
  library(DT)
})

PROJECT_ROOT <- Sys.getenv("PROJECT_ROOT", unset = "..")
r_file <- function(f) file.path(PROJECT_ROOT, "R", f)

source(r_file("logging.R"))
source(r_file("canonicalize.R"))
source(r_file("qc.R"))
source(r_file("normalize.R"))
source(r_file("fit.R"))
source(r_file("validate.R"))
source(r_file("app_store.R"))
source(r_file("parse_runsheet.R"))

DB_PATH <- file.path(PROJECT_ROOT, "outputs", "organoid.duckdb")
STORE_PATH <- file.path(PROJECT_ROOT, "outputs", "app_store.duckdb")
ANNOTATIONS_PATH <- file.path(PROJECT_ROOT, "config", "annotations.yml")

log_open("app", dir = file.path(PROJECT_ROOT, "logs"))

# --- Static data from the pipeline -------------------------------------------

pipeline_data <- local({
  if (!file.exists(DB_PATH)) return(NULL)
  con <- dbConnect(duckdb::duckdb(), DB_PATH, read_only = TRUE)
  on.exit(dbDisconnect(con, shutdown = TRUE))
  list(
    wells   = dbGetQuery(con, "SELECT * FROM wells_normalized"),
    runs    = dbGetQuery(con, "SELECT * FROM plate_runs"),
    models  = dbGetQuery(con, "SELECT * FROM models"),
    layouts = dbGetQuery(con, "SELECT * FROM layouts"),
    orientation = dbGetQuery(con, "SELECT * FROM plate_orientation"),
    corrections = dbGetQuery(con, "SELECT * FROM corrections")
  )
})

artefact_rows <- if (file.exists(ANNOTATIONS_PATH)) {
  artefact_rows_from_annotations(load_annotations(ANNOTATIONS_PATH))
} else list()

# --- UI ----------------------------------------------------------------------

ui <- fluidPage(
  title = "Organoid drug response",
  tags$head(tags$style(HTML("
    body { font-family: system-ui, -apple-system, 'Segoe UI', sans-serif; }
    .lede { color: #444; margin-bottom: 1em; }
    .flag { background: #fff4e5; border-left: 4px solid #d97706;
            padding: 8px 12px; margin: 8px 0; }
    .bad  { background: #fdecea; border-left: 4px solid #c62828;
            padding: 8px 12px; margin: 8px 0; }
    .good { background: #edf7ed; border-left: 4px solid #2e7d32;
            padding: 8px 12px; margin: 8px 0; }
    .muted { color: #666; font-size: 0.9em; }
  "))),

  titlePanel("Organoid drug response — batch review"),

  if (is.null(pipeline_data)) {
    div(class = "bad",
        h4("No pipeline database found"),
        p("Expected ", tags$code(DB_PATH), "."),
        p("Build it first:"),
        tags$pre("docker compose run --rm pipeline"))
  } else {
    tabsetPanel(
      id = "tabs",

      # ---------------------------------------------------------------- QC
      tabPanel(
        "Plate QC",
        br(),
        div(class = "lede",
            "One row per plate read. A plate read twice has two rows: the one",
            " used for analysis and the superseded one, kept so the discard is",
            " visible. Plates that fail QC are shown, not hidden."),
        uiOutput("qc_banner"),
        DTOutput("qc_table"),
        br(),
        div(class = "muted",
            "Z' = 1 - 3(SD of vehicle + SD of kill control) / |mean difference|.",
            " Pass is Z' >= 0.5. CV is the control scatter relative to its mean.")
      ),

      # ----------------------------------------------------------- Heatmap
      tabPanel(
        "Plate heatmap",
        br(),
        div(class = "lede",
            "Well-level signal across the plate, after any orientation",
            " correction. Use this to spot edge effects, gradients and",
            " single-well faults."),
        fluidRow(
          column(4, uiOutput("heatmap_plate_ui")),
          column(4, radioButtons("heatmap_measure", "Show",
                                 c("Normalized viability (%)" = "viability_pct",
                                   "Raw signal (RLU)" = "rlu"),
                                 selected = "viability_pct")),
          column(4, br(), checkboxInput("heatmap_labels",
                                        "Label control wells", FALSE))
        ),
        uiOutput("heatmap_notes"),
        plotOutput("heatmap", height = "420px"),
        br(),
        div(class = "muted",
            "Grey wells carry no reading: either excluded in this app, or",
            " reported by the instrument as OVRFLW or '-'.")
      ),

      # ------------------------------------------------------------- Curves
      tabPanel(
        "Dose-response",
        br(),
        div(class = "lede",
            "Points are individual wells; the line is the fitted",
            " four-parameter curve. Where the response never reached 50%",
            " viability, no IC50 is reported -- the curve's own midpoint is",
            " not a potency measurement."),
        fluidRow(
          column(4, uiOutput("curve_model_ui")),
          column(4, uiOutput("curve_compound_ui")),
          column(4, br(), checkboxInput("curve_log", "Log concentration axis",
                                        TRUE))
        ),
        uiOutput("curve_summary"),
        plotOutput("curve_plot", height = "400px")
      ),

      # ------------------------------------------------------------ Results
      tabPanel(
        "Results",
        br(),
        div(class = "lede",
            "Fitted parameters per model and compound, from the read used for",
            " analysis. Download includes every column, the QC flags among",
            " them."),
        fluidRow(
          column(4, checkboxInput("results_passing_only",
                                  "Only plates that passed QC", FALSE)),
          column(4, checkboxInput("results_measured_only",
                                  "Only measured IC50s", FALSE)),
          column(4, downloadButton("download_results", "Download CSV"))
        ),
        DTOutput("results_table")
      ),

      # ------------------------------------------------------- Register run
      tabPanel(
        "Register a run",
        br(),
        div(class = "lede",
            "Record a plate run before its reader export arrives."),
        fluidRow(
          column(
            5,
            textInput("reg_barcode", "Plate barcode", placeholder = "MC384-10240"),
            uiOutput("reg_model_ui"),
            uiOutput("reg_layout_ui"),
            dateInput("reg_seeded", "Seeding date", value = Sys.Date() - 4),
            dateInput("reg_treated", "Treatment date", value = Sys.Date()),
            # A run is normally registered before the plate is read, so the
            # read date has to be genuinely optional. An empty dateInput is
            # not available: given no value Shiny's datepicker fills in the
            # BROWSER's today, which also disagrees with the container's UTC
            # today and so produced a "read before treatment" error on an
            # untouched form. A checkbox makes "not yet read" explicit.
            checkboxInput("reg_has_read", "This plate has been read", FALSE),
            conditionalPanel(
              "input.reg_has_read",
              dateInput("reg_read", "Read date", value = Sys.Date())
            ),
            textInput("reg_operator", "Operator initials", placeholder = "JK"),
            textAreaInput("reg_notes", "Notes", rows = 3,
                          placeholder = "Anything unusual about this plate"),
            actionButton("reg_submit", "Register run", class = "btn-primary")
          ),
          column(
            7,
            uiOutput("reg_feedback"),
            h4("Runs registered in this app"),
            div(class = "muted",
                "These are additions made here. Runs from the batch run sheet",
                " are in the pipeline database and appear under Plate QC."),
            DTOutput("registered_table")
          )
        )
      ),

      # --------------------------------------------------------- Flag wells
      tabPanel(
        "Flag wells",
        br(),
        div(class = "lede",
            "Flagging records a concern and leaves the value in the analysis.",
            " Excluding removes the reading and re-runs normalization, QC and",
            " curve fitting without it. Both require a reason."),
        fluidRow(
          column(
            5,
            uiOutput("flag_plate_ui"),
            textInput("flag_wells", "Wells",
                      placeholder = "C1, M24  or  C1 M24"),
            div(class = "muted", "Comma or space separated. A1 to P24."),
            br(),
            radioButtons("flag_action", "Action",
                         c("Flag only (keep in analysis)" = "flag",
                           "Exclude from analysis" = "exclude")),
            textAreaInput("flag_reason", "Reason (required)", rows = 2,
                          placeholder = "e.g. dispense fault, visible bubble"),
            textInput("flag_actor", "Your initials"),
            actionButton("flag_submit", "Save", class = "btn-primary")
          ),
          column(
            7,
            uiOutput("flag_feedback"),
            h4("Currently flagged or excluded"),
            DTOutput("flag_table"),
            br(),
            uiOutput("restore_ui")
          )
        )
      ),

      # -------------------------------------------------------- Audit trail
      tabPanel(
        "Audit trail",
        br(),
        div(class = "lede",
            "Every manual change made in this app: who, what, when and why.",
            " Append-only -- withdrawing an exclusion adds a row rather than",
            " removing one."),
        DTOutput("audit_table"),
        br(),
        h4("Corrections made by the pipeline"),
        div(class = "muted",
            "Automatic fixes to the input data, with the evidence behind each.",
            " Separate from the manual trail above."),
        DTOutput("corrections_table")
      )
    )
  }
)

# --- Server -------------------------------------------------------------------

server <- function(input, output, session) {

  if (is.null(pipeline_data)) return()

  store <- app_store_connect(STORE_PATH)
  onStop(function() try(dbDisconnect(store, shutdown = TRUE), silent = TRUE))
  log_event("app_started", db = DB_PATH, store = STORE_PATH)

  edits <- reactiveVal(0L)
  bump <- function() edits(isolate(edits()) + 1L)

  # Everything downstream recomputes from here, through the pipeline's own
  # functions. One code path, so the app cannot disagree with the pipeline.
  analysis <- reactive({
    edits()
    excluded <- excluded_well_keys(store)
    wells <- apply_exclusions(pipeline_data$wells, excluded)
    wells <- normalize_all(wells, artefact_rows)
    wells$excluded <- paste(wells$plate_barcode, wells$well, sep = "|") %in%
      excluded

    qc <- resolve_duplicate_reads(qc_all_reads(wells))
    fits <- fit_all_curves(wells)

    log_event("analysis_recomputed", excluded_wells = length(excluded),
              reads = nrow(qc), curves = nrow(fits))
    list(wells = wells, qc = qc, fits = fits, excluded = excluded)
  })

  plate_label <- function(bc) {
    m <- pipeline_data$runs$model_id[pipeline_data$runs$plate_barcode == bc]
    if (length(m) == 1) paste0(bc, " — ", m) else bc
  }

  # ------------------------------------------------------------------ QC tab

  output$qc_banner <- renderUI({
    qc <- analysis()$qc
    failing <- qc[!qc$superseded & !qc$qc_pass, ]
    superseded <- qc[qc$superseded, ]

    tagList(
      if (nrow(failing) > 0)
        div(class = "flag",
            strong(sprintf("%d plate read(s) failed QC and are still included: ",
                           nrow(failing))),
            paste(failing$plate_barcode, collapse = ", "), ". ",
            "Their results are shown with the flag attached rather than removed."),
      if (nrow(superseded) > 0)
        div(class = "flag",
            strong(sprintf("%d read(s) superseded: ", nrow(superseded))),
            superseded$superseded_reason[1]),
      if (length(analysis()$excluded) > 0)
        div(class = "flag",
            strong(sprintf("%d well(s) excluded in this app. ",
                           length(analysis()$excluded))),
            "QC and curves below are recomputed without them.")
    )
  })

  output$qc_table <- renderDT({
    qc <- analysis()$qc
    out <- data.frame(
      Plate = qc$plate_barcode,
      Read = format(qc$read_time, "%Y-%m-%d %H:%M"),
      Layout = pipeline_data$runs$layout_id[
        match(qc$plate_barcode, pipeline_data$runs$plate_barcode)],
      Model = pipeline_data$runs$model_id[
        match(qc$plate_barcode, pipeline_data$runs$plate_barcode)],
      `Z prime` = round(qc$z_prime, 3),
      `QC` = ifelse(qc$qc_pass, "pass", "FAIL"),
      `Why` = ifelse(is.na(qc$qc_reason), "", qc$qc_reason),
      `Vehicle CV %` = round(100 * qc$neg_cv, 1),
      `Kill CV %` = round(100 * qc$pos_cv, 1),
      `Window` = round(qc$signal_window, 1),
      `Used` = ifelse(qc$superseded, "superseded", "yes"),
      check.names = FALSE, stringsAsFactors = FALSE
    )
    datatable(out, rownames = FALSE, selection = "none",
              options = list(dom = "t", pageLength = 25, ordering = TRUE)) |>
      formatStyle("QC", target = "row",
                  backgroundColor = styleEqual("FAIL", "#fdecea")) |>
      formatStyle("Used", color = styleEqual("superseded", "#999"))
  })

  # ------------------------------------------------------------- Heatmap tab

  output$heatmap_plate_ui <- renderUI({
    reads <- unique(analysis()$wells[, c("plate_barcode", "read_time")])
    reads <- reads[order(reads$plate_barcode, reads$read_time), ]
    choices <- stats::setNames(
      paste(reads$plate_barcode, reads$read_time, sep = "||"),
      paste0(vapply(reads$plate_barcode, plate_label, character(1)),
             "  (read ", format(reads$read_time, "%d %b %H:%M"), ")"))
    selectInput("heatmap_plate", "Plate read", choices = choices, width = "100%")
  })

  heatmap_selection <- reactive({
    req(input$heatmap_plate)
    parts <- strsplit(input$heatmap_plate, "||", fixed = TRUE)[[1]]
    w <- analysis()$wells
    w[w$plate_barcode == parts[1] & as.character(w$read_time) == parts[2], ]
  })

  output$heatmap_notes <- renderUI({
    sel <- heatmap_selection()
    req(nrow(sel) > 0)
    bc <- sel$plate_barcode[1]
    o <- pipeline_data$orientation[
      pipeline_data$orientation$plate_barcode == bc, ][1, ]
    qc <- analysis()$qc
    this_qc <- qc[qc$plate_barcode == bc &
                    as.character(qc$read_time) == as.character(sel$read_time[1]), ]

    tagList(
      if (!is.na(o$orientation) && o$orientation != "identity")
        div(class = "flag", strong("Orientation corrected. "),
            "This plate was read 180° rotated and has been un-rotated. ", o$evidence),
      if (isTRUE(!o$verifiable))
        div(class = "muted",
            "Orientation could not be verified from the controls: ", o$evidence),
      if (nrow(this_qc) == 1 && !this_qc$qc_pass)
        div(class = "bad", strong("This read failed QC. "), this_qc$qc_reason),
      if (any(sel$norm_basis == "row", na.rm = TRUE))
        div(class = "flag", strong("Row-wise normalization. "),
            "Row(s) ",
            paste(sort(unique(sel$well_row[which(sel$norm_basis == "row")])),
                  collapse = ", "),
            " are normalized against their own controls, not the plate's."),
      if (any(sel$excluded))
        div(class = "flag",
            sprintf("%d well(s) excluded in this app.", sum(sel$excluded)))
    )
  })

  output$heatmap <- renderPlot({
    sel <- heatmap_selection()
    req(nrow(sel) > 0)
    measure <- input$heatmap_measure

    sel$value <- sel[[measure]]
    sel$well_row <- factor(sel$well_row, levels = rev(LETTERS[1:16]))

    lab <- if (measure == "viability_pct") "Viability (%)" else "Signal (RLU)"
    p <- ggplot(sel, aes(x = factor(well_col), y = well_row, fill = value)) +
      geom_tile(colour = "white", linewidth = 0.3) +
      # A diverging scale centred on 100% reads as "at vehicle level" for
      # viability; raw RLU gets a plain sequential scale.
      (if (measure == "viability_pct")
         scale_fill_gradient2(low = "#b2182b", mid = "#f7f7f7", high = "#2166ac",
                              midpoint = 50, na.value = "grey85", name = lab)
       else
         scale_fill_viridis_c(na.value = "grey85", name = lab)) +
      labs(x = "Column", y = "Row",
           title = plate_label(sel$plate_barcode[1]),
           subtitle = paste("Read", format(sel$read_time[1], "%d %b %Y %H:%M"))) +
      theme_minimal(base_size = 12) +
      theme(panel.grid = element_blank(),
            axis.text.x = element_text(size = 8))

    if (isTRUE(input$heatmap_labels)) {
      ctrl <- sel[sel$well_type %in% c("vehicle", "positive_control",
                                       "media_only"), ]
      ctrl$short <- c(vehicle = "V", positive_control = "K",
                      media_only = "M")[ctrl$well_type]
      p <- p + geom_text(data = ctrl, aes(label = short), size = 2.6,
                         colour = "grey20")
    }
    p
  })

  # --------------------------------------------------------------- Curve tab

  output$curve_model_ui <- renderUI({
    f <- curve_source()
    selectInput("curve_model", "Model", choices = sort(unique(f$model_id)),
                width = "100%")
  })

  output$curve_compound_ui <- renderUI({
    f <- curve_source()
    req(input$curve_model)
    choices <- sort(unique(f$compound[f$model_id == input$curve_model]))
    selectInput("curve_compound", "Compound", choices = choices, width = "100%")
  })

  # Fits joined to models, restricted to the read used for analysis.
  curve_source <- reactive({
    a <- analysis()
    f <- merge(a$fits, a$qc[, c("plate_barcode", "read_time", "qc_pass",
                                "superseded")],
               by = c("plate_barcode", "read_time"))
    f <- merge(f, pipeline_data$runs[, c("plate_barcode", "model_id")],
               by = "plate_barcode")
    f[!f$superseded, ]
  })

  output$curve_summary <- renderUI({
    req(input$curve_model, input$curve_compound)
    f <- curve_source()
    one <- f[f$model_id == input$curve_model &
               f$compound == input$curve_compound, ][1, ]
    req(nrow(one) == 1)

    ic50 <- if (is.na(one$ic50_censored)) {
      sprintf("%.4g µM", one$ic50_um)
    } else if (one$ic50_censored == "not_reached") {
      sprintf("> %.3g µM (viability never reached 50%%; lowest was %.1f%%)",
              one$ic50_bound_um, one$min_observed_pct)
    } else {
      sprintf("outside the tested range (> %.3g µM)", one$ic50_bound_um)
    }

    tagList(
      if (!one$qc_pass)
        div(class = "bad", strong("This plate failed QC. "),
            "Treat these parameters as provisional."),
      if (!is.na(one$params_at_bound))
        div(class = "flag", strong("Fit sat on a parameter bound: "),
            one$params_at_bound,
            ". The parameter was stopped by the search, not by the data."),
      div(
        tags$b("IC50: "), ic50, tags$br(),
        tags$b("Emax (lowest measured viability): "),
        sprintf("%.1f%%", one$emax_observed_pct), tags$br(),
        tags$b("AUC (mean viability across the doses tested): "),
        sprintf("%.1f%%", one$auc_pct), tags$br(),
        tags$b("Hill slope: "), sprintf("%.2f", one$hill), tags$br(),
        tags$span(class = "muted",
                  sprintf("%d wells over %d concentrations, %d excluded.",
                          one$n_wells, one$n_conc, one$n_excluded_wells))
      )
    )
  })

  output$curve_plot <- renderPlot({
    req(input$curve_model, input$curve_compound)
    a <- analysis()
    f <- curve_source()
    one <- f[f$model_id == input$curve_model &
               f$compound == input$curve_compound, ][1, ]
    req(nrow(one) == 1)

    pts <- a$wells[a$wells$plate_barcode == one$plate_barcode &
                     a$wells$read_time == one$read_time &
                     !is.na(a$wells$compound) &
                     a$wells$compound == one$compound &
                     a$wells$well_type == "treatment", ]

    p <- ggplot(pts[!is.na(pts$viability_pct), ],
                aes(x = conc_um, y = viability_pct)) +
      geom_hline(yintercept = c(0, 100), colour = "grey80", linewidth = 0.4) +
      geom_hline(yintercept = 50, linetype = "dashed", colour = "grey70") +
      geom_point(alpha = 0.7, size = 2) +
      labs(x = if (isTRUE(input$curve_log)) "Concentration (µM, log scale)"
               else "Concentration (µM)",
           y = "Viability (%)",
           title = paste(input$curve_model, "—", input$curve_compound),
           subtitle = sprintf("Plate %s, read %s", one$plate_barcode,
                              format(one$read_time, "%d %b %H:%M"))) +
      theme_minimal(base_size = 12)

    if (one$fit_status == "converged") {
      grid <- data.frame(conc_um = 10^seq(log10(one$conc_min_um),
                                          log10(one$conc_max_um),
                                          length.out = 200))
      grid$viability_pct <- fourpl(grid$conc_um, one$top_pct, one$bottom_pct,
                                   log10(one$ec50_um), one$hill)
      p <- p + geom_line(data = grid, colour = "#2166ac", linewidth = 0.9)

      # Only draw the IC50 marker where an IC50 was actually measured. A line
      # at the curve's midpoint would assert a potency the data does not show.
      if (is.na(one$ic50_censored)) {
        p <- p + geom_vline(xintercept = one$ic50_um, linetype = "dotted",
                            colour = "#b2182b")
      }
    }
    if (isTRUE(input$curve_log)) p <- p + scale_x_log10()
    p + coord_cartesian(ylim = c(min(-5, min(pts$viability_pct, na.rm = TRUE)),
                                 max(120, max(pts$viability_pct, na.rm = TRUE))))
  })

  # ------------------------------------------------------------- Results tab

  results_table <- reactive({
    f <- curve_source()
    if (isTRUE(input$results_passing_only)) f <- f[f$qc_pass, ]
    if (isTRUE(input$results_measured_only)) f <- f[is.na(f$ic50_censored), ]

    data.frame(
      Model = f$model_id,
      Compound = f$compound,
      Plate = f$plate_barcode,
      `IC50 (µM)` = ifelse(is.na(f$ic50_censored),
                           sprintf("%.4g", f$ic50_um),
                           sprintf("> %.3g", f$ic50_bound_um)),
      `IC50 measured` = ifelse(is.na(f$ic50_censored), "yes",
                               "no — 50% not reached"),
      `Emax (%)` = round(f$emax_observed_pct, 1),
      `AUC (%)` = round(f$auc_pct, 1),
      Hill = round(f$hill, 2),
      `QC` = ifelse(f$qc_pass, "pass", "FAIL"),
      `Fit note` = ifelse(is.na(f$params_at_bound), "",
                          paste("bound:", f$params_at_bound)),
      check.names = FALSE, stringsAsFactors = FALSE
    )
  })

  output$results_table <- renderDT({
    datatable(results_table(), rownames = FALSE, selection = "none",
              filter = "top",
              options = list(pageLength = 20, dom = "tip")) |>
      formatStyle("QC", target = "row",
                  backgroundColor = styleEqual("FAIL", "#fdecea"))
  })

  output$download_results <- downloadHandler(
    filename = function() sprintf("organoid_results_%s.csv", Sys.Date()),
    content = function(file) {
      # The download carries the full fit record, not the display columns:
      # someone taking this into a report needs the caveats as data.
      f <- curve_source()
      if (isTRUE(input$results_passing_only)) f <- f[f$qc_pass, ]
      if (isTRUE(input$results_measured_only)) f <- f[is.na(f$ic50_censored), ]
      utils::write.csv(f, file, row.names = FALSE, na = "")
      log_event("results_exported", rows = nrow(f))
    }
  )

  # -------------------------------------------------------- Register run tab

  output$reg_model_ui <- renderUI({
    selectInput("reg_model", "Model",
                choices = c("", sort(pipeline_data$models$model_id)),
                width = "100%")
  })
  output$reg_layout_ui <- renderUI({
    selectInput("reg_layout", "Layout",
                choices = c("", sort(pipeline_data$layouts$layout_id)),
                width = "100%")
  })

  registration_result <- reactiveVal(NULL)

  observeEvent(input$reg_submit, {
    known_barcodes <- union(pipeline_data$runs$plate_barcode,
                            app_registered_runs(store)$plate_barcode)

    res <- validate_run_registration(
      fields = list(
        plate_barcode = input$reg_barcode,
        model_id = input$reg_model,
        layout_id = input$reg_layout,
        seeded_date = input$reg_seeded,
        treated_date = input$reg_treated,
        read_date = if (isTRUE(input$reg_has_read)) input$reg_read else NA,
        operator = input$reg_operator,
        notes = input$reg_notes
      ),
      known_models = pipeline_data$models$model_id,
      known_layouts = pipeline_data$layouts$layout_id,
      existing_barcodes = known_barcodes
    )

    if (!res$ok) {
      log_event("registration_rejected", level = "WARN",
                barcode = input$reg_barcode,
                reasons = paste(res$errors$message, collapse = " | "))
      registration_result(list(ok = FALSE, errors = res$errors))
      return()
    }

    app_register_run(store, res$values, actor = res$values$operator)
    log_event("run_registered", plate = res$values$plate_barcode,
              model = res$values$model_id, layout = res$values$layout_id,
              actor = res$values$operator)
    registration_result(list(ok = TRUE, values = res$values))
    bump()

    updateTextInput(session, "reg_barcode", value = "")
    updateTextAreaInput(session, "reg_notes", value = "")
  })

  output$reg_feedback <- renderUI({
    res <- registration_result()
    if (is.null(res)) return(NULL)

    if (res$ok) {
      div(class = "good",
          strong(sprintf("Registered %s.", res$values$plate_barcode)),
          tags$br(),
          # If what was typed is not what was stored, say so. Silently
          # reshaping a barcode is how a technician comes to believe a plate
          # is filed under a name it is not filed under.
          if (!is.null(res$values$plate_barcode_note))
            tagList(tags$em(res$values$plate_barcode_note), tags$br()),
          sprintf("Model %s on %s, operator %s.",
                  res$values$model_id, res$values$layout_id,
                  res$values$operator),
          tags$br(),
          tags$span(class = "muted",
                    "Drop the reader export into data/raw/reader_exports/ and run ",
                    tags$code("docker compose run --rm pipeline"),
                    " to bring in its well data."))
    } else {
      div(class = "bad",
          strong("Not registered. Fix the following:"),
          tags$ul(lapply(res$errors$message, tags$li)))
    }
  })

  output$registered_table <- renderDT({
    edits()
    runs <- app_registered_runs(store)
    if (nrow(runs) == 0) {
      runs <- data.frame(`No runs registered yet` = character(0),
                         check.names = FALSE)
    }
    datatable(runs, rownames = FALSE, selection = "none",
              options = list(dom = "tp", pageLength = 10))
  })

  # ------------------------------------------------------------ Flag wells tab

  output$flag_plate_ui <- renderUI({
    selectInput("flag_plate", "Plate",
                choices = sort(unique(pipeline_data$wells$plate_barcode)),
                width = "100%")
  })

  flag_result <- reactiveVal(NULL)

  observeEvent(input$flag_submit, {
    res <- validate_well_flag(
      fields = list(
        plate_barcode = input$flag_plate,
        wells = input$flag_wells,
        action = input$flag_action,
        reason = input$flag_reason,
        actor = input$flag_actor
      ),
      known_plates = unique(pipeline_data$wells$plate_barcode)
    )

    if (!res$ok) {
      log_event("well_flag_rejected", level = "WARN",
                plate = input$flag_plate, wells = input$flag_wells,
                reasons = paste(res$errors$message, collapse = " | "))
      flag_result(list(ok = FALSE, errors = res$errors))
      return()
    }

    app_flag_wells(store, res$values)
    log_event("wells_flagged",
              level = if (res$values$action == "exclude") "WARN" else "INFO",
              plate = res$values$plate_barcode,
              wells = paste(res$values$wells, collapse = ","),
              action = res$values$action, reason = res$values$reason,
              actor = res$values$actor)
    flag_result(list(ok = TRUE, values = res$values))
    bump()

    updateTextInput(session, "flag_wells", value = "")
    updateTextAreaInput(session, "flag_reason", value = "")
  })

  output$flag_feedback <- renderUI({
    res <- flag_result()
    if (is.null(res)) return(NULL)

    if (res$ok) {
      div(class = "good",
          strong(sprintf("%s %d well(s) on %s.",
                         if (res$values$action == "exclude") "Excluded" else "Flagged",
                         length(res$values$wells), res$values$plate_barcode)),
          tags$br(), paste(res$values$wells, collapse = ", "),
          if (res$values$action == "exclude")
            tagList(tags$br(),
                    tags$span(class = "muted",
                              "QC, normalization and curves have been recomputed without them.")))
    } else {
      div(class = "bad",
          strong("Not saved. Fix the following:"),
          tags$ul(lapply(res$errors$message, tags$li)))
    }
  })

  output$flag_table <- renderDT({
    edits()
    state <- well_flag_state(store)
    if (nrow(state) == 0) {
      state <- data.frame(`No wells flagged or excluded` = character(0),
                          check.names = FALSE)
    } else {
      names(state) <- c("Plate", "Well", "Action", "Reason", "When", "Who")
    }
    datatable(state, rownames = FALSE, selection = "none",
              options = list(dom = "tp", pageLength = 10))
  })

  output$restore_ui <- renderUI({
    edits()
    state <- well_flag_state(store)
    if (nrow(state) == 0) return(NULL)
    tagList(
      h4("Return wells to analysis"),
      div(class = "muted",
          "Adds a reversing entry to the audit trail; the original is kept."),
      fluidRow(
        column(5, selectInput("restore_key", "Flagged well",
                              choices = paste(state$plate_barcode, state$well))),
        column(5, textInput("restore_reason", "Reason")),
        column(2, br(), actionButton("restore_submit", "Restore"))
      )
    )
  })

  observeEvent(input$restore_submit, {
    req(input$restore_key)
    parts <- strsplit(input$restore_key, " ")[[1]]
    actor <- trimws(input$flag_actor %||% "")
    reason <- trimws(input$restore_reason %||% "")

    if (!nzchar(actor) || nchar(reason) < MIN_REASON_CHARS) {
      flag_result(list(ok = FALSE, errors = data.frame(
        field = "restore",
        message = sprintf("To restore a well, enter your initials above and a reason of at least %d characters.",
                          MIN_REASON_CHARS),
        stringsAsFactors = FALSE)))
      return()
    }

    app_restore_wells(store, parts[1], parts[2], reason, actor)
    log_event("wells_restored", plate = parts[1], well = parts[2],
              reason = reason, actor = actor)
    flag_result(list(ok = TRUE, values = list(
      action = "restore", wells = parts[2], plate_barcode = parts[1])))
    bump()
  })

  # ------------------------------------------------------------- Audit tab

  output$audit_table <- renderDT({
    edits()
    trail <- app_audit_trail(store)
    if (nrow(trail) == 0) {
      trail <- data.frame(`No manual changes yet` = character(0),
                          check.names = FALSE)
    }
    datatable(trail, rownames = FALSE, selection = "none",
              options = list(pageLength = 15, dom = "tip"))
  })

  output$corrections_table <- renderDT({
    co <- pipeline_data$corrections

    # A correction that only stripped whitespace renders as "X -> X", which
    # reads as a no-op and makes the whole table look untrustworthy. Where the
    # two differ by whitespace alone, quote them so the change is visible.
    invisible_only <- !is.na(co$value_from) & !is.na(co$value_to) &
      co$value_from != co$value_to &
      trimws(co$value_from) == trimws(co$value_to)
    show <- function(x) ifelse(invisible_only, paste0('"', x, '"'), x)

    out <- data.frame(
      What = co$reason, Entity = co$entity, Which = co$entity_key,
      Field = co$field, From = show(co$value_from), To = show(co$value_to),
      Evidence = ifelse(invisible_only,
                        paste(co$evidence, "(whitespace only)"), co$evidence),
      check.names = FALSE, stringsAsFactors = FALSE
    )
    datatable(out, rownames = FALSE, selection = "none",
              options = list(pageLength = 10, dom = "tip"))
  })
}

shinyApp(ui, server)
