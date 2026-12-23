<!--
SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>

SPDX-License-Identifier: LicenseRef-Individual-Use-1.0
-->

# Reference: what the package holds

The [README](../README.md) is the short version. This page lists every part.

## Profiles, availability and the test app

- **Instrument profiles** (`AshJudgments.Profile`) — host-declared, model-agnostic
  profiles over four separable concerns: identity (model id + sha256 digest pin),
  runtime/transport (a ReqLLM model spec for upstream `evaluate`), residency class
  (`in_cluster | sub_processor`, guarded against the stack's region), and replacement
  (swappable config data). Pinning fails loud on floating aliases; the tenant opt-out is
  a host-implemented `ResidencyPolicy` enforced next to the client in the action path;
  `Profile.warm/1` verifies the pin against the runtime's model-listing endpoint at boot;
  two-host routing is a config map with fail-loud semantics.

  ```elixir
  config :ash_judgments,
    region: :ca,
    profiles: [
      [
        name: :laya_local,
        model: "laya:typed-decisions",
        base_url: {:system, "OLLAYA_BASE_URL"},
        api_key: {:system, "OLLAYA_API_KEY", "local"},
        residency: :in_cluster,
        region: :ca,
        digest: {:system, "OLLAYA_LAYA_DIGEST"},
        pin: :required
      ]
    ]
  ```

- **`AshJudgments.Availability`** — every optional integration (the bridges, events,
  telemetry) is gated behind `Code.ensure_loaded?/1`. A missing dependency degrades to a
  structured error that names the dep, and never crashes:

  ```elixir
  AshJudgments.Bridge.Rules.available?()
  #=> {:error, {:missing_dependency, :ash_rules}}
  ```

- **A test support app** — a real Ash domain on a real PostgreSQL (synthetic resources
  only), plus a ReqLLM fixture helper so the plumbing is testable with no model on the
  path.

## What ships

- `AshJudgments` — the package contract (see the moduledoc).
- `AshJudgments.Profile` — profiles, pinning, region guard, residency policy, warm-up,
  and the digest module (`instrument-profiles.md` is the full topic).
- `AshJudgments.ResidencyPolicy` — the tenant residency behaviour and its
  deny-by-silence default.
- **The question registry DSL** (`AshJudgments.Registry`) — declared, typed,
  versioned, content-hashed questions over any resource (law 4): options drawn
  from constraints, state projections with declared shapes, generated
  `judge_<name>` actions delegating to upstream `evaluate`, compile-time
  verifiers, and the version-bump lock (`question-registry.md`).
- **The judgment ledger** (`AshJudgments.Ledger`) — `Ledger.Fragment` and
  `HumanVerdict.Fragment`: the observation and human-verdict records the HOST
  defines on its own platform base (so the host's AshEvents audit, tenancy and
  policies apply). Replay-safe by construction: the `:record` create accepts
  the answer as input and its changes compute only pure derived fields —
  replay rebuilds rows and never re-runs a model (law 2). The registry's
  judge actions record through it: `record: :must` fails closed,
  `:best_effort` returns the answer and emits
  `[:ash_judgments, :record, :failed]`.
- **The facts surface and query reads** (`AshJudgments.Facts`,
  `AshJudgments.Query`) — the facts fragments in parallel: the temporal
  `Facts.TemporalFragment` (with validity bookkeeping
  as a `valid_at` period, `WITHOUT OVERLAPS` uniqueness, supersession
  bookkeeping deleted, as-of reads) and the legacy `Facts.Fragment`
  (deprecated, frozen until 1.0) — whose `subject`/`predicate`/`value`
  attributes are the `AshRules.Evaluator.Set` resource contract; the
  materialiser (admissions and human verdicts keep facts in sync — human
  entries win, omitted writes no fact, idempotent, replay-equivalent);
  the materialiser's opt-in evidence assertion: a decision
  carrying `evidence_observation_id` (or a preloaded observation) is
  checked pre-transaction against the observation's recorded input hash
  — a mismatch raises `Facts.Errors.EvidenceMismatch` and writes
  nothing; the derived tri-state/status reads (membership is derived,
  never stored; stale and expired read `unknown` and queue for
  reassessment); and the bounded `assess` selection with a priority seam
  for retrieval.
- **The DMN bridge and bandings** (`AshJudgments.Bridge.Dmn`,
  `AshJudgments.Banding.Fragment`, `AshJudgments.Banding.CertificationFragment`)
  — flatten recorded answers into FEEL inputs (decimal strings, present
  markers), the frozen `admit | review | omit` band contract
  (empty matched_rule_ids is a refusal), and the §7.1/§8.2 records the
  host instantiates — recorded, never recomputed.
- **The ash_rules bridge** (`AshJudgments.Bridge.Rules`) — fact-schema
  entries with escalate-means-omission (`missing: :unknown`), the
  FactBuilder over the materialised facts table, and the fact-snapshot
  hash that pins a finding's inputs (`bridge-ash-rules.md`).
- `AshJudgments.Explain` — where a materialised fact came from, on the
  [`ash_provenance`](https://github.com/lukegalea/ash_provenance) contract: fact, banding, decision
  evaluation, observations and atoms, built from records the caller already read, so the
  caller's actor and field policies decide what is visible. The evaluation's matched rules are
  classified (matched, no rule matched, `:failed`, `:not_recorded`); a link that is missing or
  unreadable is a typed gap.
- `AshJudgments.Availability` — the optional-dependency contract above.
- `Telemetry` — the event registry (`[:ash_judgments, ...]` with region,
  residency and disclosure data), handler-side OTel spans (`ai.disclosure` on
  sub-processor calls), `Telemetry.Metrics` definitions, and the production
  model-version capture; `telemetry.md`.
- `Calibration` — the §8.1 run store and the per-family accumulation
  (host-instantiated fragments), per-kind metrics (ECE/Brier, per-class P/R,
  the extraction four), conformal thresholds (the λ̂ quantile rule), the
  n-threshold band-table PROPOSAL and the publish-time verifier; family config
  carries min-n and the TTL override; `calibration.md`.
- `Bridge.Bpmn` — the BPMN `ash:call` seam: `bpmn_callable? true` generates
  `judge_<name>_signals` actions returning a string-keyed, scalar-valued map (the
  answer's scalars plus the judgment id) that an `ash:call` service task promotes
  onto a token; `bridge-bpmn.md`.
- `Bridge.Evidence` — `artifact_attrs/3` spells a recorded judgment and its
  banding as an `EvidenceArtifact` create input (`:examine`, digest-forward collector,
  zone-located custody, no document text ever); the host writes it through its own
  domain; `bridge-evidence.md`.
- `Exploration` — the explore tier: labelled ordering by observation
  (`Exploration.Ordering`), bounded exploratory questions (`Exploration.Run`),
  recurrence detection and question proposals (`Exploration.Recurrence`,
  `Exploration.ProposalFragment`). It never decides membership: the DMN bridge and the
  materialiser refuse exploratory observations (`ArgumentError` and `ExploratoryRefused`);
  `exploration.md`.

## What it never does

- **It never calls a model inside checks, FEEL, rules or projectors.** A guard path reads
  the ledger; a FEEL expression sees a flattened input; a projector replays a recording.
  Nondeterminism never enters a transaction, an evaluation timeout, or a rebuild.
- **It never holds thresholds in config.** Bands are versioned DMN tables, earned by
  calibration, owned by people who do not deploy. A threshold in a config file is policy
  nobody can audit or version.
- **It never stores policy.** The package records observations and proposes band tables;
  it does not decide what is allowed. Admission is an authorized action on a host
  resource; auto-admission is a named system actor holding an explicit, revocable grant.
- It ships no HTTP client or provider behaviour — upstream `ash_ai` and `req_llm` own the
  wire. Its own answer types (`Evaluate.Extraction`, `Evaluate.Evidence`) ride upstream's
  `evaluate` action.

## Leaving it

The seam is upstream:
every model call goes through `AshAi.Actions.Evaluate` with a ReqLLM model spec the
profile resolver hands it, so there is no bespoke transport to unwind. The exit: delete
the package and the host resources that read it. Facts already admitted keep their values
and lose only their provenance link; predicates that depended on future admissions fall
back to `unknown` and the human lane — how they worked before this package existed.
