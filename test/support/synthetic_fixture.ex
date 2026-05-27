defmodule SwebenchElixir.TestSupport.SyntheticFixture do
  @moduledoc """
  Materialize a tiny self-contained fixture in a tmp directory for tests.

  Replaces the on-disk `priv/fixtures/instances/demo-001/` fixture that used
  to live in this repo. We build the exact same shape — a one-file `Demo`
  module with a nil-clause bug, plus the matching gold + test patches — in
  the test's own tmp dir so the unit test suite never depends on a shared
  pristine fixture directory on disk.

  ## Usage

      tmp = Path.join(System.tmp_dir!(), "swebench-test-\#{...}")
      File.mkdir_p!(tmp)
      %{instance: instance, dir: dir, gold_patch: gold, test_patch: test} =
        SwebenchElixir.TestSupport.SyntheticFixture.build(tmp)

  `dir` is the absolute base path written into `instance.fixture_base_path`,
  so passing the returned `instance` straight to `Grader.grade/2`,
  `Pi.run/3`, etc. Just Works.
  """

  alias SwebenchElixir.Instance

  # Heredoc indents would corrupt the patches, so we keep them as bare strings.
  @gold_patch ~s"""
  diff --git a/lib/demo.ex b/lib/demo.ex
  --- a/lib/demo.ex
  +++ b/lib/demo.ex
  @@ -1,3 +1,4 @@
   defmodule Demo do
  +  def greet(nil), do: "Hello, stranger!"
     def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
   end
  """

  @test_patch ~s"""
  diff --git a/test/demo_test.exs b/test/demo_test.exs
  --- a/test/demo_test.exs
  +++ b/test/demo_test.exs
  @@ -4,4 +4,8 @@ defmodule DemoTest do
     test "greets a name" do
       assert Demo.greet("World") == "Hello, World!"
     end
  +
  +  test "greets a nil with default" do
  +    assert Demo.greet(nil) == "Hello, stranger!"
  +  end
   end
  """

  @doc """
  Build the fixture under `tmp_dir/base` and return a map with the loaded
  `Instance` struct plus the gold and test patch strings.
  """
  @spec build(Path.t(), keyword()) :: %{
          instance: Instance.t(),
          dir: Path.t(),
          gold_patch: String.t(),
          test_patch: String.t()
        }
  def build(tmp_dir, opts \\ []) do
    instance_id = Keyword.get(opts, :instance_id, "synth-001")
    dir = Path.join(tmp_dir, "base")

    write_files!(dir)

    instance =
      Instance.new(%{
        instance_id: instance_id,
        repo: "synth/demo",
        base_commit: "fixture",
        issue_title: "Demo.greet/1 raises on nil",
        issue_body: "greet(nil) should return \"Hello, stranger!\" but raises FunctionClauseError.",
        gold_patch: @gold_patch,
        test_patch: @test_patch,
        fail_to_pass: [
          %{file: "test/demo_test.exs", line: 8, name: "greets a nil with default"}
        ],
        pass_to_pass: [
          %{file: "test/demo_test.exs", line: 4, name: "greets a name"}
        ],
        otp_version: "28",
        elixir_version: "1.19.5",
        external_services: [],
        verification_status: "verified",
        difficulty: "easy",
        tags: ["synth", "test-fixture"],
        fixture_base_path: dir
      })

    %{instance: instance, dir: dir, gold_patch: @gold_patch, test_patch: @test_patch}
  end

  @doc "Just the gold patch string."
  def gold_patch, do: @gold_patch

  @doc "Just the test patch string."
  def test_patch, do: @test_patch

  defp write_files!(dir) do
    File.mkdir_p!(Path.join(dir, "lib"))
    File.mkdir_p!(Path.join(dir, "test"))

    File.write!(Path.join(dir, "mix.exs"), """
    defmodule Synth.MixProject do
      use Mix.Project
      def project, do: [app: :synth, version: "0.1.0", elixir: "~> 1.15"]
    end
    """)

    File.write!(Path.join(dir, "lib/demo.ex"), """
    defmodule Demo do
      def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
    end
    """)

    File.write!(Path.join(dir, "test/test_helper.exs"), "ExUnit.start()\n")

    File.write!(Path.join(dir, "test/demo_test.exs"), """
    defmodule DemoTest do
      use ExUnit.Case, async: true

      test "greets a name" do
        assert Demo.greet("World") == "Hello, World!"
      end
    end
    """)
  end
end
