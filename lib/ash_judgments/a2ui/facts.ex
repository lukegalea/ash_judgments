# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0
defmodule AshJudgments.A2ui.Facts do
  @moduledoc """
  The facts surface: the facts current now, per subject and predicate,
  with the value, whether it holds, its status (in, out or unknown with
  the reason), the grade it was admitted at and the admission behind it.
  Search by subject. Read-only: a fact changes only through a new
  admission or a person's verdict.

  ## Contract

  On the facts resource (`:resource`): the read `:read_action` (default
  `:current`, which both facts fragments declare and which loads
  `status`).

  ## Lineage (optional)

  With `:lineage`, each row offers a select button, and the selected fact's
  lineage is listed under the table: where its value came from, as the
  rows of an `AshProvenance.Explanation` of the fact's `value` (for
  example the one `AshJudgments.Explain.fact/3` builds). Each row is a
  step of the explanation or a typed gap where it stops, so a link that is
  missing reads as a gap ("not recorded", "hidden from you"), never as a
  blank row or as a pass.

  `:lineage` names the resource of those rows. It is read with its `:read`
  action (`:lineage_read_action`), filtered on its `fact_id` attribute to
  the selected fact's id, as the surface's actor, so the host's reads of
  the chain run under that actor's policies. Its public fields:

  - `fact_id`: the fact the row explains;
  - `kind`: `:step` or `:gap`;
  - `what`: the step's relation, or the gap's kind, in words;
  - `summary`, `plan`, `by`, `at` and `from`: the step's summary, the
    plan it ran (`key@version#hash8`), the agent, when, and the address it
    came from; a gap carries what it knows of these.

  The read never calls a model: the chain is records already written.
  """
  @moduledoc since: "0.3.3"

  defmacro __using__(opts) do
    resource = Keyword.fetch!(opts, :resource)
    surface_id = Keyword.get(opts, :surface_id, "judgment_facts")
    title = Keyword.get(opts, :title, "Facts")
    read_action = Keyword.get(opts, :read_action, :current)
    lineage = Keyword.get(opts, :lineage)
    lineage_read_action = Keyword.get(opts, :lineage_read_action, :read)

    lineage_context =
      if lineage do
        quote do
          context :fact do
            resource unquote(resource)
            picker false
          end
        end
      end

    # With the lineage table beside it, the facts table is one of two and is
    # named, so its heading and empty state say "Facts".
    lineage_select =
      if lineage do
        quote do
          label "Facts"
          select_context :fact
        end
      end

    lineage_table =
      if lineage do
        quote do
          query :lineage do
            page_size 100
          end

          component :table, :lineage do
            heading "Where this fact came from"

            description "Each step behind the selected fact's value, and where the record stops."

            resource unquote(lineage)
            read_action unquote(lineage_read_action)
            fields [:what, :kind, :summary, :plan, :by, :at, :from]
            query :lineage
            context_filter fact_id: :fact
            require_context [:fact]

            row_layout do
              title :what
              badge :kind
              badge_text step: "Recorded", gap: "Gap"
              badge_tones step: :success, gap: :warning
              meta [:summary, :plan, :by, :at, :from]
              columns 2
            end
          end

          field :what do
            label "What"
          end

          field :kind do
            label "Recorded?"
          end

          field :summary do
            label "Summary"
          end

          field :plan do
            label "Plan"
          end

          field :by do
            label "By"
          end

          field :at do
            label "When"
          end

          field :from do
            label "From"
          end
        end
      end

    quote do
      use AshA2ui.Standalone

      a2ui do
        for_resource unquote(resource)
        surface_id unquote(surface_id)
        title unquote(title)
        record_label "fact"

        unquote(lineage_context)

        query :facts do
          search_fields [:subject_id, :predicate]
          sortable [:subject_id, :predicate]
          default_sort subject_id: :asc
          page_size 25
        end

        component :table do
          fields [:subject_id, :predicate, :value, :holds, :admission_grade, :admission_id]
          read_action unquote(read_action)
          query :facts
          unquote(lineage_select)

          row_layout do
            title :subject_id
            badge :holds
            meta [:predicate, :value, :admission_grade, :admission_id]
            columns 2
          end
        end

        unquote(lineage_table)

        field :subject_id do
          label "Subject"
        end

        field :admission_grade do
          label "Admitted as"
        end

        field :admission_id do
          label "Admission"
        end
      end
    end
  end
end
