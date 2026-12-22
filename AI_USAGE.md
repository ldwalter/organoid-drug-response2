# AI Usage

## Tools

Claude Code (Opus 5) in the terminal, for essentially all of the code in this
repo. I worked with it interactively across a handful of sessions: I chose the
language and the order of work, made the judgment calls recorded in
DECISIONS.md, and reviewed and corrected what it produced. I did not use
Cursor, Copilot or ChatGPT.

I did not use AI to decide anything in DECISIONS.md. Where it recommended a
course of action I disagreed with, I say so below.

## How I used them

The honest summary is that the AI typed almost all of the code and I directed
and audited it. What I contributed was the data exploration questions, the
decisions about what the data problems *meant*, and the corrections below.
Every file has been read line by line; where I could not explain a line, I had
it rewritten until I could.

| Component | Mostly AI / Mixed / Mostly me | Notes |
|---|---|---|
| Reader export parser | Mostly AI | I specified the behaviour: `OVRFLW` and `-` are distinct kinds of missing (detector saturation vs not measured) and must not collapse to `NA`. |
| Normalization + QC | Mixed | The code is AI. The two decisions that matter are mine: keep row P and normalize it against its own controls rather than dropping it (D3), and show QC failures rather than filtering them out (D4). |
| Curve fitting | Mixed | AI wrote the `nlsLM` fit. I rejected its first IC50 logic, which reported potency for curves that never reached 50% viability (see below), and set the rule that an IC50 is only reported where the response actually crossed 50% (D16). |
| Database schema + load | Mostly AI | I asked for corrections-as-data: every automatic fix writes a row with its evidence, so the pipeline's changes are auditable rather than silent. |
| App | Mostly AI | The architecture decision is mine: the pipeline rebuilds its database every run, so technician input lives in a separate append-only store, and edits re-run the pipeline's own functions rather than a parallel implementation. |
| Tests | Mixed | AI wrote the bulk. Several assertions are values I computed by hand from the raw files first (below), and a few tests exist because I asked "what would catch it if this were wrong?" |
| SQL | Mostly AI | I set the interpretation of each question and insisted the queries be generic rather than hard-coding the specific bad identifiers I had found. |
| Open problem (Challenge 3) | Mixed | AI did the cross-file reading and drafted the memo and figure. The conclusion is mine twice over: one question I asked about the data changed what the memo concludes (below), and I set the final confidence, cutting its claim back to what the evidence supports. |

## Where the AI was wrong

**It over-diagnosed the artefact on plate 10234, and its fix was worse than
the alternative.** Looking at the low-signal rows, it flagged both row O and
row P as instrument artefacts. Checking the control wells myself showed that
was wrong: row O's DMSO wells sit at the plate average, so row O's low
treatment signal is a genuine osimertinib response in an EGFR-mutant model,
not an artefact. Only row P has suppressed controls. Flagging row O would have
thrown away real biology.

It then recommended excluding row P entirely. I disagreed and chose to keep it
and normalize it against its own row controls instead. Checking the numbers
supported that: row P's suppression is multiplicative and almost identical in
both control types (DMSO 0.671, staurosporine 0.657 relative to the plate), so
the row's internal controls carry the same scaling as its treatment wells and
divide it out. Normalized row-wise, row P reproduces row O's osimertinib curve
to within one percentage point at the three highest doses. Normalized
plate-wide instead, its lowest dose lands below 75% viability when it should
be back at baseline — the curve's upper plateau is misplaced, which is exactly
the error that would bias an IC50. Excluding the row would have discarded
eight usable wells for no reason. This is D3.

Three more, briefly:

- **It reported IC50s for curves that never reached 50% viability.** For
  olaparib on ORG-CR-031 it gave IC50 9.38 µM, inside the tested range and
  passing every check it had written — but the observed viability never fell
  below 73.5%. The solver had pinned `bottom` to −50% and drawn a near-vertical
  step. I caught it by checking fitted parameters against the observed means
  rather than trusting the fit status. The range check it had written was not
  sufficient; the test is whether the *data* crossed 50%, not whether the
  fitted midpoint happens to land between the doses.
- **It used `which.max` to pick plate orientation**, which silently returns a
  confident answer on ties. Layout B's controls are rotation-symmetric, so both
  orientations score identically and orientation is genuinely undetectable from
  the controls. The code reported "upright" with no caveat. It now reports that
  the plate is unverifiable, which is the honest answer (D15).
- **It reported an arm64 Docker build as succeeding when it had failed.** The
  exit code it quoted came from the wrong command in a shell chain. The build
  had actually failed on a missing `xz` while compiling duckdb — a
  submission-blocking failure, since this is evaluated on Apple Silicon and the
  amd64 path installs a binary that never hits that code.

- **It fixed the arm64 curve-fitter failure at the wrong level, twice.** Once
  CI ran the suite on native aarch64, two tests failed that pass on x86_64:
  `nlsLM` could not fit noiseless synthetic curves at all. The AI's first
  response was to add starting values to the fit's start ladder, with a comment
  claiming one of them was "guaranteed not to be degenerate". It was not — it
  failed on a shallow curve within minutes of being written. Its second attempt
  added two more, chosen by testing instead of asserting, and that fixed the
  steep curve and missed the shallow one. Only then did the right framing
  surface: the starts were never the cause. A Gauss-Newton fitter cannot fit
  data its own model reproduces exactly, because the Jacobian is singular where
  the residual is zero, and which starts escape that is decided by last-bit
  floating-point differences — hence the architecture dependence. The tests
  were asserting behaviour on input a plate reader cannot produce. Giving the
  synthetic curves a small non-degenerate noise term fixed it properly, and the
  measured boundary is recorded in the code.

  Two things caught this rather than one. The CI run on real arm64 caught the
  original failure, which emulation never reached and x86_64 never shows. Then
  the test the AI had written to *prove* its first fix worked is what proved it
  had not: by checking each start in isolation against each curve shape, it
  printed exactly which combinations still failed. Re-running only the original
  tests would have shown the same count and taught me nothing.

- **It told me the two spring runs were the same passage, and built the
  memo's explanation on top of that.** R1 and R2 disagree 17-fold on
  trametinib — 3.56 nM against 60.6 nM — and the draft explained the gap as
  plate quality: R1's Z′ is 0.36, below the 0.50 we would require today, so
  the cleaner plate's 61 nM was the better number. Its working notes
  described the pair as "same passage range". They are not. R1 is **P6** and
  R2 is **P8**, two passages and fourteen days apart.

  I asked the question directly — were these the same cells? — and the answer
  changed what the memo concludes. The 17-fold gap is not measurement spread
  needing to be explained away; it carries the same signature as the
  spring-to-autumn change, on a different pair of plates, at constant seeding
  density and before any of the autumn confounds existed: trametinib moves
  17×, the other seven compounds stay within 1.8×. So the picture is a
  monotonic trajectory rather than a step between seasons, and plate quality
  is now listed as ruled out — noise widens error on every compound at once,
  it does not select one and move it one way.

  Two faults of the same kind followed from it. The figure averaged R1 and R2
  into a single "Spring" point, which would have made the memo's own headline
  invisible in the figure meant to support it. And it drew eight somatic
  variants while the text claimed seven, the extra being a NOTCH1 call of
  three reads present at one timepoint only, which rendered as an unlabelled
  orphan point.

  It also pitched the conclusion too strongly, writing that the model "was
  already changing while the spring work was running". There is no sequencing
  before P8, so that is inferred from the drug response — and inferring a
  mutation's frequency from a dose-response curve is circular. I had it cut
  back to what the data supports, with the direct test named as a next step.

The pattern across all of these: the AI is reliable at producing code that
runs and unreliable at noticing when a plausible number is wrong. Every check
in this repo that compares a computed value against the raw data exists
because of that. The arm64 episode adds a second pattern worth naming — it
reaches for a fix at the level of the symptom, and will write a confident
justification for it. The guard that worked was making it test its claim
across cases rather than argue for it.

The open problem adds a third, and the one I would most want to carry
forward: it does not go back and check its own premises. It had read the
passage numbers — they are a column in the file it was analysing — and still
wrote "same passage range", then reasoned carefully from it to a conclusion I
would have sent. No amount of further reasoning on top would have caught
that. One plain factual question about the data did.

## What I verified by hand

- **Z′ arithmetic.** Computed Z′ by hand on a constructed plate
  (1 − 4500/195000 = 0.9769) and asserted it in the tests, so the
  implementation is pinned to a number I derived independently. I also checked
  that the sample (n−1) estimator is used, and reconciled DECISIONS.md after
  finding my exploration numbers had used the population SD.
- **Normalization against raw RLU.** Recomputed percent viability for
  individual wells straight from the reader exports, including well A3 and the
  row P cases, and confirmed controls land on exactly 100% and 0%.
- **The rotation of plate 10235.** Confirmed three independent ways before
  trusting the detector: the control block positions, the dose gradient running
  backwards, and the control ratio (0.02 as read, 43.4 when rotated).
- **The duplicate read of plate 10236.** Checked the chamber temperatures in
  the export headers (19.4 °C vs 23.6 °C) against the Z′ difference
  (0.100 vs 0.854) before accepting the rule that the better read wins.
- **Challenge 2 counterfactuals.** For each query I checked what the *naive*
  version returns and asserted the difference, so the tests fail if the
  de-duplication or identifier folding silently stops working — for example
  521 model×compound pairs on stored identifiers versus 515 once case variants
  are folded, and 6 versus 9 KRAS G12C models once the three spellings of the
  same variant are unified.
- **The data is unmodified.** `shasum -a 256 -c data/MANIFEST.sha256` verifies
  clean, re-run after every pipeline and test run. `data/` is mounted read-only
  in `docker-compose.yml` and the Challenge 2 database is opened read-only, so
  the pipeline cannot write to the inputs even by accident.
