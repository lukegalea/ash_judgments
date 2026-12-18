# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.AcceptanceLedgerTest do
  @moduledoc """
  `AshJudgments.Acceptance.Ledger` (issue #56): an acceptance judge's decisions
  and verdicts recorded through the host's judgment ledger resource.
  """

  use ExUnit.Case, async: false

  import AshJudgments.Test.ProfileHelpers

  require Ash.Query

  @moduletag :db

  alias AshJudgments.Acceptance
  alias AshJudgments.Acceptance.Ledger
  alias AshJudgments.Test.Judgment

  @fake AshJudgments.AcceptanceFakeReqLLM

  setup :configure_stack

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo)
    put_test_env(%{"JUDGE_BASE_URL" => "http://127.0.0.1:11435", "JUDGE_API_KEY" => "local"})
    :ok
  end

  test "configure needs a ledger resource with a :record action" do
    assert {:error, {:invalid_config, _}} = Ledger.configure([])
    assert {:error, {:invalid_config, _}} = Ledger.configure(resource: String)
    assert {:ok, %{resource: Judgment}} = Ledger.configure(resource: Judgment)
  end

  test "a judged criterion's decisions and verdict land in the host's ledger" do
    {:ok, judge} =
      AshAcceptance.Judge.load(
        embedder: {AshJudgments.AcceptanceStubEmbedder, []},
        reranker: {AshJudgments.AcceptanceStubEmbedder, []},
        decider: {Acceptance, profile: :test_local, req_llm: @fake},
        verdicter: {Acceptance, profile: :test_local, req_llm: @fake},
        ledger: {Ledger, resource: Judgment, residency: :in_cluster}
      )

    # Ready records each component's identity, which every entry carries.
    {:ok, judge} = AshAcceptance.Judge.ready(judge)

    query = %{
      kind: :judged,
      criterion: "DOC-1/AC-1",
      version: 1,
      observation: "judged",
      claim: "The export is documented.",
      locale: nil
    }

    atoms = [
      AshAcceptance.Evidence.Atom.new(
        %{run: "r1", journey: "agent:a", locale: "en", key: "answer"},
        :answer,
        "README: export section",
        nil
      )
    ]

    assert {:ok, %{"model_verdict" => "supports"}} =
             AshAcceptance.Cascade.run(judge, query, atoms, %{
               tree: %{"commit" => "abc", "id" => "t1"},
               figure: fn _ -> {:error, :none} end,
               never_admit: false
             })

    rows =
      Judgment
      |> Ash.Query.filter(subject_id == "DOC-1/AC-1")
      |> Ash.read!(authorize?: false)

    decision = Enum.find(rows, &(&1.answer_kind == :choice))
    verdict = Enum.find(rows, &(&1.answer_kind == :evidence))

    assert decision.question_id == "ash_acceptance:DOC-1/AC-1#judged"
    assert decision.family == "ash_acceptance"
    assert decision.subject_type == "criterion"
    assert decision.predicate_id == "judged"
    assert decision.question_version == 1
    assert decision.value == "supports"
    assert decision.probabilities["supports"] == "0.8"
    assert decision.profile == "decision"
    assert decision.model_version == "test-model"
    assert decision.runtime_version == "ash_judgments:test_local"
    assert decision.run_id == "r1"
    assert decision.atom_ids == [hd(atoms).id]
    assert decision.state_ref["band"]
    assert decision.cache_key && decision.record_hash

    assert verdict.value == "supports"
    assert verdict.profile == "generative"
    assert verdict.state_ref["cited_ids"] == [hd(atoms).id]
    assert verdict.state_ref["tree"] == %{"commit" => "abc", "id" => "t1"}
    assert verdict.state_ref["reason"] =~ "supports"
  end

  test "a certified band table admits the instruments' answer, and the rows record it" do
    {:ok, judge} =
      AshAcceptance.Judge.load(
        embedder: {AshJudgments.AcceptanceStubEmbedder, []},
        reranker: {AshJudgments.AcceptanceStubEmbedder, []},
        decider: {Acceptance, profile: :test_local, req_llm: @fake, concurrency: 1},
        verdicter: {Acceptance, profile: :test_local, req_llm: @fake},
        ledger: {Ledger, resource: Judgment},
        band_table: %AshAcceptance.Bands{
          version: "SYNTHETIC-bt-1",
          certified_by: "SYNTHETIC qa lead"
        }
      )

    {:ok, judge} = AshAcceptance.Judge.ready(judge)

    run =
      AshAcceptance.AgentRun.new!(%{
        "id" => "r2",
        "agent" => "builder",
        "status" => "completed",
        "answer" => "README: export section"
      })

    criterion = %{"id" => "DOC-2/AC-1", "version" => 1, "wording" => "The export is documented."}

    assert {:ok, %{"verdict" => "met", "judged" => [%{"band" => "admitted"}]}} =
             AshAcceptance.AgentRun.Judged.verdict(judge, criterion, [run])

    verdict =
      Judgment
      |> Ash.Query.filter(subject_id == "DOC-2/AC-1" and answer_kind == :evidence)
      |> Ash.read_one!(authorize?: false)

    assert verdict.state_ref["band"] == "admitted"
    assert verdict.state_ref["band_table_version"] == "SYNTHETIC-bt-1"
  end

  test "a create the ledger refuses is an error, never :ok" do
    {:ok, conf} = Ledger.configure(resource: Judgment)

    assert {:error, _} =
             Ledger.record(conf, %{
               "question_id" => "ash_acceptance:X#judged",
               "question_hash" => "h",
               "question_version" => 1,
               "family" => "ash_acceptance",
               "answer_kind" => "verdict",
               "value" => "insufficient",
               "profile" => "generative"
             })
  end

  test "the tenant and actor reach the create" do
    {:ok, conf} = Ledger.configure(resource: Judgment, tenant: "t1", actor: %{id: "a"})

    assert conf.tenant == "t1"
    assert conf.actor == %{id: "a"}
    assert conf.authorize? == :error

    assert {:ok, %{authorize?: {:ok, false}}} =
             Ledger.configure(resource: Judgment, authorize?: false)
  end
end
