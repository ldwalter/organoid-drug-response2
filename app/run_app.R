#!/usr/bin/env Rscript
# App entrypoint: docker compose up app  ->  http://localhost:8080
#
# Binds 0.0.0.0 so the port mapping in docker-compose.yml reaches it; the
# default 127.0.0.1 would only be reachable inside the container.

suppressPackageStartupMessages(library(shiny))

# runApp() changes the working directory to appDir, so a path like
# "outputs/organoid.duckdb" inside the app would resolve to app/outputs/.
# Record the repo root first and let the app resolve against it.
Sys.setenv(PROJECT_ROOT = normalizePath("."))

shiny::runApp(
  appDir = "app",
  host = "0.0.0.0",
  port = 8080,
  launch.browser = FALSE
)
