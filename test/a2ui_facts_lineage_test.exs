# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: MIT

defmodule AshJudgments.A2uiFactsLineageTest do
  @moduledoc """
  The facts surface's `:lineage` (`AshJudgments.A2ui.Facts`): a row selects its fact, and the selected fact's lineage
  is listed under the table, one row per step of `AshJudgments.Explain.fact/3` and one per typed gap, read from the
  test host's banding and ledger. A link that is not there reads as a gap, never as a blank.
  """

  use ExUnit.Case, async: false

  @moduletag :db

  alias AshJudgments.Registry.Canonical
  alias AshJudgments.Test.A2ui
  alias AshJudgments.Test.Banding
  alias AshJudgments.Test.Fact
  alias AshJudgments.Test.Judgment

  @subject %{"type" => "AshJudgments.Test.Note", "id" => "note-lineage"}

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo, sandbox: false)

    for table <- ~w(test_judgments test_bandings test_facts test_event_log) do
      AshJudgments.TestRepo.query!("DELETE FROM " <> table)
    end

    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo)
    region = Application.get_env(:ash_judgments, :region)
    Application.put_env(:ash_judgments, :region, :ca)
    Application.put_env(:ash_judgments, :ledger, Judgment)
    Application.put_env(:ash_judgments, :facts, Fact)

    on_exit(fn ->
      # :region is stack config from config/test.exs: restore it, never delete it.
      Application.put_env(:ash_judgments, :region, region || :ca)
      for key <- [:ledger, :facts], do: Application.delete_env(:ash_judgments, key)
    end)

    :ok
  end

  test "without :lineage the surface has no fact context and no lineage table" do
    view = AshA2ui.ResolvedView.resolve(A2ui.FactsUI)
    assert view.contexts == %{}
    refute inspect(AshA2ui.Info.build_surface(A2ui.FactsUI)) =~ "Where this fact came from"
  end

  test "with :lineage, each row selects its fact, and the lineage table waits for one" do
    messages = AshA2ui.Info.build_surface(A2ui.FactsLineageUI)
    encoded = JSON.encode!(messages)

    assert encoded =~ "Where this fact came from"
    refute encoded =~ "No Table records yet"
    assert Map.has_key?(AshA2ui.ResolvedView.resolve(A2ui.FactsLineageUI).contexts, :fact)
    assert lineage_rows(%{}) == []
  end

  test "a fact with its whole chain lists every step, the instrument and the atoms" do
    atom_id = Ash.UUID.generate()
    judgment = judgment!(atom_ids: [atom_id])
    banding = banding!(judgment)
    fact = fact!(banding.id)

    rows = lineage_rows(%{"fact" => fact.id})

    assert Enum.map(rows, & &1["what"]) == [
             "was_generated_by",
             "was_derived_from",
             "was_associated_with",
             "was_derived_from",
             # the banding names an evaluation the test host does not read
             "not_recorded"
           ]

    assert Enum.map(rows, & &1["_values"]["kind"]) == ~w(step step step step gap)
    assert Enum.at(rows, 4)["_badge_kind"] == "Gap"
    assert Enum.at(rows, 2)["by"] == "test-model-1.0.0"
    assert Enum.at(rows, 3)["from"] =~ "/addressed_atom/" <> atom_id
  end

  test "a judgment that cites no atoms reads as a gap: no evidence recorded" do
    banding = banding!(judgment!(atom_ids: []))
    fact = fact!(banding.id)

    rows = lineage_rows(%{"fact" => fact.id})
    gaps = Enum.filter(rows, &(&1["_values"]["kind"] == "gap"))

    assert Enum.any?(
             gaps,
             &(&1["summary"] == "no evidence recorded: the judgment cites no atoms")
           )

    refute Enum.any?(rows, &(&1["what"] in [nil, ""]))
  end

  test "an admission whose banding is not there is a gap, never an empty lineage" do
    fact = fact!(Ash.UUID.generate())

    assert [%{"what" => "not_recorded", "summary" => summary}] =
             lineage_rows(%{"fact" => fact.id})

    assert summary == "the banding behind this admission is not available"
  end

  # The lineage table's rows in the surface's data model, with `ids` selected.
  defp lineage_rows(ids) do
    state = AshA2ui.Info.context_state_for(A2ui.FactsLineageUI, ids, authorize?: false)

    %{"updateDataModel" => %{"path" => "/", "value" => model}} =
      A2ui.FactsLineageUI
      |> AshA2ui.Info.build_data_model(context_state: state, authorize?: false)
      |> JSON.encode!()
      |> JSON.decode!()

    get_in(model, ["records", "lineage"]) || []
  end

  defp judgment!(overrides) do
    Judgment
    |> Ash.Changeset.for_create(
      :record,
      Keyword.merge(
        [
          question_id:
            "judgment:v0:AshJudgments.Test.Note#judgments/comments_are_durable_facts_only",
          question_hash: "sha256:" <> String.duplicate("a", 64),
          question_version: 1,
          family: "standards_commenting",
          subject_type: @subject["type"],
          subject_id: @subject["id"],
          state_digest: Canonical.digest(Canonical.encode(%{"text" => "synthetic"})),
          answer_kind: :noul,
          value: nil,
          probabilities: %{"true" => "0.91", "false" => "0.09"},
          model_spec_requested: "typesafe:test-model",
          model_version: "test-model-1.0.0",
          model_digest: "sha256:" <> String.duplicate("b", 64),
          runtime_version: "0.9.0",
          profile: "test_local"
        ],
        overrides
      )
    )
    |> Ash.create!()
  end

  defp banding!(judgment) do
    Banding
    |> Ash.Changeset.for_create(:record, %{
      observation_ids: [judgment.id],
      band: :admit,
      reason_code: "above_conformal_threshold",
      matched_rule_ids: ["rule_admit"],
      band_table: %{
        "definition_key" => "judgments_band_standards_commenting",
        "definition_version" => "1"
      },
      decision_evaluation_id: Ash.UUID.generate(),
      inputs: %{"family" => "standards_commenting"},
      mode: :live
    })
    |> Ash.create!()
  end

  defp fact!(admission_id) do
    {:ok, :materialised} =
      AshJudgments.Facts.Materialiser.materialise(%{
        result: :admitted,
        subject: @subject,
        predicate: "follow_up_needed",
        value: true,
        holds: true,
        grade: :grant,
        admission_id: admission_id,
        subject_state_digest: "sha256:" <> String.duplicate("1", 64)
      })

    [fact] =
      Fact
      |> Ash.Query.for_read(:for_subject, %{subject: @subject, predicate: "follow_up_needed"})
      |> Ash.read!()

    fact
  end
end
