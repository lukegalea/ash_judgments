# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Test.FactLineage.Rows do
  @moduledoc false
  use Ash.Resource.Preparation

  alias AshJudgments.Test.{Banding, Fact, FactLineage, Judgment}
  alias AshProvenance.{Address, Gap, Plan, Step}

  require Ash.Query

  @base "https://example.test/aj"

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      rows =
        case Ash.Filter.fetch_simple_equality_predicate(query.filter, :fact_id) do
          {:ok, fact_id} -> rows(fact_id)
          :error -> []
        end

      Ash.DataLayer.Simple.set_data(query, rows)
    end)
  end

  defp rows(fact_id) do
    case Ash.get(Fact, fact_id) do
      {:ok, fact} ->
        {:ok, explanation} = AshJudgments.Explain.fact(fact, links(fact), base: @base)

        (Enum.map(explanation.steps, &step/1) ++ Enum.map(explanation.gaps, &gap/1))
        |> Enum.with_index(fn row, index ->
          struct!(FactLineage, Map.merge(row, %{id: "#{fact_id}/#{index}", fact_id: fact_id}))
        end)

      _not_found ->
        []
    end
  end

  defp links(%{admission_id: nil}), do: %{}

  defp links(%{admission_id: id}) do
    case Ash.get(Banding, id) do
      {:ok, banding} ->
        observations =
          Judgment
          |> Ash.Query.filter(id in ^banding.observation_ids)
          |> Ash.read!()

        %{banding: banding, observations: observations}

      _missing ->
        %{banding: nil}
    end
  end

  defp step(%Step{} = step) do
    %{
      kind: :step,
      what: to_string(step.relation),
      summary: step.summary,
      plan: step.plan && Plan.format(step.plan),
      by: step.agent_label,
      at: step.at,
      from: iri(step.antecedent || step.entity)
    }
  end

  defp gap(%Gap{} = gap),
    do: %{kind: :gap, what: to_string(gap.kind), summary: gap.summary, from: iri(gap.of)}

  defp iri(%Address{} = address), do: Address.to_iri(address)
  defp iri(_other), do: nil
end
