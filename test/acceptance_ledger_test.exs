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

  # The answer and the ledger row of a criterion judged on `reply`, under a certified
  # table that admits at 0.5 or more. The judge is made ready first: a broken reply to
  # its canary would stop it there.
  defp judged(id, reply) do
    {:ok, judge} =
      AshAcceptance.Judge.load(
        embedder: {AshJudgments.AcceptanceStubEmbedder, []},
        reranker: {AshJudgments.AcceptanceStubEmbedder, []},
        decider: {Acceptance, profile: :test_local, req_llm: @fake, concurrency: 1},
        verdicter: {Acceptance, profile: :test_local, req_llm: @fake},
        ledger: {Ledger, resource: Judgment},
        band_table: %AshAcceptance.Bands{
          version: "SYNTHETIC-bt-1",
          certified_by: "SYNTHETIC qa lead",
          min_confidence: 0.5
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

    criterion = %{"id" => id, "version" => 1, "wording" => "The export is documented."}
    Process.put(:verdict, reply)
    answer = AshAcceptance.AgentRun.Judged.verdict(judge, criterion, [run])
    Process.delete(:verdict)
    {answer, verdict_row(id)}
  end

  defp verdict_row(id) do
    Judgment
    |> Ash.Query.filter(subject_id == ^id and answer_kind == :evidence)
    |> Ash.read_one!(authorize?: false)
  end

  defp verdict_reply(confidence),
    do: Map.merge(%{"choice" => "supports", "probabilities" => %{"supports" => 1.0}}, confidence)

  test "a certified band table admits an answer at its minimum or more, and the row records it" do
    for {confidence, id} <- [{0.9, "DOC-2/AC-1"}, {0.5, "DOC-2/AC-2"}] do
      assert {{:ok, %{"verdict" => "met", "judged" => [%{"band" => "admitted"} = result]}}, row} =
               judged(id, verdict_reply(%{"confidence" => confidence}))

      assert result["confidence"] == confidence
      assert row.state_ref["band"] == "admitted"
      assert row.state_ref["band_table_version"] == "SYNTHETIC-bt-1"
      assert Decimal.equal?(row.confidence, Decimal.from_float(confidence))
    end
  end

  test "an answer below the minimum goes to a person, and the row keeps its confidence" do
    assert {{:ok, %{"verdict" => "review", "judged" => [%{"band" => "review"}]}}, row} =
             judged("DOC-3/AC-1", verdict_reply(%{"confidence" => 0.41}))

    assert row.state_ref["band"] == "review"
    refute Map.has_key?(row.state_ref, "band_table_version")
    assert Decimal.equal?(row.confidence, Decimal.new("0.41"))
  end

  test "a reply with no usable confidence, or none at all, is never met and records no verdict" do
    for {reply, n} <-
          Enum.with_index([
            verdict_reply(%{}),
            verdict_reply(%{"confidence" => nil}),
            verdict_reply(%{"confidence" => "0.95"}),
            verdict_reply(%{"confidence" => 1.5}),
            :omit
          ]) do
      assert {{:error, %AshAcceptance.Judge.Stop{}}, nil} = judged("DOC-4/AC-#{n}", reply)
    end
  end

  describe "the kind of the digest a row records" do
    @digest "sha256:" <> String.duplicate("a", 64)

    # The decision and the verdict row of a criterion judged by a profile that
    # declares `attrs`.
    defp rows_of(id, attrs) do
      put_stack_env(:profiles, [
        Keyword.merge(
          [
            name: :test_local,
            model: "test-model",
            base_url: {:system, "JUDGE_BASE_URL"},
            api_key: {:system, "JUDGE_API_KEY", "local"},
            residency: :in_cluster,
            region: :ca
          ],
          attrs
        )
      ])

      assert {{:ok, _answer}, _verdict} = judged(id, verdict_reply(%{"confidence" => 0.9}))

      rows =
        Judgment
        |> Ash.Query.filter(subject_id == ^id)
        |> Ash.read!(authorize?: false)

      assert MapSet.new(rows, & &1.answer_kind) == MapSet.new([:choice, :evidence])
      rows
    end

    test "is behavioural when a digest source computed it, pinned or not" do
      source = {AshJudgments.Test.DigestSource, result: {:ok, @digest}}

      for {attrs, id} <- [
            {[digest_source: source], "DOC-6/AC-1"},
            {[digest_source: source, digest: @digest], "DOC-6/AC-2"}
          ],
          row <- rows_of(id, attrs) do
        assert row.model_digest == @digest
        assert row.model_digest_kind == :behavioural
      end
    end

    test "is not claimed for a weights digest, or for no digest" do
      for {attrs, digest, id} <- [
            {[digest: @digest], @digest, "DOC-7/AC-1"},
            {[], nil, "DOC-7/AC-2"}
          ],
          row <- rows_of(id, attrs) do
        assert row.model_digest == digest
        assert row.model_digest_kind == nil
      end
    end
  end

  test "a digest whose profile is not configured is refused, never recorded as a weights digest" do
    entry = %{"model_digest" => "sha256:aaaa", "runtime_version" => "ash_judgments:gone"}

    assert_raise AshJudgments.Profile.ProfileNotFound, ~r/gone/, fn -> Ledger.inputs(entry) end

    # Another component's digest, and an entry with none, need no profile.
    refute Map.has_key?(
             Ledger.inputs(%{entry | "runtime_version" => "other"}),
             :model_digest_kind
           )

    refute Map.has_key?(Ledger.inputs(%{entry | "model_digest" => nil}), :model_digest_kind)
  end

  test "a verdict entry recorded with no confidence still records and reads back" do
    {:ok, conf} = Ledger.configure(resource: Judgment)

    entry = %{
      "question_id" => "ash_acceptance:DOC-5/AC-1#judged",
      "question_hash" => "h",
      "question_version" => 1,
      "family" => "ash_acceptance",
      "subject_type" => "criterion",
      "subject_id" => "DOC-5/AC-1",
      "predicate_id" => "judged",
      "answer_kind" => "verdict",
      "value" => "supports",
      "confidence" => nil,
      "reason" => "the instrument answered supports (confidence 0.9)",
      "cited_ids" => ["A1"],
      "atom_ids" => ["A1"],
      "state_digest" => "d",
      "profile" => "generative",
      "band" => "review",
      "run_ids" => ["r1"]
    }

    assert :ok = Ledger.record(conf, entry)
    row = verdict_row("DOC-5/AC-1")
    assert row.value == "supports"
    assert row.confidence == nil
    assert row.state_ref["band"] == "review"
  end

  test "a row keeps the instrument its entry names, and is otherwise what it was" do
    {:ok, conf} = Ledger.configure(resource: Judgment)

    entry = fn id, more ->
      Map.merge(
        %{
          "question_id" => "ash_acceptance:#{id}#judged",
          "question_hash" => "h",
          "question_version" => 1,
          "family" => "ash_acceptance",
          "subject_type" => "criterion",
          "subject_id" => id,
          "predicate_id" => "judged",
          "answer_kind" => "verdict",
          "value" => "supports",
          "atom_ids" => ["A1"],
          "state_digest" => "d",
          "profile" => "generative",
          "band" => "review",
          "run_ids" => ["r1"]
        },
        more
      )
    end

    assert :ok = Ledger.record(conf, entry.("DOC-8/AC-1", %{"instrument" => "chat-completions"}))
    named = verdict_row("DOC-8/AC-1")

    assert named.state_ref == %{
             "band" => "review",
             "run_ids" => ["r1"],
             "instrument" => "chat-completions"
           }

    # No instrument, or a nil one: no key, and the hash an earlier version gave this entry.
    for more <- [%{}, %{"instrument" => nil}] do
      inputs = Ledger.inputs(entry.("DOC-8/AC-2", more))
      assert inputs.state_ref == %{"band" => "review", "run_ids" => ["r1"]}
    end

    assert :ok = Ledger.record(conf, entry.("DOC-8/AC-2", %{}))

    assert verdict_row("DOC-8/AC-2").record_hash ==
             "sha256:c757b3fa3af99d1c1a10fff8563d5c11c3d229a87fe5f73e41a9360939b22522"

    # The instrument changes nothing but `state_ref`.
    assert Map.delete(Ledger.inputs(entry.("X", %{"instrument" => "i"})), :state_ref) ==
             Map.delete(Ledger.inputs(entry.("X", %{})), :state_ref)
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
