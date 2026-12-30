# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

# The stand-ins the acceptance judge's tests share (acceptance_test.exs,
# acceptance_ledger_test.exs).

defmodule AshJudgments.AcceptanceFakeReqLLM do
  @moduledoc """
  The wire stand-in for `AshJudgments.Acceptance`: answers a decision (a choice
  whose criteria include `irrelevant`), an evidence verdict (criteria
  including `insufficient`) and the verdict's per-atom companions (criteria
  including `bears`) from the process dictionary, and hands the request to the
  test.

  It answers the way the typesafe serve does: only `choice`, `score` and `noul`
  questions are accepted, anything else rejects the whole request, and a
  `:choice` reply never carries `source_ids`. Set `:bears` to the ids whose
  atoms bear on the criterion (default: the shortlist's first), and
  `:citation` to `:omit` or a reply map to break the companions. The cascade
  calls a judge from a process of its own, so a setting is read from the test
  process.
  """

  def evaluate(model, state, questions, _opts) do
    # The decider calls from tasks: reply to the test process, the root caller.
    send(test_process(), {:acceptance_call, model, state, questions})

    if Enum.all?(questions, fn {_key, q} -> q[:type] in [:choice, :score, :noul] end) do
      {:ok,
       %{
         object:
           questions
           |> Enum.map(fn {key, question} -> {key, answer(question, state)} end)
           |> Enum.reject(&match?({_key, :omit}, &1))
           |> Map.new()
       }}
    else
      {:error, RuntimeError.exception("422 INVALID_REQUEST: unknown question type")}
    end
  end

  defp test_process, do: List.last(Process.get(:"$callers", [])) || self()

  defp setting(key, default \\ nil) do
    {:dictionary, dictionary} = Process.info(test_process(), :dictionary)
    Keyword.get(dictionary, key, default)
  end

  defp first_shortlisted(%{"shortlist" => [%{"id" => id} | _]}), do: id
  defp first_shortlisted(_state), do: "A1"

  defp answer(%{type: :choice} = question, state) do
    options = question[:criteria] |> Map.keys() |> Enum.map(&to_string/1)

    cond do
      "irrelevant" in options ->
        setting(:decision, %{
          "choice" => "supports",
          "probabilities" => %{"supports" => 0.8, "contradicts" => 0.1, "irrelevant" => 0.1},
          "confidence" => 0.8
        })

      "bears" in options ->
        setting(:citation) || citation(question[:instructions], state)

      true ->
        setting(:verdict, %{
          "choice" => "supports",
          "probabilities" => %{"supports" => 0.9, "contradicts" => 0.05, "insufficient" => 0.05},
          "confidence" => 0.9
        })
    end
  end

  defp citation(instructions, state) do
    bears = setting(:bears, [first_shortlisted(state)])
    [_, id] = Regex.run(~r/with id (\S+)\./, instructions)

    if id in bears,
      do: %{
        "choice" => "bears",
        "probabilities" => %{"bears" => 0.9, "does_not_bear" => 0.1},
        "confidence" => 0.9
      },
      else: %{
        "choice" => "does_not_bear",
        "probabilities" => %{"bears" => 0.1, "does_not_bear" => 0.9},
        "confidence" => 0.9
      }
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
