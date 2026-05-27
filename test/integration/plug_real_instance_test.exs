defmodule SwebenchElixir.Integration.PlugRealInstanceTest do
  @moduledoc """
  Reality-check the host grader on a real Elixir repo, not a synthetic fixture.

  Tagged `:real_repo` so the default `mix test` run skips it. Exercise with:

      mix test --only real_repo

  The fixture lives at `priv/fixtures/instances/plug-001/`, with the prepared
  Plug repo under `repo/`. The repo subdir is too heavy to commit pristine to
  git; prepare it once with the `mix swebench.prepare_fixture plug-001` task.

  Two controls:

    1. Gold patch resolves the instance. Without this, every grader change is
       a coin flip — we wouldn't know if a model that "fails" failed because
       the model is bad or because the grader is broken on this repo shape.

    2. A no-op (empty) candidate patch does not resolve. This verifies the
       FAIL_TO_PASS tests are actually exercising the bug — if an empty patch
       "resolves" the instance, the tests aren't actually catching anything.

  These are the same two controls SWE-bench applies before admitting an
  instance into a dataset (plan §11).
  """

  use ExUnit.Case, async: false

  @moduletag :real_repo

  alias SwebenchElixir.{Grader, Instance, RunResult}

  @fixture_dir Path.expand("../../priv/fixtures/instances/plug-001", __DIR__)
  @instance_json Path.join(@fixture_dir, "instance.json")
  @gold_patch Path.join(@fixture_dir, "gold.patch")

  setup do
    unless File.exists?(@instance_json) do
      flunk("""
      Fixture not prepared. Run:
          mix swebench.prepare_fixture plug-001
      Expected: #{@instance_json}
      """)
    end

    instance = Instance.from_file(@instance_json)

    unless instance.fixture_base_path && File.dir?(instance.fixture_base_path) do
      flunk("""
      Fixture repo missing at #{inspect(instance.fixture_base_path)}.
      Run: mix swebench.prepare_fixture plug-001
      """)
    end

    {:ok, instance: instance}
  end

  test "gold patch resolves plug-001", %{instance: instance} do
    gold = File.read!(@gold_patch)
    result = RunResult.new(%{model_patch: gold})
    grade = Grader.grade(instance, result, keep_workdir: false)

    assert grade.checks.patch_applies, inspect_failure(grade, :patch_applies)
    assert grade.checks.compile, inspect_failure(grade, :compile)
    assert grade.checks.fail_to_pass, inspect_failure(grade, :fail_to_pass)
    assert grade.checks.pass_to_pass, inspect_failure(grade, :pass_to_pass)
    assert grade.resolved == true
  end

  test "empty candidate patch does not resolve plug-001", %{instance: instance} do
    result = RunResult.new(%{model_patch: ""})
    grade = Grader.grade(instance, result, keep_workdir: false)

    assert grade.checks.patch_applies == true
    assert grade.checks.fail_to_pass == false
    assert grade.resolved == false
  end

  defp inspect_failure(grade, key) do
    log_keys =
      case key do
        :patch_applies -> [{:candidate, :patch_stdout}, {:candidate, :patch_stderr}]
        :compile -> [:compile_stdout, :compile_stderr]
        :fail_to_pass -> [{:fail_to_pass, :stdout}, {:fail_to_pass, :stderr}]
        :pass_to_pass -> [{:pass_to_pass, :stdout}, {:pass_to_pass, :stderr}]
      end

    logs =
      log_keys
      |> Enum.map(fn k -> {k, Map.get(grade.logs, k, "(absent)")} end)
      |> Enum.map_join("\n", fn {k, v} ->
        "  #{inspect(k)}: #{v |> to_string() |> String.slice(0, 800)}"
      end)

    "check #{key} failed; grade.error=#{inspect(grade.error)}\nlogs:\n#{logs}"
  end
end
