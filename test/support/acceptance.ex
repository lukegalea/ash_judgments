# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

# The stand-ins the acceptance judge's tests share (acceptance_test.exs,
# acceptance_ledger_test.exs).

defmodule AshJudgments.AcceptanceFakeReqLLM do
  @moduledoc """
  The wire stand-in for `AshJudgments.Acceptance`: answers a decision (a choice
  whose criteria include `irrelevant`), an evidence verdict (criteria
  including `insufficient`) and the verdict's companion extraction from the
  process dictionary, and hands the request to the test.

  It answers the way the typesafe serve does: a question gets the slots its
  KIND declares, so a `:choice` reply never carries `source_ids`. Set
  `:citations` to a reply map, or to `:omit` to leave the extraction unanswered.
  """

  def evaluate(model, state, questions, _opts) do
    # The decider calls from tasks: reply to the test process, the root caller.
    test = List.last(Process.get(:"$callers", [])) || self()
    send(test, {:acceptance_call, model, state, questions})

    {:ok,
     %{
       object:
         questions
         |> Enum.map(fn {key, question} -> {key, answer(question, state)} end)
         |> Enum.reject(&match?({_key, :omit}, &1))
         |> Map.new()
     }}
  end

  defp first_shortlisted(%{"shortlist" => [%{"id" => id} | _]}), do: id
  defp first_shortlisted(_state), do: "A1"

  defp answer(%{type: :extraction}, state) do
    Process.get(:citations, %{
      "status" => "found",
      "value" => true,
      "source_ids" => [first_shortlisted(state)]
    })
  end

  defp answer(%{type: :choice} = question, _state) do
    if "irrelevant" in Map.keys(question[:criteria] || %{}) do
      Process.get(:decision, %{
        "choice" => "supports",
        "probabilities" => %{"supports" => 0.8, "contradicts" => 0.1, "irrelevant" => 0.1},
        "confidence" => 0.8
      })
    else
      Process.get(:verdict, %{
        "choice" => "supports",
        "probabilities" => %{"supports" => 0.9, "contradicts" => 0.05, "insufficient" => 0.05},
        "confidence" => 0.9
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
