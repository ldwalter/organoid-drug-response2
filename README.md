# Organoid drug-response pipeline and review app

A pipeline that turns a batch of 384-well CellTiter-Glo reader exports into
curated tables and fitted dose-response curves, a Shiny app for reviewing and
correcting the batch, and a set of SQL queries over a separate genomics
database.

Everything runs in Docker. No R installation is needed on the host.

The batch in `data/` contains real problems — a plate read upside down, a
plate read twice at different temperatures, a malformed run sheet, an
evaporated plate row, compound names spelled three ways. Finding and handling
those is most of the work. **[DECISIONS.md](DECISIONS.md) is the companion to
this file**: it records every judgment call, what the evidence was, and which
problems I found but deliberately did not fix.

## Running it

```bash
docker compose build
docker compose run --rm pipeline   # raw files -> curated tables -> DuckDB
docker compose run --rm sql        # Challenge 2 queries -> outputs/sql/
docker compose run --rm tests      # full test suite (697 tests)
docker compose up app              # http://localhost:8080
```

Run `pipeline` before `app`: the app reads the database the pipeline builds.
The other commands are independent of each other.

Everything written lands in mounted folders, so it is readable on the host
after the container exits:

| Path | What |
|---|---|
| `outputs/organoid.duckdb` | Curated tables (below) |
| `outputs/app_store.duckdb` | Technician edits made in the app |
| `outputs/sql/q*.csv` | Challenge 2 query results |
| `logs/*.jsonl` | Structured run logs, one JSON object per line |

`data/` is mounted read-only, and the Challenge 2 database is opened
read-only, so no command here can modify the inputs. Verify with
`shasum -a 256 -c data/MANIFEST.sha256`.

## What the pipeline does

`pipeline/run_pipeline.R` runs five steps and rebuilds the database from
scratch each time, so the result is a function of `data/` and the code alone
— nothing accumulates between runs.

1. **Parse.** Reader exports, both plate layouts, the run sheet, the model
   registry, and `config/annotations.yml`. `OVRFLW` (detector saturation) and
   `-` (not measured) are kept as distinct reasons a well has no number,
   not collapsed into one missing value.
2. **Canonicalize and reconcile.** Identifiers are normalized to one form,
   compound aliases resolved, and run-sheet dates parsed against three
   different formats and checked against the reader timestamps. Every change
   is written to the `corrections` table with its evidence.
3. **Orient.** Each plate's control geometry is compared against its layout
   in both orientations; a plate read 180° rotated is detected and corrected.
   Where a layout's controls are rotation-symmetric the orientation is
   genuinely undecidable, and the pipeline records that rather than guessing.
4. **QC and normalize.** Z′ and control CVs per read, duplicate reads
   resolved, then percent viability against vehicle (100%) and staurosporine
   (0%). One plate row with suppressed controls is normalized against its own
   row instead of the plate.
5. **Fit.** Four-parameter log-logistic curves by Levenberg–Marquardt, giving
   IC50, Hill slope, Emax and AUC.

Current batch: 7 plate reads, 2688 wells, 17 recorded corrections, 56 curves.

### Corrections are data, not side effects

Every automatic change is a row in `corrections` with the before value, the
after value, and the evidence for it. Nothing is silently cleaned. The app
shows this table, and it is the first thing to read when a number looks
surprising.

## Schema

`outputs/organoid.duckdb`, 14 tables.

**Source records** — what the instrument and paperwork said:

| Table | Rows | Grain |
|---|---|---|
| `reader_sessions` | 3 | One per reader export file |
| `plate_reads` | 7 | One per plate read, with protocol and chamber temperature |
| `wells_raw` | 2688 | One per well as read, before any correction |
| `layouts` | 2 | One per plate layout, with its revision |
| `layout_wells` | 768 | One per well position in a layout |
| `layout_change_log` | 3 | Layout revision history |
| `models` | 8 | Organoid model registry |
| `plate_runs` | 7 | One per run sheet row, after reconciliation |

**Derived** — what the pipeline concluded:

| Table | Rows | Grain |
|---|---|---|
| `plate_orientation` | 7 | Orientation verdict per read, with the evidence ratios |
| `plate_qc` | 7 | Z′, CVs and pass/fail per read; which read superseded which |
| `wells_normalized` | 2688 | Wells joined to layout, oriented, with percent viability |
| `curve_fits` | 56 | One per plate × compound |

**Provenance:**

| Table | Rows | Grain |
|---|---|---|
| `corrections` | 17 | One per automatic change, with evidence |
| `pipeline_runs` | 1 | When this database was built, and with what |

Two columns in `curve_fits` carry most of the nuance:

- **`ic50_censored`** — `NA` where the IC50 was measured; otherwise
  `not_reached` (viability never fell to 50%), `above_range` or
  `below_range`. **`ic50_um` is `NA` when the response never reached 50%**,
  and `ic50_bound_um` holds the bound instead. A curve's own midpoint is not
  a potency measurement when the curve never crosses 50%.
- **`params_at_bound`** — names any parameter the optimizer stopped at its
  limit rather than fitting. Such a fit converged but should not be trusted.

41 of the 56 curves have a measured IC50; the rest are censored.

## The app

`docker compose up app`, then http://localhost:8080.

Seven tabs:

- **Plate QC** — one row per read, including reads that failed and reads that
  were superseded. Failures are flagged, never hidden: a filtered-out plate
  deletes the only record that something went wrong.
- **Plate heatmap** — well-level signal or viability, after orientation
  correction, with banners for the conditions affecting that plate.
- **Dose-response** — wells and fitted curve per model and compound. Where
  the IC50 was not measured the app says so in words rather than printing a
  number.
- **Results** — fitted parameters, filterable, with CSV export. The export
  carries the full fit record including the caveat columns, so the warnings
  travel with the data.
- **Register a run** — record a plate run before its reader export arrives.
- **Flag wells** — flag a well (records a concern, keeps it in the analysis)
  or exclude it (removes the reading). Both require a reason.
- **Audit trail** — every manual change: who, what, when and why. Below it,
  the pipeline's own corrections.

### Manual edits actually change the results

Technician input is kept in `outputs/app_store.duckdb`, separate from the
pipeline's database, which is dropped and rebuilt on every run. The store is
append-only: withdrawing an exclusion adds a reversing row rather than
deleting the original, so the history survives.

When a well is excluded, the app re-runs normalization, QC and curve fitting
**through the same functions the pipeline uses**, so the outputs cannot drift
from the pipeline's. Excluding the four outlier control wells on plate
MC384-10237, for example, moves its Z′ from 0.196 to 0.586 — a QC failure
becoming a pass — and the curves refit accordingly.

Excluded wells are blanked rather than dropped, so a heatmap shows an excluded
well rather than a hole and well counts still reconcile.

### Adding a new plate

The app registers the run; it does not ingest reader data. To bring in a new
plate, drop its export into `data/raw/reader_exports/` and re-run
`docker compose run --rm pipeline`. Manual edits survive, because they live
in the separate store.

## Challenge 2 SQL

`sql/q1.sql` … `q4.sql` run against `data/genomics.duckdb` read-only; results
land in `outputs/sql/`. Current results: 515, 8, 10 and 44 rows.

That database has its own problems — three overlapping release snapshots,
identifiers differing only in case, duplicate rows that disagree, a variant
written three ways, and values that are physically impossible. The queries
work around them rather than assuming clean input, and
[`sql/README.md`](sql/README.md) explains each question's interpretation and
the dialect notes. `q4.sql` is a data-quality report: 44 findings, 23 of them
errors.

The queries are written generically rather than hard-coding the specific bad
identifiers I found, and a test enforces that.

## Tests

`docker compose run --rm tests` — 697 tests, about 20 seconds.

They fall into three kinds. Most are unit tests over constructed plates where
the right answer is known by hand — the Z′ test asserts a value derived with
pencil and paper rather than captured from the code. Some assert facts about
the real batch, so that a change which quietly alters a verdict on this data
fails. The rest are **counterfactual**: they check what the naive version
would return and assert the difference, so a protection that silently stops
working is caught. For example, folding case-variant identifiers changes 521
model×compound pairs to 515; the test asserts both numbers.

## Layout

```
R/                 Pipeline functions, one file per stage
pipeline/          Pipeline entrypoint
app/               Shiny app
sql/               Challenge 2 queries and their notes
tests/testthat/    Test suite
config/            Compound aliases; hand-transcribed bench annotations
open_problem/      Challenge 3: memo, figure and working notes
data/              Inputs, unmodified and mounted read-only
```

`config/annotations.yml` holds facts transcribed by hand from the bench notes,
each with the quoted line it came from, so the pipeline can act on them
without parsing prose.

## A note on the arm64 build

I developed this on x86_64 and do not own Apple Silicon, so rather than let
"builds on both architectures" stand on my word, the whole thing runs on
native arm64 in CI on every push — see
[`.github/workflows/arm64.yml`](.github/workflows/arm64.yml).

**Verified on native aarch64** (GitHub's `ubuntu-24.04-arm` runners, with the
job asserting `uname -m` before it starts): `docker compose build`, the
pipeline, the SQL queries, the full test suite, the app answering HTTP 200,
and `data/` matching its manifest both before and after the run.

**Two real faults surfaced that x86_64 never showed**, which is the argument
for running this at all rather than assuming:

1. `xz-utils` is absent from the base image. duckdb's `configure` unpacks a
   `.tar.xz`, so the build aborted. On x86_64 the Posit snapshot serves a
   binary package, `configure` never runs, and the fault is invisible.
2. The curve fitter failed outright on noiseless synthetic data. `nlsLM`
   cannot fit data its own model reproduces exactly — the Jacobian is singular
   where the residual is zero — and which starting values escape that is
   decided by last-bit floating-point differences, so all four of the start
   ladder's entries were degenerate at once on aarch64 while two worked on
   x86_64. The tests were asserting behaviour on input a plate reader cannot
   produce; they now use a small, non-degenerate noise term. See the comment
   on `TEST_NOISE_SD` in `tests/testthat/test-fit.R` for the measured
   boundary.

**What this does not cover.** The runners are Linux aarch64. Docker Desktop on
Apple Silicon also runs Linux aarch64 containers, so the container
architecture is the same one the grader will use; what differs is the host
kernel and Docker's VM, not the image. I have not run this on macOS itself.

**On build time.** The first run took 36 minutes, nearly all of it compiling
duckdb. The workflow now caches the image layers, so a run that does not touch
the `Dockerfile` finishes in about 80 seconds. I had earlier tried the same
build locally under QEMU emulation and abandoned it: it managed 172 of
duckdb's ~1,700 object files in 2h38m, about 1.1 files per minute, which
extrapolates to roughly 25 hours. That is a cost of emulating one architecture
on another and says nothing about the image; native arm64 needs no emulation,
as the 36-minute first run shows.

## Known limitations

- **Layout B's orientation cannot be verified.** Its control wells are
  rotation-symmetric, so a plate read upside down scores identically to one
  read correctly. Four of the seven reads are affected. The fix is a plate
  change, not a code change: break the symmetry with a single marker well.
  (DECISIONS.md D15.)
- **AUC is comparable only within a compound.** It is the mean viability
  across the doses actually tested, and the palbociclib dilution differs from
  the rest, so its AUC is not on the same footing as the others.
- **A Hill slope is reported even where the curve barely responds**, where it
  is not meaningful. `emax_observed_pct` is the honest companion column.
- **One plate row is normalized against itself.** Row P of MC384-10234 is
  evaporated; its own controls carry the same suppression as its treatments,
  so this works, but it rests on that assumption rather than on a measurement.
- **Single-plate results.** There are no biological replicates in this batch,
  so no confidence interval here reflects between-plate variation.
- **The app does not ingest reader exports.** See "Adding a new plate".

Problems found and deliberately not fixed are listed in DECISIONS.md with the
reasoning for each.
