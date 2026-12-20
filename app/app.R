# Technician-facing app.
#
# SCAFFOLDING. This currently reports whether the pipeline database exists and
# what is in it, which is enough to prove the container, the port mapping and
# the read path work. The registration form, well-exclusion controls, heatmap,
# dose-response curves, QC table and results export land here.

suppressPackageStartupMessages({
  library(shiny)
  library(DBI)
  library(duckdb)
})

# Resolved against the repo root recorded by run_app.R, because runApp() runs
# with the working directory set to this file's folder. The ".." fallback
# keeps the app usable when launched directly from app/.
PROJECT_ROOT <- Sys.getenv("PROJECT_ROOT", unset = "..")
DB_PATH <- file.path(PROJECT_ROOT, "outputs", "organoid.duckdb")

ui <- fluidPage(
  titlePanel("Organoid drug response"),
  tags$p(
    class = "lead",
    "Plate run registration, QC review and dose-response results."
  ),
  tags$hr(),
  h4("Database status"),
  verbatimTextOutput("status"),
  tags$hr(),
  tags$p(
    tags$em(
      "Scaffolding build. Data entry and visualisation views are not built yet."
    )
  )
)

server <- function(input, output, session) {

  output$status <- renderText({
    if (!file.exists(DB_PATH)) {
      return(paste0(
        "No database found at ", DB_PATH, ".\n\n",
        "Build it first:\n  docker compose run --rm pipeline"
      ))
    }

    con <- dbConnect(duckdb::duckdb(), dbdir = DB_PATH, read_only = TRUE)
    on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)

    tables <- sort(dbListTables(con))
    if (length(tables) == 0) {
      return(paste0("Database at ", DB_PATH, " contains no tables yet."))
    }

    counts <- vapply(tables, function(t) {
      as.integer(dbGetQuery(
        con, sprintf("SELECT count(*) AS n FROM %s", DBI::dbQuoteIdentifier(con, t))
      )$n)
    }, integer(1))

    paste0(
      "Database: ", DB_PATH, "\n\n",
      paste(sprintf("  %-20s %6d rows", tables, counts), collapse = "\n")
    )
  })
}

shinyApp(ui = ui, server = server)
