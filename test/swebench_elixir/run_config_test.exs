defmodule SwebenchElixir.RunConfigTest do
  use ExUnit.Case, async: true

  alias SwebenchElixir.RunConfig

  test "new/1 enforces working directory" do
    cfg = RunConfig.new(%{workdir: "/tmp/abc"})
    assert cfg.workdir == "/tmp/abc"
    assert cfg.max_iterations > 0
    assert cfg.wall_clock_seconds > 0
    assert is_number(cfg.cost_cap_usd)
  end

  test "new/1 honors overrides" do
    cfg =
      RunConfig.new(%{
        workdir: "/tmp/x",
        max_iterations: 10,
        wall_clock_seconds: 60,
        cost_cap_usd: 1.0
      })

    assert cfg.max_iterations == 10
    assert cfg.wall_clock_seconds == 60
    assert cfg.cost_cap_usd == 1.0
  end
end
