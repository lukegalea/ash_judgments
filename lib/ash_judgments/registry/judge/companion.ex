# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Registry.Judge.Companion do
  @moduledoc """
  The companion extraction behind an Evidence question's citations.

  A schema-driven serve answers exactly the slots a question's KIND
  declares. An Evidence question is a `:choice`, and a `:choice` has no
  `source_ids` slot: a `source_enum` hinted on it is dropped without an
  error, so every verdict would record an empty citation list. An
  `:extraction` has the slot by definition.

  So an Evidence question that declares `source_enum` asks two questions in
  ONE request, through upstream's map-of-answers form:

    * `verdict` — the Evidence question itself, unchanged;
    * `citations` — an `:extraction` over the same packet: "which atoms does
      your verdict rest on", found with `true`, or `not_found` when it rests
      on none.

  The recorded answer keeps the Evidence shape (disposition, probabilities,
  confidence, `source_ids`): the verdict's fields, with `source_ids` taken
  from the extraction, which rejects any id outside the packet. A reply
  without the citation slot, or with no answer for the companion, is an
  error and records nothing — never an empty citation list.

  A question that declares no packet, and any matrix call, is unchanged.

  `evaluate/5` is the entry point: the registry's judge and
  `AshJudgments.Acceptance` both call upstream through it. A caller that runs
  an Evidence question with a `source_enum` over upstream evaluate directly
  gets no citations from a schema-driven serve.
  """

  alias AshJudgments.Evaluate.{Evidence, Extraction}

  @verdict :verdict
  @citations :citations

  @citation_instructions "Which of the source atoms in the state does your verdict rest on? " <>
                           "Answer found, with value true and the ids of exactly those atoms, " <>
                           "or not_found when the verdict rests on none. Ids only, never quotations."

  @doc """
  Calls upstream evaluate for `question` (its `type` and `constraints`): the
  pair in one request when it needs a companion, else the question as it is.
  """
  @spec evaluate(map(), boolean(), map(), keyword(), term()) :: {:ok, term()} | {:error, term()}
  def evaluate(question, matrix?, input, evaluate_opts, context) do
    case packet(question, matrix?) do
      nil -> AshAi.Actions.Evaluate.run(input, evaluate_opts, context)
      ids -> run(question, ids, input, evaluate_opts, context)
    end
  end

  @doc """
  The packet's atom ids when the question needs a companion, else `nil`.
  """
  @spec packet(map(), boolean()) :: [String.t()] | nil
  def packet(_question, true), do: nil

  def packet(%{type: Evidence, constraints: constraints}, false) do
    case constraint(constraints, :source_enum) do
      [_ | _] = ids -> ids
      _none -> nil
    end
  end

  def packet(_question, _matrix?), do: nil

  @doc """
  The wire identity of the pair, for the §4.4 cache key and the record: the
  verdict's wire question and the companion's, so changing either changes
  the key.
  """
  @spec wire_question(map(), [String.t()]) :: map()
  def wire_question(wire_verdict, ids) when is_map(wire_verdict) do
    {:ok, citations} = Extraction.to_question(@citation_instructions, nil, extraction(ids))
    %{"verdict" => wire_verdict, "citations" => citations}
  end

  @doc """
  Runs the two questions in one upstream call and folds the answers back
  into one Evidence answer. `run` is the upstream evaluate function.
  """
  @spec run(map(), [String.t()], map(), keyword(), term(), (term(), keyword(), term() ->
                                                              term())) ::
          {:ok, term()} | {:error, term()}
  def run(question, ids, input, evaluate_opts, context, run \\ &AshAi.Actions.Evaluate.run/3) do
    input = %{input | action: companion_action(input.action, question, ids)}
    evaluate_opts = Keyword.update(evaluate_opts, :questions, %{}, &questions(&1, ids))

    with {:ok, %{@verdict => verdict, @citations => citations}} <-
           run.(input, evaluate_opts, context) do
      {:ok, fold(verdict, citations)}
    end
  end

  # The generated action returns the bare Evidence answer; for this call it
  # returns the two-field map, so upstream asks both questions. The field
  # constraints are initialised the way a compiled action's are: the answer
  # types cast against initialised constraints only.
  defp companion_action(action, question, ids) do
    fields = [
      {@verdict, [type: Evidence, constraints: evidence_constraints(question, ids)]},
      {@citations, [type: Extraction, constraints: extraction(ids)]}
    ]

    {:ok, constraints} = Ash.Type.init(AshAi.Evaluate.Judgments, fields: fields)
    %{action | returns: AshAi.Evaluate.Judgments, constraints: constraints}
  end

  defp evidence_constraints(question, ids) do
    [
      wrong_scope: constraint(question.constraints, :wrong_scope) || false,
      source_enum: ids
    ]
  end

  defp extraction(ids), do: [of: :boolean, constraints: [], source_enum: ids]

  # The verdict's question rides under `verdict`; the companion's wording is
  # this module's own declared data.
  defp questions(verdict_spec, _ids) do
    %{@verdict => verdict_spec, @citations => %{instructions: @citation_instructions}}
  end

  defp fold(verdict, %{source_ids: ids}), do: %{verdict | source_ids: ids}

  defp constraint(constraints, key) when is_list(constraints), do: constraints[key]
  defp constraint(constraints, key) when is_map(constraints), do: constraints[key]
  defp constraint(_constraints, _key), do: nil
end
