# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Profile.DigestSource do
  @moduledoc """
  A computed digest source: where a profile's model digest comes from when
  the runtime reports none.

  A local runtime reports a weights digest on its model-listing endpoint,
  and `AshJudgments.Profile.Digest.fetch/1` reads it there. A hosted model
  API reports no digest, and the model behind a stable name can change. For
  such a model the practical identity is behavioural: the host runs a fixed
  set of prompts at temperature 0 and hashes the outputs, and whatever else
  should move the identity (the prompt set, the bands, the call parameters)
  goes into the same hash. The host implements that here and names the
  module on the profile:

      profiles: [
        [
          name: :hosted_judge,
          model: "judge-2026-01",
          api_key: {:system, "JUDGE_API_KEY"},
          residency: :sub_processor,
          region: :ca,
          digest_source: {MyApp.Judgments.Fingerprint, prompts: :canary_v3},
          digest: {:system, "JUDGE_FINGERPRINT"},
          pin: :required
        ]
      ]

  `digest` stays the pin, the value the profile expects; the source supplies
  the value it is compared with, in place of the listing endpoint.
  `AshJudgments.Profile.warm/1` calls the source once at boot and verifies
  the result against the pin exactly as it verifies a fetched digest.

  A source that cannot compute returns `{:error, reason}`. The profile then
  degrades as it does when a listing yields no digest: `warm/1` returns
  `{:error, %AshJudgments.Profile.DigestUnavailable{}}`, so a `pin:
  :required` profile cannot pass its boot check. Nothing falls back to the
  model name. A source that raises, or returns anything but `{:ok,
  non_empty_string}` or `{:error, reason}`, is treated the same way.

  Ledger rows of a profile with a source record `model_digest_kind:
  :behavioural` beside the digest, so a reader can tell a behavioural
  fingerprint from a weights digest.

  The package calls no model here: the source is host code, and any call it
  makes goes through the host's own wire.
  """

  @moduledoc since: "0.1.0"

  @doc """
  Computes the profile's digest. `opts` are the options given with the
  module on the profile (`digest_source: {module, opts}`).
  """
  @callback compute(profile :: AshJudgments.Profile.t(), opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}
end
