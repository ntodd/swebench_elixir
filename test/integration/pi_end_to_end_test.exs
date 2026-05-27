defmodule SwebenchElixir.Integration.PiEndToEndTest do
  @moduledoc """
  End-to-end smoke test: Pi adapter (with stub runner) → Grader → Storage.

  The stub mutates the worktree to simulate the agent applying the gold patch.
  This is the closest we can get to a real Pi run without an API key. When
  API keys arrive, swap `:pi_runner` for `SwebenchElixir.Harness.PiRunner.System`
  and the same code path runs against a real Pi subprocess.
  """

  use ExUnit.Case, async: false

  alias SwebenchElixir.{Instance, ModelConfig, Orchestrator}
  alias SwebenchElixir.Harness.Pi
  alias SwebenchElixir.Harness.PiRunner.Stub

  @demo_instance Path.expand("../../priv/fixtures/instances/demo-001/instance.json", __DIR__)

  setup do
    Application.put_env(:swebench_elixir, :pi_runner, Stub)
    Stub.reset()

    results_root =
      Path.join(System.tmp_dir!(), "swebench-pi-e2e-#{System.unique_integer([:positive])}")

    File.mkdir_p!(results_root)
    on_exit(fn -> File.rm_rf!(results_root) end)

    {:ok, results_root: results_root}
  end

  test "gold-patch-applying stub yields a resolved RunRecord", %{results_root: results_root} do
    instance = Instance.from_file(@demo_instance)
    model = ModelConfig.new(%{provider: "anthropic", model_id: "claude-haiku-e2e"})

    Stub.script(
      mutate: fn workdir ->
        File.write!(Path.join(workdir, "lib/demo.ex"), """
        defmodule Demo do
          @moduledoc "Tiny demo library used by the grader self-test."

          @doc "Greet a name. The nil clause returns a default greeting."
          def greet(nil), do: "Hello, stranger!"
          def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
        end
        """)
      end
    )

    assert {:ok, [record]} =
             Orchestrator.run_sweep([instance], [model],
               harness: Pi,
               concurrency: 1,
               results_root: results_root
             )

    assert record.instance_id == "demo-001"
    assert record.harness =~ "pi-coding-agent@"
    assert record.result.model_patch =~ "diff --git a/lib/demo.ex"
    assert record.grade.resolved == true
    assert record.grade.checks.compile == true
    assert record.grade.checks.fail_to_pass == true
    assert record.grade.checks.pass_to_pass == true

    # Record is persisted.
    files = Path.wildcard(Path.join([results_root, "*", "record.json"]))
    assert length(files) == 1
  end

  test "do-nothing stub yields a record with resolved=false", %{results_root: results_root} do
    instance = Instance.from_file(@demo_instance)
    model = ModelConfig.new(%{provider: "anthropic", model_id: "claude-haiku-nothing"})

    Stub.script([])

    assert {:ok, [record]} =
             Orchestrator.run_sweep([instance], [model],
               harness: Pi,
               concurrency: 1,
               results_root: results_root
             )

    assert record.result.model_patch == ""
    assert record.grade.resolved == false
    assert record.grade.checks.fail_to_pass == false
    assert record.grade.checks.pass_to_pass == true
  end
end
