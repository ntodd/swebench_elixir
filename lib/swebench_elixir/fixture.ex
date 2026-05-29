defmodule SwebenchElixir.Fixture do
  @moduledoc """
  Helpers for managing real-repo fixture directories on disk.

  An instance lives at `priv/fixtures/instances/<instance_id>/` and consists
  of:

  - `instance.json` — the canonical schema record (committed)
  - `gold.patch`, `test.patch` — committed patches
  - `repo/` — the prepared upstream worktree at `base_commit`, **gitignored**
    because it's too heavy to commit and is reproducible by re-cloning

  This module exposes the operations a developer or `mix
  swebench.prepare_fixture` task needs: enumerate instances, locate their
  directory, clone the upstream repo at the pinned SHA, fetch deps, and
  validate the fixture by running both grader controls.
  """

  alias SwebenchElixir.{Grader, Instance, RunResult}

  @doc """
  Absolute path to the directory containing all instance fixtures.
  """
  @spec fixtures_root() :: Path.t()
  def fixtures_root do
    Application.app_dir(:swebench_elixir, ["priv", "fixtures", "instances"])
  end

  @doc """
  List every `instance_id` under a fixtures root (defaults to
  `fixtures_root/0`). Returns `[]` if the root doesn't exist.
  """
  @spec list_instances(Path.t()) :: [String.t()]
  def list_instances(root \\ fixtures_root()) do
    case File.ls(root) do
      {:ok, entries} ->
        entries
        |> Enum.filter(&File.dir?(Path.join(root, &1)))
        |> Enum.sort()

      {:error, _} ->
        []
    end
  end

  @doc """
  Next available zero-padded instance id for `prefix` (e.g. `"plug"` →
  `"plug-010"`), scanning existing `<prefix>-NNN` dirs under `root`. Starts at
  `001` when no instance with that prefix exists yet.
  """
  @spec next_instance_id(String.t(), Path.t()) :: String.t()
  def next_instance_id(prefix, root \\ fixtures_root()) do
    max =
      list_instances(root)
      |> Enum.map(&Regex.run(~r/^#{Regex.escape(prefix)}-(\d+)$/, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.map(fn [_, n] -> String.to_integer(n) end)
      |> Enum.max(fn -> 0 end)

    "#{prefix}-#{String.pad_leading(Integer.to_string(max + 1), 3, "0")}"
  end

  @doc """
  Absolute path to a single instance's fixture directory.

  Note: this is built on `Application.app_dir/2`, whose `priv` is a symlink
  into `_build`. The path is correct for file IO; for a human-facing display
  of the source location, pass it through `resolve_symlinks/1`.
  """
  @spec instance_dir(String.t()) :: Path.t()
  def instance_dir(instance_id) do
    Path.join(fixtures_root(), instance_id)
  end

  @doc """
  Resolve symlinked components of an absolute `path` to their real location.

  Used to display the true source path of a fixture dir rather than the
  `_build/.../priv` symlink that `instance_dir/1` returns. Resolves one link
  level per component (enough for the `priv` symlink); not a full recursive
  `realpath`.
  """
  @spec resolve_symlinks(Path.t()) :: Path.t()
  def resolve_symlinks(path) do
    path
    |> Path.split()
    |> Enum.reduce("/", fn part, acc ->
      joined = Path.join(acc, part)

      case File.read_link(joined) do
        {:ok, target} -> Path.expand(target, acc)
        _ -> joined
      end
    end)
  end

  @doc """
  Derive the upstream clone URL from the canonical `repo` field
  (`"owner/name"`). Defaults to GitHub HTTPS.
  """
  @spec repo_url(String.t()) :: String.t()
  def repo_url("https://" <> _ = url), do: url
  def repo_url("git@" <> _ = url), do: url
  def repo_url(slug) when is_binary(slug), do: "https://github.com/#{slug}.git"

  @doc """
  Prepare a real-repo fixture: clone the upstream repo at `base_commit`
  into `<instance_dir>/repo/` and fetch its deps.

  ## Options

  - `:force` (boolean, default `false`) — if the repo dir already exists,
    delete and re-clone. Without it, an existing repo dir is left alone
    and the function returns `{:ok, :already_prepared}`.
  - `:validate` (boolean, default `true`) — after preparing, run the gold
    + empty grader controls (see `validate/1`).
  - `:cloner`, `:deps_fetcher` — function overrides used by the test suite
    to avoid network calls. Both default to real `System.cmd` shellouts.

  Errors short-circuit. On success returns `{:ok, summary}` where summary
  is one of:

  - `:synthetic_fixture` — the instance's `fixture_base_path` is not the
    conventional `repo/` subdirectory (it's a hand-authored synthetic
    fixture), so there's nothing to clone or fetch
  - `:already_prepared` — `repo/` was present and `:force` was not set, and
    validation was skipped (`validate: false`)
  - `:prepared` — newly cloned + deps fetched, validation skipped
  - the validation summary map from `validate/1` when `validate: true`
  """
  @spec prepare(String.t(), keyword()) ::
          {:ok, :synthetic_fixture | :already_prepared | :prepared | map()}
          | {:error, term()}
  def prepare(instance_id, opts \\ []) do
    root = Keyword.get(opts, :fixtures_root, fixtures_root())
    json_path = Path.join([root, instance_id, "instance.json"])

    if File.exists?(json_path) do
      do_prepare(json_path, instance_id, opts, root)
    else
      {:error, {:no_instance_json, json_path}}
    end
  end

  defp do_prepare(json_path, instance_id, opts, root) do
    raw = json_path |> File.read!() |> Jason.decode!()

    # Only instances that point fixture_base_path at the conventional
    # `repo/` subdirectory need cloning/dep-fetching. Synthetic fixtures
    # point at a hand-authored sibling tree and are either present on disk
    # or not — there's no preparation step for them.
    if Map.get(raw, "fixture_base_path") != "repo" do
      {:ok, :synthetic_fixture}
    else
      run_prepare_pipeline(raw, instance_id, opts, root)
    end
  end

  defp run_prepare_pipeline(raw, instance_id, opts, root) do
    repo_slug = Map.fetch!(raw, "repo")
    base_commit = Map.fetch!(raw, "base_commit")
    repo_dir = Path.join([root, instance_id, "repo"])
    force? = Keyword.get(opts, :force, false)
    validate? = Keyword.get(opts, :validate, true)
    cloner = Keyword.get(opts, :cloner, &default_cloner/3)
    deps_fetcher = Keyword.get(opts, :deps_fetcher, &default_deps_fetcher/1)
    warmer = Keyword.get(opts, :warmer, &default_warmer/1)

    cond do
      File.dir?(repo_dir) and not force? ->
        if validate?, do: validate(instance_id), else: {:ok, :already_prepared}

      true ->
        with :ok <- maybe_rm_repo(repo_dir, force?),
             :ok <- cloner.(repo_url(repo_slug), repo_dir, base_commit),
             :ok <- write_toolchain(raw, repo_dir),
             :ok <- deps_fetcher.(repo_dir),
             :ok <- warmer.(repo_dir) do
          if validate?, do: validate(instance_id), else: {:ok, :prepared}
        end
    end
  end

  defp maybe_rm_repo(_dir, false), do: :ok

  defp maybe_rm_repo(dir, true) do
    File.rm_rf!(dir)
    :ok
  end

  defp default_cloner(url, dir, ref) do
    File.mkdir_p!(Path.dirname(dir))

    case System.cmd("git", ["clone", "--quiet", url, dir], stderr_to_stdout: true) do
      {_, 0} -> checkout(dir, ref)
      {out, code} -> {:error, {:clone_failed, code, out}}
    end
  end

  defp checkout(dir, ref) do
    case System.cmd("git", ["checkout", "--quiet", ref], cd: dir, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, code} -> {:error, {:checkout_failed, code, out}}
    end
  end

  defp write_toolchain(raw, repo_dir) do
    SwebenchElixir.Toolchain.write_tool_versions!(
      repo_dir,
      Map.get(raw, "elixir_version"),
      Map.get(raw, "otp_version")
    )
  end

  defp default_deps_fetcher(repo_dir) do
    env = SwebenchElixir.Toolchain.with_mise([])

    case System.cmd("mix", ["deps.get"], cd: repo_dir, stderr_to_stdout: true, env: env) do
      {_, 0} -> :ok
      {out, code} -> {:error, {:deps_get_failed, code, out}}
    end
  end

  # Best-effort warm of the dependency build so that later derive/grade runs —
  # which copy the repo to a throwaway tmp dir — don't pay a cold compile of the
  # whole dep tree (heavy for repos like Bandit that pull credo/ex_doc/dialyxir
  # into the test env). Compiling deps here once turns a multi-minute cold
  # `mix test` into ~25s. Never fatal: the grader recompiles with `--force`
  # anyway, so a warm miss only costs time, not correctness.
  defp default_warmer(repo_dir) do
    env = SwebenchElixir.Toolchain.with_mise([{"MIX_ENV", "test"}])
    _ = System.cmd("mix", ["deps.compile"], cd: repo_dir, stderr_to_stdout: true, env: env)
    :ok
  end

  @doc """
  Run both grader controls on an instance: applying the gold patch must
  resolve, and applying an empty patch must not. The fixture is considered
  valid only when both hold.

  Returns:

  - `{:ok, summary}` when the fixture is valid (both controls pass).
  - `{:error, {:validation_failed, summary}}` when either control fails.
    The summary carries both grades so the caller can render diagnostics.
  - `{:error, reason}` for setup errors (no instance.json, missing
    fixture repo, etc.) — the fixture didn't even get far enough to run.

  Callers must therefore distinguish "fixture is good" from "fixture is
  bad" purely by the outer `:ok`/`:error` tag, not by inspecting the
  summary fields. See `summary_to_validation/1`.
  """
  @spec validate(String.t()) :: {:ok, map()} | {:error, term()}
  def validate(instance_id) do
    json_path = Path.join(instance_dir(instance_id), "instance.json")

    if File.exists?(json_path) do
      do_validate(json_path, instance_id)
    else
      {:error, {:no_instance_json, json_path}}
    end
  end

  defp do_validate(json_path, instance_id) do
    instance = Instance.from_file(json_path)

    cond do
      is_nil(instance.fixture_base_path) ->
        {:error, {:no_fixture_base_path, instance_id}}

      not File.dir?(instance.fixture_base_path) ->
        {:error, {:fixture_repo_missing, instance.fixture_base_path}}

      true ->
        gold_grade =
          Grader.grade(instance, RunResult.new(%{model_patch: instance.gold_patch}))

        empty_grade =
          Grader.grade(instance, RunResult.new(%{model_patch: ""}))

        summary = %{
          instance_id: instance_id,
          gold_resolved: gold_grade.resolved,
          empty_resolved: empty_grade.resolved,
          gold_grade: gold_grade,
          empty_grade: empty_grade
        }

        summary_to_validation(summary)
    end
  end

  @doc """
  Pure helper: turn a control-summary into the outer `{:ok, _}` /
  `{:error, {:validation_failed, _}}` shape. Exposed so callers can
  reconstruct the decision from a saved summary without re-running the
  grader, and so tests can exercise the decision logic in isolation.
  """
  @spec summary_to_validation(map()) ::
          {:ok, map()} | {:error, {:validation_failed, map()}}
  def summary_to_validation(%{gold_resolved: true, empty_resolved: false} = summary) do
    {:ok, summary}
  end

  def summary_to_validation(%{} = summary) do
    {:error, {:validation_failed, summary}}
  end
end
