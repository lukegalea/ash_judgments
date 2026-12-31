# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.TestRepo.Migrations.LedgerResidencyNullable do
  @moduledoc false
  use Ecto.Migration

  # As the ledger fragment declares it, and so as a host's generated table has it.
  def up, do: execute("ALTER TABLE test_judgments ALTER COLUMN residency DROP NOT NULL")
  def down, do: execute("ALTER TABLE test_judgments ALTER COLUMN residency SET NOT NULL")
end
