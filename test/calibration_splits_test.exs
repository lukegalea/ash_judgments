# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Calibration.SplitsTest do
  @moduledoc """
  The split discipline (ADR 0041/0047): deterministic draws, stable
  digests, the partition refusals, the publish-time findings, and the
  additive columns on the run and sample rows.
  """

  use ExUnit.Case, async: false

  alias AshJudgments.Calibration
  alias AshJudgments.Calibration.Splits
  alias AshJudgments.Registry.Canonical

  @digest "sha256:" <> String.duplicate("b", 64)
  @question_hash "sha256:" <> String.duplicate("a", 64)
  @eval_set_hash "sha256:" <> String.duplicate("e", 64)

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo, sandbox: false)

    for table <- ~w(test_calibration_runs test_calibration_samples) do
      AshJudgments.TestRepo.query!("DELETE FROM " <> table)
    end

    :ok
  end

  describe "audit?/3" do
    test "draws about the declared share, the same keys every time" do
      keys = for i <- 1..10_000, do: "candidate-#{i}"
      drawn = Enum.filter(keys, &Splits.audit?(&1, 500, salt: "s"))

      # 5% of 10,000 is 500; three standard deviations is about 65.
      assert_in_delta length(drawn), 500, 65
      assert drawn == Enum.filter(keys, &Splits.audit?(&1, 500, salt: "s"))
    end

    test "a key drawn at one rate is drawn at every higher rate" do
      for i <- 1..500 do
        key = "candidate-#{i}"
        draw = Splits.audit_draw(key, salt: "s")
        assert Splits.audit?(key, draw + 1, salt: "s")
        refute Splits.audit?(key, draw, salt: "s")
      end
    end

    test "draws nothing at 0 and everything at 10,000" do
      refute Enum.any?(1..1_000, &Splits.audit?("k-#{&1}", 0))
      assert Enum.all?(1..1_000, &Splits.audit?("k-#{&1}", 10_000))
    end

    test "does not follow the split draw for the same key and salt" do
      keys = for i <- 1..4_000, do: "candidate-#{i}"
      drawn = Enum.filter(keys, &Splits.audit?(&1, 2_500, salt: "s"))

      # A quarter of every split is drawn, not one split wholesale.
      for split <- [:optimise, :calibration, :test] do
        in_split = Enum.filter(keys, &(Splits.assign_split(&1, salt: "s") == split))
        share = Enum.count(in_split, &(&1 in drawn)) / length(in_split)
        assert_in_delta share, 0.25, 0.06
      end
    end

    test "refuses a rate outside 0..10,000 and a blank key" do
      assert_raise ArgumentError, fn -> Splits.audit?("k", 10_001) end
      assert_raise ArgumentError, fn -> Splits.audit?("k", -1) end
      assert_raise ArgumentError, fn -> Splits.audit?("k", 0.02) end
      assert_raise ArgumentError, fn -> Splits.audit_draw("") end
    end
  end

  describe "assign_split/2" do
    test "is deterministic and honours the weights" do
      draws =
        for i <- 1..2_000 do
          Splits.assign_split("verdict-#{i}", salt: "s")
        end

      assert Enum.uniq(draws) |> Enum.sort() == [:calibration, :optimise, :test]
      # The default weights: roughly a quarter optimise, half calibration.
      optimise = Enum.count(draws, &(&1 == :optimise))
      calibration = Enum.count(draws, &(&1 == :calibration))
      assert optimise > 300 and optimise < 700
      assert calibration > 800 and calibration < 1_200
      # Same key, same salt: same split, always.
      assert Splits.assign_split("a", salt: "s") == Splits.assign_split("a", salt: "s")
    end

    test "never draws :audit" do
      draws = for i <- 1..500, do: Splits.assign_split("audit-check-#{i}")
      assert :audit not in draws
    end

    test "raises on a blank key and on invalid weights" do
      assert_raise ArgumentError, ~r/non-empty string/, fn -> Splits.assign_split("") end
      assert_raise ArgumentError, ~r/non-empty string/, fn -> Splits.assign_split(nil) end

      assert_raise ArgumentError, ~r/summing to 100/, fn ->
        Splits.assign_split("a", weights: [optimise: 10, calibration: 10, test: 10])
      end

      assert_raise ArgumentError, ~r/summing to 100/, fn ->
        Splits.assign_split("a", weights: [optimise: -1, calibration: 101, test: 0])
      end
    end

    test "explicit held-out weights carve two splits that cover everything" do
      weights = [optimise: 60, calibration: 40, test: 0]

      draws =
        for i <- 1..1_000 do
          Splits.assign_split("mdm-#{i}", weights: weights)
        end

      assert :test not in draws
      assert Enum.count(draws, &(&1 == :optimise)) > 400
      assert Enum.count(draws, &(&1 == :calibration)) > 200
    end
  end

  describe "split_digest/1" do
    test "is stable over order and duplicates" do
      a = Splits.split_digest(["b", "a", "b"])
      b = Splits.split_digest(["a", "b"])
      assert a == b
      assert String.starts_with?(a, "sha256:")
      assert Splits.split_digest(["a", "b"]) != Splits.split_digest(["a", "c"])
      assert Splits.split_digest([1, 2]) == Splits.split_digest(["1", "2"])
    end
  end

  describe "verify_disjoint/2" do
    test "accepts disjoint sets and names the overlap" do
      assert :ok = Splits.verify_disjoint(["a", "b"], ["c", "d"])
      assert :ok = Splits.verify_disjoint([], ["c"])

      assert {:error, {:split_overlap, ["a", "b"]}} =
               Splits.verify_disjoint(["b", "a", "z"], ["b", "a", "q"])
    end
  end

  describe "partition_eval_pairs/2" do
    test "a legacy unsplit document passes through untouched" do
      pairs = [%{"id" => "1"}, %{"id" => "2"}]
      doc = %{"pairs" => pairs}

      assert {:ok, %{pairs: ^pairs, manifest: nil}} = Splits.partition_eval_pairs(pairs, doc)
    end

    test "an annotated document isolates the calibration split with a manifest" do
      pairs = [
        %{"id" => "o1", "split" => "optimise"},
        %{"id" => "o2", "split" => "optimise"},
        %{"id" => "c1", "split" => "calibration"},
        %{"id" => "c2", "split" => "calibration"},
        %{"id" => "t1", "split" => "test"},
        %{"id" => "a1", "split" => "audit"}
      ]

      doc = %{"pairs" => pairs}

      assert {:ok, %{pairs: calibration, manifest: manifest}} =
               Splits.partition_eval_pairs(pairs, doc)

      assert [%{"id" => "c1"}, %{"id" => "c2"}] = calibration
      assert manifest["disjoint"] == true
      assert manifest["optimise_split_hash"] == Splits.split_digest(["o1", "o2"])
      assert manifest["calibration_split_hash"] == Splits.split_digest(["c1", "c2"])
      assert manifest["test_split_hash"] == Splits.split_digest(["t1"])
      assert manifest["audit_split_hash"] == Splits.split_digest(["a1"])

      assert manifest["counts"] == %{
               "optimise" => 2,
               "calibration" => 2,
               "test" => 1,
               "audit" => 1
             }
    end

    test "document-level optimise ids carve the split out of unannotated pairs" do
      pairs = [%{"id" => "1"}, %{"id" => "2"}, %{"id" => "3"}]
      doc = %{"pairs" => pairs, "optimise_ids" => ["2"]}

      assert {:ok, %{pairs: calibration, manifest: manifest}} =
               Splits.partition_eval_pairs(pairs, doc)

      # The optimise id is carved out of the calibration split.
      assert calibration == [%{"id" => "1"}, %{"id" => "3"}]
      assert manifest["optimise_split_hash"] == Splits.split_digest(["2"])
      assert manifest["calibration_split_hash"] == Splits.split_digest(["1", "3"])
      assert manifest["counts"]["calibration"] == 2
    end

    test "refuses mixed annotations, invalid splits, overlaps and collisions" do
      mixed = [%{"id" => "1", "split" => "optimise"}, %{"id" => "2"}]

      assert {:error, :mixed_split_annotations} =
               Splits.partition_eval_pairs(mixed, %{"pairs" => mixed})

      invalid = [%{"id" => "1", "split" => "training"}]

      assert {:error, {:invalid_split, "training"}} =
               Splits.partition_eval_pairs(invalid, %{"pairs" => invalid})

      overlap = [
        %{"id" => "1", "split" => "optimise"},
        %{"id" => "1", "split" => "calibration"}
      ]

      assert {:error, {:split_overlap, ["1"]}} =
               Splits.partition_eval_pairs(overlap, %{"pairs" => overlap})

      no_calibration = [%{"id" => "1", "split" => "optimise"}]

      assert {:error, :empty_calibration_split} =
               Splits.partition_eval_pairs(no_calibration, %{"pairs" => no_calibration})

      pairs = [%{"id" => "c1", "split" => "calibration"}]
      collision = %{"pairs" => pairs, "optimise_split_hash" => Splits.split_digest(["c1"])}

      assert {:error, :optimise_calibration_hash_collision} =
               Splits.partition_eval_pairs(pairs, collision)
    end
  end

  describe "verify_calibration_run/2" do
    test "passes a run with no split metadata" do
      assert :ok = Splits.verify_calibration_run(nil, nil)
      assert :ok = Splits.verify_calibration_run(%{metrics: %{}}, nil)
    end

    test "refuses a non-disjoint manifest or certification" do
      run = %{metrics: %{"splits" => %{"disjoint" => false}}}
      assert {:error, [finding]} = Splits.verify_calibration_run(run, nil)
      assert finding.finding == :optimise_split_not_disjoint

      certification = %{verification: %{"optimise_split_disjoint" => false}}
      assert {:error, findings} = Splits.verify_calibration_run(nil, certification)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))
    end

    test "refuses an optimise hash that collides with the calibration split or eval set" do
      hash = "sha256:optimise"

      run = %{
        eval_set_hash: "sha256:eval",
        metrics: %{
          "splits" => %{
            "disjoint" => true,
            "optimise_split_hash" => hash,
            "calibration_split_hash" => hash
          }
        }
      }

      assert {:error, findings} = Splits.verify_calibration_run(run, nil)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))

      run = %{
        eval_set_hash: hash,
        metrics: %{"splits" => %{"disjoint" => true, "optimise_split_hash" => hash}}
      }

      assert {:error, findings} = Splits.verify_calibration_run(run, nil)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))

      clean = %{
        eval_set_hash: "sha256:eval",
        metrics: %{"splits" => %{"disjoint" => true, "optimise_split_hash" => hash}}
      }

      assert :ok = Splits.verify_calibration_run(clean, nil)
    end
  end

  ## The additive columns on the rows (the test host's fragment store).

  defp run_attrs(overrides) do
    Keyword.merge(
      [
        family: "clinic_triage",
        question_hashes: [@question_hash],
        model_version: "test-model-1.0.0",
        model_digest: @digest,
        runtime_version: "0.7.5",
        eval_set_hash: @eval_set_hash,
        region: "ca",
        n: 62,
        n_per_class: %{"urgent" => 2, "routine" => 1},
        metrics: %{"ece" => "0.02", "brier" => "0.08"},
        ece: "0.02",
        brier: "0.08",
        conformal_thresholds: %{"0.016" => earned(%{"threshold" => "0.93"})},
        source: :eval_set,
        created_by: "harness",
        result: :no_table
      ],
      overrides
    )
  end

  defp record_run(overrides \\ []) do
    AshJudgments.Test.CalibrationRun
    |> Ash.Changeset.for_create(:record, run_attrs(overrides))
    |> Ash.create!()
  end

  describe "the split columns on the run and sample rows" do
    test "a legacy run records and verifies exactly as before" do
      run = record_run()
      assert run.split_manifest == nil
      assert run.optimise_split_hash == nil
      assert :ok = Calibration.verify(definition(), %{status: :certified}, run)
    end

    test "a recorded manifest is hashed into record_hash with the other inputs" do
      manifest = %{
        "disjoint" => true,
        "calibration_split_hash" => Splits.split_digest(["c1"]),
        "optimise_split_hash" => Splits.split_digest(["o1"]),
        "test_split_hash" => nil,
        "audit_split_hash" => nil,
        "counts" => %{"optimise" => 1, "calibration" => 1}
      }

      run = record_run(split_manifest: manifest)
      assert run.split_manifest == manifest

      # The same inputs rebuild the same hash (law 2); the id is excluded,
      # so a fresh id carrying identical content hashes identically.
      replayed = record_run(split_manifest: manifest)
      assert replayed.record_hash == run.record_hash

      # ... and the manifest is part of those inputs: a different manifest
      # mints a different hash.
      other = record_run(split_manifest: %{"disjoint" => false})
      assert other.record_hash != run.record_hash
    end

    test "verify/3 refuses a run whose split manifest is not disjoint" do
      run =
        record_run(
          metrics: %{
            "ece" => "0.02",
            "brier" => "0.08",
            "splits" => %{"disjoint" => false}
          }
        )

      assert {:error, findings} = Calibration.verify(definition(), %{status: :certified}, run)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))
    end

    test "verify/3 refuses an optimise hash colliding with the calibration split or eval set" do
      hash = Splits.split_digest(["c1"])

      run =
        record_run(
          metrics: %{
            "ece" => "0.02",
            "brier" => "0.08",
            "splits" => %{
              "disjoint" => true,
              "optimise_split_hash" => hash,
              "calibration_split_hash" => hash
            }
          }
        )

      assert {:error, findings} = Calibration.verify(definition(), %{status: :certified}, run)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))

      run = record_run(eval_set_hash: hash, optimise_split_hash: hash)

      assert {:error, findings} = Calibration.verify(definition(), %{status: :certified}, run)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))
    end

    test "verify/3 refuses a certification whose verification says non-disjoint" do
      certification = %{status: :certified, verification: %{"optimise_split_disjoint" => false}}

      assert {:error, findings} =
               Calibration.verify(definition(), certification, record_run())

      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))
    end

    test "verify/3 passes a run with a clean disjoint manifest" do
      hash = Splits.split_digest(["c1"])
      other = Splits.split_digest(["o1"])

      run =
        record_run(
          optimise_split_hash: other,
          metrics: %{
            "ece" => "0.02",
            "brier" => "0.08",
            "splits" => %{
              "disjoint" => true,
              "optimise_split_hash" => other,
              "calibration_split_hash" => hash
            }
          }
        )

      assert :ok = Calibration.verify(definition(), %{status: :certified}, run)
    end

    test "a sample records the split columns" do
      sample =
        AshJudgments.Test.CalibrationSample
        |> Ash.Changeset.for_create(:record,
          family: "clinic_triage",
          question_hash: @question_hash,
          model_digest: @digest,
          runtime_version: "0.7.5",
          region: "ca",
          observation_id: Ash.UUID.generate(),
          pair_digest: Canonical.digest({Ash.UUID.generate(), true}),
          gold_label_digest: Canonical.digest(true),
          split_manifest: %{"disjoint" => true},
          optimise_split_hash: Splits.split_digest(["o1"])
        )
        |> Ash.create!()

      assert sample.split_manifest == %{"disjoint" => true}
      assert sample.optimise_split_hash == Splits.split_digest(["o1"])
    end
  end

  # A recorded entry at α with the admitted counts of a table that admits
  # cleanly (the same shape calibration_test's verifier fixtures use).
  defp earned(thresholds) do
    Map.merge(
      %{"admitted_yes" => "60", "admitted_yes_false" => "0", "n_yes" => "60"},
      thresholds
    )
  end

  defp definition do
    %{
      family: "clinic_triage",
      model_digest: @digest,
      runtime_version: "0.7.5",
      region: "ca"
    }
  end
end
