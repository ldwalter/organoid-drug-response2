# Challenge 2 — Genomics + drug response SQL

Run with:

```
docker compose run --rm sql
```

Each query writes to `outputs/sql/q<N>.csv`. The database is opened read-only.

A note that applies to all four: `data/genomics.duckdb` does not match the
documented grain, and the mismatches change answers rather than just adding
noise. The three that matter most are **case-variant model identifiers**,
**duplicate rows on documented keys**, and a **column-wide inconsistency in
variant notation**. Each query says in comments which of these it is handling
and why. Q4 reports all of them.

---

## Q1 — Current results

**Result:** 515 current records, from 736 raw rows.

**Interpretation.** 326 model × compound pairs appear in one release, 179 in
two and 16 in all three, so "current" is a real question rather than a
formality. Taking the latest record per pair reduces 736 rows to 521 pairs on
the identifiers as stored, and to **515** after folding identifier case —
those six merged pairs are the entire visible symptom of the problem below.

**The failure this query exists to avoid.** `ORG-CR-304`'s R2026.3 rows are
stored as `org-cr-304`. Joins and `GROUP BY` are case-sensitive in both DuckDB
and BigQuery, so without folding, the query returns that model's **R2026.2**
record as current for adagrasib, olaparib, sotorasib and trametinib. It does
not return an error or an empty row — it returns a plausible record that is
one release out of date. That is much harder to notice in review than a
missing row, and it is why case folding is in the query rather than left to a
cleanup step.

**Duplicates.** Four keys carry two rows. Three are exact duplicates; one —
`ORG-LU-665 / gemcitabine / R2026.3` — reports AUC 0.445 and 0.655 for the
same experiment. The ordering in `ROW_NUMBER()` is extended past
`released_at` so the result is reproducible between runs, but for a
conflicting pair that choice is arbitrary and there is no evidence in the data
to improve on it. Every row therefore carries `n_source_rows` and
`ambiguous_duplicate`, so a consumer can filter rather than inherit my
coin-toss.

**Dialect differences.**

| Used here (DuckDB) | BigQuery |
|---|---|
| `WHERE rn = 1` over a subquery | `QUALIFY ROW_NUMBER() OVER (...) = 1` — supported, and removes the subquery |
| `min(x) OVER (...)` to detect disagreement | identical; `COUNT(DISTINCT x) OVER (...)` is unsupported in both, which is why it is written this way |

**Partitioning and clustering.** `drug_response` is the only table here that
would grow. In BigQuery:

- **Partition** by `DATE(released_at)`. Releases are the unit in which this
  data arrives and is corrected, so partitioning on release date makes a
  reload or a backfill rewrite one partition instead of the table, and makes
  "as of release R2026.2" queries read one partition.
- **Cluster** by `model_id, compound`, in that order — the window function
  partitions on exactly that pair, and model is the more selective of the two
  in every downstream query.

Being honest about the limit: **Q1 itself is not made cheap by partitioning.**
It must find the latest row per key, and that row can be in any partition, so
it scans all of them by design. Partitioning pays off for loads and
as-of queries; clustering is what reduces the shuffle in Q1's window. If Q1 is
run often, the right answer is not a better partition key but a **materialized
`current_drug_response` table**, refreshed per release and clustered by
`model_id, compound`, with Q2 and Q3 reading that instead of recomputing the
window. That also removes the duplicated CTE across these three files.

---

## Q2 — Targeted therapy response

**Result:** 8 models, of which 6 have a current sotorasib AUC below their
tissue median.

| model | tissue | VAF | sotorasib AUC | tissue median | below |
|---|---|---|---|---|---|
| ORG-CR-318 | Colorectal | 0.305 | 0.410 | 0.843 | yes |
| ORG-CR-452 | Colorectal | 0.410 | 0.529 | 0.843 | yes |
| ORG-LU-189 | Lung | 0.255 | 0.932 | 0.857 | **no** |
| ORG-LU-210 | Lung | 0.460 | 0.503 | 0.857 | yes |
| ORG-LU-591 | Lung | 0.196 | 0.263 | 0.857 | yes |
| ORG-LU-652 | Lung | 0.316 | 0.941 | 0.857 | **no** |
| ORG-LU-704 | Lung | 0.466 | 0.476 | 0.857 | yes |
| ORG-PA-553 | Pancreas | 0.406 | 0.590 | 0.820 | yes |

**Interpretation.** Most KRAS G12C models respond to sotorasib better than
their tissue's average, which is what the drug is for. The two that do not —
ORG-LU-189 and ORG-LU-652, both above their tissue median at AUC 0.93 and
0.94 — carry the target and do not respond to it. That is the biologically
interesting row of this table, and the kind of case a resistance mechanism
would explain; both would be worth checking for a co-occurring MET
amplification or a PI3K-pathway variant.

**The trap.** KRAS G12C is written three ways in `variants`:

```
p.G12C        6 models
G12C          2 models    (no HGVS prefix)
p.Gly12Cys    1 model     (three-letter amino acid code)
```

`WHERE protein_change = 'p.G12C'` returns six of the nine — a clean-looking
result missing a third of the eligible cohort, with nothing to hint at the
loss. The query normalizes instead: strip a leading `p.`, upper-case, and
accept either amino acid spelling. Q4 shows this is **not specific to KRAS** —
13 distinct variants across BRAF, EGFR, KEAP1, PIK3CA, SMAD4 and TP53 are each
written both with and without the prefix, so every variant filter against this
table is exposed.

Identifier case matters here too: `ORG-PA-553` is stored `org-pa-553` in
`variants`, and it is the only pancreas model in the G12C set. Unfolded, a
whole tissue disappears from this answer.

**Two deliberate choices.** The tissue median is taken over *every* model with
a current sotorasib result, not only the G12C ones, since the question asks how
these models compare with their tissue. And the join to sotorasib results is a
`LEFT JOIN`, so a G12C model with no sotorasib result would appear with a NULL
rather than vanish — "not measured" and "not below the median" are different
answers. All eight happen to have a result.

**Caveat on the statistic.** Tissue groups here are 15, 15 and 12 models, so a
median is a weak summary and a model sitting just either side of it should not
be read as a finding. Breast and Ovary have no G12C models and so do not
appear at all.

**Dialect differences.**

| Used here (DuckDB) | BigQuery |
|---|---|
| `percentile_cont(0.5) WITHIN GROUP (ORDER BY auc)` | no `WITHIN GROUP`. Either `APPROX_QUANTILES(auc, 2)[OFFSET(1)]` (approximate, cheap) or the analytic `PERCENTILE_CONT(auc, 0.5) OVER (PARTITION BY tissue)` plus a `DISTINCT`/`QUALIFY` to collapse rows. For an exact median on a cohort this small, use the analytic form |
| `regexp_matches(x, p)` | `REGEXP_CONTAINS(x, p)` |
| `regexp_replace(x, '^p\.', '')` | same function; both use RE2, but mind backslash escaping in the string literal |

**Partitioning and clustering.** `variants` is 110 rows, and partitioning it
would cost more than it saves — BigQuery partitions carry per-partition
overhead and are counterproductive well under the ~1 GB mark where clustering
starts to pay. The honest recommendation is **cluster `variants` by
`gene, model_id`** once it is large enough to matter, since a gene filter is
the near-universal access pattern, and leave it unpartitioned.

If variant calls were reloaded per pipeline run, I would add a `called_at` or
`release_id` and partition on it for the same reason as `drug_response` —
rewriting one load's rows rather than the table.

**What I would fix upstream instead.** Normalizing notation in the query is a
workaround that every future query must remember to repeat. The real fix is a
constraint or a parse step at ingest that stores HGVS in one canonical form,
keeping the original string in a second column for provenance.

---

## Q3 — Compound summary

**Result:**

| compound | models tested | censored IC50 | median AUC | unknown models |
|---|---|---|---|---|
| 5-fluorouracil | 51 | 0 | 0.611 | 0 |
| adagrasib | 53 | 42 | 0.840 | 0 |
| alpelisib | 53 | 14 | 0.748 | 0 |
| gemcitabine | 49 | 0 | 0.440 | 0 |
| olaparib | 52 | 33 | 0.804 | 0 |
| osimertinib | 51 | 39 | 0.847 | 0 |
| oxaliplatin | 53 | 0 | 0.606 | 0 |
| paclitaxel | 51 | 0 | 0.526 | 0 |
| sotorasib | 48 | 37 | 0.843 | 1 |
| trametinib | 52 | 0 | 0.579 | 1 |

**Interpretation.** The split is clean and biologically sensible: the four
cytotoxics have no censored IC50s and the lowest median AUCs, because they kill
most models at the doses tested. The targeted agents are heavily censored —
adagrasib 42 of 53, osimertinib 39 of 51, sotorasib 37 of 48 — because most
models lack the target and never reach 50% inhibition. A high median AUC for a
targeted agent is the expected result across an unselected cohort, not a sign
the drug does not work; it only works on the minority carrying its target,
which is what Q2 isolates.

Trametinib is the interesting exception: a targeted agent with zero censored
IC50s and a median AUC of 0.579, nearer the cytotoxics. MEK inhibition hits a
pathway that is active well beyond the models with a MAPK driver mutation.

**"Every model counts once"** is the substance of this question, and there are
three separate ways to get it wrong here — releases (a model in all three
releases counted three times), identifier case (`ORG-CR-304` and
`org-cr-304` grouped apart), and duplicate rows on a documented key. Taking
current results first handles all three. `count(DISTINCT model_id)` is then
redundant, since one row per pair already remains, but it is written that way
so the intent survives a later edit.

`n_unknown_models` separates `ORG-LU-999`, which has sotorasib and trametinib
results and no row in `models`. It is counted apart rather than silently
included — otherwise two of these "model" counts would be of records, not
models.

**One thing I did not do.** `median_auc` includes models whose IC50 is
censored. AUC is defined whether or not an IC50 was reached, so this is
correct, but it means the median mixes responders and non-responders — for a
targeted agent that is a bimodal distribution and the median sits in the empty
middle. A per-compound median is the wrong summary for those four compounds,
and the right display is the distribution.

**Dialect differences.** As Q2 for `percentile_cont`. `CAST(x AS VARCHAR)`
would be `CAST(x AS STRING)` in BigQuery.

**Partitioning and clustering.** This query aggregates every current record,
so it is a full scan of the current set by definition and no partition key
avoids that. Clustering `drug_response` by `model_id, compound` still helps:
the per-key window runs before the aggregate. If this summary is served to a
dashboard, materialize it per release rather than recompute it — it changes
only when a release lands.

---

## Q4 — Data quality

**Result:** 44 findings — 23 at `error` severity (they silently change an
answer) and 21 at `warning`.

| check | severity | n |
|---|---|---|
| `protein_change_notation_variant` | error | 13 |
| `impossible_value` | error | 4 |
| `duplicate_key_conflicting_values` | error | 2 |
| `identifier_case_variant` | error | 2 |
| `orphaned_model_id` | error | 1 |
| `protein_change_three_letter_code` | error | 1 |
| `protein_change_missing_prefix` | warning | 16 |
| `duplicate_key_identical_values` | warning | 4 |
| `censored_ic50_has_point_value` | warning | 1 |

Severity is assigned by **consequence, not by how wrong the value looks**. A
VAF of 1.3 is obviously wrong and a reviewer would catch it; `org-cr-304` looks
entirely normal and quietly returns stale data. Both are errors, for different
reasons.

**What it found.**

1. **Variant notation is inconsistent column-wide (13 + 1 + 16 rows).** Not a
   KRAS quirk. BRAF V600E, EGFR E746_A750del, KEAP1 R470C, three KRAS variants,
   PIK3CA E545K and H1047R, SMAD4 R361H, and four TP53 hotspots are each
   written both with and without the `p.` prefix, and `p.Gly12Cys` uses
   three-letter amino acid codes. Any equality filter on this column returns a
   partial cohort.

2. **Two identifiers differ only by case.** `org-cr-304` in `drug_response`
   (9 rows, and they are its *latest* release) and `org-pa-553` in `variants`.

3. **Two conflicting duplicates.** `ORG-LU-665 / gemcitabine / R2026.3` at AUC
   0.445 vs 0.655, and `ORG-LU-876 / ERBB2` called both `17/AMP` and
   `2/NEUTRAL` — not a rounding difference but opposite conclusions about a
   therapeutically actionable amplification. Neither is resolvable from the
   data; both need the source.

4. **Four impossible values.** VAF 1.3 (ORG-LU-591 TP53), AUC 1.12
   (ORG-LU-391 paclitaxel), IC50 −0.5 µM (ORG-LU-391 oxaliplatin), TPM −4.2
   (ORG-LU-210 PTEN). Note that ORG-LU-391 and ORG-LU-210 each account for two
   findings across different tables, which suggests a per-model processing
   fault rather than four independent typos — worth checking before fixing any
   of them individually.

5. **One orphan.** `ORG-LU-999` has two drug-response rows and no model.

6. **250 censored IC50s carry a point value.** Correct as storage — the value
   is the bound — but a mean or median over `ic50_um` that ignores
   `ic50_censored` treats a bound as a measurement and will overstate potency.

**Written generically on purpose.** Every check is a `GROUP BY` or a range
test, not a list of the identifiers I happened to find. A query hard-coding
`org-cr-304` passes today and is silent the next time someone types an
identifier in lower case, which is the failure it exists to catch. The
trade-off is that the three-letter amino acid check detects the *notation*
rather than reconciling it — recognising that `p.Gly12Cys` and `p.G12C` are
one variant needs a 20-entry translation table, which belongs in the ingest
layer, not in a detection query.

**Dialect differences.**

| Used here (DuckDB) | BigQuery |
|---|---|
| `string_agg(DISTINCT x, ', ')` | `STRING_AGG(DISTINCT x, ', ')` — same |
| `x \|\| y` | works, or `CONCAT` |
| `CAST(x AS VARCHAR)` | `CAST(x AS STRING)` |
| `regexp_matches` | `REGEXP_CONTAINS` |
| `NOT EXISTS (correlated subquery)` | supported, but a `LEFT JOIN … IS NULL` or `NOT IN UNNEST(...)` is more idiomatic and usually cheaper |
| `HAVING count(*) > 0` with no `GROUP BY` | supported |

Also worth knowing: `rows` is reserved in DuckDB, which cost me a parse error
while exploring. `ROWS` is reserved in BigQuery too.

**Partitioning and clustering.** A quality sweep reads everything, so it is a
full scan by design and should be scheduled, not served interactively. In
BigQuery I would run it once per release against that release's partition
only — `WHERE DATE(released_at) = @release_date` — which turns the recurring
cost into one partition per load, and keep the whole-table sweep as a periodic
audit. Clustering by `model_id` helps the duplicate and orphan checks, which
group and join on it.

---

## Shared caveat

Q1, Q2 and Q3 each repeat the same "current results" CTE, because the
deliverable is one standalone `.sql` file per question. In a real project that
would be one view — or, given how often it is read, the materialized table
described under Q1. Three copies of a window function is three places for a
future change to the tie-break rule to be applied inconsistently, and I would
not ship it this way.
