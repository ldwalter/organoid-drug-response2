# Decision Log

Judgment calls about the data and the design, recorded as I made them.

**Status:** entries D1–D14 and A1–A7 were written during the data-exploration
pass, before pipeline code existed. "Where it's handled" names the intended
location; entries are updated as code lands. Every judgment call listed here
is settled — D4 and D13 were the two that stayed open longest and are marked
**Confirmed** where they were resolved.

All plate-level numbers below were computed directly from the raw reader
exports during exploration, so they are reproducible independently of the
pipeline.

---

## Reference: plate QC as observed in the raw files

Z′ computed as `1 - 3(σ_pos + σ_neg) / |μ_neg - μ_pos|` from the control wells
only, with Layout B's split controls pooled and plate 10235 un-rotated first.
σ is the sample standard deviation (n−1), R's `sd()` default. Worth stating
because the choice is visible at these well counts: I first computed this
table with the population estimator (n) during exploration, which reported Z′
0.129 rather than 0.100 for the cold read of MC384-10236, where n = 16 per
control class. No pass/fail verdict changes either way, and the figures here
are the pipeline's. The pass threshold is Z′ ≥ 0.5, the field's usual cut.

| Read | Plate | Layout | Neg (DMSO) | Neg CV | Pos (STS) | Pos CV | Z′ | |
|---|---|---|---|---|---|---|---|---|
| 11-06 14:05 | MC384-10233 | A | 235,130 | 6.6% | 5,804 | 12.3% | 0.789 | pass |
| 11-06 14:11 | MC384-10234 | A | 224,156 | 10.0% | 5,227 | 13.6% | 0.684 | pass |
| 11-06 14:16 | MC384-10235 | A (rotated) | 252,470 | 7.1% | 5,817 | 9.0% | 0.775 | pass |
| 11-07 10:17 | MC384-10236 | B | 123,626 | 28.5% | 3,009 | 30.5% | **0.100** | **fail** |
| 11-07 10:22 | MC384-10237 | B | 210,096 | 25.4% | 4,817 | 34.8% | **0.196** | **fail** |
| 11-07 10:50 | MC384-10236 | B | 179,675 | 4.5% | 4,340 | 12.3% | 0.854 | pass |
| 11-07 10:55 | MC384-10238 | B | 154,353 | 6.1% | 3,567 | 8.3% | 0.807 | pass |

---

## Data decisions

### D1: Plate MC384-10235 was read 180° rotated

- **What I observed:** In `reader_exports/LS9_20261106_1402.txt`, plate 3
  (MC384-10235) has its control columns inverted relative to the other two
  Layout A plates in the same file: columns 1–2 average 5,676 RLU and columns
  23–24 average 252,470 RLU. On MC384-10233 and MC384-10234 it is the other
  way round (≈235,000 and ≈5,800). The dose-response direction is inverted to
  match: within row pairs the minimum signal sits at reported columns 12 and
  22, which map to true columns 13 and 3 — the two top-concentration columns
  of Layout A. `bench_notes.md` (Fri 11/6, JK) independently records "10235
  went into the reader rotated (A1 at the back-right corner)".
- **Options I considered:** (a) discard the plate; (b) trust the note and
  rotate; (c) detect rotation from the control geometry and rotate; (d) keep
  as-is and let QC fail it.
- **What I chose and why:** (c). The transform `row → Q − row`,
  `col → 25 − col` is applied, and it is triggered by a check on the control
  wells rather than by the free-text note alone, so the same bug is caught on
  a future plate whose note nobody wrote. The note is corroborating evidence,
  not the trigger. After rotation the plate gives Z′ = 0.775, so the data
  itself is sound — discarding it would throw away the only screen of
  ORG-CR-031 in this batch. Three independent signals agree (controls,
  dose-response direction, bench note), which is why I am comfortable
  transforming rather than excluding.
- **Where it's handled:** `R/orient.R`. Detection scores the vehicle-to-kill-
  control signal ratio under both orientations and takes the better one: 0.02
  as read against 43.4 rotated for this plate, and 40.5 against 0.02 for its
  upright neighbours. The ratio uses only control wells, so it does not depend
  on any compound being active — a plate of entirely inactive drugs still
  orients correctly. Tested on constructed plates whose orientation is known
  by construction, as well as on the real batch.
- **How a scientist can see it:** `plate_orientation` records the orientation,
  both ratios and the evidence string; `reader_well` is kept alongside the
  corrected `well`, so a value can still be traced back to its position in the
  raw file.
- **Limitation found while implementing this (see D15):** the detector works
  for Layout A only. Layout B's control design is symmetric under rotation, so
  a rotated Layout B plate is not detectable this way.

### D15: Layout B's balanced controls make orientation undetectable

- **What I observed:** running the orientation detector (D1) over the whole
  batch, the three Layout B plates score **identically** under both
  orientations — 41.1 against 41.1 on MC384-10236, 43.6 against 43.6 on
  MC384-10237. Layout A plates separate cleanly (40.5 against 0.02). The cause
  is in the layout itself: Layout B puts vehicle wells in 1A–1H and 24I–24P
  and kill controls in 1I–1P and 24A–24H, which maps exactly onto itself
  under a 180° rotation. Vehicle wells become vehicle wells. Its media-only
  columns 12 and 13 are symmetric too. So the control geometry carries no
  orientation information at all.
- **Options I considered:** (a) let the tie-break stand, since `which.max`
  returns the first maximum and "as read" is the common case; (b) infer
  orientation from dose-response direction instead; (c) report the
  orientation as unverified and say so.
- **What I chose and why:** (c). Option (a) is the dangerous one — it returns
  a confident-looking answer to a question the data cannot answer, and nothing
  downstream could tell the difference. Option (b) needs a compound to be
  active, which fails on exactly the inactive-compound plates where a reader
  has no other clue, and would make orientation depend on the biology we are
  trying to measure. So a rotation-symmetric layout is reported with
  `verifiable = FALSE`, the plate is taken as read, and the reason is recorded
  per plate. A transcribed bench note can override orientation **only** where
  detection is blind; where the controls speak clearly and a note contradicts
  them, the pipeline stops rather than letting prose overrule a measurement.
- **Where it's handled:** `R/orient.R`, `ORIENTATION_TIE_TOLERANCE`. Two tests
  pin the blind spot deliberately: one asserts a genuinely rotated Layout B
  plate is **not** detected, so this cannot later be mistaken for working
  detection.
- **How a scientist can see it:** `plate_orientation.verifiable` is false for
  all four Layout B reads, with the evidence string naming the symmetry.
- **What I'd tell the lab:** this is cheap to fix in the layout rather than in
  code. Moving one control well, or reserving a single corner well as an
  orientation marker, breaks the symmetry and makes every future Layout B
  plate checkable. The balanced design is worth keeping — it is why the cold
  plate's gradient showed up as inflated control CV in D2 — so the fix should
  preserve the balance and add an asymmetry, not undo it.

### D2: Plate MC384-10236 was read twice; the first read is discarded

- **What I observed:** MC384-10236 appears in both
  `LS9_20261107_1015.txt` (read 10:17:05) and `LS9_20261107_1048.txt` (read
  10:50:14). `bench_notes.md` (Sat 11/7, RS) explains a re-read after the
  plate went in before its 10-minute room-temperature equilibration. The
  reader's own header corroborates it: chamber temperature 19.4 °C on the
  first read versus 23.6 °C on the second, against 23.2–24.1 °C for every
  other plate in the batch. The first read fails QC (Z′ = 0.100, negative
  control CV 28.5%); the second passes cleanly (Z′ = 0.854, CV 4.5%).
- **Options I considered:** (a) keep both and average; (b) keep the latest
  read by timestamp; (c) keep the read with the higher Z′; (d) keep both in
  the database and mark one superseded.
- **What I chose and why:** (d) for storage plus (c) for analysis. Averaging
  is wrong — a cold read is not a replicate, it is a measurement artefact, and
  averaging would pull a passing plate towards failure. Between the two
  selection rules, Z′ is the one that needs no bench note: it reads the
  plate's own control wells, so it generalizes to a future re-read nobody
  wrote down, whereas latest-read-wins is only correct when the re-read
  happened *because* the first was disowned. Both rules pick the 10:50 read
  here (Z′ 0.854 against 0.100), so the choice changes nothing in this batch
  and only sets behaviour for future data. Both reads are kept in the database
  with the superseded one flagged, so the discard is auditable rather than
  invisible.
- **Where it's handled:** `R/qc.R`, `resolve_duplicate_reads()`, keyed on
  (plate_barcode, read_time) and resolved on Z′. Tests cover two reads of one
  plate, a tie (which goes to the later read), and a read with no Z′ at all.
- **How a scientist can see it:** both reads listed in the QC table, the
  superseded one greyed out with its Z′ and chamber temperature shown.
- **Residual risk:** selecting on Z′ conditions the QC verdict on the outcome,
  so "passed QC" is weaker evidence for a re-read plate than for a single-read
  one — which is part of why both reads stay visible in the QC table. Z′ is
  also scale-free: a plate whose signal had decayed uniformly before a late
  re-read could still post a high Z′ and win. Chamber temperature (19.4 °C
  against 23.6 °C here) is independent of both the signal scale and the notes,
  and would break that tie; worth adding as a secondary criterion.

### D3: Row P of MC384-10234 is evaporated; row O is genuine drug response

- **What I observed:** Row means across block 1 of MC384-10234 put rows O
  (139,071) and P (94,579) well below the plate's other rows (≈180,000–220,000)
  and below the same rows on MC384-10233 (232,959 and 227,677). My first read
  of that table was that both rows were compromised. The control wells
  disprove it for row O:

  | Row | DMSO controls (col 1, 2) | STS controls (col 23, 24) | Verdict |
  |---|---|---|---|
  | O | 207,839 / 252,186 (normal) | 5,165 / 5,618 (normal) | real response |
  | P | **153,036 / 155,714** (≈68% of plate mean) | **3,940 / 3,141** (≈65%) | evaporated |

  Row P's controls are suppressed along with its treatment wells, which is the
  signature of volume loss; row O's controls are at plate average, so its low
  treatment signal is pharmacology. Rows O and P are osimertinib in Layout A,
  and MC384-10234 is ORG-LU-022, an **EGFR L858R** model — a line that should
  respond to a third-generation EGFR inhibitor. Row O's wells trace a clean
  sigmoid (23,655 at the top concentration up to 224,120 at the lowest).
  `bench_notes.md` (Mon 11/2, JK) names row P only: "Row P of 10234 looked dry
  … bottom shelf right next to the fan."
- **Options I considered:** (a) exclude both rows on the row-mean evidence;
  (b) exclude row P only; (c) exclude nothing and let per-plate normalization
  absorb it; (d) keep row P and normalize it against its own row's controls.
- **What I chose and why:** (d). Excluding row O would delete the most
  informative biology on the plate — the on-target response of an EGFR-mutant
  model to osimertinib — on the basis of a statistic that cannot distinguish a
  killed well from a dry one. Row P is then recoverable rather than lost,
  because its suppression proves to be **multiplicative**: row P's DMSO wells
  sit at 0.671 of row O's and its staurosporine wells at 0.657, so both ends
  of the dynamic range scale by nearly the same factor and the row's own
  controls still define a valid 0% and 100%. Normalized that way, row P
  reproduces row O's curve where it counts:

  | Col (block 1) | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 |
  |---|---|---|---|---|---|---|---|---|---|---|
  | Row O viability % | 8.1 | 8.9 | 13.6 | 29.4 | 61.1 | 76.9 | 89.2 | 112.3 | 98.3 | 97.4 |
  | Row P, row-wise | 8.6 | 9.1 | 13.1 | 23.6 | 62.2 | 86.6 | 101.2 | 97.3 | 105.2 | 96.6 |
  | Row P, plate-wide | 5.1 | 5.5 | 8.3 | 15.5 | 42.1 | 58.9 | 69.0 | 66.2 | 71.7 | 65.8 |

  The two agree to about a percentage point across the informative part of the
  curve (columns 3–5 and 7) and diverge only on the upper plateau, which
  carries little weight in the fit. Keeping row P this way restores four
  replicate wells per concentration instead of two.
- **Why not plate-wide normalization:** the third row above is what option (c)
  would produce — row P's plateau reads 66–72% instead of ≈100%, so the curve
  never returns to baseline. Emax would be overstated, the IC50 pulled low,
  and nothing about the curve would look broken. Keeping row P is only safe
  *with* row-wise normalization; the two halves of this decision are not
  separable.
- **Where it's handled:** `R/normalize.R`, `normalize_read()`, which switches
  to row-level controls for a flagged row, and excludes those rows
  from the plate-level reference. Tests compare row O and row P viabilities,
  and assert the plate-wide counterfactual would misplace row P's plateau.
- **How a scientist can see it:** row P marked on the heatmap as
  `evaporation_row_p — normalized row-wise`, the correction recorded, and the
  normalization basis shown per well.
- **Residual risk:** row-wise normalization needs enough control wells in the
  row. Layout A gives each row two DMSO and two staurosporine wells — thin but
  workable. **Layout B gives each row one of each**, since controls are split
  between columns 1 and 24 by row half, so a single bad control well would
  corrupt an entire row — exactly the fault seen at MC384-10237 well H24.
  Row-wise normalization is therefore enabled only for flagged rows and is not
  safe as a Layout B default.
- **Note:** this is the clearest case in the batch where a plausible first
  reading of the data was wrong, twice over. The row means suggested excluding
  both rows O and P; the control wells showed row O was real pharmacology; and
  the initial recommendation to exclude row P was itself too conservative,
  since the suppression turned out to be multiplicative. See `AI_USAGE.md`.

### D4: Plate MC384-10237 fails QC and has no re-read — reported, not dropped

- **What I observed:** MC384-10237 gives Z′ = 0.196 with negative control CV
  25.4% and positive control CV 34.8%. Unlike MC384-10236's first read, the
  failure is not a spatial gradient but scattered single wells: C1 = 323,701
  and M24 = 334,009 run high, D1 = 146,150 runs low, L24 = 252,057 is
  borderline, and H24 = 10,661 is a staurosporine well at roughly twice its
  neighbours (3,988–5,600). `bench_notes.md` (Sat 11/7, RS) records "the
  multichannel was sticking while adding CTG — some wells may have gotten
  less reagent", which fits scattered dispense errors in both directions.
  There is no second read of this plate.
- **Options I considered:** (a) exclude the plate; (b) exclude the outlier
  control wells and recompute Z′, which would likely pass; (c) report with a
  QC-fail flag and suppress nothing; (d) switch to a robust Z′ (median/MAD)
  for all plates.
- **What I chose and why:** (c). Option (b) is circular — dropping control
  wells *because* they fail is how a plate gets made to pass, and with the
  reagent-dispense fault affecting an unknown set of treatment wells too,
  clean controls would give false confidence in dirty data. The plate is
  ORG-BR-045's only screen, so excluding it loses the model entirely; a
  flagged result lets a scientist decide. Curves are fitted and reported but
  every summary value from this plate carries a QC-fail flag, and the app
  shows the plate's results behind a visible warning rather than alongside
  passing plates unmarked. Robust Z′ (d) is noted as future work: it would
  change the QC verdict on this plate without changing the underlying
  dispense problem, so it is a reporting change, not a fix.
- **Where it's handled:** `R/qc.R`, `plate_qc()`. `qc_pass` and `qc_reason`
  are stored per read in `plate_qc`; nothing downstream filters on them.
- **How a scientist can see it:** `qc_pass = false` with
  `qc_reason = low_z_prime` on the QC table; results view warns before
  showing ORG-BR-045.
- **Confirmed:** a flagged number is preferred to no number. The plate's
  results are reported behind the QC warning rather than withheld, leaving the
  judgment with the scientist reading them.

### D5: ORG-OV-091 does not exist — corrected to ORG-OV-019

- **What I observed:** `run_sheet.csv` gives model `ORG-OV-091` for plate
  MC384-10238. `model_registry.csv` has no such model; its only ovary line is
  `ORG-OV-019`. `bench_notes.md` (3 Nov, EH) says "10238 is the OV-019 line —
  I think the ID on the run sheet is wrong, please double-check." The two IDs
  are a digit transposition.
- **Options I considered:** (a) reject the row as an unknown model; (b)
  correct to ORG-OV-019; (c) load with a null model and flag.
- **What I chose and why:** (b), as an explicit single-record correction
  rather than a general fuzzy-matching rule. Three sources agree (registry
  absence, bench note, transposition distance of one swap), and ovary is the
  only tissue with a single candidate, so the inference is unambiguous here.
  I deliberately did **not** implement nearest-match repair for unknown model
  IDs: silently snapping a typo to the closest registry entry would eventually
  attach a screen to the wrong patient's model, which is a far worse failure
  than a rejected row. Any other unknown model ID is rejected and logged for a
  human.
- **Where it's handled:** `config/annotations.yml`, read by `load_annotations()` in `R/parse_runsheet.R`, so the exception is visible in the repo rather than buried in code; test asserting an unknown ID with no corrections entry is rejected.
- **How a scientist can see it:** corrections table row with the original
  value, corrected value, source `bench_notes.md 2026-11-03`, and reason.

### D6: Identifier canonicalization

- **What I observed:** every `run_sheet.csv` row but the first deviates from
  the canonical formats in `docs/data_guide.md`:

  | Field | Raw values |
  |---|---|
  | Plate barcode | `mc384-10234`, `MC384 10235`, `MC38410236`, `MC384-10237 ` (trailing space) |
  | Model ID | `org_lu_22`, `ORG-CR-31`, `ORGPA007` |
  | Layout | `A`, `Layout A`, `B`, `layout b`, `LAYOUT-B` |

  Note `org_lu_22` and `ORG-CR-31` are not only mis-separated but
  under-padded: the canonical form takes three digits (`ORG-LU-022`,
  `ORG-CR-031`).
- **Options I considered:** (a) reject non-canonical identifiers; (b)
  normalize by stripping separators and case, then re-emit canonically.
- **What I chose and why:** (b), with the result validated against the
  registry. These are hand-typed fields and rejecting them would reject the
  whole batch; the transformations are information-preserving (case,
  separators, zero-padding) and reversible, unlike D5 which invents a digit.
  Every canonicalization is logged with before and after. Normalized model IDs
  must then match a registry entry or the row is rejected — that check is what
  caught D5.
- **Where it's handled:** `R/canonicalize.R` (`canonicalize_plate_barcode()`, `canonicalize_model_id()`, `canonicalize_layout_id()`); tests for each
  observed malformation plus padding.
- **How a scientist can see it:** corrections table, one row per changed
  identifier.

### D7: Mixed date formats in `run_sheet.csv`

- **What I observed:** three formats in the same columns — ISO
  (`2026-11-02`), US month-first (`11/2/2026`, row 2), and day-first
  (`02/11/2026`, `03/11/2026`, `06/11/2026`, rows 3 and 6). Rows 3 and 6 are
  genuinely ambiguous in isolation: `06/11/2026` could be 6 November or 11
  June.
- **Options I considered:** (a) assume one locale; (b) reject ambiguous dates;
  (c) resolve against independent evidence.
- **What I chose and why:** (c). The reader exports carry their own read
  timestamps, and MC384-10235 was read `11/06/2026 14:05` in a session headed
  `Session Start: 2026-11-06`, fixing that read date to 6 November and the
  row-3 format to day-first. `bench_notes.md` ("2 Nov — EH Seeded 10235")
  confirms the seeding date independently. Row 2's `11/2/2026` resolves to 2
  November by the same cross-check ("Mon 11/2 — JK Seeded MC384-10233 and
  10234"), so both rows land on the same real dates by different formats. The
  parser tries ISO, then day-first, then month-first, and **requires** the
  resulting read date to agree with the reader export's timestamp; a
  disagreement is an error, not a warning. Dates that cannot be corroborated
  are rejected rather than guessed.
- **Where it's handled:** `R/parse_runsheet.R`, `RUN_SHEET_DATE_FORMATS` and `resolve_row_dates()`, cross-validated against reader timestamps; test using `06/11/2026` to assert day-first wins and that a
  contradicting timestamp raises.
- **How a scientist can see it:** logged per row with the format chosen and
  the evidence used.
- **Residual risk:** this works because every plate here has a reader export.
  A future run sheet row with no matching export falls back to format
  precedence alone and could be wrong by months. Flagged in the table below.

### D8: Special reader tokens `OVRFLW` and `-`

- **What I observed:** two non-numeric tokens in the grids —
  `OVRFLW` at MC384-10233 wells F17 and F18, and `-` at MC384-10238 well K7.
  Every other cell is an unsigned integer. `docs/data_guide.md` says only that
  "the reader writes special tokens for wells it couldn't measure".
- **Options I considered:** (a) parse as 0; (b) parse as NA and drop; (c)
  parse as NA with distinct reasons and keep the well row.
- **What I chose and why:** (c). Parsing as 0 is the dangerous option — an
  overflow well is *maximum* signal, so coercing it to zero would read as
  complete kill and drag a viability curve the wrong way. The two tokens mean
  opposite things and are kept apart: `OVRFLW` is detector saturation
  (signal above range, genuinely high), `-` is no measurement at all. Both
  become NA for fitting, but the well keeps a row in the database with its
  token recorded, so a scientist sees an excluded well rather than a missing
  one. F17/F18 are gemcitabine wells in Layout A block 2 at mid
  concentrations, which is an odd place to saturate and is noted below as
  unexplained.
- **Where it's handled:** `R/parse_reader.R`, `READER_TOKENS`; test feeding both tokens plus an
  unknown token, which must raise rather than silently become NA.
- **How a scientist can see it:** heatmap shows the wells as "not measured"
  and "overflow" in different styling; corrections table records both.

### D9: Concentration direction differs between layouts

- **What I observed:** `plate_layouts.xlsx` sheet LAYOUT-A states "Highest
  concentration in the FIRST column of each block (col 3 and col 13), then
  stepping down", while sheet LAYOUT-B states "LOWEST concentration in the
  first column of each block (col 2 and col 14); concentration increases left
  to right". The two layouts run in opposite directions. The raw data confirms
  Layout A: on MC384-10233 row C (sotorasib, a KRAS G12C model) column 3 reads
  46,999 rising to 248,716 at column 12.
- **Options I considered:** (a) hard-code per layout; (b) read the direction
  from the sheet's notes text; (c) infer direction from control-relative
  signal.
- **What I chose and why:** (a), as explicit per-layout configuration with the
  sheet text quoted in a comment. Parsing free-text notes (b) is brittle, and
  inferring from signal (c) assumes a response exists — it would fail on
  exactly the flat curves that matter most, and could silently invert a curve
  for an inactive compound. This is the single highest-risk transformation in
  the pipeline: getting it backwards inverts every dose-response curve while
  leaving nothing visibly broken, so it is covered by a test that asserts the
  top concentration lands in column 3 for Layout A and column 23 for Layout B.
- **Where it's handled:** `R/parse_layouts.R`, `LAYOUT_DIRECTION`, with a direction assertion test.

### D10: Palbociclib uses a 1:2 dilution, not 1:3

- **What I observed:** in sheet LAYOUT-B every compound is annotated `1:3`
  except palbociclib (rows I/J), which is `1:2`. Layout A writes the same idea
  as `3-fold`.
- **What I chose and why:** dilution factor is read per compound from the
  sheet rather than assumed per layout. A single plate-wide assumption of 1:3
  would misassign nine of palbociclib's ten concentrations and shift its IC50
  by orders of magnitude, with a curve that still looked plausible. Covered by
  a test asserting palbociclib's series halves while its neighbours third.
- **Where it's handled:** `R/parse_layouts.R`, `parse_layout_sheet()`, which reads the dilution per compound rather than assuming one; concentration-series test.

### D11: Three different micro characters, and two names for one compound

- **What I observed:** the unit column of `plate_layouts.xlsx` uses `µM`
  (U+00B5 micro sign), `uM` (ASCII), and `μM` (U+03BC Greek mu) — sotorasib
  and most Layout B compounds use `uM`, olaparib in Layout A uses the Greek
  mu, the rest use the micro sign. Byte comparison treats these as three
  distinct units. Also `nM` and `% v/v` for controls, dilution written as
  `3-fold` versus `1:3`, compound `Trametinb` misspelled in the Layout A
  table (the plate map says `TRA`), `osimertinib` lower-cased where others are
  capitalized, and the same compound named `5-FU` in Layout A but
  `5-Fluorouracil` in Layout B.
- **What I chose and why:** all concentrations are converted to a single
  stored unit (µM) at parse time with the original unit string retained, and
  unit strings are matched after Unicode normalization so the three mu
  variants collapse to one. Compound names are mapped to canonical names
  through an explicit lookup table in the repo, not fuzzy matching, so
  `5-FU`/`5-Fluorouracil` resolve to one compound and `Trametinb` to
  trametinib. An unmapped compound name is an error, so a genuinely new
  compound cannot enter the database under a typo. Without the name mapping,
  5-FU would appear as two compounds and its two layouts' results would never
  be compared.
- **Where it's handled:** `R/canonicalize.R`, `normalize_unit()` and `canonicalize_compound()` against `config/compound_aliases.csv`; tests covering
  all three mu characters and both 5-FU spellings.
- **How a scientist can see it:** original unit and name strings kept
  alongside canonical values in the wells table.

### D12: Plate MC384-10239 was discarded before reading

- **What I observed:** `run_sheet.csv` row 7 has a seeding date but no
  treatment or read date and the comment "dropped plate during transfer -
  discarded". `bench_notes.md` (Wed 11/4, RS) agrees. No reader export
  contains MC384-10239.
- **What I chose and why:** registered as a run with status `discarded` rather
  than omitted. All three sources agree, so there is no ambiguity — but a
  plate that silently vanishes between the run sheet and the database is
  indistinguishable from one the pipeline failed to parse. Recording it as
  deliberately discarded makes the absence of ORG-PA-028 results explainable.
- **Where it's handled:** `R/parse_runsheet.R`, `parse_run_sheet()`; test asserting a run with no read
  date produces no well rows and does not error.
- **How a scientist can see it:** appears in the runs table with status and
  reason; excluded from results with no QC row.

### D13: 0% viability anchor — staurosporine, with background recorded

- **What I observed:** staurosporine wells read roughly 3,000–5,800 RLU across
  the batch, while Layout B's media-only wells (columns 12–13, no cells) read
  745–885 RLU, mean ≈807 on MC384-10238. The kill control therefore sits four
  to seven times above true instrument background — there is residual ATP, or
  staurosporine does not fully kill in 384-well organoid culture at this
  exposure. Layout A has no media-only wells at all, so the choice of anchor
  is not even available on three of the six plates.
- **Options I considered:** (a) staurosporine as 0%; (b) media-only as 0%; (c)
  media-only subtracted as background, then staurosporine as 0%.
- **What I chose and why:** (a), with media-only recorded but not subtracted.
  Consistency across layouts matters more here than theoretical purity:
  anchoring Layout B to media-only and Layout A to staurosporine would make
  the two layouts' viability values non-comparable, and trametinib and
  olaparib appear in both. Background is ≈0.5% of a typical DMSO well
  (≈800 against ≈180,000), so subtracting it changes viability by well under a
  percentage point — far less than the control CVs. The media-only values are
  stored so the decision can be revisited without re-reading raw files.
- **Where it's handled:** `R/normalize.R`, `normalize_read()`; test against hand-computed
  viability for a named well.
- **Confirmed:** staurosporine is treated as true zero viability. Media-only
  wells stay stored but unsubtracted, so the decision can be revisited from the
  database without re-reading raw files. Note this makes the 0% anchor
  consistent with D3's row-wise normalization, which likewise uses each row's
  own staurosporine wells as its floor.

### D14: Carrying bench notes into processing

- **What I observed:** `bench_notes.md` is free text but carries at least five
  facts that change results: the rotated plate (D1), the re-read (D2), the dry
  row (D3), the reagent-dispense fault (D4), and the wrong model ID (D5). It
  also contains irrelevant entries — a −80 freezer alarm where "temps fine,
  nothing moved", and a humidity pan top-up.
- **Options I considered:** (a) parse the notes with rules or an LLM; (b)
  ignore them; (c) transcribe the actionable facts by hand into a structured
  file the pipeline reads.
- **What I chose and why:** (c). The notes are prose written by three people
  with inconsistent date headers and no controlled vocabulary; rule-based
  parsing would be fragile and an LLM would be unauditable and
  non-deterministic in a pipeline that must be re-runnable. Hand transcription
  into `annotations.yml` makes every inference reviewable in the repo and in
  diffs, which matters because these facts delete and transform data. The
  trade-off is that a new batch needs a human to read the notes before the
  pipeline runs — which is honest about what is actually happening, since
  someone has to read them either way. Where possible the pipeline detects the
  condition from the data instead and uses the note only as corroboration
  (D1, D2), so the annotations file shrinks as detection improves.
- **Where it's handled:** `annotations.yml`, loaded at pipeline start.
- **How a scientist can see it:** each annotation's effect appears in the
  corrections table with a quote from the note and its date and initials.

### D16: An IC50 is only reported where viability actually reached 50%

- **What I observed:** my first curve-fitting pass reported olaparib against
  ORG-CR-031 as a clean result: QC passed, not superseded, IC50 = 9.38 µM,
  inside the tested range. Its observed curve never falls below **73.5%** —
  99% at 3.33 µM, 82% at 10 µM, 73.5% at 30 µM. The solver reached 50% only by
  pinning the lower asymptote to −50% viability, which is physically
  impossible since 0% is complete kill, and drawing a near-vertical step
  (Hill 9.97, against a bound of 10). I had a range check — is the fitted IC50
  between the lowest and highest dose? — and it passed, because 9.38 µM is
  inside the range. The number was wrong, not merely uncertain.
- **Why this matters more than it looks:** the same fault silently affected
  **trametinib against ORG-CR-031**, which reported IC50 = 0.35 µM. Read at
  face value that is a *sensitive* result. Its viability bottoms out at 52.3%:
  the compound bends the curve without ever halving viability. ORG-CR-031 is
  the model the open problem describes as looking resistant, so this single
  number, had it gone unchecked, would have pointed the memo in precisely the
  wrong direction.
- **The underlying confusion:** a 4PL's midpoint parameter is the inflection
  between the *fitted* top and bottom — an EC50. "IC50" to a biologist means
  the concentration giving 50% of control viability, an absolute quantity.
  The two coincide only when the curve actually spans 50%. Conflating them is
  how an extrapolated asymptote turns into a potency estimate.
- **Options I considered:** (a) keep the range check and accept the risk;
  (b) constrain `bottom` to be non-negative so the curve cannot cheat;
  (c) check the observed data for a crossing of 50% and censor when there is
  none.
- **What I chose and why:** (c), with (b) rejected deliberately. Constraining
  `bottom` would make this particular curve fit worse without making the
  reported IC50 right — it would still be an extrapolation, just a tidier one,
  and it would distort genuinely noisy curves that dip slightly below zero.
  The real question is not what shape the model prefers but whether the
  experiment answered it, and only the observed means can say. So
  `ic50_censored = 'not_reached'`, `ic50_um` is blanked, and `ic50_bound_um`
  carries the top dose tested, making the reportable answer "> 30 µM". The
  fitted inflection is kept separately as `ec50_um`, so curve shape remains
  comparable and the fit reproducible.
- **Where it's handled:** `R/fit.R`. `not_reached` takes precedence over the
  range tests, since a curve that never halves has not bracketed its IC50
  whatever its midpoint. In this batch that makes `above_range` unreachable in
  practice — all 15 censored fits are `not_reached` — and the range tests stay
  as guards. Tests pin the specific olaparib and trametinib cases by name.
- **How a scientist can see it:** 41 of 56 curves have a measured IC50; the
  other 15 report a bound. `min_observed_pct` is stored alongside, so the
  claim is checkable without refitting.
- **Residual risk:** 50% is a threshold like any other, and a curve reaching
  51% is reported as "not reached" while one reaching 49% gets a number whose
  confidence interval is very wide. Emax and AUC are reported for every curve
  precisely so no single summary has to carry the comparison; a result that
  rests on IC50 alone is one to distrust.

---

## Design decisions

### A1: R, with Shiny for the app

- **Decision:** R for the pipeline, DuckDB via the `duckdb` R package,
  `testthat` for tests, Shiny plus `ggplot2` and `DT` for the app, and
  **`minpack.lm` rather than `drc`** for curve fitting.
- **Why:** it is the stack I can explain and modify under questioning, which
  the AI policy asks for directly.
- **Why not `drc`:** `drc` is the usual dose-response package in this field and
  was my first choice, but it imports `car`, which imports `lme4`, which is a
  large `RcppEigen` compile. The evaluation runs on Apple Silicon, where the
  package snapshot has no prebuilt arm64 binaries and everything builds from
  source, so that dependency chain is a long compile for convenience I do not
  need. `minpack.lm` depends only on `stats` and gives Levenberg–Marquardt
  fitting, which is better behaved than base `nls()` on the flat curves this
  dataset contains. The four-parameter log-logistic model is then written out
  explicitly — `bottom + (top - bottom) / (1 + (conc / ic50)^hill)` — which I
  would have had to be able to explain under `drc` anyway.
- **Trade-offs:** `drc` would have supplied `ED()` and confidence intervals on
  IC50 for free; with `minpack.lm` those are mine to write, and replicate-level
  uncertainty is listed under future work. I also lose the signal that comes
  from using a package reviewers recognize. Verified by a test that recovers a
  known IC50, Hill slope and top from a noiseless sigmoid using deliberately
  wrong start values (`tests/testthat/test-environment.R`).

### A8: One image, four commands, read-only data

- **Decision:** a single Docker image shared by all four compose services,
  which differ only in their command. `data/` is mounted **read-only**;
  `outputs/` and `logs/` are mounted read-write; source is copied into the
  image rather than mounted.
- **Why:** the read-only mount makes "never modify the packet" a property of
  the container rather than a rule the code has to remember, and the
  submission is checked with `shasum -c data/MANIFEST.sha256`. One image means
  `docker compose build` builds once instead of four times, and copying source
  in means the image runs standalone rather than depending on a bind mount
  that only exists on my machine.
- **Trade-offs:** a read-only `data/` forces `read_only = TRUE` on the
  Challenge 2 connection, since DuckDB otherwise tries to create a
  write-ahead log beside the database file — a real failure I would rather hit
  here than during evaluation. Copying source means a code change needs a
  rebuild, which the layer ordering keeps cheap: the package layer is above the
  `COPY`, so only the final layer is invalidated.
- **Note:** the pipeline drops and rebuilds `outputs/organoid.duckdb` on every
  run, so the database is a pure function of `data/` plus `annotations.yml`
  (D14) and the re-runnability the brief asks for is structural rather than
  something a reader has to verify.

### A2: Corrections are data, not side effects

- **Decision:** every change the pipeline makes to input data writes a row to a
  `corrections` table (entity, identifier, field, original value, new value,
  reason code, evidence source) in addition to a structured log line.
- **Why:** the brief says silent fixes count against you even when the result
  is correct. A log file is read once by whoever runs the pipeline; a table is
  queryable by a scientist six months later asking why ORG-OV-019 has a screen
  the run sheet attributes to a model that doesn't exist.
- **Trade-offs:** more schema and more discipline — any new fix must write its
  row or the test that counts corrections against known inputs fails.

### A3: Detect from data, corroborate with notes

- **Decision:** where a problem leaves a signature in the numbers (rotation,
  cold-plate gradient, evaporated row), the pipeline detects it from the data;
  the bench note is recorded as supporting evidence rather than as the trigger.
- **Why:** notes are written by people who are busy, and the next rotated
  plate may have no note. Detection generalizes; transcription does not.
- **Trade-offs:** detection thresholds are themselves judgment calls and can
  misfire on an unusual but real plate, so each detector logs the statistic it
  fired on, and a plate can be force-accepted through `annotations.yml`.

### A4: Reject unknown identifiers rather than repair them

- **Decision:** canonicalize format aggressively (case, separators, padding),
  but never infer identity. A normalized model ID absent from the registry is
  rejected and logged; the single ORG-OV-091 correction is an explicit
  hand-authored exception (D5).
- **Why:** attaching a drug screen to the wrong patient-derived model is the
  worst failure this pipeline can produce, and nearest-match repair makes it
  quiet and systematic. A rejected row is noisy and gets fixed.
- **Trade-offs:** a future typo stops the batch until someone adds an
  annotation. That is the intended cost.

### A5: Report honestly when a curve does not support a value

- **Decision:** IC50 is reported only when the fit brackets 50% viability
  within the tested range; otherwise it is recorded as censored with a
  direction (`> top concentration` or `< bottom concentration`) rather than
  extrapolated. Emax and AUC are always reported since both are defined over
  the tested range. AUC is computed by the trapezoid rule on the fitted curve
  over log10 concentration, normalized by the log-concentration range so it is
  comparable across compounds with different ranges, and reported on a 0–1
  scale where 1 is no effect.
- **Why:** the brief asks for this explicitly, and an extrapolated IC50 from a
  flat curve is the most common way a screening dataset misleads. ORG-CR-031's
  trametinib curve in this batch only reaches ≈50% viability at the top
  concentration, so it sits near that boundary and is a live case, not a
  hypothetical.
- **Trade-offs:** censored IC50s complicate downstream aggregation — the
  Challenge 2 database has an `ic50_censored` column for the same reason,
  which suggests the lab already handles this.

### A6: Four-table minimum, no duplicated facts

- **Decision:** `models`, `plate_runs`, `wells`, `plate_qc`, `curve_fits`, and
  `corrections`. Concentrations and compound names are stored canonically on
  `wells` with the original strings retained; QC verdicts live on `plate_qc`
  keyed by (plate, read_time) so a superseded read keeps its own verdict.
- **Why:** keying QC on the read rather than the plate is what lets D2 keep
  both reads of MC384-10236 without a nullable "which one is real" column.
- **Trade-offs:** queries need the superseded filter; a view supplies current
  results so the app and ad-hoc queries don't each reimplement it.

### A7: Exclusions are additive and reversible

- **Decision:** well exclusions from the app are rows in an exclusions table
  with user, timestamp, and required reason; the pipeline never deletes well
  rows. Recomputation reads exclusions at fit time.
- **Why:** satisfies the audit-trail requirement, and makes a technician's
  mistaken exclusion recoverable without re-running from raw files.
- **Trade-offs:** every read path must respect exclusions; centralized in the
  current-results view (A6).

---

## Problems found but not fixed

| Problem | Where (file / plate / well / record) | Does it affect reported results? | What I'd do |
|---|---|---|---|
| Overflow at mid-range concentrations is unexplained | `LS9_20261106_1402.txt`, MC384-10233 wells F17, F18 (gemcitabine, Layout A block 2) | Minor — two of four replicates lost at those concentrations; curve still fits | Saturation at a mid dose with neighbours reading ≈150,000 suggests a dispense or bubble artefact rather than true signal. Ask whether the reader's gain was re-ranged mid-plate; check whether `Gain: AUTO` can change within a read |
| Mycoplasma result still pending for the ORG-OV-019 line | `bench_notes.md` Wed 11/4; `run_sheet.csv` MC384-10238 comment "myco pending" | Unknown — plate passes QC (Z′ = 0.807) with tight controls, but contamination is invisible to luminescence QC | Results are flagged provisional. Chase the test result before the data leaves the lab; if positive, every ORG-OV-019 number in this batch is void regardless of QC |
| Date-format resolution depends on a matching reader export | `run_sheet.csv` rows 3, 6 | Not here — all six read plates have exports | A future row with no export falls back to format precedence and could be wrong by months. Require an explicit date format column on the run sheet, or reject ambiguous dates outright |
| Layout revisions are not versioned against plates | `plate_layouts.xlsx` "Change log" sheet | Not here — all plates are November, after Layout A rev 3 (2026-10-21) | The sheet holds only the current revision, so a re-run of an August plate would silently use rev 3 concentrations. Store layouts as versioned rows keyed by effective date and record the layout version on each run |
| Change log entries are out of chronological order | `plate_layouts.xlsx` "Change log": 2026-03-02, 2026-10-21, 2026-09-30 | No | Cosmetic, but it means the sheet cannot be trusted as an ordered history. Sort on load and warn |
| Layout A has no media-only background wells | `plate_layouts.xlsx` sheet LAYOUT-A | No, at ≈0.5% of signal | See D13. Adding background wells to Layout A is a lab change, not a code change |
| Plate 10237's treatment wells are untested for dispense error | MC384-10237, all treatment columns | Possibly — only the control wells were examined; the same fault could affect treatment wells invisibly | Fit per-replicate residuals and flag wells deviating from their concentration group beyond a threshold. Did not do this because a threshold tuned on one plate is not a rule |
| Registry `Status` column is undocumented | `model_registry.csv` | No — all eight models are `Active` | Confirm whether a retired model should block new runs. Currently ignored |
| Two registry models never appear in results | ORG-CR-013 (never screened), ORG-PA-028 (only on discarded MC384-10239) | No | Expected, but worth surfacing in the app so a scientist isn't left wondering where a model went |
| Palbociclib's AUC is not comparable with the other compounds' | `curve_fits.dilution`; all plates | Yes, if AUCs are compared across compounds without checking the series | Dosed 1:2 rather than 1:3 (D10), so its range spans 2.7 log units against 4.8. AUC is normalized by log-range, which makes it a mean viability rather than a raw area, but it still averages over a different span. `dilution`, `conc_min_um` and `conc_max_um` are stored on every fit so the mismatch is visible; I did not rescale, because there is no honest way to extrapolate the two missing decades |
| Hill slopes are reported for curves that barely respond | `curve_fits.params_at_bound`; 10 of 56 fits | Yes, if read as biology — a flat curve's slope is not estimable | Flagged rather than suppressed: the parameter is named in `params_at_bound` when the solver stopped at a bound. Six of the ten pin `bottom`, which is the signature of a curve with no plateau in range. Suppressing them would hide that the fit happened at all |
| A rotated Layout B plate cannot be detected (D15) | `R/orient.R`; affects MC384-10236, 10237, 10238 | Not in this batch — no Layout B plate is known to be rotated, and the one rotated plate is Layout A | The layout's controls are rotation-symmetric, so no code change can recover the information. Ask the lab to break the symmetry with an orientation marker well. Until then every Layout B read is reported `verifiable = false` rather than assumed correct |
| Operator initials are not validated | `run_sheet.csv` (`JK`, `EH`, `RS`) vs reader `Operator:` (`jkim`, `rsingh`) | No | Two identifier systems for the same people, with no mapping table. EH never appears as a reader operator. Build an operators table and reconcile |

---

## If I had more time

In priority order:

1. **Test plate 10237's treatment wells for the dispense fault** (D4). The
   control wells tell us the plate is suspect but not which treatment wells are
   affected, and this is ORG-BR-045's only screen. A per-concentration
   residual check would turn a whole-plate flag into well-level exclusions and
   might recover usable curves.
2. **Robust QC statistics.** Median/MAD-based Z′ alongside the classical
   version, reported together. Scattered single-well faults (10237) and
   systematic gradients (10236 read 1) currently both present as "low Z′"
   despite needing opposite responses — the first is salvageable, the second
   is not.
3. **A spatial-artefact detector.** Row, column, and edge-effect tests run per
   plate, which would have flagged both the 10234 dry row and the 10236
   gradient from the data alone, without the bench notes (A3). Edge effects
   are endemic in 384-well plates and the lab already knows it — Layout B
   splits its controls across columns 1 and 24 specifically to expose them,
   which is why the cold-plate gradient showed up as inflated control CV
   rather than hiding. This is load-bearing for D3: row-wise normalization
   currently fires only for rows flagged by hand in `annotations.yml`, so
   until a detector exists, the next evaporated row is rescued only if someone
   writes a note about it.
4. **Version the layouts** (table above). The current design would quietly
   misprice any re-run of a pre-October plate.
5. **Reconcile operator identities** across the run sheet and reader exports,
   so the audit trail names one person per human.
6. **Replicate-level uncertainty on fits.** Confidence intervals on IC50, and a
   flag when replicate spread at any concentration exceeds the control CV — a
   curve fitted through four tightly agreeing replicates and one through four
   scattered ones currently look identical in the results table.
