# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

# Used by "mix format"
[
  # ash's formatter plugins keep the DSL blocks in our test resources shaped
  # the same way ash projects format them.
  import_deps: [:ash, :ash_a2ui],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"]
]
