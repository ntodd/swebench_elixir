defmodule SwebenchElixir.Harness.FakeTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.{Instance, ModelConfig, RunConfig}
  alias SwebenchElixir.Harness.Fake

  setup do
    instance =
      Instance.new(%{
        instance_id: "demo-001",
        repo: "demo/demo",
        base_commit: "deadbeef",
        issue_title: "x raises on empty list",
        issue_body: "x/1 raises FunctionClauseError on []",
        gold_patch: "diff --git a/lib/x.ex ...",
        test_patch: "diff --git a/test/x_test.exs ...",
        fail_to_pass: [%{file: "test/x_test.exs", line: 12, name: "x handles []"}],
        pass_to_pass: [],
        otp_version: "28",
        elixir_version: "1.19.5"
      })

    model = ModelConfig.new(%{provider: "fake", model_id: "fake-1"})
    run_config = RunConfig.new(%{workdir: "/tmp/demo"})
    {:ok, instance: instance, model: model, run_config: run_config}
  end

  test "identifier includes a version", %{} do
    assert Fake.identifier() =~ "fake"
  end

  test "preflight is always :ok", %{model: model} do
    assert Fake.preflight(model) == :ok
  end

  test "run/3 returns the patch registered for the instance",
       %{instance: instance, model: model, run_config: run_config} do
    Fake.register(instance.instance_id, "diff --git a/lib/x.ex foo")
    assert {:ok, result} = Fake.run(instance, model, run_config)
    assert result.model_patch == "diff --git a/lib/x.ex foo"
    assert result.iterations > 0
  end

  test "run/3 falls back to the gold patch when nothing is registered",
       %{instance: instance, model: model, run_config: run_config} do
    Fake.clear()
    assert {:ok, result} = Fake.run(instance, model, run_config)
    assert result.model_patch == instance.gold_patch
  end

  test "run/3 can be told to fail",
       %{instance: instance, model: model, run_config: run_config} do
    Fake.register_error(instance.instance_id, :boom)
    assert {:error, :boom} = Fake.run(instance, model, run_config)
  end
end
