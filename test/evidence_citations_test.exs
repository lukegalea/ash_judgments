# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.EvidenceCitationsTest do
  @moduledoc """
  Evidence citations on a schema-driven wire.

  A serve that answers exactly the slots a question's KIND declares returns
  no `source_ids` for a `:choice`, and drops any key it does not know, so an
  Evidence question that only *hints* its packet on the choice records an
  empty citation list for every verdict. An Evidence question that declares
  `source_enum` therefore asks a companion two-way choice per atom in the
  same request, and the recorded answer cites the atoms that bear on it.
  """

  # Serial: clears the shared ledger tables and sets the global :ledger env.
  use ExUnit.Case, async: false

  import AshJudgments.Test.ProfileHelpers

  @moduletag :db

  alias AshJudgments.Test.{Judgment, Note, TypesafeLikeReqLLM}

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo, sandbox: false)

    for table <- ~w(test_judgments test_human_verdicts test_facts test_event_log) do
      AshJudgments.TestRepo.query!("DELETE FROM " <> table)
    end

    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo)
    put_stack_env(:region, :ca)
    Application.put_env(:ash_judgments, :ledger, Judgment)
    put_test_env(%{"JUDGE_BASE_URL" => "http://127.0.0.1:11435", "JUDGE_API_KEY" => "local"})
    on_exit(fn -> Application.delete_env(:ash_judgments, :ledger) end)
    :ok
  end

  defp judge(action, text \\ "synthetic note") do
    Note
    |> Ash.ActionInput.for_action(action, %{"input" => %{"text" => text}})
    |> Ash.run_action(context: %{judgments: %{req_llm: TypesafeLikeReqLLM}})
  end

  defp judge_in(action, mode) do
    Note
    |> Ash.ActionInput.for_action(action, %{"input" => %{"text" => "synthetic note"}})
    |> Ash.run_action(context: %{judgments: %{req_llm: TypesafeLikeReqLLM, mode: mode}})
  end

  defp request do
    assert_received {:judge_call, _model, _state, questions}
    questions
  end

  describe "a question that declares its packet" do
    test "asks the verdict and one choice per atom in ONE request" do
      assert {:ok, _answer} = judge(:judge_notes_evidence_cited)

      questions = request()
      assert map_size(questions) == 4
      assert Enum.all?(questions, fn {_key, q} -> q.type == :choice end)

      for id <- ~w(a01 a02 a03),
          do: assert(Enum.any?(questions, fn {_key, q} -> q.instructions =~ "id #{id}." end))

      refute_received {:judge_call, _, _, _}
    end

    test "the answer's source_ids are the atoms that bear, in the packet's order" do
      assert {:ok, answer} = judge(:judge_notes_evidence_cited)

      assert answer.value == :supports
      assert answer.source_ids == ["a01", "a03"]
      assert answer.confidence == 0.9
    end

    test "the cited atoms are what the ledger records" do
      assert {:ok, _answer} = judge(:judge_notes_evidence_cited)

      [row] = Ash.read!(Judgment)
      assert row.atom_ids == ["a01", "a03"]
      assert row.value == "supports"
    end

    test "a cache hit rebuilds the same citations and calls the wire once" do
      assert {:ok, first} = judge(:judge_notes_evidence_cited)
      assert_received {:judge_call, _, _, _}

      assert {:ok, second} = judge(:judge_notes_evidence_cited)
      refute_received {:judge_call, _, _, _}

      assert second.source_ids == first.source_ids
    end

    test "no atom bears is an empty citation list, not an error" do
      ScopedEnv.Test.put_env(:ash_judgments, :bears, [])

      assert {:ok, answer} = judge(:judge_notes_evidence_cited)
      assert answer.value == :supports
      assert answer.source_ids == []
    end

    test "an insufficient verdict cites nothing, whatever atoms bear" do
      ScopedEnv.Test.put_env(:ash_judgments, :verdict_choice, "insufficient")

      assert {:ok, answer} = judge(:judge_notes_evidence_cited)
      assert answer.value == :insufficient
      assert answer.source_ids == []
    end

    test "a companion answered outside its options rejects, nothing is recorded" do
      ScopedEnv.Test.put_env(:ash_judgments, :companion_reply, :unknown_option)

      assert {:error, _error} = judge(:judge_notes_evidence_cited)
      assert Ash.read!(Judgment) == []
    end

    test "a serve that leaves a companion unanswered fails loudly" do
      ScopedEnv.Test.put_env(:ash_judgments, :companion_reply, :omit)

      assert {:error, error} = judge(:judge_notes_evidence_cited)
      assert Exception.message(error) =~ "no answer returned"
      assert Ash.read!(Judgment) == []
    end

    test "a packet over the limit is refused before the wire" do
      question = %{
        type: AshJudgments.Evaluate.Evidence,
        constraints: [source_enum: Enum.map(1..65, &"a#{&1}")]
      }

      assert {:error, %ArgumentError{} = error} =
               AshJudgments.Registry.Judge.Companion.evaluate(question, false, %{}, [], %{})

      assert Exception.message(error) =~ "at most 64"
    end
  end

  describe "shadow mode" do
    test "the candidate asks the companions too and its row records the citations" do
      assert {:ok, answer} = judge_in(:judge_notes_evidence_cited, :shadow)

      questions = request()
      assert map_size(questions) == 4

      [shadow] = Ash.read!(Judgment)
      assert shadow.mode == :shadow
      assert shadow.atom_ids == ["a01", "a03"]
      assert answer.source_ids == ["a01", "a03"]
    end
  end

  describe "a question that declares no packet" do
    test "is the bare choice: one question, unchanged" do
      assert {:ok, answer} = judge(:judge_notes_evidence_open)

      questions = request()
      assert [%{type: :choice}] = Map.values(questions)
      assert answer.source_ids == []
    end
  end

  describe "the wire identity" do
    test "a packet question's wire hash covers the companions; a bare one does not" do
      assert {:ok, _} = judge(:judge_notes_evidence_cited)
      assert {:ok, _} = judge(:judge_notes_evidence_open)

      hashes = Ash.read!(Judgment) |> Enum.map(& &1.wire_question_hash)
      assert length(Enum.uniq(hashes)) == 2
    end
  end
end
