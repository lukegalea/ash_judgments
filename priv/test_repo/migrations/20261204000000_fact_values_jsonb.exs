# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Repo.Migrations.FactValuesJsonb do
  @moduledoc """
  `AshJudgments.Facts.ScalarJson` stores the JSON value in a jsonb column
  (issue #42); it stored canonical JSON text before. The conversion is the
  one a host makes: the `USING` clause from the type's moduledoc, which
  keeps every stored value (`AshJudgments.FactValuesJsonbTest`).
  """

  use Ecto.Migration

  @using """
  CASE WHEN value ~ '^-?[0-9.]+e'
    THEN to_jsonb(round(value::numeric, greatest(scale(value::numeric), 1)))
    ELSE value::jsonb END
  """

  def up do
    for table <- ~w(test_facts test_legacy_facts) do
      execute "ALTER TABLE #{table} ALTER COLUMN value TYPE jsonb USING #{@using}"
    end
  end

  def down do
    for table <- ~w(test_facts test_legacy_facts) do
      execute "ALTER TABLE #{table} ALTER COLUMN value TYPE text USING value::text"
    end
  end
end
