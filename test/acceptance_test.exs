# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.AcceptanceTest do
  @moduledoc """
  `AshJudgments.Acceptance`: this package's instruments as an `ash_acceptance`
  judge's decider and verdicter, over a stand-in wire.
  """

  use ExUnit.Case, async: false

  import AshJudgments.Test.ProfileHelpers

  alias AshJudgments.Acceptance

  @fake AshJudgments.AcceptanceFakeReqLLM

  setup :configure_stack

  setup do
    put_test_env(%{"JUDGE_BASE_URL" => "http://127.0.0.1:11435", "JUDGE_API_KEY" => "local"})
    {:ok, conf} = Acceptance.configure(profile: :test_local, req_llm: @fake, concurrency: 1)
    %{conf: conf}
  end

  defp decision_request do
    %{
      "criterion" => "The export is documented.",
      "notes" => [],
      "question" =>
        "Does the evidence support the criterion, contradict it, or is it irrelevant?",
      "options" =>
        for(
          o <- ~w(supports contradicts irrelevant),
          do: %{"id" => o, "description" => "SYNTHETIC: #{o}"}
        )
    }
  end

  defp verdict_request do
    %{
      "system" => "Judge the criterion over the shortlist.",
      "criterion" => "The export is documented.",
      "shortlist" => [%{id: "A1", text: "README: export section"}, %{id: "A2", text: "lib"}]
    }
  end

  defp supports(confidence),
    do: Map.merge(%{"choice" => "supports", "probabilities" => %{"supports" => 1.0}}, confidence)

  test "configure refuses a missing or unknown profile" do
    assert {:error, {:invalid_config, _}} = Acceptance.configure([])
    assert {:error, {:invalid_config, _}} = Acceptance.configure(profile: :no_such_profile)
  end

  test "identity names the profile's model and runtime", %{conf: conf} do
    assert {:ok, %{"model" => "test-model", "runtime" => "ash_judgments:test_local"}} =
             Acceptance.identity(conf)
  end

  describe "identity's digest" do
    @digest "sha256:" <> String.duplicate("a", 64)

    defp identity(profile) do
      put_stack_env(:profiles, [
        Keyword.merge(
          [
            name: :pinned,
            model: "test-model",
            base_url: {:system, "JUDGE_BASE_URL"},
            api_key: {:system, "JUDGE_API_KEY", "local"},
            residency: :in_cluster,
            region: :ca
          ],
          profile
        )
      ])

      {:ok, conf} = Acceptance.configure(profile: :pinned)
      Acceptance.identity(conf)
    end

    test "is the literal pin, or nil for a profile that declares none" do
      assert {:ok, %{"digest" => @digest}} = identity(digest: @digest)
      assert {:ok, %{"digest" => nil}} = identity([])
    end

    test "is read from the variable a {:system, var} pin names, at each call" do
      for digest <- [@digest, "sha256:" <> String.duplicate("b", 64)] do
        put_test_env(%{"JUDGE_DIGEST" => digest})
        assert {:ok, %{"digest" => ^digest}} = identity(digest: {:system, "JUDGE_DIGEST"})
      end
    end

    test "is an error when that variable is unset or blank, never a nil two judges would share" do
      put_test_env(%{"JUDGE_DIGEST_EMPTY" => "", "JUDGE_DIGEST_BLANK" => "  "})

      for var <- ~w(JUDGE_DIGEST_UNSET JUDGE_DIGEST_EMPTY JUDGE_DIGEST_BLANK) do
        assert {:error, {:digest_unavailable, detail}} = identity(digest: {:system, var})
        assert detail =~ var
      end
    end

    test "is what the digest source computes, checked against the pin" do
      source = {AshJudgments.Test.DigestSource, result: {:ok, @digest}}

      assert {:ok, %{"digest" => @digest}} = identity(digest_source: source)

      assert {:ok, %{"digest" => @digest}} =
               identity(digest_source: source, digest: String.slice(@digest, 0, 20))

      assert {:error, {:digest_mismatch, _detail}} =
               identity(digest_source: source, digest: "sha256:" <> String.duplicate("c", 64))
    end

    test "is an error when the source cannot compute, and names no endpoint" do
      for opts <- [
            [result: {:error, "http://127.0.0.1:9/v1 refused"}],
            [result: {:ok, ""}],
            [result: :unexpected],
            [raise: "http://127.0.0.1:9/v1 refused"]
          ] do
        assert {:error, {:digest_unavailable, detail}} =
                 identity(digest_source: {AshJudgments.Test.DigestSource, opts})

        refute detail =~ "127.0.0.1"
      end
    end

    test "an unset pin is an error before the source is asked" do
      source = {AshJudgments.Test.DigestSource, result: {:ok, @digest}, notify: self()}

      assert {:error, {:digest_unavailable, _detail}} =
               identity(digest_source: source, digest: {:system, "JUDGE_DIGEST_UNSET"})

      refute_received {:digest_source_called, _name, _opts}
    end
  end

  test "decide answers each candidate with the instrument's distribution, in order", %{
    conf: conf
  } do
    candidates = [%{id: "A1", text: "README: export section"}, %{id: "A2", text: "lib"}]

    assert {:ok, [first, second]} = Acceptance.decide(conf, decision_request(), candidates)

    assert first.answer == "supports"
    assert_in_delta Enum.sum(Map.values(first.probabilities)), 1.0, 1.0e-9
    assert Map.keys(second.probabilities) |> Enum.sort() == ~w(contradicts irrelevant supports)

    assert_received {:acceptance_call, _model, %{"evidence" => %{"id" => "A1"}}, _}
    assert_received {:acceptance_call, _model, %{"evidence" => %{"id" => "A2"}}, _}
  end

  test "verdict cites shortlisted atoms", %{conf: conf} do
    assert {:ok, %{verdict: "supports", cited_ids: ["A1"], reason: reason}} =
             Acceptance.verdict(conf, verdict_request())

    assert reason =~ "supports"

    assert_received {:acceptance_call, _model, %{"shortlist" => [%{"id" => "A1"}, _]}, _}
  end

  test "verdict answers the instrument's own confidence, as a number", %{conf: conf} do
    assert {:ok, %{confidence: 0.9}} = Acceptance.verdict(conf, verdict_request())

    for {given, answered} <- [{0.41, 0.41}, {1, 1.0}, {0, 0.0}] do
      Process.put(:verdict, supports(%{"confidence" => given}))
      assert {:ok, %{confidence: ^answered}} = Acceptance.verdict(conf, verdict_request())
    end
  end

  test "a reply with no usable confidence is an error, never a verdict without one", %{conf: conf} do
    for reply <- [
          supports(%{}),
          supports(%{"confidence" => nil}),
          supports(%{"confidence" => "0.95"}),
          supports(%{"confidence" => 1.5}),
          supports(%{"confidence" => -0.1})
        ] do
      Process.put(:verdict, reply)
      assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
    end
  end

  test "a call that errors answers no verdict and no confidence", %{conf: conf} do
    Process.put(:verdict, :omit)
    assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
  end

  test "verdict asks one two-way choice per shortlisted atom, in one request", %{conf: conf} do
    Process.put(:bears, ["A2", "A1"])

    assert {:ok, %{verdict: "supports", cited_ids: ["A1", "A2"]}} =
             Acceptance.verdict(conf, verdict_request())

    assert_received {:acceptance_call, _model, _state, questions}
    assert map_size(questions) == 3
    assert Enum.all?(questions, fn {_key, q} -> q.type == :choice end)

    verdict = questions[:verdict] || questions["verdict"]
    assert verdict.instructions =~ "Criterion: The export is documented."
    refute verdict.instructions =~ "Cite"

    asked = for {_key, q} <- questions, q != verdict, do: q.instructions
    assert Enum.any?(asked, &(&1 =~ "atom with id A1."))
    assert Enum.any?(asked, &(&1 =~ "atom with id A2."))

    refute_received {:acceptance_call, _model, _state, _questions}
  end

  test "a verdict no atom bears on cites nothing", %{conf: conf} do
    Process.put(:bears, [])

    assert {:ok, %{verdict: "supports", cited_ids: []}} =
             Acceptance.verdict(conf, verdict_request())
  end

  test "an insufficient verdict cites nothing, whatever atoms bear", %{conf: conf} do
    Process.put(:bears, ["A1", "A2"])

    Process.put(:verdict, %{
      "choice" => "insufficient",
      "probabilities" => %{"insufficient" => 1.0},
      "confidence" => 1.0
    })

    assert {:ok, %{verdict: "insufficient", cited_ids: []}} =
             Acceptance.verdict(conf, verdict_request())
  end

  test "an unanswered companion is an error, never a shorter citation list", %{conf: conf} do
    Process.put(:citation, :omit)
    assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
  end

  test "a companion answered outside its options is an error", %{conf: conf} do
    Process.put(:citation, %{
      "choice" => "perhaps",
      "probabilities" => %{"perhaps" => 1.0},
      "confidence" => 1.0
    })

    assert {:error, {:bad_response, _}} = Acceptance.verdict(conf, verdict_request())
  end

  test "not_applicable is insufficient, and cites nothing", %{conf: conf} do
    Process.put(:verdict, %{
      "choice" => "not_applicable",
      "probabilities" => %{"not_applicable" => 1.0},
      "confidence" => 1.0
    })

    assert {:ok, %{verdict: "insufficient", cited_ids: []}} =
             Acceptance.verdict(conf, verdict_request())
  end

  describe "the residency policy" do
    defmodule OptInPolicy do
      @moduledoc "A sub-processor only for the tenants that opted in; reports what it was asked."
      @behaviour AshJudgments.ResidencyPolicy

      @impl true
      def allow?(tenant, residency, family) do
        test = List.last(Process.get(:"$callers", [])) || self()
        send(test, {:policy_asked, tenant, residency, family})

        case tenant do
          "opted-in" -> true
          "unreadable" -> {:error, :no_answer}
          "raises" -> raise "http://127.0.0.1:9/v1 refused"
          "exits" -> exit({:timeout, "http://127.0.0.1:9/v1"})
          "throws" -> throw("http://127.0.0.1:9/v1")
          _other -> false
        end
      end
    end

    setup do
      put_stack_env(:residency_policy, OptInPolicy)

      put_stack_env(:profiles, [
        [
          name: :hosted,
          model: "test-model",
          base_url: {:system, "JUDGE_BASE_URL"},
          api_key: {:system, "JUDGE_API_KEY", "local"},
          residency: :sub_processor,
          region: :ca
        ]
      ])
    end

    defp both_stages(opts) do
      {:ok, conf} = Acceptance.configure([profile: :hosted, req_llm: @fake] ++ opts)

      [
        Acceptance.decide(conf, decision_request(), [%{id: "A1", text: "README"}]),
        Acceptance.verdict(conf, verdict_request())
      ]
    end

    test "is asked about the judge's tenant, for both stages" do
      assert [{:ok, _decisions}, {:ok, _verdict}] = both_stages(tenant: "opted-in")

      for _stage <- [:decide, :verdict],
          do: assert_received({:policy_asked, "opted-in", :sub_processor, :ash_acceptance})
    end

    test "refuses a judge with no tenant, an unknown one, and one it cannot answer for" do
      for opts <- [
            [],
            [tenant: nil],
            [tenant: "unknown"],
            [tenant: "unreadable"],
            [tenant: "raises"],
            [tenant: "exits"],
            [tenant: "throws"]
          ] do
        for answer <- both_stages(opts) do
          assert {:error, {:invalid_config, detail}} = answer
          refute detail =~ "127.0.0.1"
        end

        tenant = opts[:tenant]
        assert_received {:policy_asked, ^tenant, :sub_processor, :ash_acceptance}
        refute_received {:acceptance_call, _model, _state, _questions}
      end
    end

    test "a mistake in the profile is an error that names the profile and the mistake" do
      hosted = hd(ScopedEnv.get_env(:ash_judgments, :profiles))

      for {attrs, mistake} <- [
            {[pin: :required], "without a digest"},
            {[pin: :required, model: "test-latest", digest: "sha256:aaaa"], "test-latest"},
            {[base_url: {:system, "JUDGE_URL_UNSET"}], "JUDGE_URL_UNSET"},
            {[api_key: {:system, "JUDGE_KEY_UNSET"}], "JUDGE_KEY_UNSET"}
          ] do
        put_stack_env(:profiles, [Keyword.merge(hosted, attrs)])

        for answer <- both_stages(tenant: "opted-in") do
          assert {:error, {:invalid_config, detail}} = answer
          assert detail =~ "hosted"
          assert detail =~ mistake
        end

        refute_received {:acceptance_call, _model, _state, _questions}
      end
    end

    test "a refusal names the tenant in the disclosure telemetry" do
      handler = "acceptance-residency-#{System.unique_integer([:positive])}"
      event = [:ash_judgments, :residency, :denied]
      :telemetry.attach(handler, event, &__MODULE__.forward/4, self())
      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, conf} = Acceptance.configure(profile: :hosted, req_llm: @fake, tenant: "unknown")
      assert {:error, _refused} = Acceptance.verdict(conf, verdict_request())

      assert_received {:telemetry, %{tenant: "unknown", family: :ash_acceptance}}
    end
  end

  def forward(_event, _measurements, metadata, test), do: send(test, {:telemetry, metadata})

  test "the acceptance cascade runs on it end to end" do
    {:ok, judge} =
      AshAcceptance.Judge.load(
        embedder: {AshJudgments.AcceptanceStubEmbedder, []},
        reranker: {AshJudgments.AcceptanceStubEmbedder, []},
        decider: {Acceptance, profile: :test_local, req_llm: @fake},
        verdicter: {Acceptance, profile: :test_local, req_llm: @fake},
        ledger: {AshJudgments.AcceptanceMemoryLedger, []}
      )

    query = %{
      kind: :judged,
      criterion: "DOC-1/AC-1",
      version: 1,
      observation: "judged",
      claim: "The export is documented.",
      locale: nil
    }

    atoms = [
      AshAcceptance.Evidence.Atom.new(
        %{run: "r1", journey: "agent:a", locale: "en", key: "answer"},
        :answer,
        "README: export section",
        nil
      )
    ]

    [atom] = atoms

    assert {:ok, %{"model_verdict" => "supports", "cited" => [cited]}} =
             AshAcceptance.Cascade.run(judge, query, atoms, %{
               tree: nil,
               figure: fn _ -> {:error, :none} end,
               never_admit: false
             })

    assert cited == atom.id
  end
end
