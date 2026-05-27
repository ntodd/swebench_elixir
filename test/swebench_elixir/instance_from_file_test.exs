defmodule SwebenchElixir.InstanceFromFileTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.Instance

  @demo_instance Path.expand("../../priv/fixtures/instances/demo-001/instance.json", __DIR__)

  test "loads demo-001 fixture instance with patches inlined" do
    instance = Instance.from_file(@demo_instance)
    assert instance.instance_id == "demo-001"
    assert instance.gold_patch =~ "diff --git a/lib/demo.ex"
    assert instance.test_patch =~ "diff --git a/test/demo_test.exs"
    assert instance.gold_patch =~ "Hello, stranger!"
    assert is_binary(instance.fixture_base_path)
    assert File.dir?(instance.fixture_base_path)
  end
end
