defmodule SwebenchElixir.Harness.FakeTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.{Instance, ModelConfig, RunConfig}
  alias SwebenchElixir.Harness.Fake

  setup do
    Fake.clear()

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
    other_model = ModelConfig.new(%{provider: "fake", model_id: "fake-2"})
    run_config = RunConfig.new(%{workdir: "/tmp/demo"})
    {:ok, instance: instance, model: model, other_model: other_model, run_config: run_config}
  end

  test "identifier includes a version" do
    assert Fake.identifier() =~ "fake"
  end

  test "preflight is always :ok", %{model: model} do
    assert Fake.preflight(model) == :ok
  end

  test "instance-level register applies to any model", %{
    instance: i,
    model: m,
    run_config: rc
  } do
    Fake.register(i.instance_id, "instance-level-patch")
    assert {:ok, %{model_patch: "instance-level-patch"}} = Fake.run(i, m, rc)
  end

  test "(instance_id, model_id) register overrides instance-level", %{
    instance: i,
    model: m,
    other_model: m2,
    run_config: rc
  } do
    Fake.register(i.instance_id, "general")
    Fake.register({i.instance_id, m.model_id}, "specific")

    assert {:ok, %{model_patch: "specific"}} = Fake.run(i, m, rc)
    assert {:ok, %{model_patch: "general"}} = Fake.run(i, m2, rc)
  end

  test "falls back to the gold patch when nothing is registered", %{
    instance: i,
    model: m,
    run_config: rc
  } do
    assert {:ok, %{model_patch: patch}} = Fake.run(i, m, rc)
    assert patch == i.gold_patch
  end

  test "register_error returns the error", %{instance: i, model: m, run_config: rc} do
    Fake.register_error(i.instance_id, :boom)
    assert {:error, :boom} = Fake.run(i, m, rc)
  end

  test "model-specific error only affects that model", %{
    instance: i,
    model: m,
    other_model: m2,
    run_config: rc
  } do
    Fake.register_error({i.instance_id, m.model_id}, :only_m)
    assert {:error, :only_m} = Fake.run(i, m, rc)
    assert {:ok, _} = Fake.run(i, m2, rc)
  end
end
