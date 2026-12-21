-- Q3. Per compound: models tested, models with a censored IC50, median AUC.
--
-- "Make sure every model counts once" is the whole question. Three distinct
-- ways to count a model twice are live in this data:
--
-- 1. Releases. 179 model x compound pairs appear in two releases and 16 in all
--    three. Counting over the raw table counts those models two and three
--    times, so the count is of *records*, not models. Current results only.
--
-- 2. Case. ORG-CR-304 and org-cr-304 are one model, and GROUP BY would treat
--    them as two. Folded, as in Q1.
--
-- 3. Duplicate rows. Four model x compound x release keys carry two rows.
--    Taking one record per key handles these too.
--
-- count(DISTINCT model_id) over current results is therefore belt and braces:
-- after the window filter there is already one row per pair, so it equals
-- count(*). It is written as DISTINCT anyway, because it states the intent --
-- if a later change reintroduces duplication, the number stays right.

WITH canonical_response AS (
  SELECT
    upper(trim(model_id)) AS model_id,
    lower(trim(compound)) AS compound,
    auc,
    ic50_um,
    ic50_censored,
    release_id,
    released_at
  FROM drug_response
),

current_response AS (
  SELECT model_id, compound, auc, ic50_um, ic50_censored
  FROM (
    SELECT
      canonical_response.*,
      row_number() OVER (
        PARTITION BY model_id, compound
        ORDER BY released_at DESC, release_id DESC, auc DESC, ic50_um DESC
      ) AS rn
    FROM canonical_response
  ) AS r
  WHERE rn = 1
)

SELECT
  c.compound,
  -- A model is one the registry knows about. ORG-LU-999 has results and no
  -- model row, so it is counted separately rather than inflating the total.
  count(DISTINCT CASE WHEN m.model_id IS NOT NULL THEN c.model_id END)
    AS n_models_tested,
  count(DISTINCT CASE WHEN m.model_id IS NOT NULL AND c.ic50_censored
                      THEN c.model_id END)
    AS n_models_censored_ic50,
  percentile_cont(0.5) WITHIN GROUP (ORDER BY c.auc)
    AS median_auc,
  count(DISTINCT CASE WHEN m.model_id IS NULL THEN c.model_id END)
    AS n_unknown_models
FROM current_response AS c
LEFT JOIN models AS m ON m.model_id = c.model_id
GROUP BY c.compound
ORDER BY c.compound;
