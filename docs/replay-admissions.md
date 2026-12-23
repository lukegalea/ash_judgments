<!--
SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>

SPDX-License-Identifier: LicenseRef-Individual-Use-1.0
-->

# Replay your admissions

Since 0.2 the package ships **two facts fragments in parallel**. New hosts
land on the temporal one — `AshJudgments.Facts.TemporalFragment`: the same contract — the set-evaluator fields, `holds`,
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

## Cutting a legacy table over

Facts are derived data — the admission ledger is the source of truth — so a
cut-over is never SQL translation. You **replay your admissions**: stand the
new temporal table up beside the old one, stream the recorded admissions in
`effective_at` order through the same materialiser, and archive the legacy
table (rename, never drop). `AshJudgments.Facts.Replay` is the package's half. The host supplies the new
table's migration, a task that streams its recorded admissions through
`AshJudgments.Facts.Materialiser`, and the rename of the old table. The property the replay leans on is proven by
the package's equivalence battery: `materialise(clear + replay) ≡
materialise(live)`, periods included.

Two refinements come with the cut-over:

- **The evidence assertion (opt-in).** A decision carrying
  `evidence_observation_id` (or a preloaded observation) is checked
  pre-transaction against the observation's recorded input hash; a mismatch
  raises `AshJudgments.Facts.Errors.EvidenceMismatch` and writes nothing.
  Hosts pass the reference from day one on the temporal table; absent
  references leave the provable-only path byte-identical.
- **Digest periods (permissive).** The host's per-(subject, question)
  current-digest pointer MAY be kept as digest *periods* (`strategy
  :context`) — written same-transaction with subject changes — which
  unlocks as-of staleness: `digest_at(T, subject, question)` against the
  fact-period's recorded digest, inexpressible in the legacy pointer.
