defmodule SwebenchElixir.HarvestTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.Harvest

  # A normalized PR map (the shape a fetcher returns), with sensible defaults
  # for a clean 2-file candidate. Override per test.
  defp pr(overrides \\ %{}) do
    Map.merge(
      %{
        repo: "elixir-plug/plug",
        number: 1218,
        title: "fix max_age nil crash",
        merged_at: "2024-06-01T00:00:00Z",
        additions: 9,
        deletions: 2,
        changed_files: 2,
        base_commit: "73092587",
        closing_issues: [%{number: 1217, title: "crash on nil max_age", body: "boom"}],
        files: ["lib/plug/conn.ex", "test/plug/conn_test.exs"],
        review_count: 1
      },
      overrides
    )
  end

  describe "classify/2 admission" do
    test "accepts a clean lib+test PR that closes an issue" do
      assert {:ok, c} = Harvest.classify(pr(), [])
      assert c.source_pr == 1218
      assert c.source_issue == 1217
      assert c.base_commit == "73092587"
      assert c.lib_files == ["lib/plug/conn.ex"]
      assert c.test_files == ["test/plug/conn_test.exs"]
    end

    test "splits files into lib/ and test/ and ignores doc noise" do
      assert {:ok, c} =
               Harvest.classify(
                 pr(%{files: ["lib/a.ex", "lib/b.ex", "test/a_test.exs", "CHANGELOG.md"]}),
                 []
               )

      assert c.lib_files == ["lib/a.ex", "lib/b.ex"]
      assert c.test_files == ["test/a_test.exs"]
    end
  end

  describe "classify/2 rejections" do
    test "no linked issue" do
      assert {:reject, :no_linked_issue} = Harvest.classify(pr(%{closing_issues: []}), [])
    end

    test "touches build files" do
      files = ["lib/a.ex", "test/a_test.exs", "mix.exs"]
      assert {:reject, :touches_build_files} = Harvest.classify(pr(%{files: files}), [])
    end

    test "no source change" do
      assert {:reject, :no_source_change} =
               Harvest.classify(pr(%{files: ["test/a_test.exs", "test/b_test.exs"]}), [])
    end

    test "no test change" do
      assert {:reject, :no_test_change} =
               Harvest.classify(pr(%{files: ["lib/a.ex", "lib/b.ex"]}), [])
    end

    test "too few files (below a raised min_files, with both lib and test present)" do
      assert {:reject, :too_few_files} =
               Harvest.classify(pr(%{files: ["lib/a.ex", "test/a_test.exs"]}), min_files: 3)
    end

    test "too many files" do
      files = ["lib/a.ex", "lib/b.ex", "lib/c.ex", "test/a_test.exs", "test/b_test.exs", "test/c_test.exs"]
      assert {:reject, :too_many_files} = Harvest.classify(pr(%{files: files}), max_files: 5)
    end

    test "missing base commit" do
      assert {:reject, :no_base_commit} = Harvest.classify(pr(%{base_commit: nil}), [])
    end

    test "pr already used" do
      assert {:reject, :pr_already_used} =
               Harvest.classify(pr(), used_prs: MapSet.new([1218]))
    end

    test "issue already used" do
      assert {:reject, :issue_already_used} =
               Harvest.classify(pr(), used_issues: MapSet.new([1217]))
    end

    test "merged before --since" do
      assert {:reject, :before_since} =
               Harvest.classify(pr(%{merged_at: "2020-01-01T00:00:00Z"}), since: "2023-01-01")
    end
  end

  describe "rank/2" do
    test "sorts candidates by score descending and collects rejections" do
      small = pr(%{number: 1, additions: 5, deletions: 1})
      big = pr(%{number: 2, additions: 150, deletions: 40})
      reject = pr(%{number: 3, closing_issues: []})

      {ranked, rejections} = Harvest.rank([big, small, reject], [])

      assert Enum.map(ranked, & &1.source_pr) == [1, 2]
      assert {3, :no_linked_issue} in rejections
    end
  end

  describe "score/4" do
    test "smaller diffs score higher than larger ones" do
      small = Harvest.score(pr(%{additions: 5, deletions: 1}), %{body: "x"}, ["lib/a.ex"], ["test/a.exs"])
      big = Harvest.score(pr(%{additions: 150, deletions: 30}), %{body: "x"}, ["lib/a.ex"], ["test/a.exs"])
      assert small > big
    end

    test "a reproducible-looking issue body adds to the score" do
      base = pr()
      with_repro = Harvest.score(base, %{body: "see ```elixir\nx\n```"}, ["lib/a.ex"], ["test/a.exs"])
      without = Harvest.score(base, %{body: "it crashes"}, ["lib/a.ex"], ["test/a.exs"])
      assert with_repro > without
    end

    test "is clamped to 0.0..1.0" do
      s = Harvest.score(pr(%{additions: 1, deletions: 0, review_count: 9}), %{body: "```"}, ["lib/a.ex"], ["test/a.exs"])
      assert s >= 0.0 and s <= 1.0
    end
  end

  describe "difficulty_guess/2" do
    test "easy for a tiny single-file fix" do
      assert "easy" = Harvest.difficulty_guess(pr(%{additions: 5, deletions: 3}), ["lib/a.ex"])
    end

    test "medium for a moderate multi-file fix" do
      assert "medium" =
               Harvest.difficulty_guess(pr(%{additions: 60, deletions: 10}), ["lib/a.ex", "lib/b.ex"])
    end

    test "hard for a large fix" do
      assert "hard" = Harvest.difficulty_guess(pr(%{additions: 300, deletions: 50}), ["lib/a.ex"])
    end
  end

  describe "normalize_node/2" do
    test "maps a GraphQL node, deriving base_commit from the merge commit's first parent" do
      node = %{
        "number" => 42,
        "title" => "t",
        "mergedAt" => "2024-01-01T00:00:00Z",
        "additions" => 3,
        "deletions" => 1,
        "changedFiles" => 2,
        "mergeCommit" => %{"parents" => %{"nodes" => [%{"oid" => "deadbeef"}]}},
        "closingIssuesReferences" => %{"nodes" => [%{"number" => 41, "title" => "i", "body" => "b"}]},
        "files" => %{"nodes" => [%{"path" => "lib/a.ex"}, %{"path" => "test/a.exs"}]},
        "reviews" => %{"totalCount" => 2}
      }

      n = Harvest.normalize_node(node, "owner/name")
      assert n.repo == "owner/name"
      assert n.number == 42
      assert n.base_commit == "deadbeef"
      assert n.files == ["lib/a.ex", "test/a.exs"]
      assert n.closing_issues == [%{number: 41, title: "i", body: "b"}]
      assert n.review_count == 2
    end

    test "tolerates a missing merge commit and empty collections" do
      n = Harvest.normalize_node(%{"number" => 1}, "o/n")
      assert n.base_commit == nil
      assert n.files == []
      assert n.closing_issues == []
      assert n.review_count == 0
    end
  end

  describe "used_refs/2" do
    @tag :tmp_dir
    test "collects source_pr and source_issue only for the matching repo", %{tmp_dir: root} do
      write_instance(root, "a", %{"repo" => "elixir-plug/plug", "source_pr" => 1, "source_issue" => 2})
      write_instance(root, "b", %{"repo" => "elixir-plug/plug", "source_pr" => 3, "source_issue" => nil})
      write_instance(root, "c", %{"repo" => "other/repo", "source_pr" => 99, "source_issue" => 98})

      {prs, issues} = Harvest.used_refs("elixir-plug/plug", root)

      assert MapSet.equal?(prs, MapSet.new([1, 3]))
      assert MapSet.equal?(issues, MapSet.new([2]))
    end
  end

  describe "run/2 with an injected fetcher" do
    @tag :tmp_dir
    test "dedups against the corpus, ranks, and applies the limit", %{tmp_dir: root} do
      write_instance(root, "used", %{"repo" => "elixir-plug/plug", "source_pr" => 1218, "source_issue" => 1217})

      fetcher = fn _repo, _opts ->
        [
          pr(%{number: 1218, closing_issues: [%{number: 1217, title: "t", body: "b"}]}),
          pr(%{number: 200, additions: 4, deletions: 1, closing_issues: [%{number: 199, title: "t", body: "b"}]}),
          pr(%{number: 300, additions: 120, deletions: 5, closing_issues: [%{number: 299, title: "t", body: "b"}]})
        ]
      end

      {ranked, rejections} =
        Harvest.run("elixir-plug/plug", fetcher: fetcher, instances_root: root, limit: 1)

      # 1218 is already used -> rejected; 200 outranks 300 (smaller diff); limit 1.
      assert Enum.map(ranked, & &1.source_pr) == [200]
      assert {1218, :pr_already_used} in rejections
    end
  end

  defp write_instance(root, id, map) do
    dir = Path.join(root, id)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "instance.json"), Jason.encode!(map))
  end
end
