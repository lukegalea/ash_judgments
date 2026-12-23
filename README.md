# AshJudgments

<!-- package-card:overview:start -->

Ask a model a declared, typed question, record the answer with its provenance, and let a decision table or a person decide what it counts for.

- **Status:** early. 0.x and git only. Source-available, not open source: see the licence below.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a typed, calibrated judgment. It records what a model observed. It never decides.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

Declare the question on the resource it is about. The answer type is closed, so the model cannot invent an option:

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

The answer then takes three steps, and the model is involved in only the first:

1. **Observe.** The model answers. The answer is written to your ledger with the question's hash, the model's digest and
   the input it saw.
2. **Admit.** A decision table reads the answer and says `admit`, `review` or `omit`. Its thresholds were earned by
   comparing past answers with people's verdicts.
3. **Decide.** Rules, processes and filters read admitted facts, as they read any other fact.

## Why not just call the model

An answer that is not recorded cannot be checked later. An answer recorded without its question, its model and its
threshold cannot be explained. And a probability compared with a number in the code is a policy that nobody approved.

Here the model is the replaceable part. The question, the ledger row and the band table are what you keep, and they are
worth having even when a person reviews every answer. They are also what lets a question move towards a plain rule once
its answers have become predictable.

## Installation

```elixir
def deps do
  [
    {:ash_judgments, github: "lukegalea/ash_judgments"}
  ]
end
```

The integrations in the next section marked optional switch on when you add their package.
`AshJudgments.Availability.report/0` says which are active and what each missing one would unlock.

Replaying a write's `as_of` needs our fork of `ash_events`, on its `main-no-rollback` branch, until that support is
upstream.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_ai` | The model call itself. This package ships no HTTP client and no provider. | required dependency | [code](lib/ash_judgments/registry/judge.ex) |
| `ash_provenance` | "Where did this fact come from?", answered from the record. | required dependency | [code](lib/ash_judgments/explain.ex) |
| `ash_decisions` | Band tables: which answers to admit, send to a person or leave out. | optional dependency | [code](lib/ash_judgments/bridge/dmn.ex) |
| `ash_rules` | Rules, filters and standing queries over admitted facts. | optional dependency | [code](lib/ash_judgments/bridge/rules.ex) |
| `ash_bpmn` | A process step that asks a question and routes on the answer. | optional dependency | [code](lib/ash_judgments/bridge/bpmn.ex) |
| `ash_compliance` | A recorded judgment kept as control evidence. | optional dependency | [code](lib/ash_judgments/bridge/evidence.ex) |
| `ash_events` | Replay from the recorded answers, never by asking the model again. | optional dependency | [code](lib/ash_judgments/facts/replay.ex) |
| `ash_a2ui` | Five ready screens for reviewing and certifying judgments. | optional dependency | [code](lib/ash_judgments/a2ui.ex) |
| `ash_acceptance` | Acceptance criteria judged by the same instruments. | optional dependency | [code](lib/ash_judgments/acceptance.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`judgments do … end`](lib/ash_judgments/registry/dsl.ex) | DSL: questions declared on a resource |
| [Ledger, verdict, fact, banding and calibration fragments](lib/ash_judgments/ledger/fragment.ex) | resource fragments the host builds on |
| [Verdicts, band tables, certifications, calibration, facts](lib/ash_judgments/a2ui.ex) | A2UI screens |
| [`mix ash_judgments.calibrate`](lib/mix/tasks/ash_judgments.calibrate.ex) | mix task |
| [`mix ash_judgments.shadow`](lib/mix/tasks/ash_judgments.shadow.ex) | mix task: try a new model beside the live one |
| [`mix ash_judgments.judgments.lock`](lib/mix/tasks/ash_judgments.judgments.lock.ex) | mix task: a changed question needs a new version |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

- [Read an uncertain judgment](https://github.com/lukegalea/ash_enterprise/blob/main/docs/journeys/en/read_an_uncertain_judgment.md)

A worked example that CI runs: [`test/bridge_dmn_test.exs`](test/bridge_dmn_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- It never calls a model inside a policy check, a FEEL expression, a rule or a projector.
- It holds no thresholds. They live in versioned decision tables that a person certifies.
- It never decides. Turning an answer into a fact is an action, done by a person or by a principal holding a grant.
- It needs a model runtime that you run or choose; it does not ship one.
- The older facts fragment is deprecated and goes at 1.0. New hosts use the temporal one.

<!-- package-card:limits:end -->

## Guides

- [Question registry](docs/question-registry.md): declaring, versioning and locking questions.
- [Instrument profiles](docs/instrument-profiles.md): which model, where it runs, and pinning it.
- [Execution modes](docs/execution-modes.md): live, replay and shadow.
- [Calibration](docs/calibration.md): earning a threshold.
- Bridges to [decision tables](docs/bridge-dmn.md), [rules](docs/bridge-ash-rules.md),
  [processes](docs/bridge-bpmn.md) and [evidence](docs/bridge-evidence.md).
- [Exploration](docs/exploration.md): trying a question before you declare it.
- [Replay your admissions](docs/replay-admissions.md): moving to the temporal facts table.
- [Telemetry](docs/telemetry.md) and the [full reference](docs/reference.md).
- [Lesson 22 of the tutorial](https://github.com/lukegalea/ash_enterprise/blob/main/tutorial/22_judgments.livemd):
  judgments in a running application.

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

## Licence

ash_judgments is source-available under the [Individual Use Licence 1.0](LICENSE). It is not open source.

- Anyone may read the source.
- An individual, acting for themselves, may use and modify it for personal study, evaluation, education or research.
- Any use by or for an organisation, including government and public bodies, needs a written licence. Ask at luke@ideaforge.org.
- Software that depends on ash_judgments (ash_enterprise does) is covered too.

Versions released before 2026-12-03 remain under the MIT licence they were released with.

The repository is REUSE-compliant: every source file carries its SPDX header, and everything else is annotated in [REUSE.toml](REUSE.toml).
