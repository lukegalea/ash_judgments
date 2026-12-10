# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Calibration do
  @moduledoc """
  Calibration (ticket AST-91, CORE-CALIB): the store, the metrics, the
  band-table PROPOSAL and the publish-time verifier.

  **Law 5: thresholds are policy data, earned by calibration.** Bands
  live in versioned DMN tables; a band table may not be PROPOSED for a
  family whose live accumulation (`Calibration.SampleFragment`) is
  below the family's `min_n` (`Calibration.FamilyConfig`); nothing is
  ever auto-certified — a person certifies through
  `Banding.CertificationFragment`, and publication stays ash_decisions'
  lifecycle (ADR 0041).

  ## The pieces

  - `Calibration.Fragment` — the §8.1 `CalibrationRun` record
    (host-instantiated): run key, sample sizes, the metrics object
    (decimal strings), conformal thresholds, provenance, and the
    RECORDED proposal. Append-only; `:record` accepts every field as
    input and computes only the pure `record_hash` (law 2).
  - `Calibration.SampleFragment` — the per-family accumulation: one
    append-only row per labelled pair; n is the slot's count.
  - `Calibration.Metrics` — per-answer-kind metrics as pure functions,
    emitting the §8.1 decimal-string shape; extraction families use the
    [L]6 vocabulary (exact_match / fabricated_citation /
    false_abstention / trap_wrong).
  - `Calibration.RiskControl` — the conformal-risk-control arithmetic
    (min-n table, tolerable errors, the λ̂ quantile rule, the audit
    alarm), interoperable with clinic-demo's reference implementation.
  - `Calibration.FamilyConfig` — min_n, min_n_per_class, alpha, the
    bound on the admitted yeses (`max_admitted_yes_risk`,
    `admitted_yes_level`, `min_n_yes`), max_age_days and the family TTL
    override (the AST-89 deferral), as host config.
  - `propose_band_table/3` — the n-threshold trigger: reads a run
    against the family config and returns the proposed band table as
    data, or structured findings. A refusal never writes.
  - `Calibration.PublishVerifier.verify/4` — the publish-time check a
    host runs next to ash_decisions' overlap/completeness verifiers:
    certified by a person + a compliant run + model/region/age matched.

  ## Consumers

  - **S1-62** (approval loop): the accumulation counts are the samples'
    slot counts; `propose_band_table/3` emits the proposal artefact for
    the review queue; certification + activation are people's acts.
  - **S1-25** (the calibration-run harness): loads label rows, runs the
    judge in `:live`/`:shadow` or reads recorded rows, computes through
    `Metrics`, records through the fragment, and hands the proposal to
    `propose_band_table/3`. The clinic-demo `RiskControl` module is the
    reference for the shared arithmetic — same formulas, same worked
    examples, asserted in the golden tests.
  """

  @moduledoc since: "0.1.0"

  alias AshJudgments.Calibration.{FamilyConfig, RiskControl, Splits}

  @band_tag_prefix "judgments:family:"

  @doc """
  The run's earned thresholds at the family's α, as a run records them in
  `conformal_thresholds`: `%{"<α>" => %{"threshold" => λ̂, "threshold_low"
  => λ̂_low, "coverage" => c}}`, decimal strings. `scored` is the list of
  `{score, gold_supports?}` the thresholds are earned over
  (`RiskControl.threshold/2`, `RiskControl.threshold_low/2`). Each key is
  there only when earned, and neither threshold earned is `%{}`: the
  family cannot certify at this α.

  `"coverage"` is the share of `scored` the proposed table decides
  without review (`RiskControl.coverage/3`), rounded to four places: the
  scores at or above λ̂, and at or below λ̂_low when the family has a
  `low_band` and λ̂_low is below λ̂, as the table renders it. It is what
  a family's live bandings can be held against.

  With λ̂ earned, the entry also carries what the table admits as yes
  (`RiskControl.admitted_yes/2`), the counts the proposal trigger's bound
  on the admitted yeses reads: `"admitted_yes"` (the scores at or above
  λ̂), `"admitted_yes_false"` (those whose gold is not a yes) and
  `"n_yes"` (the yeses in `scored`), as decimal strings.

  Every gold must be a boolean. A pair whose gold is anything else (an
  unknown, a missing label) is neither a yes nor a no, so a list holding
  one earns nothing: `%{}`, and the proposal is refused.
  """
  @doc since: "0.3.4"
  @spec conformal_thresholds(String.t(), [{number(), boolean()}]) :: map()
  def conformal_thresholds(family, scored) do
    if Enum.all?(scored, fn {_score, supports?} -> is_boolean(supports?) end) do
      earned_thresholds(family, scored)
    else
      %{}
    end
  end

  defp earned_thresholds(family, scored) do
    alpha = FamilyConfig.alpha(family)
    threshold = RiskControl.threshold(scored, alpha)
    threshold_low = RiskControl.threshold_low(scored, alpha)
    rendered_low = rendered_low(FamilyConfig.low_band(family), threshold, threshold_low)
    coverage = RiskControl.coverage(scored, threshold, rendered_low)
    admitted = RiskControl.admitted_yes(scored, threshold) || %{}

    earned =
      %{
        "threshold" => threshold,
        "threshold_low" => threshold_low,
        "coverage" => coverage && Float.round(coverage, 4),
        "admitted_yes" => admitted[:admitted_yes],
        "admitted_yes_false" => admitted[:admitted_yes_false],
        "n_yes" => admitted[:n_yes]
      }
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new(fn {key, value} -> {key, decimal_string(value)} end)

    if earned == %{}, do: %{}, else: %{Float.to_string(alpha) => earned}
  end

  # The counts ride the run, not the proposed table: the table's shape is
  # its thresholds.
  @admitted_keys ["admitted_yes", "admitted_yes_false", "n_yes"]

  defp rendered_low(nil, _threshold, _threshold_low), do: nil

  defp rendered_low(_low_band, threshold, threshold_low)
       when is_number(threshold) and is_number(threshold_low) and threshold_low < threshold,
       do: threshold_low

  defp rendered_low(_low_band, _threshold, _threshold_low), do: nil

  defp decimal_string(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])
  defp decimal_string(value), do: to_string(value)

  @doc """
  The n-threshold proposal trigger. `run` is a recorded §8.1 run row
  (the fragment's resource); `band_input` carries what the table gates
  on — `%{question_hash: …, model_digest: …, runtime_version: …,
  region: …}`.

  Returns:

  - `{:ok, proposal}` — the proposed band table as DATA
    (`%{definition_key, family_tag, thresholds: %{…}, provenance: …}`);
    recording it is the caller's act (it lands in the run's
    `proposed_band_table` + the host's draft definition). Never
    certified, never published here.
  - `{:error, findings}` — `:n_below_min` (naming family, required n,
    actual n), `:n_per_class_below_min`, `:metrics_miss_pass_bar`
    (the run's own pre-registered pass bar said no),
    `:threshold_missing` (the run earned no upper threshold λ̂ at the
    family's α: absent, or not a decimal in `[0, 1]`),
    `:thresholds_overlap` (the family has a `low_band` and the run earned
    a lower threshold at or above its upper one, so the ranges would
    claim the same scores), `:n_per_class_below_min` with `class: "yes"`
    (the run's yeses are below the family's `min_n_yes`), or
    `:admitted_yes_risk` (see below). A refusal never writes anything.

  **The bound on the admitted yeses.** λ̂ meets α over all n items, so a
  question with few yeses can spend the whole error budget on its
  negatives: at n 723 and α 0.016 a table may admit 6 yeses and 10 false
  ones. With λ̂ earned, the trigger reads the run's admitted counts
  (`conformal_thresholds/2`) and takes the upper confidence bound on the
  false share of the admitted yeses
  (`RiskControl.admitted_yes_risk_bound/3`, at the family's
  `admitted_yes_level`). Above the family's `max_admitted_yes_risk` it
  refuses with `%{finding: :admitted_yes_risk, reason: :above_bound,
  admitted_yes: m, admitted_yes_false: e, upper_bound: u, ...}`. A run
  that earned λ̂ but carries no readable counts is refused the same way,
  with `reason: :counts_missing`: missing counts never read as a pass.
  Both checks are arithmetic over the recorded run; no model is called.

  The proposed THRESHOLDS come from the run's recorded
  `conformal_thresholds` at the family's α — thresholds are earned,
  never hand-set (ADR 0041). They are `%{"threshold" => λ̂}`, plus
  `"threshold_low" => λ̂_low` when the run earned a lower threshold
  and the family has a `low_band` (`FamilyConfig`), which the caller
  passes to `ProposalDmn.render/2`. A family with no low band renders
  no lower range, so its proposal is the two-range table (admit at or
  above λ̂, review below) and λ̂_low neither rides it nor refuses it.
  """
  @spec propose_band_table(map(), map(), keyword()) ::
          {:ok, map()} | {:error, [map()]}
  def propose_band_table(run, band_input, opts \\ []) do
    config = FamilyConfig.fetch(run.family)
    findings = run_findings(run, config, band_input)

    if findings == [] do
      {:ok, proposal(run, band_input, config, opts)}
    else
      {:error, findings}
    end
  end

  defp run_findings(run, config, band_input) do
    n_finding(run, config, band_input) ++
      per_class_finding(run, config) ++
      pass_bar_finding(run) ++ thresholds_finding(run, config)
  end

  defp thresholds_finding(run, config) do
    case threshold_finding(run, config) do
      [] -> overlap_finding(run, config) ++ admitted_yes_finding(run, config)
      missing -> missing ++ overlap_finding(run, config)
    end
  end

  # The admitted yeses alone: a floor on the run's yeses, then the upper
  # confidence bound on their false share. Read only when λ̂ was earned
  # (otherwise `:threshold_missing` already refuses).
  defp admitted_yes_finding(run, config) do
    thresholds = thresholds_at(run, config) || %{}

    case admitted_counts(thresholds) do
      {:ok, counts} ->
        case n_yes_finding(run, config, counts) do
          [] -> admitted_yes_risk_finding(run, config, counts)
          floor -> floor
        end

      :error ->
        [
          admitted_yes_risk(run, config, %{
            reason: :counts_missing,
            admitted_yes: thresholds["admitted_yes"],
            admitted_yes_false: thresholds["admitted_yes_false"],
            upper_bound: nil
          })
        ]
    end
  end

  defp n_yes_finding(run, config, %{n_yes: n_yes}) do
    if n_yes >= config.min_n_yes do
      []
    else
      [
        %{
          finding: :n_per_class_below_min,
          family: run.family,
          class: "yes",
          required_n_per_class: config.min_n_yes,
          actual: %{"yes" => n_yes}
        }
      ]
    end
  end

  defp admitted_yes_risk_finding(run, config, counts) do
    bound =
      RiskControl.admitted_yes_risk_bound(
        counts.admitted_yes_false,
        counts.admitted_yes,
        config.admitted_yes_level
      )

    if is_number(bound) and bound <= config.max_admitted_yes_risk do
      []
    else
      [
        admitted_yes_risk(run, config, %{
          reason: :above_bound,
          admitted_yes: counts.admitted_yes,
          admitted_yes_false: counts.admitted_yes_false,
          upper_bound: bound && Float.round(bound, 4)
        })
      ]
    end
  end

  defp admitted_yes_risk(run, config, details) do
    Map.merge(
      %{
        finding: :admitted_yes_risk,
        family: run.family,
        alpha: Float.to_string(config.alpha),
        max_admitted_yes_risk: config.max_admitted_yes_risk,
        level: config.admitted_yes_level
      },
      details
    )
  end

  # The recorded counts, as non-negative integers with the false admits
  # no more than the admitted and at least one admitted (λ̂ is an observed
  # score, so a table admits it). Anything else is unreadable.
  defp admitted_counts(thresholds) do
    with {:ok, admitted} <- count_of(thresholds["admitted_yes"]),
         {:ok, false_admits} <- count_of(thresholds["admitted_yes_false"]),
         {:ok, n_yes} <- count_of(thresholds["n_yes"]),
         true <- admitted > 0 and false_admits <= admitted do
      {:ok, %{admitted_yes: admitted, admitted_yes_false: false_admits, n_yes: n_yes}}
    else
      _unreadable -> :error
    end
  end

  defp count_of(value) when is_integer(value) and value >= 0, do: {:ok, value}

  defp count_of(value) when is_binary(value) do
    case Integer.parse(value) do
      {count, ""} when count >= 0 -> {:ok, count}
      _other -> :error
    end
  end

  defp count_of(_value), do: :error

  # The table's upper range is the run's earned λ̂: a run that earned
  # none at the family's α has no table to propose.
  defp threshold_finding(run, config) do
    threshold = (thresholds_at(run, config) || %{})["threshold"]

    if unit_decimal?(threshold) do
      []
    else
      [
        %{
          finding: :threshold_missing,
          family: run.family,
          alpha: Float.to_string(config.alpha),
          threshold: threshold
        }
      ]
    end
  end

  # A lower threshold at or above the upper one makes ranges that claim
  # the same scores: refused, never rendered. A family with no low band
  # renders no lower range, so its λ̂_low claims no scores.
  defp overlap_finding(_run, %{low_band: nil}), do: []

  defp overlap_finding(run, config) do
    thresholds = thresholds_at(run, config) || %{}
    threshold = decimal_of(thresholds["threshold"])
    threshold_low = decimal_of(thresholds["threshold_low"])

    if threshold && threshold_low && Decimal.compare(threshold_low, threshold) != :lt do
      [
        %{
          finding: :thresholds_overlap,
          family: run.family,
          threshold: thresholds["threshold"],
          threshold_low: thresholds["threshold_low"]
        }
      ]
    else
      []
    end
  end

  defp thresholds_at(run, config) do
    (run.conformal_thresholds || %{})[Float.to_string(config.alpha)]
  end

  defp decimal_of(value) when is_binary(value) or is_number(value) do
    case Decimal.parse(to_string(value)) do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp decimal_of(_value), do: nil

  defp unit_decimal?(value) do
    case decimal_of(value) do
      nil -> false
      decimal -> Decimal.compare(decimal, 0) != :lt and Decimal.compare(decimal, 1) != :gt
    end
  end

  defp n_finding(run, config, band_input) do
    if run.n >= config.min_n do
      []
    else
      [
        %{
          finding: :n_below_min,
          family: run.family,
          required_n: config.min_n,
          actual_n: run.n,
          model_digest: band_input[:model_digest] || run.model_digest
        }
      ]
    end
  end

  defp per_class_finding(run, config) do
    floor_n = config.min_n_per_class

    if is_integer(floor_n) do
      under =
        run.n_per_class
        |> Enum.filter(fn {_class, n} -> n < floor_n end)
        |> Map.new()

      if under == %{} do
        []
      else
        [
          %{
            finding: :n_per_class_below_min,
            family: run.family,
            required_n_per_class: floor_n,
            actual: under
          }
        ]
      end
    else
      []
    end
  end

  # The run's own pre-registered pass bar (§8.1) is the recorded policy:
  # a run whose metrics missed its bar proposes nothing.
  defp pass_bar_finding(run) do
    bar = run.pass_bar || %{}

    missed =
      bar
      |> Enum.filter(fn {metric, bar_value} ->
        actual = (run.metrics || %{})[to_string(metric)]
        actual == nil or not meets?(actual, bar_value)
      end)
      |> Map.new(fn {metric, bar_value} -> {to_string(metric), bar_value} end)

    if missed == %{} do
      []
    else
      [%{finding: :metrics_miss_pass_bar, family: run.family, missed: missed}]
    end
  end

  # Bar comparisons run on the DECIMAL STRINGS both sides carry: numeric
  # when both parse, lexicographic never.
  defp meets?(actual, bar_value) do
    case Decimal.parse(to_string(actual)) do
      {actual_dec, ""} ->
        case Decimal.parse(to_string(bar_value)) do
          {bar_dec, ""} -> Decimal.compare(actual_dec, bar_dec) in [:gt, :eq]
          _ -> false
        end

      _ ->
        false
    end
  end

  defp proposal(run, band_input, config, opts) do
    definition_key = Keyword.get(opts, :definition_key, "bands_" <> run.family)
    alpha_key = Float.to_string(config.alpha)
    threshold = proposed_thresholds(thresholds_at(run, config), config)

    %{
      definition_key: definition_key,
      family: run.family,
      family_tag: @band_tag_prefix <> run.family,
      run_id: run.id,
      question_hash: band_input[:question_hash] || List.first(run.question_hashes),
      model_digest: run.model_digest,
      runtime_version: run.runtime_version,
      region: run.region,
      alpha: alpha_key,
      thresholds: threshold,
      note: "PROPOSED — never published here; a person certifies, ash_decisions activates"
    }
  end

  defp proposed_thresholds(thresholds, %{low_band: nil}),
    do: thresholds |> Map.drop(@admitted_keys) |> Map.delete("threshold_low")

  defp proposed_thresholds(thresholds, _config), do: Map.drop(thresholds, @admitted_keys)

  @doc """
  The publish-time verifier (AC-3/AC-4): for a band-table definition
  about to publish for family F, require —

  - a CERTIFICATION by a person (`Banding.CertificationFragment` row,
    status `:certified`) — a definition with none is refused, naming
    the family, the required n and the pinned digest;
  - a `CalibrationRun` with `n ≥ min_n` and per-class n ≥
    `min_n_per_class`;
  - the same `model_digest` / `runtime_version` as the run (the
    verifier refuses a table naming a digest with no run — ADR 0041);
  - the same region;
  - an `eval_set_hash` recorded on the run;
  - a run age ≤ the family's `max_age_days`;
  - an upper threshold λ̂ the run earned at the family's α
    (`:threshold_missing`);
  - for a family with a `low_band`, thresholds that do not overlap: a
    lower threshold, when the run earned one, below the upper one
    (`:thresholds_overlap`). A family with no low band publishes no
    lower range, so its λ̂_low is not checked;
  - yeses at or above the family's `min_n_yes` (`:n_per_class_below_min`,
    `class: "yes"`) and admitted yeses whose false share is within
    `max_admitted_yes_risk` at its upper confidence bound
    (`:admitted_yes_risk`), read from the run's recorded counts as
    `propose_band_table/3` reads them. A run recorded without the counts
    is refused (`reason: :counts_missing`);
  - the split discipline (ADR 0041/0047, `Calibration.Splits`): a run
    whose split manifest says non-disjoint, or whose `optimise_split_hash`
    collides with its calibration split or its `eval_set_hash`, is refused
    (`finding: :optimise_split_not_disjoint`). A run recorded without
    split metadata verifies exactly as before.

  Arguments: the definition ref (`%{family:, model_digest:,
  runtime_version:, region:}`), the certification row (or nil), the
  calibration run row (or nil). Returns `:ok` or `{:error, findings}`.
  """
  @spec verify(map(), map() | nil, map() | nil) :: :ok | {:error, [map()]}
  def verify(definition, certification, run) do
    config = FamilyConfig.fetch(definition.family)

    findings =
      [
        certification_finding(definition, certification),
        run_finding(definition, run, config),
        digest_finding(definition, run),
        region_finding(definition, run),
        eval_set_finding(definition, run),
        age_finding(definition, run, config),
        run_thresholds_finding(run, config),
        Splits.findings(run, certification)
      ]
      |> List.flatten()

    if findings == [], do: :ok, else: {:error, findings}
  end

  defp certification_finding(_definition, %{status: :certified}) do
    # Duck-typed: the host's certification resource includes the
    # fragment; the test rows are plain maps with the fragment's shape.
    []
  end

  defp certification_finding(definition, _certification) do
    [
      %{
        finding: :not_certified,
        family: definition.family,
        required_n: FamilyConfig.min_n(definition.family),
        model_digest: definition.model_digest,
        note: "a person certifies — nothing is auto-certified (ADR 0041)"
      }
    ]
  end

  defp run_finding(_definition, nil, _config) do
    [%{finding: :no_calibration_run}]
  end

  defp run_finding(definition, run, config) do
    if run.n >= config.min_n do
      []
    else
      [
        %{
          finding: :n_below_min,
          family: definition.family,
          required_n: config.min_n,
          actual_n: run.n,
          model_digest: definition.model_digest
        }
      ]
    end
  end

  defp digest_finding(_definition, nil), do: []
  defp digest_finding(_definition, %{model_digest: nil}), do: []

  defp digest_finding(definition, run) do
    if run.model_digest == definition.model_digest and
         run.runtime_version == definition.runtime_version do
      []
    else
      [
        %{
          finding: :instrument_mismatch,
          family: definition.family,
          definition_digest: definition.model_digest,
          run_digest: run.model_digest
        }
      ]
    end
  end

  defp run_thresholds_finding(nil, _config), do: []
  defp run_thresholds_finding(run, config), do: thresholds_finding(run, config)

  defp region_finding(_definition, nil), do: []

  defp region_finding(definition, run) do
    if to_string(run.region) == to_string(definition.region) do
      []
    else
      [%{finding: :region_mismatch, family: definition.family, run_region: run.region}]
    end
  end

  defp eval_set_finding(_definition, nil), do: []

  defp eval_set_finding(_definition, run) do
    if blank?(run.eval_set_hash) do
      [%{finding: :eval_set_hash_missing, family: run.family}]
    else
      []
    end
  end

  defp age_finding(_definition, nil, _config), do: []

  defp age_finding(definition, run, config) do
    age_days =
      case run.started_at do
        %DateTime{} = started -> DateTime.diff(DateTime.utc_now(), started) / 86_400
        nil -> 0
        _ -> 0
      end

    if age_days <= config.max_age_days do
      []
    else
      [
        %{
          finding: :run_too_old,
          family: definition.family,
          max_age_days: config.max_age_days,
          age_days: Float.round(age_days, 2)
        }
      ]
    end
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false
end
