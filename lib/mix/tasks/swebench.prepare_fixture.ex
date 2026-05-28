defmodule Mix.Tasks.Swebench.PrepareFixture do
  @shortdoc "Clone + fetch deps for a real-repo fixture and validate it"

  @moduledoc """
  Prepare one or more real-repo fixtures so the `:real_repo`-tagged tests
  can run. For each instance, this task:

  1. Reads `priv/fixtures/instances/<id>/instance.json` to find the
     upstream `repo` slug and `base_commit` SHA.
  2. Clones the repo into `priv/fixtures/instances/<id>/repo/` if not
     already present (or always with `--force`).
  3. Checks out `base_commit`.
  4. Runs `mix deps.get` inside the cloned repo.
  5. Validates the fixture by running both grader controls (gold should
     resolve, empty should not). Skip with `--no-validate`.

  The `repo/` directory is gitignored — it's reproducible by re-running
  this task on any machine with git, Mix, and outbound network access.

  ## Usage

      mix swebench.prepare_fixture <instance-id> [--force] [--no-validate]
      mix swebench.prepare_fixture --all [--force] [--no-validate]

  ## Examples

      # First-time prep of the Plug fixture
      mix swebench.prepare_fixture plug-003

      # Re-prep from scratch
      mix swebench.prepare_fixture plug-003 --force

      # Hydrate every instance in the fixtures directory
      mix swebench.prepare_fixture --all
  """

  use Mix.Task

  alias SwebenchElixir.Fixture

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")

    case parse_args(argv) do
      {:all, [], opts} ->
        ids = Fixture.list_instances()
        run_each(ids, opts)

      {:instances, ids, opts} ->
        run_each(ids, opts)
    end
  end

  @doc false
  @spec parse_args([String.t()]) ::
          {:instances, [String.t()], keyword()} | {:all, [], keyword()}
  def parse_args(argv) do
    {flags, positional, _} =
      OptionParser.parse(argv,
        strict: [all: :boolean, force: :boolean, validate: :boolean]
      )

    opts = [
      force: Keyword.get(flags, :force, false),
      validate: Keyword.get(flags, :validate, true)
    ]

    cond do
      flags[:all] && positional == [] ->
        {:all, [], opts}

      flags[:all] ->
        Mix.raise("--all does not take positional arguments, got: #{inspect(positional)}")

      positional == [] ->
        Mix.raise("expected an instance id or --all; usage: mix swebench.prepare_fixture <id>")

      true ->
        {:instances, positional, opts}
    end
  end

  defp run_each(ids, opts) do
    failures =
      Enum.reduce(ids, [], fn id, acc ->
        Mix.shell().info(">>> preparing #{id}")

        case Fixture.prepare(id, opts) do
          {:ok, :synthetic_fixture} ->
            Mix.shell().info("    synthetic fixture, nothing to clone")
            acc

          {:ok, :already_prepared} ->
            Mix.shell().info("    already prepared, skipping (use --force to re-clone)")
            acc

          {:ok, :prepared} ->
            Mix.shell().info("    prepared (validation skipped)")
            acc

          {:ok, %{} = _summary} ->
            Mix.shell().info("    OK  gold resolves, empty does not")
            acc

          {:error, {:validation_failed, summary}} ->
            Mix.shell().error(
              "    FAIL  gold_resolved=#{summary.gold_resolved} " <>
                "empty_resolved=#{summary.empty_resolved}"
            )

            [{id, {:validation_failed, summary}} | acc]

          {:error, reason} ->
            Mix.shell().error("    ERROR  #{inspect(reason)}")
            [{id, reason} | acc]
        end
      end)

    if failures != [] do
      Mix.shell().error("\n#{length(failures)} instance(s) failed:")
      Enum.each(failures, fn {id, why} -> Mix.shell().error("  - #{id}: #{inspect(why)}") end)
      exit({:shutdown, 1})
    end
  end
end
