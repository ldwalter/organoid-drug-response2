# ORG-CR-031: why trametinib changed, and what to say on Thursday

**To:** Ana Reyes **From:** L. Walter **Date:** 22 December 2026

## Short answer

**Both results are probably right. We suspect the model changed between them,
and that it had begun changing between the two spring runs — step 2 below is
how we check that.**

Trametinib potency tracks passage, monotonically, across every run we have:

| Run | Passage | Date | Trametinib IC50 | Lowest viability |
|---|---|---|---|---|
| R1 | P6 | 18 Mar | **3.56 nM** | 10% |
| R2 | P8 | 1 Apr | **60.6 nM** | 17% |
| R3 | P17 | 6 Nov | **>1 µM** | 53% |
| R4 | P18 | 13 Nov | **>1 µM** | 58% |

A MEK1 mutation — `MAP2K1` p.Q56P — was 4% of reads at P8 and 28% by P17.
Trametinib is a MEK inhibitor and Q56P is a known activating mutation that
blocks it. Each number above is true of the material in the flask that week.

Confidence: **high** that this is not an assay fault, **moderate-to-high** on
the mechanism. The spring half is the softer claim: there is no
sequencing before P8, so the clone's size at R1 is inferred from the
drug response alone. The experiment that would settle it is cheap.

## Why we think it is the model, not the assay

![Trametinib tracks passage; the other compounds do not](trametinib_discordance.png)

**In autumn, the change is specific.** Of eight compounds only trametinib
moved; of seven somatic variants only `MAP2K1` moved. An assay or reagent
problem moves every compound; it does not pick out the one drug whose target
mutated.

**In spring, the same signature appears on its own.** Between R1 and R2 —
two weeks apart, same seeding density, layout and analysis version —
trametinib fell 17-fold while the other seven stayed within 1.8× and drifted,
if anything, slightly *more* potent. That is the same pattern, on a different
pair of plates, before any of the autumn changes existed — which is why we
think the drift had started by then, though we have not yet shown it.

Without sequencing: RS noted on 27 Oct that CR-031 "is growing much faster
than it used to" (activated MEK drives proliferation), and both autumn plates
agree a week apart.

## Considered and ruled out

| | |
|---|---|
| **Sample mix-up** (smudged vials, 6 Oct) | **No.** Germline SNP fingerprint identical at P8 and P17. The smudge was rack 2; these cells are continuous culture and were never thawed from it. |
| **R1 was a weak plate** (Z′ 0.36) | **Real, but not the explanation.** Noise widens error on everything; it does not move one compound 17× one way and leave seven within 1.8×. |
| **Seeding 1,000 → 2,000/well** | **Contributes, not causal.** Explains ~2× across all compounds, not the ≥280-fold in one — and spring's 17× happened at a constant 1,000/well, before the change. |
| **New PMT, 40% signal drop** | **No.** Viability is a ratio, so gain cancels. 2× cells at 0.61× detector predicts 1.22× vehicle signal; we saw 1.23× and 1.16×. |
| **Media / supplement lots; QC threshold v1.2 → v1.4** | **No.** The lots would affect all compounds and both changed after spring; the threshold changes which plates we accept, not any value. |

## What to say Thursday

**Don't present a conclusion — but don't let them act on the spring number
either.** We are repeating the result on banked early-passage material and
will know in about two weeks; they should hold any decision resting on
CR-031's MEK sensitivity until then. If anything in the room suggests they
are about to commit, say more: two weeks' silence is two weeks spent on a
premise we already doubt.

**Know this before you go in.** The 4 nM the partner has is from R1 — our
earliest material, on our weakest plate. It was a real measurement, but two
weeks later the same assay gave 61 nM. The model was genuinely MEK-sensitive
in spring and the nomination was sound. What was never true is that 4 nM was
a stable property of CR-031.

## Next steps

1. **Thaw the P4 bank; run it against current P18 on one plate, at both 1,000
   and 2,000 cells/well.** (8 vials, rack 3 box 7 — not the smudged rack.)
   Separates clone from passage from density in one experiment. ~2 weeks.
   *Prediction:* P4 comes in at or below 3.56 nM. *Changes my mind:* P4 also
   resistant at 2,000/well → it's the assay.
2. **Digital PCR for Q56P** on the P4 bank, any retained P6 pellet, P8, P15
   and current material. Cheap. P6 is the direct test of this memo: if the
   trajectory is real, P6 should sit clearly below the 4% measured at P8.
   *Changes my mind:* P4 already ~28% → the clone was always dominant.
3. **Re-run the April plate through v1.4**, to rule out the pipeline change.

If the clone is confirmed, my recommendation is to work from P4 material
under a passage cap. Spring shows drift is measurable by **P8**, so the cap
belongs below that, not at the P10–12 we have used by habit.

---

*Prevention proposal: [prevention.md](prevention.md). Full working, including
dead ends: [notes.md](notes.md).*
