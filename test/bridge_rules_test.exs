# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.BridgeRulesTest do
  @moduledoc """
  The ash_rules bridge suite (AST-93): fact-schema entries with
  escalate-means-omission, the FactBuilder over the materialised facts
  table, the snapshot hash (inputs pinned, omission markers included),
  the escalate-means-omission obligations, and the S1-54 equivalence
  cross-check — `AshRules.Evaluator.Set.membership/4` over this facts
  resource matches `AshJudgments.Query.tri_state/4` for the same
  subjects and questions.
  """

  use ExUnit.Case, async: false

  import AshJudgments.Test.ProfileHelpers

  alias AshJudgments.Bridge.Rules
  alias AshJudgments.Query

  @moduletag :db

  @subject %{"type" => "AshJudgments.Test.Note", "id" => "note-1"}
  @subject2 %{"type" => "AshJudgments.Test.Note", "id" => "note-2"}
  @subject3 %{"type" => "AshJudgments.Test.Note", "id" => "note-3"}

  # A crisp, test-owned predicate namespace (§7.4: one namespace with the
  # judged question ids). IR fact names are strings, so the stored
  # spelling is the IR name too.
  @predicate "triage_urgent"
  @choice_question_id "judgment:v0:AshJudgments.Test.Appointment#judgments/triage_urgency"
  @grade_floor :grant
  @observation_id "88888888-8888-4888-8888-888888888888"

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo, sandbox: false)

    for table <- ~w(test_judgments test_human_verdicts test_facts) do
      AshJudgments.TestRepo.query!("DELETE FROM " <> table)
    end

    Ecto.Adapters.SQL.Sandbox.checkout(AshJudgments.TestRepo)
    Application.put_env(:ash_judgments, :facts, AshJudgments.Test.Fact)
    on_exit(fn -> Application.delete_env(:ash_judgments, :facts) end)
    :ok
  end

  defp materialise!(overrides \\ []) do
    decision =
      Keyword.merge(
        [
          result: :admitted,
          subject: @subject,
          predicate: @predicate,
          value: true,
          holds: true,
          grade: :grant,
          admission_id: "99999999-9999-4999-8999-999999999999",
          id: @observation_id,
          subject_state_digest: "sha256:" <> String.duplicate("1", 64)
        ],
        overrides
      )
      |> Map.new()

    case AshJudgments.Facts.Materialiser.materialise(decision) do
      {:ok, verdict} -> {verdict, decision}
      {:error, error} -> raise error
    end
  end

  defp base_decision do
    %{
      result: :admitted,
      subject: @subject,
      predicate: @predicate,
      value: true,
      holds: true,
      grade: :grant,
      admission_id: "99999999-9999-4999-8999-999999999999",
      subject_state_digest: "sha256:" <> String.duplicate("1", 64)
    }
  end

  describe "fact_schema_entries/1" do
    test "judged questions map to entries with escalate-means-omission" do
      questions =
        AshJudgments.Registry.questions(AshJudgments.Test.Note) ++
          AshJudgments.Registry.questions(AshJudgments.Test.Appointment)

      entries = Rules.fact_schema_entries(questions)

      assert length(entries) == length(questions)

      for {question, entry} <- Enum.zip(questions, entries) do
        assert entry.name == question.question_id
        assert entry.missing == :unknown
      end

      by_id = Map.new(entries, &{&1.name, &1})

      noul = by_id["judgment:v0:AshJudgments.Test.Note#judgments/notes_follow_up"]
      assert noul.type == :boolean

      choice = by_id["judgment:v0:AshJudgments.Test.Appointment#judgments/triage_urgency"]
      assert choice.type == :string
      # The option vocabulary rides one_of (the abstain option included).
      assert "urgent" in choice.one_of
      assert "insufficient" in choice.one_of
    end

    test "the entries build a fact schema whose :string one_of the verifier checks" do
      questions =
        AshJudgments.Registry.questions(AshJudgments.Test.Note) ++
          AshJudgments.Registry.questions(AshJudgments.Test.Appointment)

      schema = questions |> Rules.fact_schema_entries() |> fact_schema()

      assert {:ok, choice} = AshRules.Ir.FactSchema.fetch(schema, @choice_question_id)
      assert choice.type == :string
      assert "urgent" in choice.one_of

      assert :ok = AshRules.Verifier.verify(schema, [choice_rule("urgent")])

      assert {:error, [_ | _] = errors} =
               AshRules.Verifier.verify(schema, [choice_rule("not_an_option")])

      assert inspect(errors) =~ "not_an_option"
    end

    test "type per answer kind: choice → string, noul → boolean" do
      entries =
        Rules.fact_schema_entries(
          AshJudgments.Registry.questions(AshJudgments.Test.Note) ++
            AshJudgments.Registry.questions(AshJudgments.Test.Appointment)
        )

      types = Map.new(entries, &{&1.name, &1.type})

      assert types["judgment:v0:AshJudgments.Test.Note#judgments/notes_follow_up"] == :boolean

      assert types["judgment:v0:AshJudgments.Test.Appointment#judgments/triage_urgency"] ==
               :string
    end
  end

  describe "facts_for/3 — the FactBuilder" do
    test "admitted in-fact yields a triple with provenance" do
      materialise!(holds: true, value: true)

      assert {:ok, %{facts: [triple], provenance: provenance, omissions: []}} =
               Rules.facts_for(@subject, [@predicate], min_grade: @grade_floor)

      assert triple == {@subject, @predicate, true}

      prov = provenance[@predicate]
      assert prov.status == :in
      assert prov.admission_grade == :grant
      assert prov.admission_id == base_decision()[:admission_id]
      assert prov.subject_state_digest == base_decision()[:subject_state_digest]
      assert prov.fact_id
    end

    test "an out-fact yields its triple too (facts decide, both directions)" do
      materialise!(holds: false, value: false)

      assert {:ok, %{facts: [{@subject, @predicate, false}]}} =
               Rules.facts_for(@subject, [@predicate], min_grade: @grade_floor)
    end

    test "no fact is an omission — escalate means omission, never false" do
      assert {:ok, %{facts: [], omissions: [@predicate], provenance: provenance}} =
               Rules.facts_for(@subject, [@predicate], min_grade: @grade_floor)

      assert provenance[@predicate].status == :unknown
      assert provenance[@predicate].reason == :no_fact
    end

    test "stale and expired facts are omissions (read-side states)" do
      materialise!(valid_until: DateTime.add(DateTime.utc_now(), -3600))

      assert {:ok, %{facts: [], omissions: [@predicate]}} =
               Rules.facts_for(@subject, [@predicate], min_grade: @grade_floor)
    end

    test "grade floor: grant facts are omissions under a :person floor" do
      materialise!(grade: :grant)

      assert {:ok, %{facts: [], omissions: [@predicate]}} =
               Rules.facts_for(@subject, [@predicate], min_grade: :person)
    end
  end

  describe "snapshot_hash/3" do
    test "pins the consumed facts: same facts, same hash" do
      materialise!(holds: true)
      {:ok, hash1} = Rules.snapshot_hash(@subject, [@predicate], min_grade: @grade_floor)
      {:ok, hash2} = Rules.snapshot_hash(@subject, [@predicate], min_grade: @grade_floor)

      assert hash1 == hash2
      assert String.starts_with?(hash1, "sha256:")
    end

    test "an absent predicate contributes the omission marker — a fact appearing later changes the hash" do
      {:ok, absent} = Rules.snapshot_hash(@subject, [@predicate], min_grade: @grade_floor)

      materialise!(holds: true)

      {:ok, present} = Rules.snapshot_hash(@subject, [@predicate], min_grade: @grade_floor)

      refute absent == present
    end

    test "a value change changes the hash; probabilities never enter" do
      materialise!(holds: true, value: true)
      {:ok, first} = Rules.snapshot_hash(@subject, [@predicate], min_grade: @grade_floor)

      # A superseding decision, its own observation id (facts are
      # superseded, never edited).
      materialise!(value: false, holds: false, id: "66666666-6666-4666-8666-666666666666")
      {:ok, second} = Rules.snapshot_hash(@subject, [@predicate], min_grade: @grade_floor)

      refute first == second
    end

    test "grade floor participates: a grant fact under a :person floor hashes as an omission" do
      materialise!(grade: :grant)
      {:ok, with_grant} = Rules.snapshot_hash(@subject, [@predicate], min_grade: :grant)

      {:ok, under_person_floor} = Rules.snapshot_hash(@subject, [@predicate], min_grade: :person)

      assert with_grant != under_person_floor
      # The omission marker is present in the second digest's preimage —
      # verified behaviourally: nothing but the floor changed.
    end
  end

  describe "facts_and_snapshot/3" do
    test "the triples carry the predicate as its string, and the direct evaluator reads them" do
      materialise!(holds: true, value: true)

      assert {:ok, %{facts: facts, snapshot_hash: "sha256:" <> _, omissions: []}} =
               Rules.facts_and_snapshot(@subject, [@predicate], min_grade: @grade_floor)

      assert facts == [{@subject, @predicate, true}]

      bundle =
        AshRules.Ir.Bundle.new(
          [boolean_rule(@predicate)],
          [AshRules.Ir.Fact.new(@predicate, :boolean, missing: :unknown)]
        )

      assert {:ok, result} = AshRules.Evaluator.evaluate(bundle, facts)
      assert [%{outcome: :noncompliant}] = AshRules.Result.findings(result)
    end

    test "a predicate no bundle declares is returned, not refused here" do
      undeclared = "never_declared_#{System.unique_integer([:positive])}"
      materialise!(predicate: undeclared)

      assert {:ok, %{facts: [{@subject, ^undeclared, true}]}} =
               Rules.facts_and_snapshot(@subject, [undeclared], min_grade: @grade_floor)
    end

    test "deriving and evaluating facts for 100 fresh predicate names creates no atoms" do
      # Once with throwaway names to load every module the path passes
      # through: loading a module adds its own atoms, which is not what this
      # measures.
      warm = fresh_predicates(2)
      materialise_each!(warm)
      _ = derive_and_evaluate(warm)

      # The atom count is VM-wide, and another process (the logger, the
      # test formatter, a Postgrex connection) can load a module
      # mid-measurement. A path that made atoms would add at least one per
      # name on every attempt, so one clean attempt out of three is proof.
      attempts =
        for _attempt <- 1..3 do
          names = fresh_predicates(100)
          materialise_each!(names)
          before = :erlang.system_info(:atom_count)

          assert {:ok, result} = derive_and_evaluate(names)
          assert length(AshRules.Result.findings(result)) == 100

          delta = :erlang.system_info(:atom_count) - before

          for name <- names do
            assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
          end

          delta
        end

      assert 0 in attempts, "atom count grew on every attempt: #{inspect(attempts)}"
    end
  end

  describe "escalate-means-omission obligations" do
    test "review writes nothing; the predicate stays unknown" do
      assert {verdict, _} = materialise!(result: :review)
      assert verdict == :no_fact
      assert current_facts() == []

      assert {:unknown, :no_fact} =
               Query.status(AshJudgments.Test.Fact, @subject, @predicate, min_grade: @grade_floor)
    end

    test "omit supersedes a current fact — the predicate returns to unknown for every consumer" do
      assert materialise!() |> elem(0) == :materialised

      # The banding→admission pipeline's omit path:
      materialise!(result: :omitted)

      assert {:unknown, :no_fact} =
               Query.status(AshJudgments.Test.Fact, @subject, @predicate, min_grade: @grade_floor)

      assert {:ok, %{facts: []}} =
               Rules.facts_for(@subject, [@predicate], min_grade: @grade_floor)
    end

    test "the materialiser never deletes stale or expired facts — only a superseding decision moves them" do
      # A stale fact (the subject's digest moved past it).
      {verdict, decision} =
        materialise!(effective_at: ~U[2026-01-01 00:00:00Z])

      assert verdict == :materialised

      rows_before =
        Ash.read!(AshJudgments.Test.Fact, as_of: ~U[2026-01-15 00:00:00Z]) |> length()

      assert rows_before == 1

      # Time passes; nothing writes. The fact is stale on the read side…
      stale_read =
        Query.status(AshJudgments.Test.Fact, @subject, @predicate,
          min_grade: @grade_floor,
          current_digests: %{@subject => "sha256:" <> String.duplicate("9", 64)}
        )

      assert {:unknown, :stale} = stale_read

      # …and the row is STILL THERE, unsuperseded: staleness never moves a
      # fact. Even an omitted decision supersedes (a superseding decision);
      # there is no delete path at all.
      materialise!(result: :omitted, effective_at: ~U[2026-02-01 00:00:00Z])

      # The omission TRUNCATES the period (the row is not visible as-of
      # now) but nothing is deleted: the original row survives in history
      # — an as-of read before the omission still answers it.
      history =
        Ash.read!(AshJudgments.Test.Fact, as_of: ~U[2026-01-15 00:00:00Z])

      assert length(history) == rows_before

      # The original row survives in history, truncated but not deleted.
      superseded = Enum.find(history, &(&1.id == @observation_id))
      assert superseded != nil
    end

    defp current_facts do
      AshJudgments.Test.Fact
      |> Ash.Query.for_read(:for_subject, %{subject: @subject, predicate: @predicate})
      |> Ash.read!()
    end
  end

  describe "the S1-54 equivalence cross-check" do
    test "Set.membership over the facts resource matches Query.tri_state (grade floor :grant)" do
      # Three subjects: in, out, and absent (unknown).
      materialise!(subject: @subject, holds: true)

      materialise!(
        subject: @subject2,
        holds: false,
        value: false,
        id: "55555555-5555-4555-8555-555555555555"
      )

      # @subject3: no fact at all.

      subjects = [@subject, @subject2, @subject3]

      # The package's derived read.
      %{in: q_in, out: q_out, unknown: q_unknown} =
        Query.tri_state(AshJudgments.Test.Fact, subjects, @predicate, min_grade: @grade_floor)

      # The set evaluator over the same facts resource. The IR fact name is
      # the stored predicate string itself.
      schema =
        AshRules.Ir.FactSchema.new([
          AshRules.Ir.Fact.new(@predicate, :boolean, missing: :unknown)
        ])

      predicate =
        AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new("subject"), @predicate, true)

      {:ok, membership} =
        AshRules.Evaluator.Set.membership(schema, [predicate], AshJudgments.Test.Fact, [])

      assert membership.in == Enum.sort(q_in)
      assert membership.out == Enum.sort(q_out)

      # unknown: same partition. The set evaluator's universe is the
      # subjects present in the fact table (S1-54: absent subjects are the
      # host's join), so the unknown partition covers exactly the subjects
      # with rows that are not in or out — here, none (only two rows exist,
      # both decided). The package's tri_state additionally covers the
      # subject with no facts at all, which is precisely the documented
      # difference.
      set_unknown = membership.unknown
      package_unknown = q_unknown

      table_subjects = AshJudgments.Test.Fact |> Ash.read!() |> Enum.map(& &1.subject)

      # The evaluator's unknown ∩ the table's subjects must equal the
      # package's unknown subjects ∩ the table's subjects — both empty
      # here.
      assert Enum.filter(set_unknown, &(&1 in table_subjects)) ==
               Enum.filter(Enum.map(package_unknown, &elem(&1, 0)), &(&1 in table_subjects))

      # The set evaluator's universe is the subjects present in the fact
      # table (S1-54: absent subjects are the host's join), so @subject3 —
      # with no facts at all — never enters its partitions. The package's
      # tri_state DOES cover it: the host-join case is exactly what
      # Query.status/4 answers for consumers that need it.
      refute @subject3 in set_unknown
      assert {@subject3, :no_fact} in package_unknown
    end
  end

  describe "a Choice fact" do
    test "its :string one_of schema entry admits the stored option and the evaluator reads it" do
      materialise!(predicate: @choice_question_id, value: "urgent", holds: true)

      schema =
        AshJudgments.Registry.questions(AshJudgments.Test.Appointment)
        |> Rules.fact_schema_entries()
        |> fact_schema()

      assert {:ok, %{facts: [{@subject, @choice_question_id, "urgent"}] = facts}} =
               Rules.facts_and_snapshot(@subject, [@choice_question_id], min_grade: @grade_floor)

      urgent = AshRules.Ir.Bundle.new([choice_rule("urgent")], schema)
      assert {:ok, result} = AshRules.Evaluator.evaluate(urgent, facts)
      assert [%{outcome: :noncompliant}] = AshRules.Result.findings(result)

      routine = AshRules.Ir.Bundle.new([choice_rule("routine")], schema)
      assert {:ok, result} = AshRules.Evaluator.evaluate(routine, facts)
      assert AshRules.Result.findings(result) == []

      # A value outside the declared options is refused, not matched.
      outside = [{@subject, @choice_question_id, "not_an_option"}]
      assert {:error, message} = AshRules.Evaluator.evaluate(urgent, outside)
      assert message =~ "not_an_option"
    end
  end

  # Issue #42: the set evaluator filters the facts table with
  # `value == ^probe`. The column and the probe literal must both be JSON,
  # or a string-valued fact (a Choice) never matches.
  describe "the set evaluator over stored fact values" do
    test "a Choice fact is in for its option, out for another, unknown when absent" do
      materialise!(predicate: @choice_question_id, value: "urgent", holds: true)

      # @subject2 has facts, but not this one: it is in the universe and
      # its Choice is unknown, never folded into out.
      materialise!(
        subject: @subject2,
        value: true,
        id: "66666666-6666-4666-8666-666666666666"
      )

      schema =
        AshRules.Ir.FactSchema.new([
          AshRules.Ir.Fact.new(@choice_question_id, :string,
            missing: :unknown,
            one_of: ["urgent", "routine"]
          ),
          AshRules.Ir.Fact.new(@predicate, :boolean, missing: :unknown)
        ])

      assert %{in: [@subject], out: [], unknown: [@subject2]} =
               set_membership(schema, @choice_question_id, "urgent")

      assert %{in: [], out: [@subject], unknown: [@subject2]} =
               set_membership(schema, @choice_question_id, "routine")
    end

    test "number and boolean facts are found by their own value" do
      # These matched over the text column only because a coerced literal's
      # text happened to equal the stored JSON text. Over jsonb, 1000.0 must
      # also read back a float: written as 1.0e3, jsonb would return the
      # integer 1000 and the strict re-verification would drop it.
      cases = [
        {"reading_float", :float, 1000.0, 999.5},
        {"reading_integer", :integer, 80, 81},
        {"flag", :boolean, true, false},
        {"flag_false", :boolean, false, true}
      ]

      for {{name, _type, value, _other}, index} <- Enum.with_index(cases) do
        materialise!(
          predicate: name,
          value: value,
          holds: value != false,
          id: "77777777-7777-4777-8777-77777777777#{index}"
        )
      end

      schema =
        AshRules.Ir.FactSchema.new(
          for {name, type, _value, _other} <- cases,
              do: AshRules.Ir.Fact.new(name, type, missing: :unknown)
        )

      for {name, _type, value, other} <- cases do
        assert set_membership(schema, name, value) == %{in: [@subject], out: [], unknown: []},
               "#{name} = #{inspect(value)} should be in"

        assert set_membership(schema, name, other) == %{in: [], out: [@subject], unknown: []},
               "#{name} = #{inspect(other)} should be out"
      end
    end

    defp set_membership(schema, name, value) do
      predicate = AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new("subject"), name, value)

      {:ok, membership} =
        AshRules.Evaluator.Set.membership(schema, [predicate], AshJudgments.Test.Fact, [])

      Map.take(membership, [:in, :out, :unknown])
    end
  end

  describe "availability" do
    test "degrades to the structured error when ash_rules is off the path" do
      # The dep IS loaded in this repository; the off-path is exercised by
      # purging the marker (same technique as availability_off_test).
      dir = ebin_dir!(AshRules)
      :code.purge(AshRules)
      :code.delete(AshRules)
      :code.del_path(dir)

      try do
        assert {:error, {:missing_dependency, :ash_rules}} = Rules.available?()

        assert {:error, {:missing_dependency, :ash_rules}} =
                 Rules.facts_for(@subject, [@predicate])

        assert {:error, {:missing_dependency, :ash_rules}} =
                 Rules.snapshot_hash(@subject, [@predicate])
      after
        :code.add_path(dir)
        {:module, AshRules} = Code.ensure_loaded(AshRules)
      end
    end

    defp ebin_dir!(module) do
      beam = Atom.to_charlist(module) ++ ~c".beam"

      case :code.where_is_file(beam) do
        :non_existing -> flunk("#{inspect(module)} beam not on the code path")
        full -> full |> List.to_string() |> Path.dirname() |> to_charlist()
      end
    end
  end

  defp fact_schema(entries) do
    entries
    |> Enum.map(fn entry ->
      AshRules.Ir.Fact.new(entry.name, entry.type,
        missing: entry.missing,
        one_of: entry[:one_of],
        description: entry.description
      )
    end)
    |> AshRules.Ir.FactSchema.new()
  end

  defp choice_rule(option) do
    AshRules.Ir.Rule.new(
      id: "triage.urgent",
      name: "triage.urgent",
      severity: :low,
      applicability: [
        AshRules.Ir.Predicate.new(
          :has,
          AshRules.Ir.Var.new("subject"),
          @choice_question_id,
          option
        )
      ],
      outcome: AshRules.Ir.OutcomeDeclaration.new(:noncompliant, "triage.urgent")
    )
  end

  defp boolean_rule(predicate) do
    AshRules.Ir.Rule.new(
      id: predicate,
      name: predicate,
      severity: :low,
      applicability: [
        AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new("subject"), predicate, true)
      ],
      outcome: AshRules.Ir.OutcomeDeclaration.new(:noncompliant, predicate)
    )
  end

  defp fresh_predicates(n) do
    for _ <- 1..n, do: "never_an_atom_#{System.unique_integer([:positive])}"
  end

  defp materialise_each!(names) do
    for name <- names, do: materialise!(predicate: name, id: Ecto.UUID.generate())
  end

  # Derives the facts through the bridge, builds a bundle over the same
  # names and evaluates it: the whole path a host runs.
  defp derive_and_evaluate(names) do
    {:ok, %{facts: facts}} =
      Rules.facts_and_snapshot(@subject, names, min_grade: @grade_floor)

    bundle =
      AshRules.Ir.Bundle.new(
        Enum.map(names, &boolean_rule/1),
        Enum.map(names, &AshRules.Ir.Fact.new(&1, :boolean, missing: :unknown))
      )

    AshRules.Evaluator.evaluate(bundle, facts)
  end
end
