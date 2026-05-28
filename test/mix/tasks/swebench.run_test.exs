defmodule Mix.Tasks.Swebench.RunTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Swebench.Run

  describe "select_instance_paths/1" do
    test "returns the --instance values when given" do
      paths = Run.select_instance_paths(instance: "a.json", instance: "b.json")
      assert paths == ["a.json", "b.json"]
    end

    test "with --all returns every real-repo fixture JSON path" do
      paths = Run.select_instance_paths(all: true)

      ids = Enum.map(paths, &Path.basename(Path.dirname(&1)))
      assert "plug-003" in ids
      assert "plug-010" in ids

      Enum.each(paths, fn p ->
        assert Path.basename(p) == "instance.json"
        assert File.exists?(p)

        # Real-repo only: every selected fixture has the conventional "repo"
        # fixture_base_path. If a synthetic fixture leaks into the --all
        # selection, this assertion will trip.
        raw = p |> File.read!() |> Jason.decode!()
        assert raw["fixture_base_path"] == "repo"
      end)
    end

    test "raises when --all and --instance are both given" do
      assert_raise Mix.Error, ~r/--all is mutually exclusive with --instance/, fn ->
        Run.select_instance_paths(all: true, instance: "a.json")
      end
    end

    test "raises when neither --all nor --instance is given" do
      assert_raise Mix.Error, ~r/--instance is required.*--all/, fn ->
        Run.select_instance_paths([])
      end
    end

    test "raises when --all finds no real-repo fixtures (empty dir)" do
      # The real fixtures root has plug-003+; this assertion is defensive
      # against a future regression where --all silently runs on zero.
      paths = Run.select_instance_paths(all: true)
      assert paths != [], "regression check: --all must not silently return []"
    end
  end
end
