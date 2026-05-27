defmodule SwebenchElixir.StorageTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.{Grade, ModelConfig, RunResult, RunRecord, Storage}

  setup do
    tmp = Path.join(System.tmp_dir!(), "swebench-storage-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    {:ok, root: tmp}
  end

  test "save writes a JSON file under results/<run_id>", %{root: root} do
    record = %RunRecord{
      run_id: "run-abc",
      instance_id: "demo-001",
      harness: "fake@0.1.0",
      model: ModelConfig.new(%{provider: "fake", model_id: "fake-1"}),
      result: RunResult.new(%{model_patch: "diff", iterations: 2}),
      grade: %Grade{resolved: true},
      started_at: ~U[2026-05-26 12:00:00Z],
      finished_at: ~U[2026-05-26 12:00:05Z]
    }

    assert {:ok, path} = Storage.save(record, root)
    assert String.ends_with?(path, "run-abc/record.json")
    assert {:ok, loaded} = Storage.load(path)
    assert loaded["run_id"] == "run-abc"
    assert loaded["grade"]["resolved"] == true
  end

  test "save_manifest writes a sweep manifest", %{root: root} do
    manifest = %{
      "sweep_id" => "sweep-xyz",
      "harness" => "fake@0.1.0",
      "instances" => ["demo-001"],
      "models" => ["fake-1"]
    }

    assert {:ok, path} = Storage.save_manifest(manifest, root)
    assert String.ends_with?(path, "sweep-sweep-xyz.json")
    assert {:ok, %{"sweep_id" => "sweep-xyz"}} = Storage.load(path)
  end
end
