# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.SourceEnumFromTest.AtomId do
  @moduledoc false
  use Ash.Type.Enum, values: [:e01, :e02]
end

defmodule AshJudgments.SourceEnumFromTest.Packet do
  @moduledoc "The attribute a question's citations are narrowed to, in each shape one can take."
  use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Simple

  attributes do
    uuid_primary_key :id
    attribute :ref, :atom, constraints: [one_of: [:a01, :a02, :a03]]
    attribute :enum_ref, AshJudgments.SourceEnumFromTest.AtomId
    attribute :open, :string
    attribute :empty, :atom, constraints: [one_of: []]
    attribute :many, {:array, :atom}, constraints: [items: [one_of: [:a01, :a02]]]
  end
end

defmodule AshJudgments.SourceEnumFromTest.Domain do
  @moduledoc false
  use Ash.Domain

  resources do
    allow_unregistered? true
  end
end

defmodule AshJudgments.SourceEnumFromTest.Subject do
  @moduledoc "One question of each citing type, narrowed by `source_enum_from` alone."
  use Ash.Resource,
    domain: AshJudgments.SourceEnumFromTest.Domain,
    data_layer: Ash.DataLayer.Simple,
    extensions: [AshAi, AshJudgments.Registry]

  alias AshJudgments.SourceEnumFromTest.Packet

  judgments do
    question :deadline do
      type AshJudgments.Evaluate.Extraction
      constraints of: :string
      source_enum_from({Packet, :ref})
      instructions("Extract the deadline.")
      version(1)
      family(:source_enum_probe)
      profile(:test_local)
    end

    question :support do
      type AshJudgments.Evaluate.Evidence
      source_enum_from({Packet, :ref})
      instructions("Does the packet support the control?")
      version(1)
      family(:source_enum_probe)
      profile(:test_local)
    end
  end
end

defmodule AshJudgments.SourceEnumFromTest do
  @moduledoc """
  `source_enum_from {Resource, :attribute}` narrows the ids an Extraction or
  an Evidence may cite to that attribute's values. A source that yields no
  values refuses the question, and never leaves the ids unchecked.
  """

  # Serial: clears the shared ledger table and sets the global :ledger env.
  use ExUnit.Case, async: false

  import AshJudgments.Test.ProfileHelpers

  alias AshJudgments.SourceEnumFromTest.Subject
  alias AshJudgments.Test.{Judgment, TypesafeLikeReqLLM}

  @evidence "AshJudgments.Evaluate.Evidence"
  @extraction "AshJudgments.Evaluate.Extraction"

  defmodule CitingWire do
    @moduledoc "Answers an extraction citing the ids in the `:cites` setting."
    def evaluate(_model, _state, questions, _opts) do
      cites = ScopedEnv.get_env(:ash_judgments, :cites)

      answer = %{"value" => "2026-09-30", "status" => "found", "source_ids" => cites}
      {:ok, %{object: Map.new(questions, fn {key, _question} -> {key, answer} end)}}
    end
  end

  describe "the generated actions" do
    test "carry the attribute's values, as strings, for both types" do
      for name <- [:deadline, :support] do
        judge = Ash.Resource.Info.action(Subject, :"judge_#{name}")
        matrix = Ash.Resource.Info.action(Subject, :"judge_#{name}_matrix")

        assert judge.constraints[:source_enum] == ["a01", "a02", "a03"]
        assert matrix.constraints[:items][:source_enum] == ["a01", "a02", "a03"]
      end
    end

    test "refuse an id outside the attribute" do
      evidence = Ash.Resource.Info.action(Subject, :judge_support)
      extraction = Ash.Resource.Info.action(Subject, :judge_deadline)
      verdict = %{"choice" => "supports", "probabilities" => %{}, "confidence" => 0.9}
      found = %{"value" => "x", "status" => "found"}

      for {action, answer} <- [{evidence, verdict}, {extraction, found}] do
        cite = &action.returns.from_answer(Map.put(answer, "source_ids", &1), action.constraints)

        assert {:ok, %{source_ids: ["a02"]}} = cite.(["a02"])
        assert {:error, message} = cite.(["a02", "a99"])
        assert message =~ "a99"
      end
    end
  end

  describe "a judged question" do
    @describetag :db

    setup do
      Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo)
      AshJudgments.TestRepo.query!("DELETE FROM test_judgments")
      put_stack_env(:region, :ca)
      Application.put_env(:ash_judgments, :ledger, Judgment)
      on_exit(fn -> Application.delete_env(:ash_judgments, :ledger) end)
      put_test_env(%{"JUDGE_BASE_URL" => "http://127.0.0.1:11435", "JUDGE_API_KEY" => "local"})
      :ok
    end

    defp judge(action, wire) do
      Subject
      |> Ash.ActionInput.for_action(action, %{"input" => %{"text" => "synthetic"}})
      |> Ash.run_action(context: %{judgments: %{req_llm: wire}})
    end

    test "an extraction that cites an id outside the attribute is refused, and records nothing" do
      put_stack_env(:cites, ["a99"])
      assert {:error, error} = judge(:judge_deadline, CitingWire)
      assert Exception.message(error) =~ "a99"
      assert Ash.read!(Judgment) == []

      put_stack_env(:cites, ["a01"])
      assert {:ok, %{source_ids: ["a01"]}} = judge(:judge_deadline, CitingWire)
    end

    test "an evidence asks one companion per value of the attribute and records what it cites" do
      assert {:ok, %{source_ids: ["a01", "a03"]}} = judge(:judge_support, TypesafeLikeReqLLM)

      assert_received {:judge_call, _model, _state, questions}
      assert map_size(questions) == 4
      assert [%{atom_ids: ["a01", "a03"]}] = Ash.read!(Judgment)
    end
  end

  describe "a source that yields no values" do
    test "refuses the question before any call, for both types and the matrix" do
      for type <- [@evidence, @extraction], attribute <- ~w(id open many empty) do
        module = probe(type, "{#{packet()}, :#{attribute}}")

        for {action, input} <- [
              {:judge_probe, %{input: %{}}},
              {:judge_probe_matrix, %{input: %{}, questions: [%{"instructions" => "x"}]}}
            ] do
          assert {:error, error} =
                   module
                   |> Ash.ActionInput.for_action(action, input)
                   |> Ash.run_action(context: %{judgments: %{req_llm: TypesafeLikeReqLLM}})

          assert Exception.message(error) =~
                   "Packet.#{attribute}, which declares neither one_of nor an Ash.Type.Enum"

          refute_received {:judge_call, _model, _state, _questions}
        end
      end
    end
  end

  describe "the source" do
    test "may be an Ash.Type.Enum" do
      for type <- [@evidence, @extraction] do
        assert {:ok, ["e01", "e02"]} = source_enum(type, "{#{packet()}, :enum_ref}")
      end
    end

    test "may be an attribute of the declaring resource" do
      for type <- [@evidence, @extraction] do
        assert {:ok, ["o1", "o2"]} = source_enum(type, "{__MODULE__, :own}")
      end
    end

    test "that does not exist refuses to compile, for both types" do
      for type <- [@evidence, @extraction],
          {source, reason} <- [
            {"{#{packet()}, :no_such_attribute}", "has no attribute :no_such_attribute"},
            {"{AshJudgments.NoSuchResource, :ref}", "is not a Spark DSL module"}
          ] do
        assert {:error, message} = source_enum(type, source)
        assert message =~ reason
      end
    end
  end

  describe "an explicit list beside the source" do
    test "narrows further, and may not leave the attribute" do
      source = "{#{packet()}, :ref}"

      for type <- [@evidence, @extraction] do
        assert {:ok, ["a02"]} = source_enum(type, source, ~s(source_enum: ["a02"]))

        assert {:error, message} = source_enum(type, source, ~s(source_enum: ["a02", "a99"]))
        assert message =~ ~s(["a99"] are not in the source constraint)

        assert {:error, message} =
                 source_enum(type, "{#{packet()}, :id}", ~s(source_enum: ["a02"]))

        assert message =~ ~s(["a02"] are not in the source constraint)
      end
    end

    test "that is empty is not a way around the source" do
      for type <- [@evidence, @extraction] do
        assert {:ok, ["a01", "a02", "a03"]} =
                 source_enum(type, "{#{packet()}, :ref}", "source_enum: []")
      end
    end
  end

  defp packet, do: "AshJudgments.SourceEnumFromTest.Packet"

  # What the probe's judge action narrows to, or the compile error.
  defp source_enum(type, source, constraints \\ "") do
    action = Ash.Resource.Info.action(probe(type, source, constraints), :judge_probe)
    {:ok, action.constraints[:source_enum]}
  rescue
    error in [Spark.Error.DslError, RuntimeError] -> {:error, Exception.message(error)}
  end

  # Compiles one probe resource.
  defp probe(type, source, constraints \\ "") do
    constraints =
      [if(type == @extraction, do: "of: :string", else: "wrong_scope: false"), constraints]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(", ")

    name = "AshJudgments.SourceEnumFromTest.Probe#{System.unique_integer([:positive])}"

    probe = """
    defmodule #{name} do
      use Ash.Resource,
        domain: AshJudgments.SourceEnumFromTest.Domain,
        data_layer: Ash.DataLayer.Simple,
        extensions: [AshAi, AshJudgments.Registry]

      attributes do
        uuid_primary_key :id
        attribute :own, :atom, constraints: [one_of: [:o1, :o2]]
      end

      judgments do
        question :probe do
          type #{type}
          constraints(#{constraints})
          source_enum_from #{source}
          instructions "synthetic"
          version 1
          family :source_enum_probe
          profile :test_local
        end
      end
    end
    """

    # The probe's Inspect implementation warns that the protocol is consolidated.
    {compiled, _warnings} =
      ExUnit.CaptureIO.with_io(:stderr, fn ->
        Code.compile_string(probe, "source_enum_probe.ex")
      end)

    {module, _beam} = Enum.find(compiled, fn {module, _beam} -> inspect(module) == name end)
    module
  end
end
