-- Q1. Current results: the most recent drug-response record per model x compound.
--
-- Two things make this more than a MAX(released_at) lookup.
--
-- 1. model_id is not stored consistently. ORG-CR-304's R2026.3 rows are written
--    'org-cr-304', and ORG-PA-553's variant row is 'org-pa-553'. Joins and
--    GROUP BY are case-sensitive in both DuckDB and BigQuery, so without
--    folding case this query does not merely drop rows -- it returns the
--    R2026.2 record as "current" for four of that model's compounds, silently
--    one release out of date. A stale answer is harder to notice than a
--    missing one. Case and surrounding whitespace are formatting, not
--    identity, so they are normalized here; nothing else about the identifier
--    is altered.
--
-- 2. drug_response is not one row per model x compound x release, as the
--    schema says. Four keys carry two rows. Three are exact duplicates, but
--    ORG-LU-665 / gemcitabine / R2026.3 has auc 0.445 against 0.655 -- the
--    same experiment reported twice with different results. Nothing in the
--    data says which is right.
--
-- The tiebreak below is deterministic so the query is reproducible, but for a
-- conflicting pair the choice is arbitrary: there is no evidence to choose on.
-- Rather than hide that, every output row carries n_source_rows and
-- ambiguous_duplicate, so a consumer can filter on it. Q4 reports them.

WITH canonical AS (
  SELECT
    upper(trim(model_id))  AS model_id,
    lower(trim(compound))  AS compound,
    auc,
    ic50_um,
    ic50_censored,
    release_id,
    released_at
  FROM drug_response
),

ranked AS (
  SELECT
    canonical.*,
    row_number() OVER (
      PARTITION BY model_id, compound
      -- released_at alone leaves duplicates within a release tied, which
      -- makes the result non-deterministic between runs.
      ORDER BY released_at DESC, release_id DESC, auc DESC, ic50_um DESC
    ) AS rn,
    count(*) OVER (PARTITION BY model_id, compound, release_id) AS n_source_rows,
    -- count(DISTINCT ...) is not allowed in a window frame, so disagreement is
    -- detected by comparing the extremes instead.
    min(auc)     OVER (PARTITION BY model_id, compound, release_id) AS min_auc,
    max(auc)     OVER (PARTITION BY model_id, compound, release_id) AS max_auc,
    min(ic50_um) OVER (PARTITION BY model_id, compound, release_id) AS min_ic50,
    max(ic50_um) OVER (PARTITION BY model_id, compound, release_id) AS max_ic50
  FROM canonical
)

SELECT
  ranked.model_id,
  ranked.compound,
  ranked.auc,
  ranked.ic50_um,
  ranked.ic50_censored,
  ranked.release_id,
  ranked.released_at,
  ranked.n_source_rows,
  (ranked.max_auc  > ranked.min_auc
   OR ranked.max_ic50 > ranked.min_ic50) AS ambiguous_duplicate,
  -- ORG-LU-999 has drug-response rows and no model. Kept, because this
  -- query's grain is drug_response, but flagged so it cannot be mistaken for
  -- a known model downstream.
  (models.model_id IS NOT NULL)         AS model_in_registry
FROM ranked
LEFT JOIN models ON models.model_id = ranked.model_id
WHERE ranked.rn = 1
ORDER BY ranked.model_id, ranked.compound;
