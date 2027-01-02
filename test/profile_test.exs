# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.ProfileTest do
  # Profiles, region, routes, policy and OS variables are set per test through
  # `ScopedEnv.Test`; the inets httpd one test starts binds an ephemeral port.
  use ExUnit.Case, async: true

  import AshJudgments.Profile, only: [new!: 1]
  import AshJudgments.Test.ProfileHelpers

  describe "the schema" do
    test "builds a valid local profile with defaults" do
      profile =
        new!(
          name: :laya_local,
          model: "laya:typed-decisions",
          base_url: {:system, "OLLAYA_BASE_URL"},
          api_key: {:system, "OLLAYA_API_KEY", "local"},
          residency: :in_cluster,
          region: :ca
        )

      assert profile.provider == :typesafe
      assert profile.receive_timeout == 30_000
      assert profile.pin == :optional
      assert profile.digest == nil
    end

    test "api_key accepts only {:system, _} — never a literal (AC-6)" do
      assert {:error, %ArgumentError{message: message}} =
               AshJudgments.Profile.new(
                 name: :bad,
                 model: "m",
                 api_key: "sk-super-secret",
                 residency: :in_cluster,
                 region: :ca
               )

      assert message =~ "api_key accepts only {:system, var}"
      assert message =~ "AC-6"
    end

    test "base_url accepts only {:system, _} or nil — never a literal endpoint" do
      assert {:error, %ArgumentError{}} =
               AshJudgments.Profile.new(
                 name: :bad,
                 model: "m",
                 base_url: "http://192.168.1.50:11435",
                 api_key: {:system, "OLLAYA_API_KEY"},
                 residency: :in_cluster,
                 region: :ca
               )
    end

    test "required fields and enum values are enforced" do
      assert {:error, %ArgumentError{message: message}} = AshJudgments.Profile.new(model: "m")
      assert message =~ "name"

      assert {:error, %ArgumentError{message: message}} =
               AshJudgments.Profile.new(
                 name: :bad,
                 model: "m",
                 api_key: {:system, "K"},
                 residency: :whatever,
                 region: :ca
               )

      assert message =~ "residency"

      assert {:error, %ArgumentError{message: message}} =
               AshJudgments.Profile.new(
                 name: :bad,
                 model: "m",
                 api_key: {:system, "K"},
                 residency: :in_cluster,
                 region: :mars
               )

      assert message =~ "region"
    end

    test "no api key literal appears in any config file (AC-6, the grep test)" do
      # Static: scan every committed config-ish source for an api_key set to
      # a string literal. `{:system, var}` references are the only accepted
      # shape, in this repository and in the docs examples.
      files =
        Path.wildcard("config/*.exs") ++
          Path.wildcard("*.exs") ++
          ["mix.exs", "README.md", "docs/instrument-profiles.md"]

      offenders =
        for path <- files,
            File.exists?(path),
            content = File.read!(path),
            match = Regex.run(~r/api_key:\s*"[^"]+"/, content),
            do: {path, match}

      assert offenders == []
    end
  end

  describe "model_spec/3 — the pin guard" do
    setup :configure_stack

    test "a floating alias under pin: :required raises FloatingAlias (AC-1)" do
      profile =
        new!(
          name: :jev_local,
          model: "jev-latest",
          base_url: {:system, "OLLAYA_BASE_URL"},
          api_key: {:system, "OLLAYA_API_KEY"},
          residency: :in_cluster,
          region: :ca,
          digest: "abc123",
          pin: :required
        )

      put_test_env(%{"OLLAYA_BASE_URL" => "http://127.0.0.1:11435", "OLLAYA_API_KEY" => "local"})

      assert_raise AshJudgments.Profile.FloatingAlias, ~r/floating alias/, fn ->
        AshJudgments.Profile.model_spec(profile)
      end
    end

    test "a -preview id is floating too, and an optional pin never raises" do
      preview =
        new!(
          name: :p,
          model: "winnow:preview",
          base_url: {:system, "OLLAYA_BASE_URL"},
          api_key: {:system, "K"},
          residency: :in_cluster,
          region: :ca,
          pin: :required,
          digest: "abc"
        )

      put_test_env(%{"K" => "local", "OLLAYA_BASE_URL" => "http://127.0.0.1:11435"})

      assert_raise AshJudgments.Profile.FloatingAlias, fn ->
        AshJudgments.Profile.model_spec(preview, %{}, %{tenant: :t})
      end

      optional = %{preview | pin: :optional}

      assert {:ok, %{id: "winnow:preview"}} = AshJudgments.Profile.model_spec(optional)
    end

    test "a literal digest that is empty or only spaces is refused" do
      for digest <- ["", "  ", "\n"] do
        assert {:error, %ArgumentError{message: "digest: " <> _}} =
                 AshJudgments.Profile.new(
                   name: :blank,
                   model: "m",
                   api_key: {:system, "K"},
                   residency: :in_cluster,
                   region: :ca,
                   digest: digest
                 )
      end
    end

    test "pin: :required without a digest raises MissingPin" do
      profile =
        new!(
          name: :unpinned,
          model: "winnow:e4b",
          base_url: {:system, "OLLAYA_BASE_URL"},
          api_key: {:system, "OLLAYA_API_KEY"},
          residency: :in_cluster,
          region: :ca,
          pin: :required
        )

      assert_raise AshJudgments.Profile.MissingPin, ~r/without a digest/, fn ->
        AshJudgments.Profile.model_spec(profile)
      end
    end
  end

  describe "model_spec/3 — the region guard" do
    setup :configure_stack

    test "an unconfigured stack region is a loud failure (law 10)" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, nil)

      profile = local_profile()

      assert {:error, %AshJudgments.Profile.MissingRegion{}} =
               AshJudgments.Profile.model_spec(profile)
    end

    test "a profile pinned to another region is refused, naming both" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :us)

      profile = local_profile(region: :ca)

      assert {:error, %AshJudgments.Profile.RegionMismatch{} = error} =
               AshJudgments.Profile.model_spec(profile)

      assert error.profile_region == :ca
      assert error.stack_region == :us
    end

    test "a region match resolves to the inline spec; transport rides req_llm_opts" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      put_test_env(%{"OLLAYA_BASE_URL" => "http://127.0.0.1:11435", "OLLAYA_API_KEY" => "local"})

      profile = local_profile()

      assert {:ok,
              %{provider: :typesafe, id: "winnow:e4b", capabilities: %{evaluate: true}} = spec} =
               AshJudgments.Profile.model_spec(profile)

      assert %{supported: true, family: "typesafe_systemone", path: "/v1/systemone"} =
               spec.execution.evaluate

      assert {:ok, opts} = AshJudgments.Profile.req_llm_opts(profile)
      assert opts[:base_url] == "http://127.0.0.1:11435"
      assert opts[:api_key] == "local"
      assert opts[:receive_timeout] == 30_000
    end

    test "a hosted profile resolves to the catalog string spec" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      ScopedEnv.Test.put_env(:ash_judgments, :residency_policy, AshJudgments.Test.ResidencyPolicy)
      ScopedEnv.Test.put_env(:ash_judgments, :test_residency_decisions, %{sub_processor: true})

      put_test_env(%{"TYPESAFE_API_KEY" => "k"})

      assert {:ok, "typesafe:jev-1.13.0"} = AshJudgments.Profile.model_spec(hosted_profile())
    end
  end

  describe "model_spec/3 — the residency policy (the tenant opt-out)" do
    setup :configure_stack

    test "a denied sub_processor profile returns {:error, %ResidencyDenied{}} and no call is made (AC-2)" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      ScopedEnv.Test.put_env(:ash_judgments, :residency_policy, AshJudgments.Test.ResidencyPolicy)
      ScopedEnv.Test.put_env(:ash_judgments, :test_residency_decisions, %{sub_processor: false})

      hosted = hosted_profile()

      # model_spec/3 is pure resolution: it performs no I/O of any kind, so
      # a denial is structurally zero calls. The contract suite is where
      # real calls happen, and it never sees this error path.
      assert {:error, %AshJudgments.Profile.ResidencyDenied{} = denied} =
               AshJudgments.Profile.model_spec(hosted, %{}, %{tenant: :acme, family: :invoice})

      assert denied.profile_name == :hosted
      assert denied.residency == :sub_processor
      assert denied.family == :invoice
      assert denied.tenant == :acme
      assert denied.policy == AshJudgments.Test.ResidencyPolicy
    end

    test "an allowed residency resolves (the policy permits it)" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      ScopedEnv.Test.put_env(:ash_judgments, :residency_policy, AshJudgments.Test.ResidencyPolicy)
      ScopedEnv.Test.put_env(:ash_judgments, :test_residency_decisions, %{sub_processor: true})

      put_test_env(%{"TYPESAFE_API_KEY" => "from-env"})

      assert {:ok, "typesafe:jev-1.13.0"} =
               AshJudgments.Profile.model_spec(hosted_profile(), %{}, %{tenant: :acme})

      assert {:ok, opts} = AshJudgments.Profile.req_llm_opts(hosted_profile())
      assert opts[:api_key] == "from-env"
    end

    test "the default policy allows in_cluster and refuses sub_processor for unknown tenants" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      ScopedEnv.Test.delete_env(:ash_judgments, :residency_policy)

      put_test_env(%{"OLLAYA_BASE_URL" => "http://127.0.0.1:11435", "OLLAYA_API_KEY" => "local"})

      assert {:ok, _} = AshJudgments.Profile.model_spec(local_profile(), %{}, %{tenant: :unknown})

      assert {:error, %AshJudgments.Profile.ResidencyDenied{}} =
               AshJudgments.Profile.model_spec(hosted_profile(), %{}, %{tenant: :unknown})
    end

    test "property: a sub_processor spec is returned only when allow?/3 is true (AC-3)" do
      # Exhaustive over the policy's whole decision space: both residencies
      # x both policy decisions x family present/absent — stronger than
      # random sampling for a 2x2x2 domain, and no new property-testing
      # dependency.
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      ScopedEnv.Test.put_env(:ash_judgments, :residency_policy, AshJudgments.Test.ResidencyPolicy)

      put_test_env(%{"OLLAYA_BASE_URL" => "http://127.0.0.1:11435", "TYPESAFE_API_KEY" => "k"})

      for {residency, allowed?} <- [
            {:in_cluster, true},
            {:in_cluster, false},
            {:sub_processor, true},
            {:sub_processor, false}
          ],
          family <- [:invoice, nil] do
        ScopedEnv.Test.put_env(:ash_judgments, :test_residency_decisions, %{
          in_cluster: allowed?,
          sub_processor: allowed?
        })

        profile =
          if residency == :in_cluster do
            local_profile()
          else
            hosted_profile()
          end

        result = AshJudgments.Profile.model_spec(profile, %{}, %{tenant: :t, family: family})
        policy_says = AshJudgments.Test.ResidencyPolicy.allow?(:t, residency, family)
        result_ok? = match?({:ok, _}, result)

        # The property: a spec escapes only past a permitting policy.
        assert result_ok? == policy_says,
               "residency #{inspect(residency)}, policy #{inspect(allowed?)}, family #{inspect(family)}: " <>
                 "got #{inspect(result)}"
      end
    end
  end

  describe "model_spec/3 — two-host routing (config, not code)" do
    setup :configure_stack

    test "a configured route map wins over the profile's own base_url" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)

      put_test_env(%{
        "OLLAYA_BASE_URL" => "http://cpu:11435",
        "S1_OLLAYA_GPU_BASE_URL" => "http://gpu:11435",
        "OLLAYA_API_KEY" => "local"
      })

      ScopedEnv.Test.put_env(:ash_judgments, :model_routes, %{
        "winnow:e4b" => {:system, "S1_OLLAYA_GPU_BASE_URL"}
      })

      assert {:ok, %{id: "winnow:e4b"}} = AshJudgments.Profile.model_spec(local_profile())
      assert {:ok, opts} = AshJudgments.Profile.req_llm_opts(local_profile())
      assert opts[:base_url] == "http://gpu:11435"
    end

    test "a configured route map with no entry for the model fails loud, naming the model" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)

      put_test_env(%{"OLLAYA_BASE_URL" => "http://cpu:11435", "OLLAYA_API_KEY" => "local"})
      ScopedEnv.Test.put_env(:ash_judgments, :model_routes, %{"other:model" => {:system, "X"}})

      assert {:error, %AshJudgments.Profile.RouteMissing{} = error} =
               AshJudgments.Profile.model_spec(local_profile())

      assert error.message =~ "winnow:e4b"
    end

    test "an unset route variable fails loud, naming the variable" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)

      put_test_env(%{"OLLAYA_API_KEY" => "local"})

      ScopedEnv.Test.put_env(:ash_judgments, :model_routes, %{
        "winnow:e4b" => {:system, "NOT_SET"}
      })

      assert_raise AshJudgments.Profile.MissingEnv, ~r/NOT_SET/, fn ->
        AshJudgments.Profile.model_spec(local_profile())
      end
    end
  end

  describe "environment references" do
    setup :configure_stack

    defp keyed_profile(api_key) do
      new!(
        name: :keyed,
        model: "laya:typed-decisions",
        base_url: {:system, "OLLAYA_BASE_URL"},
        api_key: api_key,
        residency: :in_cluster,
        region: :ca
      )
    end

    test "an empty variable takes the reference's default" do
      put_test_env(%{"OLLAYA_BASE_URL" => "http://127.0.0.1:11435", "EMPTY_KEY" => ""})

      assert {:ok, opts} =
               AshJudgments.Profile.req_llm_opts(keyed_profile({:system, "EMPTY_KEY", "local"}))

      assert opts[:api_key] == "local"
    end

    test "an empty variable with no default fails loud, naming the variable" do
      put_test_env(%{"OLLAYA_BASE_URL" => "http://127.0.0.1:11435", "EMPTY_KEY" => ""})

      assert_raise AshJudgments.Profile.MissingEnv, ~r/EMPTY_KEY.*empty/, fn ->
        AshJudgments.Profile.req_llm_opts(keyed_profile({:system, "EMPTY_KEY"}))
      end
    end
  end

  describe "the registry and question resolution" do
    setup :configure_stack

    test "fetch/1 reads the configured registry; unknown names error with the name" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)

      ScopedEnv.Test.put_env(:ash_judgments, :profiles, [
        [
          name: :laya_local,
          model: "laya:typed-decisions",
          base_url: {:system, "OLLAYA_BASE_URL"},
          api_key: {:system, "OLLAYA_API_KEY", "local"},
          residency: :in_cluster,
          region: :ca
        ]
      ])

      assert {:ok, %AshJudgments.Profile{name: :laya_local}} =
               AshJudgments.Profile.fetch(:laya_local)

      assert {:error, %AshJudgments.Profile.ProfileNotFound{} = error} =
               AshJudgments.Profile.fetch(:nope)

      assert error.message =~ ":nope"
    end

    test "a question map resolves its profile by name and carries the family" do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      ScopedEnv.Test.put_env(:ash_judgments, :residency_policy, AshJudgments.Test.ResidencyPolicy)
      ScopedEnv.Test.put_env(:ash_judgments, :test_residency_decisions, %{sub_processor: false})

      ScopedEnv.Test.put_env(:ash_judgments, :profiles, [
        [
          name: :hosted,
          model: "jev-1.13.0",
          api_key: {:system, "TYPESAFE_API_KEY"},
          residency: :sub_processor,
          region: :ca
        ]
      ])

      question = %{profile: :hosted, family: :invoice}

      assert {:error, %AshJudgments.Profile.ResidencyDenied{family: :invoice}} =
               AshJudgments.Profile.model_spec(question, %{}, %{tenant: :acme})
    end
  end

  describe "digest pinning" do
    setup do
      # A real local HTTP server (OTP inets, no new dependency) speaking the
      # runtime's model-listing shape.
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      put_test_env(%{"OLLAYA_API_KEY" => "local"})

      base =
        AshJudgments.Test.DigestServer.start(%{
          "models" => [
            %{
              "name" => "winnow:e4b",
              "digest" => "aa11bb22cc33",
              "expires_at" => "2026-12-01T00:00:00Z"
            }
          ]
        })

      %{base: base, digest: "aa11bb22cc33"}
    end

    test "fetch/1 reads the digest from the listing endpoint", %{base: base, digest: digest} do
      profile = local_profile(base_url: {:system, "PROBE_BASE_URL"}, digest: digest)
      put_test_env(%{"PROBE_BASE_URL" => base})

      assert {:ok, ^digest} = AshJudgments.Profile.Digest.fetch(profile)
    end

    test "a matching pin passes prefix-wise; a mismatch names both digests (AC-4)", %{
      base: base,
      digest: digest
    } do
      profile = local_profile(base_url: {:system, "PROBE_BASE_URL"}, digest: digest)
      put_test_env(%{"PROBE_BASE_URL" => base})

      # The runtime may report a short prefix; the profile may pin the full sha256.
      full = digest <> String.duplicate("d", 52)
      assert AshJudgments.Profile.Digest.digest_match?(full, digest)

      refute AshJudgments.Profile.Digest.digest_match?(
               full,
               "ff" <> String.slice(digest, 2..-1//1)
             )

      assert :ok = AshJudgments.Profile.Digest.verify(profile, digest)
      assert :ok = AshJudgments.Profile.warm(profile)

      wrong = %{profile | digest: "ee" <> String.slice(digest, 2..-1//1)}

      assert {:error, %AshJudgments.Profile.DigestMismatch{} = mismatch} =
               AshJudgments.Profile.warm(wrong)

      assert mismatch.expected == wrong.digest
      assert mismatch.reported == digest
      assert mismatch.message =~ wrong.digest
      assert mismatch.message =~ digest
    end

    test "warm/1 fails loud on an unreachable runtime" do
      profile =
        local_profile(
          base_url: {:system, "PROBE_BASE_URL"},
          digest: "aa11bb22cc33",
          receive_timeout: 500
        )

      put_test_env(%{"PROBE_BASE_URL" => "http://127.0.0.1:1"})

      assert {:error, %AshJudgments.Profile.DigestUnavailable{}} =
               AshJudgments.Profile.warm(profile)
    end
  end

  describe "a computed digest source" do
    @fingerprint "fp:" <> String.duplicate("ab", 32)

    setup do
      ScopedEnv.Test.put_env(:ash_judgments, :region, :ca)
      put_test_env(%{"TYPESAFE_API_KEY" => "hosted-key"})
      :ok
    end

    defp computed(result, overrides \\ []) do
      hosted_profile(
        Keyword.merge(
          [
            digest_source: {AshJudgments.Test.DigestSource, result: result, notify: self()},
            digest: @fingerprint,
            pin: :required
          ],
          overrides
        )
      )
    end

    test "the schema takes {module, keyword opts} naming a DigestSource" do
      profile = computed({:ok, @fingerprint})
      assert {AshJudgments.Test.DigestSource, _opts} = profile.digest_source

      for bad <- [
            AshJudgments.Test.DigestSource,
            {AshJudgments.Test.DigestSource, %{result: :x}},
            {AshJudgments.Test.DigestSource, [:not_a_keyword]},
            {Enum, []},
            {NoSuchModule.AtAll, []},
            "a digest"
          ] do
        assert {:error, %ArgumentError{message: "digest_source: " <> _}} =
                 AshJudgments.Profile.new(
                   name: :hosted,
                   model: "jev-1.13.0",
                   api_key: {:system, "TYPESAFE_API_KEY"},
                   residency: :sub_processor,
                   region: :ca,
                   digest_source: bad
                 ),
               "accepted #{inspect(bad)}"
      end
    end

    test "warm/1 passes when the computed digest equals the pin, with no listing endpoint" do
      # A hosted profile has no base_url: without the source, fetch/1 has
      # nowhere to read a digest from (:not_a_local_profile).
      profile = computed({:ok, @fingerprint})
      assert profile.base_url == nil

      assert :ok = AshJudgments.Profile.warm(profile)
      assert :ok = AshJudgments.Profile.warm!(profile)

      assert_received {:digest_source_called, :hosted, opts}
      assert opts[:result] == {:ok, @fingerprint}
      assert AshJudgments.Profile.Digest.kind(profile) == :behavioural
      assert AshJudgments.Profile.Digest.kind(hosted_profile()) == :weights
    end

    test "warm/1 fails with DigestMismatch naming both when the computed digest differs" do
      drifted = "fp:" <> String.duplicate("cd", 32)
      profile = computed({:ok, drifted})

      assert {:error, %AshJudgments.Profile.DigestMismatch{} = mismatch} =
               AshJudgments.Profile.warm(profile)

      assert mismatch.expected == @fingerprint
      assert mismatch.reported == drifted

      assert_raise AshJudgments.Profile.DigestMismatch, fn ->
        AshJudgments.Profile.warm!(profile)
      end
    end

    test "warm/1 verifies a {:system, var} pin against the computed digest, and an unset pin fails" do
      profile = computed({:ok, @fingerprint}, digest: {:system, "PROBE_FINGERPRINT"})

      put_test_env(%{"PROBE_FINGERPRINT" => @fingerprint})
      assert :ok = AshJudgments.Profile.warm(profile)

      ScopedEnv.Test.delete_os_env("PROBE_FINGERPRINT")

      assert {:error, %AshJudgments.Profile.DigestMismatch{reported: @fingerprint}} =
               AshJudgments.Profile.warm(profile)
    end

    test "a source error is DigestUnavailable, and a required pin cannot pass warm" do
      profile = computed({:error, :canary_prompts_timed_out})

      assert {:error, %AshJudgments.Profile.DigestUnavailable{} = unavailable} =
               AshJudgments.Profile.warm(profile)

      assert unavailable.reason == :canary_prompts_timed_out
      assert unavailable.endpoint =~ "AshJudgments.Test.DigestSource"

      assert_raise AshJudgments.Profile.DigestUnavailable, fn ->
        AshJudgments.Profile.warm!(profile)
      end
    end

    test "an unpinned profile whose source errors still fails warm: an error never passes" do
      profile = computed({:error, :no_answer}, digest: nil, pin: :optional)

      assert {:error, %AshJudgments.Profile.DigestUnavailable{reason: :no_answer}} =
               AshJudgments.Profile.warm(profile)
    end

    test "an empty, malformed or raising source is DigestUnavailable, never the model name" do
      for {result, reason} <- [
            {{:ok, ""}, :empty_digest},
            {{:ok, "   "}, :empty_digest},
            {{:ok, nil}, {:unexpected_return, {:ok, nil}}},
            {:ok, {:unexpected_return, :ok}},
            {"jev-1.13.0", {:unexpected_return, "jev-1.13.0"}}
          ] do
        assert {:error, %AshJudgments.Profile.DigestUnavailable{reason: ^reason}} =
                 AshJudgments.Profile.Digest.fetch(computed(result)),
               "passed #{inspect(result)}"
      end

      raising =
        hosted_profile(
          digest_source: {AshJudgments.Test.DigestSource, raise: "fingerprint run crashed"},
          digest: @fingerprint,
          pin: :required
        )

      assert {:error,
              %AshJudgments.Profile.DigestUnavailable{
                reason: {:raised, %RuntimeError{message: "fingerprint run crashed"}}
              }} = AshJudgments.Profile.warm(raising)
    end

    test "a required pin with a source but no digest still raises MissingPin" do
      profile = computed({:ok, @fingerprint}, digest: nil)

      assert_raise AshJudgments.Profile.MissingPin, fn -> AshJudgments.Profile.warm(profile) end
      refute_received {:digest_source_called, _, _}
    end
  end
end
