defmodule SwebenchElixir.Harness.PiTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.{ModelConfig, RunConfig}
  alias SwebenchElixir.Harness.Pi
  alias SwebenchElixir.Harness.PiRunner.Stub
  alias SwebenchElixir.TestSupport.SyntheticFixture

  setup do
    Application.put_env(:swebench_elixir, :pi_runner, Stub)
    Stub.reset()

    prior_key = System.get_env("ANTHROPIC_API_KEY")
    System.put_env("ANTHROPIC_API_KEY", "test-key")

    tmp = Path.join(System.tmp_dir!(), "swebench-pi-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    on_exit(fn ->
      File.rm_rf!(tmp)

      case prior_key do
        nil -> System.delete_env("ANTHROPIC_API_KEY")
        v -> System.put_env("ANTHROPIC_API_KEY", v)
      end
    end)

    %{instance: instance} = SyntheticFixture.build(tmp)
    model = ModelConfig.new(%{provider: "anthropic", model_id: "claude-haiku-test"})
    run_config = RunConfig.new(%{workdir: tmp, wall_clock_seconds: 60})

    {:ok, instance: instance, model: model, run_config: run_config, tmp: tmp}
  end

  describe "identifier/0" do
    test "includes pi version" do
      assert Pi.identifier() =~ "pi-coding-agent@"
    end
  end

  describe "preflight/1" do
    test "passes when stub returns a matching version", %{model: model} do
      Stub.set_version({:ok, "0.75.5"})
      assert Pi.preflight(model) == :ok
    end

    test "fails when version mismatches", %{model: model} do
      Stub.set_version({:ok, "0.1.0"})
      assert {:error, {:pi_version_mismatch, _}} = Pi.preflight(model)
    end

    test "fails when pi is unavailable", %{model: model} do
      Stub.set_version({:error, :enoent})
      assert {:error, {:pi_unavailable, :enoent}} = Pi.preflight(model)
    end

    test "fails when the provider's env var is missing" do
      prior = System.get_env("OPENAI_API_KEY")
      System.delete_env("OPENAI_API_KEY")

      try do
        model = ModelConfig.new(%{provider: "openai", model_id: "gpt-5.5"})
        assert {:error, {:missing_env_var, "OPENAI_API_KEY", _}} = Pi.preflight(model)
      after
        if prior, do: System.put_env("OPENAI_API_KEY", prior)
      end
    end

    test "skips credential check for unknown providers" do
      model = ModelConfig.new(%{provider: "weirdprov", model_id: "x"})
      assert Pi.preflight(model) == :ok
    end
  end

  describe "base_args/1" do
    test "always disables discovery flags", %{model: model} do
      args = Pi.base_args(model)
      assert "--no-session" in args
      assert "-nc" in args
      assert "-ns" in args
      assert "-ne" in args
      assert "-np" in args
      assert "-p" in args
      assert "--mode" in args
      assert "json" in args
      assert "--provider" in args
      assert "--model" in args
    end
  end

  describe "build_prompt/2" do
    test "matches SWE-agent's instance_template shape", %{instance: instance} do
      prompt = Pi.build_prompt(instance, "/tmp/work")

      assert prompt =~ "<uploaded_files>\n/tmp/work\n</uploaded_files>"
      assert prompt =~ "I've uploaded an Elixir code repository in the directory /tmp/work"
      assert prompt =~ "<pr_description>"
      assert prompt =~ "</pr_description>"
      assert prompt =~ instance.issue_title
      assert prompt =~ instance.issue_body
      assert prompt =~ "I've already taken care of all changes to any of the test files"
      assert prompt =~ "non-test files"
      assert prompt =~ "`mix test`"
      assert prompt =~ "Your thinking should be thorough"
    end

    test "omits <hints> block when hints_text is empty", %{instance: instance} do
      refute Pi.build_prompt(%{instance | hints_text: ""}, "/tmp/w") =~ "<hints>"
      refute Pi.build_prompt(%{instance | hints_text: "   \n  "}, "/tmp/w") =~ "<hints>"
    end

    test "includes <hints> block when hints_text is present", %{instance: instance} do
      hints = "Use `:logger_metadata_key` as the option name."
      prompt = Pi.build_prompt(%{instance | hints_text: hints}, "/tmp/w")

      assert prompt =~ "<hints>\n" <> hints <> "\n</hints>"

      {pr_pos, _} = :binary.match(prompt, "</pr_description>")
      {hints_pos, _} = :binary.match(prompt, "<hints>")
      assert hints_pos > pr_pos
    end
  end

  describe "provider_env/1" do
    test "maps known providers to their env var" do
      System.put_env("ANTHROPIC_API_KEY", "test-key-anth")
      env = Pi.provider_env(ModelConfig.new(%{provider: "anthropic", model_id: "x"}))
      assert {"ANTHROPIC_API_KEY", "test-key-anth"} in env
      System.delete_env("ANTHROPIC_API_KEY")
    end

    test "omits missing env vars" do
      System.delete_env("XAI_API_KEY")
      env = Pi.provider_env(ModelConfig.new(%{provider: "xai", model_id: "x"}))
      assert env == []
    end

    test "unknown providers return empty (Pi falls back to its own auth)" do
      env = Pi.provider_env(ModelConfig.new(%{provider: "weirdprov", model_id: "x"}))
      assert env == []
    end
  end

  describe "run/3 with scripted stub" do
    test "writes the JSON event trace to disk and records the path on RunResult",
         %{instance: instance, model: model, run_config: run_config} do
      trace_payload =
        Jason.encode!(%{type: "agent_start"}) <>
          "\n" <>
          Jason.encode!(%{type: "turn_end", message: %{}, toolResults: []}) <>
          "\n" <>
          Jason.encode!(%{type: "agent_end", messages: []}) <> "\n"

      Stub.script(stdout: trace_payload)

      assert {:ok, result} = Pi.run(instance, model, run_config)
      assert is_binary(result.trace_path)
      assert File.exists?(result.trace_path)
      assert File.read!(result.trace_path) == trace_payload
      assert String.ends_with?(result.trace_path, "trace.jsonl")
    end

    test "produces a diff when the stub mutates the worktree", %{
      instance: instance,
      model: model,
      run_config: run_config
    } do
      Stub.script(
        mutate: fn workdir ->
          # Simulate Pi editing lib/demo.ex to add the nil clause (gold fix).
          File.write!(Path.join(workdir, "lib/demo.ex"), """
          defmodule Demo do
            @moduledoc "Tiny demo library used by the grader self-test."

            @doc "Greet a name. The nil clause returns a default greeting."
            def greet(nil), do: "Hello, stranger!"
            def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
          end
          """)
        end,
        stdout:
          Jason.encode!(%{type: "agent_start"}) <>
            "\n" <>
            Jason.encode!(%{type: "turn_start"}) <>
            "\n" <>
            Jason.encode!(%{type: "turn_end", message: %{}, toolResults: []}) <>
            "\n" <>
            Jason.encode!(%{type: "turn_start"}) <>
            "\n" <>
            Jason.encode!(%{type: "turn_end", message: %{}, toolResults: []}) <>
            "\n" <>
            Jason.encode!(%{type: "agent_end", messages: []}) <> "\n"
      )

      assert {:ok, result} = Pi.run(instance, model, run_config)
      assert result.model_patch =~ "diff --git a/lib/demo.ex"
      assert result.model_patch =~ "Hello, stranger!"
      assert result.iterations == 2
      assert result.stop_reason == :ok
      assert result.raw_stdout =~ "agent_end"
    end

    test "empty patch when the stub does not mutate the worktree", %{
      instance: instance,
      model: model,
      run_config: run_config
    } do
      Stub.script([])
      assert {:ok, result} = Pi.run(instance, model, run_config)
      assert result.model_patch == ""
    end

    test "non-zero pi exit surfaces as a {:error, {:pi_nonzero_exit, ...}}", %{
      instance: instance,
      model: model,
      run_config: run_config
    } do
      Stub.script(exit_code: 2, stdout: "boom on stderr\n")

      assert {:error, {:pi_nonzero_exit, 2, _stdout, _stderr}} =
               Pi.run(instance, model, run_config)
    end

    test "runner timeout surfaces as an error", %{
      instance: instance,
      model: model,
      run_config: run_config
    } do
      Stub.script(return: {:error, :timeout})
      assert {:error, :timeout} = Pi.run(instance, model, run_config)
    end

    test "sums token usage and cost from message_end events", %{
      instance: instance,
      model: model,
      run_config: run_config
    } do
      stdout =
        [
          %{type: "agent_start"},
          %{type: "turn_start"},
          %{
            type: "message_end",
            message: %{
              role: "assistant",
              usage: %{
                input: 100,
                output: 50,
                cacheRead: 1000,
                cacheWrite: 200,
                totalTokens: 1350,
                cost: %{total: 0.0050}
              }
            }
          },
          %{type: "turn_end", message: %{}, toolResults: []},
          %{type: "turn_start"},
          %{
            type: "message_end",
            message: %{
              role: "assistant",
              usage: %{
                input: 20,
                output: 75,
                cacheRead: 1500,
                cacheWrite: 0,
                totalTokens: 1595,
                cost: %{total: 0.0025}
              }
            }
          },
          %{type: "turn_end", message: %{}, toolResults: []},
          %{type: "agent_end", messages: []}
        ]
        |> Enum.map_join("\n", &Jason.encode!/1)
        |> Kernel.<>("\n")

      Stub.script(stdout: stdout)

      assert {:ok, result} = Pi.run(instance, model, run_config)
      # tokens_input is total input (uncached + cacheRead + cacheWrite) across
      # both message_end events: (100+1000+200) + (20+1500+0) = 2820
      assert result.tokens_input == 2820
      # tokens_output = 50 + 75
      assert result.tokens_output == 125
      assert result.cache_read_tokens == 1000 + 1500
      assert result.cache_write_tokens == 200
      assert_in_delta result.api_cost_usd, 0.0075, 1.0e-6
    end

    test "leaves token counts at 0 when no message_end events are emitted", %{
      instance: instance,
      model: model,
      run_config: run_config
    } do
      stdout =
        [
          %{type: "agent_start"},
          %{type: "turn_end", message: %{}, toolResults: []},
          %{type: "agent_end", messages: []}
        ]
        |> Enum.map_join("\n", &Jason.encode!/1)
        |> Kernel.<>("\n")

      Stub.script(stdout: stdout)
      assert {:ok, result} = Pi.run(instance, model, run_config)
      assert result.tokens_input == 0
      assert result.tokens_output == 0
      assert result.cache_read_tokens == 0
      assert result.cache_write_tokens == 0
      assert result.api_cost_usd == 0.0
    end

    test "handles a fixture that is already a git repo (real-repo case)", %{
      model: model,
      run_config: run_config,
      tmp: tmp
    } do
      # Real-repo fixtures (plug-001 etc) are cloned working trees: they
      # arrive with a populated .git/ and HEAD already at the base SHA.
      # The adapter must NOT try to `git init` + `git add -A` + `git commit`
      # in that situation — the working tree is clean, so `git commit`
      # exits non-zero with "nothing to commit", and `{_, 0} = ...` blows
      # up with a MatchError. Instead it should pin refs/swebench/base to
      # the existing HEAD and let Pi edit on top.
      fixture = Path.join(tmp, "fixture-with-git")
      File.mkdir_p!(Path.join(fixture, "lib"))
      File.write!(Path.join(fixture, "mix.exs"), "defmodule X.MixProject do end\n")
      File.write!(Path.join(fixture, "lib/x.ex"), "defmodule X do end\n")

      {_, 0} = System.cmd("git", ["init", "-q"], cd: fixture)
      {_, 0} = System.cmd("git", ["config", "user.email", "t@t"], cd: fixture)
      {_, 0} = System.cmd("git", ["config", "user.name", "t"], cd: fixture)
      {_, 0} = System.cmd("git", ["add", "-A"], cd: fixture)
      {_, 0} = System.cmd("git", ["commit", "-q", "-m", "upstream base"], cd: fixture)
      {head_sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: fixture)
      head_sha = String.trim(head_sha)

      instance = %SwebenchElixir.Instance{
        instance_id: "test-with-git",
        repo: "test/x",
        base_commit: head_sha,
        issue_title: "n/a",
        issue_body: "n/a",
        gold_patch: "",
        test_patch: "",
        fail_to_pass: [],
        pass_to_pass: [],
        otp_version: "28",
        elixir_version: "1.19",
        fixture_base_path: fixture
      }

      Stub.script(
        mutate: fn workdir ->
          File.write!(Path.join(workdir, "lib/x.ex"), "defmodule X do def y, do: :ok end\n")
        end
      )

      assert {:ok, result} = Pi.run(instance, model, run_config)
      assert result.model_patch =~ "diff --git a/lib/x.ex"
      assert result.model_patch =~ "def y"
    end

    test "copies vendored deps/ from the fixture into Pi's worktree", %{
      model: model,
      run_config: run_config,
      tmp: tmp
    } do
      # Build a synthetic fixture with a vendored deps/ directory. This is
      # how real-repo fixtures look (plug-001 etc) — deps/ is part of the
      # prepared base, and Pi must see it so `mix test` works inside its
      # worktree without re-fetching.
      fixture = Path.join(tmp, "fixture-with-deps")
      File.mkdir_p!(Path.join(fixture, "lib"))
      File.mkdir_p!(Path.join(fixture, "deps/some_dep"))
      File.mkdir_p!(Path.join(fixture, "test"))
      File.mkdir_p!(Path.join(fixture, "_build/test"))
      File.mkdir_p!(Path.join(fixture, ".expert"))
      File.write!(Path.join(fixture, "mix.exs"), "defmodule X.MixProject do end\n")
      File.write!(Path.join(fixture, "lib/x.ex"), "defmodule X do end\n")
      File.write!(Path.join(fixture, "deps/some_dep/mix.exs"), "defmodule Dep.MixProject do end\n")
      File.write!(Path.join(fixture, "_build/test/.stale"), "")
      File.write!(Path.join(fixture, ".expert/lsp.log"), "")

      instance = %SwebenchElixir.Instance{
        instance_id: "test-with-deps",
        repo: "test/x",
        base_commit: "fixture",
        issue_title: "n/a",
        issue_body: "n/a",
        gold_patch: "",
        test_patch: "",
        fail_to_pass: [],
        pass_to_pass: [],
        otp_version: "28",
        elixir_version: "1.19",
        fixture_base_path: fixture
      }

      observed =
        Stub.script(
          mutate: fn workdir ->
            send(self(), {:deps_seen?, File.dir?(Path.join(workdir, "deps/some_dep"))})
            send(self(), {:build_seen?, File.dir?(Path.join(workdir, "_build"))})
            send(self(), {:expert_seen?, File.dir?(Path.join(workdir, ".expert"))})
          end
        )

      _ = observed
      assert {:ok, _result} = Pi.run(instance, model, run_config)

      assert_received {:deps_seen?, true},
                      "deps/some_dep must survive the worktree copy (real-repo fixtures vendor deps)"

      assert_received {:build_seen?, false},
                      "_build/ must be stripped (it's a regenerable artifact and may be stale)"

      assert_received {:expert_seen?, false},
                      ".expert/ must be stripped (Pi's own LSP cache from a prior run)"
    end
  end
end
