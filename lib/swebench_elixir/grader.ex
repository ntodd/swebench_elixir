defmodule SwebenchElixir.Grader do
  @moduledoc """
  Grades a candidate patch against an `Instance`. The grader is host-side for
  v1 fixtures: it copies the instance's base worktree into a fresh temp dir,
  applies the candidate patch and the hidden test patch, then runs
  `mix compile` and the FAIL_TO_PASS / PASS_TO_PASS test sets.

  Outcomes are exit-code-based: a non-zero exit from `mix test` on the targeted
  scope means at least one targeted test failed.

  See §6 and §8.2 (phase 2) of the project plan.
  """

  alias SwebenchElixir.{Grade, Instance, RunResult}

  require Logger

  @mix_compile_timeout_ms 60_000
  @mix_test_timeout_ms 5 * 60 * 1_000

  @spec grade(Instance.t(), RunResult.t(), keyword()) :: Grade.t()
  def grade(%Instance{} = instance, %RunResult{} = result, opts \\ []) do
    workdir = setup_workdir!(instance, opts)

    try do
      do_grade(instance, result, workdir)
    after
      unless opts[:keep_workdir] do
        File.rm_rf!(workdir)
      end
    end
  end

  defp do_grade(instance, result, workdir) do
    grade = %Grade{}

    with {:ok, grade} <- apply_patch(grade, workdir, result.model_patch, :candidate),
         {:ok, grade} <- apply_patch(grade, workdir, instance.test_patch, :test) do
      grade = run_compile(grade, workdir)

      if grade.checks.compile do
        grade
        |> run_fail_to_pass(workdir, instance)
        |> run_pass_to_pass(workdir, instance)
        |> finalize()
      else
        finalize(grade)
      end
    else
      {:error, grade} -> finalize(grade)
    end
  end

  defp setup_workdir!(instance, opts) do
    base =
      case opts[:fixture_base] || instance.fixture_base_path do
        nil ->
          raise ArgumentError,
                "Grader requires a fixture_base_path on the instance or opts[:fixture_base]; " <>
                  "Docker-backed grading is not yet implemented"

        path ->
          path
      end

    unless File.dir?(base) do
      raise ArgumentError, "fixture_base_path is not a directory: #{base}"
    end

    workdir = Path.join(System.tmp_dir!(), "swebench-#{instance.instance_id}-#{rand_id()}")
    File.mkdir_p!(workdir)
    copy_tree!(base, workdir)
    # Re-assert the committed pin (instance.json) over whatever .tool-versions
    # happens to sit in repo/ -- a git checkout there can revert it to the
    # source repo's own (often much older) committed file.
    SwebenchElixir.Toolchain.write_tool_versions!(
      workdir,
      instance.elixir_version,
      instance.otp_version
    )

    workdir
  end

  defp rand_id, do: :crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false)

  defp copy_tree!(src, dst) do
    case File.cp_r(src, dst) do
      {:ok, _} -> :ok
      {:error, reason, file} -> raise "cp_r failed: #{inspect(reason)} on #{file}"
    end
  end

  defp apply_patch(grade, _workdir, patch, role) when patch in ["", nil] do
    case role do
      :candidate ->
        # Empty candidate patch is allowed (it just means the agent didn't change anything).
        {:ok, %{grade | checks: %{grade.checks | patch_applies: true}}}

      :test ->
        # Empty test patch is unusual but treat as success.
        {:ok, grade}
    end
  end

  defp apply_patch(grade, workdir, patch, role) do
    patch_file = Path.join(workdir, ".swebench-#{role}.patch")
    File.write!(patch_file, patch)

    case run_cmd("git", ["apply", "--whitespace=nowarn", patch_file], workdir, 30_000) do
      {:ok, _out, _err} ->
        case role do
          :candidate -> {:ok, %{grade | checks: %{grade.checks | patch_applies: true}}}
          :test -> {:ok, grade}
        end

      {:error, code, out, err} ->
        grade = put_log(grade, {role, :patch_stdout}, out)
        grade = put_log(grade, {role, :patch_stderr}, err)

        grade =
          case role do
            :candidate ->
              %{
                grade
                | checks: %{grade.checks | patch_applies: false},
                  error: {:patch_failed, code}
              }

            :test ->
              %{grade | error: {:test_patch_failed, code}}
          end

        {:error, grade}
    end
  end

  defp run_compile(grade, workdir) do
    case run_cmd("mix", ["compile", "--force"], workdir, @mix_compile_timeout_ms) do
      {:ok, out, err} ->
        grade
        |> put_log(:compile_stdout, out)
        |> put_log(:compile_stderr, err)
        |> put_check(:compile, true)

      {:error, _code, out, err} ->
        grade
        |> put_log(:compile_stdout, out)
        |> put_log(:compile_stderr, err)
        |> put_check(:compile, false)
    end
  end

  defp run_fail_to_pass(grade, workdir, instance) do
    run_test_set(grade, workdir, instance.fail_to_pass, :fail_to_pass)
  end

  defp run_pass_to_pass(grade, workdir, instance) do
    run_test_set(grade, workdir, instance.pass_to_pass, :pass_to_pass)
  end

  defp run_test_set(grade, _workdir, [], key) do
    # Empty test set vacuously passes.
    put_check(grade, key, true)
  end

  defp run_test_set(grade, workdir, locators, key) do
    args = ["test" | test_args(locators)]

    case run_cmd("mix", args, workdir, @mix_test_timeout_ms) do
      {:ok, out, err} ->
        grade
        |> put_log({key, :stdout}, out)
        |> put_log({key, :stderr}, err)
        |> put_check(key, true)

      {:error, _code, out, err} ->
        grade
        |> put_log({key, :stdout}, out)
        |> put_log({key, :stderr}, err)
        |> put_check(key, false)
    end
  end

  @doc """
  Translate a list of test locators into `mix test` arguments.

  We use `file:line` rather than file-level scoping because FAIL_TO_PASS and
  PASS_TO_PASS tests frequently live in the same file. Running the entire
  file for either set would conflate them — a failing FAIL_TO_PASS test would
  poison the PASS_TO_PASS exit code. ExUnit's `--only line:N` selector (the
  semantics of `mix test path:LINE`) executes exactly the test whose `:line`
  metadata matches, which is what we want.

  See §6.3 of the project plan.
  """
  def test_args(locators) do
    locators
    |> Enum.map(fn %{file: f, line: l} -> "#{f}:#{l}" end)
    |> Enum.uniq()
  end

  defp run_cmd(cmd, args, cd, timeout_ms) do
    task =
      Task.async(fn ->
        # stderr_to_stdout: true merges streams so we don't lose error context.
        # The "right" fix for the timeout case is process-group kill (or Docker
        # container teardown); for v1 fixture grading, :brutal_kill is good
        # enough — mix test on the fixture has no long-lived children that
        # would survive the SIGKILL of the immediate child.
        System.cmd(cmd, args,
          cd: cd,
          stderr_to_stdout: true,
          env: env_for_subprocess(cd)
        )
      end)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, 0}} -> {:ok, out, ""}
      {:ok, {out, code}} -> {:error, code, out, ""}
      nil -> {:error, :timeout, "", "timed out after #{timeout_ms}ms"}
    end
  rescue
    e in ErlangError ->
      {:error, :enoent, "", Exception.message(e)}
  end

  defp env_for_subprocess(workdir) do
    # Per-grade isolation: each grade gets its own MIX_HOME / HEX_HOME /
    # REBAR_CACHE_DIR inside the workdir so concurrent grades can't corrupt
    # each other's mix archive or hex cache.
    cache_root = Path.join(workdir, ".swebench-cache")
    File.mkdir_p!(cache_root)

    SwebenchElixir.Toolchain.with_mise([
      {"PATH", System.get_env("PATH")},
      # HOME pointed at the workdir cache prevents leakage into ~/.mix etc.
      {"HOME", cache_root},
      {"MIX_HOME", Path.join(cache_root, "mix")},
      {"HEX_HOME", Path.join(cache_root, "hex")},
      {"REBAR_CACHE_DIR", Path.join(cache_root, "rebar3")},
      {"MIX_ENV", "test"},
      # Don't inherit parent's quiet/CI flags.
      {"CI", nil}
    ])
  end

  defp put_check(grade, key, value) do
    %{grade | checks: Map.put(grade.checks, key, value)}
  end

  defp put_log(grade, key, value) do
    %{grade | logs: Map.put(grade.logs, key, value)}
  end

  defp finalize(grade) do
    resolved =
      grade.checks.patch_applies and
        grade.checks.compile and
        grade.checks.fail_to_pass and
        grade.checks.pass_to_pass

    %{grade | resolved: resolved}
  end
end
