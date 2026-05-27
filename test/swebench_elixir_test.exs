defmodule SwebenchElixirTest do
  use ExUnit.Case

  test "exposes a schema version" do
    assert SwebenchElixir.schema_version() =~ ~r/^\d+\.\d+\.\d+$/
  end
end
