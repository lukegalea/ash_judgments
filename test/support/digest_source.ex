# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Test.DigestSource do
  @moduledoc """
  A computed digest source for the tests: answers whatever its `:result`
  option says (or raises with `:raise`), and tells the `:notify` process
  which profile and options it was called with.
  """

  @behaviour AshJudgments.Profile.DigestSource

  @impl true
  def compute(profile, opts) do
    if pid = opts[:notify], do: send(pid, {:digest_source_called, profile.name, opts})
    if message = opts[:raise], do: raise(message)
    Keyword.fetch!(opts, :result)
  end
end
