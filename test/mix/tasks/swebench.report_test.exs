defmodule Mix.Tasks.Swebench.ReportTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Swebench.Report

  describe "parse_args/1" do
    test "defaults: results-root=results, format=text, no filters" do
      assert {results_root, opts, format} = Report.parse_args([])
      assert String.ends_with?(results_root, "results")
      assert format == :text
      assert opts[:instance] == []
      assert opts[:model] == []
    end

    test "--results-root overrides the default" do
      assert {"/tmp/x", _opts, _format} = Report.parse_args(["--results-root", "/tmp/x"])
    end

    test "collects multiple --instance and --model flags" do
      argv = ~w(--instance plug-001 --instance plug-002 --model anthropic/claude-sonnet-4-6)
      {_root, opts, _format} = Report.parse_args(argv)
      assert opts[:instance] == ["plug-001", "plug-002"]
      assert opts[:model] == ["anthropic/claude-sonnet-4-6"]
    end

    test "--format csv|text|json" do
      assert {_, _, :csv} = Report.parse_args(["--format", "csv"])
      assert {_, _, :text} = Report.parse_args(["--format", "text"])
      assert {_, _, :json} = Report.parse_args(["--format", "json"])
    end

    test "unknown --format raises" do
      assert_raise Mix.Error, ~r/unknown --format/, fn ->
        Report.parse_args(["--format", "bogus"])
      end
    end
  end
end
