defmodule SwebenchElixir.GraderTest do
  use ExUnit.Case, async: false

  alias SwebenchElixir.{Grader, Instance, RunResult}

  @demo_instance Path.expand("../../priv/fixtures/instances/demo-001/instance.json", __DIR__)

  setup do
    instance = Instance.from_file(@demo_instance)
    {:ok, instance: instance}
  end

  describe "grade/2" do
    test "gold patch is resolved", %{instance: instance} do
      result = RunResult.new(%{model_patch: instance.gold_patch})
      grade = Grader.grade(instance, result)

      assert grade.resolved == true
      assert grade.checks.compile == true
      assert grade.checks.fail_to_pass == true
      assert grade.checks.pass_to_pass == true
    end

    test "empty patch is not resolved (FAIL_TO_PASS test still fails)", %{instance: instance} do
      result = RunResult.new(%{model_patch: ""})
      grade = Grader.grade(instance, result)

      assert grade.resolved == false
      # Base compiles fine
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
      regression = """
      diff --git a/lib/demo.ex b/lib/demo.ex
      index 283e54c..0000000 100644
      --- a/lib/demo.ex
      +++ b/lib/demo.ex
      @@ -1,10 +1,5 @@
       defmodule Demo do
         @moduledoc "Tiny demo library used by the grader self-test."
      -
      -  @doc \"\"\"
      -  Greet a name. Bug: only the binary clause is present, so `greet(nil)`
      -  raises `FunctionClauseError`. The hidden test exposes this; the gold
      -  patch adds the nil clause.
      -  \"\"\"
      -  def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
      +  def greet(nil), do: nil
       end
      """

      result = RunResult.new(%{model_patch: regression})
      grade = Grader.grade(instance, result)

      assert grade.resolved == false
      assert grade.checks.pass_to_pass == false
    end
  end
end
