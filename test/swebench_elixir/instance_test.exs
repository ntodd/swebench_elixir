defmodule SwebenchElixir.InstanceTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.Instance

  @valid_attrs %{
    instance_id: "demo-001",
    repo: "demo/demo",
    base_commit: "deadbeef",
    issue_title: "x raises on empty list",
    issue_body: "x/1 raises FunctionClauseError on []",
    hints_text: "",
    gold_patch: "diff --git a/lib/x.ex ...\n",
    test_patch: "diff --git a/test/x_test.exs ...\n",
    fail_to_pass: [
      %{file: "test/x_test.exs", line: 12, name: "x handles empty list"}
    ],
    pass_to_pass: [
      %{file: "test/x_test.exs", line: 8, name: "x handles non-empty list"}
    ],
    pass_to_pass_rationale: "covers adjacent behavior",
    otp_version: "28",
    elixir_version: "1.19.5",
    external_services: [],
    verification_status: "verified",
    difficulty: "easy",
    tags: ["demo"]
  }

  test "new/1 builds a struct from a complete map" do
    instance = Instance.new(@valid_attrs)
    assert instance.instance_id == "demo-001"
    assert instance.repo == "demo/demo"
    assert instance.elixir_version == "1.19.5"
    assert length(instance.fail_to_pass) == 1
    assert hd(instance.fail_to_pass).name == "x handles empty list"
  end

  test "new/1 accepts string keys (parsed JSON shape)" do
    json_shape =
      @valid_attrs
      |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
      # nested map keys often stringy too
      |> Map.update!("fail_to_pass", fn list ->
        Enum.map(list, fn m -> Map.new(m, fn {k, v} -> {Atom.to_string(k), v} end) end)
      end)
      |> Map.update!("pass_to_pass", fn list ->
        Enum.map(list, fn m -> Map.new(m, fn {k, v} -> {Atom.to_string(k), v} end) end)
      end)

    instance = Instance.new(json_shape)
    assert instance.instance_id == "demo-001"
    assert hd(instance.fail_to_pass).name == "x handles empty list"
  end

  test "new/1 raises if required keys missing" do
    assert_raise KeyError, fn -> Instance.new(%{}) end

    assert_raise ArgumentError, fn ->
      Instance.new(%{fail_to_pass: [], pass_to_pass: []})
    end
  end

  test "from_json/1 reads an instance from JSON text" do
    json = Jason.encode!(@valid_attrs)
    instance = Instance.from_json(json)
    assert instance.instance_id == "demo-001"
  end

  describe "source_pr provenance field" do
    test "defaults to nil when not provided" do
      instance = Instance.new(@valid_attrs)
      assert instance.source_pr == nil
    end

    test "carries an integer PR number when provided" do
      instance = Instance.new(Map.put(@valid_attrs, :source_pr, 1298))
      assert instance.source_pr == 1298
    end

    test "round-trips through JSON" do
      attrs =
        @valid_attrs
        |> Map.put(:source_pr, 1298)
        |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
        |> Map.update!("fail_to_pass", fn list ->
          Enum.map(list, fn m -> Map.new(m, fn {k, v} -> {Atom.to_string(k), v} end) end)
        end)
        |> Map.update!("pass_to_pass", fn list ->
          Enum.map(list, fn m -> Map.new(m, fn {k, v} -> {Atom.to_string(k), v} end) end)
        end)

      instance = Instance.from_json(Jason.encode!(attrs))
      assert instance.source_pr == 1298
    end
  end

  describe "source_issue provenance field" do
    test "defaults to nil when not provided" do
      instance = Instance.new(@valid_attrs)
      assert instance.source_issue == nil
    end

    test "carries an integer issue number when provided" do
      instance = Instance.new(Map.put(@valid_attrs, :source_issue, 1217))
      assert instance.source_issue == 1217
    end

    test "round-trips through JSON" do
      attrs =
        @valid_attrs
        |> Map.put(:source_issue, 1217)
        |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
        |> Map.update!("fail_to_pass", fn list ->
          Enum.map(list, fn m -> Map.new(m, fn {k, v} -> {Atom.to_string(k), v} end) end)
        end)
        |> Map.update!("pass_to_pass", fn list ->
          Enum.map(list, fn m -> Map.new(m, fn {k, v} -> {Atom.to_string(k), v} end) end)
        end)

      instance = Instance.from_json(Jason.encode!(attrs))
      assert instance.source_issue == 1217
    end
  end
end
