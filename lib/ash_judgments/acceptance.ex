# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

if Code.ensure_loaded?(AshAcceptance.Judge.Verdicter) do
  defmodule AshJudgments.Acceptance do
    @moduledoc """
    An `ash_acceptance` judge on this package's instruments: stages 3 (decide)
    and 4 (verdict) of the acceptance cascade answered through an
    `AshJudgments.Profile`, over upstream `ash_ai` evaluate, like every other
    question this package asks.

    `ash_acceptance` owns the judge as behaviours (`AshAcceptance.Judge.Decider`,
    `AshAcceptance.Judge.Verdicter`, `AshAcceptance.Judge.Component`); this module
    is one implementation of them. Optional: it compiles only when the host has
    `ash_acceptance`. Declare it with no `ref:`, and pin the commit in the host's
    `mix.lock`; it then needs no `override:`:

        {:ash_acceptance, github: "lukegalea/ash_acceptance"}

        config :ash_acceptance, :judge,
          embedder: {SomeEmbedder, []},
          reranker: {SomeReranker, []},
          decider: {AshJudgments.Acceptance, profile: :typed_decisions},
          verdicter: {AshJudgments.Acceptance, profile: :typed_decisions},
          ledger: {AshJudgments.Acceptance.Ledger, resource: MyApp.SystemOne.Judgment}

    ## What each stage asks

    - **Decide** (`decide/3`): one `AshAi.Evaluate.Choice` per candidate atom over
      the request's options (`supports | contradicts | irrelevant`), with the atom
      as the state. The answer's probabilities are the instrument's distribution.
    - **Verdict** (`verdict/2`): one `AshJudgments.Evaluate.Evidence` over the
      shortlist, its `source_enum` the shortlist's ids, so a citation outside the
      shortlist is a cast failure, never a verdict. The citations come from
      companion choices in the same request, one per shortlisted atom ("does this
      atom bear on the criterion"), because a choice has no `source_ids` slot on a
      schema-driven serve: an atom is cited when the instrument's chosen option is
      `bears` (`AshJudgments.Registry.Judge.Companion`). A reply that leaves one
      unanswered is `{:error, {:bad_response, _}}`, never a verdict with fewer
      citations. `not_applicable` is answered as `insufficient`: unknown
      never passes. The verdict carries the instrument's own `confidence`, which
      a certified band table's minimum is compared with; a reply whose confidence
      is missing or is not a number from 0 to 1 is `{:error, {:bad_response, _}}`.

    Text only: a figure's transcription is in its atom's text, and the image is not
    sent (the evidence type has no image channel).

    ## Identity

    `identity/1` names the model, the runtime and the model digest every verdict
    records. The digest is the profile's `digest`, read from the environment when it
    is `{:system, var}`, or what its `digest_source` computes, checked against the
    pin when there is one. A declared digest that cannot be read stops the judge
    (`:digest_unavailable`, or `:digest_mismatch`); it is nil only for a profile that
    declares none. Each component asks for itself, so a source runs once for the
    decider and once for the verdicter, inside the judge's timeout.

    ## Recording

    `ash_acceptance` writes every decision and verdict to its own ledger before it
    uses it, so this module records nothing itself (record, don't recompute: the
    acceptance ledger is the record of these calls). Admission is the acceptance
    band table's, never this module's. `AshJudgments.Acceptance.Ledger` is that
    ledger over the host's judgment ledger resource, so the judge's entries land
    beside this package's other observations:

        ledger: {AshJudgments.Acceptance.Ledger, resource: MyApp.SystemOne.Judgment}

    ## Options

    - `profile` (required): the `AshJudgments.Profile` name.
    - `req_llm`: a ReqLLM stand-in module, for tests.
    - `concurrency`: decisions in flight (default 4).
    - `tenant`: the tenant the host's `AshJudgments.ResidencyPolicy` is asked about,
      with the family `:ash_acceptance`, before every call. A host that allows a
      sub-processor per tenant loads one judge per tenant, as for the ledger's
      `tenant`; give it to the decider and the verdicter both. Without it the policy
      is asked about `nil`.
    """

    @behaviour AshAcceptance.Judge.Component
    @behaviour AshAcceptance.Judge.Decider
    @behaviour AshAcceptance.Judge.Verdicter

    alias AshJudgments.Profile
    alias AshJudgments.Profile.{Digest, DigestMismatch, DigestUnavailable}
    alias AshJudgments.Registry.Judge.Companion

    # The companion wording for a criterion over a shortlist; `{id}` is the atom's.
    @citation_wording %{
      instructions:
        "Look only at the shortlisted atom with id {id}. Is it evidence that the criterion, " <>
          "or any one part of it, holds or fails?",
      descriptions: [
        bears: "The atom shows that some part of the criterion holds or fails",
        does_not_bear: "The atom shows nothing about any part of the criterion"
      ]
    }

    # Dialyzer narrows Profile.model_spec/3's success typing to its error union
    # (the false-positive shape profile.ex's resolver and the exploration run
    # carry), so the :ok arms of resolve/1 and evaluate/6 read as unreachable and
    # everything after them as uncalled. Silenced at the inference point and its
    # cascade; the compile-time type checker is the real gate.
    @dialyzer [
      {:nowarn_function,
       evaluate: 6,
       resolve: 1,
       decide_one: 3,
       verdict: 2,
       disposition: 1,
       number: 2,
       safe_atom: 1,
       describe: 1}
    ]

    @impl AshAcceptance.Judge.Component
    def configure(opts) do
      case opts[:profile] do
        nil ->
          {:error, {:invalid_config, "AshJudgments.Acceptance needs a `profile:` option"}}

        name ->
          case Profile.fetch(name) do
            {:ok, profile} ->
              {:ok,
               %{
                 profile: profile,
                 req_llm: opts[:req_llm],
                 concurrency: opts[:concurrency] || 4,
                 tenant: opts[:tenant]
               }}

            {:error, error} ->
              {:error, {:invalid_config, Exception.message(error)}}
          end
      end
    end

    @impl AshAcceptance.Judge.Component
    def identity(%{profile: profile}) do
      with {:ok, digest} <- digest(profile) do
        {:ok,
         %{
           "model" => to_string(profile.model),
           "digest" => digest,
           "runtime" => "ash_judgments:#{profile.name}"
         }}
      end
    end

    # The digest the verdicts record. nil only for a profile that declares none:
    # a declared one that cannot be read is an error, or two model builds would
    # be recorded as the same judge.
    defp digest(%Profile{digest_source: nil} = profile), do: pin(profile)

    defp digest(%Profile{} = profile) do
      with {:ok, _pin} <- pin(profile),
           {:ok, computed} <- Digest.fetch(profile),
           :ok <- Digest.verify(profile, computed) do
        {:ok, computed}
      else
        {:error, %DigestUnavailable{} = error} -> {:error, {:digest_unavailable, describe(error)}}
        {:error, %DigestMismatch{} = error} -> {:error, {:digest_mismatch, describe(error)}}
        {:error, _reason} = error -> error
      end
    end

    defp pin(%Profile{digest: {:system, var}, name: name}) do
      case String.trim(ScopedEnv.os_env(var) || "") do
        "" ->
          {:error,
           {:digest_unavailable, "#{var}, which holds the digest of profile #{name}, is not set"}}

        digest ->
          {:ok, digest}
      end
    end

    defp pin(%Profile{digest: digest}), do: {:ok, digest}

    @impl AshAcceptance.Judge.Decider
    def decide(conf, request, candidates) do
      candidates
      |> Task.async_stream(&decide_one(conf, request, &1),
        max_concurrency: conf.concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.reduce_while({:ok, []}, fn
        {:ok, {:ok, d}}, {:ok, acc} -> {:cont, {:ok, [d | acc]}}
        {:ok, {:error, _} = error}, _acc -> {:halt, error}
      end)
      |> case do
        {:ok, ds} -> {:ok, Enum.reverse(ds)}
        error -> error
      end
    end

    defp decide_one(conf, request, %{id: id, text: text}) do
      # The request's options are `%{"id", "description"}` (or bare ids); the
      # instrument's criteria are option => description.
      criteria =
        Map.new(request["options"] || AshAcceptance.Judge.Decider.options(), fn
          %{"id" => option} = o -> {to_string(option), o["description"]}
          option -> {to_string(option), nil}
        end)

      state = %{
        "notes" => request["notes"],
        "evidence" => %{"id" => to_string(id), "text" => text}
      }

      with {:ok, answer} <-
             evaluate(conf, AshAi.Evaluate.Choice, [], state, request["question"], criteria) do
        probabilities =
          Map.new(Map.keys(criteria), fn o -> {o, number(answer.probabilities, o)} end)

        {:ok, %{answer: to_string(answer.value), probabilities: probabilities}}
      end
    end

    @impl AshAcceptance.Judge.Verdicter
    def verdict(conf, %{"criterion" => criterion, "shortlist" => shortlist} = request) do
      ids = Enum.map(shortlist, &to_string(&1.id))

      state = %{
        "criterion" => criterion,
        "shortlist" =>
          Enum.map(shortlist, fn atom ->
            %{"id" => to_string(atom.id), "kind" => atom[:kind], "text" => atom.text}
          end)
      }

      instructions =
        "#{request["system"]}\n\nCriterion: #{criterion}\n" <>
          "Does the shortlist support the criterion, contradict it, or is it insufficient?"

      with {:ok, answer} <-
             evaluate(
               conf,
               AshJudgments.Evaluate.Evidence,
               [source_enum: ids],
               state,
               instructions,
               nil
             ) do
        verdict = disposition(answer.value)

        {:ok,
         %{
           verdict: verdict,
           confidence: answer.confidence,
           reason:
             "the instrument answered #{answer.value} " <>
               "(confidence #{Float.round(answer.confidence * 1.0, 3)})",
           cited_ids: if(verdict == "insufficient", do: [], else: answer.source_ids)
         }}
      end
    end

    defp disposition(value) when value in [:supports, :contradicts], do: Atom.to_string(value)
    defp disposition(_insufficient_or_not_applicable), do: "insufficient"

    defp number(map, key) do
      case Map.get(map, key) || Map.get(map, safe_atom(key)) do
        n when is_number(n) -> n * 1.0
        _ -> 0.0
      end
    end

    defp safe_atom(key) when is_binary(key) do
      String.to_existing_atom(key)
    rescue
      ArgumentError -> nil
    end

    # One question (with its companion, for a verdict) over upstream evaluate, the
    # explore tier's ad-hoc call shape: a synthetic action carries the return type
    # and its initialized constraints; nothing is declared or registered.
    defp evaluate(conf, type, constraints, state, instructions, criteria) do
      with {:ok, constraints} <- init(type, constraints),
           {:ok, model, req_llm_opts} <- resolve(conf) do
        opts =
          [
            state: state,
            questions: %{instructions: instructions, criteria: criteria},
            model: model,
            req_llm_opts: req_llm_opts
          ]
          |> then(&if conf.req_llm, do: Keyword.put(&1, :req_llm, conf.req_llm), else: &1)

        action = %Ash.Resource.Actions.Action{
          name: :acceptance,
          returns: type,
          constraints: constraints
        }

        question = %{type: type, constraints: constraints}
        input = %{action: action, arguments: %{}}

        case Companion.evaluate(question, false, input, opts, %{}, @citation_wording) do
          {:ok, answer} -> {:ok, answer}
          {:error, error} -> {:error, {:bad_response, describe(error)}}
        end
      else
        {:error, %{__exception__: true} = error} -> {:error, {:invalid_config, describe(error)}}
        {:error, error} -> {:error, {:invalid_config, describe(error)}}
      end
    end

    # The decider asks from a linked task, where a raise, an exit or a throw would
    # take the caller down, so each is a refusal. This package's own errors about the
    # profile keep their message. A host policy's error is the host's, so only the
    # exception's name is given, and nothing of an exit or a throw.
    defp resolve(%{profile: profile} = conf) do
      with {:ok, model} <-
             Profile.model_spec(profile, %{}, %{tenant: conf.tenant, family: :ash_acceptance}),
           {:ok, req_llm_opts} <- Profile.req_llm_opts(profile) do
        {:ok, model, req_llm_opts}
      end
    rescue
      error in [Profile.FloatingAlias, Profile.MissingEnv, Profile.MissingPin] ->
        {:error, "resolving profile #{profile.name}: #{Exception.message(error)}"}

      error ->
        {:error, "resolving profile #{profile.name} raised #{inspect(error.__struct__)}"}
    catch
      :exit, _reason -> {:error, "resolving profile #{profile.name} exited"}
      :throw, _value -> {:error, "resolving profile #{profile.name} threw"}
    end

    defp init(type, constraints) do
      case Ash.Type.init(type, constraints) do
        {:ok, initialized} -> {:ok, initialized}
        {:error, error} -> {:error, "invalid constraints: #{inspect(error)}"}
      end
    end

    # Never an endpoint: a URL in an upstream message is replaced before it is returned.
    defp describe(%{__exception__: true} = error), do: scrub(Exception.message(error))
    defp describe(error) when is_binary(error), do: scrub(error)
    defp describe(error), do: scrub(inspect(error))

    defp scrub(text), do: Regex.replace(~r{\b[a-z][a-z0-9+.-]*://[^\s"']+}i, text, "<endpoint>")
  end
end
