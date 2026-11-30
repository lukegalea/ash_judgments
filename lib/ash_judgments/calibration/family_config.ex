# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: MIT

defmodule AshJudgments.Calibration.FamilyConfig do
  @moduledoc """
  The per-family policy data (law 5: thresholds are policy data, EARNED
  by calibration) — minimum n, per-class minimum, the target risk α,
  the bound on the admitted yeses and the floor on yeses, the max run
  age and the family's TTL override — read from host
  config, with package defaults:

      config :ash_judgments, :families, %{
        clinic_triage: %{min_n: 200, min_n_per_class: 40, ttl: 900}
      }

  Keys are family atoms (the registry questions' `family`). The values:

  - `min_n` — a band table may not be PROPOSED for the family below it
    (SYNTHESIS §2.2). Default: the design's e=0 row of the min-n table
    at α = 0.016 — 62 (`RiskControl.min_calibration_n/2`).
  - `min_n_per_class` — the per-class floor for choice families; `nil`
    (no floor) by default.
  - `max_admitted_yes_risk` — the most the false admits may be as a share
    of the yeses a table admits, read as an upper confidence bound
    (`RiskControl.admitted_yes_risk_bound/3`), not a point estimate.
    Default 0.1: at most one admitted yes in ten may be false. A run
    whose bound exceeds it proposes no table (`:admitted_yes_risk`). The
    λ̂ rule spends one error budget over all n items, so without this a
    question with few yeses can meet α while most of its admitted yeses
    are false. 1.0 turns the bound off.
  - `admitted_yes_level` — the confidence level of that bound: the
    chance the true share exceeds it. Default 0.05, the audit alarm's
    level.
  - `min_n_yes` — the floor on the run's yeses (gold `true` in the
    conformal pairs), refused as `:n_per_class_below_min` before the
    bound is read. Default: the fewest admitted yeses that could meet
    `max_admitted_yes_risk` at `admitted_yes_level` with no false admit
    (`RiskControl.min_admitted_yes/2`, 29 at the defaults), so with the
    defaults it never refuses a run the bound would accept; it names the
    cheaper reason first. Derived from the family's own bound and level
    when only those are set. 0 is no floor.
  - `alpha` — the target risk budget. Default 0.016 (error ≤ 2% at
    planning coverage ≥ 80%).
  - `max_age_days` — a run older than this does not certify a publish.
    Default 90.
  - `ttl` — the family's CACHE TTL override in seconds (the AST-89
    deferral): when set it overrides the questions' per-question `ttl`,
    which is how an operations family tunes freshness without touching
    the locked question declarations. `nil` (default) = the question's
    ttl governs.
  - `low_band` — what the lower range of an earned band table does when
    the run also earned a lower threshold (`RiskControl.threshold_low/2`):
    `:admit_no` admits the confident no (the fact's value is `false`,
    and the table admits a yes as `true`: it is a yes/no family's
    option), `:omit` drops it (no fact is written). `nil` (default) renders no
    lower range: everything below the upper threshold goes to review, as
    a two-range table. Any other value raises when the config is read.

  Everything is data: the verifier, the proposal trigger and the cache
  read these values — changing them is host configuration, never code.
  """

  @moduledoc since: "0.1.0"

  @default_alpha 0.016

  @default_admitted_yes_risk 0.1
  @default_admitted_yes_level 0.05

  @defaults %{
    min_n: AshJudgments.Calibration.RiskControl.min_calibration_n(0, @default_alpha),
    min_n_per_class: nil,
    alpha: @default_alpha,
    max_admitted_yes_risk: @default_admitted_yes_risk,
    admitted_yes_level: @default_admitted_yes_level,
    max_age_days: 90,
    ttl: nil,
    low_band: nil
  }

  @low_bands [nil, :admit_no, :omit]

  @doc "The family's config, defaults merged under the host's overrides. Unknown families get the defaults."
  @spec fetch(atom() | String.t()) :: map()
  def fetch(family) do
    families = Application.get_env(:ash_judgments, :families, %{})

    overrides =
      families
      |> Enum.find(fn {name, _} -> config_name(name) == config_name(family) end)
      |> case do
        {_name, overrides} when is_map(overrides) -> overrides
        _ -> %{}
      end

    @defaults
    |> Map.merge(normalize(overrides))
    |> validate!(family)
    |> put_min_n_yes()
  end

  @doc "The family's low band: `:admit_no`, `:omit` or nil (no lower range)."
  @spec low_band(atom() | String.t()) :: :admit_no | :omit | nil
  def low_band(family), do: fetch(family).low_band

  @doc "The family's TTL override in seconds, or nil (the question's ttl governs)."
  @spec ttl(atom() | String.t()) :: pos_integer() | nil
  def ttl(family), do: fetch(family).ttl

  @doc "The family's target risk α."
  @spec alpha(atom() | String.t()) :: float()
  def alpha(family), do: fetch(family).alpha

  @doc "The family's minimum n (the proposal trigger's threshold)."
  @spec min_n(atom() | String.t()) :: pos_integer()
  def min_n(family), do: fetch(family).min_n

  defp config_name(name) when is_atom(name), do: Atom.to_string(name)
  defp config_name(name) when is_binary(name), do: name

  defp validate!(%{low_band: low_band} = config, family) do
    unless low_band in @low_bands do
      raise ArgumentError,
            "the :low_band of family #{inspect(family)} must be :admit_no, :omit or nil " <>
              "(got: #{inspect(low_band)})"
    end

    validate_admitted_yes!(config, family)
  end

  defp validate_admitted_yes!(config, family) do
    risk = config.max_admitted_yes_risk
    level = config.admitted_yes_level
    min_n_yes = Map.get(config, :min_n_yes)

    unless is_number(risk) and risk > 0 and risk <= 1 do
      raise ArgumentError,
            "the :max_admitted_yes_risk of family #{inspect(family)} must be a number " <>
              "in (0, 1] (got: #{inspect(risk)})"
    end

    unless is_number(level) and level > 0 and level < 1 do
      raise ArgumentError,
            "the :admitted_yes_level of family #{inspect(family)} must be a number " <>
              "in (0, 1) (got: #{inspect(level)})"
    end

    unless is_nil(min_n_yes) or (is_integer(min_n_yes) and min_n_yes >= 0) do
      raise ArgumentError,
            "the :min_n_yes of family #{inspect(family)} must be a non-negative integer " <>
              "(got: #{inspect(min_n_yes)})"
    end

    config
  end

  # The floor follows the family's own bound and level unless set.
  defp put_min_n_yes(%{min_n_yes: min_n_yes} = config) when is_integer(min_n_yes), do: config

  defp put_min_n_yes(config) do
    Map.put(
      config,
      :min_n_yes,
      AshJudgments.Calibration.RiskControl.min_admitted_yes(
        config.max_admitted_yes_risk,
        config.admitted_yes_level
      )
    )
  end

  defp normalize(overrides) do
    Map.new(overrides, fn {k, v} -> {k, v} end)
  end
end
