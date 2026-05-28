defmodule SwebenchElixir.FixtureTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.Fixture

  describe "list_instances/1" do
    test "returns instance_ids found under the fixtures root" do
      ids = Fixture.list_instances(Path.expand("../../priv/fixtures/instances", __DIR__))
      assert "plug-003" in ids
      assert "plug-009" in ids
    end

    test "returns [] for a missing fixtures root" do
      assert Fixture.list_instances("/no/such/path") == []
    end
  end

  describe "instance_dir/1" do
    test "resolves to priv/fixtures/instances/<id>" do
      dir = Fixture.instance_dir("plug-003")
      assert String.ends_with?(dir, "priv/fixtures/instances/plug-003")
    end
  end

  describe "resolve_symlinks/1" do
    @tag :tmp_dir
    test "resolves a symlinked path component to its real location", %{tmp_dir: root} do
      real = Path.join(root, "real")
      File.mkdir_p!(Path.join(real, "sub"))
      link = Path.join(root, "link")
      :ok = File.ln_s(real, link)

      assert Fixture.resolve_symlinks(Path.join(link, "sub")) == Path.join(real, "sub")
    end

    @tag :tmp_dir
    test "leaves a symlink-free path unchanged", %{tmp_dir: root} do
      dir = Path.join(root, "plain")
      File.mkdir_p!(dir)
      assert Fixture.resolve_symlinks(dir) == dir
    end
  end

  describe "next_instance_id/2" do
    @tag :tmp_dir
    test "returns the next zero-padded id for a prefix", %{tmp_dir: root} do
      File.mkdir_p!(Path.join(root, "plug-003"))
      File.mkdir_p!(Path.join(root, "plug-009"))
      File.mkdir_p!(Path.join(root, "phoenix-001"))

      assert Fixture.next_instance_id("plug", root) == "plug-010"
      assert Fixture.next_instance_id("phoenix", root) == "phoenix-002"
    end

    @tag :tmp_dir
    test "starts at 001 for an unseen prefix", %{tmp_dir: root} do
      assert Fixture.next_instance_id("ecto", root) == "ecto-001"
    end
  end

  describe "validate/1" do
    @tag :real_repo
    test "returns :ok when gold resolves and empty does not (plug-003)" do
      assert {:ok, summary} = Fixture.validate("plug-003")
      assert summary.gold_resolved == true
      assert summary.empty_resolved == false
    end

    test "returns error when the instance does not exist" do
      assert {:error, {:no_instance_json, _}} = Fixture.validate("nope-not-real")
    end
  end

  describe "summary_to_validation/1" do
    test "ok when gold resolves and empty does not" do
      summary = %{
        instance_id: "x",
        gold_resolved: true,
        empty_resolved: false,
        gold_grade: nil,
        empty_grade: nil
      }

      assert {:ok, ^summary} = Fixture.summary_to_validation(summary)
    end

    test "error when gold does not resolve" do
      summary = %{
        instance_id: "x",
        gold_resolved: false,
        empty_resolved: false,
        gold_grade: nil,
        empty_grade: nil
      }

      assert {:error, {:validation_failed, ^summary}} = Fixture.summary_to_validation(summary)
    end

    test "error when empty resolves (test patch isn't exercising the bug)" do
      summary = %{
        instance_id: "x",
        gold_resolved: true,
        empty_resolved: true,
        gold_grade: nil,
        empty_grade: nil
      }

      assert {:error, {:validation_failed, ^summary}} = Fixture.summary_to_validation(summary)
    end
  end

  describe "repo_url/1" do
    test "derives a github.com URL from the repo field" do
      assert Fixture.repo_url("elixir-plug/plug") == "https://github.com/elixir-plug/plug.git"
    end

    test "passes through an already-qualified URL" do
      assert Fixture.repo_url("https://gitlab.example/foo/bar.git") ==
               "https://gitlab.example/foo/bar.git"

      assert Fixture.repo_url("git@github.com:foo/bar.git") == "git@github.com:foo/bar.git"
    end
  end

  describe "prepare/2" do
    test "returns :already_prepared when repo/ already exists and force is not set" do
      assert {:ok, :already_prepared} = Fixture.prepare("plug-003", validate: false)
    end

    test "returns error when the instance does not exist" do
      assert {:error, {:no_instance_json, _}} =
               Fixture.prepare("nope-not-real", validate: false)
    end

    @tag :tmp_dir
    test "returns :synthetic_fixture for instances whose fixture_base_path is not the repo/ convention",
         %{tmp_dir: tmp_dir} do
      # The :synthetic_fixture branch fires when an instance's
      # fixture_base_path is anything other than the conventional "repo".
      # We exercise it by writing a tiny synthetic instance.json into a
      # temp instance dir and pointing :fixtures_root at it.
      instance_dir = Path.join(tmp_dir, "synth-bench")
      File.mkdir_p!(Path.join(instance_dir, "elsewhere"))

      File.write!(Path.join(instance_dir, "instance.json"), """
      {
        "instance_id": "synth-bench",
        "repo": "synth/demo",
        "base_commit": "fixture",
        "issue_title": "x",
        "issue_body": "x",
        "gold_patch": "",
        "test_patch": "",
        "fail_to_pass": [],
        "pass_to_pass": [],
        "otp_version": "28",
        "elixir_version": "1.19",
        "fixture_base_path": "elsewhere"
      }
      """)

      assert {:ok, :synthetic_fixture} =
               Fixture.prepare("synth-bench", validate: false, fixtures_root: tmp_dir)
    end
  end
end
