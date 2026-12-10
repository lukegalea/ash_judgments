<!--
SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>

SPDX-License-Identifier: LicenseRef-Individual-Use-1.0
-->

# Calibration

**Law 5: thresholds are policy data, earned by calibration.** A band
table may not be PROPOSED for a family whose live accumulation is below
the family's minimum n; nothing is ever auto-certified — a person
certifies through `Banding.CertificationFragment`, and publication
stays ash_decisions' lifecycle (ADR 0041). The statistical basis is
conformal selective prediction with cost-aware deferral.

## The store (host-instantiated fragments)

Two fragments, on the host's repo, per the ledger/facts precedent:

- **`Calibration.Fragment`** — the §8.1 `CalibrationRun` record. The run
  key is `(family, question_hashes, model_digest, runtime_version,
  eval_set_hash, region)`; the fields are the body's contract: sample
  sizes (`n`, `n_per_class`), the metrics object (ALL numbers as
  decimal strings), `ece`/`brier`, `conformal_thresholds` (at target
  risk α, with the cost matrix), provenance (`:eval_set |
  :shadow_ledger`, `created_by`), the `observations_digest` (re-scoring
  reads the ledger, never re-infers), the `result`
  (`:proposed_table | :no_table | :regression` — negative results are
  kept, ADR 0047 point 7), the RECORDED `proposed_band_table` and the
  pre-registered `pass_bar`. Append-only; `:record` accepts every field
  as input and derives only the pure `record_hash` (id and timestamps
  excluded — identical inputs rebuild it identically, law 2).
- **`Calibration.SampleFragment`** — the per-family live accumulation
  (S1-62): one append-only row per labelled pair in a
  `(family, question_hash, model_digest, runtime_version, region)`
  slot; n is the slot's count. The gold label itself is payload-class —
  the row carries the pair's digest and the observation id; the label
  text lives in the zone's evaluation store, never in the record (§8.1).

## The metrics vocabulary

`Calibration.Metrics` — pure functions over `(prediction, gold)` pairs,
emitting the §8.1 decimal-string shape:

| Kind | Metrics |
|---|---|
| noul | tenth-width **reliability bins** (top bin closed at 1.0), **ECE**, **Brier** — golden-asserted to 1e-9 |
| choice | **per-class precision and recall**, accuracy |
| score | **level agreement** (exact) and **mean absolute error** — the ticket body leaves score metrics open; this is the minimal reading (flagged) |
| extraction | the [L]6 standard four: **exact_match**, **fabricated_citation**, **false_abstention**, **trap_wrong** — each nil when its denominator is zero (an absent metric is honest; a zero would be a claim) |

## The conformal arithmetic

`Calibration.RiskControl` — the design §3/§5 formulas as pure
functions, INTEROPERABLE with clinic-demo's
`ClinicDemo.EvalSets.RiskControl` (the reference implementation): the
min-n table (`n ≥ (e+1)/α − 1`; at α = 0.016: 62/124/187/249/312), the
tolerable-errors reading, the λ̂ quantile rule
(`λ̂ = inf {λ : (Σ Lᵢ(λ) + 1)/(n+1) ≤ α}`) and the audit alarm
(smallest k with `P(Binomial(m, α₀) ≥ k) ≤ 0.05` — 8 at m = 200,
α₀ = 0.02). The golden tests assert the design's worked numbers.

**The bound on the admitted yeses.** λ̂ meets α over all n items, so
the budget is one count of errors whatever the class balance: at n 723
and α 0.016 it is 10 false yeses. A question with few yeses can spend
that budget on its negatives, and then most of what its table admits as
yes is false (6 yeses admitted beside 10 false ones, say). So the
proposal also reads the admitted yeses alone:
`RiskControl.admitted_yes/2` counts what a table at λ̂ admits
(`admitted_yes`, `admitted_yes_false` — a gold that is not `true` is
never read as a yes — and the run's `n_yes`), and
`RiskControl.admitted_yes_risk_bound/3` is the one-sided
Clopper–Pearson upper confidence bound on the false share of the
admitted yeses, by bisection over the exact binomial tail (the audit
alarm's arithmetic): 0.0982 for 0 of 29, 0.0349 for 10 of 483, 0.6246
for 10 of 23 at level 0.05. `RiskControl.min_admitted_yes/2` is the
fewest admitted yeses at which zero false admits meets a bound (29 at
0.1 and level 0.05). No model is called; both are arithmetic over the
recorded run.

The lower threshold is the same rule with the loss reversed, over the
same n and α: an error is a score at or below λ whose gold is yes, and
`λ̂_low = sup {λ : (Σ Lᵢ(λ) + 1)/(n+1) ≤ α}` over the observed scores
(`RiskControl.threshold_low/2`, nil when none qualifies). It is this
package's own; the clinic-demo reference has only the upper rule.

## The proposal trigger and the publish-time verifier

`Calibration.propose_band_table/3` — the n-threshold trigger: a run at
or above the family's `min_n` (and per-class floor, and its own
pre-registered pass bar) proposes the band table as DATA — the
thresholds come from the run's recorded conformal thresholds at the
family's α. **Thresholds are earned, never hand-set.** A refusal
returns structured findings (`:n_below_min` naming family, required n
and the digest; `:n_per_class_below_min`;
`:metrics_miss_pass_bar`; `:thresholds_overlap` when a lower threshold
is at or above the upper one; `:n_per_class_below_min` with
`class: "yes"` when the run's yeses are below the family's `min_n_yes`;
`:admitted_yes_risk` when the upper confidence bound on the false share
of the admitted yeses is above the family's `max_admitted_yes_risk`,
or, with `reason: :counts_missing`, when a run that earned λ̂ carries no
readable counts) and writes nothing. A calibration list with a gold
that is not a boolean earns no thresholds at all
(`conformal_thresholds/2` returns `%{}`), so it is refused as
`:threshold_missing`: an unknown is never a yes or a no. Proposals are recorded on
the run and feed S1-62's review queue; certification and activation
are people's acts.

`Calibration.PublishVerifier.verify/4` — the check a host runs at
publish next to ash_decisions' overlap/completeness verifiers: a
PERSON's certification (status `:certified`), a run with n ≥ min_n and
per-class ≥ the floor, the SAME model digest/runtime version as the
definition, the same region, an eval_set_hash recorded, a run age
≤ the family's `max_age_days`, thresholds that do not overlap, and the
same floor on yeses and bound on the admitted yeses as the proposal.
Refusals name the family, the required n and the pinned digest (AC-3's
shape).

## Family config

`Calibration.FamilyConfig` reads
`config :ash_judgments, :families, %{family => %{...}}` over package
defaults — `min_n` (default 62, the design's e=0 row at α = 0.016),
`min_n_per_class` (nil), `alpha` (0.016 = error ≤ 2% at planning
coverage ≥ 80%), `max_age_days` (90), and the **family TTL override**
(the AST-89 deferral): `ttl:` seconds overrides the questions'
per-question ttl for cache freshness — an operations family tunes
freshness in host config without touching the locked question
declarations. The judge's cache lookups read the override first.
`max_admitted_yes_risk` (0.1) is the most the false admits may be as
a share of the admitted yeses, at its upper confidence bound;
`admitted_yes_level` (0.05) is that bound's level; `min_n_yes` (derived:
the fewest admitted yeses that could meet the bound with no false
admit, 29 at the defaults) is the floor on the run's yeses, a cheaper
first refusal that at the defaults never refuses a run the bound would
accept. Setting only the bound or the level re-derives the floor; 1.0
turns the bound off and 0 the floor. A host sets them per family like
every other key.
`low_band` (nil) says what a table's lower range does when the run
earned a lower threshold: `:admit_no` admits the confident no with
`fact_value` `false` and a yes with `true` (a yes/no family's option),
`:omit` drops it, nil renders no lower range.

## Consumers

- **S1-62** (approval loop): accumulate through the samples fragment;
  when the slot's count crosses `min_n`, record a run and call
  `propose_band_table/3`; review the proposal; certify by a person;
  activate in ash_decisions.
- **S1-25** (the calibration-run harness): `mix ash_judgments.calibrate
  <family> [--source eval_set|shadow_ledger] [--dry-run]` loads the
  family's labelled pairs through a host seam, computes through
  `Metrics` and `RiskControl`, hands the run to `propose_band_table/3`,
  and records it through the fragment — a refused proposal is still a
  recorded `:no_table` run; a refusal never writes the proposal. The
  DMN rendering (`Calibration.ProposalDmn.render/2`) turns a recorded
  `proposed_band_table` into the publishable DMN XML document in the
  ash_decisions decision-table shape: a UNIQUE table over the
  conformal score with two ranges (`admit` at `≥ λ̂`, `review` below),
  or three when the proposal carries a lower threshold and the family
  sets `low_band` (`admit` at `≥ λ̂`; the low band at `≤ λ̂_low`;
  `review` between), with **no default rule** — an empty
  `matched_rule_ids` stays a refusal (ADR 0041).
  Rendering is pure and dependency-free; review, certification and
  publication stay the host's and ash_decisions' acts.

## The harness task (S1-25)

The task reads the family's labelled pairs and the store through two
host-supplied seams (stated in the task's moduledoc, the shadow
task's pattern):

    config :ash_judgments, :calibration_input, {MyApp.EvalSets, :load, []}
    # load(family, source) -> {:ok, input} | {:error, reason}

    config :ash_judgments, :calibration_store, MyApp.CalibrationRun
    # a host resource instantiating Calibration.Fragment

The input carries the `answer_kind`, the `Metrics` pair shapes, the
`RiskControl` scored pairs (`{score, gold_supports?}`), and the run
key's identity fields (question hashes, model version/digest, runtime
version, `eval_set_hash`, region). The task computes the §8.1 metrics
object, the conformal thresholds at the family's α, records the run
with the proposal (or the `:no_table` negative result) on it, and
prints the DMN rendering. `--dry-run` prints all of it and records
nothing; a missing seam is an honest refusal, never a fabrication.

Statistical basis: the Feb 2026 Sci Reports clinical-triage paper and
arXiv 2605.20956 (conformal risk control, prevalence-shift risk) — the
eval-sets design's §4 sources.

## The split discipline (eval-set schema v2)

ADR 0041/0047: everything a learner may touch (`optimise`), everything a
calibration claim is earned on (`calibration`), everything held back
(`test`), and everything drawn for random audit (`audit`) are disjoint by
construction, and the disjointness travels with the artifacts.
`Calibration.Splits` is the machinery; it is additive — hosts that never
split see nothing.

An eval-set document (the pairs a host's `calibration_input` seam returns)
may declare schema v2: an optional per-pair `"split"` in
`~w(optimise calibration test audit)` and an optional document-level
`"optimise_ids"`. A host partitions the document's raw pairs through
`Calibration.Splits.partition_eval_pairs/2` before they calibrate
anything. The refusals:

- `:mixed_split_annotations` — some pairs annotated, some not;
- `{:invalid_split, value}` — an annotation outside the four splits;
- `{:split_overlap, ids}` — an id in both `optimise` and `calibration`;
- `:optimise_calibration_hash_collision` — a document-level
  `optimise_split_hash` equal to the calibration split's digest;
- `:empty_calibration_split` — split annotations with an empty
  calibration split.

A partitioned document yields the calibration pairs plus the schema v2
manifest (`{"disjoint": bool, "calibration_split_hash": ...,
"optimise_split_hash": ..., "test_split_hash": ..., "audit_split_hash":
..., "counts": {...}}`), which the run's `Calibration.Fragment` row
records in its `split_manifest` — hashed into the row's `record_hash`
with the rest of the inputs, so the disjointness is pinned by the same
digest that pins the run. A document with no split annotations and no
optimise markers passes through unchanged, with no manifest.

`Calibration.verify/3` folds the publication-time check in
(`Calibration.Splits.verify_calibration_run/2`): a run whose manifest
says non-disjoint, or whose `optimise_split_hash` collides with its
calibration split or its `eval_set_hash`, is refused with
`finding: :optimise_split_not_disjoint` beside the verifier's other
findings.

`Calibration.Splits.assign_split/2` is the deterministic, salted SHA-256
draw over cumulative weights (defaults 25/50/25) for hosts that carve a
split out of a live accumulation; `:audit` is never drawn — audit
membership comes only from audit sampling. `split_digest/1` is the
stable digest over a set of ids; `verify_disjoint/2` refuses an overlap.
