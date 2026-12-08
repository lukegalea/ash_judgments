<!--
SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>

SPDX-License-Identifier: LicenseRef-Individual-Use-1.0
-->

# The ash_rules bridge

System One is a fact producer, never an evaluator. The bridge reads the
**materialised facts table** (`config :ash_judgments, :facts`) — not the
ledger — and emits facts plus provenance for the direct evaluator, the
set evaluator and the ash_compliance guard path. The ledger joins only
as provenance display, via `fact.admission_id`.

Direction of dependency: `ash_judgments → ash_rules` (optional, behind
`Availability.ensure/1`), never the reverse — the set evaluator stays
generic over any `subject/predicate/value` fact resource.

## Fact-schema entries

`Bridge.Rules.fact_schema_entries/1` maps judged questions to
fact-schema ENTRIES. They are plain data, and building the
`AshRules.Ir.FactSchema` is the host bundle's job. IR fact names are
strings, so each entry goes straight into `AshRules.Ir.Fact.new/3`:

    AshRules.Ir.Fact.new(entry.name, entry.type,
      missing: entry.missing, one_of: entry[:one_of])

The fields:

- `name` — the question_id string (§3.1), one namespace with crisp
  fact-schema names;
- `type` — per answer kind: `:boolean` (Noul), `:string` (Choice,
  Evidence — the option vocabulary rides `:one_of`, as strings, and the
  verifier refuses a rule literal outside it), `:number` (Score);
- `missing: :unknown` — **escalate means omission**: an absent fact is
  unknown, never false (law 7). The materialiser enforces the write
  side (review writes nothing; omit supersedes); the schema entry
  declares the read side.

## The FactBuilder: facts_for/3

Reads the current facts for a subject across the wanted predicates and
returns:

    %{
      facts: [{subject, predicate, value}],
      provenance: %{predicate => %{status, admission_grade, admission_id,
                    subject_state_digest, fact_id, scope, value}},
      omissions: [predicate]
    }

Read-side states are honoured exactly as `AshJudgments.Query.status/4`
reads them: in scope, at or above the grade floor (Q19), fresh and
unexpired — both `:in` and `:out` yield triples; every `:unknown`
reason is an omission.

## The direct evaluator's input: facts_and_snapshot/3

Returns the `facts_for/3` triples, provenance and omissions plus the
snapshot hash. The triples are `{subject, predicate, value}` with the
predicate as the question_id string, the spelling ash_rules working
memory uses, so they go to `AshRules.Evaluator.evaluate/3` as they are.
No predicate name or value becomes an atom (law 10). A predicate the
bundle does not declare is refused by the evaluator, which names it.

## The snapshot hash: snapshot_hash/3

Pins the EXACT inputs a rules evaluation consumed, so `Bundle.content_hash/1`
(pins the rules) plus this hash (pins the facts) together pin a finding:

- a current fact contributes `{"predicate", "subject", "scope", "value",
  "admission_grade", "admission_id", "subject_state_digest"}`;
- an absent predicate contributes the explicit omission marker
  `{"predicate" => …, "no_current_fact" => true}` — a fact appearing
  later changes the hash.

SHA-256 over canonical JSON (RFC §4.3 discipline). Probabilities are
never in it — they live on observations reached via `admission_id`.

## Value encoding ([L]1)

Facts carry SCALAR JSON first — `true`, `"urgent"`, `80` — so the set
evaluator's data-layer filter and strict `values_equal?/2` hit scalar
probes directly. `AshJudgments.Facts.ScalarJson` stores the JSON value
in a `jsonb` column, and casts a filter literal to the same JSON value a
write stores, so the set evaluator's `value == ^probe` compares JSON with
JSON (issue #42). jsonb compares numbers numerically, so that filter is a
superset of strict equality and the evaluator re-verifies each candidate.
Wrapper maps only for genuinely composite values (extraction structs),
where the schema entry declares `:map`.

## Escalate-means-omission obligations

The materialiser (S1-53) enforces the write side; this ticket pins the
obligations as tests: `review` opens a task and materialises nothing;
`omit` supersedes so the predicate returns to `unknown` for every
consumer; the materialiser NEVER deletes stale or expired facts — those
are read-side states plus reassessment enqueue (`Query.assess/4`), and
only a superseding decision moves a fact.
