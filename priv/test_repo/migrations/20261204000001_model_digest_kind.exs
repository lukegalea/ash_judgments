# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Repo.Migrations.ModelDigestKind do
  @moduledoc """
  The kind of the recorded model digest on the test host's ledger:
  `behavioural` for a digest a profile's digest source computed, NULL for
  a weights digest. Nullable.
  """

  use Ecto.Migration

  def change do
    alter table(:test_judgments) do
      add :model_digest_kind, :text
    end
  end
end
