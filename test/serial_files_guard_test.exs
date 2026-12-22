# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.SerialFilesGuardTest do
  # The checks are ScopedEnv.Guard.Case's (plain file reads, no database). Every list only
  # shrinks: make a file async, or move its write to ScopedEnv.Test, then delete its line.
  use ScopedEnv.Guard.Case,
    # Serial test files when the guard went in.
    serial_seed: ~w(
      test/a2ui_facts_lineage_test.exs
      test/a2ui_test.exs
      test/acceptance_ledger_test.exs
      test/acceptance_test.exs
      test/availability_off_test.exs
      test/availability_test.exs
      test/bpmn_bridge_test.exs
      test/bridge_dmn_test.exs
      test/bridge_evidence_test.exs
      test/bridge_rules_test.exs
      test/cache_test.exs
      test/calibrate_task_test.exs
      test/calibration_splits_test.exs
      test/calibration_test.exs
      test/evidence_test.exs
      test/explain_replay_test.exs
      test/exploration_test.exs
      test/extraction_test.exs
      test/fact_values_jsonb_test.exs
      test/facts_evidence_test.exs
      test/facts_replay_test.exs
      test/facts_scope_test.exs
      test/facts_temporal_primary_key_test.exs
      test/facts_temporal_safety_test.exs
      test/facts_temporal_test.exs
      test/facts_test.exs
      test/instrument_contract_test.exs
      test/ledger_test.exs
      test/registry_test.exs
      test/telemetry_test.exs
    )
end
