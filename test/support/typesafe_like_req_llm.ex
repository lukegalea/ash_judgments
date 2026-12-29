# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Test.TypesafeLikeReqLLM do
  @moduledoc """
  A wire that answers the way the typesafe serve does: schema-driven, so a
  question gets exactly the slots its KIND declares and nothing else.

  - it accepts `choice`, `score` and `noul` questions; any other kind rejects
    the whole request, as the serve's 422 does;
  - a `:choice` reply is `choice`/`probabilities`/`confidence`, never
    `source_ids`, whatever extra keys the question carried (the serve
    drops unknown keys silently).

  The test sets `:bears` (the ids whose companion answers `bears`, default a01
  and a03), `:verdict_choice` (default `supports`) and `:companion_reply`
  (`:omit` to leave the companions unanswered, `:unknown_option` to answer
  outside the two options). It sends the request to the caller.
  """

  def evaluate(model_spec, state, questions, _opts) do
    send(self(), {:judge_call, model_spec, state, questions})

    if Enum.all?(questions, fn {_key, q} -> q[:type] in [:choice, :score, :noul] end) do
      {:ok, %{object: questions |> Enum.flat_map(fn {key, q} -> answer(key, q) end) |> Map.new()}}
    else
      {:error, RuntimeError.exception("422 INVALID_REQUEST: unknown question type")}
    end
  end

  defp answer(key, %{type: :choice, criteria: criteria, instructions: instructions}) do
    if "bears" in Enum.map(Map.keys(criteria), &to_string/1),
      do: companion(key, instructions, setting(:companion_reply, :answer)),
      else: [{key, choice(setting(:verdict_choice, "supports"), "insufficient")}]
  end

  defp companion(_key, _instructions, :omit), do: []
  defp companion(key, _instructions, :unknown_option), do: [{key, choice("perhaps", "bears")}]

  defp companion(key, instructions, :answer) do
    [_, id] = Regex.run(~r/with id (\S+)\./, instructions)

    if id in setting(:bears, ["a01", "a03"]),
      do: [{key, choice("bears", "does_not_bear")}],
      else: [{key, choice("does_not_bear", "bears")}]
  end

  defp choice(option, option),
    do: %{"choice" => option, "probabilities" => %{option => 1.0}, "confidence" => 0.9}

  defp choice(option, other),
    do: %{
      "choice" => option,
      "probabilities" => %{option => 0.9, other => 0.1},
      "confidence" => 0.9
    }

  defp setting(key, default), do: ScopedEnv.get_env(:ash_judgments, key, default)
end
