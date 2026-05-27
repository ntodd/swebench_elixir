defmodule SwebenchElixir.InstanceFromFileTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.Instance

  setup do
    tmp = Path.join(System.tmp_dir!(), "swebench-from-file-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    {:ok, tmp: tmp}
  end

  test "from_file inlines gold/test patches and resolves fixture_base_path", %{tmp: tmp} do
    fixture_dir = Path.join(tmp, "instances/synth-001")
    File.mkdir_p!(Path.join(fixture_dir, "base"))

    File.write!(Path.join(fixture_dir, "gold.patch"), "diff --git a/lib/x.ex b/lib/x.ex\n...\n")
    File.write!(Path.join(fixture_dir, "test.patch"), "diff --git a/test/x_test.exs ...\n")

    json = %{
      "instance_id" => "synth-001",
      "repo" => "synth/demo",
      "base_commit" => "fixture",
      "issue_title" => "x",
      "issue_body" => "x",
      "gold_patch_path" => "gold.patch",
      "test_patch_path" => "test.patch",
      "fail_to_pass" => [%{"file" => "test/x_test.exs", "line" => 4, "name" => "x"}],
      "pass_to_pass" => [],
      "otp_version" => "28",
      "elixir_version" => "1.19",
      "fixture_base_path" => "base"
    }

    json_path = Path.join(fixture_dir, "instance.json")
    File.write!(json_path, Jason.encode!(json))

    instance = Instance.from_file(json_path)
    assert instance.instance_id == "synth-001"
    assert instance.gold_patch =~ "diff --git a/lib/x.ex"
    assert instance.test_patch =~ "diff --git a/test/x_test.exs"
    assert is_binary(instance.fixture_base_path)
    assert File.dir?(instance.fixture_base_path)
    assert Path.basename(instance.fixture_base_path) == "base"
  end
end
