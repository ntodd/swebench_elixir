defmodule SwebenchElixir.ReportTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.Report

  setup do
    tmp = Path.join(System.tmp_dir!(), "swebench-report-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    {:ok, tmp: tmp}
  end

  defp write_record(root, attrs) do
    run_id = attrs["run_id"]
    dir = Path.join(root, run_id)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "record.json"), Jason.encode!(attrs))
  end

  defp base_record(overrides) do
    Map.merge(
      %{
        "run_id" => "r-#{System.unique_integer([:positive])}",
        "instance_id" => "plug-001",
        "harness" => "pi-coding-agent@0.75.5",
        "model" => %{"provider" => "anthropic", "model_id" => "claude-sonnet-4-6"},
        "result" => %{
          "iterations" => 6,
          "tokens_input" => 40_000,
          "tokens_output" => 2000,
          "cache_read_tokens" => 30_000,
          "cache_write_tokens" => 5_000,
          "api_cost_usd" => 0.10,
          "wall_clock_seconds" => 50.0,
          "stop_reason" => "ok"
        },
        "grade" => %{"resolved" => true, "checks" => %{}},
        "started_at" => "2026-05-27T01:00:00Z",
        "finished_at" => "2026-05-27T01:00:50Z",
        "error" => nil
      },
      Map.new(overrides, fn {k, v} -> {to_string(k), v} end)
    )
  end

  describe "load_records/1" do
    test "loads every record.json under the root", %{tmp: tmp} do
      write_record(tmp, base_record(run_id: "r-1"))
      write_record(tmp, base_record(run_id: "r-2", instance_id: "plug-002"))

      records = Report.load_records(tmp)
      assert length(records) == 2
      ids = records |> Enum.map(& &1["instance_id"]) |> Enum.sort()
      assert ids == ["plug-001", "plug-002"]
    end

    test "ignores sweep manifest files", %{tmp: tmp} do
      File.write!(Path.join(tmp, "sweep-abc.json"), Jason.encode!(%{sweep_id: "abc"}))
      write_record(tmp, base_record(run_id: "r-1"))

      records = Report.load_records(tmp)
      assert length(records) == 1
    end

    test "returns [] for missing/empty root", %{tmp: tmp} do
      assert Report.load_records(Path.join(tmp, "doesnt-exist")) == []
    end
  end

  describe "filter/2" do
    setup %{tmp: tmp} do
      records = [
        base_record(run_id: "r-1", instance_id: "plug-001"),
        base_record(
          run_id: "r-2",
          instance_id: "plug-002",
          model: %{"provider" => "openai", "model_id" => "gpt-5.5"}
        ),
        base_record(run_id: "r-3", instance_id: "plug-003")
      ]

      {:ok, records: records, tmp: tmp}
    end

    test "by instance_id (single)", %{records: r} do
      assert [%{"instance_id" => "plug-002"}] = Report.filter(r, instance: ["plug-002"])
    end

    test "by instance_id (multiple)", %{records: r} do
      filtered = Report.filter(r, instance: ["plug-001", "plug-003"])
      assert length(filtered) == 2
    end

    test "by model_id", %{records: r} do
      filtered = Report.filter(r, model: ["gpt-5.5"])
      assert length(filtered) == 1
      assert hd(filtered)["model"]["model_id"] == "gpt-5.5"
    end

    test "model accepts provider/model-id form", %{records: r} do
      filtered = Report.filter(r, model: ["openai/gpt-5.5"])
      assert length(filtered) == 1
    end

    test "no filter passes everything through", %{records: r} do
      assert Report.filter(r, []) == r
    end
  end

  describe "summarize/1" do
    test "computes resolved_rate, total cost, total tokens, total iterations" do
      records = [
        base_record(run_id: "a", grade: %{"resolved" => true, "checks" => %{}}),
        base_record(run_id: "b", grade: %{"resolved" => false, "checks" => %{}}),
        base_record(run_id: "c", grade: %{"resolved" => true, "checks" => %{}})
      ]

      summary = Report.summarize(records)
      assert summary.total_runs == 3
      assert summary.resolved == 2
      assert summary.errored == 0
      assert_in_delta summary.resolved_rate, 2 / 3, 1.0e-6
      assert_in_delta summary.total_cost_usd, 0.30, 1.0e-6
      assert summary.total_tokens_input == 120_000
      assert summary.total_tokens_output == 6_000
      assert summary.total_iterations == 18
    end

    test "counts errored records" do
      records = [
        base_record(run_id: "a", grade: %{"resolved" => true, "checks" => %{}}),
        base_record(run_id: "b", error: "boom", grade: nil, result: nil)
      ]

      summary = Report.summarize(records)
      assert summary.errored == 1
      assert summary.resolved == 1
    end
  end

  describe "to_text/2" do
    test "renders a per-record table with headline summary" do
      records = [
        base_record(
          run_id: "a",
          instance_id: "plug-001",
          grade: %{"resolved" => true, "checks" => %{}}
        ),
        base_record(
          run_id: "b",
          instance_id: "plug-002",
          model: %{"provider" => "openai", "model_id" => "gpt-5.5"},
          grade: %{"resolved" => false, "checks" => %{}}
        )
      ]

      out = Report.to_text(records)
      assert out =~ "plug-001"
      assert out =~ "claude-sonnet-4-6"
      assert out =~ "gpt-5.5"
      assert out =~ "RESOLVED"
      assert out =~ "FAILED"
      # Headline summary line should mention resolved_rate
      assert out =~ "resolved_rate"
    end
  end

  describe "to_csv/1" do
    test "emits a CSV header and one row per record" do
      records = [
        base_record(run_id: "a", instance_id: "plug-001"),
        base_record(run_id: "b", instance_id: "plug-002")
      ]

      csv = Report.to_csv(records)
      lines = String.split(csv, "\n", trim: true)
      assert length(lines) == 3

      header = hd(lines)
      assert header =~ "instance_id"
      assert header =~ "tokens_input"
      assert header =~ "api_cost_usd"
      assert header =~ "resolved"
    end
  end
end
