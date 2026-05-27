defmodule DemoTest do
  use ExUnit.Case, async: true

  test "greets a name" do
    assert Demo.greet("World") == "Hello, World!"
  end
end
