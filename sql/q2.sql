-- Q2. KRAS G12C models at VAF >= 0.10, and whether their current sotorasib
-- AUC is below the median sotorasib AUC for their tissue.
--
-- The trap here is the variant notation. KRAS G12C is written three ways:
--
--     p.G12C       6 models
--     G12C         2 models   (no HGVS 'p.' prefix)
--     p.Gly12Cys   1 model    (three-letter amino acid code)
--
-- WHERE protein_change = 'p.G12C' returns six of the nine and looks correct.
-- A third of the eligible cohort would be dropped, including ORG-LU-210 and
-- the two lung models written 'G12C', and nothing in the result would hint at
-- it. So the comparison is made against a normalized form: strip a leading
-- 'p.', upper-case, and accept either amino acid spelling. The one- and
-- three-letter codes are matched explicitly rather than by a general
-- translation table, because only this substitution is needed and a general
-- one would be far more code to get right.
--
-- model_id is folded for the same reason as in Q1: ORG-PA-553's variant row is
-- stored 'org-pa-553', and that is the only pancreas model in the G12C set.
-- Without folding, the pancreas tissue group disappears from this answer
-- entirely.

WITH canonical_response AS (
  SELECT
    upper(trim(model_id)) AS model_id,
    lower(trim(compound)) AS compound,
    auc,
    release_id,
    released_at
  FROM drug_response
),

-- Current results only, as in Q1.
current_response AS (
  SELECT model_id, compound, auc, release_id
  FROM (
    SELECT
      canonical_response.*,
      row_number() OVER (
        PARTITION BY model_id, compound
        ORDER BY released_at DESC, release_id DESC, auc DESC
      ) AS rn
    FROM canonical_response
  ) AS r
  WHERE rn = 1
),

g12c_models AS (
  SELECT DISTINCT
    upper(trim(model_id)) AS model_id,
    vaf
  FROM variants
  WHERE upper(trim(gene)) = 'KRAS'
    AND upper(regexp_replace(trim(protein_change), '^p\.', ''))
          IN ('G12C', 'GLY12CYS')
    AND vaf >= 0.10
),

-- The tissue median is taken over every model with a current sotorasib
-- result, not only the G12C ones: the question asks how these models compare
-- with their tissue, so the tissue is the reference population.
sotorasib_current AS (
  SELECT
    current_response.model_id,
    models.tissue,
    current_response.auc
  FROM current_response
  JOIN models ON models.model_id = current_response.model_id
  WHERE current_response.compound = 'sotorasib'
),

tissue_median AS (
  SELECT
    tissue,
    percentile_cont(0.5) WITHIN GROUP (ORDER BY auc) AS median_sotorasib_auc,
    count(*)                                         AS n_models_in_tissue
  FROM sotorasib_current
  GROUP BY tissue
)

SELECT
  g.model_id,
  m.tissue,
  g.vaf                       AS kras_g12c_vaf,
  s.auc                       AS sotorasib_auc,
  t.median_sotorasib_auc,
  t.n_models_in_tissue,
  -- NULL, not false, when the model has no current sotorasib result: "we did
  -- not measure it" and "it is not below the median" are different answers.
  (s.auc < t.median_sotorasib_auc) AS below_tissue_median
FROM g12c_models AS g
JOIN models AS m ON m.model_id = g.model_id
-- LEFT JOIN so a G12C model with no sotorasib result still appears. An INNER
-- JOIN would answer a narrower question than the one asked and would make an
-- untested model indistinguishable from an ineligible one.
LEFT JOIN sotorasib_current AS s ON s.model_id = g.model_id
LEFT JOIN tissue_median     AS t ON t.tissue   = m.tissue
ORDER BY m.tissue, g.model_id;
