defmodule SwebenchElixir.Harvest do
  @moduledoc """
  Stage A of the fixture pipeline: deterministically harvest candidate
  fixtures from a repo's merged PRs. See `fixture-harvesting-plan.md`.

  This module does the mechanical narrowing only — find merged PRs that close
  a real issue, touch a small number of `lib/` + `test/` files, aren't already
  used, and rank them. It applies **no judgment** about whether the issue or
  patch is "good"; that's the job of the `add-fixtures` skill (Stage B), which
  consumes this module's ranked output. Final admission is decided by
  `SwebenchElixir.Fixture.validate/1` (Stage C).

  The GitHub access boundary is a single injectable function (`:fetcher`) so
  the filtering and ranking logic can be unit-tested with no network.
  """

  @graphql """
  query($owner:String!, $name:String!, $endCursor:String) {
    repository(owner:$owner, name:$name) {
      pullRequests(states: MERGED, first: 50, after: $endCursor,
                   orderBy: {field: UPDATED_AT, direction: DESC}) {
        pageInfo { hasNextPage endCursor }
        nodes {
          number title mergedAt additions deletions changedFiles
          mergeCommit { parents(first: 1) { nodes { oid } } }
          closingIssuesReferences(first: 5) { nodes { number title body } }
          files(first: 100) { nodes { path } }
          reviews { totalCount }
        }
      }
    }
  }
  """

  @type candidate :: %{
          repo: String.t(),
          source_pr: pos_integer(),
          source_issue: pos_integer() | nil,
          issue_title: String.t() | nil,
          base_commit: String.t() | nil,
          lib_files: [String.t()],
          test_files: [String.t()],
          additions: non_neg_integer(),
          deletions: non_neg_integer(),
          score: float(),
          difficulty_guess: String.t()
        }

  @doc "True if the repo's tests need an external service the grader can't provision yet."
  @spec service_backed?(String.t()) :: boolean()
  def service_backed?(repo), do: SwebenchElixir.SourceRepos.service_backed?(repo)

  @doc """
  Harvest and rank candidates for `repo` (an `"owner/name"` slug).

  Options:
    * `:min_files` / `:max_files` — relevant (`lib/` + `test/`) file count bounds (default 2/5)
    * `:since` — ISO8601 date string; drop PRs merged before it
    * `:limit` — cap the ranked result count (default 50)
    * `:source_root` / `:test_root` — path prefixes (default `"lib/"` / `"test/"`)
    * `:fetcher` — `(repo, opts) -> [normalized_pr]`, defaults to `default_gh_fetcher/2`
    * `:instances_root` — where to read the used-set from (defaults to the fixtures root)

  Returns `{ranked_candidates, rejections}` where `rejections` is a list of
  `{pr_number, reason}` for diagnostics.
  """
  @spec run(String.t(), keyword()) :: {[candidate()], [{pos_integer(), atom()}]}
  def run(repo, opts \\ []) do
    fetcher = Keyword.get(opts, :fetcher, &default_gh_fetcher/2)
    {used_prs, used_issues} = used_refs(repo, opts[:instances_root])

    opts =
      opts
      |> Keyword.put(:used_prs, used_prs)
      |> Keyword.put(:used_issues, used_issues)

    {ranked, rejections} =
      repo
      |> fetcher.(opts)
      |> rank(opts)

    limit = Keyword.get(opts, :limit, 50)
    {Enum.take(ranked, limit), rejections}
  end

  @doc """
  Pure: classify and rank a list of normalized PR maps. Exposed for testing.
  Returns `{ranked_candidates, rejections}`.
  """
  @spec rank([map()], keyword()) :: {[candidate()], [{pos_integer(), atom()}]}
  def rank(prs, opts) do
    {kept, rejected} =
      Enum.reduce(prs, {[], []}, fn pr, {kept, rejected} ->
        case classify(pr, opts) do
          {:ok, candidate} -> {[candidate | kept], rejected}
          {:reject, reason} -> {kept, [{pr.number, reason} | rejected]}
        end
      end)

    ranked = Enum.sort_by(kept, & &1.score, :desc)
    {ranked, Enum.reverse(rejected)}
  end

  @doc """
  Pure: decide whether a single normalized PR is an admissible candidate.
  Returns `{:ok, candidate}` or `{:reject, reason}`.
  """
  @spec classify(map(), keyword()) :: {:ok, candidate()} | {:reject, atom()}
  def classify(pr, opts) do
    min = Keyword.get(opts, :min_files, 2)
    max = Keyword.get(opts, :max_files, 5)
    src = Keyword.get(opts, :source_root, "lib/")
    tst = Keyword.get(opts, :test_root, "test/")
    used_prs = Keyword.get(opts, :used_prs, MapSet.new())
    used_issues = Keyword.get(opts, :used_issues, MapSet.new())
    since = Keyword.get(opts, :since)

    lib_files = Enum.filter(pr.files, &String.starts_with?(&1, src))
    test_files = Enum.filter(pr.files, &String.starts_with?(&1, tst))
    relevant = length(lib_files) + length(test_files)
    issue = List.first(pr.closing_issues)

    cond do
      pr.closing_issues == [] -> {:reject, :no_linked_issue}
      since && pr.merged_at && pr.merged_at < since -> {:reject, :before_since}
      MapSet.member?(used_prs, pr.number) -> {:reject, :pr_already_used}
      issue && MapSet.member?(used_issues, issue.number) -> {:reject, :issue_already_used}
      Enum.any?(pr.files, &(&1 in ["mix.exs", "mix.lock"])) -> {:reject, :touches_build_files}
      lib_files == [] -> {:reject, :no_source_change}
      test_files == [] -> {:reject, :no_test_change}
      relevant < min -> {:reject, :too_few_files}
      relevant > max -> {:reject, :too_many_files}
      is_nil(pr.base_commit) -> {:reject, :no_base_commit}
      true -> {:ok, to_candidate(pr, issue, lib_files, test_files)}
    end
  end

  defp to_candidate(pr, issue, lib_files, test_files) do
    %{
      repo: pr.repo,
      source_pr: pr.number,
      source_issue: issue && issue.number,
      issue_title: issue && issue.title,
      base_commit: pr.base_commit,
      lib_files: lib_files,
      test_files: test_files,
      additions: pr.additions,
      deletions: pr.deletions,
      score: score(pr, issue, lib_files, test_files),
      difficulty_guess: difficulty_guess(pr, lib_files)
    }
  end

  @doc """
  Pure: a 0.0–1.0 fit score. Higher = more promising for the agent to look at
  first. Rewards small diffs, few files, a reproducible-looking issue body, and
  PRs that were actually reviewed. Never a hard filter — only an ordering.
  """
  @spec score(map(), map() | nil, [String.t()], [String.t()]) :: float()
  def score(pr, issue, lib_files, test_files) do
    loc = pr.additions + pr.deletions
    size = clamp(1.0 - loc / 200.0)
    files = clamp(1.0 - (length(lib_files) + length(test_files) - 2) / 4.0)
    repro = if issue && has_repro?(issue.body), do: 0.2, else: 0.0
    reviewed = if pr.review_count > 0, do: 0.1, else: 0.0

    (0.5 * size + 0.3 * files + repro + reviewed)
    |> clamp()
    |> Float.round(3)
  end

  @doc "Pure: §4.4 difficulty heuristic from diff size and source-file count."
  @spec difficulty_guess(map(), [String.t()]) :: String.t()
  def difficulty_guess(pr, lib_files) do
    loc = pr.additions + pr.deletions
    files = length(lib_files)

    cond do
      loc < 20 and files <= 1 -> "easy"
      loc <= 100 and files <= 3 -> "medium"
      true -> "hard"
    end
  end

  defp has_repro?(nil), do: false

  defp has_repro?(body) when is_binary(body) do
    String.contains?(body, "```") or body =~ ~r/reproduc/i or body =~ ~r/steps to/i
  end

  defp clamp(x), do: clamp(x, 0.0, 1.0)
  defp clamp(x, lo, hi), do: x |> max(lo) |> min(hi)

  @doc """
  Build the used-set of `source_pr` / `source_issue` numbers already claimed by
  fixtures for this `repo`, so a harvest never re-proposes them.
  """
  @spec used_refs(String.t(), Path.t() | nil) :: {MapSet.t(), MapSet.t()}
  def used_refs(repo, instances_root) do
    root = instances_root || SwebenchElixir.Fixture.fixtures_root()

    SwebenchElixir.Fixture.list_instances(root)
    |> Enum.reduce({MapSet.new(), MapSet.new()}, fn id, {prs, issues} = acc ->
      path = Path.join([root, id, "instance.json"])

      with true <- File.exists?(path),
           {:ok, raw} <- decode_file(path),
           ^repo <- raw["repo"] do
        {maybe_put(prs, raw["source_pr"]), maybe_put(issues, raw["source_issue"])}
      else
        _ -> acc
      end
    end)
  end

  defp decode_file(path) do
    with {:ok, bin} <- File.read(path), do: Jason.decode(bin)
  end

  defp maybe_put(set, nil), do: set
  defp maybe_put(set, n) when is_integer(n), do: MapSet.put(set, n)

  # --- GitHub access boundary (impure) -------------------------------------

  @doc """
  Default fetcher: query the GitHub GraphQL API via the `gh` CLI and return a
  list of normalized PR maps. Paginates until it has roughly `limit * 10` raw
  PRs (over-fetching so post-filter ranking has enough to choose from) or the
  repo is exhausted.
  """
  @spec default_gh_fetcher(String.t(), keyword()) :: [map()]
  def default_gh_fetcher(repo, opts) do
    [owner, name] = String.split(repo, "/", parts: 2)
    cap = Keyword.get(opts, :limit, 50) * 10
    fetch_pages(owner, name, repo, nil, [], cap)
  end

  defp fetch_pages(owner, name, repo, cursor, acc, cap) do
    {nodes, next} = gh_page(owner, name, cursor)
    acc = acc ++ Enum.map(nodes, &normalize_node(&1, repo))

    if next && length(acc) < cap do
      fetch_pages(owner, name, repo, next, acc, cap)
    else
      acc
    end
  end

  @graphql_one """
  query($owner:String!, $name:String!, $number:Int!) {
    repository(owner:$owner, name:$name) {
      pullRequest(number: $number) {
        number title mergedAt additions deletions changedFiles
        mergeCommit { parents(first: 1) { nodes { oid } } }
        closingIssuesReferences(first: 5) { nodes { number title body } }
        files(first: 100) { nodes { path } }
        reviews { totalCount }
      }
    }
  }
  """

  @doc """
  Fetch and normalize a single PR by number (used by `mix swebench.scaffold`).
  Raises if the `gh` call fails.
  """
  @spec fetch_pr(String.t(), pos_integer()) :: map()
  def fetch_pr(repo, number) do
    [owner, name] = String.split(repo, "/", parts: 2)

    args = [
      "api",
      "graphql",
      "-f",
      "query=#{@graphql_one}",
      "-F",
      "owner=#{owner}",
      "-F",
      "name=#{name}",
      "-F",
      "number=#{number}"
    ]

    case System.cmd("gh", args, stderr_to_stdout: true) do
      {out, 0} ->
        node = get_in(Jason.decode!(out), ["data", "repository", "pullRequest"])
        node && normalize_node(node, repo)

      {out, code} ->
        raise "gh api graphql failed (exit #{code}): #{out}"
    end
  end

  defp gh_page(owner, name, cursor) do
    args =
      ["api", "graphql", "-f", "query=#{@graphql}", "-F", "owner=#{owner}", "-F", "name=#{name}"]

    args = if cursor, do: args ++ ["-F", "endCursor=#{cursor}"], else: args

    case System.cmd("gh", args, stderr_to_stdout: true) do
      {out, 0} ->
        prs = get_in(Jason.decode!(out), ["data", "repository", "pullRequests"])
        page = prs["pageInfo"]
        next = if page["hasNextPage"], do: page["endCursor"]
        {prs["nodes"], next}

      {out, code} ->
        raise "gh api graphql failed (exit #{code}): #{out}"
    end
  end

  @doc "Pure: turn a raw GraphQL PR node into the internal normalized map."
  @spec normalize_node(map(), String.t()) :: map()
  def normalize_node(node, repo) do
    %{
      repo: repo,
      number: node["number"],
      title: node["title"],
      merged_at: node["mergedAt"],
      additions: node["additions"] || 0,
      deletions: node["deletions"] || 0,
      changed_files: node["changedFiles"] || 0,
      base_commit: first_oid(get_in(node, ["mergeCommit", "parents", "nodes"])),
      closing_issues:
        (get_in(node, ["closingIssuesReferences", "nodes"]) || [])
        |> Enum.map(&%{number: &1["number"], title: &1["title"], body: &1["body"]}),
      files: (get_in(node, ["files", "nodes"]) || []) |> Enum.map(& &1["path"]),
      review_count: get_in(node, ["reviews", "totalCount"]) || 0
    }
  end

  defp first_oid([%{"oid" => oid} | _]), do: oid
  defp first_oid(_), do: nil
end
