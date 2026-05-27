defmodule SwebenchElixir.RunResultTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.RunResult

  test "new/1 captures patch + telemetry" do
    result =
      RunResult.new(%{
        model_patch: "diff --git a/lib/x.ex ...",
        wall_clock_seconds: 12.5,
        iterations: 3,
        tokens_input: 1234,
        tokens_output: 567,
        api_cost_usd: 0.10
      })

    assert result.model_patch =~ "diff --git"
    assert result.iterations == 3
    assert result.api_cost_usd == 0.10
    assert is_nil(result.trace_path) or is_binary(result.trace_path)
  end

  test "new/1 defaults missing telemetry to zero" do
    result = RunResult.new(%{model_patch: ""})
    assert result.iterations == 0
    assert result.api_cost_usd == 0.0
    assert result.tokens_input == 0
    assert result.tokens_output == 0
  end
end
