# Preventing the next silent model drift

Deliverable 3. A sketch, not a build.

## The failure we actually had

Nothing in our system noticed that CR-031's trametinib result had moved
31-fold. **JK noticed, from memory, and said so in a channel** (7 Nov:
*"Autumn CR-031 trametinib looks resistant?? Doesn't reach 50% at 1 µM"*).
Had JK not worked on both screens, the autumn number would have gone out
under a model the partner selected on the spring number, and the first person
to find the discrepancy would have been the partner.

Every piece of information needed to catch it automatically was already in
the database: the previous result, the passage number, and the date the model
was last genotyped. Nobody had asked it to compare them.

## The proposal: a passage-and-genotype gate

### 1. At seeding — a prompt, not a lock

When a run is registered, warn if the model's passage is more than 5 beyond
the passage at which it was last genotyped, or beyond a per-model cap:

```
⚠  ORG-CR-031 is at P17. Last genotyped at P8 (2026-03-27).
   Screening data 9 passages from the last genotype may not describe
   the same population.
   [ Register anyway — reason required ]  [ Cancel ]
```

Overridable, because a lock would be worked around. The reason is recorded,
which makes the override visible later.

### 2. At analysis — the part that matters

Any result differing from the same model's previous result for the same
compound by more than **5× in IC50** or **25 percentage points in Emax**
raises a flag on the plate's QC panel:

```
⚠  REGRESSION vs model history
   trametinib   IC50 1.0 µM (>)   previous 0.061 µM   2026-04-01, P8
                31x weaker. Emax 13% -> 55%.
   This plate is P17. Model last genotyped at P8.
   Other compounds on this plate: within 2.4x of previous.
```

That last line is what turns an alert into a diagnosis. A plate where
*everything* regressed is an assay problem; a plate where *one compound*
regressed is a biology problem. The comparison is free to compute and tells
the reviewer which of the two they are looking at.

This is the same principle as the `corrections` table in the main pipeline:
the system states what changed and what the evidence is, and a human decides.

### 3. Cheap addition: sequence at every freeze

We already bank cells at intervals (P4 and P15 for this model). Genotyping
those pellets is inexpensive and would have dated the MAP2K1 expansion to
within one freeze interval instead of leaving a nine-passage gap. It also
means the banked vial we fall back on has a known genotype rather than an
assumed one.

## Why a lab would actually adopt this

- No new data collection for parts 1 and 2 — only queries over what is
  already stored.
- It fires rarely. Across this batch it would raise one flag.
- It fails safe: a warning on a true result costs someone thirty seconds, and
  the override is one click with a reason.
- It produces the sentence a scientist needs rather than a threshold
  violation, which is the difference between an alert people read and an
  alert people mute.

## What it would not have caught

Honest limitation: if the clone had expanded *before* the spring screen, every
result would be self-consistent and no regression would fire. This catches
change over time, not a model that was already unrepresentative when we
started. Only periodic genotyping addresses that, which is part 3.
