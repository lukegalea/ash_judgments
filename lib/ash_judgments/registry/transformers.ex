# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Registry.Transformers do
  @moduledoc """
  Derives identity and generates the judge actions.

  For each declared question, at compile time:

  - **options** are resolved — Noul `[true, false]`, Score the declared
    `levels:`, Choice the `of` enum/list or `options_from {Resource,
    :attribute}` (the attribute's `one_of` or `Ash.Type.Enum` values — the
    same constraint that validates the attribute), with the abstain option
    appended for Choice (law 7: abstention is first-class);
  - **`source_enum`** is resolved from `source_enum_from {Resource,
    :attribute}` for Extraction and Evidence, as strings, into the
    question's constraints, which the generated actions and the wire
    question read. A source that yields no values narrows nothing, and
    `AshJudgments.Registry.Judge` refuses the question;
  - **`state_contract`** is the digest of the projection's DECLARED
    output shape (the `state_shape` option), or `nil` when none is
    declared (the digest of nothing is `nil`, never the digest of `%{}`);
  - **`question_hash`** is the RFC §3.2 digest over the canonical JSON of
    exactly the identity object;
  - **`question_id`** is the §3.1 structural id
    `judgment:v0:<Module>#judgments/<name>`;
  - the **`judge_<name>`** and **`judge_<name>_matrix`** generic actions
    are generated, and an ash_ai `tool` for questions declaring
    `expose_as_tool? true` (read-only by construction).
  """

  @moduledoc since: "0.1.0"

  use Spark.Dsl.Transformer

  alias Ash.Resource.Builder
  alias Spark.Dsl.Transformer

  alias AshJudgments.Registry.Canonical

  @impl true
  def after?(_), do: false

  @impl true
  def transform(dsl_state) do
    module = Transformer.get_persisted(dsl_state, :module)

    with {:ok, dsl_state, questions} <- build_identity(dsl_state, module) do
      {:ok, questions}
      |> generate_actions(dsl_state, module)
      |> generate_tools(dsl_state, module)
      |> persist_questions()
    end
  end

  ## Identity

  defp build_identity(dsl_state, module) do
    dsl_state
    |> Transformer.get_entities([:judgments])
    |> Enum.reduce_while({:ok, dsl_state, []}, fn question, {:ok, dsl, built} ->
      case derive_identity(question, module, dsl_state) do
        {:ok, question} ->
          dsl =
            Transformer.replace_entity(dsl, [:judgments], question, &(&1.name == question.name))

          {:cont, {:ok, dsl, [question | built]}}

        {:error, error} ->
          {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, dsl, built} -> {:ok, dsl, Enum.reverse(built)}
      {:error, error} -> {:error, error}
    end
  end

  defp derive_identity(question, module, dsl_state) do
    with {:ok, options} <- resolve_options(question, module, dsl_state),
         {:ok, question} <- narrow_source_ids(question, module, dsl_state) do
      state_contract = Canonical.state_contract(question.state_shape)
      declare_external_resource(module)

      question =
        question
        |> Map.put(:options, options)
        |> Map.put(:state_contract, state_contract)
        |> Map.put(
          :question_hash,
          Canonical.question_hash(%{
            answer_type: question.type,
            criteria: question.criteria,
            instructions: question.instructions,
            options: options,
            state_contract: state_contract,
            version: question.version
          })
        )
        |> Map.put(:question_id, Canonical.question_id(module, question.name))

      {:ok, question}
    end
  end

  # The lock file feeds a compile-time check on this module's questions, so
  # editing it must recompile them (the `ash.codegen --check` contract).
  # Registered here rather than in the verifier: the module body is still
  # open while transformers run.
  defp declare_external_resource(module) do
    path = AshJudgments.Registry.Verifiers.VerifyLock.lock_path()

    if File.exists?(path) and function_exported?(Module, :put_attribute, 3) do
      Module.put_attribute(module, :external_resource, path)
    end

    :ok
  rescue
    # A module that is not the one being compiled (e.g. re-deriving identity
    # outside compilation) cannot take attributes; the lock check still runs,
    # only the recompile hook is absent.
    _ -> :ok
  end

  defp resolve_options(%{type: AshAi.Evaluate.Noul}, _module, _dsl_state),
    do: {:ok, [true, false]}

  # [L]2: an extraction's identity options are the STATUS enum — the value
  # type rides criteria. The packet's source-id enum is narrowed into the
  # wire schema (Extraction.output_schema/1), not the question identity.
  defp resolve_options(%{type: AshJudgments.Evaluate.Extraction}, _module, _dsl_state),
    do: {:ok, Enum.map(AshJudgments.Evaluate.Extraction.statuses(), &Atom.to_string/1)}

  # [L]2, same rule: an evidence question's identity options are the FROZEN
  # disposition enum (§5.5) — widened by `wrong_scope:` when declared. The
  # packet's source-id enum narrows into the wire schema, not the identity.
  defp resolve_options(%{type: AshJudgments.Evaluate.Evidence} = question, _module, _dsl_state) do
    {:ok,
     Enum.map(
       AshJudgments.Evaluate.Evidence.dispositions(question.constraints),
       &Atom.to_string/1
     )}
  end

  defp resolve_options(%{type: AshAi.Evaluate.Score} = question, module, _dsl_state) do
    case question.constraints[:levels] do
      [_ | _] = levels ->
        {:ok, levels}

      _ ->
        {:error,
         dsl_error(
           module,
           question.name,
           :constraints,
           "a Score question needs `constraints levels:` (the ordered level list)"
         )}
    end
  end

  defp resolve_options(%{type: AshAi.Evaluate.Choice} = question, module, dsl_state) do
    with {:ok, source_options} <- choice_source_options(question, module, dsl_state) do
      {:ok, source_options ++ [question.abstain_option]}
    end
  end

  defp choice_source_options(question, module, dsl_state) do
    cond do
      question.options_from ->
        options_from_attribute(question, module, dsl_state)

      of = question.constraints[:of] ->
        of_options(of)

      true ->
        {:error,
         dsl_error(
           module,
           question.name,
           :constraints,
           "a Choice question needs `options_from {Resource, :attribute}` or `constraints of:` (the option list or an Ash.Type.Enum)"
         )}
    end
  end

  defp of_options(of) when is_atom(of) do
    cond do
      function_exported?(of, :values, 0) ->
        # Ash.Type.Enum
        {:ok, of.values()}

      function_exported?(of, :schema, 0) ->
        # An Ash.NewType wrapping one_of
        case of.type_constraints([], [])[:one_of] do
          [_ | _] = values -> {:ok, values}
          _ -> {:error, "the type #{inspect(of)} declares no one_of options"}
        end

      true ->
        {:error, "#{inspect(of)} is neither an Ash.Type.Enum nor a type with one_of constraints"}
    end
  rescue
    _ -> {:error, "could not derive options from #{inspect(of)}"}
  end

  defp of_options(of) when is_list(of), do: {:ok, of}

  defp of_options(of),
    do:
      {:error,
       "`of` must be an Ash.Type.Enum, a one_of NewType or a plain list, got #{inspect(of)}"}

  # The declared guard on cited ids. A source with no values to narrow to (a
  # uuid, say) leaves the question with no `source_enum`, and the judge refuses
  # such a question: only a host that narrows per call can use it.
  defp narrow_source_ids(%{type: type, source_enum_from: {_, _}} = question, module, dsl_state)
       when type in [AshJudgments.Evaluate.Extraction, AshJudgments.Evaluate.Evidence] do
    with {:ok, attribute} <- source_attribute(question, :source_enum_from, module, dsl_state) do
      source = Enum.map(attribute_values(attribute) || [], &to_string/1)
      explicit = List.wrap(declared_constraint(question, :source_enum))

      case Enum.reject(explicit, &(&1 in source)) do
        [] -> {:ok, put_source_enum(question, if(explicit == [], do: source, else: explicit))}
        outside -> {:error, outside_source_error(question, outside, source, module)}
      end
    end
  end

  defp narrow_source_ids(question, _module, _dsl_state), do: {:ok, question}

  defp put_source_enum(question, []), do: question

  defp put_source_enum(question, ids),
    do: %{question | constraints: Keyword.put(question.constraints, :source_enum, ids)}

  defp outside_source_error(question, outside, source, module) do
    {resource, attribute_name} = question.source_enum_from

    dsl_error(
      module,
      question.name,
      :constraints,
      "explicit source ids #{inspect(outside)} are not in the source constraint " <>
        "#{inspect(resource)}.#{attribute_name} (#{inspect(source)}); " <>
        "source_ids may only cite what the packet admits"
    )
  end

  defp options_from_attribute(question, module, dsl_state) do
    with {:ok, attribute} <- source_attribute(question, :options_from, module, dsl_state) do
      if values = attribute_values(attribute) do
        {:ok, values}
      else
        {resource, attribute_name} = question.options_from

        {:error,
         dsl_error(
           module,
           question.name,
           :options_from,
           "the source attribute #{inspect(resource)}.#{attribute_name} declares neither one_of nor an Ash.Type.Enum"
         )}
      end
    end
  end

  # The attribute that the question's `field` (`{Resource, :attribute}`) names.
  defp source_attribute(question, field, module, dsl_state) do
    {resource, attribute_name} = Map.fetch!(question, field)

    # The declaring resource is still being compiled — its attributes
    # live in the DSL state, not behind its Info module yet.
    attributes =
      if resource == module,
        do: Transformer.get_entities(dsl_state, [:attributes]),
        else: Ash.Resource.Info.attributes(resource)

    case Enum.find(attributes, &(&1.name == attribute_name)) do
      nil ->
        {:error,
         dsl_error(
           module,
           question.name,
           field,
           "the source #{inspect(resource)} has no attribute #{inspect(attribute_name)}"
         )}

      attribute ->
        {:ok, attribute}
    end
  end

  defp attribute_values(attribute),
    do: attribute.constraints[:one_of] || enum_values(attribute.type)

  defp enum_values(type) when is_atom(type) do
    Code.ensure_loaded!(type)

    if function_exported?(type, :values, 0) do
      type.values()
    end
  end

  # An array attribute: it holds a list, so it is not a list of options.
  defp enum_values(_type), do: nil

  ## Generated actions

  defp generate_actions({:ok, questions}, dsl_state, _module) when questions == [] do
    {:ok, questions, dsl_state}
  end

  defp generate_actions({:ok, questions}, dsl_state, _module) do
    Enum.reduce_while(questions, {:ok, questions, dsl_state}, fn question, {:ok, qs, dsl} ->
      case add_question_actions(question, dsl) do
        {:ok, dsl} -> {:cont, {:ok, qs, dsl}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp add_question_actions(question, dsl) do
    with {:ok, judge} <- build_judge_action(question),
         {:ok, matrix} <- build_matrix_action(question),
         dsl <-
           dsl
           |> Transformer.add_entity([:actions], judge)
           |> Transformer.add_entity([:actions], matrix),
         {:ok, dsl, signal} <- maybe_build_signals(question, dsl) do
      {:ok, if(signal, do: Transformer.add_entity(dsl, [:actions], signal), else: dsl)}
    end
  end

  defp maybe_build_signals(%{bpmn_callable?: true} = question, dsl) do
    case build_signals_action(question) do
      {:ok, action} -> {:ok, dsl, action}
      {:error, error} -> {:halt, {:error, error}}
    end
  end

  defp maybe_build_signals(_question, dsl), do: {:ok, dsl, nil}

  defp build_judge_action(question) do
    Builder.build_action(:action, judge_name(question),
      description: question_description(question),
      returns: question.type,
      constraints: return_constraints(question),
      arguments: [
        Builder.build_action_argument(:input, :map, allow_nil?: false, public?: true),
        Builder.build_action_argument(:invocation_id, :string,
          allow_nil?: true,
          public?: true,
          description:
            "Optional key of the invocation this judgment runs for; the ledger row records it as `invocation_id`"
        )
      ],
      run: {AshJudgments.Registry.Judge, [question: question.name]}
    )
  end

  defp build_signals_action(question) do
    Builder.build_action(:action, signals_name(question),
      description:
        question_description(question) <>
          " (BPMN signals: a STRING-KEYED, SCALAR-VALUED map — the judgment id is the token's join back to the ledger row)",
      returns: :map,
      arguments: [
        Builder.build_action_argument(:input, :map, allow_nil?: false, public?: true),
        Builder.build_action_argument(:invocation_id, :string,
          allow_nil?: true,
          public?: true,
          description:
            "Optional key of the invocation this judgment runs for; the ledger row records it as `invocation_id`"
        )
      ],
      run:
        {AshJudgments.Registry.Judge.Signals,
         [question: question.name, judge_action: judge_name(question)]}
    )
  end

  # law-10: compile-time — one signals action name per declared question
  defp signals_name(question), do: :"judge_#{question.name}_signals"

  defp build_matrix_action(question) do
    Builder.build_action(:action, matrix_name(question),
      description:
        question_description(question) <> " (matrix: one judged answer per runtime question)",
      returns: {:array, question.type},
      constraints: [items: return_constraints(question)],
      arguments: [
        Builder.build_action_argument(:input, :map, allow_nil?: false, public?: true),
        Builder.build_action_argument(:questions, {:array, :map},
          allow_nil?: false,
          public?: true,
          description:
            "One runtime question per element: a map with `instructions` (and optional `criteria`), answered in order"
        ),
        Builder.build_action_argument(:invocation_id, :string,
          allow_nil?: true,
          public?: true,
          description:
            "Optional key of the invocation this judgment runs for; the ledger row records it as `invocation_id`"
        )
      ],
      run: {AshJudgments.Registry.Judge, [question: question.name, matrix?: true]}
    )
  end

  # Compile-time atom construction from DSL-declared names (a bounded,
  # host-authored set — the law 10 exception for compile-time constants,
  # written in the literal form that says so).
  # Action-return constraints for the answer types that carry them: a
  # Score's ordered levels (they are part of the cast contract) and a
  # Choice's `of` when it names an Ash.Type.Enum (a plain runtime option
  # list rides the questions' criteria instead).
  defp return_constraints(%{
         type: AshAi.Evaluate.Score,
         constraints: %{levels: [_ | _] = levels}
       }),
       do: [levels: levels]

  defp return_constraints(%{type: AshAi.Evaluate.Choice, constraints: %{of: of}})
       when is_atom(of),
       do: [of: of]

  # The extraction's judge action return type carries the declared value
  # type and the narrowed source enum — the constraint that validates the
  # attribute is the constraint the record holds (constraints arrive as a
  # keyword list from the DSL; a map rides the same access).
  defp return_constraints(%{type: AshJudgments.Evaluate.Extraction} = question) do
    inner = declared_constraint(question, :constraints) || []

    base = [of: declared_constraint(question, :of), constraints: inner]

    case declared_constraint(question, :source_enum) do
      nil -> base
      enum -> Keyword.put(base, :source_enum, enum)
    end
  end

  # The evidence's judge action return type carries the declared outcome
  # widening and the narrowed source enum — the constraint that validates
  # the attribute is the constraint the record holds.
  defp return_constraints(%{type: AshJudgments.Evaluate.Evidence} = question) do
    base = [wrong_scope: declared_constraint(question, :wrong_scope) || false]

    case declared_constraint(question, :source_enum) do
      nil -> base
      enum -> Keyword.put(base, :source_enum, enum)
    end
  end

  defp return_constraints(_), do: []

  defp declared_constraint(%{constraints: constraints}, key) when is_list(constraints),
    do: constraints[key]

  defp declared_constraint(%{constraints: constraints}, key) when is_map(constraints),
    do: constraints[key]

  defp declared_constraint(_question, _key), do: nil

  # law-10: compile-time — one judge action name per declared question
  defp judge_name(question), do: :"judge_#{question.name}"

  # law-10: compile-time — one matrix action name per declared question
  defp matrix_name(question), do: :"judge_#{question.name}_matrix"

  defp question_description(%{instructions: instructions}) when is_binary(instructions),
    do: instructions

  defp question_description(question),
    do: "Judged question #{question.name} (family #{question.family})"

  ## Generated tools (ash_ai)

  # The error pass-through: an earlier step's failure must surface as its
  # own DSL error, not a function-clause crash in this step.
  defp generate_tools({:error, error}, _dsl, _module), do: {:error, error}

  defp generate_tools({:ok, questions, dsl_state}, _dsl, _module) do
    tools =
      questions
      |> Enum.filter(& &1.expose_as_tool?)
      |> Enum.map(fn question ->
        struct(AshAi.Tool,
          name: judge_name(question),
          action: judge_name(question),
          description: question_description(question)
        )
      end)

    dsl_state =
      Enum.reduce(tools, dsl_state, fn tool, dsl ->
        Transformer.add_entity(dsl, [:tools], tool)
      end)

    {:ok, questions, dsl_state}
  end

  ## Persistence

  defp persist_questions({:ok, questions, dsl_state}) do
    {:ok, Transformer.persist(dsl_state, :questions, questions)}
  end

  defp dsl_error(module, question_name, field, message) do
    Spark.Error.DslError.exception(
      module: module,
      path: [:judgments, question_name, field],
      message: message
    )
  end
end
