# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Repo.Migrations.SplitDiscipline do
  @moduledoc """
  The ADR 0041/0047 split discipline columns on the test host's
  calibration rows: the optional schema v2 split manifest and the
  optional optimise split digest. Nullable — legacy unsplit rows are
  untouched.
  """

  use Ecto.Migration

  def change do
    alter table(:test_calibration_runs) do
      add :split_manifest, :map
      add :optimise_split_hash, :text
    end

    alter table(:test_calibration_samples) do
      add :split_manifest, :map
      add :optimise_split_hash, :text
    end
  end
end
