defmodule Mix.Tasks.Swebench.Scaffold do
  @shortdoc "Scaffold a draft fixture from a merged PR"

  @moduledoc """
  Stage B mechanics (see `fixture-harvesting-plan.md`): given a repo and a
  merged PR number, fetch the PR's metadata + linked issue, split the diff into
  `gold.patch` / `test.patch`, and write a **draft** `instance.json` under a
  fresh instance id.

  What it does NOT do: judge whether the candidate is a good fixture, fill in
  `fail_to_pass` / `pass_to_pass` (use `mix swebench.derive_tests` + judgment),
  or validate. The `verification_status` is left as `"draft"`.

  Requires an authenticated `gh` CLI and a registry entry for the repo in
  `priv/source_repos.json` (for the OTP/Elixir versions).

  ## Usage

      mix swebench.scaffold --repo OWNER/NAME --pr N [--id ID] [--difficulty D]

  ## Example

      mix swebench.scaffold --repo elixir-plug/plug --pr 1172
  """

  use Mix.Task

  alias SwebenchElixir.{Fixture, Harvest, PatchSplit, SourceRepos}

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")
    {repo, pr, id_override, difficulty} = parse_args(argv)

    cfg =
      SourceRepos.get(repo) ||
        Mix.raise("#{repo} is not in priv/source_repos.json — add it (otp/elixir/services) first")

    pr_data = Harvest.fetch_pr(repo, pr) || Mix.raise("PR ##{pr} not found on #{repo}")
    issue = List.first(pr_data.closing_issues)

    unless issue do
      Mix.raise("PR ##{pr} closes no linked issue — excluded by policy")
    end

    unless pr_data.base_commit do
      Mix.raise("PR ##{pr} has no resolvable base commit (merge commit parent)")
    end

    diff = pr_diff(repo, pr)
    %{gold: gold, test: test} = PatchSplit.split(diff, source_root: cfg.source_root, test_root: cfg.test_root)

    if gold == "" or test == "" do
      Mix.raise("PR ##{pr} does not change both #{cfg.source_root} and #{cfg.test_root}")
    end

    id = id_override || Fixture.next_instance_id(prefix(repo))
    dir = Fixture.instance_dir(id)

    if File.exists?(dir), do: Mix.raise("instance dir already exists: #{dir}")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "gold.patch"), gold)
    File.write!(Path.join(dir, "test.patch"), test)
    File.write!(Path.join(dir, "instance.json"), instance_json(id, repo, pr_data, issue, cfg, difficulty))

    Mix.shell().info("""

    scaffolded #{id}  (#{repo}#PR#{pr} -> issue ##{issue.number})
      #{Fixture.resolve_symlinks(dir)}
    next:
      mix swebench.prepare_fixture #{id}    # clone + deps
      mix swebench.derive_tests #{id}       # fill fail_to_pass
      # then pick pass_to_pass + rationale, set difficulty, and re-run prepare to validate
    """)
  end

  @doc false
  def parse_args(argv) do
    {flags, _, _} =
      OptionParser.parse(argv,
        strict: [repo: :string, pr: :integer, id: :string, difficulty: :string]
      )

    repo = flags[:repo] || Mix.raise("--repo OWNER/NAME is required")
    pr = flags[:pr] || Mix.raise("--pr N is required")
    {repo, pr, flags[:id], flags[:difficulty] || "unknown"}
  end

  defp prefix(repo), do: repo |> String.split("/") |> List.last()

  defp pr_diff(repo, pr) do
    case System.cmd("gh", ["pr", "diff", to_string(pr), "--repo", repo], stderr_to_stdout: true) do
      {out, 0} -> out
      {out, code} -> Mix.raise("gh pr diff failed (exit #{code}): #{out}")
    end
  end

  defp instance_json(id, repo, pr_data, issue, cfg, difficulty) do
    %{
      instance_id: id,
      repo: repo,
      base_commit: pr_data.base_commit,
      source_pr: pr_data.number,
      source_issue: issue.number,
      issue_title: issue.title,
      issue_body: issue.body || "",
      hints_text: "",
      gold_patch_path: "gold.patch",
      test_patch_path: "test.patch",
      fail_to_pass: [],
      pass_to_pass: [],
      pass_to_pass_rationale: "",
      otp_version: cfg.otp,
      elixir_version: cfg.elixir,
      external_services: cfg.services,
      verification_status: "draft",
      difficulty: difficulty,
      tags: [prefix(repo), "real-repo"],
      fixture_base_path: "repo"
    }
    |> Jason.encode!(pretty: true)
  end
end
