-- Q4. Records that would break or distort Q1-Q3.
--
-- Every check below is written generically -- a GROUP BY or a range test, not
-- a list of the identifiers I happened to find. A query that hard-codes
-- 'org-cr-304' passes today and is silent the next time someone types an
-- identifier in lower case, which is the failure it exists to prevent.
--
-- severity is about consequence, not about how wrong the value looks:
--   error   - silently changes an answer. A case-variant identifier returns a
--             stale record rather than no record; a notation variant drops a
--             third of a cohort; a conflicting duplicate makes the answer
--             depend on row order.
--   warning - needs attention but does not by itself corrupt Q1-Q3, because
--             those queries already take one row per key.

-- 1. Identifiers that differ only by case or whitespace. These are the same
--    entity, but every join and GROUP BY treats them as two.
WITH id_case_variants AS (
  SELECT
    'identifier_case_variant' AS check_name,
    'error'                   AS severity,
    src.table_name,
    upper(trim(src.model_id)) AS entity_key,
    'stored as: ' || string_agg(DISTINCT src.model_id, ', ') AS detail,
    'Q1 returns a stale record; Q2 loses the model; Q3 counts it twice'
                              AS consequence
  FROM (
    SELECT 'drug_response' AS table_name, model_id FROM drug_response
    UNION ALL SELECT 'variants',    model_id FROM variants
    UNION ALL SELECT 'copy_number', model_id FROM copy_number
    UNION ALL SELECT 'expression',  model_id FROM expression
  ) AS src
  GROUP BY src.table_name, upper(trim(src.model_id))
  HAVING count(DISTINCT src.model_id) > 1
     -- Also catches a single spelling that is not canonical anywhere.
     OR max(src.model_id) <> upper(trim(max(src.model_id)))
),

-- 2. Child rows pointing at a model that does not exist. Distinguished from
--    case variants above: these do not resolve even after folding.
orphans AS (
  SELECT
    'orphaned_model_id' AS check_name,
    'error'             AS severity,
    src.table_name,
    src.model_id        AS entity_key,
    cast(count(*) AS VARCHAR) || ' row(s) reference no model' AS detail,
    'inflates Q3 model counts; silently absent from Q2'       AS consequence
  FROM (
    SELECT 'drug_response' AS table_name, model_id FROM drug_response
    UNION ALL SELECT 'variants',    model_id FROM variants
    UNION ALL SELECT 'copy_number', model_id FROM copy_number
    UNION ALL SELECT 'expression',  model_id FROM expression
  ) AS src
  WHERE NOT EXISTS (
    SELECT 1 FROM models
    WHERE models.model_id = upper(trim(src.model_id))
  )
  GROUP BY src.table_name, src.model_id
),

-- 3. drug_response is documented as one row per model x compound x release.
--    Where it is not, a duplicate that AGREES is merely redundant, while one
--    that DISAGREES makes the reported result depend on which row is read
--    first. Separated, because the two need different responses.
drug_response_duplicates AS (
  SELECT
    CASE WHEN max(auc) > min(auc) OR max(ic50_um) > min(ic50_um)
         THEN 'duplicate_key_conflicting_values'
         ELSE 'duplicate_key_identical_values' END AS check_name,
    CASE WHEN max(auc) > min(auc) OR max(ic50_um) > min(ic50_um)
         THEN 'error' ELSE 'warning' END           AS severity,
    'drug_response'                                AS table_name,
    upper(trim(model_id)) || ' / ' || lower(trim(compound))
      || ' / ' || release_id                       AS entity_key,
    cast(count(*) AS VARCHAR) || ' rows; auc ' ||
      CASE WHEN max(auc) > min(auc)
           THEN cast(min(auc) AS VARCHAR) || ' vs ' || cast(max(auc) AS VARCHAR)
           ELSE 'identical' END                    AS detail,
    'Q1 must break the tie with no evidence to break it on'
                                                   AS consequence
  FROM drug_response
  GROUP BY upper(trim(model_id)), lower(trim(compound)), release_id
  HAVING count(*) > 1
),

-- 4. The same duplication check for the genomic tables.
variant_duplicates AS (
  SELECT
    CASE WHEN max(vaf) > min(vaf)
         THEN 'duplicate_key_conflicting_values'
         ELSE 'duplicate_key_identical_values' END AS check_name,
    CASE WHEN max(vaf) > min(vaf) THEN 'error' ELSE 'warning' END AS severity,
    'variants' AS table_name,
    upper(trim(model_id)) || ' / ' || gene || ' / ' || protein_change
      AS entity_key,
    cast(count(*) AS VARCHAR) || ' rows; vaf ' ||
      CASE WHEN max(vaf) > min(vaf)
           THEN cast(min(vaf) AS VARCHAR) || ' vs ' || cast(max(vaf) AS VARCHAR)
           ELSE 'identical' END AS detail,
    'double-counts a variant when variants are aggregated' AS consequence
  FROM variants
  GROUP BY upper(trim(model_id)), gene, protein_change
  HAVING count(*) > 1
),

copy_number_duplicates AS (
  SELECT
    CASE WHEN count(DISTINCT cn_call) > 1 OR max(copy_number) > min(copy_number)
         THEN 'duplicate_key_conflicting_values'
         ELSE 'duplicate_key_identical_values' END AS check_name,
    CASE WHEN count(DISTINCT cn_call) > 1 OR max(copy_number) > min(copy_number)
         THEN 'error' ELSE 'warning' END AS severity,
    'copy_number' AS table_name,
    upper(trim(model_id)) || ' / ' || gene AS entity_key,
    cast(count(*) AS VARCHAR) || ' rows; ' ||
      string_agg(DISTINCT cast(copy_number AS VARCHAR) || '/' || cn_call, ' vs ')
      AS detail,
    'contradictory calls for one gene; no basis in the data to choose'
      AS consequence
  FROM copy_number
  GROUP BY upper(trim(model_id)), gene
  HAVING count(*) > 1
),

-- 5. Values outside their defined range. VAF is a fraction, AUC here is a
--    normalized 0-1 area, concentrations and expression cannot be negative.
impossible_values AS (
  SELECT 'impossible_value' AS check_name, 'error' AS severity,
         'variants' AS table_name,
         upper(trim(model_id)) || ' / ' || gene || ' / ' || protein_change
           AS entity_key,
         'vaf = ' || cast(vaf AS VARCHAR) || ' (must be 0-1)' AS detail,
         'a VAF above 1 cannot be a fraction; filters on VAF admit it'
           AS consequence
  FROM variants WHERE vaf < 0 OR vaf > 1

  UNION ALL
  SELECT 'impossible_value', 'error', 'drug_response',
         upper(trim(model_id)) || ' / ' || compound || ' / ' || release_id,
         'auc = ' || cast(auc AS VARCHAR) || ' (must be 0-1)',
         'distorts every median AUC it enters'
  FROM drug_response WHERE auc < 0 OR auc > 1

  UNION ALL
  SELECT 'impossible_value', 'error', 'drug_response',
         upper(trim(model_id)) || ' / ' || compound || ' / ' || release_id,
         'ic50_um = ' || cast(ic50_um AS VARCHAR) || ' (must be > 0)',
         'a negative concentration is meaningless and breaks log-scale plots'
  FROM drug_response WHERE ic50_um <= 0

  UNION ALL
  SELECT 'impossible_value', 'error', 'expression',
         upper(trim(model_id)) || ' / ' || gene,
         'tpm = ' || cast(tpm AS VARCHAR) || ' (must be >= 0)',
         'TPM is a non-negative abundance; a negative value is not a low one'
  FROM expression WHERE tpm < 0

  UNION ALL
  SELECT 'impossible_value', 'error', 'patients',
         patient_id,
         'age_at_collection = ' || cast(age_at_collection AS VARCHAR),
         'implausible age'
  FROM patients WHERE age_at_collection < 0 OR age_at_collection > 120
),

-- 6. One variant written several ways. This is the finding that matters most
--    for Q2, and the one least visible in a result set: an equality filter on
--    a notation returns a clean-looking subset of the real cohort.
notation_variants AS (
  -- Same variant, differing only by the HGVS 'p.' prefix.
  SELECT
    'protein_change_notation_variant' AS check_name,
    'error'                           AS severity,
    'variants'                        AS table_name,
    gene || ' ' || upper(regexp_replace(trim(protein_change), '^p\.', ''))
      AS entity_key,
    'written as: ' || string_agg(DISTINCT protein_change, ', ') AS detail,
    'an equality filter on one spelling silently returns a partial cohort'
      AS consequence
  FROM variants
  GROUP BY gene, upper(regexp_replace(trim(protein_change), '^p\.', ''))
  HAVING count(DISTINCT protein_change) > 1

  UNION ALL
  -- Three-letter amino acid codes, which no amount of prefix-stripping will
  -- reconcile with the one-letter form. Detected by the codes themselves
  -- rather than by a full translation table: enough to raise the flag.
  SELECT
    'protein_change_three_letter_code',
    'error',
    'variants',
    upper(trim(model_id)) || ' / ' || gene || ' / ' || protein_change,
    'uses three-letter amino acid codes; one-letter is used elsewhere',
    'will not match a one-letter filter such as p.G12C'
  FROM variants
  WHERE regexp_matches(protein_change,
          '(Ala|Arg|Asn|Asp|Cys|Gln|Glu|Gly|His|Ile|Leu|Lys|Met|Phe|Pro|Ser|Thr|Trp|Tyr|Val)[0-9]')

  UNION ALL
  -- Missing the 'p.' prefix the rest of the column uses.
  SELECT
    'protein_change_missing_prefix',
    'warning',
    'variants',
    upper(trim(model_id)) || ' / ' || gene || ' / ' || protein_change,
    'no HGVS "p." prefix',
    'will not match an equality filter written with the prefix'
  FROM variants
  WHERE protein_change NOT LIKE 'p.%'
),

-- 7. A censored IC50 reported with a precise value. The flag says the true
--    value lies beyond the tested range, so the number is a bound, and
--    averaging it with measured values understates potency.
censored_with_value AS (
  SELECT
    'censored_ic50_has_point_value' AS check_name,
    'warning'                       AS severity,
    'drug_response'                 AS table_name,
    'all releases'                  AS entity_key,
    cast(count(*) AS VARCHAR) ||
      ' rows flagged censored but carrying an ic50_um value' AS detail,
    'treating a bound as a measurement biases any IC50 summary' AS consequence
  FROM drug_response
  WHERE ic50_censored AND ic50_um IS NOT NULL
  HAVING count(*) > 0
)

SELECT * FROM id_case_variants
UNION ALL SELECT * FROM orphans
UNION ALL SELECT * FROM drug_response_duplicates
UNION ALL SELECT * FROM variant_duplicates
UNION ALL SELECT * FROM copy_number_duplicates
UNION ALL SELECT * FROM impossible_values
UNION ALL SELECT * FROM notation_variants
UNION ALL SELECT * FROM censored_with_value
ORDER BY severity, check_name, table_name, entity_key;
