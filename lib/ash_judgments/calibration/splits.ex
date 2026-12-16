# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Calibration.Splits do
  @moduledoc """
  The four-way split discipline of ADR 0041 / ADR 0047: everything a learner
  can touch (`optimise`), everything a calibration claim is earned on
  (`calibration`), everything held back (`test`), and everything drawn for
  random audit (`audit`) are disjoint by construction, and the disjointness
  is carried with the artifacts it protects.

  Three enforcement points:

    * `assign_split/2` — a deterministic, salted draw over cumulative
      weights, for hosts that carve a split out of a live accumulation.
      `:audit` is never drawn: audit membership comes only from audit
      sampling, `audit?/3`.
    * `partition_eval_pairs/2` — an eval-set document's pairs are
      partitioned before they calibrate anything. Legacy documents (no
      split annotations, no optimise markers) pass through untouched;
      documents that declare splits get their calibration split isolated,
      an optimise/calibration overlap refused, and a manifest for
      `Calibration.Fragment`'s `split_manifest` to store (schema v2:
      `{"disjoint": bool, "calibration_split_hash": ...,
      "optimise_split_hash": ..., "test_split_hash": ...,
      "audit_split_hash": ..., "counts": {...}}`).
    * `verify_calibration_run/2` — the split findings `Calibration.verify/3`
      folds into its publish-time refusal: a run whose manifest says
      non-disjoint, or whose optimise hash collides with its calibration
      split or its own eval set, is refused.

  A run recorded without a split manifest, and a document without split
  annotations, verify exactly as before: the discipline is additive.
  """

  @moduledoc since: "0.3.4"

  @splits [:optimise, :calibration, :test, :audit]

  @default_weights [optimise: 25, calibration: 50, test: 25]

  @type split() :: :optimise | :calibration | :test | :audit

  @doc "The splits the discipline recognises."
  @doc since: "0.3.4"
  @spec valid_splits() :: [split()]
  def valid_splits, do: @splits

  @doc """
  Deterministically assigns a string key to a split by a salted SHA-256 draw
  over cumulative weights (defaults: 25 optimise / 50 calibration / 25 test).

  Raises `ArgumentError` for a blank key or weights that are not three
  non-negative integers summing to 100. `:audit` is never drawn.
  """
  @doc since: "0.3.4"
  @spec assign_split(term(), keyword()) :: :optimise | :calibration | :test
  def assign_split(key, opts \\ [])

  def assign_split(key, opts) when is_binary(key) and key != "" do
    salt = Keyword.get(opts, :salt, "default")
    weights = Keyword.get(opts, :weights, @default_weights)
    validate_weights!(weights)

    bucket =
      :crypto.hash(:sha256, salted(key, salt))
      |> :binary.decode_unsigned()
      |> rem(100)

    weights
    |> cumulative()
    |> Enum.find(:test, fn {_split, upper} -> bucket < upper end)
    |> elem(0)
  end

  def assign_split(key, _opts) when is_atom(key) and not is_nil(key),
    do: assign_split(Atom.to_string(key), [])

  def assign_split(key, _opts),
    do: raise(ArgumentError, "split key must be a non-empty string, got #{inspect(key)}")

  defp validate_weights!(weights) do
    splits = Keyword.keys(weights)

    valid =
      Enum.sort(splits) == [:calibration, :optimise, :test] and
        Enum.all?(weights, fn {_split, weight} -> is_integer(weight) and weight >= 0 end) and
        Enum.sum(Keyword.values(weights)) == 100

    unless valid do
      raise ArgumentError,
            "split weights must be non-negative integers for :optimise, :calibration and " <>
              ":test summing to 100, got #{inspect(weights)}"
    end
  end

  defp cumulative(weights) do
    {mapped, _total} =
      Enum.map_reduce(weights, 0, fn {split, weight}, acc ->
        upper = acc + weight
        {{split, upper}, upper}
      end)

    mapped
  end

  defp salted(key, salt), do: :crypto.hash(:sha256, salt <> ":" <> key)

  @doc """
  Whether `key` is drawn into the random audit at `per_10_000` (`200` draws
  2%). The draw is `audit_draw/2`: deterministic per key and salt, so a
  retried job draws the same keys, and independent of `assign_split/2`'s draw
  for the same key and salt. It depends on nothing about the case but its key,
  so what it draws is a uniform sample of what it is offered.

  Raises `ArgumentError` for a rate outside `0..10_000`.
  """
  @doc since: "0.3.4"
  @spec audit?(String.t(), 0..10_000, keyword()) :: boolean()
  def audit?(key, per_10_000, opts \\ [])

  def audit?(key, per_10_000, opts)
      when is_integer(per_10_000) and per_10_000 >= 0 and per_10_000 <= 10_000 do
    audit_draw(key, opts) < per_10_000
  end

  def audit?(_key, per_10_000, _opts),
    do: raise(ArgumentError, "an audit rate is 0..10000 per 10,000, got #{inspect(per_10_000)}")

  @doc """
  The audit draw for `key`: an integer in `0..9999` from a salted SHA-256
  (option `:salt`, default `"default"`). `audit?/3` draws a key when this is
  below the rate, so a host that records the draw can show why a key was or
  was not drawn at any rate.

  Raises `ArgumentError` for a blank key.
  """
  @doc since: "0.3.4"
  @spec audit_draw(String.t(), keyword()) :: 0..9999
  def audit_draw(key, opts \\ [])

  def audit_draw(key, opts) when is_binary(key) and key != "" do
    salt = Keyword.get(opts, :salt, "default")

    :crypto.hash(:sha256, salted(key, salt <> ":audit"))
    |> :binary.decode_unsigned()
    |> rem(10_000)
  end

  def audit_draw(key, _opts),
    do: raise(ArgumentError, "audit key must be a non-empty string, got #{inspect(key)}")

  @doc """
  A stable digest over a set of ids: `"sha256:" <> hex` of the sorted unique
  stringified ids, newline-joined. Two disjoint sets share a digest only if
  they hold the same ids.
  """
  @doc since: "0.3.4"
  @spec split_digest(Enum.t()) :: String.t()
  def split_digest(ids) do
    payload =
      ids
      |> Enum.map(&to_string/1)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.join("\n")

    "sha256:" <> Base.encode16(:crypto.hash(:sha256, payload), case: :lower)
  end

  @doc """
  `:ok` when the two id sets share nothing, `{:error, {:split_overlap, ids}}`
  (sorted) when they intersect.
  """
  @doc since: "0.3.4"
  @spec verify_disjoint(Enum.t(), Enum.t()) :: :ok | {:error, {:split_overlap, [String.t()]}}
  def verify_disjoint(optimise_ids, calibration_ids) do
    overlap =
      MapSet.new(optimise_ids, &to_string/1)
      |> MapSet.intersection(MapSet.new(calibration_ids, &to_string/1))
      |> MapSet.to_list()
      |> Enum.sort()

    if overlap == [], do: :ok, else: {:error, {:split_overlap, overlap}}
  end

  @doc """
  Partitions an eval-set document's raw pairs into the calibration split,
  with a manifest describing the whole four-way partition. The eval-set
  schema v2: an optional per-pair `"split"` in
  `~w(optimise calibration test audit)`, an optional document-level
  `"optimise_ids"`.

    * No pair annotated and no optimise marker in the document: a legacy
      unsplit document — every pair passes, no manifest.
    * Some pairs annotated and some not: `{:error, :mixed_split_annotations}`.
    * An annotation outside the four splits: `{:error, {:invalid_split, value}}`.
    * An id in both `optimise` and `calibration`: `{:error, {:split_overlap, ids}}`.
    * A document-level `optimise_split_hash` equal to the calibration
      split's digest: `{:error, :optimise_calibration_hash_collision}`.
    * Split annotations with an empty calibration split:
      `{:error, :empty_calibration_split}`.

  Returns `{:ok, %{pairs: calibration_pairs, manifest: manifest | nil}}`.
  """
  @doc since: "0.3.4"
  @spec partition_eval_pairs([map()], map()) ::
          {:ok, %{pairs: [map()], manifest: map() | nil}} | {:error, term()}
  def partition_eval_pairs(pairs, doc) when is_list(pairs) and is_map(doc) do
    annotated = Enum.filter(pairs, &(is_map(&1) and is_binary(&1["split"])))

    cond do
      annotated == [] and no_optimise_markers?(doc) ->
        {:ok, %{pairs: pairs, manifest: nil}}

      annotated != [] and length(annotated) != length(pairs) ->
        {:error, :mixed_split_annotations}

      true ->
        partition_annotated(pairs, annotated, doc)
    end
  end

  defp no_optimise_markers?(doc),
    do: is_nil(doc["optimise_split_hash"]) and is_nil(doc["optimise_ids"])

  defp partition_annotated(pairs, annotated, doc) do
    with :ok <- validate_annotations(annotated),
         optimise_ids = optimise_ids(annotated, doc),
         calibration_pairs = calibration_pairs(pairs, annotated, doc),
         :ok <- if(calibration_pairs == [], do: {:error, :empty_calibration_split}, else: :ok),
         calibration_ids = Enum.map(calibration_pairs, &pair_id/1),
         :ok <- verify_disjoint(optimise_ids, calibration_ids),
         calibration_hash = split_digest(calibration_ids),
         optimise_hash = optimise_hash(optimise_ids, doc),
         :ok <- collision_check(optimise_hash, calibration_hash) do
      manifest = %{
        "disjoint" => true,
        "calibration_split_hash" => calibration_hash,
        "optimise_split_hash" => optimise_hash,
        "test_split_hash" => maybe_digest(annotated, "test"),
        "audit_split_hash" => maybe_digest(annotated, "audit"),
        "counts" => %{
          "optimise" =>
            length(annotated_pairs(annotated, "optimise")) + length(doc["optimise_ids"] || []),
          "calibration" => length(calibration_pairs),
          "test" => length(annotated_pairs(annotated, "test")),
          "audit" => length(annotated_pairs(annotated, "audit"))
        }
      }

      {:ok, %{pairs: calibration_pairs, manifest: manifest}}
    end
  end

  defp validate_annotations(annotated) do
    Enum.find_value(annotated, :ok, fn pair ->
      if pair["split"] in valid_splits_string(),
        do: :ok,
        else: {:error, {:invalid_split, pair["split"]}}
    end)
  end

  defp valid_splits_string, do: Enum.map(@splits, &Atom.to_string(&1))

  defp optimise_ids(annotated, doc),
    do: ids_of(annotated, "optimise") ++ Enum.map(doc["optimise_ids"] || [], &to_string/1)

  defp ids_of(annotated, split) do
    annotated
    |> annotated_pairs(split)
    |> Enum.map(&pair_id/1)
  end

  defp annotated_pairs(annotated, split),
    do: Enum.filter(annotated, &(&1["split"] == split))

  defp calibration_pairs(pairs, annotated, _doc) when annotated != [] do
    Enum.filter(pairs, &(is_map(&1) and &1["split"] == "calibration"))
  end

  # Document-level optimise markers only: every pair that is not carved out
  # for optimise is calibration.
  defp calibration_pairs(pairs, [], doc) do
    excluded = MapSet.new(doc["optimise_ids"] || [], &to_string/1)
    Enum.reject(pairs, &(is_map(&1) and MapSet.member?(excluded, pair_id(&1))))
  end

  defp pair_id(pair), do: to_string(pair["id"] || pair["observation_id"] || pair_hash(pair))

  defp pair_hash(pair),
    do: Base.encode16(:crypto.hash(:sha256, Jason.encode!(pair)), case: :lower)

  defp optimise_hash(optimise_ids, doc) do
    doc["optimise_split_hash"] || if optimise_ids == [], do: nil, else: split_digest(optimise_ids)
  end

  defp collision_check(optimise_hash, calibration_hash)
  defp collision_check(nil, _calibration_hash), do: :ok

  defp collision_check(optimise_hash, calibration_hash) when optimise_hash == calibration_hash,
    do: {:error, :optimise_calibration_hash_collision}

  defp collision_check(_optimise_hash, _calibration_hash), do: :ok

  defp maybe_digest(annotated, split) do
    ids = ids_of(annotated, split)
    if ids == [], do: nil, else: split_digest(ids)
  end

  @doc """
  The split findings for a calibration run and its certification row: the
  run's own manifest must claim disjointness, and a declared optimise hash
  must not collide with the calibration split or with the run's eval-set
  hash.

  Returns `:ok` or `{:error, [finding]}` — shaped like the verifier's other
  findings, so `Calibration.verify/3` can fold them into the same
  `{:error, findings}` refusal. A run recorded without split metadata is
  `:ok`.
  """
  @doc since: "0.3.4"
  @spec verify_calibration_run(term(), term()) :: :ok | {:error, [map()]}
  def verify_calibration_run(run, certification) do
    run_splits = run_splits(run)
    cert_verification = cert_verification(certification)

    findings =
      [
        disjoint_findings(run_splits, cert_verification),
        collision_findings(run_splits, run, cert_verification)
      ]

    findings = List.flatten(Enum.reject(findings, &is_nil/1))

    if findings == [], do: :ok, else: {:error, findings}
  end

  # Used by Calibration.verify/3, which merges these into its own findings
  # list; a run without split metadata contributes nothing.
  @doc false
  def findings(run, certification) do
    case verify_calibration_run(run, certification) do
      :ok -> []
      {:error, findings} -> findings
    end
  end

  defp run_splits(nil), do: %{}

  defp run_splits(run) do
    splits =
      case Map.get(run, :metrics) || %{} do
        %{} = metrics -> Map.get(metrics, "splits") || %{}
        _ -> %{}
      end

    # The run may also declare the optimise hash as its own column
    # (Calibration.Fragment's optimise_split_hash).
    case Map.get(run, :optimise_split_hash) do
      nil -> splits
      hash -> Map.put_new(splits, "optimise_split_hash", hash)
    end
  end

  defp cert_verification(nil), do: %{}
  defp cert_verification(certification), do: Map.get(certification, :verification) || %{}

  defp disjoint_findings(run_splits, cert_verification) do
    if run_splits["disjoint"] == false or cert_verification["optimise_split_disjoint"] == false do
      %{
        finding: :optimise_split_not_disjoint,
        message: "optimise and calibration splits are marked non-disjoint"
      }
    end
  end

  defp collision_findings(run_splits, run, cert_verification) do
    optimise_hash = run_splits["optimise_split_hash"] || cert_verification["optimise_split_hash"]

    collides? =
      is_binary(optimise_hash) and optimise_hash != "" and
        (optimise_hash == run_splits["calibration_split_hash"] or
           optimise_hash == (run && Map.get(run, :eval_set_hash)))

    if collides? do
      %{
        finding: :optimise_split_not_disjoint,
        message: "optimise_split_hash collides with the calibration split or eval_set_hash"
      }
    end
  end
end
