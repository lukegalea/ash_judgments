# AshJudgments

**The System One judgment substrate for Ash: declared questions, a provenance-carrying
ledger, and the bridges that turn recorded judgments into declarations.**

Every probabilistic judgment in the platform — about a clause in a document, an agent's
intended tool call, a candidate in a search — is the answer to a *declared, typed
question*, produced by a *replaceable instrument*, recorded as an *observation* with full
provenance, and turned into anything authoritative only by a *deterministic declaration*
(a DMN band table, an `ash_rules` bundle, an Ash action held by an actor with a grant).
Models observe; declarations decide.

## Why

A model answer that is not recorded is a rumour. A model answer that is recorded without
its instrument, its question, its state and its band is unauditable. And a probability
that reaches a decision directly — instead of through a versioned band table that a
person owns — is policy smuggled into code.

This package exists to make the boundary between *perception* and *authority*
structural, so it holds by construction rather than by care:

- questions are **declarations** in a DSL, typed by Ash types, content-hashed — the same
  `one_of` that validates an attribute is the option list of a Choice;
- answers are **observations** in a ledger the host owns, carrying the question hash, the
  model digest and runtime version, the band-table version and the region — so any verdict
  is reconstructible from identifiers and digests, never from re-running the model;
- thresholds are **policy data** in versioned DMN band tables, earned by calibration —
  never in config, never in this package;
- authority is exercised only by **actions** held by actors with grants.

The model is the replaceable part. The record — the declared question, the ledger row,
the band table — is the durable asset.

## How it fits

Transport is upstream [`ash_ai`](https://hex.pm/packages/ash_ai) (1.1 or later): its `evaluate`
action, its answer types (`AshAi.Evaluate.Answer` and friends), over
[`req_llm`](https://hex.pm/packages/req_llm)'s provider model. **This package builds no
HTTP client and no provider behaviour** — upstream deliberately owns the wire, and a
bespoke client is a seam we do not want to maintain. Upstream also owns the base answer
types (`Noul`, `Choice`, `Score`, and the multi-field `Judgments` container); this package adds two answer types on the same
`evaluate` path, `AshJudgments.Evaluate.Extraction` and `AshJudgments.Evaluate.Evidence`.

What upstream left out is what this package adds, one namespace per ticket:

| Neighbour | Role |
|---|---|
| `ash_ai` + `req_llm` | the call: evaluate, answer types, transport (upstream) — plus this package's `Evaluate.Extraction` (typed value + status + cited atom ids) and `Evaluate.Evidence` (the frozen §5.5 evidence outcome + cited atom ids) |
| **`ash_judgments`** | profiles, question registry, ledger, cache/replay/shadow, telemetry, calibration, the bridges |
| `ash_decisions` | the DMN band tables that turn a distribution into an admission |
| `ash_rules` | crisp rule evaluation over the facts the ledger admits |
| `ash_bpmn` | the process lane: judge callables as `ash:call` service tasks, the human review lane |
| `ash_compliance` | the evidence surface: model-derived artifacts with chain of custody |
| `ash_events` | record-don't-recompute: replay consumes recorded judgments, never re-runs them |

## What it looks like

The question registry DSL ships (`AshJudgments.Registry`; `docs/question-registry.md` is
the full topic). Questions are declarations on the subject resource:

```elixir
judgments do
  question :coverage_current do
    type AshJudgments.Evaluate.Evidence
    instructions "Does the certificate show coverage current on the review date?"
    family :invoice
    version 3
    profile :laya_local
    pii :minimised
    state_projection MyApp.Projections.CertificateText
    state_shape %{"text" => "string"}
    record :must
  end
end
```

What works today:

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
  and the digest module (`docs/instrument-profiles.md` is the full topic).
- `AshJudgments.ResidencyPolicy` — the tenant residency behaviour and its
  deny-by-silence default.
- **The question registry DSL** (`AshJudgments.Registry`) — declared, typed,
  versioned, content-hashed questions over any resource (law 4): options drawn
  from constraints, state projections with declared shapes, generated
  `judge_<name>` actions delegating to upstream `evaluate`, compile-time
  verifiers, and the version-bump lock (`docs/question-registry.md`).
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
  `Facts.TemporalFragment` (AST-147/148: RFC §7.4 with validity bookkeeping
  as a `valid_at` period, `WITHOUT OVERLAPS` uniqueness, supersession
  bookkeeping deleted, as-of reads) and the legacy `Facts.Fragment`
  (deprecated, frozen until 1.0) — whose `subject`/`predicate`/`value`
  attributes are the `AshRules.Evaluator.Set` resource contract; the
  materialiser (admissions and human verdicts keep facts in sync — human
  entries win, omitted writes no fact, idempotent, replay-equivalent);
  the materialiser's opt-in evidence assertion (Phase 4 C1): a decision
  carrying `evidence_observation_id` (or a preloaded observation) is
  checked pre-transaction against the observation's recorded input hash
  — a mismatch raises `Facts.Errors.EvidenceMismatch` and writes
  nothing; the derived tri-state/status reads (membership is derived,
  never stored; stale and expired read `unknown` and queue for
  reassessment); and the bounded `assess` selection with a priority seam
  for S1-56's retrieval.
- **The DMN bridge and bandings** (`AshJudgments.Bridge.Dmn`,
  `AshJudgments.Banding.Fragment`, `AshJudgments.Banding.CertificationFragment`)
  — flatten recorded answers into FEEL inputs (decimal strings, present
  markers), the frozen `admit | review | omit` band contract
  (empty matched_rule_ids is a refusal), and the §7.1/§8.2 records the
  host instantiates — recorded, never recomputed.
- **The ash_rules bridge** (`AshJudgments.Bridge.Rules`) — fact-schema
  entries with escalate-means-omission (`missing: :unknown`), the
  FactBuilder over the materialised facts table, and the fact-snapshot
  hash that pins a finding's inputs (`docs/bridge-ash-rules.md`).
- `AshJudgments.Explain` — where a materialised fact came from, on the
  [`ash_provenance`](https://github.com/lukegalea/ash_provenance) contract: fact, banding, decision
  evaluation, observations and atoms, built from records the caller already read, so the
  caller's actor and field policies decide what is visible. The evaluation's matched rules are
  classified (matched, no rule matched, `:failed`, `:not_recorded`); a link that is missing or
  unreadable is a typed gap.
- `AshJudgments.Availability` — the optional-dependency contract above.
- `Telemetry` (AST-90) — the event registry (`[:ash_judgments, ...]` with region,
  residency and disclosure data), handler-side OTel spans (`ai.disclosure` on
  sub-processor calls), `Telemetry.Metrics` definitions, and the production
  model-version capture; `docs/telemetry.md`.
- `Calibration` (AST-91) — the §8.1 run store and the per-family accumulation
  (host-instantiated fragments), per-kind metrics (ECE/Brier, per-class P/R,
  the extraction four), conformal thresholds (the λ̂ quantile rule), the
  n-threshold band-table PROPOSAL and the publish-time verifier; family config
  carries min-n and the TTL override; `docs/calibration.md`.
- `Bridge.Bpmn` (AST-94) — the BPMN `ash:call` seam: `bpmn_callable? true` generates
  `judge_<name>_signals` actions returning a string-keyed, scalar-valued map (the
  answer's scalars plus the judgment id) that an `ash:call` service task promotes
  onto a token; `docs/bridge-bpmn.md`.
- `Bridge.Evidence` (AST-95) — `artifact_attrs/3` spells a recorded judgment and its
  banding as an `EvidenceArtifact` create input (`:examine`, digest-forward collector,
  zone-located custody, no document text ever); the host writes it through its own
  domain; `docs/bridge-evidence.md`.
- `Exploration` — the explore tier: labelled ordering by observation
  (`Exploration.Ordering`), bounded exploratory questions (`Exploration.Run`),
  recurrence detection and question proposals (`Exploration.Recurrence`,
  `Exploration.ProposalFragment`). It never decides membership: the DMN bridge and the
  materialiser refuse exploratory observations (`ArgumentError` and `ExploratoryRefused`);
  `docs/exploration.md`.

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

## Replay your admissions

Since 0.2 the package ships **two facts fragments in parallel**. New hosts
land on the temporal one — `AshJudgments.Facts.TemporalFragment`
(AST-147/148): the same contract — the set-evaluator fields, `holds`,
`subject_state_digest`, `valid_until`, grades and provenance — with
*validity bookkeeping moved into a period*. A revision is a period split at
the admission's `effective_at`, an omission is a truncate; uniqueness is a
`WITHOUT OVERLAPS` exclusion on `(subject_type, subject_id, predicate,
scope_hash)`; and a plain read is an as-of-now read, so the supersession
bookkeeping (`superseded_by`, `:supersede`, `current?`) is deleted rather
than carried. The materialiser remains the sole writer, and no §7.2
normative moves: temporal is *how rows version*; the materialiser is *why
rows change*.

The legacy `AshJudgments.Facts.Fragment` stays available, frozen and
deprecated since 0.3 — removal at 1.0, after one soak cycle on the temporal
fragment. No behavior change is planned on the legacy path.

### Cutting a legacy table over

Facts are derived data — the admission ledger is the source of truth — so a
cut-over is never SQL translation. You **replay your admissions**: stand the
new temporal table up beside the old one, stream the recorded admissions in
`effective_at` order through the same materialiser, and archive the legacy
table (rename, never drop). The documented pattern is the
first-host cut-over (PR #13): the born-temporal host table
(`priv/repo/migrations/20261007144815_add_compliance_fact_host.exs`), the
replay module `AshEnterprise.ComplianceConfig.FactReplay` — `replay/2`
rebuilds the periods through `AshJudgments.Facts.Materialiser` and
`archive_legacy/1` renames the old table — and the
`mix ash_enterprise.compliance_config.replay_fact_admissions` task over the
recorded admission snapshot. The property the replay leans on is proven by
the package's equivalence battery: `materialise(clear + replay) ≡
materialise(live)`, periods included.

Two Phase-4 refinements ride along at cut-over:

- **C1 — the evidence assertion (opt-in).** A decision carrying
  `evidence_observation_id` (or a preloaded observation) is checked
  pre-transaction against the observation's recorded input hash; a mismatch
  raises `AshJudgments.Facts.Errors.EvidenceMismatch` and writes nothing.
  Hosts pass the reference from day one on the temporal table; absent
  references leave the provable-only path byte-identical.
- **C2 — digest periods (permissive).** The host's per-(subject, question)
  current-digest pointer MAY be kept as digest *periods* (`strategy
  :context`) — written same-transaction with subject changes — which
  unlocks as-of staleness: `digest_at(T, subject, question)` against the
  fact-period's recorded digest, inexpressible in the legacy pointer. A
  reference implementation exists in a downstream host (an
  `add_subject_digest_periods` migration); the RFC text lands at the next
  errata cycle.

## Installation

```elixir
def deps do
  [
    {:ash_judgments, github: "lukegalea/ash_judgments"}
  ]
end
```

The core (`ash`, `ash_ai`, `req_llm`, `spark`) comes with it. The concept bridges are
optional: add `ash_decisions`, `ash_rules`, `ash_bpmn`, `ash_compliance`, `ash_events` or
`opentelemetry_ash` and the matching bridge activates (`AshJudgments.Availability.report/0`
tells you what is active in a given VM and what each missing dep would unlock).

### The `ash_events` fork pin

The optional `ash_events` integration resolves to this repository's fork
branch `temporal-as-of-support-0.7` — the complete as-of stream (capture and
replay of a write's `as_of`, temporal-safe replay wrappers, chronological
replay; upstream issue #103, carried upstream by our PR #104). Hosts pin the
fork branch until upstream merges #104. Policy: any upstream drift on replay
ordering or wrapper safety re-opens the replay test — the suite's
replay-equivalence proofs — before a host bumps its pin.

## Development

Any PostgreSQL works. The suite reads the usual env vars (`DB_USER`, `DB_PASSWORD`,
`DB_HOST` falling back to `PGHOST`, `PGPORT`), creates and migrates its own
`ash_judgments_test` database on the fly, and runs DB tests under the `:db` tag —
`SKIP_DB=1 mix test` excludes them for runs without a database.

With an [ash_enterprise](https://github.com/lukegalea/ash_enterprise) checkout next to
this one, its devenv provides Postgres and the Elixir toolchain:

```bash
cd ../ash_enterprise && devenv shell -- \
  bash -c 'cd ../ash_judgments && mix test'
```

The dual contract test runs against a reachable instrument, on demand:

```bash
OLLAYA_BASE_URL=http://<host>:11435 OLLAYA_MODEL="laya:typed-decisions" \
  mix test --only instrument_contract
```

The house pre-commit gate is `mix precommit` (compile with warnings as errors, unlock
check, format, the iron-laws judge, tests, docs validation).

## Status

**Everything the package scoped now ships**: profiles, the registry, the ledger,
the facts/query surface, the cache, all four bridges, telemetry and calibration. The package contract, the
availability contract, the profile layer (AST-86), the question registry DSL (AST-87),
the judgment ledger (AST-88), the facts/query surface (S1-53: materialised facts,
tri-state/status/freshness reads, assess, materialisation), the execution modes (AST-89:
live/replay/shadow over the §4.4 cache key), and the bridges — ash_rules (AST-93), DMN
band tables (AST-92), BPMN judge callables (AST-94), evidence mapping (AST-95) — ship;
no namespace is a stub any more: every module ships its feature logic.

The Phase-4 temporal facts swap ships too: the temporal fragment
(AST-147/148) with its equivalence battery, and the materialiser's evidence
assertion (C1) — the legacy fragment is deprecated, removal at 1.0 (see
["Replay your admissions"](#replay-your-admissions)).

**Reversibility (thesis 6).** Tier 3 — first-party, accepted, not on hex; confined to its
own namespace and the host resources that include its fragments. The seam is upstream:
every model call goes through `AshAi.Actions.Evaluate` with a ReqLLM model spec the
profile resolver hands it, so there is no bespoke transport to unwind. The exit: delete
the package and the host resources that read it. Facts already admitted keep their values
and lose only their provenance link; predicates that depended on future admissions fall
back to `unknown` and the human lane — how they worked before this package existed.

## Licence

ash_judgments is source-available under the [Individual Use Licence 1.0](LICENSE). It is not open source.

- Anyone may read the source.
- An individual, acting for themselves, may use and modify it for personal study, evaluation, education or research.
- Any use by or for an organisation, including government and public bodies, needs a written licence. Ask at luke@ideaforge.org.
- Software that depends on ash_judgments (ash_enterprise does) is covered too.

Versions released before 2026-12-03 remain under the MIT licence they were released with.

The repository is REUSE-compliant: every source file carries its SPDX header, and everything else is annotated in [REUSE.toml](REUSE.toml).
