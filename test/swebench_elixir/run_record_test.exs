defmodule SwebenchElixir.RunRecordTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.{Grade, ModelConfig, RunResult, RunRecord}

  test "to_json_map produces a JSON-serializable map" do
    record = %RunRecord{
      run_id: "run-abc",
      instance_id: "demo-001",
      harness: "fake@0.1.0",
      model: ModelConfig.new(%{provider: "fake", model_id: "fake-1"}),
      result: RunResult.new(%{model_patch: "diff --git ...", iterations: 1}),
      grade: %Grade{resolved: true, checks: %{compile: true}},
      started_at: ~U[2026-05-26 12:00:00Z],
      finished_at: ~U[2026-05-26 12:00:05Z]
    }

    json = RunRecord.to_json_map(record)
    assert json["run_id"] == "run-abc"
    assert json["instance_id"] == "demo-001"
    assert json["harness"] == "fake@0.1.0"
    assert json["model"]["model_id"] == "fake-1"
    assert json["grade"]["resolved"] == true
    assert json["grade"]["checks"]["compile"] == true
    assert json["started_at"] =~ "2026-05-26"

    # Must be JSON-encodable.
    assert {:ok, _} = Jason.encode(json)
  end

  test "new_run_id is URL-safe" do
    id = RunRecord.new_run_id()
    assert is_binary(id)
    refute id =~ ~r/[\/\+=]/
  end

  test "to_json_map includes the cache token breakdown" do
    record = %RunRecord{
      run_id: "run-cache",
      instance_id: "demo-001",
      harness: "pi-coding-agent@0.75.5",
      model: ModelConfig.new(%{provider: "anthropic", model_id: "claude-sonnet-4-6"}),
      result:
        RunResult.new(%{
          model_patch: "",
          tokens_input: 12_000,
          tokens_output: 800,
          cache_read_tokens: 10_500,
          cache_write_tokens: 200,
          api_cost_usd: 0.0125
        }),
      grade: %Grade{resolved: true, checks: %{}},
      started_at: nil,
      finished_at: nil
    }

    json = RunRecord.to_json_map(record)
    assert json["result"]["tokens_input"] == 12_000
    assert json["result"]["tokens_output"] == 800
    assert json["result"]["cache_read_tokens"] == 10_500
    assert json["result"]["cache_write_tokens"] == 200
    assert json["result"]["api_cost_usd"] == 0.0125
  end
end
