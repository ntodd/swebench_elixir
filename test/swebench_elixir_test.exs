defmodule SwebenchElixirTest do
  use ExUnit.Case
  doctest SwebenchElixir

  test "greets the world" do
    assert SwebenchElixir.hello() == :world
  end
end
