defmodule Mix.Tasks.Swebench.PrepareFixtureTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Swebench.PrepareFixture

  describe "argv parsing" do
    test "raises when neither instance id nor --all is given" do
      assert_raise Mix.Error, ~r/instance id or --all/, fn ->
        PrepareFixture.parse_args([])
      end
    end

    test "accepts a single positional instance id" do
      assert {:instances, ["plug-001"], opts} = PrepareFixture.parse_args(["plug-001"])
      assert opts[:force] == false
      assert opts[:validate] == true
    end

    test "accepts --all" do
      assert {:all, [], _opts} = PrepareFixture.parse_args(["--all"])
    end

    test "passes through --force and --no-validate" do
      assert {:instances, ["plug-001"], opts} =
               PrepareFixture.parse_args(["plug-001", "--force", "--no-validate"])

      assert opts[:force] == true
      assert opts[:validate] == false
    end
  end
end
