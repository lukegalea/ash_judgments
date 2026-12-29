# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.AcceptanceTest do
  @moduledoc """
  `AshJudgments.Acceptance`: this package's instruments as an `ash_acceptance`
  judge's decider and verdicter, over a stand-in wire.
  """

  use ExUnit.Case, async: false

  import AshJudgments.Test.ProfileHelpers

  alias AshJudgments.Acceptance

  @fake AshJudgments.AcceptanceFakeReqLLM

  setup :configure_stack

  setup do
    put_test_env(%{"JUDGE_BASE_URL" => "http://127.0.0.1:11435", "JUDGE_API_KEY" => "local"})
    {:ok, conf} = Acceptance.configure(profile: :test_local, req_llm: @fake, concurrency: 1)
    %{conf: conf}
  end

  defp decision_request do
    %{
      "criterion" => "The export is documented.",
      "notes" => [],
      "question" =>
        "Does the evidence support the criterion, contradict it, or is it irrelevant?",
      "options" =>
        for(
          o <- ~w(supports contradicts irrelevant),
          do: %{"id" => o, "description" => "SYNTHETIC: #{o}"}
        )
    }
  end

  defp verdict_request do
    %{
      "system" => "Judge the criterion over the shortlist.",
      "criterion" => "The export is documented.",
      "shortlist" => [%{id: "A1", text: "README: export section"}, %{id: "A2", text: "lib"}]
    }
  end

  defp question(questions, key), do: questions[key] || questions[to_string(key)]

  test "configure refuses a missing or unknown profile" do
    assert {:error, {:invalid_config, _}} = Acceptance.configure([])
    assert {:error, {:invalid_config, _}} = Acceptance.configure(profile: :no_such_profile)
  end

  test "identity names the profile's model and runtime", %{conf: conf} do
    assert {:ok, %{"model" => "test-model", "runtime" => "ash_judgments:test_local"}} =
             Acceptance.identity(conf)
  end

  test "decide answers each candidate with the instrument's distribution, in order", %{
    conf: conf
  } do
    candidates = [%{id: "A1", text: "README: export section"}, %{id: "A2", text: "lib"}]

    assert {:ok, [first, second]} = Acceptance.decide(conf, decision_request(), candidates)

    assert first.answer == "supports"
    assert_in_delta Enum.sum(Map.values(first.probabilities)), 1.0, 1.0e-9
    assert Map.keys(second.probabilities) |> Enum.sort() == ~w(contradicts irrelevant supports)

    assert_received {:acceptance_call, _model, %{"evidence" => %{"id" => "A1"}}, _}
    assert_received {:acceptance_call, _model, %{"evidence" => %{"id" => "A2"}}, _}
  end

  test "verdict cites shortlisted atoms", %{conf: conf} do
    assert {:ok, %{verdict: "supports", cited_ids: ["A1"], reason: reason}} =
             Acceptance.verdict(conf, verdict_request())

    assert reason =~ "supports"

    assert_received {:acceptance_call, _model, %{"shortlist" => [%{"id" => "A1"}, _]}, _}
  end

  test "verdict asks for its citations with a companion extraction, in one request", %{
    conf: conf
  } do
    Process.put(:citations, %{
      "status" => "found",
      "value" => true,
      "source_ids" => ["A1", "A2"]
    })

    assert {:ok, %{verdict: "supports", cited_ids: ["A1", "A2"]}} =
             Acceptance.verdict(conf, verdict_request())

    assert_received {:acceptance_call, _model, _state, questions}

    assert %{type: :choice, instructions: instructions} = question(questions, :verdict)
    assert instructions =~ "Criterion: The export is documented."
    assert %{type: :extraction} = question(questions, :citations)

    refute_received {:acceptance_call, _model, _state, _questions}
  end

  test "a verdict that rests on no atom cites nothing", %{conf: conf} do
    Process.put(:citations, %{"status" => "not_found", "value" => nil, "source_ids" => []})

    assert {:ok, %{verdict: "supports", cited_ids: []}} =
             Acceptance.verdict(conf, verdict_request())
  end

  test "a reply with no citation slot is an error, never an empty citation list", %{conf: conf} do
    Process.put(:citations, %{"status" => "found", "value" => true})
    assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
  end

  test "an unanswered companion is an error, never an empty citation list", %{conf: conf} do
    Process.put(:citations, :omit)
    assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
  end

  test "not_applicable is insufficient, and cites nothing", %{conf: conf} do
    Process.put(:verdict, %{
      "choice" => "not_applicable",
      "probabilities" => %{"not_applicable" => 1.0},
      "confidence" => 1.0
    })

    assert {:ok, %{verdict: "insufficient", cited_ids: []}} =
             Acceptance.verdict(conf, verdict_request())
  end

  test "a citation outside the shortlist is an error, never a verdict", %{conf: conf} do
    Process.put(:citations, %{"status" => "found", "value" => true, "source_ids" => ["Z9"]})

    assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
  end

  test "the acceptance cascade runs on it end to end" do
    {:ok, judge} =
      AshAcceptance.Judge.load(
        embedder: {AshJudgments.AcceptanceStubEmbedder, []},
        reranker: {AshJudgments.AcceptanceStubEmbedder, []},
        decider: {Acceptance, profile: :test_local, req_llm: @fake},
        verdicter: {Acceptance, profile: :test_local, req_llm: @fake},
        ledger: {AshJudgments.AcceptanceMemoryLedger, []}
      )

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

    [atom] = atoms

    assert {:ok, %{"model_verdict" => "supports", "cited" => [cited]}} =
             AshAcceptance.Cascade.run(judge, query, atoms, %{
               tree: nil,
               figure: fn _ -> {:error, :none} end,
               never_admit: false
             })

    assert cited == atom.id
  end
end
