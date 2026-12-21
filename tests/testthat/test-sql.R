# Tests for the Challenge 2 queries.
#
# These run the actual .sql files against the packet's database, so an edit
# that changes a result has to change a test too. Several of them assert the
# *counterfactual* -- what the obvious query would have returned -- because
# that is the thing worth protecting: each of these queries exists to avoid a
# specific wrong answer that looks right.

skip_unless_genomics <- function() {
  skip_if_not(file.exists(project_root("data", "genomics.duckdb")),
              "genomics.duckdb not mounted")
}

genomics <- function() {
  con <- DBI::dbConnect(duckdb::duckdb(),
                        project_root("data", "genomics.duckdb"),
                        read_only = TRUE)
  con
}

run_sql_file <- function(con, n) {
  sql <- paste(readLines(project_root("sql", sprintf("q%d.sql", n)),
                         warn = FALSE), collapse = "\n")
  DBI::dbGetQuery(con, sql)
}

# --- Q1 ----------------------------------------------------------------------

test_that("q1 returns exactly one current record per model and compound", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 1)

  expect_equal(nrow(got), 515)
  expect_equal(nrow(unique(got[, c("model_id", "compound")])), nrow(got))
  # Case folding merges six pairs that the stored identifiers keep apart.
  raw_pairs <- DBI::dbGetQuery(con, "
    SELECT count(*) n FROM (SELECT DISTINCT model_id, compound FROM drug_response)")$n
  expect_equal(raw_pairs, 521)
  expect_equal(nrow(got), raw_pairs - 6)
})

test_that("q1 emits no non-canonical identifiers", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 1)

  expect_true(all(got$model_id == toupper(trimws(got$model_id))))
  expect_true(all(got$compound == tolower(trimws(got$compound))))
})

test_that("q1 would return a STALE record without case folding", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))

  # The failure this query is built to avoid, stated as a test. Grouping on
  # the stored identifier returns ORG-CR-304's R2026.2 sotorasib record as
  # current, when its R2026.3 record exists under 'org-cr-304'. Not a missing
  # row -- a plausible, out-of-date one.
  naive <- DBI::dbGetQuery(con, "
    SELECT release_id FROM drug_response
    WHERE model_id = 'ORG-CR-304' AND compound = 'sotorasib'
    ORDER BY released_at DESC LIMIT 1")
  expect_equal(naive$release_id, "R2026.2")

  folded <- run_sql_file(con, 1)
  current <- folded[folded$model_id == "ORG-CR-304" &
                      folded$compound == "sotorasib", ]
  expect_equal(current$release_id, "R2026.3")
})

test_that("q1 flags the conflicting duplicate rather than hiding the tie-break", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 1)

  one <- got[got$model_id == "ORG-LU-665" & got$compound == "gemcitabine", ]
  expect_equal(nrow(one), 1)
  expect_equal(one$n_source_rows, 2)
  expect_true(one$ambiguous_duplicate)

  # Exact duplicates are deduplicated but not flagged as ambiguous: there is
  # nothing to choose between identical rows.
  exact <- got[got$model_id == "ORG-PA-434" & got$compound == "paclitaxel", ]
  expect_equal(exact$n_source_rows, 2)
  expect_false(exact$ambiguous_duplicate)

  expect_equal(sum(got$ambiguous_duplicate), 1)
})

test_that("q1 marks the record whose model does not exist", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 1)

  unknown <- got[!got$model_in_registry, ]
  expect_equal(unique(unknown$model_id), "ORG-LU-999")
  expect_setequal(unknown$compound, c("sotorasib", "trametinib"))
})

# --- Q2 ----------------------------------------------------------------------

test_that("q2 finds all nine KRAS G12C models, not the six written p.G12C", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))

  # The counterfactual. An equality filter on the commonest spelling returns a
  # clean-looking two thirds of the cohort.
  naive <- DBI::dbGetQuery(con, "
    SELECT count(*) n FROM variants
    WHERE gene = 'KRAS' AND protein_change = 'p.G12C'")$n
  expect_equal(naive, 6)

  all_forms <- DBI::dbGetQuery(con, "
    SELECT count(*) n FROM variants
    WHERE upper(trim(gene)) = 'KRAS'
      AND upper(regexp_replace(trim(protein_change), '^p\\.', ''))
            IN ('G12C', 'GLY12CYS')")$n
  expect_equal(all_forms, 9)
})

test_that("q2 returns the eight models passing the VAF threshold", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 2)

  expect_equal(nrow(got), 8)
  # ORG-LU-211 carries G12C at VAF 0.061 and is excluded by the threshold,
  # not by a notation mismatch.
  expect_false("ORG-LU-211" %in% got$model_id)
  expect_true(all(got$kras_g12c_vaf >= 0.10))

  # Each notation is represented: p.G12C, bare G12C, and the three-letter
  # form. If any were dropped, these would be the rows to go missing.
  expect_true("ORG-LU-652" %in% got$model_id)   # G12C
  expect_true("ORG-LU-210" %in% got$model_id)   # p.Gly12Cys
  expect_true("ORG-PA-553" %in% got$model_id)   # stored org-pa-553
})

test_that("q2 keeps the pancreas model that case folding rescues", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 2)

  # ORG-PA-553 is the only pancreas model in the G12C set, and its variant row
  # is stored lower-case. Without folding, a whole tissue leaves this answer.
  pancreas <- got[got$tissue == "Pancreas", ]
  expect_equal(nrow(pancreas), 1)
  expect_equal(pancreas$model_id, "ORG-PA-553")
})

test_that("q2 identifies the G12C models that do NOT respond to sotorasib", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 2)

  expect_equal(sum(got$below_tissue_median), 6)
  # The biologically interesting pair: target present, no response.
  resistant <- got$model_id[!got$below_tissue_median]
  expect_setequal(resistant, c("ORG-LU-189", "ORG-LU-652"))
  expect_true(all(got$sotorasib_auc[!got$below_tissue_median] > 0.9))
})

# --- Q3 ----------------------------------------------------------------------

test_that("q3 counts each model once per compound", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 3)

  expect_equal(nrow(got), 10)
  # 60 models exist, so no compound can have been tested in more than 60.
  # Counting raw records instead of current ones would exceed this.
  expect_true(all(got$n_models_tested <= 60))
  expect_true(all(got$n_models_censored_ic50 <= got$n_models_tested))
})

test_that("q3 would overcount without taking current results first", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))

  # Counting records rather than models inflates every compound, because 195
  # model x compound pairs appear in more than one release.
  naive <- DBI::dbGetQuery(con, "
    SELECT compound, count(*) n FROM drug_response
    GROUP BY compound ORDER BY compound")
  got <- run_sql_file(con, 3)

  expect_true(all(naive$n >= got$n_models_tested))
  expect_gt(sum(naive$n) - sum(got$n_models_tested), 100)
})

test_that("q3 separates the unknown model from the counts", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 3)

  # ORG-LU-999 has sotorasib and trametinib results and no model row.
  expect_equal(sum(got$n_unknown_models), 2)
  expect_setequal(got$compound[got$n_unknown_models > 0],
                  c("sotorasib", "trametinib"))
})

test_that("q3 shows targeted agents censored and cytotoxics not", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 3)

  cytotoxic <- got[got$compound %in% c("5-fluorouracil", "gemcitabine",
                                       "oxaliplatin", "paclitaxel"), ]
  targeted <- got[got$compound %in% c("adagrasib", "osimertinib",
                                      "sotorasib"), ]

  # A cytotoxic kills most models at the doses tested, so its IC50 is reached.
  expect_true(all(cytotoxic$n_models_censored_ic50 == 0))
  # A targeted agent only works on the minority carrying its target.
  expect_true(all(targeted$n_models_censored_ic50 > 30))
  expect_lt(max(cytotoxic$median_auc), min(targeted$median_auc))
})

# --- Q4 ----------------------------------------------------------------------

test_that("q4 reports every problem class found by exploration", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 4)

  expect_equal(nrow(got), 44)
  expect_setequal(unique(got$severity), c("error", "warning"))
  expect_equal(sum(got$severity == "error"), 23)

  expect_setequal(unique(got$check_name), c(
    "identifier_case_variant", "orphaned_model_id",
    "duplicate_key_conflicting_values", "duplicate_key_identical_values",
    "impossible_value", "protein_change_notation_variant",
    "protein_change_three_letter_code", "protein_change_missing_prefix",
    "censored_ic50_has_point_value"
  ))
})

test_that("q4 names both case-variant identifiers", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 4)

  case_var <- got[got$check_name == "identifier_case_variant", ]
  expect_setequal(case_var$entity_key, c("ORG-CR-304", "ORG-PA-553"))
  expect_true(all(case_var$severity == "error"))
})

test_that("q4 tells conflicting duplicates apart from identical ones", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 4)

  conflicting <- got[got$check_name == "duplicate_key_conflicting_values", ]
  identical_rows <- got[got$check_name == "duplicate_key_identical_values", ]

  expect_equal(nrow(conflicting), 2)
  expect_equal(nrow(identical_rows), 4)
  # The two that disagree need a human; the four that agree do not.
  expect_true(all(conflicting$severity == "error"))
  expect_true(all(identical_rows$severity == "warning"))
  expect_true(any(grepl("ERBB2", conflicting$entity_key)))
  expect_true(any(grepl("gemcitabine", conflicting$entity_key)))
})

test_that("q4 shows the notation problem is not specific to KRAS", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 4)

  notation <- got[got$check_name == "protein_change_notation_variant", ]
  expect_equal(nrow(notation), 13)

  # Seven genes, so a per-gene fix would be the wrong shape of fix.
  genes <- unique(sub(" .*", "", notation$entity_key))
  expect_gte(length(genes), 6)
  expect_true(all(c("TP53", "PIK3CA", "BRAF", "KRAS") %in% genes))
})

test_that("q4 finds all four impossible values", {
  skip_unless_genomics()
  con <- genomics(); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  got <- run_sql_file(con, 4)

  bad <- got[got$check_name == "impossible_value", ]
  expect_equal(nrow(bad), 4)
  expect_setequal(bad$table_name,
                  c("variants", "drug_response", "drug_response", "expression"))

  # Two models account for two findings each, across different tables, which
  # points at a per-model processing fault rather than four typos.
  expect_equal(sum(grepl("ORG-LU-391", bad$entity_key)), 2)
  expect_equal(sum(grepl("ORG-LU-210", bad$entity_key)), 1)
})

test_that("q4 is written generically, not against known identifiers", {
  skip_unless_genomics()

  # A quality query that hard-codes the problems it found is silent the next
  # time one appears. Asserting the absence of these literals is crude, but it
  # fails loudly if someone 'simplifies' a check into a lookup list.
  #
  # Comments are stripped first. The identifiers appear there on purpose, as
  # worked examples of what each check is for, and a comment cannot filter a
  # row. The first version of this test did not strip them and failed on its
  # own documentation -- the right fix was to narrow the test to executable
  # SQL, not to delete the examples.
  lines <- readLines(project_root("sql", "q4.sql"), warn = FALSE)
  sql <- paste(sub("--.*$", "", lines), collapse = "\n")

  expect_false(grepl("org-cr-304", sql, fixed = TRUE))
  expect_false(grepl("org-pa-553", sql, fixed = TRUE))
  expect_false(grepl("ORG-LU-999", sql, fixed = TRUE))
  expect_false(grepl("ORG-LU-665", sql, fixed = TRUE))
  expect_false(grepl("ORG-LU-876", sql, fixed = TRUE))
  # And the executable part must still contain the generic machinery.
  expect_true(grepl("HAVING count(DISTINCT", sql, fixed = TRUE))
})
