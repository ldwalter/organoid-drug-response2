# Single image shared by all four compose services; they differ only in command.
#
# rocker/r-ver pins the R version and points install.packages at a dated Posit
# Package Manager snapshot, so a rebuild resolves the same package versions.
# Published for linux/amd64 and linux/arm64, which the submission requires.
FROM rocker/r-ver:4.4.2

ENV DEBIAN_FRONTEND=noninteractive

# System libraries needed to build the R packages below from source. On arm64
# there are no prebuilt binaries in the snapshot, so everything compiles here.
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      libcurl4-openssl-dev \
      libssl-dev \
      libxml2-dev \
      zlib1g-dev \
      libpng-dev \
      libjpeg-dev \
      libfreetype6-dev \
      libfontconfig1-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /work

# Deliberately short list. Notably absent: drc, the usual dose-response
# package. It imports car, which pulls in lme4 and a large RcppEigen compile;
# on arm64 that is a long source build for convenience we do not need. The
# four-parameter log-logistic model is fitted directly with minpack.lm
# instead, which depends only on stats. See DECISIONS.md A1.
RUN install2.r --error --skipinstalled --ncpus -1 \
      jsonlite \
      yaml \
      readr \
      readxl \
      dplyr \
      tidyr \
      stringr \
      purrr \
      DBI \
      duckdb \
      minpack.lm \
      ggplot2 \
      shiny \
      DT \
      testthat \
    && rm -rf /tmp/downloaded_packages

# Source is copied in, not mounted, so the image runs standalone. Kept last so
# a code change does not invalidate the package layer above.
COPY . /work

CMD ["Rscript", "-e", "cat('Specify a service: pipeline, sql, tests or app\\n')"]
