# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Test.FactLineage do
  @moduledoc """
  The test host's lineage rows for the facts surface (`AshJudgments.A2ui.Facts`, `:lineage`): one fact's
  `AshJudgments.Explain.fact/3` as rows, read from the test host's banding and ledger. Nothing is stored.
  """

  use Ash.Resource,
    domain: AshJudgments.Test.Domain,
    data_layer: Ash.DataLayer.Simple

  attributes do
    attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :fact_id, :uuid, public?: true, filterable?: :simple_equality
    attribute :kind, :atom, public?: true, constraints: [one_of: [:step, :gap]]
    attribute :what, :string, public?: true
    attribute :summary, :string, public?: true
    attribute :plan, :string, public?: true
    attribute :by, :string, public?: true
    attribute :at, :utc_datetime_usec, public?: true
    attribute :from, :string, public?: true
  end

  actions do
    read :read do
      primary? true
      prepare AshJudgments.Test.FactLineage.Rows
    end
  end
end
