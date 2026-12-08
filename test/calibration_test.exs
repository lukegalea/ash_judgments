# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.CalibrationTest do
  @moduledoc """
  AST-91: the calibration store (round-trips + replay-safety), the
  metrics per answer kind (golden numbers), the n-threshold proposal
  trigger (below/at/above), the publish-time verifier's refusals, the
  family TTL override's effect on cache freshness, and the
  family-config defaults.
  """

  use ExUnit.Case, async: false

  alias AshJudgments.Calibration
  alias AshJudgments.Calibration.{FamilyConfig, Metrics, ProposalDmn, RiskControl}
  alias AshJudgments.Registry.Canonical

  @digest "sha256:" <> String.duplicate("b", 64)
  @question_hash "sha256:" <> String.duplicate("a", 64)
  @eval_set_hash "sha256:" <> String.duplicate("e", 64)

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo, sandbox: false)

    for table <- ~w(test_calibration_runs test_calibration_samples test_judgments test_facts) do
      AshJudgments.TestRepo.query!("DELETE FROM " <> table)
    end

    Application.put_env(:ash_judgments, :region, :ca)
    Application.put_env(:ash_judgments, :ledger, AshJudgments.Test.Judgment)

    on_exit(fn ->
      Application.delete_env(:ash_judgments, :families)
      Application.delete_env(:ash_judgments, :ledger)
      Application.put_env(:ash_judgments, :region, :ca)
    end)

    :ok
  end

  ## Fixtures

  defp run_attrs(overrides \\ []) do
    Keyword.merge(
      [
        family: "clinic_triage",
        question_hashes: [@question_hash],
        model_version: "test-model-1.0.0",
        model_digest: @digest,
        runtime_version: "0.7.5",
        eval_set_hash: @eval_set_hash,
        region: "ca",
        n: 3,
        n_per_class: %{"urgent" => 2, "routine" => 1},
        metrics: %{"ece" => "0.02", "brier" => "0.08", "accuracy" => "0.9"},
        ece: "0.02",
        brier: "0.08",
        conformal_thresholds: %{"0.016" => earned(%{"threshold" => "0.93"})},
        source: :eval_set,
        created_by: "harness",
        result: :proposed_table,
        pass_bar: %{"accuracy" => "0.8"}
      ],
      overrides
    )
  end

  # A recorded entry at α with the admitted counts of a table that admits
  # cleanly: 60 yeses, none false (the bound at level 0.05 is 0.0487).
  defp earned(thresholds) do
    Map.merge(
      %{"admitted_yes" => "60", "admitted_yes_false" => "0", "n_yes" => "60"},
      thresholds
    )
  end

  defp record_run(overrides \\ []) do
    AshJudgments.Test.CalibrationRun
    |> Ash.Changeset.for_create(:record, run_attrs(overrides))
    |> Ash.create!()
  end

  defp add_sample(n \\ 1, overrides \\ []) do
    for _ <- 1..n do
      AshJudgments.Test.CalibrationSample
      |> Ash.Changeset.for_create(:record,
        family: "clinic_triage",
        question_hash: @question_hash,
        model_digest: @digest,
        runtime_version: "0.7.5",
        region: "ca",
        observation_id: Ash.UUID.generate(),
        pair_digest: Canonical.digest({Ash.UUID.generate(), true}),
        gold_label_digest: Canonical.digest(true)
      )
      |> Ash.create!()
    end
  end

  describe "the store (round-trips + replay safety)" do
    test "a run records and reads back through the run key" do
      run = record_run()

      assert run.family == "clinic_triage"
      assert run.n == 3
      assert String.starts_with?(run.record_hash, "sha256:")

      [found] =
        AshJudgments.Test.CalibrationRun
        |> Ash.Query.for_read(:by_run_key, %{
          family: "clinic_triage",
          question_hash: @question_hash,
          model_digest: @digest,
          runtime_version: "0.7.5",
          eval_set_hash: @eval_set_hash,
          region: "ca"
        })
        |> Ash.read!()

      assert found.id == run.id
    end

    test "record_hash is pure over the inputs — identical on replay (law 2)" do
      # The same deterministic id + the same inputs: the derived hash must
      # come out identical, because the create re-scoring nothing (no
      # evaluation, no clock in the derived field).
      # The hash excludes the id (the ledger's discipline): identical
      # CONTENT rebuilds an identical hash whatever id carries it.
      first = record_run()
      second = record_run()

      assert first.record_hash == second.record_hash
      assert String.starts_with?(first.record_hash, "sha256:")

      # Different inputs (a different n) mint a different hash.
      third = record_run(n: 99)
      refute third.record_hash == first.record_hash
    end

    test "runs are append-only: a re-run adds a row, nothing updates" do
      record_run(n: 10)
      record_run(n: 20)

      runs =
        AshJudgments.Test.CalibrationRun
        |> Ash.Query.for_read(:by_family, %{family: "clinic_triage"})
        |> Ash.read!()

      assert length(runs) == 2
      assert Enum.map(runs, & &1.n) == [20, 10]
    end

    test "the accumulation counts labelled pairs per slot" do
      add_sample(3)

      count =
        AshJudgments.Test.CalibrationSample
        |> Ash.Query.for_read(:count_for, %{
          family: "clinic_triage",
          question_hash: @question_hash,
          model_digest: @digest,
          runtime_version: "0.7.5",
          region: "ca"
        })
        |> Ash.read!()

      assert length(count) == 3
    end
  end

  describe "the metrics (golden numbers per kind)" do
    test "noul: perfect predictions give ece 0 and brier 0" do
      pairs = [%{p: 1.0, gold: true}, %{p: 0.0, gold: false}]

      raw = Metrics.noul_raw(pairs)

      assert_in_delta raw.ece, 0.0, 1.0e-9
      assert_in_delta raw.brier, 0.0, 1.0e-9
    end

    test "noul: all-wrong certainty gives ece 1 and brier 1" do
      pairs = [%{p: 1.0, gold: false}, %{p: 1.0, gold: false}]

      raw = Metrics.noul_raw(pairs)

      assert_in_delta raw.ece, 1.0, 1.0e-9
      assert_in_delta raw.brier, 1.0, 1.0e-9
    end

    test "noul: a hand-computed mixed set, to 1.0e-9 (AC-1's form)" do
      # bin [0.0,0.1): p=0.0 gold=false → |conf-acc| = 0
      # bin [0.9,1.0): p=1.0 gold=false, p=0.9 gold=true
      #   conf = 0.95, acc = 0.5 → |0.95-0.5| = 0.45, weight 2/3
      # ece = 2/3 × 0.45 = 0.3
      pairs = [%{p: 0.0, gold: false}, %{p: 1.0, gold: false}, %{p: 0.9, gold: true}]

      raw = Metrics.noul_raw(pairs)

      expected_ece = 2 / 3 * abs(0.95 - 0.5)
      assert_in_delta raw.ece, expected_ece, 1.0e-9

      expected_brier = ((0.0 - 0.0) ** 2 + (1.0 - 0.0) ** 2 + (0.9 - 1.0) ** 2) / 3
      assert_in_delta raw.brier, expected_brier, 1.0e-9

      # The stored form is decimal strings (§8.1).
      stored = Metrics.noul_metrics(pairs)
      assert is_binary(stored["ece"]) and is_binary(stored["brier"])
      assert {dec, ""} = Decimal.parse(stored["ece"])
      assert_in_delta Decimal.to_float(dec), expected_ece, 1.0e-3
    end

    test "choice: per-class precision and recall" do
      pairs = [
        %{value: :urgent, gold: :urgent},
        %{value: :urgent, gold: :routine},
        %{value: :routine, gold: :routine},
        %{value: :routine, gold: :routine}
      ]

      metrics = Metrics.choice_metrics(pairs)

      # urgent: predicted 2, gold 1, correct 1 → precision 0.5, recall 1.0
      # routine: predicted 2, gold 3, correct 2 → precision 1.0, recall 2/3
      assert metrics["per_class"]["urgent"]["precision"] == "0.5"
      assert metrics["per_class"]["urgent"]["recall"] == "1.0"
      assert metrics["per_class"]["routine"]["precision"] == "1.0"

      {recall, ""} = Decimal.parse(metrics["per_class"]["routine"]["recall"])
      assert_in_delta Decimal.to_float(recall), 2 / 3, 1.0e-3
      assert metrics["accuracy"] == "0.75"
    end

    test "score: level agreement and MAE" do
      pairs = [
        %{position: 1, gold_position: 1},
        %{position: 2, gold_position: 3},
        %{position: 3, gold_position: 3}
      ]

      metrics = Metrics.score_metrics(pairs)

      {agreement, ""} = Decimal.parse(metrics["level_agreement"])
      assert_in_delta Decimal.to_float(agreement), 2 / 3, 1.0e-9
      {mae, ""} = Decimal.parse(metrics["mae"])
      assert_in_delta Decimal.to_float(mae), 1 / 3, 1.0e-3
    end

    test "extraction: the [L]6 four" do
      pairs = [
        # exact: found, value equal, ids within gold
        %{
          answer: %{status: :found, value: "2027-03-31", source_ids: ["a01"]},
          gold: %{value: "2027-03-31", source_ids: ["a01"]}
        },
        # fabricated: found, an id outside the gold's set
        %{
          answer: %{status: :found, value: "x", source_ids: ["a01", "FABRICATED"]},
          gold: %{value: "x", source_ids: ["a01"]}
        },
        # false abstention: gold has a value, answer abstained
        %{
          answer: %{status: :not_found, value: nil, source_ids: []},
          gold: %{value: "real", source_ids: ["a02"]}
        },
        # trap: valid but wrong on a trap item
        %{
          answer: %{status: :found, value: "wrong", source_ids: ["a01"]},
          gold: %{value: "right", source_ids: ["a01"]},
          trap?: true
        }
      ]

      metrics = Metrics.extraction_metrics(pairs)

      # exact = the VALUE equals gold (the [L]6 reading): items 1 and 2
      # (item 2's value matches; its fabricated citation is its own
      # metric).
      {exact, ""} = Decimal.parse(metrics["exact_match"])
      assert_in_delta Decimal.to_float(exact), 0.5, 1.0e-9

      # One of the three found answers cites outside its gold set.
      {fabricated, ""} = Decimal.parse(metrics["fabricated_citation"])
      assert_in_delta Decimal.to_float(fabricated), 1 / 3, 1.0e-9

      # Every item has a gold value here: one of four abstained.
      {abstain, ""} = Decimal.parse(metrics["false_abstention"])
      assert_in_delta Decimal.to_float(abstain), 0.25, 1.0e-9

      assert metrics["trap_wrong"] == "1.0"

      # An absent denominator is nil — honest absence, not a zero claim.
      no_traps = Metrics.extraction_metrics([hd(pairs)])
      assert no_traps["trap_wrong"] == nil
    end
  end

  describe "the risk-control arithmetic (the S1-25 interop)" do
    test "the min-n table at alpha 0.016: 62/124/187/249/312" do
      alpha = 0.016

      for {e, n} <- [{0, 62}, {1, 124}, {2, 187}, {3, 249}, {4, 312}] do
        assert RiskControl.min_calibration_n(e, alpha) == n
      end
    end

    test "tolerable errors read the same table backwards" do
      assert RiskControl.tolerable_errors(62, 0.016) == 0
      assert RiskControl.tolerable_errors(124, 0.016) == 1
      assert RiskControl.tolerable_errors(10, 0.016) == nil
    end

    test "the quantile rule picks the smallest qualifying score" do
      scored = [{0.99, true}, {0.98, true}, {0.97, false}, {0.5, false}]

      # lam=0.5: two errors → 3/5; lam=0.97: one → 2/5 = 0.4 qualifies;
      # lam=0.98/0.99: zero errors → 1/5 = 0.2 qualifies (smallest first)
      assert RiskControl.threshold(scored, 0.4) == 0.97
      assert RiskControl.threshold(scored, 0.2) == 0.98
      # An impossible budget (1/5 > 0.19 at every lam): the bound doing its job
      assert RiskControl.threshold(scored, 0.19) == nil
    end

    test "the lower rule picks the largest score that admits no yes as a no" do
      scored = [
        {0.95, true},
        {0.9, true},
        {0.8, false},
        {0.6, true},
        {0.3, false},
        {0.2, false},
        {0.1, false}
      ]

      # n = 7, alpha = 0.125: the budget allows no error ((0 + 1)/8).
      # lam=0.6 would admit the yes at 0.6 as a no (2/8 > alpha); at
      # lam=0.3 no yes scores at or below it (1/8).
      assert RiskControl.threshold_low(scored, 0.125) == 0.3
      # The upper rule over the same pairs: three ranges, 0.6 and 0.8 in review.
      assert RiskControl.threshold(scored, 0.125) == 0.9

      # A looser budget allows one error: lam=0.8 admits the yes at 0.6
      # as a no (2/8 = 0.25), lam=0.9 would admit two (3/8).
      assert RiskControl.threshold_low(scored, 0.25) == 0.8
    end

    test "the lower rule is nil when no score meets the budget" do
      scored = [{0.9, true}, {0.8, true}, {0.1, false}]

      # 1/4 > 0.2 at every lam, whatever the errors: the bound doing its job.
      assert RiskControl.threshold_low(scored, 0.2) == nil
      # Every score is a yes: any lam admits at least one yes as a no.
      assert RiskControl.threshold_low([{0.9, true}, {0.8, true}], 0.4) == nil
      assert RiskControl.threshold_low([], 0.5) == nil
    end

    test "coverage is the share the table decides without review" do
      scored = [
        {0.95, true},
        {0.9, true},
        {0.8, false},
        {0.6, true},
        {0.3, false},
        {0.2, false},
        {0.1, false}
      ]

      assert RiskControl.coverage(scored, 0.9, nil) == 2 / 7
      assert RiskControl.coverage(scored, 0.9, 0.3) == 5 / 7
      assert RiskControl.coverage(scored, nil, 0.3) == nil
      assert RiskControl.coverage([], 0.9, nil) == nil
    end

    test "a run's thresholds carry the coverage of the table they render" do
      scored = [
        {0.95, true},
        {0.9, true},
        {0.8, false},
        {0.6, true},
        {0.3, false},
        {0.2, false},
        {0.1, false}
      ]

      Application.put_env(:ash_judgments, :families, %{
        split_family: %{alpha: 0.125, low_band: :admit_no},
        upper_family: %{alpha: 0.125}
      })

      # With a low band the scores at or below 0.3 are decided too.
      assert Calibration.conformal_thresholds("split_family", scored) == %{
               "0.125" => %{
                 "threshold" => "0.9",
                 "threshold_low" => "0.3",
                 "coverage" => "0.7143",
                 "admitted_yes" => "2",
                 "admitted_yes_false" => "0",
                 "n_yes" => "3"
               }
             }

      # Without one, λ̂_low is recorded and decides nothing.
      assert Calibration.conformal_thresholds("upper_family", scored) == %{
               "0.125" => %{
                 "threshold" => "0.9",
                 "threshold_low" => "0.3",
                 "coverage" => "0.2857",
                 "admitted_yes" => "2",
                 "admitted_yes_false" => "0",
                 "n_yes" => "3"
               }
             }

      # Nothing earned at the default α: no thresholds, so no coverage.
      assert Calibration.conformal_thresholds("clinic_triage", scored) == %{}
    end

    test "the audit alarm at m=200, alpha0=0.02 is 8" do
      assert RiskControl.alarm_threshold(200, 0.02) == 8
    end
  end

  describe "the n-threshold proposal trigger" do
    test "below min_n: refused, naming family, required n and the digest" do
      run = record_run(n: 10)

      assert {:error, [finding]} =
               Calibration.propose_band_table(run, %{question_hash: @question_hash})

      assert finding.finding == :n_below_min
      assert finding.family == "clinic_triage"
      assert finding.required_n == 62
      assert finding.actual_n == 10
      assert finding.model_digest == @digest
    end

    test "at min_n with a clean pass bar: the proposal is recorded-shaped data" do
      run = record_run(n: 62)

      assert {:ok, proposal} =
               Calibration.propose_band_table(run, %{question_hash: @question_hash})

      assert proposal.definition_key == "bands_clinic_triage"
      assert proposal.family_tag == "judgments:family:clinic_triage"
      assert proposal.model_digest == @digest
      assert proposal.thresholds == %{"threshold" => "0.93"}
      assert proposal.note =~ "PROPOSED"
      refute proposal.note =~ "publish this"

      # Nothing was certified or activated by the proposal.
      assert AshJudgments.Test.CalibrationSample
             |> Ash.read!()
             |> length() == 0
    end

    test "per-class floor: a class below min_n_per_class refuses" do
      run = record_run(n: 62, n_per_class: %{"urgent" => 2, "routine" => 60})

      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{min_n_per_class: 10}})

      assert {:error, [finding]} =
               Calibration.propose_band_table(run, %{question_hash: @question_hash})

      assert finding.finding == :n_per_class_below_min
      assert finding.actual["urgent"] == 2
    end

    test "with a low band, a lower threshold rides the proposal's thresholds" do
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{low_band: :admit_no}})

      run =
        record_run(
          n: 62,
          conformal_thresholds: %{
            "0.016" => earned(%{"threshold" => "0.93", "threshold_low" => "0.12"})
          }
        )

      assert {:ok, proposal} =
               Calibration.propose_band_table(run, %{question_hash: @question_hash})

      assert proposal.thresholds == %{"threshold" => "0.93", "threshold_low" => "0.12"}
    end

    test "with no low band, the proposal is the two-range table, overlapping or not" do
      for low <- ["0.12", "0.93", "0.95"] do
        run =
          record_run(
            n: 62,
            conformal_thresholds: %{
              "0.016" => earned(%{"threshold" => "0.93", "threshold_low" => low})
            }
          )

        assert {:ok, proposal} =
                 Calibration.propose_band_table(run, %{question_hash: @question_hash})

        assert proposal.thresholds == %{"threshold" => "0.93"}

        assert {:ok, xml} =
                 ProposalDmn.render(proposal, low_band: FamilyConfig.low_band(run.family))

        assert {:ok, %{threshold: "0.93", threshold_low: nil, low_band: nil}} =
                 ProposalDmn.thresholds(xml)

        refute xml =~ "rule_admit_no"
        refute xml =~ "rule_omit"
      end
    end

    test "a run with no upper threshold at the family's alpha proposes nothing" do
      for thresholds <- [
            %{},
            %{"0.05" => %{"threshold" => "0.93"}},
            %{"0.016" => %{"threshold" => nil, "threshold_low" => "0.12"}},
            %{"0.016" => %{"threshold" => "error", "threshold_low" => "0.12"}},
            %{"0.016" => %{"threshold" => "1.5"}},
            %{"0.016" => %{"threshold" => %{"error" => "no budget"}}}
          ] do
        run = record_run(n: 62, conformal_thresholds: thresholds)

        assert {:error, [finding]} =
                 Calibration.propose_band_table(run, %{question_hash: @question_hash})

        assert finding.finding == :threshold_missing
        assert finding.family == "clinic_triage"
        assert finding.alpha == "0.016"
      end
    end

    test "with no low band, n below min_n still proposes nothing" do
      run =
        record_run(
          n: 61,
          conformal_thresholds: %{
            "0.016" => earned(%{"threshold" => "0.5", "threshold_low" => "0.6"})
          }
        )

      assert {:error, [finding]} =
               Calibration.propose_band_table(run, %{question_hash: @question_hash})

      assert finding.finding == :n_below_min
    end

    test "with a low band, a lower threshold at or above the threshold refuses: ranges that overlap" do
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{low_band: :omit}})

      for low <- ["0.93", "0.95"] do
        run =
          record_run(
            n: 62,
            conformal_thresholds: %{
              "0.016" => earned(%{"threshold" => "0.93", "threshold_low" => low})
            }
          )

        assert {:error, [finding]} =
                 Calibration.propose_band_table(run, %{question_hash: @question_hash})

        assert finding.finding == :thresholds_overlap
        assert finding.family == "clinic_triage"
        assert finding.threshold == "0.93"
        assert finding.threshold_low == low
      end
    end

    test "a run whose metrics miss its own pass bar proposes nothing" do
      run = record_run(n: 62, pass_bar: %{"accuracy" => "0.95"}, metrics: %{"accuracy" => "0.7"})

      assert {:error, [finding]} =
               Calibration.propose_band_table(run, %{question_hash: @question_hash})

      assert finding.finding == :metrics_miss_pass_bar
      assert finding.missed == %{"accuracy" => "0.95"}
    end
  end

  describe "the bound on the admitted yeses (S1-104)" do
    # n 723 at the default α 0.016: λ̂ may admit at most 10 errors over all
    # n ((10 + 1)/724 ≤ 0.016). Each shape puts exactly 10 negatives just
    # above the rest, so λ̂ admits them all beside the yeses.

    # A rare question: 6 yeses in 723. λ̂ admits 6 yeses and 10 false ones.
    defp rare_scored do
      List.duplicate({0.9, true}, 6) ++
        List.duplicate({0.5, false}, 10) ++ List.duplicate({0.05, false}, 707)
    end

    # 15 yeses, 13 of them admitted beside 10 false ones: above any
    # sensible floor on yeses, and still 43% false.
    defp mixed_scored do
      List.duplicate({0.9, true}, 13) ++
        List.duplicate({0.01, true}, 2) ++
        List.duplicate({0.7, false}, 10) ++ List.duplicate({0.05, false}, 698)
    end

    # A common question: 473 yeses in 723, admitted beside 10 false ones.
    defp common_scored do
      List.duplicate({0.9, true}, 473) ++
        List.duplicate({0.6, false}, 10) ++ List.duplicate({0.05, false}, 240)
    end

    defp run_from(scored) do
      record_run(
        n: length(scored),
        n_per_class: Enum.frequencies_by(scored, fn {_score, gold} -> to_string(gold) end),
        conformal_thresholds: Calibration.conformal_thresholds("clinic_triage", scored)
      )
    end

    defp propose(run), do: Calibration.propose_band_table(run, %{question_hash: @question_hash})

    test "the upper confidence bound: golden numbers" do
      assert_in_delta RiskControl.admitted_yes_risk_bound(0, 29), 0.0982, 0.0001
      assert_in_delta RiskControl.admitted_yes_risk_bound(0, 28), 0.1014, 0.0001
      assert_in_delta RiskControl.admitted_yes_risk_bound(10, 483), 0.0349, 0.0001
      assert_in_delta RiskControl.admitted_yes_risk_bound(10, 23), 0.6246, 0.0001

      # Zero false admits: the bound is 1 − level^(1/m), exactly.
      assert_in_delta RiskControl.admitted_yes_risk_bound(0, 60),
                      1 - :math.pow(0.05, 1 / 60),
                      1.0e-9

      # A higher confidence level gives a wider bound.
      assert RiskControl.admitted_yes_risk_bound(10, 483, 0.01) >
               RiskControl.admitted_yes_risk_bound(10, 483)

      assert RiskControl.admitted_yes_risk_bound(3, 3) == 1.0
      # A large m neither overflows nor underflows.
      assert_in_delta RiskControl.admitted_yes_risk_bound(2_500, 5_000), 0.5117, 0.0001
    end

    test "no count, no bound" do
      for {false_admits, admitted} <- [{0, 0}, {-1, 10}, {11, 10}, {nil, 10}, {1, nil}, {1.0, 10}] do
        assert RiskControl.admitted_yes_risk_bound(false_admits, admitted) == nil
      end
    end

    test "the floor is the fewest admitted yeses that could meet the bound" do
      assert RiskControl.min_admitted_yes(0.1) == 29
      assert RiskControl.min_admitted_yes(0.1) == RiskControl.min_admitted_yes(0.1, 0.05)
      assert RiskControl.min_admitted_yes(0.2) == 14
      assert RiskControl.min_admitted_yes(1.0) == 0

      for bound <- [0.05, 0.1, 0.2, 0.3] do
        floor = RiskControl.min_admitted_yes(bound)
        assert RiskControl.admitted_yes_risk_bound(0, floor) <= bound
        assert RiskControl.admitted_yes_risk_bound(0, floor - 1) > bound
      end
    end

    test "the run records what its table admits as yes" do
      assert %{"0.016" => earned} =
               Calibration.conformal_thresholds("clinic_triage", rare_scored())

      assert earned["threshold"] == "0.5"
      assert earned["admitted_yes"] == "16"
      assert earned["admitted_yes_false"] == "10"
      assert earned["n_yes"] == "6"

      assert RiskControl.admitted_yes(rare_scored(), 0.5) ==
               %{admitted_yes: 16, admitted_yes_false: 10, n_yes: 6}

      assert RiskControl.admitted_yes(rare_scored(), nil) == nil
    end

    test "a rare question (6 yeses in 723) is refused" do
      assert {:error, [finding]} = rare_scored() |> run_from() |> propose()

      assert finding.finding == :n_per_class_below_min
      assert finding.class == "yes"
      assert finding.required_n_per_class == 29
      assert finding.actual == %{"yes" => 6}
    end

    test "a rare question is refused by the bound too, with no floor" do
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{min_n_yes: 0}})

      assert {:error, [finding]} = rare_scored() |> run_from() |> propose()

      assert finding.finding == :admitted_yes_risk
      assert finding.reason == :above_bound
      assert finding.admitted_yes == 16
      assert finding.admitted_yes_false == 10
      assert finding.upper_bound > 0.5
      assert finding.max_admitted_yes_risk == 0.1
    end

    test "13 true against 10 false is refused by the bound though it clears the floor" do
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{min_n_yes: 10}})

      assert {:error, [finding]} = mixed_scored() |> run_from() |> propose()

      assert finding.finding == :admitted_yes_risk
      assert finding.reason == :above_bound
      assert finding.admitted_yes == 23
      assert finding.admitted_yes_false == 10
      assert_in_delta finding.upper_bound, 0.6246, 0.0001

      # At the default floor (29) the floor names it first.
      Application.delete_env(:ash_judgments, :families)

      assert {:error, [%{finding: :n_per_class_below_min}]} =
               mixed_scored() |> run_from() |> propose()
    end

    test "a common question that admits cleanly still proposes" do
      run = run_from(common_scored())

      assert run.conformal_thresholds["0.016"]["admitted_yes"] == "483"
      assert run.conformal_thresholds["0.016"]["admitted_yes_false"] == "10"

      assert {:ok, proposal} = propose(run)
      # The counts stay on the run; the table carries its thresholds.
      assert proposal.thresholds == %{"threshold" => "0.6", "coverage" => "0.668"}
    end

    test "nearly all yes, with two negatives, still proposes" do
      scored = List.duplicate({0.9, true}, 721) ++ List.duplicate({0.1, false}, 2)

      assert {:ok, _proposal} = scored |> run_from() |> propose()
    end

    test "the bound is family config" do
      Application.put_env(:ash_judgments, :families, %{
        clinic_triage: %{max_admitted_yes_risk: 0.02}
      })

      assert {:error, [finding]} = common_scored() |> run_from() |> propose()
      assert finding.finding == :admitted_yes_risk
      assert finding.max_admitted_yes_risk == 0.02
    end

    test "empty input earns nothing and proposes nothing" do
      assert Calibration.conformal_thresholds("clinic_triage", []) == %{}

      assert {:error, findings} = [] |> run_from() |> propose()
      assert Enum.map(findings, & &1.finding) == [:n_below_min, :threshold_missing]
    end

    test "unknown gold is never a yes or a no: nothing is earned" do
      all_unknown = List.duplicate({0.9, nil}, 400) ++ List.duplicate({0.1, :unknown}, 323)
      assert Calibration.conformal_thresholds("clinic_triage", all_unknown) == %{}

      assert {:error, [finding]} = all_unknown |> run_from() |> propose()
      assert finding.finding == :threshold_missing

      # One unknown among clean pairs is enough to earn nothing.
      one_unknown = [{0.95, :unknown} | common_scored()]
      assert Calibration.conformal_thresholds("clinic_triage", one_unknown) == %{}
    end

    test "a single class proposes nothing: all no, or too few yeses" do
      # All no, at spread scores: λ̂ is earned at the tenth score from the
      # top (10 errors meet the budget), and the table would admit only
      # false yeses.
      all_no = for i <- 1..723, do: {i / 1000, false}

      assert %{"0.016" => %{"admitted_yes" => "10", "admitted_yes_false" => "10", "n_yes" => "0"}} =
               Calibration.conformal_thresholds("clinic_triage", all_no)

      assert {:error, [%{finding: :n_per_class_below_min, actual: %{"yes" => 0}}]} =
               all_no |> run_from() |> propose()

      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{min_n_yes: 0}})

      assert {:error, [%{finding: :admitted_yes_risk, upper_bound: 1.0}]} =
               all_no |> run_from() |> propose()

      Application.delete_env(:ash_judgments, :families)

      # All yes, but fewer than the floor: λ̂ is earned at a looser α, and
      # 20 yeses cannot show a false share within the bound.
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{alpha: 0.05, min_n: 10}})
      all_yes = List.duplicate({0.9, true}, 20)

      assert {:error, [%{finding: :n_per_class_below_min, actual: %{"yes" => 20}}]} =
               all_yes |> run_from() |> propose()
    end

    test "a run that earned λ̂ without readable counts is refused" do
      for entry <- [
            %{"threshold" => "0.93"},
            %{"threshold" => "0.93", "admitted_yes" => "16", "admitted_yes_false" => "10"},
            %{
              "threshold" => "0.93",
              "admitted_yes" => "x",
              "admitted_yes_false" => "0",
              "n_yes" => "60"
            },
            %{
              "threshold" => "0.93",
              "admitted_yes" => "-1",
              "admitted_yes_false" => "0",
              "n_yes" => "60"
            },
            %{
              "threshold" => "0.93",
              "admitted_yes" => "5",
              "admitted_yes_false" => "6",
              "n_yes" => "60"
            },
            %{
              "threshold" => "0.93",
              "admitted_yes" => "0",
              "admitted_yes_false" => "0",
              "n_yes" => "60"
            }
          ] do
        run = record_run(n: 723, conformal_thresholds: %{"0.016" => entry})

        assert {:error, [finding]} = propose(run)
        assert finding.finding == :admitted_yes_risk
        assert finding.reason == :counts_missing
        assert finding.upper_bound == nil
      end
    end

    test "the publish-time verifier refuses the same run" do
      run = run_from(rare_scored())

      definition = %{
        family: "clinic_triage",
        model_digest: @digest,
        runtime_version: "0.7.5",
        region: "ca"
      }

      assert {:error, [finding]} = Calibration.verify(definition, %{status: :certified}, run)
      assert finding.finding == :n_per_class_below_min
      assert finding.class == "yes"

      assert :ok =
               Calibration.verify(definition, %{status: :certified}, run_from(common_scored()))
    end

    test "the defaults, the derived floor, and invalid values" do
      config = FamilyConfig.fetch("clinic_triage")
      assert config.max_admitted_yes_risk == 0.1
      assert config.admitted_yes_level == 0.05
      assert config.min_n_yes == 29

      Application.put_env(:ash_judgments, :families, %{
        loose: %{max_admitted_yes_risk: 0.2},
        pinned: %{max_admitted_yes_risk: 0.2, min_n_yes: 50},
        off: %{max_admitted_yes_risk: 1.0}
      })

      assert FamilyConfig.fetch("loose").min_n_yes == 14
      assert FamilyConfig.fetch("pinned").min_n_yes == 50
      assert FamilyConfig.fetch("off").min_n_yes == 0

      for bad <- [
            %{max_admitted_yes_risk: 0},
            %{max_admitted_yes_risk: 1.5},
            %{max_admitted_yes_risk: nil},
            %{admitted_yes_level: 1},
            %{admitted_yes_level: 0},
            %{min_n_yes: -1},
            %{min_n_yes: 2.5}
          ] do
        Application.put_env(:ash_judgments, :families, %{bad: bad})
        assert_raise ArgumentError, fn -> FamilyConfig.fetch("bad") end
      end
    end
  end

  describe "the publish-time verifier (AC-3/AC-4)" do
    defp definition(overrides \\ []) do
      Keyword.merge(
        [
          family: "clinic_triage",
          model_digest: @digest,
          runtime_version: "0.7.5",
          region: "ca"
        ],
        overrides
      )
      |> Map.new()
    end

    test "no certification: refused, naming family, required n and the digest" do
      run = record_run(n: 62)

      assert {:error, [finding]} = Calibration.verify(definition(), nil, run)

      assert finding.finding == :not_certified
      assert finding.family == "clinic_triage"
      assert finding.required_n == 62
      assert finding.model_digest == @digest
    end

    test "a compliant run + a certification proceeds" do
      run = record_run(n: 62)

      assert :ok =
               Calibration.verify(definition(), %{status: :certified, certified_by: "luke"}, run)
    end

    test "n below min, wrong digest, wrong region, stale run each refuse" do
      stale_run = record_run(n: 5)

      assert {:error, findings} =
               Calibration.verify(definition(), %{status: :certified}, stale_run)

      assert Enum.any?(findings, &(&1.finding == :n_below_min))

      wrong_digest_run =
        record_run(n: 62, model_digest: "sha256:" <> String.duplicate("d", 64))

      assert {:error, findings} =
               Calibration.verify(definition(), %{status: :certified}, wrong_digest_run)

      assert Enum.any?(findings, &(&1.finding == :instrument_mismatch))

      wrong_region_run = record_run(n: 62, region: "us")

      assert {:error, findings} =
               Calibration.verify(definition(), %{status: :certified}, wrong_region_run)

      assert Enum.any?(findings, &(&1.finding == :region_mismatch))

      # A host variant whose rows may lack the hash: the verifier's
      # belt-and-suspenders check.
      no_eval_set_run = Map.put(record_run(n: 62), :eval_set_hash, nil)

      assert {:error, findings} =
               Calibration.verify(definition(), %{status: :certified}, no_eval_set_run)

      assert Enum.any?(findings, &(&1.finding == :eval_set_hash_missing))
    end

    test "with a low band, a run whose thresholds overlap refuses" do
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{low_band: :admit_no}})

      run =
        record_run(
          n: 62,
          conformal_thresholds: %{
            "0.016" => earned(%{"threshold" => "0.5", "threshold_low" => "0.6"})
          }
        )

      assert {:error, [finding]} =
               Calibration.verify(definition(), %{status: :certified}, run)

      assert finding.finding == :thresholds_overlap

      run =
        record_run(
          n: 62,
          conformal_thresholds: %{
            "0.016" => earned(%{"threshold" => "0.93", "threshold_low" => "0.12"})
          }
        )

      assert :ok = Calibration.verify(definition(), %{status: :certified}, run)
    end

    test "with no low band, a run whose thresholds overlap verifies" do
      run =
        record_run(
          n: 62,
          conformal_thresholds: %{
            "0.016" => earned(%{"threshold" => "0.5", "threshold_low" => "0.6"})
          }
        )

      assert :ok = Calibration.verify(definition(), %{status: :certified}, run)
    end

    test "a run with no upper threshold at the family's alpha refuses" do
      for thresholds <- [%{}, %{"0.016" => %{"threshold" => "error", "threshold_low" => "0.6"}}] do
        run = record_run(n: 62, conformal_thresholds: thresholds)

        assert {:error, [finding]} =
                 Calibration.verify(definition(), %{status: :certified}, run)

        assert finding.finding == :threshold_missing
      end
    end

    test "a run older than max_age_days refuses" do
      run = record_run(n: 62)

      AshJudgments.TestRepo.query!(
        "UPDATE test_calibration_runs SET started_at = now() - interval '200 days'"
      )

      run = Ash.reload!(run)

      assert {:error, findings} =
               Calibration.verify(definition(), %{status: :certified}, run)

      assert Enum.any?(findings, &(&1.finding == :run_too_old))
    end
  end

  describe "the family TTL override (the AST-89 deferral)" do
    test "defaults: no families config gives the package defaults" do
      config = FamilyConfig.fetch(:some_unknown_family)

      assert config.min_n == 62
      assert config.alpha == 0.016
      assert config.max_age_days == 90
      assert config.ttl == nil
      assert config.min_n_per_class == nil

      assert FamilyConfig.ttl(:some_unknown_family) == nil
    end

    test "host overrides merge over the defaults, atom or string family" do
      Application.put_env(:ash_judgments, :families, %{
        clinic_triage: %{min_n: 200, ttl: 900, min_n_per_class: 40}
      })

      assert FamilyConfig.fetch("clinic_triage").min_n == 200
      assert FamilyConfig.fetch(:clinic_triage).ttl == 900
      assert FamilyConfig.fetch(:clinic_triage).min_n_per_class == 40
      # Untouched keys keep their defaults.
      assert FamilyConfig.fetch(:clinic_triage).alpha == 0.016
      # Other families are unaffected.
      assert FamilyConfig.fetch(:other).ttl == nil
    end

    test "low_band defaults to nil and takes :admit_no or :omit" do
      assert FamilyConfig.fetch(:some_unknown_family).low_band == nil
      assert FamilyConfig.low_band(:some_unknown_family) == nil

      Application.put_env(:ash_judgments, :families, %{
        standards_commenting: %{low_band: :admit_no},
        mdm_match: %{low_band: :omit}
      })

      assert FamilyConfig.low_band(:standards_commenting) == :admit_no
      assert FamilyConfig.low_band("mdm_match") == :omit
    end

    test "any other low_band raises when the config is read" do
      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{low_band: :admit_yes}})

      assert_raise ArgumentError, ~r/low_band of family :clinic_triage/, fn ->
        FamilyConfig.fetch(:clinic_triage)
      end

      Application.put_env(:ash_judgments, :families, %{clinic_triage: %{low_band: "omit"}})

      assert_raise ArgumentError, ~r/must be :admit_no, :omit or nil/, fn ->
        FamilyConfig.low_band(:clinic_triage)
      end
    end

    test "the override changes cache freshness — a within-TTL record misses when ttl is 0" do
      Application.put_env(:ash_judgments, :families, %{clinic_notes: %{ttl: 0}})

      record = record_observation()

      key = %{
        state_digest: record.state_digest,
        model_digest: record.model_digest,
        runtime_version: record.runtime_version,
        wire_question_hash: record.wire_question_hash,
        zone_id: :ca
      }

      # The QUESTION's ttl is 3600 — within-TTL, a hit…
      assert AshJudgments.Cache.lookup_live(
               AshJudgments.Test.Judgment,
               AshJudgments.Ledger.cache_key(key),
               3600
             )

      # …but the family's override (ttl 0) expires everything: no hit.
      refute AshJudgments.Cache.lookup_live(
               AshJudgments.Test.Judgment,
               AshJudgments.Ledger.cache_key(key),
               0
             )

      # And the judge reads the override (a 0-second family ttl on
      # clinic_notes would turn every lookup into a miss).
      assert AshJudgments.Calibration.FamilyConfig.ttl(:clinic_notes) == 0
    end

    defp record_observation do
      AshJudgments.Test.Judgment
      |> Ash.Changeset.for_create(:record,
        question_id: "judgment:v0:X#judgments/y",
        question_hash: "sha256:" <> String.duplicate("a", 64),
        question_version: 1,
        family: "clinic_notes",
        subject_type: "AshJudgments.Test.Note",
        subject_id: "n1",
        state_digest: Canonical.digest(%{"x" => 1}),
        answer_kind: :noul,
        value: nil,
        probabilities: %{"true" => "0.9", "false" => "0.1"},
        confidence: Decimal.new("0.9"),
        model_spec_requested: "typesafe:test-model",
        model_version: "test-model-1.0.0",
        model_digest: @digest,
        runtime_version: "0.7.5",
        profile: "test_local",
        latency_us: 1,
        mode: :live
      )
      |> Ash.create!()
    end
  end
end
