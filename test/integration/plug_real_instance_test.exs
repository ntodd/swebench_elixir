defmodule SwebenchElixir.Integration.PlugRealInstanceTest do
  @moduledoc """
  Reality-check the host grader on real Elixir repos, not synthetic fixtures.

  Tagged `:real_repo` so the default `mix test` run skips them. Exercise with:

      mix test --only real_repo

  This module auto-discovers every fixture under `priv/fixtures/instances/*/`
  whose `instance.json` points at a `repo` subdirectory (the convention for
  real-repo fixtures). For each, it asserts two controls:

    1. Gold patch resolves the instance. Without this, every grader change is
       a coin flip — we wouldn't know if a model that "fails" failed because
       the model is bad or because the grader is broken on this repo shape.

    2. A no-op (empty) candidate patch does not resolve. This verifies the
       FAIL_TO_PASS tests are actually exercising the bug — if an empty patch
       "resolves" the instance, the tests aren't actually catching anything.

  These are the same two controls SWE-bench applies before admitting an
  instance into a dataset (plan §11). New real-repo fixtures get covered
  automatically — drop the `instance.json` + patches in place, run
  `mix swebench.prepare_fixture <id>`, and the test pair appears.
  """

  use ExUnit.Case, async: false

  @moduletag :real_repo

  alias SwebenchElixir.{Grader, Instance, RunResult}

  @fixtures_root Path.expand("../../priv/fixtures/instances", __DIR__)

  # Enumerated at compile time: any instance.json that references "repo" as
  # its fixture_base_path is a real-repo fixture. We deliberately do *not*
  # require the repo/ dir to exist at compile time — that lets the test file
  # compile cleanly on a checkout where fixtures haven't been prepared yet,
  # so the runtime setup can produce a helpful prep instruction instead of
  # a confusing compile error.
  @real_repo_instances (case File.ls(@fixtures_root) do
                          {:ok, entries} ->
                            entries
                            |> Enum.sort()
                            |> Enum.filter(fn id ->
                              json = Path.join([@fixtures_root, id, "instance.json"])

                              with true <- File.exists?(json),
                                   {:ok, raw} <- File.read(json),
                                   {:ok, parsed} <- Jason.decode(raw) do
                                parsed["fixture_base_path"] == "repo"
                              else
                                _ -> false
                              end
                            end)

                          _ ->
                            []
                        end)

  for instance_id <- @real_repo_instances do
    @tag instance_id: instance_id
    test "gold patch resolves #{instance_id}", %{instance_id: instance_id} do
      instance = load_or_skip!(instance_id)
      gold_path = Path.join([@fixtures_root, instance_id, "gold.patch"])
      result = RunResult.new(%{model_patch: File.read!(gold_path)})
      grade = Grader.grade(instance, result, keep_workdir: false)

      assert grade.checks.patch_applies, inspect_failure(instance_id, grade, :patch_applies)
      assert grade.checks.compile, inspect_failure(instance_id, grade, :compile)
      assert grade.checks.fail_to_pass, inspect_failure(instance_id, grade, :fail_to_pass)
      assert grade.checks.pass_to_pass, inspect_failure(instance_id, grade, :pass_to_pass)
      assert grade.resolved == true
    end

    @tag instance_id: instance_id
    test "empty candidate patch does not resolve #{instance_id}", %{instance_id: instance_id} do
      instance = load_or_skip!(instance_id)
      result = RunResult.new(%{model_patch: ""})
      grade = Grader.grade(instance, result, keep_workdir: false)

      assert grade.checks.patch_applies == true
      assert grade.checks.fail_to_pass == false
      assert grade.resolved == false
    end
  end

  defp load_or_skip!(instance_id) do
    json_path = Path.join([@fixtures_root, instance_id, "instance.json"])
    instance = Instance.from_file(json_path)

    unless instance.fixture_base_path && File.dir?(instance.fixture_base_path) do
      flunk("""
      Fixture repo missing for #{instance_id}.
      Run: mix swebench.prepare_fixture #{instance_id}
      Expected: #{instance.fixture_base_path}
      """)
    end

    instance
  end

  defp inspect_failure(instance_id, grade, key) do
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

    "[#{instance_id}] check #{key} failed; grade.error=#{inspect(grade.error)}\nlogs:\n#{logs}"
  end
end
