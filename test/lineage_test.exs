# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.LineageTest do
  @moduledoc """
  Reading agent-run lineage from the action context (AST-198): the shapes ash_agent
  writes, the refusals, and the order the generated judge actions apply.
  """

  use ExUnit.Case, async: true

  alias AshJudgments.Lineage
  alias AshJudgments.Lineage.InvalidContext

  doctest AshJudgments.Lineage

  @run "0193a8f2-0000-7000-8000-000000000007"
  @invocation "0193a8f2-0000-7000-8000-000000000001"

  describe "from_context/1" do
    test "an invocation for a run's tool call names the run, the step, the tool call and the invocation" do
      context = %{
        ash_agent: %{
          invocation_id: @invocation,
          invocation_key: "run:#{@run}:3:toolu_01",
          lease_epoch: 1,
          lease_token: "secret"
        }
      }

      assert Lineage.from_context(context) ==
               {:ok,
                %{
                  run_id: @run,
                  step_id: "3",
                  tool_call_id: "toolu_01",
                  invocation_id: @invocation
                }}
    end

    test "a tool call id may hold colons" do
      context = %{ash_agent: %{invocation_id: @invocation, invocation_key: "run:#{@run}:1:a:b"}}
      assert {:ok, %{tool_call_id: "a:b", step_id: "1"}} = Lineage.from_context(context)
    end

    test "an invocation under another key names the invocation alone" do
      for key <- ["bpmn:instance:node", "rerun:#{@invocation}:x", "request:abc"] do
        context = %{ash_agent: %{invocation_id: @invocation, invocation_key: key}}
        assert Lineage.from_context(context) == {:ok, %{invocation_id: @invocation}}
      end

      assert Lineage.from_context(%{ash_agent: %{invocation_id: @invocation}}) ==
               {:ok, %{invocation_id: @invocation}}
    end

    test "a tool run inside the loop names its run" do
      assert Lineage.from_context(%{ash_agent: %{run_id: @run}}) == {:ok, %{run_id: @run}}
    end

    test "no ash_agent context, or one naming neither an invocation nor a run, gives no lineage" do
      assert Lineage.from_context(%{}) == {:ok, %{}}
      assert Lineage.from_context(nil) == {:ok, %{}}
      assert Lineage.from_context(%{judgments: %{invocation_id: "x"}}) == {:ok, %{}}
      assert Lineage.from_context(%{ash_agent: %{subject: %{id: 1}}}) == {:ok, %{}}
    end

    test "a malformed ash_agent context is refused, never guessed" do
      for {ash_agent, field} <- [
            {%{invocation_id: @invocation, invocation_key: "run:#{@run}"}, :invocation_key},
            {%{invocation_id: @invocation, invocation_key: "run:#{@run}:x:call"},
             :invocation_key},
            {%{invocation_id: @invocation, invocation_key: "run::1:call"}, :invocation_key},
            {%{invocation_id: @invocation, invocation_key: "run:#{@run}:1:"}, :invocation_key},
            {%{invocation_id: @invocation, invocation_key: :run}, :invocation_key},
            {%{invocation_id: 42, invocation_key: "run:#{@run}:1:call"}, :invocation_id},
            {%{run_id: 7}, :run_id},
            {[invocation_id: @invocation, lease_token: "secret"], :ash_agent}
          ] do
        assert {:error, %InvalidContext{field: ^field} = error} =
                 Lineage.from_context(%{ash_agent: ash_agent})

        refute Exception.message(error) =~ "secret"
      end
    end
  end

  describe "take/1" do
    test "keeps the lineage keys, atom or string, and drops nils and every other key" do
      assert Lineage.take(%{"run_id" => "r", "step_id" => nil, "not_lineage" => 1}) ==
               %{run_id: "r"}

      assert Lineage.take(run_id: "r", invocation_id: "i", req_llm: Fake) ==
               %{run_id: "r", invocation_id: "i"}

      assert Lineage.take(nil) == %{}
    end
  end

  describe "judge_context/2" do
    @agent %{ash_agent: %{invocation_id: @invocation, invocation_key: "run:#{@run}:2:call_9"}}

    test "the ash_agent context sets the run position, over the argument and the host's keys" do
      ctx =
        Map.put(@agent, :judgments, %{
          invocation_id: "host-inv",
          step_id: "host-step",
          release_manifest: "sha256:m",
          req_llm: Fake
        })

      assert {:ok, %{judgments: judgments}} = Lineage.judge_context(ctx, "model-chosen")

      assert judgments == %{
               run_id: @run,
               step_id: "2",
               tool_call_id: "call_9",
               invocation_id: @invocation,
               release_manifest: "sha256:m",
               req_llm: Fake
             }
    end

    test "a run-only context clears the host's step, tool call and invocation" do
      ctx = %{ash_agent: %{run_id: @run}, judgments: %{step_id: "s", tool_call_id: "c"}}
      assert {:ok, %{judgments: %{run_id: @run} = judgments}} = Lineage.judge_context(ctx, nil)
      refute Map.has_key?(judgments, :step_id)
      refute Map.has_key?(judgments, :tool_call_id)
    end

    test "without an ash_agent context the argument names the invocation" do
      assert {:ok, %{judgments: %{invocation_id: "inv-42", run_id: "r"}}} =
               Lineage.judge_context(%{judgments: %{run_id: "r", invocation_id: "old"}}, "inv-42")

      assert {:ok, %{judgments: %{invocation_id: "inv-42"}}} =
               Lineage.judge_context(%{}, "inv-42")
    end

    test "with neither, the context is unchanged: no lineage is made up" do
      assert Lineage.judge_context(%{}, nil) == {:ok, %{}}

      assert Lineage.judge_context(%{judgments: %{run_id: "r"}}, nil) ==
               {:ok, %{judgments: %{run_id: "r"}}}
    end

    test "a malformed ash_agent context is an error" do
      assert {:error, %InvalidContext{}} =
               Lineage.judge_context(%{ash_agent: %{invocation_id: 1}}, "inv-42")
    end
  end
end
