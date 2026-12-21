# ORG-CR-031: why trametinib changed, and what to say on Thursday

**To:** Ana Reyes **From:** L. Walter **Date:** 21 December 2026

## Short answer

**Both results are probably right. The model changed between them.**

A MEK1 mutation that was a trace subclone in spring — `MAP2K1` p.Q56P, 4% of
reads at passage 8 — had grown to 28% by passage 17. Trametinib is a MEK
inhibitor and Q56P is a known activating mutation that blocks it. The spring
data was true of the material we had then.

Confidence: **high** that this is not an assay fault, **moderate-to-high** on
the mechanism. The experiment that would settle it is cheap.

## Why it is the model, not the assay

![Only trametinib moved, and only MAP2K1 moved](trametinib_discordance.png)

Of eight compounds only trametinib moved — IC50 32 nM → >1 µM (31×), lowest
viability reached 13% → 55%. The other active compounds shifted about 2×,
which is what doubling the seeding density would do on its own. Of seven
somatic variants, only `MAP2K1` moved. **An assay or reagent problem moves
every compound; it does not pick out the one drug whose target mutated.**

Two corroborations that don't rely on sequencing: RS noted on 27 Oct that
CR-031 "is growing much faster than it used to" (activated MEK drives
proliferation), and both autumn plates agree a week apart.

## Considered and ruled out

| | |
|---|---|
| **Sample mix-up** (smudged vials, 6 Oct) | **No.** Germline SNP fingerprint identical at P8 and P17 — same patient's material. The smudge was rack 2; these cells are continuous culture and were never thawed from it. |
| **Seeding 1,000 → 2,000/well** | **Contributes, not causal.** Explains the ~2× drift across all compounds, not 31× in one. |
| **New PMT, 40% signal drop** | **No.** Viability is a ratio, so gain cancels. Check: 2× cells at 0.61× detector predicts 1.22× vehicle signal; we saw 1.23× and 1.16×. |
| **Media / supplement lots** | **Unlikely** — would affect all compounds. |
| **QC threshold v1.2 → v1.4** | **No effect on values**, only on which plates we accept. |

## What to say Thursday

**Don't present a conclusion — but don't let them act on the spring number
either.** Tell them we are repeating the trametinib result on banked
early-passage material, will have a definitive answer in about two weeks, and
they should hold any decision resting on CR-031's MEK sensitivity until then.

**Weigh the cost of waiting.** If they are spending now on the strength of a
4 nM IC50, two weeks' silence is two weeks on a premise we already doubt. If
anything in the room suggests they are about to commit, tell them then.

**Know this before you go in.** The 4 nM they were given came from the March
plate, Z′ 0.36 — below the 0.50 we require today. The April repeat, on a
cleaner plate (Z′ 0.71), gave 61 nM. We chose to lead with March. The model
was genuinely sensitive in spring either way, so the nomination was sound —
but if they ask how firm 4 nM was, it was never firm.

## Next steps

1. **Thaw the P4 bank; run it against current P18 on one plate, at both 1,000
   and 2,000 cells/well.** (8 vials, rack 3 box 7 — not the smudged rack.)
   Separates clone from passage from density in a single experiment. ~2 weeks.
   *Changes my mind:* P4 also resistant at 2,000/well → it's the assay.
2. **Digital PCR for Q56P** on the P4 bank, P8 and P15 pellets, and current
   material. Cheap; dates the expansion.
   *Changes my mind:* P4 already ~28% → the clone was always dominant.
3. **Re-run the April plate through v1.4**, to rule out the pipeline change.

If the clone is confirmed, my recommendation is to work from P4 material
under a passage cap — not to abandon the model.

---

*Prevention proposal: [prevention.md](prevention.md). Full working, including
dead ends: [notes.md](notes.md).*
