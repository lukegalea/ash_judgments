# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: MIT

defmodule AshJudgments.AcceptanceFakeReqLLM do
  @moduledoc """
  The wire stand-in for `AshJudgments.Acceptance`: answers a decision (a choice
  whose criteria include `irrelevant`) and an evidence verdict (criteria
  including `insufficient`) from the process dictionary, and hands the request
  to the test.
  """

  def evaluate(model, state, questions, _opts) do
    # The decider calls from tasks: reply to the test process, the root caller.
    test = List.last(Process.get(:"$callers", [])) || self()
    send(test, {:acceptance_call, model, state, questions})

    {:ok,
     %{
       object:
         Map.new(questions, fn {key, question} ->
           {key, answer(Map.keys(question[:criteria] || question["criteria"] || %{}), state)}
         end)
     }}
  end

  defp first_shortlisted(%{"shortlist" => [%{"id" => id} | _]}), do: id
  defp first_shortlisted(_state), do: "A1"

  defp answer(options, state) do
    if "irrelevant" in options do
      Process.get(:decision, %{
        "choice" => "supports",
        "probabilities" => %{"supports" => 0.8, "contradicts" => 0.1, "irrelevant" => 0.1},
        "confidence" => 0.8
      })
    else
      Process.get(:verdict, %{
        "choice" => "supports",
        "probabilities" => %{"supports" => 0.9, "contradicts" => 0.05, "insufficient" => 0.05},
        "confidence" => 0.9,
        "source_ids" => [first_shortlisted(state)]
      })
    end
  end
end

defmodule AshJudgments.AcceptanceDiag do
  def check(label) do
    if Application.get_env(:ash_judgments, :region) == nil do
      before = Application.get_all_env(:ash_judgments) |> Keyword.keys()
      loaded = List.keymember?(Application.loaded_applications(), :ash_judgments, 0)
      Application.put_env(:ash_judgments, :region, :ca)
      after_put = Application.get_env(:ash_judgments, :region)
      IO.puts("DIAG NIL #{label} pid=#{inspect(self())} loaded=#{loaded} keys=#{inspect(before)} after_put=#{inspect(after_put)} sandbox_procs=#{length(Process.list())}")
    end
  end
end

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
    AshJudgments.AcceptanceDiag.check("setup")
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

    AshJudgments.AcceptanceDiag.check("body-decide")
    assert {:ok, [first, second]} = Acceptance.decide(conf, decision_request(), candidates)

    assert first.answer == "supports"
    assert_in_delta Enum.sum(Map.values(first.probabilities)), 1.0, 1.0e-9
    assert Map.keys(second.probabilities) |> Enum.sort() == ~w(contradicts irrelevant supports)

    assert_received {:acceptance_call, _model, %{"evidence" => %{"id" => "A1"}}, _}
    assert_received {:acceptance_call, _model, %{"evidence" => %{"id" => "A2"}}, _}
  end

  test "verdict cites shortlisted atoms", %{conf: conf} do
    AshJudgments.AcceptanceDiag.check("body-verdict")
    assert {:ok, %{verdict: "supports", cited_ids: ["A1"], reason: reason}} =
             Acceptance.verdict(conf, verdict_request())

    assert reason =~ "supports"

    assert_received {:acceptance_call, _model, %{"shortlist" => [%{"id" => "A1"}, _]}, _}
  end

  test "not_applicable is insufficient, and cites nothing", %{conf: conf} do
    Process.put(:verdict, %{
      "choice" => "not_applicable",
      "probabilities" => %{"not_applicable" => 1.0},
      "confidence" => 1.0,
      "source_ids" => []
    })

    assert {:ok, %{verdict: "insufficient", cited_ids: []}} =
             Acceptance.verdict(conf, verdict_request())
  end

  test "a citation outside the shortlist is an error, never a verdict", %{conf: conf} do
    Process.put(:verdict, %{
      "choice" => "supports",
      "probabilities" => %{"supports" => 1.0},
      "confidence" => 1.0,
      "source_ids" => ["Z9"]
    })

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

defmodule AshJudgments.AcceptanceStubEmbedder do
  @moduledoc "Deterministic stand-ins for the cascade's recall stages, which this package does not implement."
  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Embedder
  @behaviour AshAcceptance.Judge.Reranker

  @impl AshAcceptance.Judge.Component
  def configure(opts), do: {:ok, Map.new(opts)}

  @impl AshAcceptance.Judge.Component
  def identity(_conf), do: {:ok, %{"model" => "stub", "digest" => nil, "runtime" => "stub"}}

  @impl AshAcceptance.Judge.Embedder
  def embed(_conf, texts, _type),
    do: {:ok, Enum.map(texts, fn t -> [String.length(t) * 1.0, 1.0] end)}

  @impl AshAcceptance.Judge.Reranker
  def rerank(_conf, _query, documents, top_k),
    do:
      {:ok,
       documents
       |> Enum.with_index()
       |> Enum.map(fn {_d, i} -> %{index: i, score: 1.0} end)
       |> Enum.take(top_k)}
end

defmodule AshJudgments.AcceptanceMemoryLedger do
  @moduledoc "An acceptance ledger that keeps nothing: the cascade records before it uses an answer."
  @behaviour AshAcceptance.Ledger

  @impl AshAcceptance.Ledger
  def configure(opts), do: {:ok, Map.new(opts)}

  @impl AshAcceptance.Ledger
  def record(_conf, _entry), do: :ok
end
