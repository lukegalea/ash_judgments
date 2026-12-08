# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Lineage.InvalidContext do
  @moduledoc """
  The action context's `:ash_agent` names an invocation or a run in a shape ash_agent never
  writes (`AshJudgments.Lineage.from_context/1`). `field` is the part that is wrong; `value`
  is its value, except for a whole `:ash_agent` that is not a map, which is not kept (it may
  hold a lease token). A Splode error (class `:framework`): the context is set by code, not
  by the caller's input.
  """

  @moduledoc since: "0.4.0"

  use Splode.Error, fields: [:field, :value], class: :framework

  @type t :: %__MODULE__{}

  def message(%{field: :ash_agent}) do
    "the action context's :ash_agent is not a map, so it names no lineage"
  end

  def message(%{field: field, value: value}) do
    "the action context's ash_agent.#{field} is #{inspect(value)}, which is not a shape " <>
      "ash_agent writes; no lineage is recorded from it"
  end
end
