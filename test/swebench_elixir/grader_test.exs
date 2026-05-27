defmodule SwebenchElixir.GraderTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.{Grader, RunResult}
  alias SwebenchElixir.TestSupport.SyntheticFixture

  setup do
    tmp = Path.join(System.tmp_dir!(), "swebench-grader-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    {:ok, SyntheticFixture.build(tmp)}
  end

  describe "grade/2" do
    test "gold patch is resolved", %{instance: instance, gold_patch: gold} do
      result = RunResult.new(%{model_patch: gold})
      grade = Grader.grade(instance, result)

      assert grade.resolved == true
      assert grade.checks.compile == true
      assert grade.checks.fail_to_pass == true
      assert grade.checks.pass_to_pass == true
    end

    test "empty patch is not resolved (FAIL_TO_PASS still fails)", %{instance: instance} do
      result = RunResult.new(%{model_patch: ""})
      grade = Grader.grade(instance, result)

      assert grade.resolved == false
      assert grade.checks.compile == true
      assert grade.checks.fail_to_pass == false
      assert grade.checks.pass_to_pass == true
    end

    test "garbage patch fails to apply", %{instance: instance} do
      result = RunResult.new(%{model_patch: "this is not a diff\nnope\n"})
      grade = Grader.grade(instance, result)

      assert grade.resolved == false
      assert grade.checks.patch_applies == false
    end

    test "regression patch breaks PASS_TO_PASS", %{instance: instance} do
      # Replace the working binary clause with one that returns nil, so the
      # existing "greets a name" test (PASS_TO_PASS) regresses.
      regression = """
      diff --git a/lib/demo.ex b/lib/demo.ex
      --- a/lib/demo.ex
      +++ b/lib/demo.ex
      @@ -1,3 +1,3 @@
       defmodule Demo do
      -  def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
      +  def greet(name) when is_binary(name), do: nil
       end
      """

      result = RunResult.new(%{model_patch: regression})
      grade = Grader.grade(instance, result)

      assert grade.resolved == false
      assert grade.checks.pass_to_pass == false
    end
  end
end
