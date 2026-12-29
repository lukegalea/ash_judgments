# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Registry.Judge.Companion do
  @moduledoc """
  The companion questions behind an Evidence question's citations.

  A schema-driven serve answers exactly the slots a question's KIND
  declares. An Evidence question is a `:choice`, and a `:choice` has no
  `source_ids` slot: a `source_enum` hinted on it is dropped without an
  error, so every verdict would record an empty citation list. The kinds
  such a serve accepts are `choice`, `score` and `noul`, so the citations
  are asked for as choices.

  An Evidence question that declares `source_enum` asks, in ONE request
  through upstream's map-of-answers form:

    * `verdict`: the Evidence question itself, unchanged;
    * one two-way choice per atom of the packet: does this atom bear on the
      question, or not.

  ## The citation rule

  An atom is cited if and only if the serve's own chosen option for it is
  `bears`. There is no threshold. The ids are inside the packet by
  construction, in the packet's order. A verdict other than `supports` or
  `contradicts` cites nothing. The rule records which atoms bear on the
  question, each judged alone; it is not the instrument's account of its
  own reasoning.

  A reply that leaves a companion unanswered, or answers outside the two
  options, is an error and records nothing: never a shorter citation list.
  A packet of more than 64 atoms is refused.

  A question that declares no packet, and any matrix call, is unchanged.

  `evaluate/6` is the entry point: the registry's judge and
  `AshJudgments.Acceptance` both call upstream through it. A caller that runs
  an Evidence question with a `source_enum` over upstream evaluate directly
  gets no citations from a schema-driven serve.
  """

  alias AshAi.Evaluate.Choice
  alias AshJudgments.Evaluate.Evidence

  @verdict :verdict
  @max_atoms 64
  # law-10: compile-time — a fixed pool of field names
  @fields Enum.map(1..@max_atoms, &:"cite_#{&1}")

  @bears :bears
  @cited_dispositions [:supports, :contradicts]

  @choice [
    of: :atom,
    constraints: [one_of: [@bears, :does_not_bear]],
    descriptions: [
      bears: "The atom shows that some part of it holds or fails",
      does_not_bear: "The atom shows nothing about any part of it"
    ]
  ]

  @wording "Look only at the source atom with id {id}. Is it evidence that the answer to the " <>
             "verdict question, or to any one part of it, is yes or no?"

  @type wording :: %{instructions: String.t(), descriptions: keyword(String.t())}

  @doc "The default companion wording; `{id}` stands for the atom's id."
  @spec wording() :: wording()
  def wording, do: %{instructions: @wording, descriptions: @choice[:descriptions]}

  @doc """
  Calls upstream evaluate for `question` (its `type` and `constraints`): the
  verdict and its companions in one request when it declares a packet, else
  the question as it is.
  """
  @spec evaluate(map(), boolean(), map(), keyword(), term(), wording()) ::
          {:ok, term()} | {:error, term()}
  def evaluate(question, matrix?, input, evaluate_opts, context, wording \\ wording()) do
    case packet(question, matrix?) do
      nil ->
        AshAi.Actions.Evaluate.run(input, evaluate_opts, context)

      ids when length(ids) > @max_atoms ->
        {:error,
         ArgumentError.exception(
           "an Evidence packet holds at most #{@max_atoms} atoms, got #{length(ids)}"
         )}

      ids ->
        run(question, ids, input, evaluate_opts, context, wording)
    end
  end

  @doc """
  The packet's atom ids when the question needs companions, else `nil`.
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
  The wire identity of the whole request, for the §4.4 cache key and the
  record: the verdict's wire question and each companion's, so changing any
  of them changes the key.
  """
  @spec wire_question(map(), [String.t()]) :: map()
  def wire_question(wire_verdict, ids) when is_map(wire_verdict) do
    citations =
      Map.new(ids, fn id ->
        {:ok, wire} = Choice.to_question(instructions(wording(), id), nil, choice(wording()))
        {id, wire}
      end)

    %{"verdict" => wire_verdict, "citations" => citations}
  end

  defp run(question, ids, input, evaluate_opts, context, wording) do
    cited = Enum.zip(@fields, ids)
    input = %{input | action: companion_action(input.action, question, ids, cited, wording)}

    evaluate_opts =
      Keyword.update(evaluate_opts, :questions, %{}, &questions(&1, cited, wording))

    with {:ok, %{@verdict => verdict} = answers} <-
           AshAi.Actions.Evaluate.run(input, evaluate_opts, context) do
      {:ok, fold(verdict, answers, cited)}
    end
  end

  # The generated action returns the bare Evidence answer; for this call it
  # returns a map, so upstream asks every question. The field constraints are
  # initialised the way a compiled action's are: the answer types cast
  # against initialised constraints only.
  defp companion_action(action, question, ids, cited, wording) do
    verdict = {@verdict, [type: Evidence, constraints: evidence_constraints(question, ids)]}

    citations =
      for {field, _id} <- cited, do: {field, [type: Choice, constraints: choice(wording)]}

    {:ok, constraints} =
      Ash.Type.init(AshAi.Evaluate.Judgments, fields: [verdict | citations])

    %{action | returns: AshAi.Evaluate.Judgments, constraints: constraints}
  end

  defp evidence_constraints(question, ids) do
    [
      wrong_scope: constraint(question.constraints, :wrong_scope) || false,
      source_enum: ids
    ]
  end

  defp choice(wording), do: Keyword.put(@choice, :descriptions, wording.descriptions)

  defp instructions(wording, id), do: String.replace(wording.instructions, "{id}", id)

  defp questions(verdict_spec, cited, wording) do
    cited
    |> Map.new(fn {field, id} -> {field, %{instructions: instructions(wording, id)}} end)
    |> Map.put(@verdict, verdict_spec)
  end

  defp fold(%{value: value} = verdict, answers, cited) when value in @cited_dispositions do
    ids = for {field, id} <- cited, answers[field].value == @bears, do: id
    %{verdict | source_ids: ids}
  end

  defp fold(verdict, _answers, _cited), do: %{verdict | source_ids: []}

  defp constraint(constraints, key) when is_list(constraints), do: constraints[key]
  defp constraint(constraints, key) when is_map(constraints), do: constraints[key]
  defp constraint(_constraints, _key), do: nil
end
