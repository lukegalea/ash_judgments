# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.SerialFilesGuardTest do
  @moduledoc """
  Stops new serial tests and node-global writes in async tests. A test file that is not
  `async: true` runs alone. The files serial today are the seed list below; it only shrinks. A new
  serial file must say, in a comment within 4 lines above `async: false`, which global resource
  forces it. The checks are `ScopedEnv.Guard`'s. Plain file reads, no database.
  """

  use ExUnit.Case, async: true

  @this_file "test/serial_files_guard_test.exs"

  # Serial test files today. Make one async, then delete its line.
  @serial_seed ~w(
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

  defp async?(path), do: path |> File.read!() |> ScopedEnv.Guard.async?()

  defp test_files do
    for path <- Path.wildcard("test/**/*_test.exs"), path != @this_file, do: path
  end

  defp serial_files, do: Enum.reject(test_files(), &async?/1)

  test "a serial test file is on the seed list or names the global resource that forces it" do
    undocumented =
      serial_files()
      |> ScopedEnv.Guard.undocumented_serial()
      |> Enum.map(&(&1 |> String.split(":", parts: 2) |> hd()))

    offences =
      for path <- serial_files(),
          path not in @serial_seed,
          not (File.read!(path) =~ "async: false" and path not in undocumented) do
        "#{path}: not `async: true`. Make it async, or write `async: false` with a comment " <>
          "within 4 lines above it naming the global resource"
      end

    assert offences == []
  end

  test "every serial seed entry is still a serial test file, so the list only shrinks" do
    offences =
      for path <- @serial_seed,
          reason = stale(path),
          do: "#{path}: #{reason}; delete it from the seed list"

    assert offences == []
  end

  test "an async test file writes no node-global state" do
    assert ScopedEnv.Guard.global_writes(test_files()) == []
  end

  defp stale(path) do
    cond do
      not File.exists?(path) -> "gone"
      async?(path) -> "now async"
      true -> nil
    end
  end
end
