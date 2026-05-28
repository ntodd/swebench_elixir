defmodule Mix.Tasks.Swebench.Harvest do
  @shortdoc "Find and rank candidate fixtures from a repo's merged PRs"

  @moduledoc """
  Stage A of the fixture pipeline (see `fixture-harvesting-plan.md`).

  Queries a repo's merged PRs via the `gh` CLI and emits a ranked queue of
  candidate fixtures: merged PRs that close a real upstream issue, touch a
  small number of `lib/` + `test/` files, don't touch build files, and aren't
  already used by an existing fixture. The output feeds the `add-fixtures`
  skill, which applies judgment and assembles + validates each instance.

  This task makes **no judgment** about whether a candidate is a good fixture,
  and it does not write any fixture or touch the corpus. It only reads GitHub
  and the existing `instance.json` files (to dedup).

  Requires an authenticated `gh` CLI (`gh auth status`).

  ## Usage

      mix swebench.harvest --repo elixir-plug/plug [options]

  ## Options

      --repo OWNER/NAME   (required) repo to harvest
      --limit N           cap ranked candidates (default 50)
      --min-files N       min relevant (lib/+test/) files (default 2)
      --max-files N       max relevant (lib/+test/) files (default 5)
      --since YYYY-MM-DD  drop PRs merged before this date
      --out PATH          write ranked candidates JSON here (default: stdout)

  ## Examples

      mix swebench.harvest --repo elixir-plug/plug --limit 20
      mix swebench.harvest --repo phoenixframework/phoenix --since 2023-01-01 --out tmp/candidates.json
  """

  use Mix.Task

  alias SwebenchElixir.Harvest

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")

    {repo, opts, out} = parse_args(argv)

    if Harvest.service_backed?(repo) do
      Mix.shell().info([
        IO.ANSI.yellow(),
        "note: #{repo} tests need an external service the grader can't provision yet — ",
        "candidates won't pass validation until that lands.",
        IO.ANSI.reset()
      ])
    end

    {ranked, rejections} = Harvest.run(repo, opts)

    write_output(ranked, out)
    report(repo, ranked, rejections, out)
  end

  @doc false
  @spec parse_args([String.t()]) :: {String.t(), keyword(), Path.t() | nil}
  def parse_args(argv) do
    {flags, _positional, _} =
      OptionParser.parse(argv,
        strict: [
          repo: :string,
          limit: :integer,
          min_files: :integer,
          max_files: :integer,
          since: :string,
          out: :string
        ]
      )

    repo = flags[:repo] || Mix.raise("--repo OWNER/NAME is required")

    unless repo =~ ~r"\A[^/]+/[^/]+\z" do
      Mix.raise("--repo must be in OWNER/NAME form, got: #{inspect(repo)}")
    end

    opts =
      [
        limit: Keyword.get(flags, :limit, 50),
        min_files: Keyword.get(flags, :min_files, 2),
        max_files: Keyword.get(flags, :max_files, 5)
      ]
      |> maybe_put(:since, flags[:since])

    {repo, opts, flags[:out]}
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp write_output(ranked, nil) do
    Mix.shell().info(Jason.encode!(ranked, pretty: true))
  end

  defp write_output(ranked, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Jason.encode!(ranked, pretty: true))
  end

  defp report(repo, ranked, rejections, out) do
    where = if out, do: " -> #{out}", else: ""
    Mix.shell().info("\n#{repo}: #{length(ranked)} candidate(s)#{where}")

    if rejections != [] do
      counts =
        rejections
        |> Enum.frequencies_by(fn {_pr, reason} -> reason end)
        |> Enum.sort_by(fn {_reason, n} -> -n end)

      Mix.shell().info("rejected #{length(rejections)}:")
      Enum.each(counts, fn {reason, n} -> Mix.shell().info("  #{n}  #{reason}") end)
    end
  end
end
