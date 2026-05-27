defmodule SwebenchElixir.OrchestratorTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.{ModelConfig, Orchestrator, Storage}
  alias SwebenchElixir.Harness.Fake
  alias SwebenchElixir.TestSupport.SyntheticFixture

  setup do
    Fake.clear()
    tmp = Path.join(System.tmp_dir!(), "swebench-orch-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)

    fixture = SyntheticFixture.build(tmp)
    results_root = Path.join(tmp, "results")
    File.mkdir_p!(results_root)

    {:ok, Map.put(fixture, :results_root, results_root)}
  end

  test "runs every (instance, model) pair through harness + grader + storage",
       %{instance: instance, results_root: results_root} do
    m1 = ModelConfig.new(%{provider: "fake", model_id: "fake-1"})
    m2 = ModelConfig.new(%{provider: "fake", model_id: "fake-2"})

    # m1: solves with the gold patch -> resolved
    Fake.register({instance.instance_id, m1.model_id}, instance.gold_patch)
    # m2: returns an empty patch -> not resolved (test_patch makes new failing test)
    Fake.register({instance.instance_id, m2.model_id}, "")

    assert {:ok, records} =
             Orchestrator.run_sweep([instance], [m1, m2],
               harness: Fake,
               concurrency: 2,
               results_root: results_root
             )

    assert length(records) == 2

    by_model = Map.new(records, fn r -> {r.model.model_id, r} end)
    assert by_model["fake-1"].grade.resolved == true
    assert by_model["fake-2"].grade.resolved == false

    # Records are persisted to disk.
    files = Path.wildcard(Path.join([results_root, "*", "record.json"]))
    assert length(files) == 2

    # And a sweep manifest exists.
    manifests = Path.wildcard(Path.join(results_root, "sweep-*.json"))
    assert length(manifests) == 1

    assert {:ok, manifest} = Storage.load(hd(manifests))
    assert manifest["harness"] =~ "fake@"
    assert manifest["instances"] == [instance.instance_id]
  end

  test "harness-level errors land in the record's error field",
       %{instance: instance, results_root: results_root} do
    m = ModelConfig.new(%{provider: "fake", model_id: "fake-err"})
    Fake.register_error({instance.instance_id, m.model_id}, :explosion)

    assert {:ok, [record]} =
             Orchestrator.run_sweep([instance], [m],
               harness: Fake,
               results_root: results_root
             )

    assert record.error == :explosion
    assert record.result == nil
    assert record.grade.resolved == false
  end

  test "on_record callback receives every record",
       %{instance: instance, results_root: results_root} do
    m = ModelConfig.new(%{provider: "fake", model_id: "fake-cb"})
    Fake.register({instance.instance_id, m.model_id}, instance.gold_patch)

    parent = self()

    {:ok, _records} =
      Orchestrator.run_sweep([instance], [m],
        harness: Fake,
        results_root: results_root,
        on_record: fn record -> send(parent, {:rec, record.run_id, record.grade.resolved}) end
      )

    assert_receive {:rec, _run_id, true}, 5_000
  end
end
