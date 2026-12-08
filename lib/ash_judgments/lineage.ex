# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Lineage do
  @moduledoc """
  Agent-run lineage: where in an agent run a judgment was asked for.

  The ledger records five optional lineage keys (`keys/0`): `run_id`, `step_id`,
  `tool_call_id`, `invocation_id` and `release_manifest`. The judge reads them from the judge
  context's `judgments` map. This module is the one place they are read from anywhere else.

  ## From the action context

  When ash_agent runs an action for an agent, it puts the call's position in the action
  context under `:ash_agent`. `from_context/1` reads it:

    * an invocation (`%{invocation_id: id, invocation_key: key}`, what ash_agent's executor
      passes a target) gives `invocation_id`. When the key is a run's tool-call key,
      `run:<run id>:<step seq>:<tool call id>` (the key ash_agent's run stepper gives it), it
      also gives `run_id`, `step_id` (the step's sequence number, as a string) and
      `tool_call_id`. Any other key (a process task's, a re-run's, a caller's own) gives the
      invocation id alone;
    * a tool run inside the loop, with no invocation (`%{run_id: id}`), gives `run_id`;
    * an `:ash_agent` map naming neither, or no `:ash_agent` at all, gives no lineage.

  A context that names an invocation or a run in a shape ash_agent never writes (an id that
  is not a string, a tool-call key that does not split into a run, a step number and a tool
  call) is refused with `AshJudgments.Lineage.InvalidContext`. A part is never guessed: no
  lineage is better than a fabricated one.

  ## In the generated judge actions

  `judge_<name>`, `judge_<name>_matrix` and `judge_<name>_signals` record lineage through
  `judge_context/2`, in this order:

    1. the action context's `:ash_agent`, when it names an invocation or a run. It sets
       `run_id`, `step_id`, `tool_call_id` and `invocation_id` (a key it does not give is
       cleared) and keeps a `release_manifest` the host put in `context[:judgments]`;
    2. otherwise the action's `invocation_id` argument;
    3. otherwise what the host put in `context[:judgments]`.

  The context wins over the argument because ash_agent's executor sets the context, while
  the argument is input: when an agent calls the action as a tool, the model chooses it.
  A malformed `:ash_agent` context fails the action before the model is called.
  """

  @moduledoc since: "0.4.0"

  alias AshJudgments.Lineage.InvalidContext

  @keys [:run_id, :step_id, :tool_call_id, :invocation_id, :release_manifest]
  @position_keys [:run_id, :step_id, :tool_call_id, :invocation_id]
  @by_name Map.new(@keys, &{Atom.to_string(&1), &1})

  @typedoc "Lineage keys (a subset of `keys/0`) to their values."
  @type t :: %{optional(atom()) => term()}

  @doc "The lineage keys the ledger records."
  @spec keys() :: [atom()]
  def keys, do: @keys

  @doc """
  The lineage the action context's `:ash_agent` names; see the module doc for the shapes.

      iex> AshJudgments.Lineage.from_context(%{
      ...>   ash_agent: %{invocation_id: "inv-1", invocation_key: "run:run-7:2:call_3"}
      ...> })
      {:ok, %{run_id: "run-7", step_id: "2", tool_call_id: "call_3", invocation_id: "inv-1"}}

      iex> AshJudgments.Lineage.from_context(%{ash_agent: %{run_id: "run-7"}})
      {:ok, %{run_id: "run-7"}}

      iex> AshJudgments.Lineage.from_context(%{})
      {:ok, %{}}
  """
  @spec from_context(map() | nil) :: {:ok, t()} | {:error, InvalidContext.t()}
  def from_context(%{ash_agent: ash_agent}), do: from_ash_agent(ash_agent)
  def from_context(_context), do: {:ok, %{}}

  @doc """
  The lineage keys of `lineage` (a map or keyword list, atom or string keys) with nil values
  dropped. Other keys are ignored and no atom is created, so it reads lineage that has come
  back string-keyed (a job's args) as safely as an atom-keyed map.

      iex> AshJudgments.Lineage.take(%{"run_id" => "run-7", "step_id" => nil, "other" => 1})
      %{run_id: "run-7"}
  """
  @spec take(map() | keyword() | nil) :: t()
  def take(nil), do: %{}

  def take(lineage) do
    for {name, value} <- lineage,
        not is_nil(value),
        key <- List.wrap(key(name)),
        into: %{},
        do: {key, value}
  end

  @doc """
  The judge context `ctx` with the lineage the generated judge actions record, by the order
  in the module doc: the action context's `:ash_agent` first, then `invocation_id` (the
  action's argument, nil when not given), then what `ctx[:judgments]` already holds.
  """
  @spec judge_context(map(), String.t() | nil) :: {:ok, map()} | {:error, InvalidContext.t()}
  def judge_context(ctx, invocation_id) do
    with {:ok, lineage} <- from_context(ctx) do
      {:ok, put_lineage(ctx, lineage, invocation_id)}
    end
  end

  defp put_lineage(ctx, lineage, _invocation_id) when map_size(lineage) > 0 do
    update_judgments(ctx, &(&1 |> Map.drop(@position_keys) |> Map.merge(lineage)))
  end

  defp put_lineage(ctx, _lineage, nil), do: ctx

  defp put_lineage(ctx, _lineage, invocation_id),
    do: update_judgments(ctx, &Map.put(&1, :invocation_id, invocation_id))

  defp update_judgments(ctx, fun), do: Map.put(ctx, :judgments, fun.(ctx[:judgments] || %{}))

  defp key(name) when is_atom(name) and name in @keys, do: name
  defp key(name) when is_binary(name), do: @by_name[name]
  defp key(_name), do: nil

  # An invocation, as ash_agent's executor names it.
  defp from_ash_agent(%{invocation_id: id} = ash_agent) when is_binary(id) do
    case Map.get(ash_agent, :invocation_key) do
      nil -> {:ok, %{invocation_id: id}}
      "run:" <> rest = key -> tool_call(rest, key, id)
      key when is_binary(key) -> {:ok, %{invocation_id: id}}
      key -> invalid(:invocation_key, key)
    end
  end

  defp from_ash_agent(%{invocation_id: id}), do: invalid(:invocation_id, id)

  # A tool run inside the loop: the run, and no invocation.
  defp from_ash_agent(%{run_id: run_id}) when is_binary(run_id), do: {:ok, %{run_id: run_id}}
  defp from_ash_agent(%{run_id: run_id}), do: invalid(:run_id, run_id)

  defp from_ash_agent(%{}), do: {:ok, %{}}
  # Not kept in the error: it may hold a lease token.
  defp from_ash_agent(_ash_agent), do: invalid(:ash_agent, nil)

  # `run:<run id>:<step seq>:<tool call id>`; the tool call id may itself hold colons.
  defp tool_call(rest, key, invocation_id) do
    with [run_id, step, call] when run_id != "" and call != "" <-
           String.split(rest, ":", parts: 3),
         {_seq, ""} <- Integer.parse(step) do
      {:ok, %{run_id: run_id, step_id: step, tool_call_id: call, invocation_id: invocation_id}}
    else
      _malformed -> invalid(:invocation_key, key)
    end
  end

  defp invalid(field, value), do: {:error, InvalidContext.exception(field: field, value: value)}
end
