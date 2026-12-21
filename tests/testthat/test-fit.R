# Tests for 4PL dose-response fitting.
#
# A curve fitter is easy to make look right: it returns four numbers for any
# input. These tests check that it recovers parameters it was not told, that
# it says so when the data cannot support an answer, and that it does not
# dress up a bound as a measurement.

source_r("fit.R")
source_r("qc.R")
source_r("normalize.R")
source_r("orient.R")
source_r("parse_reader.R")
source_r("parse_layouts.R")
source_r("parse_runsheet.R")

#' A ten-point, four-replicate series like the real plates.
sim_curve <- function(top = 100, bottom = 5, ic50 = 0.1, hill = 1,
                      top_conc = 10, dilution = 3, n_points = 10,
                      replicates = 4, noise_sd = 0, seed = 1) {
  set.seed(seed)
  conc <- top_conc / dilution^(seq_len(n_points) - 1)
  conc <- rep(conc, each = replicates)
  via <- fourpl(conc, top, bottom, log10(ic50), hill)
  list(conc = conc, via = via + stats::rnorm(length(via), 0, noise_sd))
}

# --- Parameter recovery ------------------------------------------------------

test_that("the fitter recovers parameters it was not given", {
  s <- sim_curve(top = 100, bottom = 5, ic50 = 0.1, hill = 1.2)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$fit_status, "converged")
  expect_equal(got$ic50_um, 0.1, tolerance = 1e-4)
  expect_equal(got$hill, 1.2, tolerance = 1e-4)
  expect_equal(got$top_pct, 100, tolerance = 1e-4)
  expect_equal(got$bottom_pct, 5, tolerance = 1e-4)
  expect_true(is.na(got$ic50_censored))
  expect_true(is.na(got$params_at_bound))
})

test_that("recovery survives realistic noise", {
  s <- sim_curve(ic50 = 0.25, hill = 1.5, noise_sd = 8, seed = 11)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$fit_status, "converged")
  expect_equal(got$ic50_um, 0.25, tolerance = 0.25)   # within 25%
  expect_equal(got$hill, 1.5, tolerance = 0.5)
})

test_that("a steep curve is recovered without pinning the Hill bound", {
  s <- sim_curve(ic50 = 1, hill = 4)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$hill, 4, tolerance = 1e-3)
  expect_true(is.na(got$params_at_bound))
})

test_that("the fit does not depend on a lucky starting value", {
  # Starting values come from the data's shape, so a curve whose inflection
  # sits at either end of the range must still be found.
  potent <- fit_4pl(sim_curve(ic50 = 0.0005)$conc, sim_curve(ic50 = 0.0005)$via)
  expect_equal(potent$ic50_um, 0.0005, tolerance = 1e-5)

  weak <- sim_curve(ic50 = 8)
  expect_equal(fit_4pl(weak$conc, weak$via)$ic50_um, 8, tolerance = 0.01)
})

# --- Censoring ----------------------------------------------------------------

test_that("a compound whose IC50 is past the top dose is censored and bounded", {
  # IC50 ten times the top dose: the data shows only the beginning of a
  # decline and never halves, so this is reported as not_reached rather than
  # above_range -- the stronger statement of the two, and the one grounded in
  # the observed data rather than in the fit.
  s <- sim_curve(ic50 = 100, top_conc = 10, noise_sd = 2, seed = 5)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$ic50_censored, "not_reached")
  expect_equal(got$ic50_bound_um, 10)
  expect_true(is.na(got$ic50_um))
  # The fitted inflection is past the top dose, which is consistent but is
  # not what gets reported.
  expect_gt(got$ec50_um, 10)
})

test_that("not_reached takes precedence over the range tests", {
  # Both conditions hold at once here. not_reached wins because it is the
  # stronger claim: a curve that never halves has not bracketed its IC50,
  # whatever the fitted midpoint happens to be. In this batch that makes
  # above_range unreachable in practice -- all 15 censored fits are
  # not_reached -- and the range tests remain as guards for a fit whose
  # midpoint escapes the range while the data does cross 50%.
  s <- sim_curve(ic50 = 100, top_conc = 10, noise_sd = 2, seed = 5)
  got <- fit_4pl(s$conc, s$via)

  expect_gt(got$min_observed_pct, 50)
  expect_gt(got$ec50_um, got$conc_max_um)
  expect_equal(got$ic50_censored, "not_reached")
})

test_that("an IC50 below the tested range is censored and bounded", {
  # Just below the lowest dose: the decline is still visible at the bottom of
  # the series, so the curve is identifiable but the midpoint is not bracketed.
  # (Pushed far below the range the data is simply a flat line at `bottom`,
  # with no information about where the IC50 sits -- a different failure, and
  # not what this test is about.)
  s <- sim_curve(ic50 = 0.0002, top_conc = 10, noise_sd = 1, seed = 6)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$ic50_censored, "below_range")
  expect_equal(got$ic50_bound_um, min(s$conc))
})

test_that("an IC50 is refused when viability never reaches 50 percent", {
  # The failure the range test cannot see: a compound that bends the curve
  # but never halves viability. A 4PL will still report an inflection, found
  # by extrapolating `bottom` below zero, and that inflection is inside the
  # tested range -- so only the observed data exposes it.
  s <- sim_curve(top = 100, bottom = 70, ic50 = 1, hill = 2, top_conc = 10)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$ic50_censored, "not_reached")
  expect_true(is.na(got$ic50_um))            # no such concentration exists
  expect_equal(got$ic50_bound_um, 10)        # reportable as "> 10 uM"
  expect_gt(got$min_observed_pct, 50)
  # The fitted inflection is still available for the curve's shape.
  expect_false(is.na(got$ec50_um))
})

test_that("an IC50 is allowed when viability does reach 50 percent", {
  s <- sim_curve(top = 100, bottom = 10, ic50 = 1, hill = 2, top_conc = 10,
                 noise_sd = 3, seed = 4)
  got <- fit_4pl(s$conc, s$via)

  expect_true(is.na(got$ic50_censored))
  expect_equal(got$ic50_um, 1, tolerance = 0.1)
  expect_lt(got$min_observed_pct, 50)
})

test_that("an interpolated IC50 carries no bound", {
  s <- sim_curve(ic50 = 0.1, top_conc = 10)
  got <- fit_4pl(s$conc, s$via)

  expect_true(is.na(got$ic50_censored))
  expect_true(is.na(got$ic50_bound_um))
})

# --- Bounds -------------------------------------------------------------------

test_that("a Hill slope stopped by its bound is named, not reported as a number", {
  # A near-step response: the data supports any slope above some large value,
  # so the solver walks to the bound and stops. Found in the real batch on
  # olaparib against ORG-CR-031, which converged at hill 9.97.
  s <- sim_curve(ic50 = 0.1, hill = 40)
  got <- fit_4pl(s$conc, s$via)

  expect_match(got$params_at_bound, "hill_upper")
  expect_gt(got$hill, 9)
})

test_that("an unidentifiable bottom is named", {
  # A compound whose response never plateaus: there is no lower asymptote in
  # the data, so the solver pushes bottom to its bound. Six of the real
  # batch's fits do this, all of them censored above range as well.
  s <- sim_curve(ic50 = 500, hill = 0.5, top_conc = 10, noise_sd = 1, seed = 9)
  got <- fit_4pl(s$conc, s$via)

  expect_false(is.na(got$params_at_bound))
  expect_equal(got$ic50_censored, "not_reached")
})

test_that("a noiseless curve still fits", {
  # nlsLM fails with "singular gradient matrix at initial parameter
  # estimates" when the starting values land almost exactly on the solution,
  # which is what the data-derived start does on perfect data. The start
  # ladder exists for this. A real plate always carries noise, but a very
  # clean curve would hit the same wall, and failing on good data is the
  # wrong failure to accept.
  s <- sim_curve(top = 100, bottom = 10, ic50 = 1, hill = 2, noise_sd = 0)
  got <- fit_4pl(s$conc, s$via)

  expect_equal(got$fit_status, "converged")
  expect_equal(got$ic50_um, 1, tolerance = 1e-4)
  expect_equal(got$top_pct, 100, tolerance = 1e-3)
  expect_equal(got$bottom_pct, 10, tolerance = 1e-3)

  # Deliberately NOT asserting which ladder entry succeeded. That was
  # `expect_gt(start_attempt, 1)`, and it failed on arm64: which starts are
  # singular depends on floating-point details that differ between
  # architectures, and with noise above about 1e-6 the first start begins
  # succeeding here too. The assertion pinned a knife-edge rather than a
  # behaviour. What matters is that clean data fits and recovers the
  # parameters, which is what is checked above.
})

test_that("the ladder's fallback starts fit every curve shape on their own", {
  # The arm64 failure was that all four original starts were degenerate at
  # once, which never happens on x86_64. This asserts the property that
  # protects against it: the last two entries must each fit, by themselves,
  # across the range of shapes a plate produces -- so if everything earlier
  # is degenerate on some architecture, the fit still lands on the right
  # answer rather than merely converging somewhere.
  shapes <- list(
    steep     = list(top = 100, bottom = 10, ic50 = 1,    hill = 2),
    shallow   = list(top = 100, bottom = 70, ic50 = 1,    hill = 2),
    potent    = list(top = 100, bottom = 5,  ic50 = 0.01, hill = 1),
    resistant = list(top = 90,  bottom = 20, ic50 = 3,    hill = 4)
  )

  for (nm in names(shapes)) {
    p <- shapes[[nm]]
    s <- sim_curve(top = p$top, bottom = p$bottom, ic50 = p$ic50,
                   hill = p$hill, noise_sd = 0)
    ladder <- .start_ladder(s$conc, s$via)
    span <- range(log10(s$conc))

    for (i in c(length(ladder) - 1L, length(ladder))) {
      fit <- try(minpack.lm::nlsLM(
        via ~ fourpl(conc, top, bottom, log10_ic50, hill),
        data = data.frame(conc = s$conc, via = s$via),
        start = ladder[[i]],
        lower = c(top = -50, bottom = -50,
                  log10_ic50 = span[1] - IC50_EXTRAPOLATION_DECADES,
                  hill = HILL_BOUNDS[1]),
        upper = c(top = 200, bottom = 200,
                  log10_ic50 = span[2] + IC50_EXTRAPOLATION_DECADES,
                  hill = HILL_BOUNDS[2]),
        control = minpack.lm::nls.lm.control(maxiter = 200)
      ), silent = TRUE)

      expect_false(inherits(fit, "try-error"),
                   info = sprintf("%s curve, fallback start %d", nm, i))
      if (!inherits(fit, "try-error")) {
        # Converging is not enough: it must converge to the right place.
        expect_equal(10^stats::coef(fit)[["log10_ic50"]], p$ic50,
                     tolerance = 1e-3,
                     info = sprintf("%s curve, fallback start %d", nm, i))
      }
    }
  }
})

test_that("clean real-world curves do not need the start ladder", {
  # The ladder is a fallback, not the normal path: if ordinary noisy data
  # needed it, the starting values would be wrong rather than too good.
  s <- sim_curve(ic50 = 0.3, hill = 1.3, noise_sd = 5, seed = 21)
  expect_equal(fit_4pl(s$conc, s$via)$start_attempt, 1)
})

# --- Refusals -----------------------------------------------------------------

test_that("too few concentrations is refused, not fitted", {
  got <- fit_4pl(c(1, 0.1, 0.01), c(100, 60, 20))

  expect_equal(got$fit_status, "insufficient_data")
  expect_match(got$fit_message, "need 4")
  expect_true(is.na(got$ic50_um))
  # A four-parameter curve through three concentrations would fit perfectly
  # and mean nothing.
  expect_equal(got$n_conc, 3)
})

test_that("excluded wells are dropped and counted, not fitted as zeroes", {
  s <- sim_curve(ic50 = 0.1)
  s$via[c(3, 17, 31)] <- NA          # e.g. detector overflow

  got <- fit_4pl(s$conc, s$via)
  expect_equal(got$n_points, length(s$conc) - 3)
  expect_equal(got$ic50_um, 0.1, tolerance = 1e-3)
})

test_that("zero and negative concentrations are dropped", {
  # Vehicle wells carry conc_um = NA, but a zero would break the log scale.
  s <- sim_curve(ic50 = 0.1)
  got <- fit_4pl(c(s$conc, 0, -1), c(s$via, 100, 100))
  expect_equal(got$n_points, length(s$conc))
})

# --- AUC -----------------------------------------------------------------------

test_that("AUC reads as mean percent viability across the range", {
  conc <- 10 / 3^(0:9)
  # A wholly inactive compound sits at 100% everywhere.
  expect_equal(auc_mean_viability(conc, rep(100, 10)), 100)
  # One that kills at every dose sits at 0.
  expect_equal(auc_mean_viability(conc, rep(0, 10)), 0)
  expect_equal(auc_mean_viability(conc, rep(40, 10)), 40)
})

test_that("a more potent compound has a lower AUC", {
  potent <- sim_curve(ic50 = 0.001, top_conc = 10)
  weak <- sim_curve(ic50 = 5, top_conc = 10)

  expect_lt(auc_mean_viability(potent$conc, potent$via),
            auc_mean_viability(weak$conc, weak$via))
})

test_that("AUC is computed even when the fit cannot be", {
  # AUC comes from the observed means, so it survives a refused fit -- which
  # is the point of not deriving it from the curve.
  got <- fit_4pl(c(1, 0.1, 0.01), c(100, 60, 20))
  expect_equal(got$fit_status, "insufficient_data")
  expect_false(is.na(got$auc_pct))
})

test_that("AUC is not clipped to 0-100", {
  # An inactive compound scatters above the vehicle mean, so an AUC slightly
  # over 100 is real measurement noise. Clipping would hide it.
  conc <- 10 / 3^(0:9)
  expect_gt(auc_mean_viability(conc, rep(104, 10)), 100)
})

test_that("AUC needs at least two concentrations", {
  expect_true(is.na(auc_mean_viability(c(1, 1, 1), c(50, 50, 50))))
  expect_true(is.na(auc_mean_viability(1, 50)))
})

# --- The real batch -------------------------------------------------------------

real_fits <- local({
  cache <- NULL
  function() {
    if (is.null(cache)) {
      reader <- parse_reader_dir(project_root("data", "raw", "reader_exports"))
      lay <- parse_layouts(project_root("data", "raw", "plate_layouts.xlsx"),
                           load_compound_aliases(
                             project_root("config", "compound_aliases.csv")))
      ann <- load_annotations(project_root("config", "annotations.yml"))
      runs <- parse_run_sheet(
        project_root("data", "raw", "run_sheet.csv"),
        plate_reads = reader$plates, annotations = ann,
        registry = parse_model_registry(
          project_root("data", "raw", "model_registry.csv")))$runs
      j <- orient_and_join(reader$wells, runs, lay$wells,
                           orientation_overrides_from_annotations(ann))
      wells <- normalize_all(j$wells, artefact_rows_from_annotations(ann))
      qc <- resolve_duplicate_reads(qc_all_reads(j$wells))
      f <- fit_all_curves(wells)
      f <- merge(f, runs[, c("plate_barcode", "model_id")], by = "plate_barcode")
      f <- merge(f, qc[, c("plate_barcode", "read_time", "qc_pass",
                           "superseded")],
                 by = c("plate_barcode", "read_time"))
      cache <<- f
    }
    cache
  }
})

skip_unless_packet <- function() {
  skip_if_not(file.exists(project_root("data", "raw", "run_sheet.csv")),
              "packet not mounted")
}

#' One usable fit, by model and compound.
usable <- function(f, model, cmp) {
  one <- f[f$model_id == model & f$compound == cmp & !f$superseded, ]
  one[1, ]
}

test_that("every compound on every read produces a fit record", {
  skip_unless_packet()
  f <- real_fits()

  # 8 compounds on each of 7 reads.
  expect_equal(nrow(f), 56)
  expect_true(all(f$n_conc == 10))
  expect_true(all(f$n_wells == 40))
  # No fit is silently missing: every row has a status.
  expect_true(all(f$fit_status %in%
                    c("converged", "failed", "insufficient_data")))
})

test_that("fits exist for the QC-failing plate rather than being dropped", {
  skip_unless_packet()
  f <- real_fits()
  failing <- f[!f$qc_pass & !f$superseded, ]

  # MC384-10237 fails QC and is still fitted, so the flag travels with the
  # result instead of the result disappearing (D4).
  expect_equal(nrow(failing), 8)
  expect_equal(unique(failing$model_id), "ORG-BR-045")
})

test_that("the KRAS G12C model responds to its targeted drugs", {
  skip_unless_packet()
  f <- real_fits()

  # ORG-LU-014 is KRAS G12C: sotorasib and trametinib should both work, and
  # the EGFR inhibitor should not.
  soto <- usable(f, "ORG-LU-014", "Sotorasib")
  tram <- usable(f, "ORG-LU-014", "Trametinib")
  osi <- usable(f, "ORG-LU-014", "Osimertinib")

  expect_true(is.na(soto$ic50_censored))
  expect_lt(soto$ic50_um, 1)
  expect_lt(soto$emax_observed_pct, 25)

  expect_true(is.na(tram$ic50_censored))
  expect_lt(tram$emax_observed_pct, 25)

  expect_equal(osi$ic50_censored, "not_reached")
  expect_gt(osi$emax_observed_pct, 75)
})

test_that("the EGFR L858R model responds to osimertinib", {
  skip_unless_packet()
  f <- real_fits()

  # ORG-LU-022 carries EGFR L858R, and is the plate whose row P evaporated.
  # A clean osimertinib curve here is downstream evidence that the row-wise
  # normalization in D3 worked.
  osi <- usable(f, "ORG-LU-022", "Osimertinib")
  expect_true(is.na(osi$ic50_censored))
  expect_lt(osi$ic50_um, 0.1)
  expect_lt(osi$emax_observed_pct, 15)

  # And it should not respond to the KRAS G12C inhibitor the way ORG-LU-014
  # does. The contrast is categorical, not a ratio: one model has a measured
  # IC50 and the other never halves. Comparing the two as numbers is exactly
  # what blanking a not_reached IC50 is meant to prevent.
  soto_resistant <- usable(f, "ORG-LU-022", "Sotorasib")
  soto_sensitive <- usable(f, "ORG-LU-014", "Sotorasib")

  expect_equal(soto_resistant$ic50_censored, "not_reached")
  expect_true(is.na(soto_sensitive$ic50_censored))
  expect_gt(soto_resistant$ec50_um, soto_sensitive$ec50_um * 10)
  expect_gt(soto_resistant$auc_pct, soto_sensitive$auc_pct + 20)
})

test_that("ORG-CR-031 shows only a partial trametinib response", {
  skip_unless_packet()
  f <- real_fits()

  # The model the open problem describes as looking resistant, and the
  # clearest case for the not_reached rule. Before it, this fit reported
  # IC50 = 0.35 uM, which reads as a sensitive result and would have been
  # straightforwardly misleading in the memo. Viability bottoms out at 52.3%:
  # the compound bends the curve without ever halving viability.
  tram <- usable(f, "ORG-CR-031", "Trametinib")
  expect_equal(tram$ic50_censored, "not_reached")
  expect_true(is.na(tram$ic50_um))
  expect_gt(tram$min_observed_pct, 50)
  expect_lt(tram$min_observed_pct, 60)

  # Against a model that genuinely responds, the difference shows up in all
  # three summaries, which is why reporting Emax and AUC alongside matters:
  # any one of them alone can be read the wrong way.
  sensitive <- usable(f, "ORG-LU-014", "Trametinib")
  expect_true(is.na(sensitive$ic50_censored))
  expect_gt(tram$ec50_um, sensitive$ec50_um * 10)      # ~35x on EC50
  expect_gt(tram$min_observed_pct, sensitive$min_observed_pct + 30)
  expect_gt(tram$auc_pct, sensitive$auc_pct + 25)
})

test_that("censored fits report the tested bound, not the fitted number", {
  skip_unless_packet()
  f <- real_fits()
  censored <- f[!is.na(f$ic50_censored) & f$fit_status == "converged", ]

  expect_gt(nrow(censored), 0)
  # Every censored row carries a bound, and the bound is a dose actually used.
  expect_false(any(is.na(censored$ic50_bound_um)))
  above <- censored[censored$ic50_censored == "above_range", ]
  expect_true(all(above$ic50_bound_um == above$conc_max_um))
  expect_true(all(above$ic50_um > above$ic50_bound_um))
})

test_that("no bound-pinned fit reports an IC50 as if it were measured", {
  skip_unless_packet()
  f <- real_fits()
  bounded <- f[!is.na(f$params_at_bound), ]
  expect_gt(nrow(bounded), 0)

  # I first asserted here that every bounded fit would also be censored,
  # QC-failed or superseded -- that a bound could never sit under an
  # otherwise-clean result. The batch disproved it: olaparib against
  # ORG-CR-031 passes QC, is not superseded, and its fitted inflection falls
  # inside the tested range, yet its Hill slope is pinned at 9.97. The
  # not_reached rule is what now covers that case, so the weaker and true
  # claim is this one.
  clean <- bounded[bounded$qc_pass & !bounded$superseded &
                     is.na(bounded$ic50_censored), ]
  expect_true(all(is.na(clean$ic50_um)))
})

test_that("the olaparib fit that fooled the range test is now refused", {
  skip_unless_packet()
  f <- real_fits()
  one <- usable(f, "ORG-CR-031", "Olaparib")

  # Observed: 99% at 3.33 uM, 82% at 10, 73.5% at 30. Never halves.
  expect_gt(one$min_observed_pct, 70)
  expect_equal(one$ic50_censored, "not_reached")
  expect_true(is.na(one$ic50_um))
  expect_equal(one$ic50_bound_um, 30)
  # It converged, and its Hill slope sits on the bound: both facts are kept
  # rather than being tidied away by the censoring.
  expect_equal(one$fit_status, "converged")
  expect_match(one$params_at_bound, "hill_upper")
})

test_that("palbociclib's narrower dilution series is visible in the data", {
  skip_unless_packet()
  f <- real_fits()
  palbo <- f[f$compound == "Palbociclib" & !f$superseded, ]

  # Dosed 1:2 rather than 1:3 (D10), so its range spans far fewer log units
  # and its AUC is not comparable with the other compounds'.
  expect_true(all(palbo$dilution == 2))
  span <- log10(palbo$conc_max_um) - log10(palbo$conc_min_um)
  expect_lt(unique(round(span, 2)), 3)

  others <- f[f$compound == "Trametinib" & !f$superseded, ]
  other_span <- log10(others$conc_max_um) - log10(others$conc_min_um)
  expect_gt(unique(round(other_span, 2)), 4)
})

test_that("the superseded cold read fits worse than its re-read", {
  skip_unless_packet()
  f <- real_fits()
  cold <- f[f$plate_barcode == "MC384-10236" & f$superseded, ]
  warm <- f[f$plate_barcode == "MC384-10236" & !f$superseded, ]

  # Not a formal criterion, but a useful consistency check: a plate that
  # fails QC should produce visibly worse curves. Residual sum of squares is
  # five times higher on the cold read, 5798 against 1097 at the median.
  expect_gt(median(cold$rss, na.rm = TRUE),
            4 * median(warm$rss, na.rm = TRUE))

  # Counting bounded parameters does NOT separate them, which I expected it
  # would: the warm read has more. Its alpelisib and olaparib curves are
  # genuinely flat, so `bottom` is unidentifiable and pins; on the cold read
  # the same two compounds are buried in noise that masks the flatness. Noise
  # can hide an unidentifiable parameter, so the bound count measures
  # identifiability, not data quality.
  expect_gte(sum(!is.na(warm$params_at_bound)),
             sum(!is.na(cold$params_at_bound)))
})
