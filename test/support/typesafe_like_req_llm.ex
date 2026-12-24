# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Test.TypesafeLikeReqLLM do
  @moduledoc """
  A wire that answers the way the typesafe serve does: schema-driven, so a
  question gets exactly the slots its KIND declares and nothing else.

  - a `:choice` reply is `choice`/`probabilities`/`confidence`, never
    `source_ids`, whatever extra keys the question carried (the serve
    drops unknown keys silently);
  - an `:extraction` reply is `value`/`status`/`source_ids`.

  The test sets `:extraction_reply` (a map, or `:omit` to leave the question
  unanswered, or `:no_source_ids` for a reply missing the citation slot).
  It sends the request to the caller so a test can assert on it.
  """

  def evaluate(model_spec, state, questions, _opts) do
    send(self(), {:judge_call, model_spec, state, questions})

    object =
      questions
      |> Enum.flat_map(fn {key, question} -> answer(key, question) end)
      |> Map.new()

    {:ok, %{object: object}}
  end

  defp answer(key, %{type: :choice}),
    do: [
      {key,
       %{
         "choice" => "supports",
         "probabilities" => %{"supports" => 0.9, "insufficient" => 0.1},
         "confidence" => 0.9
       }}
    ]

  defp answer(key, %{type: :extraction}) do
    case ScopedEnv.get_env(:ash_judgments, :extraction_reply, :found) do
      :omit -> []
      :no_source_ids -> [{key, %{"status" => "found", "value" => true}}]
      :not_found -> [{key, %{"status" => "not_found", "value" => nil, "source_ids" => []}}]
      {:found, ids} -> [{key, %{"status" => "found", "value" => true, "source_ids" => ids}}]
      :found -> [{key, %{"status" => "found", "value" => true, "source_ids" => ["a01", "a03"]}}]
    end
  end
end
