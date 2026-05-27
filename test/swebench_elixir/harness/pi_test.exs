defmodule SwebenchElixir.Harness.PiTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.{Instance, ModelConfig, RunConfig}
  alias SwebenchElixir.Harness.Pi
  alias SwebenchElixir.Harness.PiRunner.Stub

  @demo_instance Path.expand("../../../priv/fixtures/instances/demo-001/instance.json", __DIR__)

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

    instance = Instance.from_file(@demo_instance)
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

  describe "build_prompt/1" do
    test "contains the issue title and body", %{instance: instance} do
      prompt = Pi.build_prompt(instance)
      assert prompt =~ instance.issue_title
      assert prompt =~ instance.issue_body
      assert prompt =~ "Do NOT modify"
      assert prompt =~ ~r/test\//
      assert prompt =~ "hidden tests"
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
  end
end
