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
end
