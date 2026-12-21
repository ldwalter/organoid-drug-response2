# Four-parameter log-logistic dose-response fitting.
#
#   viability = bottom + (top - bottom) / (1 + 10^((log10(conc) - log10(ic50)) * hill))
#
# This is the usual 4PL written with log10(IC50) as the parameter rather than
# IC50 itself. Algebraically identical to bottom + (top-bottom)/(1 +
# (conc/ic50)^hill), but far better conditioned: IC50 spans orders of
# magnitude across these compounds, so a solver taking equal steps in IC50
# either crawls at the low end or leaps over the optimum at the high end.
# In log space the parameter is roughly linear in the data.
#
# Fitted with minpack.lm::nlsLM (Levenberg-Marquardt) rather than drc. drc is
# the field standard and I would normally reach for it; the reasons for not
# doing so here are in DECISIONS.md A1, and amount to drc pulling a large
# dependency tree that compiles from source on arm64 while nlsLM gives
# box constraints and does not fail on the poor starting values that an
# inactive compound produces.
#
# Equal weights. Replicate wells at one concentration have comparable
# variance after normalization, and inverse-variance weighting from 4
# replicates estimates the variance too poorly to help.

suppressPackageStartupMessages(library(minpack.lm))

# A fit needs at least as many distinct concentrations as parameters.
MIN_CONC_POINTS <- 4

# Hill slopes outside this are not biology, they are the solver escaping. A
# bound keeps a failed fit identifiable as a bound rather than as a plausible
# number.
HILL_BOUNDS <- c(0.1, 10)

# How far beyond the tested range log10(IC50) may be fitted, in log10 units.
# Two decades of extrapolation is already uninterpretable; the point of
# allowing any is to let the curve's shape settle so Emax and the Hill slope
# stay meaningful, while the IC50 itself is reported as censored.
IC50_EXTRAPOLATION_DECADES <- 2

# A parameter this close to its bound was stopped by the bound, not by the
# data. Relative to the bound's own magnitude, with a floor so bounds near
# zero stay checkable.
BOUND_TOLERANCE_FRAC <- 0.01
BOUND_TOLERANCE_MIN <- 0.01

#' Which parameters the solver pinned against a bound.
#'
#' @details Found by inspecting real output: olaparib on ORG-CR-031 converged
#'   with a Hill slope of 9.97 against an upper bound of 10, which is the
#'   solver fitting a step function to a compound that barely responds (Emax
#'   73.5%). Reported as "converged" with no further comment, that number
#'   would read as a real, extremely steep curve. A bound is a statement about
#'   the search, not about the biology, so it is named.
.params_at_bound <- function(co, lower, upper) {
  hit <- character(0)
  for (p in names(co)) {
    tol <- pmax(BOUND_TOLERANCE_MIN,
                BOUND_TOLERANCE_FRAC * abs(c(lower[[p]], upper[[p]])))
    if (abs(co[[p]] - lower[[p]]) <= tol[1]) hit <- c(hit, paste0(p, "_lower"))
    if (abs(co[[p]] - upper[[p]]) <= tol[2]) hit <- c(hit, paste0(p, "_upper"))
  }
  if (length(hit) == 0) NA_character_ else paste(hit, collapse = ",")
}

#' The 4PL curve.
fourpl <- function(conc_um, top, bottom, log10_ic50, hill) {
  bottom + (top - bottom) /
    (1 + 10^((log10(conc_um) - log10_ic50) * hill))
}

#' Starting values from the data's own shape.
#'
#' A solver started at a fixed guess fails on exactly the curves that matter:
#' a very potent compound whose top dose is already at the plateau, and an
#' inactive one with no inflection at all.
.start_values <- function(conc_um, viability_pct) {
  o <- order(conc_um)
  conc <- conc_um[o]
  via <- viability_pct[o]

  lowest <- via[conc <= stats::quantile(conc, 0.25)]
  highest <- via[conc >= stats::quantile(conc, 0.75)]

  top <- stats::median(lowest)
  bottom <- stats::median(highest)

  # Start IC50 where the data crosses the midpoint between the two plateaus,
  # falling back to the middle of the tested range when it never crosses.
  mid <- (top + bottom) / 2
  crossing <- which(via <= mid)
  log10_ic50 <- if (length(crossing) > 0 && top > bottom) {
    log10(conc[crossing[1]])
  } else {
    mean(range(log10(conc)))
  }

  list(top = top, bottom = bottom, log10_ic50 = log10_ic50, hill = 1)
}

#' Starting values to try, in order.
#'
#' @details More than one is needed because nlsLM fails with "singular
#'   gradient matrix at initial parameter estimates" when the start sits
#'   almost exactly on the solution: there is then no residual curvature for
#'   it to measure. Found by fitting a noiseless simulated curve, where the
#'   data-derived start lands on three of the four true parameters. Real
#'   plates carry noise, but a very clean curve would hit the same wall, and a
#'   fitter that fails on good data is the wrong failure to accept.
#'
#'   Later attempts are deliberately displaced rather than refined, since the
#'   first attempt's problem is being too close, not too far.
.start_ladder <- function(conc_um, viability_pct) {
  from_data <- .start_values(conc_um, viability_pct)
  mid_log <- mean(range(log10(conc_um)))

  list(
    from_data,
    utils::modifyList(from_data, list(hill = 2,
                                      log10_ic50 = from_data$log10_ic50 + 0.5)),
    list(top = max(viability_pct), bottom = min(viability_pct),
         log10_ic50 = mid_log, hill = 1),
    list(top = 100, bottom = 0, log10_ic50 = mid_log, hill = 0.5),

    # Two fallbacks for when every start above is degenerate.
    #
    # The singular-gradient failure happens when the starting asymptotes can
    # already reproduce the data, which is what max()/min() of a very clean
    # curve do. Holding top above everything observed and bottom below it
    # forces a non-zero initial residual, which is what breaks the tie.
    #
    # These exist because all four starts above fail on aarch64 for a
    # noiseless curve while two of them succeed on x86_64: which starts are
    # degenerate depends on floating-point details that differ between
    # architectures. I make no claim that these two cannot be degenerate --
    # the obvious "widen the asymptotes" start I tried first fails on a
    # shallow curve. They were chosen by testing candidates across four
    # curve shapes (steep, shallow, potent, resistant) and keeping those that
    # recovered the true IC50 on all of them. Two rather than one, because
    # they fail in different places and this is the last line of defence.
    #
    # Convergence alone is not the bar: a start with the right hill but
    # mismatched asymptotes converged happily to a local minimum at ic50
    # 0.094 instead of the true 1.0, which is worse than failing outright.
    list(top = max(viability_pct) + 5, bottom = min(viability_pct) - 5,
         log10_ic50 = mid_log, hill = 1.5),
    list(top = max(viability_pct) + 20, bottom = min(viability_pct) - 20,
         log10_ic50 = mid_log, hill = 6)
  )
}

#' Area under the dose-response curve, as mean viability across the range.
#'
#' Trapezoidal integration against log10(concentration), divided by the width
#' of the log range, so the result reads as "average percent viability across
#' the doses tested" -- 100 for a wholly inactive compound, 0 for one that
#' kills at every dose. Computed from the observed concentration-level means,
#' not from the fit, so it still means something when the fit fails.
#'
#' @details Only comparable between compounds tested over the same
#'   concentration series. Palbociclib is dosed 1:2 on these plates against
#'   1:3 for everything else (D10), so its range spans 2.7 log units against
#'   4.8, and its AUC is not comparable with the rest.
auc_mean_viability <- function(conc_um, viability_pct) {
  ok <- !is.na(conc_um) & !is.na(viability_pct) & conc_um > 0
  if (sum(ok) < 2) return(NA_real_)

  agg <- stats::aggregate(list(via = viability_pct[ok]),
                          by = list(conc = conc_um[ok]), FUN = mean)
  agg <- agg[order(agg$conc), ]
  if (nrow(agg) < 2) return(NA_real_)

  x <- log10(agg$conc)
  y <- agg$via
  width <- max(x) - min(x)
  if (width <= 0) return(NA_real_)

  sum(diff(x) * (utils::head(y, -1) + utils::tail(y, -1)) / 2) / width
}

#' Fit one dose-response curve.
#'
#' @param conc_um concentrations in micromolar (treatment wells only)
#' @param viability_pct normalized viability
#' @return a one-row data frame; fit_status is "converged", "failed" or
#'   "insufficient_data", never silently absent
fit_4pl <- function(conc_um, viability_pct, context = "") {
  blank <- function(status, message = NA_character_, n_conc = NA_integer_,
                    n_points = NA_integer_) {
    data.frame(
      fit_status = status, fit_message = message,
      params_at_bound = NA_character_,
      ic50_um = NA_real_, ic50_censored = NA_character_,
      ic50_bound_um = NA_real_, ec50_um = NA_real_,
      min_observed_pct = NA_real_,
      hill = NA_real_, top_pct = NA_real_, bottom_pct = NA_real_,
      ic50_se_log10 = NA_real_, hill_se = NA_real_,
      emax_fitted_pct = NA_real_, emax_observed_pct = NA_real_,
      auc_pct = auc_mean_viability(conc_um, viability_pct),
      conc_min_um = NA_real_, conc_max_um = NA_real_,
      n_conc = n_conc, n_points = n_points, rss = NA_real_,
      start_attempt = NA_integer_,
      stringsAsFactors = FALSE
    )
  }

  ok <- !is.na(conc_um) & !is.na(viability_pct) & conc_um > 0
  conc <- conc_um[ok]
  via <- viability_pct[ok]
  n_conc <- length(unique(conc))

  if (n_conc < MIN_CONC_POINTS) {
    return(blank("insufficient_data",
                 sprintf("%d distinct concentration(s), need %d",
                         n_conc, MIN_CONC_POINTS),
                 n_conc = n_conc, n_points = length(conc)))
  }

  span <- range(log10(conc))

  lower <- c(top = -50, bottom = -50,
             log10_ic50 = span[1] - IC50_EXTRAPOLATION_DECADES,
             hill = HILL_BOUNDS[1])
  upper <- c(top = 200, bottom = 200,
             log10_ic50 = span[2] + IC50_EXTRAPOLATION_DECADES,
             hill = HILL_BOUNDS[2])

  fit <- NULL
  attempt <- 0L
  last_error <- NA_character_
  for (start in .start_ladder(conc, via)) {
    attempt <- attempt + 1L
    candidate <- try(minpack.lm::nlsLM(
      via ~ fourpl(conc, top, bottom, log10_ic50, hill),
      start = start, lower = lower, upper = upper,
      control = minpack.lm::nls.lm.control(maxiter = 200)
    ), silent = TRUE)

    if (!inherits(candidate, "try-error")) {
      fit <- candidate
      break
    }
    last_error <- trimws(sub("^.*: ", "", as.character(candidate)))
  }

  if (is.null(fit)) {
    out <- blank("failed", last_error,
                 n_conc = n_conc, n_points = length(conc))
    out$conc_min_um <- min(conc)
    out$conc_max_um <- max(conc)
    out$emax_observed_pct <- mean(via[conc == max(conc)])
    return(out)
  }

  # Lowest viability actually reached, averaged over replicates at each dose.
  # This is the check the fitted parameters cannot provide.
  conc_means <- stats::aggregate(list(v = via), by = list(c = conc), FUN = mean)
  min_observed <- min(conc_means$v)

  co <- stats::coef(fit)
  se <- tryCatch(summary(fit)$coefficients[, "Std. Error"],
                 error = function(e) c(log10_ic50 = NA_real_, hill = NA_real_))
  ic50 <- 10^unname(co[["log10_ic50"]])

  # An IC50 outside the tested range is an extrapolation, not a measurement.
  # It is reported with the flag rather than withheld, because "greater than
  # the top dose" is a real and useful result -- but it must not be compared
  # numerically against an interpolated one.
  # An IC50 is a concentration at which viability reaches 50%. If no dose
  # tested got there, no such concentration was measured, whatever the fit
  # returns -- and this is checked against the observed means, not the fitted
  # curve, because the curve can manufacture a crossing out of an
  # extrapolated asymptote.
  #
  # Found by inspecting real output. Olaparib against ORG-CR-031 passed QC,
  # was not censored by the range test, and reported IC50 = 9.38 uM. Its
  # observed curve never falls below 73.5%: 99% at 3.33 uM, 82% at 10, 73% at
  # 30. The solver reached 50% only by pinning `bottom` to -50% viability --
  # physically impossible, since 0% is complete kill -- and drawing a near
  # vertical step. The range test could not catch it, because 9.38 uM is
  # inside the tested range. The number was wrong, not merely uncertain.
  censored <- if (min_observed > 50) "not_reached"
              else if (ic50 > max(conc)) "above_range"
              else if (ic50 < min(conc)) "below_range"
              else NA_character_

  # When censored, the fitted number carries false precision: olaparib on
  # ORG-LU-022 fits an IC50 of 844 uM against a top dose of 30. The honest
  # result is "> 30 uM", so the tested bound is reported alongside, and
  # ic50_bound_um -- not ic50_um -- is what belongs in a comparison or a
  # figure. ic50_um is kept so the fit stays reproducible.
  bound <- switch(as.character(censored),
                  above_range = , not_reached = max(conc),
                  below_range = min(conc), NA_real_)

  data.frame(
    fit_status = "converged",
    fit_message = NA_character_,
    params_at_bound = .params_at_bound(co, lower, upper),
    # Blanked when the response never reached 50%: there is no such
    # concentration, so offering a number invites it into a mean or a figure.
    # The fitted inflection point is kept separately as ec50_um, so the curve
    # is still reproducible and the shape still comparable.
    ic50_um = if (identical(censored, "not_reached")) NA_real_ else ic50,
    ic50_censored = censored,
    ic50_bound_um = bound,
    # The 4PL's own inflection parameter: the midpoint between the fitted top
    # and bottom, which is not the same thing as 50% viability unless the
    # curve spans it. Reported under its own name to keep the two apart.
    ec50_um = ic50,
    min_observed_pct = min_observed,
    hill = unname(co[["hill"]]),
    top_pct = unname(co[["top"]]),
    bottom_pct = unname(co[["bottom"]]),
    ic50_se_log10 = unname(if ("log10_ic50" %in% names(se))
                             se[["log10_ic50"]] else NA_real_),
    hill_se = unname(if ("hill" %in% names(se)) se[["hill"]] else NA_real_),
    # Two readings of maximum effect: the curve's lower asymptote, which can
    # sit beyond the doses tested, and the lowest viability actually measured,
    # which cannot. Reporting both makes an extrapolated plateau visible.
    emax_fitted_pct = unname(co[["bottom"]]),
    emax_observed_pct = mean(via[conc == max(conc)]),
    auc_pct = auc_mean_viability(conc, via),
    conc_min_um = min(conc),
    conc_max_um = max(conc),
    n_conc = n_conc,
    n_points = length(conc),
    rss = sum(stats::residuals(fit)^2),
    # Which starting point the fit came from. A curve that needed the ladder
    # is worth a second look even when it converged.
    start_attempt = attempt,
    stringsAsFactors = FALSE
  )
}

#' Fit every compound on every plate read.
#'
#' Fits are produced for all reads, QC failures and superseded reads included.
#' Filtering happens where someone can see it, not here (D4).
fit_all_curves <- function(wells) {
  treat <- wells[wells$well_type == "treatment" & !is.na(wells$compound) &
                   !is.na(wells$conc_um), ]
  keys <- unique(treat[, c("plate_barcode", "read_time", "compound")])
  keys <- keys[order(keys$plate_barcode, keys$read_time, keys$compound), ]

  out <- vector("list", nrow(keys))
  for (i in seq_len(nrow(keys))) {
    one <- treat[treat$plate_barcode == keys$plate_barcode[i] &
                   treat$read_time == keys$read_time[i] &
                   treat$compound == keys$compound[i], ]

    out[[i]] <- cbind(
      data.frame(plate_barcode = keys$plate_barcode[i],
                 read_time = keys$read_time[i],
                 compound = keys$compound[i],
                 n_wells = nrow(one),
                 n_excluded_wells = sum(is.na(one$viability_pct)),
                 dilution = one$dilution[1],
                 stringsAsFactors = FALSE),
      fit_4pl(one$conc_um, one$viability_pct,
              context = paste(keys$plate_barcode[i], keys$compound[i]))
    )
  }
  do.call(rbind, out)
}
