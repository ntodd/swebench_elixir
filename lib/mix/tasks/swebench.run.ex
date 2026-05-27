defmodule Mix.Tasks.Swebench.Run do
  @shortdoc "Run a SWE-bench-Elixir sweep against one or more instances and models"

  @moduledoc """
  Run a sweep of `(instance, model)` pairs through the configured harness.

  ## Usage

      mix swebench.run (--instance PATH ...) | --all
                       --model provider/model-id [--model ...]
                       [--harness fake|pi]
                       [--concurrency N]
                       [--results-root DIR]
                       [--dry-run]

  `--instance` and `--all` are mutually exclusive. `--all` runs every
  real-repo fixture under `priv/fixtures/instances/` (instances whose
  `fixture_base_path` is the conventional `repo/` subdirectory).
  Synthetic fixtures like `demo-001` are excluded.

  ## Examples

      # Smoke test with the fake harness (no API keys needed)
      mix swebench.run \\
          --instance priv/fixtures/instances/demo-001/instance.json \\
          --model fake/fake-1 \\
          --harness fake

      # Real Pi run against Claude (requires ANTHROPIC_API_KEY in env)
      mix swebench.run \\
          --instance priv/fixtures/instances/demo-001/instance.json \\
          --model anthropic/claude-sonnet-4-6 \\
          --harness pi

      # Sweep every real-repo fixture in parallel (4 at a time)
      mix swebench.run --all \\
          --model anthropic/claude-sonnet-4-6 \\
          --harness pi \\
          --concurrency 4

  ## Operational prerequisites (Pi harness)

  - **Node 18+ and npm** on `PATH`. The Pi binary is fetched at runtime via
    `npx --yes -p @earendil-works/pi-coding-agent@0.75.5 pi`. The first run
    will spend ~30 seconds on the npm fetch; subsequent runs reuse the npx
    cache.
  - **Outbound network access** the first time, and continuously while
    Pi talks to the model API.
  - **The provider env var** for the model's provider — `ANTHROPIC_API_KEY`,
    `OPENAI_API_KEY`, `GEMINI_API_KEY`, `DEEPSEEK_API_KEY`,
    `OPENROUTER_API_KEY`, `XAI_API_KEY`, `MISTRAL_API_KEY`, or
    `GROQ_API_KEY`. Preflight will fail loudly if it is missing.
  - **The model identifier must be one Pi accepts.** See
    `npx pi --list-models` once authenticated.

  Pi version is pinned in `SwebenchElixir.Harness.Pi` — preflight refuses to
  proceed if `pi --version` doesn't match `0.75.5`. Bump deliberately, not
  silently, between benchmark releases.

  ## Provider/model string format

  `--model` is `<pi-provider>/<pi-model-id>`. Provider must be one of Pi's
  configured providers (see `docs/providers.md` in the Pi install).
  Examples: `anthropic/claude-sonnet-4-6`, `openai/gpt-5.5`,
  `openrouter/deepseek/deepseek-v4-pro`.

  ## Output

  One JSON record per `(instance, model)` lands at
  `<results-root>/<run_id>/record.json` (default `./results/`), plus a
  per-sweep manifest at `<results-root>/sweep-<sweep_id>.json`. See
  `SwebenchElixir.RunRecord.to_json_map/1` for the schema.
  """

  use Mix.Task

  alias SwebenchElixir.{Fixture, Instance, ModelConfig, Orchestrator}

  @harness_modules %{
    "fake" => SwebenchElixir.Harness.Fake,
    "pi" => SwebenchElixir.Harness.Pi
  }

  @impl Mix.Task
  def run(args) do
    {opts, _, _} =
      OptionParser.parse(args,
        strict: [
          instance: :keep,
          all: :boolean,
          model: :keep,
          harness: :string,
          concurrency: :integer,
          results_root: :string,
          dry_run: :boolean
        ]
      )

    instances = opts |> select_instance_paths() |> load_instances()
    models = opts |> Keyword.get_values(:model) |> parse_models()
    harness = parse_harness(opts[:harness] || "pi")

    if models == [] do
      Mix.raise("--model is required (one or more provider/model-id strings)")
    end

    Mix.Task.run("app.start")

    case harness.preflight(hd(models)) do
      :ok ->
        :ok

      {:error, reason} ->
        Mix.shell().error("preflight failed: #{inspect(reason)}")
        exit({:shutdown, 1})
    end

    if opts[:dry_run] do
      IO.puts("Dry run — would evaluate:")
      Enum.each(instances, fn i -> IO.puts("  instance #{i.instance_id}") end)
      Enum.each(models, fn m -> IO.puts("  model #{m.provider}/#{m.model_id}") end)
      :ok
    else
      sweep_opts =
        [harness: harness] ++
          maybe_concurrency(opts) ++
          maybe_results_root(opts) ++
          [on_record: &print_record/1]

      {:ok, records} = Orchestrator.run_sweep(instances, models, sweep_opts)
      print_summary(records)
    end
  end

  defp maybe_concurrency(opts) do
    case opts[:concurrency] do
      nil -> []
      n -> [concurrency: n]
    end
  end

  defp maybe_results_root(opts) do
    case opts[:results_root] do
      nil -> []
      dir -> [results_root: dir]
    end
  end

  defp load_instances(paths) do
    Enum.map(paths, &Instance.from_file/1)
  end

  @doc """
  Resolve the list of instance JSON paths from `opts`.

  Accepts one of:

  - `instance: PATH` (repeatable) — explicit paths.
  - `all: true` — every real-repo fixture under `priv/fixtures/instances/`
    (synthetic fixtures like demo-001 are excluded).

  Raises `Mix.Error` if both are given, or if neither resolves to a path.
  Exposed so the task's argument resolution is unit-testable without
  invoking the orchestrator.
  """
  @spec select_instance_paths(keyword()) :: [Path.t()]
  def select_instance_paths(opts) do
    explicit = Keyword.get_values(opts, :instance)
    all? = Keyword.get(opts, :all, false)

    cond do
      all? and explicit != [] ->
        Mix.raise("--all is mutually exclusive with --instance")

      all? ->
        paths = real_repo_fixture_paths()

        if paths == [] do
          Mix.raise("--all found no real-repo fixtures under #{Fixture.fixtures_root()}")
        end

        paths

      explicit == [] ->
        Mix.raise("--instance is required (one or more JSON paths), or pass --all")

      true ->
        explicit
    end
  end

  defp real_repo_fixture_paths do
    Fixture.list_instances()
    |> Enum.map(fn id -> Path.join([Fixture.fixtures_root(), id, "instance.json"]) end)
    |> Enum.filter(&File.exists?/1)
    |> Enum.filter(fn path ->
      # Only include real-repo fixtures (fixture_base_path == "repo" by convention).
      case File.read(path) do
        {:ok, raw} ->
          case Jason.decode(raw) do
            {:ok, %{"fixture_base_path" => "repo"}} -> true
            _ -> false
          end

        _ ->
          false
      end
    end)
  end

  defp parse_models(strings) do
    Enum.map(strings, fn s ->
      case String.split(s, "/", parts: 2) do
        [provider, model_id] ->
          ModelConfig.new(%{provider: provider, model_id: model_id})

        _ ->
          Mix.raise("--model must look like provider/model-id, got #{inspect(s)}")
      end
    end)
  end

  defp parse_harness(name) do
    case Map.fetch(@harness_modules, name) do
      {:ok, mod} ->
        mod

      :error ->
        Mix.raise(
          "unknown --harness #{inspect(name)}; expected one of: #{Enum.join(Map.keys(@harness_modules), ", ")}"
        )
    end
  end

  defp print_record(record) do
    status =
      cond do
        record.error != nil -> "ERROR"
        record.grade && record.grade.resolved -> "RESOLVED"
        true -> "FAILED"
      end

    IO.puts("[#{status}] #{record.instance_id} (#{record.model.model_id})")
  end

  defp print_summary(records) do
    total = length(records)
    resolved = Enum.count(records, fn r -> r.grade && r.grade.resolved end)
    errored = Enum.count(records, fn r -> r.error != nil end)

    IO.puts("")
    IO.puts("=== Sweep complete ===")
    IO.puts("Total runs:    #{total}")
    IO.puts("Resolved:      #{resolved}")
    IO.puts("Errored:       #{errored}")
    IO.puts("resolved_rate: #{if total > 0, do: Float.round(resolved / total, 3), else: 0.0}")
  end
end
