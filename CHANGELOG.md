<!--
SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
SPDX-License-Identifier: LicenseRef-Individual-Use-1.0
-->

# Change Log

All notable changes to this project will be documented in this file.
See [Conventional Commits](https://conventionalcommits.org) for commit guidelines.

<!-- changelog -->

## [Unreleased]

### Documentation:

- `usage-rules.md` covers declaring an Evidence packet and its citations, and configuring the acceptance judge and its ledger.

### Bug Fixes:

- A temporal fact's `scope_hash` tells every scope apart. Strings were hashed without escaping, so a scope value holding a quote could have the hash of a different scope, and a decision for one could revise the other's fact. Only `"` and `\` are escaped, so the hash of a scope with neither is unchanged. **A stored fact whose scope has one of them no longer matches its decisions**, and the next decision would open a second fact beside it. Find them with `SELECT id, scope FROM <facts table> WHERE scope::text LIKE '%\\%'` (JSON text escapes both with a backslash) and, if there are any, set each one's `scope_hash` to `AshJudgments.Facts.Changes.DeriveScopeHash.digest(scope)` when you upgrade.
- `source_enum_from {Resource, :attribute}` narrows the ids an answer may cite. It was checked at compile time and never applied, so an Extraction that declared it accepted any id, and on an Evidence it did nothing. Both now refuse an id outside the attribute's values, and an Evidence asks its companion choice per value (at most 64), so **such a question's wire request and cache key change**. **A question whose attribute has no `one_of` or `Ash.Type.Enum` values (a uuid) is refused by its `judge_` actions before any call**; code that narrows per call and records through the ledger is unaffected. An explicit `source_enum:` with an id outside the attribute is a compile error, where it was a warning. Rows already written may hold ids the attribute does not have.
- The ledger records the residency of the profile that answered. Every row the registry's judge wrote said `:in_cluster`, a call to a `:sub_processor` profile included, so the ledger did not show what had been disclosed. A question whose profile is a resolver function records none, since the package cannot tell. **Rows already written are not changed**, and `residency` is part of `record_hash`: for those, take the residency from the row's `profile`.
- An extraction question's recorded answer is given back on a cache hit, a replay and a shadow run. Each crashed with a `MatchError`. The ledger does not record whether an extraction with no value was `not_found` or `ambiguous`, so such a row is not given back as either: live asks the instrument again, and replay and shadow answer `%AshJudgments.Cache.NotRebuildable{}`. A shadow run whose candidate fails answers that error, where it crashed.

- `AshJudgments.Acceptance` records the digest of a profile that declares it as `{:system, var}` or computes it with a `digest_source`. Both were recorded as nil, so such verdicts did not say which model build answered. A declared digest that cannot be read now stops the judge with `:digest_unavailable`, and a computed one that is not the pin with `:digest_mismatch`. `AshJudgments.Acceptance.Ledger` records a computed digest with `model_digest_kind: :behavioural`, as the registry's judge does; a host ledger built before that column existed needs it before its judge uses a `digest_source`.
- A profile's literal `digest` of only spaces is refused, as an empty one is.
- `AshJudgments.Acceptance`'s verdict asks for its citations, as the registry's judge does. It called upstream evaluate directly, so on a schema-driven serve every verdict came back with an empty `cited_ids` and the acceptance cascade read it as `insufficient`. A reply that leaves a companion question unanswered is `{:error, {:bad_response, _}}`. A host test that stands in for the judge's wire (`req_llm:`) has to answer the companion choices too (`bears` or `does_not_bear`).

### Features:

- `AshJudgments.Acceptance.Ledger` keeps the `instrument` an acceptance entry names in the row's `state_ref`. It was dropped, so the row did not say which instrument answered. An entry that names none gives the same row and the same `record_hash` as before, and rows already written are not changed. An entry that names one gives another `state_ref` and `record_hash` than an earlier version gave it: **a host that finds duplicates by `state_ref` records such an entry again beside a row an earlier version wrote for it**.

- `AshJudgments.Acceptance` takes `tenant:`, and asks the host's `AshJudgments.ResidencyPolicy` about it with the family `:ash_acceptance`. The policy was always asked about tenant nil and family nil, so a tenant that had opted in to a sub-processor was refused, and the refusal's telemetry named no tenant. A host passes it to the decider and the verdicter. **A policy allows only by answering `true`**: any other truthy answer, an `{:error, _}` included, was read as allowed, on every path. In the acceptance judge, a policy that raises, exits or throws is a refusal (`:invalid_config`) and sends nothing, and a mistake in the profile (a missing or floating pin, an unset variable) is an `:invalid_config` error that names the profile.
- `AshJudgments.Acceptance`'s verdict answers `confidence:`, the instrument's own. An `ash_acceptance` band table now states the minimum verdict confidence it admits at (`min_confidence`), and a verdict that answers none goes to a person; before, the confidence was only in the reason text. A verdict's ledger row now has it in `confidence`; rows recorded before have none and read as they did. The locked `ash_acceptance` moves to the commit that compares it.

- An Evidence question that declares `source_enum` now asks a companion two-way choice per atom ("does this atom bear on the question") in the same request, and the recorded answer's `source_ids` are the atoms whose chosen option is `bears`. A schema-driven serve answers only the slots a question's kind declares: a `:choice` has no `source_ids` slot, and the serve drops the `source_enum` key, so every such verdict recorded no citations. A verdict other than `supports` or `contradicts` cites nothing, an unanswered companion is an error that records nothing, and a packet holds at most 64 atoms. A question with no `source_enum`, and a matrix call, are unchanged. The wire-question hash of a packet question now covers the companions, so its cached judgments miss once.

- Configuration is read through `ScopedEnv` ([scoped_env](https://github.com/lukegalea/scoped_env)): app env through `ScopedEnv.get_env/3` and the `{:system, var}` OS reads through `ScopedEnv.os_env/2`. Outside a test build these are `Application.get_env/3` and `System.get_env/2`. A host whose test build sets `config :scoped_env, process_overrides?: true` can set `:families`, `:ledger`, `:facts`, `:region`, `:profiles` or any other key, or an OS variable a profile names, for one test with `ScopedEnv.Test`, so that test can run async.

- `AshJudgments.Calibration.Splits.audit?/3` and `audit_draw/2`: the random audit's draw (ADR 0041). A key is drawn
  when its salted draw, an integer from 0 to 9,999, is below the rate per 10,000. The draw depends only on the key and
  the salt, so a retried job draws the same keys, and it is independent of `assign_split/2`'s draw for the same key.

- The verdicts surface (`AshJudgments.A2ui.Verdicts`) says "Choose a judgment to see it here." in its detail card while no
  row is chosen, where the card drew every label with a dash. It uses the `no_record_text` option of ash_a2ui's `:detail`
  component (admin catalog 3.85). With an earlier `ash_a2ui` the option is left out and the surface is drawn as before
  (`AshJudgments.A2ui.no_record_text?/0`), so a host needs to do nothing; the basic catalog is unchanged. The locked
  `ash_a2ui` moves to a commit that has the option.

- The certifications surface (`AshJudgments.A2ui.Certifications`) draws **Revoke** in the danger tone (#67). The
  tone asks nothing: the action runs when the button is pressed, as before.

- `AshJudgments.Calibration.Splits`: the four-way split discipline (ADR 0041/0047). Eval-set schema v2 — an optional per-pair `"split"` in `~w(optimise calibration test audit)` and an optional document-level `"optimise_ids"` — partitioned by `partition_eval_pairs/2` before anything calibrates, with the refusals `:mixed_split_annotations`, `{:invalid_split, value}`, `{:split_overlap, ids}`, `:optimise_calibration_hash_collision` and `:empty_calibration_split`; legacy unsplit documents pass through untouched. The partition yields the schema v2 manifest (`disjoint`, per-split hashes, counts) for `Calibration.Fragment`'s and `Calibration.SampleFragment`'s new optional `split_manifest` and `optimise_split_hash` columns — a recorded manifest is hashed into the run's `record_hash` with the other inputs. `Calibration.verify/3` folds in `Splits.verify_calibration_run/2`: a run whose manifest says non-disjoint, or whose `optimise_split_hash` collides with its calibration split or its `eval_set_hash`, is refused with `finding: :optimise_split_not_disjoint`. `assign_split/2` is the deterministic salted draw (never `:audit`); `split_digest/1` and `verify_disjoint/2` support hosts carving splits from a live accumulation. A host that never splits sees nothing change.

- `AshJudgments.Acceptance.Ledger`: an `ash_acceptance` ledger over the host's judgment ledger resource
  (issue #56). An acceptance judge configured with
  `ledger: {AshJudgments.Acceptance.Ledger, resource: MyApp.Judgment, tenant: ..., actor: ...}` records each
  decision (`answer_kind: :choice`) and verdict (`:evidence`) through the resource's `:record` create, beside
  the package's other observations, instead of in a ledger of its own. Optional, like
  `AshJudgments.Acceptance`: it compiles only when the host has `ash_acceptance`. Nothing changes for a host
  that does not configure it.

### Breaking Changes:

- `AshJudgments.A2ui.Certifications` requires an `ash_a2ui` that has `tone` (lukegalea/ash_a2ui 01ee0690 or later).
  With an earlier one a host's module that uses it does not compile.

- `AshJudgments.Explain.fact/3` no longer names an observation's `document_hash` and `parser_version`
  in its step's summary ("over document 12121212 (parser docling-2)"). That was a stand-in until
  the evidence hop could say where the atoms came from; `AshEvidence.Explanation.provenance/3`, passed
  as `:atoms`, now walks from each atom to the parse run that cut it and the document version that run
  read (lukegalea/ash_evidence#18). The summary is the answer kind and the question.

- `AshJudgments.Facts.ScalarJson`, the type of a fact's `value` and a banding row's `fact_value`, is
  stored in a `jsonb` column (issue #42). It stored the canonical JSON text in a `text` column, and a
  filter literal was not encoded, so `AshRules.Evaluator.Set.membership/4` never found a string-valued
  fact: a Choice fact `"urgent"` landed in `out` for a probe of `"urgent"`. A write, a filter literal and
  a load now agree on the JSON value. Hosts regenerate their migration (`mix ash.codegen`) and change the
  generated type change for each such column into

  ```sql
  ALTER TABLE facts ALTER COLUMN value TYPE jsonb USING
    CASE WHEN value ~ '^-?[0-9.]+e'
      THEN to_jsonb(round(value::numeric, greatest(scale(value::numeric), 1)))
      ELSE value::jsonb END
  ```

  Every stored value is JSON text, so the conversion keeps it. `value::jsonb` alone would read a float
  the earlier version wrote in exponent form (`1000.0` as `1.0e3`) as an integer; the `CASE` keeps its
  fraction. A loaded value is unchanged: the JSON value, as before.

- Requires an `ash_rules` whose rule IR names are strings (lukegalea/ash_rules 7aa1f34d or later).
  `AshJudgments.Bridge.Rules.facts_and_snapshot/3` now returns its triples with the predicate as the
  question_id string, `{subject, "triage_urgent", true}`, where it returned the predicate as an existing
  atom. Pass the triples to `AshRules.Evaluator.evaluate/3` as they are. If your code matched on an atom
  predicate in those triples, match on the string. Build your bundle's fact schema with string names: each
  `fact_schema_entries/1` entry goes straight into `AshRules.Ir.Fact.new(entry.name, entry.type,
  missing: entry.missing, one_of: entry[:one_of])`, with no atom to declare first.
- `facts_and_snapshot/3` no longer raises `ArgumentError` for a predicate whose atom did not exist. The
  evaluator now refuses a predicate the bundle does not declare, and names it.

### Changes:

- The generated judge actions (`judge_<name>`, `judge_<name>_matrix`, `judge_<name>_signals`) take
  agent-run lineage from the action context (AST-198). When ash_agent runs one as an agent's tool, it
  puts the invocation under `context.ash_agent`; the ledger row now records its `invocation_id` and,
  for a run's tool-call key (`run:<run id>:<step seq>:<tool call id>`), the `run_id`, `step_id` and
  `tool_call_id`, where it recorded only an `invocation_id` argument before. The context comes first,
  then the argument (which a model chooses when an agent calls the action, so it no longer overrides
  the context), then what the host put in `context[:judgments]`. A malformed `ash_agent` context fails
  the action with `AshJudgments.Lineage.InvalidContext` before the model is called; with no context and
  no argument nothing is recorded. The new `AshJudgments.Lineage` is the one reader:
  `from_context/1` for a host's own action that records judgments, `take/1` for lineage that comes back
  string-keyed (a job's args), `keys/0`. `AshJudgments.Registry.Judge.with_invocation/2` is replaced by
  `with_lineage/1`, which returns `{:ok, ctx}` or the error.
- A profile can take its digest from a computed source (#49): `digest_source: {module, opts}` names
  a host module implementing the new `AshJudgments.Profile.DigestSource` behaviour, for a model whose
  runtime reports no digest (a hosted API, identified by a fingerprint of its answers).
  `Profile.Digest.fetch/1`, and so `Profile.warm/1`, call it in place of the listing endpoint and verify
  its result against `digest` as before. A source error, a raise or a malformed result is
  `DigestUnavailable`. `Profile.Digest.kind/1` says `:weights` or `:behavioural`. The ledger fragment
  gains a nullable `model_digest_kind` attribute (accepted by `:record`, in `record_hash` only when
  set): the recorder writes `:behavioural` for a profile with a source and leaves it out otherwise, so
  rows of other profiles are unchanged. A host ledger built on the fragment needs a migration for the
  nullable column.
- The generated `judge_<name>_signals` action no longer builds its judge action's name as an atom at
  runtime: the registry transformer hands it the name it generated the action with. The transformer's own
  compile-time action names carry the Iron Law 10 compile-time marker (AST-193).
- `AshJudgments.Explain.fact/3` takes `:observations` as a map from each observation id to its link (the record,
  `:unreadable` or `nil`), as well as a list. An observation the map marks `:unreadable` is an `:unreadable` gap that
  names nothing; before, a caller could only leave a withheld observation out of the list, where it read
  `:not_recorded`. A list reads as before.
- A band table is not proposed when most of what it admits as yes is false. λ̂ spends one
  error budget over all n items, so a question with few yeses could meet α with its
  admitted yeses mostly false. `Calibration.conformal_thresholds/2` now records what the
  table admits (`admitted_yes`, `admitted_yes_false`, `n_yes`), and
  `propose_band_table/3` and `verify/3` refuse a run whose upper confidence bound on the
  false share of its admitted yeses (`RiskControl.admitted_yes_risk_bound/3`, one-sided
  Clopper–Pearson) is above the family's `max_admitted_yes_risk` (`:admitted_yes_risk`),
  or whose yeses are below its `min_n_yes` (`:n_per_class_below_min`, `class: "yes"`).
  New `FamilyConfig` keys, with defaults: `max_admitted_yes_risk` 0.1,
  `admitted_yes_level` 0.05, `min_n_yes` derived from them (29). A run that earned λ̂
  but was recorded without the counts is refused (`reason: :counts_missing`): record it
  again. A conformal list with a gold that is not a boolean now earns no thresholds
  instead of raising.
- `AshJudgments.Banding.AutomatedShare` counts the live work it leaves unsettled. It takes a
  required `:judgment_resource` and reads the ledger's `:live` observations beside the live
  bandings: one no live banding names (refused by the table, never banded, or a failed call)
  is counted as `not_banded`, in the week it was recorded. Each share is now of the week's
  live answers (`answers`, which replaces `bandings`), so refused and unbanded work no longer
  drops out of the denominator. A family with runs and no live answers reads
  `"no live answers yet"`. The `AshJudgments.A2ui.Calibration` report shows the new column.
- A Choice question declared with a plain option list (`constraints of: [:a, :b]`) is judged.
  The judge built its wire question with the list on `of:`, which `AshAi.Evaluate.Choice`
  refuses (it takes an `Ash.Type.Enum` or `:atom` with `one_of`), so every call raised a
  `MatchError`. The list now stays off the wire question's constraints, as it already stays
  off the judge action's return constraints; the options ride the criteria.
- `AshJudgments.Explain.fact/3`: explains a materialised fact on the `ash_provenance` contract
  (fact, banding, decision evaluation, observations, atoms) from records the caller has read.
  The evaluation's `matched_rule_ids` are classified with `AshProvenance.MatchedRules`; a
  missing link is `:not_recorded`, an unreadable one `:unreadable`. Adds the `ash_provenance` dependency.
- Requires Elixir 1.20 or later.
- Moves to ash_a2ui 1.0: the removed `spec_version` option is dropped from the A2UI surfaces.
- `AshJudgments.Facts.Replay`: reads a facts resource's decisions back out of its AshEvents
  log at each write's `as_of` (`:materialise`, `:revise`, `:truncate`, `:supersede`) and
  replays them through the materialiser. Hosts had each carried a copy.
- `AshJudgments.Facts.Replay`: a replayed decision carries its admission grade under the
  materialiser's `grade` key, so a person-admitted fact is rebuilt at `:person`, not `:grant`.
- `Calibration.propose_band_table/3` and `Calibration.verify/3`: a family with no `low_band`
  renders no lower range, so its λ̂_low no longer refuses a run as `:thresholds_overlap`; the
  proposal is the two-range table (admit at or above λ̂, review below) and carries no
  `"threshold_low"`. With a `low_band` configured, overlapping thresholds are refused as before.
  A run that earned no upper threshold at the family's α (absent, or not a decimal in `[0, 1]`)
  is refused as `:threshold_missing`.

- `Calibration.conformal_thresholds/2` assembles a run's earned thresholds at the family's α,
  and records `"coverage"` beside them: the share of the run's items its table decides without
  review (`RiskControl.coverage/3`). `mix ash_judgments.calibrate` records it; the calibration
  fragment reads it back as the `:coverage` calculation, and the Calibration surface shows it.
- `AshJudgments.Banding.AutomatedShare`: a generic action implementation for the calibration-run
  resource that reports, per family and week, the live bandings admitted, sent to review and
  omitted. `AshJudgments.A2ui.Calibration` renders it as a report when given `:share_action`.
- `AshJudgments.A2ui.Facts` takes `:lineage`, a resource of lineage rows: each fact row then selects its fact, and
  the selected fact's lineage is listed under the table ("Where this fact came from"), one row per step of an
  `AshProvenance.Explanation` of its value and one per typed gap. The moduledoc gives the rows' contract
  (`fact_id`, `kind`, `what`, `summary`, `plan`, `by`, `at`, `from`).
- `AshJudgments.Explain.fact/3` names more of the chain:
  - the instrument that answered each observation, as a `:was_associated_with` step (the model the runtime
    reported, its digest's first eight hex characters, the runtime and the profile), or a `:not_recorded` gap
    when the observation records no instrument;
  - an observation that cites no atoms, as a `:not_recorded` gap ("no evidence recorded") where it gave no
    step before;
  - the document hash and parser version an observation records, in its step's summary;
  - with the new optional `:certification` link, whether the banding's band table is certified: a
    `:was_attributed_to` step, a `:not_recorded` gap when none is recorded, or an `:unreadable` gap. A caller
    that does not pass the link gets no certification hop.

  A host that asserted the exact steps of an explanation sees one more step per observation (its instrument),
  and a gap for an observation that cites no atoms.

## [0.3.3] (2026-10-31)

### Features:

- `AshJudgments.Acceptance` answers the decide and verdict stages of an `ash_acceptance` judge
  (`AshAcceptance.Judge.Decider` and `AshAcceptance.Judge.Verdicter`) with this package's instruments: a
  profile, over upstream `ash_ai` evaluate. A decision is an `AshAi.Evaluate.Choice` per candidate atom; a
  verdict is an `AshJudgments.Evaluate.Evidence` over the shortlist with the shortlist's ids as its
  `source_enum`, so a citation outside it is a cast failure, and `not_applicable` is `insufficient`. Optional:
  it compiles only when the host has `ash_acceptance`, which `AshJudgments.Availability` now lists.

- **Three-range band tables (S1-86).** An earned table can admit yes at
  or above its threshold, act on a confident no at or below a lower
  threshold, and send the scores between to review.
  `Calibration.RiskControl.threshold_low/2` is the quantile rule with the
  loss reversed (an error is a score at or below λ whose gold is yes),
  over the same n and α. The calibrate task records it as
  `"threshold_low"` in `conformal_thresholds` when earned, and the
  proposal carries it. The family's new `low_band` option
  (`Calibration.FamilyConfig`: `:admit_no`, `:omit`, or nil, the default)
  says what the lower range does; pass it to `ProposalDmn.render/2` as
  `:low_band`. `:admit_no`, a yes/no family's option, renders a rule that
  admits with `fact_value` `false` and gives the upper admit rule
  `fact_value` `true` (a boolean output, null on review), so a yes and a
  no are stored as the same type; `:omit` renders one that omits; both have the reason code `conformal_low_threshold_met`. A lower
  threshold at or above the upper one is refused by
  `propose_band_table/3`, `verify/3` and the renderer
  (`:thresholds_overlap`). Without a lower range the two-rule document is
  unchanged. The calibration fragment gains `:threshold_low`, shown on the
  band-tables surface.
- **The verdict screen shows what is judged (S1-87).** The banding
  fragment gains `:subject`, `:question_text`, `:lean`, `:judged_text` and
  `:judged_excerpt` (`AshJudgments.Banding.Review`), read as the actor.
  The judged text is the observation's sealed state, opened by the host's
  `AshJudgments.Banding.ReviewSource` (`config :ash_judgments,
  :review_source`); the lean reads the thresholds of the table version
  the banding recorded through the same module
  (`ProposalDmn.thresholds/1` parses them). The verdicts surface shows
  them, with the whole text in a detail, and asks for an `answer` (a
  Yes/No picker when declared as an atom with `one_of: [:yes, :no]`) and
  `why`.
- **Duplicate review items settle together (S1-87).**
  `HumanVerdict.FromBanding` settles, in one transaction, every banding
  in review with no verdict whose observations share subject, question
  hash and state digest with the banding's own, writing one verdict per
  observation. `HumanVerdict.AwaitingVerdict` is the `:awaiting_verdict`
  filter that lists one banding per subject, question and state.
- **The judgment surfaces (#19).** `AshJudgments.A2ui`: `Verdicts`,
  `BandTables`, `Certifications`, `Calibration` and `Facts`, macros a
  host binds in its web layer, behind the optional `ash_a2ui`
  dependency; `HumanVerdict.FromBanding` implements a banding's
  `:record_verdict`.
- **Optional agent-run lineage on the ledger (#20):** `run_id`,
  `step_id`, `tool_call_id`, `invocation_id` and `release_manifest`,
  nil by default, in `record_hash` only when set.

### What a host changes:

- Verdicts surface: declare `:record_verdict` with the arguments
  `record_id`, `answer` and `why` (they were `value` and `reason`), and
  `:awaiting_verdict` with `prepare {AshJudgments.HumanVerdict.AwaitingVerdict,
  verdict_resource: …, judgment_resource: …}`. Implement
  `AshJudgments.Banding.ReviewSource` and set `config :ash_judgments,
  :review_source`; without it rows show no text and the lean says the
  threshold is not known.
- Band tables: set `low_band` per family where a lower range is wanted,
  and pass `low_band: FamilyConfig.low_band(family)` wherever a proposal
  is rendered. The banding step must record the table's `fact_value`
  output whenever it is not null, `false` included: that is the
  confident no. A yes/no answer carries only a probability, so where a
  table has no `fact_value` output (the two-rule and `:omit` tables) the
  value of an admitted yes is still the host's to derive.
- No migrations: every new field is a calculation.

## [0.3.2] (2026-10-21)

### Bug Fixes:

- **The materialiser finds the current fact by scope (#13).** It looked
  the fact up by subject and predicate only and took the last row, on
  both fragments. An admission for one scope then revised, truncated or
  superseded another scope's fact (the revised row kept the other
  scope), was refused as `:kept_person_fact` because another scope held
  a person-grade fact, or returned `:unchanged` because another scope
  held the same value. The lookup now keys on `(subject, predicate,
  scope)`, comparing scopes by the same canonical hash the temporal
  fragment stores as `scope_hash`. An admission for a scope with no
  current fact creates one. Hosts change nothing; a temporal table whose
  rows were mis-scoped by the old lookup is rebuilt by replaying its
  admissions.
- **`Query.status/4` picks the strongest candidate (#10).** With several
  in-scope facts, the lowest-ranked decision won: a stale or expired fact
  beat an admitted one, and a grant-grade fact beat a person-grade one. A
  person-grade decision now decides first, then a grant-grade one, and an
  unknown reason only when no candidate decides.
- **The materialiser's default `effective_at` keeps microseconds (#11).**
  It was truncated to the second. Two admissions within one second then
  took the same instant, so the second replaced the first in place and
  the first kept no period in history; and a default admission landing
  before a period that opened earlier in the same second collided with it
  on the `WITHOUT OVERLAPS` identity.

### Features:

- **`AshJudgments.Facts.TemporalPrimaryKey`: a generated repair for a
  facts table without its primary key.** The fragment's key is
  `PRIMARY KEY (id, valid_at WITHOUT OVERLAPS)`. A table created by a
  hand-written migration can lack it while the snapshot records it, and
  the migration generator cannot add it: it changes a primary key only
  when the snapshot's key changes, and then drops `<table>_pkey` first.
  Hosts in that state add the module's `repair_up/2` and `repair_down/2`
  as an `ash_postgres` custom statement on their facts resource and run
  `mix ash.codegen`. Hosts whose facts table was generated need nothing.

## [0.3.1] (2026-10-18)

### Bug Fixes:

- **Compiles without `telemetry_metrics` (#6).**
  `AshJudgments.Telemetry.Metrics.definitions!/0` imported
  `Telemetry.Metrics`, which resolves at compile time, so a host without
  that optional dependency could not compile the package. The builders are
  now remote calls; `definitions/0` still returns
  `{:error, :telemetry_metrics_unavailable}` without the dependency. A new
  CI job (`scripts/no-optional-deps.sh`) compiles the package in a host
  that has none of its optional dependencies.
- **The facts changes declare `temporal_safe?/1` (#7).**
  `AshJudgments.Facts.Changes.DeriveSubject` and `DeriveScopeHash` derive
  their columns from the changeset's own inputs only, and now say so. Ash
  refused `:materialise` on a temporal facts host without
  `AshEvents.Events` (whose change wrapper declared safety on their
  behalf). Hosts can drop these two modules from
  `config :ash, :temporal_safe_modules`.

## [0.3.0]

### Features:

- **Temporal facts (AST-147/148).** `AshJudgments.Facts.TemporalFragment` —
  the facts contract with validity bookkeeping as a period: a revision
  splits the period at the admission's `effective_at` (`:revise`), an
  omission truncates it, uniqueness is a `WITHOUT OVERLAPS` exclusion on
  `(subject_type, subject_id, predicate, scope_hash)`, and a plain read is
  an as-of-now read. Supersession bookkeeping is deleted; the materialiser
  stays the sole writer and no normative moves.
- **The equivalence battery (AST-148).** `materialise(clear + replay) ≡
  materialise(live)` — periods included — and `Set.membership ↔
  Query.tri_state` (floor `:grant`), plus the six §4 temporal tests.
- **The materialiser's opt-in evidence assertion (Phase 4 C1).** A decision
  carrying `evidence_observation_id` (or a preloaded observation) is
  checked pre-transaction against the observation's recorded input hash; a
  mismatch raises `AshJudgments.Facts.Errors.EvidenceMismatch` and writes
  nothing. Absent references: the provable-only path is byte-identical.

### Deprecated:

- **`AshJudgments.Facts.Fragment`** — the legacy fragment is frozen: new
  hosts use `AshJudgments.Facts.TemporalFragment` (the README's "Replay
  your admissions" carries the migration story). Removal at 1.0, after one
  soak cycle on the temporal fragment; no behavior change on the legacy
  path until then.

### Documentation:

- README: "Replay your admissions" — the legacy→temporal migration story
  (the first host admission-ledger replay as the documented pattern;
  the C1 opt-in at cut-over; the C2 digest-periods pointer) and the
  `ash_events` fork-pin tracking note (upstream PR #104, issue #103).
