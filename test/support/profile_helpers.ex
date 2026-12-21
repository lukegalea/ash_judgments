# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Test.ProfileHelpers do
  @moduledoc """
  Shared builders for the profile tests: two canonical profiles (one local
  in-cluster, one hosted sub-processor — synthetic ids only) and the
  per-test setup the resolution guards read (Application env, environment
  variables), through `ScopedEnv.Test`.
  """

  import ExUnit.Callbacks

  @doc "A local, in-cluster profile. Keyword overrides merge."
  def local_profile(overrides \\ []) do
    AshJudgments.Profile.new!(
      Keyword.merge(
        [
          name: :local,
          model: "winnow:e4b",
          base_url: {:system, "OLLAYA_BASE_URL"},
          api_key: {:system, "OLLAYA_API_KEY", "local"},
          residency: :in_cluster,
          region: :ca
        ],
        overrides
      )
    )
  end

  @doc "A hosted, sub-processor profile (the class the tenant opt-out governs)."
  def hosted_profile(overrides \\ []) do
    AshJudgments.Profile.new!(
      Keyword.merge(
        [
          name: :hosted,
          model: "jev-1.13.0",
          api_key: {:system, "TYPESAFE_API_KEY"},
          residency: :sub_processor,
          region: :ca
        ],
        overrides
      )
    )
  end

  @doc """
  Setup: a clean, known stack — region declared, no routes, default policy —
  for this test's process tree only (`ScopedEnv.Test`), so it needs no restore.
  """
  def configure_stack(_context) do
    # The profile REGISTRY (:profiles, from config/test.exs) is left alone:
    # the judge tests resolve :test_local through it. Only the resolution
    # GUARDS get a clean slate.
    ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)

    Enum.each(
      [:model_routes, :residency_policy, :test_residency_decisions],
      &ScopedEnv.Test.delete_env(:ash_judgments, &1)
    )

    :ok
  end

  @doc """
  Sets one `:ash_judgments` Application env key for this test's process tree
  (`ScopedEnv.Test.put_env/3`). Other tests, and processes outside the tree,
  keep reading the global value, so nothing needs restoring.
  """
  def put_stack_env(key, value), do: ScopedEnv.Test.put_env(:ash_judgments, key, value)

  @doc """
  Sets environment variables for this test's process tree
  (`ScopedEnv.Test.put_os_env/2`). A variable the operator exported
  (OLLAYA_BASE_URL for the contract suite) is untouched for everyone else.
  """
  def put_test_env(vars) do
    Enum.each(vars, fn {var, value} -> ScopedEnv.Test.put_os_env(var, value) end)
  end
end
