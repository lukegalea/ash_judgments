
# DIAG-REGION
defmodule DiagTracer do
  def loop(acc \\ []) do
    receive do
      {:trace_ts, pid, :call, {:application, f, [:ash_judgments, :region | rest]}, caller, ts} ->
        loop([{ts, pid, f, rest, caller} | acc])
      {:trace_ts, pid, :call, {:application, f, [:ash_judgments, :region]}, caller, ts} ->
        loop([{ts, pid, f, [], caller} | acc])
      {:dump, from, label} ->
        IO.puts("DIAG DUMP #{label} #{inspect(from)} now=#{inspect(:os.timestamp())}")
        acc |> Enum.take(40) |> Enum.reverse() |> Enum.each(&IO.puts("DIAG " <> inspect(&1)))
        send(from, :dumped)
        loop(acc)
      _ -> loop(acc)
    end
  end
end
tracer = spawn(fn -> DiagTracer.loop() end)
Process.register(tracer, :diag_tracer)
:erlang.trace(:all, true, [:call, :timestamp, {:tracer, tracer}])
ms = [{:_, [], [{:message, {:caller}}]}]
:erlang.trace_pattern({:application, :set_env, 4}, ms, [:global])
:erlang.trace_pattern({:application, :unset_env, 3}, ms, [:global])
# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: MIT

# The availability contract is a function over *loaded* modules; make sure
# the test support modules are loaded before any test runs.
[
  AshJudgments.Test.Domain,
  AshJudgments.Test.Note,
  AshJudgments.Test.WorkOrder,
  AshJudgments.Test.Appointment,
  AshJudgments.Test.InstrumentProbe,
  AshJudgments.Test.Judgment,
  AshJudgments.Test.HumanVerdict,
  AshJudgments.Test.QuestionProposal,
  AshJudgments.Test.EventLog,
  AshJudgments.Test.Fact,
  AshJudgments.Test.PlainFact,
  AshJudgments.Test.Banding,
  AshJudgments.Test.Certification,
  AshJudgments.Test.CalibrationRun,
  AshJudgments.Test.CalibrationSample,
  AshJudgments.Test.CountingLedger,
  AshJudgments.Test.Bpmn.Definition,
  AshJudgments.Test.Bpmn.Instance,
  AshJudgments.Test.Bpmn.Token,
  AshJudgments.Test.Bpmn.HumanTask,
  AshJudgments.Test.Bpmn.TaskCandidate,
  AshJudgments.Test.Bpmn.ProcessEvent,
  AshJudgments.Test.BpmnCallables
]
|> Enum.each(&Code.ensure_loaded!/1)

# The database is created and migrated here, once per test run, so a fresh
# clone needs no setup task; `SKIP_DB=1` excludes the `:db` tests for runs
# without a database. Migrations run outside the sandbox (:auto), and the
# pool is switched to manual ownership afterwards. (Same shape as
# ash_agent_tools' test_helper.exs.)
#
# Order matters: storage_up runs BEFORE the repo starts. The sandbox pool
# opens its connections eagerly at start_link, so starting first on a fresh
# environment sprays a wall of `FATAL 3D000 database ... does not exist`
# errors before the create lands (visible as CI noise on the first run).
db_tests? =
  if Application.get_env(:ash_judgments, :db_tests_enabled?, true) do
    case AshJudgments.TestRepo.__adapter__().storage_up(AshJudgments.TestRepo.config()) do
      :ok -> :ok
      {:error, :already_up} -> :ok
    end

    {:ok, _} = AshJudgments.TestRepo.start_link()

    Ecto.Adapters.SQL.Sandbox.mode(AshJudgments.TestRepo, :auto)
    Ecto.Migrator.run(AshJudgments.TestRepo, "priv/test_repo/migrations", :up, all: true)
    Ecto.Adapters.SQL.Sandbox.mode(AshJudgments.TestRepo, :manual)
    true
  else
    false
  end

ExUnit.start()

# `:instrument_contract` runs only under `mix test --only instrument_contract`
# (the dual contract test needs a reachable instrument); include wins over
# exclude in ExUnit, so the --only flag still selects it.
ExUnit.configure(exclude: if(db_tests?, do: [], else: [:db]) ++ [:instrument_contract])

unless db_tests? do
  IO.puts("note: SKIP_DB — excluding the test support app tests (:db tag)")
end
