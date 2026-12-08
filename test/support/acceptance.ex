# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

# The stand-ins the acceptance judge's tests share (acceptance_test.exs,
# acceptance_ledger_test.exs).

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
