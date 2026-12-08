# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.FactValuesJsonbTest do
  @moduledoc """
  `AshJudgments.Facts.ScalarJson` over a jsonb column (issue #42): writes,
  filter literals and loads agree on the JSON value, and a text column
  written by the earlier version converts to jsonb without losing a value.
  """

  use ExUnit.Case, async: false

  alias AshJudgments.Facts.ScalarJson
  alias AshJudgments.TestRepo

  @moduletag :db

  # The USING clause from ScalarJson's moduledoc, as a host's migration
  # carries it.
  @using """
  CASE WHEN value ~ '^-?[0-9.]+e'
    THEN to_jsonb(round(value::numeric, greatest(scale(value::numeric), 1)))
    ELSE value::jsonb END
  """

  # Text exactly as the earlier, text-column version stored each value:
  # its canonical JSON (strings quoted, top-level floats in their shortest
  # form, maps with sorted keys and decimal-string floats).
  @stored_text [
    ~s("urgent"),
    ~s("with \\"quotes\\" and \\u00fcnicode"),
    ~s("true"),
    "true",
    "false",
    "80",
    "-3",
    "0",
    "0.5",
    "80.0",
    "1.0e3",
    "1.5e3",
    "-2.5e3",
    "1.0e21",
    "1.0e-7",
    ~s("12.5"),
    ~s({"amount":"12.5","labels":["a","b"],"ok":true}),
    ~s([1,"x",null])
  ]

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(TestRepo)
  end

  describe "converting a text column" do
    test "every value the text column held reads back as the term it read before" do
      TestRepo.query!("CREATE TEMPORARY TABLE scalar_json_upgrade (n int, value text NOT NULL)")

      for {text, n} <- Enum.with_index(@stored_text) do
        TestRepo.query!("INSERT INTO scalar_json_upgrade VALUES ($1, $2)", [n, text])
      end

      TestRepo.query!(
        "ALTER TABLE scalar_json_upgrade ALTER COLUMN value TYPE jsonb USING #{@using}"
      )

      %{rows: rows} = TestRepo.query!("SELECT value FROM scalar_json_upgrade ORDER BY n")

      for {[stored], text} <- Enum.zip(rows, @stored_text) do
        # The earlier version's cast_stored was Jason.decode of the text.
        before = Jason.decode!(text)
        assert {:ok, after_upgrade} = Ash.Type.cast_stored(ScalarJson, stored)
        assert after_upgrade === before, "#{text} read #{inspect(after_upgrade)}"
      end
    end
  end

  describe "the column round trip" do
    test "a written value reads back as the value it was cast to" do
      TestRepo.query!("CREATE TEMPORARY TABLE scalar_json_round_trip (value jsonb)")

      terms = [
        "urgent",
        "true",
        true,
        false,
        80,
        0.5,
        80.0,
        1000.0,
        -2500.0,
        1.0e21,
        1.0e-7,
        :urgent,
        Decimal.new("12.5"),
        %{amount: 12.5, labels: [:a, "b"], ok: true},
        [1, "x", nil]
      ]

      for term <- terms do
        TestRepo.query!("DELETE FROM scalar_json_round_trip")
        {:ok, cast} = Ash.Type.cast_input(ScalarJson, term)
        {:ok, native} = Ash.Type.dump_to_native(ScalarJson, cast)
        TestRepo.query!("INSERT INTO scalar_json_round_trip VALUES ($1::jsonb)", [native])
        %{rows: [[stored]]} = TestRepo.query!("SELECT value FROM scalar_json_round_trip")

        assert {:ok, loaded} = Ash.Type.cast_stored(ScalarJson, stored)
        assert loaded === cast, "#{inspect(term)} read back as #{inspect(loaded)}"
      end
    end

    test "a filter literal is coerced to the value a write casts to" do
      for term <- ["urgent", true, 80, 1000.0, :urgent, %{b: 1, a: [2.5]}] do
        {:ok, cast} = Ash.Type.cast_input(ScalarJson, term)
        assert Ash.Type.coerce(ScalarJson, term, []) == {:ok, cast}
        # A cast value casts to itself: replaying an event's dumped value
        # writes what the live write did.
        assert Ash.Type.cast_input(ScalarJson, cast) == {:ok, cast}
        assert Ash.Type.dump_to_embedded(ScalarJson, cast, []) == {:ok, cast}
      end
    end

    test "nil is SQL NULL and a non-JSON term is refused" do
      assert Ash.Type.cast_input(ScalarJson, nil) == {:ok, nil}
      assert Ash.Type.dump_to_native(ScalarJson, nil) == {:ok, nil}
      assert {:error, _} = Ash.Type.cast_input(ScalarJson, self())
      assert {:error, _} = Ash.Type.cast_input(ScalarJson, %{a: self()})
    end
  end
end
