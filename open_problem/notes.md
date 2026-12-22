# Working notes — ORG-CR-031 trametinib discordance

Rough, in roughly the order I did it. Dead ends kept.

## Framing first

Ana's question looks like "which number is right" but it is not. She has a
partner meeting in days and a commercial relationship to manage. What she
actually needs is (a) is our current number trustworthy, (b) do we have to
disclose, (c) what do we do next. A correct analysis that does not answer (b)
is useless to her. So I decided early that the memo had to end with words she
could say in a room, not with a confidence interval.

Second framing decision: "which result should we believe" presumes one is
wrong. Worth holding open the possibility that both are right and the thing
being measured changed. That turned out to be the answer.

## First pass over the files

Reading order: `run_history.csv`, `instrument_log.csv`, then culture,
sequencing, messages. In hindsight I should have read `lab_messages.md`
first — it is a map of everything that changed, and it would have saved me
constructing the same list by hand.

What jumped out of `run_history.csv` immediately:

- Spring is internally inconsistent. R1 trametinib 3.56 nM, R2 60.6 nM. A
  17-fold spread between two runs two weeks apart, same seeding density, same
  layout. That alone made me suspicious of the headline number before I knew
  anything about MEK.
- **R1 and R2 are not the same passage.** R1 is P6, R2 is P8. I first wrote
  this up as "same passage range", which was wrong and mattered: it is the
  difference between two measurements of one thing and two measurements of
  two things. See "What the spring pair actually shows" below.
- R1's Z′ is 0.36, passing only because analysis v1.2 used a 0.3 threshold.
  Under v1.4 (0.5) it would fail. **The most extreme sensitive result sits on
  the weakest plate.** That is a classic shape and I half-expected the whole
  answer to be "the spring number was noise".
- Autumn (R3, R4) agree closely with each other.

So my first hypothesis was: *spring was an artefact, autumn is the truth,
and the partner was sold a bad number.*

### Why I abandoned that

R2 is a good plate (Z′ 0.71) and still shows real sensitivity: IC50 61 nM,
Emax 17%. You cannot write off spring without writing off R2, and there is no
basis to. So spring sensitivity is real even discounting R1. The question
became *why did real sensitivity disappear*, not *was it ever there*.

I kept the R1/Z′ finding anyway, because it changes what Ana should say about
the 4 nM figure specifically, which is the number the partner has.

### What the spring pair actually shows

Coming back to it, I had the R1/R2 comparison wrong in a way that changed the
memo. They are not two shots at the same material: R1 is P6, R2 is P8, two
passages and fourteen days apart. So the 17-fold gap need not be measurement
spread at all — it may be a second observation of the same drift, caught
early. That is a suspicion, not a result: see the caveat at the end of this
section.

What makes that more than a guess is the specificity, which reproduces the
autumn signature on a different pair of plates:

| Compound | R1 (P6) | R2 (P8) | Change |
|---|---|---|---|
| **trametinib** | 3.56 nM | 60.6 nM | **17× weaker** |
| oxaliplatin | 8.01 µM | 4.59 µM | 1.75× stronger |
| gemcitabine | 30.4 nM | 23.2 nM | 1.31× stronger |
| 5-FU | 18.7 µM | 15.0 µM | 1.25× stronger |
| paclitaxel | 7.01 nM | 8.35 nM | 1.19× weaker |
| olaparib, osimertinib, sotorasib | censored | censored | unchanged |

Seven compounds within 1.8×, drifting if anything toward *more* potent, and
one moving 17× the other way. Seeding density, layout and analysis version
are all constant across the pair, so none of the autumn confounds apply.

This also retires the plate-quality explanation I had been carrying. Z′ 0.36
is a real weakness of R1 and worth telling Ana about, but it cannot be what
produced the gap: noise widens error on every compound at once, it does not
select one and move it one way. Both numbers are probably right.

So the trajectory is monotonic rather than a step between seasons:
3.56 nM (P6) → 60.6 nM (P8) → >1 µM (P17, P18). That much is measured, and it
is now the memo's headline.

**What is not measured.** That the *clone* was expanding during spring is
inference, not observation. There is no sequencing before P8, so the only
evidence for it at R1 is the drug response itself, and reading a VAF back out
of an IC50 is exactly the kind of circularity I would challenge in someone
else's write-up. The honest statement is that the spring pair is consistent
with the clonal explanation and hard to explain otherwise — not that it
demonstrates it. dPCR on a retained P6 pellet settles it directly, which is
why that is next step 2 and why the memo says "suspect" rather than "did".
If P6 comes back at 4% like P8, the spring gap needs a different explanation
and the plate-quality reading comes back into play.

### Two variants left out of the figure

Only variants seen at both timepoints are plotted, because the panel is about
change and one observation cannot show any. That drops ARID1A (P17 only,
1 alt read at 40×) and NOTCH1 (P8 only, 3 alt reads at 150×, VAF 2%). Neither
is callable with any confidence.

NOTCH1 is the more interesting of the two: a 2% subclone at P8 that is absent
at P17. If real, it is a second clone dynamic — something lost while MAP2K1
was being selected. At three reads I would not say more than that, and it
does not bear on the trametinib question either way, but it is worth a
targeted look if we sequence the P4 bank.

## Confound inventory

Everything that changed between spring and autumn:

| Changed | Source |
|---|---|
| Passage 6–8 → 17–18 | culture_log |
| Seeding 1,000 → 2,000 cells/well (SOP v4) | culture_log, messages 8 Sep |
| Basal media lot M-1189 → M-1260 | culture_log 24 Jun |
| Supplement lot B-2207 → B-2291 | culture_log 19 Aug |
| PMT module replaced, signal 0.61× | instrument_log 22 Sep |
| Analysis v1.2 → v1.4, Z′ 0.3 → 0.5 | run_history |
| Operators vary throughout | culture_log |
| Software 2.2.4 → 2.3.1 | instrument_log 20 Apr |

That is a lot of simultaneous change, and at this point I did not expect to
be able to separate them. The thing that broke it open was asking the
question the other way round: not "what changed" but "what *didn't*".

## The move that worked: compound specificity

If any of the handling, reagent or instrument changes caused this, they would
move every compound. So I computed the spring→autumn change for all eight.

| Compound | IC50 fold | Emax change (pp) |
|---|---|---|
| trametinib | **31.2×** | **+41.9** |
| 5-fluorouracil | 2.4× | +7.5 |
| paclitaxel | 2.3× | +3.1 |
| gemcitabine | 2.1× | +1.9 |
| oxaliplatin | 1.4× | +3.5 |
| sotorasib / olaparib / osimertinib | 1.0× | +4 to +13 |

(The last three were inactive in both screens — IC50 pinned at the top dose —
so their Emax drift is plateau noise, not response.)

There is a uniform ~2× softening across the genuinely active compounds, which
is exactly the signature of doubling seeding density, and then there is
trametinib, which is not in the same category. Emax is the telling column:
potency shifts move IC50, but trametinib *stopped killing the population*.
That points at a subpopulation that no longer responds.

Which is a clonal story, and sent me to the sequencing.

## Sequencing

`MAP2K1` p.Q56P: VAF 0.04 at P8 → 0.28 at P17. Everything else stable
(APC .47→.49, TP53 .91→.93, KRAS .44→.46, SMAD4 .33→.35, PIK3CA .21→.19,
FBXW7 .12→.10).

MAP2K1 is MEK1. Trametinib is a MEK inhibitor. Q56P is a documented
activating mutation conferring MEK-inhibitor resistance. Depth is adequate at
both points (550/22 alt reads, then 571/160), so the change is not a coverage
artefact.

One gene moved and one drug moved, and they are the same pathway. That is the
memo's figure.

### Things in the sequencing I deliberately did not use

- **`ARID1A` p.Q1306fs at P17**, VAF 0.025 — depth 40, *one* alt read. Not a
  callable variant. If I had wanted a second story I could have told one here;
  it would have been noise.
- **Germline SNPs** carry no selection information, but they are the identity
  control, and I used them that way below.

## Dead ends and things I chased

- **Sample mix-up.** The 6 Oct message about smudged cryovial labels, with
  CR-031 and CR-013 boxes adjacent, looked for a while like it could be the
  whole answer — wrong line, wrong drug response. Killed it two ways: the
  germline fingerprint (TP53 P72R, MTHFR A222V, HFE H63D, CYP2C19) is
  identical at P8 and P17, so it is the same patient's material; and the
  culture log shows no thaw after 2 February, so the autumn cells are
  continuous culture and never came out of rack 2 at all. Worth keeping in the
  memo because it is the scariest hypothesis and Ana will think of it.
- **The reader PMT replacement.** Spent longer here than I should have. A 40%
  sensitivity drop sounds alarming, but viability is normalized against
  on-plate controls, so gain divides out. I convinced myself with arithmetic:
  2× cells at 0.61× detector predicts 1.22× vehicle RLU; observed 1.229× and
  1.162×. The assay is fully accounted for, which also means no *other*
  unlogged change is hiding in the signal.
- **The incubator CO₂ alarm** (8 Jul). Single overnight event four months
  before the autumn screen, on cells that were split repeatedly afterwards.
  No plausible mechanism. Dropped.
- **The 20 Apr software update** — "export format unchanged", and it falls
  between the two spring runs, which agree in kind. Dropped.
- **The analysis version change.** I wondered whether v1.4 changed
  normalization, not just the QC threshold. I cannot tell from these files;
  `run_history.csv` records only the threshold. It is the weakest remaining
  gap, which is why re-running the April plate under v1.4 is step 3 in the
  memo. I would not expect it to produce a 31-fold shift in one compound.
- **Plate MC384-10235 is the plate from Challenge 1 that was read 180°
  rotated.** I noticed the barcode. That is a genuine integrity worry about
  R3 specifically — but R4 is a different plate a week later and reproduces
  the result, so the conclusion does not depend on it. If R3 had been the only
  autumn run, I would have led with this instead.

## What I would do with more time

- Get the raw well-level data for all four runs instead of summary IC50s. All
  of this rests on four rows of fitted parameters; I would rather see the
  curves and the control wells.
- Check whether other models screened in both seasons show the same uniform
  ~2× softening. If they do, that confirms the density explanation for the
  background shift and tightens the trametinib-specific claim further. This is
  the single best use of the next hour and I did not get to it.
- Look at whether `MAP2K1` Q56P appears in other models in the collection — if
  it is appearing repeatedly across lines, that is a culture-conditions story
  rather than a per-model one, and a much bigger problem.

## Confidence, stated plainly

- That this is **not** an assay, reagent or instrument fault: **high.** The
  specificity argument is strong and the quantitative check on vehicle signal
  closes the instrument question.
- That `MAP2K1` Q56P expansion is the mechanism: **moderate-to-high.** The
  association is strong and mechanistically exact, but it is association. The
  P4 re-test is what would make it causal.
- That seeding density contributes to the background shift: **high**, and it
  is also the reason I would not take the autumn IC50s as directly comparable
  to spring's for any compound.
