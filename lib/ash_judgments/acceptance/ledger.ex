# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

if Code.ensure_loaded?(AshAcceptance.Ledger) do
  defmodule AshJudgments.Acceptance.Ledger do
    @moduledoc """
    An `ash_acceptance` ledger over the host's judgment ledger: every decision and
    verdict an acceptance judge records becomes a row of the host's
    `AshJudgments.Ledger.Fragment` resource, through its `:record` create, beside
    the package's other observations.

    Optional: it compiles only when the host has `ash_acceptance`, like
    `AshJudgments.Acceptance`. Nothing else changes for a host that does not
    configure it.

        config :ash_acceptance, :judge,
          decider: {AshJudgments.Acceptance, profile: :typed_decisions},
          verdicter: {AshJudgments.Acceptance, profile: :typed_decisions},
          ledger: {AshJudgments.Acceptance.Ledger, resource: MyApp.SystemOne.Judgment},
          ...

    ## Options

    - `resource` (required): the host's ledger resource (the fragment on the host's
      base, with its `:record` create).
    - `tenant`: the tenant every entry is recorded in. `record/2` receives only this
      configuration, so a host that records per tenant loads one judge per tenant
      (the ledger's configuration is part of the judge).
    - `actor`: the actor the create runs as, through the host's policies.
    - `authorize?`: passed to the create when given; otherwise the domain's default.
    - `residency`: the residency recorded on each row (`:in_cluster` or
      `:sub_processor`); the fragment's default when not given.

    ## The mapping

    An acceptance entry's names are the ledger's names (`question_id`,
    `question_hash`, `question_version`, `family`, `subject_type`, `subject_id`,
    `predicate_id`, `atom_ids`, `state_digest`, `value`, `probabilities`,
    `confidence`, `model_version`, `model_digest`, `runtime_version`, `profile`).
    Besides those:

    - `answer_kind`: a `"decision"` is a `:choice` (one option of
      `supports | contradicts | irrelevant`, with its distribution); a `"verdict"`
      is an `:evidence` answer (a disposition over the shortlist).
    - `family` is the entry's (`"ash_acceptance"`): the question id is not in the
      exploratory namespace, so the row carries a family. Nothing bands or
      materialises from it until a band table is certified for that family.
    - `model_spec_requested` is the entry's model, or its runtime when it names no
      model.
    - `run_id` is the entry's run ids, comma-joined.
    - `model_digest_kind` is `:behavioural` when the entry's runtime names a profile
      of this package whose digest a `digest_source` computed, as on a row the
      registry's judge writes, and is otherwise left out: a weights digest. The kind
      is read from the profile in `config :ash_judgments, :profiles`; an entry with a
      digest whose profile is not there raises `AshJudgments.Profile.ProfileNotFound`,
      since a row that said nothing would claim a weights digest.
    - `state_ref` keeps what the fragment has no column for: the verdict's
      `reason` and `cited_ids`, the acceptance `band` and `band_table_version`, the
      `prompt_version`, the `tree`, the `locale` and every run id. It also keeps the
      `instrument` that answered when the entry names one. An entry that names none
      has no such key, and its row and `record_hash` are what they were before the
      key was kept.

    `record/2` answers `:ok` only when the create returned the row: committed,
    unless the caller already holds a transaction on the same repo (the cascade
    records from its own process, so it does not).
    """

    @behaviour AshAcceptance.Ledger

    alias AshJudgments.Profile
    alias AshJudgments.Profile.{Digest, ProfileNotFound}

    @state_ref_keys ~w(reason cited_ids band band_table_version prompt_version tree locale run_ids
                       instrument)

    @impl AshAcceptance.Ledger
    def configure(opts) do
      case opts[:resource] do
        nil ->
          {:error, {:invalid_config, "AshJudgments.Acceptance.Ledger needs a `resource:` option"}}

        resource when is_atom(resource) ->
          if Ash.Resource.Info.resource?(resource) and
               Ash.Resource.Info.action(resource, :record) do
            {:ok,
             %{
               resource: resource,
               tenant: opts[:tenant],
               actor: opts[:actor],
               authorize?: Keyword.fetch(opts, :authorize?),
               residency: opts[:residency]
             }}
          else
            {:error,
             {:invalid_config,
              "#{inspect(resource)} is not a ledger resource with a :record action"}}
          end

        other ->
          {:error, {:invalid_config, "expected a resource module, got #{inspect(other)}"}}
      end
    end

    @impl AshAcceptance.Ledger
    def record(conf, entry) do
      conf.resource
      |> Ash.Changeset.for_create(:record, inputs(entry, conf), create_opts(conf))
      |> Ash.create()
      |> case do
        {:ok, _row} -> :ok
        {:error, error} -> {:error, error}
      end
    end

    @doc """
    The `:record` inputs for an acceptance entry: what `record/2` sends. Writes
    nothing; the digest's kind is read from the configured profile.
    """
    @spec inputs(map(), map()) :: map()
    def inputs(entry, conf \\ %{}) do
      %{
        question_id: entry["question_id"],
        question_hash: entry["question_hash"],
        question_version: entry["question_version"],
        family: entry["family"],
        subject_type: entry["subject_type"],
        subject_id: entry["subject_id"],
        predicate_id: entry["predicate_id"],
        atom_ids: Enum.map(entry["atom_ids"] || [], &to_string/1),
        state_digest: entry["state_digest"],
        state_ref: state_ref(entry),
        answer_kind: answer_kind(entry["answer_kind"]),
        value: string(entry["value"]),
        probabilities: probabilities(entry["probabilities"]),
        confidence: decimal(entry["confidence"]),
        model_spec_requested: entry["model_version"] || entry["runtime_version"] || "custom",
        model_version: entry["model_version"],
        model_digest: entry["model_digest"],
        runtime_version: entry["runtime_version"],
        profile: entry["profile"] || "custom",
        run_id: run_id(entry["run_ids"])
      }
      |> Map.merge(digest_kind(entry["model_digest"], entry["runtime_version"]))
      |> then(fn inputs ->
        case conf[:residency] do
          nil -> inputs
          residency -> Map.put(inputs, :residency, residency)
        end
      end)
    end

    defp create_opts(conf) do
      [tenant: conf.tenant, actor: conf.actor]
      |> then(fn opts ->
        case conf.authorize? do
          {:ok, authorize?} -> Keyword.put(opts, :authorize?, authorize?)
          :error -> opts
        end
      end)
    end

    # The entry has no field for the kind, but its runtime names the profile
    # (`AshJudgments.Acceptance.identity/1`). Only a behavioural digest passes the
    # key, so a host ledger without the column keeps working for the others.
    defp digest_kind(digest, "ash_judgments:" <> name) when is_binary(digest) do
      case Enum.find(Profile.registry(), &(to_string(&1.name) == name)) do
        nil ->
          raise ProfileNotFound, name: name

        profile ->
          if Digest.kind(profile) == :behavioural,
            do: %{model_digest_kind: :behavioural},
            else: %{}
      end
    end

    defp digest_kind(_digest, _runtime), do: %{}

    defp answer_kind("decision"), do: :choice
    defp answer_kind("verdict"), do: :evidence
    defp answer_kind(other), do: other

    defp state_ref(entry) do
      entry
      |> Map.take(@state_ref_keys)
      |> Map.reject(fn {_key, value} -> is_nil(value) end)
    end

    defp run_id(nil), do: nil
    defp run_id([]), do: nil
    defp run_id(ids), do: Enum.map_join(ids, ",", &to_string/1)

    defp string(nil), do: nil
    defp string(value), do: to_string(value)

    defp probabilities(nil), do: nil

    defp probabilities(map) when is_map(map),
      do: Map.new(map, fn {k, v} -> {to_string(k), decimal_string(v)} end)

    defp decimal(nil), do: nil
    defp decimal(%Decimal{} = d), do: d
    defp decimal(value) when is_float(value), do: Decimal.from_float(value)
    defp decimal(value) when is_integer(value), do: Decimal.new(value)

    defp decimal_string(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])
    defp decimal_string(value) when is_integer(value), do: Integer.to_string(value)
    defp decimal_string(%Decimal{} = value), do: Decimal.to_string(value)
    defp decimal_string(value) when is_binary(value), do: value
  end
end
