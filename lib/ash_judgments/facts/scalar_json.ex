# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Facts.ScalarJson do
  @moduledoc """
  The facts table's value type: any JSON-encodable term, SCALARS first
  ([L]1): `true`, `"urgent"`, `80`. Wrapper maps only for genuinely
  composite values (extraction structs), where the bridge declares the
  schema entry `:map`.

  ## Storage

  The column is `jsonb` (storage type `:map`), and every path a value
  takes agrees on one form, the JSON value the term denotes:

  - `cast_input/2` (writes) and `coerce/2` (filter literals, such as the
    set evaluator's `value == ^probe`) normalise the term. Strings,
    booleans, integers and floats are kept as they are; an atom becomes
    its string. A map, list, tuple or struct becomes its canonical JSON
    (`AshJudgments.Registry.Canonical`) decoded again: string keys, and
    floats and `Decimal`s inside it as decimal strings (RFC §4.3).
  - `dump_to_native/2` hands that value to the driver, which sends it as
    JSON. A float goes in plain decimal notation with a fraction
    (`1000.0`, never `1.0e3`), so jsonb keeps it a float.
  - `cast_stored/2` takes the decoded JSON value back as it is.

  The data layer therefore compares JSON with JSON: a probe of `"urgent"`
  matches a stored `"urgent"`. jsonb compares numbers numerically (`80`
  equals `80.0`), so the data layer's equality is a superset of
  `AshRules.Ir.values_equal?/2`, and the set evaluator re-verifies each
  candidate strictly (S1-54).

  `nil` is SQL `NULL` (a banding row that proposes no fact value, §7.1),
  never the JSON `null`.

  ## Upgrading from a text column

  Before this type was jsonb, it stored the canonical JSON text in a
  `text` column. Every stored value is JSON text, so the column converts
  in place. Regenerate the host migration and give the type change this
  `USING` clause (the generator emits none, and Postgres will not cast
  text to jsonb implicitly):

      ALTER TABLE facts ALTER COLUMN value TYPE jsonb USING
        CASE WHEN value ~ '^-?[0-9.]+e'
          THEN to_jsonb(round(value::numeric, greatest(scale(value::numeric), 1)))
          ELSE value::jsonb END

  `value::jsonb` alone keeps strings, booleans, integers, maps and lists.
  The `CASE` is for a float the earlier version wrote in exponent form:
  it wrote `1000.0` as `1.0e3`, which jsonb would read as the integer
  `1000`; the clause keeps the fraction, so it reads back as `1000.0`.
  """

  @moduledoc since: "0.1.0"

  use Ash.Type

  @impl Ash.Type
  def storage_type(_constraints), do: :map

  @impl Ash.Type
  def cast_input(nil, _constraints), do: {:ok, nil}

  def cast_input(value, _constraints) do
    case normalise(value) do
      {:ok, json} -> {:ok, json}
      :error -> {:error, "value must be JSON-encodable"}
    end
  end

  @impl Ash.Type
  def cast_stored(value, _constraints), do: {:ok, value}

  @impl Ash.Type
  def dump_to_native(nil, _constraints), do: {:ok, nil}

  def dump_to_native(value, _constraints) do
    case normalise(value) do
      {:ok, json} when is_float(json) -> {:ok, Jason.Fragment.new(plain_decimal(json))}
      {:ok, json} -> {:ok, json}
      :error -> :error
    end
  end

  # Event-data round-trip (ash_events): the wrapper helpers dump attribute
  # values into event `data` and hand them back to the action on replay,
  # where cast_input runs again. The JSON value is a fixed point of
  # cast_input, so a replayed write stores what the live one did.
  @impl Ash.Type
  def dump_to_embedded(value, constraints), do: cast_input(value, constraints)

  # The JSON value a term denotes. Idempotent — a normalised value
  # normalises to itself — which is what makes coerce (filter literals)
  # and cast_input (writes) agree.
  defp normalise(value) when is_binary(value), do: {:ok, value}
  defp normalise(value) when is_boolean(value), do: {:ok, value}
  defp normalise(value) when is_integer(value), do: {:ok, value}
  defp normalise(value) when is_float(value), do: {:ok, value}
  defp normalise(value) when is_atom(value), do: {:ok, Atom.to_string(value)}

  defp normalise(value) when is_map(value) or is_list(value) or is_tuple(value) do
    {:ok, value |> AshJudgments.Registry.Canonical.encode() |> Jason.decode!()}
  rescue
    ArgumentError -> :error
    Protocol.UndefinedError -> :error
  end

  defp normalise(_value), do: :error

  # jsonb keeps a number's written scale: `1000.0` reads back as a float,
  # `1.0e3` (the shortest form, which Jason would send) as the integer.
  defp plain_decimal(float) do
    text = float |> Decimal.from_float() |> Decimal.to_string(:normal)
    if String.contains?(text, "."), do: text, else: text <> ".0"
  end
end
