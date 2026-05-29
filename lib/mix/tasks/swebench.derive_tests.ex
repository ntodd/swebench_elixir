defmodule Mix.Tasks.Swebench.DeriveTests do
  @shortdoc "Derive an instance's fail_to_pass set by running its tests"

  @moduledoc """
  Stage B mechanics (see `fixture-harvesting-plan.md`): for a scaffolded
  instance whose `repo/` is already prepared, compute the FAIL_TO_PASS set
  empirically and write it into `instance.json`.

  Method (matches the grader's semantics): in a throwaway copy of the prepared
  repo, run the touched test files with the hidden `test.patch` applied but
  WITHOUT the fix, then again WITH `gold.patch`. Tests that fail in the first
  run and pass in the second are the FAIL_TO_PASS set.

  `pass_to_pass` is intentionally left untouched — choosing which pre-existing
  tests guard the same surface (and writing the rationale) is a judgment call
  for the `add-fixtures` skill, not something to auto-fill.

  ## Usage

      mix swebench.derive_tests <instance-id>
  """

  use Mix.Task

  alias SwebenchElixir.{Fixture, Instance, PatchSplit, TestOutput}

  @test_timeout_ms 5 * 60 * 1_000

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")

    id =
      case argv do
        [id | _] -> id
        [] -> Mix.raise("usage: mix swebench.derive_tests <instance-id>")
      end

    json_path = Path.join(Fixture.instance_dir(id), "instance.json")
    unless File.exists?(json_path), do: Mix.raise("no instance.json for #{id}")
    instance = Instance.from_file(json_path)

    base = instance.fixture_base_path

    unless base && File.dir?(base) do
      Mix.raise("#{id} is not prepared — run: mix swebench.prepare_fixture #{id}")
    end

    test_files =
      instance.test_patch
      |> PatchSplit.changed_paths()
      |> Enum.filter(&String.starts_with?(&1, "test/"))

    if test_files == [], do: Mix.raise("test.patch touches no test/ files")

    workdir = copy_to_tmp!(base, id)
    # The committed pin (instance.json) is authoritative, not repo/.tool-versions.
    SwebenchElixir.Toolchain.write_tool_versions!(
      workdir,
      instance.elixir_version,
      instance.otp_version
    )

    try do
      apply_patch!(workdir, instance.test_patch, "test")
      without_fix = run_tests(workdir, test_files)

      apply_patch!(workdir, instance.gold_patch, "gold")
      with_fix = run_tests(workdir, test_files)

      ftp = TestOutput.fail_to_pass(without_fix, with_fix)
      write_fail_to_pass!(json_path, ftp)

      report(id, ftp, without_fix, with_fix)
    after
      File.rm_rf!(workdir)
    end
  end

  defp copy_to_tmp!(base, id) do
    dst = Path.join(System.tmp_dir!(), "swebench-derive-#{id}-#{rand()}")
    File.mkdir_p!(dst)
    {:ok, _} = File.cp_r(base, dst)
    dst
  end

  defp rand, do: :crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false)

  defp apply_patch!(workdir, patch, role) do
    file = Path.join(workdir, ".swebench-#{role}.patch")
    File.write!(file, patch)

    case System.cmd("git", ["apply", "--whitespace=nowarn", file], cd: workdir, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, code} -> Mix.raise("applying #{role}.patch failed (exit #{code}): #{out}")
    end
  end

  defp run_tests(workdir, test_files) do
    task =
      Task.async(fn ->
        System.cmd("mix", ["test" | test_files],
          cd: workdir,
          stderr_to_stdout: true,
          env: env(workdir)
        )
      end)

    case Task.yield(task, @test_timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, _code}} -> TestOutput.failures(out)
      nil -> Mix.raise("mix test timed out after #{@test_timeout_ms}ms")
    end
  rescue
    e in ErlangError -> Mix.raise("mix test could not run: #{Exception.message(e)}")
  end

  defp env(workdir) do
    cache = Path.join(workdir, ".swebench-cache")
    File.mkdir_p!(cache)

    SwebenchElixir.Toolchain.with_mise([
      {"PATH", System.get_env("PATH")},
      {"HOME", cache},
      {"MIX_HOME", Path.join(cache, "mix")},
      {"HEX_HOME", Path.join(cache, "hex")},
      {"MIX_ENV", "test"},
      {"CI", nil}
    ])
  end

  defp write_fail_to_pass!(json_path, ftp) do
    raw = json_path |> File.read!() |> Jason.decode!()

    locators =
      Enum.map(ftp, fn %{file: f, line: l, name: n} -> %{"file" => f, "line" => l, "name" => n} end)

    raw
    |> Map.put("fail_to_pass", locators)
    |> Jason.encode!(pretty: true)
    |> then(&File.write!(json_path, &1))
  end

  defp report(id, [], _without, _with) do
    Mix.shell().error(
      "#{id}: derived 0 fail_to_pass tests — the test patch produced no test that " <>
        "fails without the fix and passes with it. Check the patch split and base commit."
    )

    exit({:shutdown, 1})
  end

  defp report(id, ftp, _without, _with) do
    Mix.shell().info("#{id}: derived #{length(ftp)} fail_to_pass test(s):")
    Enum.each(ftp, fn %{file: f, line: l, name: n} -> Mix.shell().info("  #{f}:#{l}  #{n}") end)
    Mix.shell().info("\nnext: pick pass_to_pass + rationale, then `mix swebench.prepare_fixture #{id}` to validate")
  end
end
