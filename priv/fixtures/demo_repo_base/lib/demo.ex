defmodule Demo do
  @moduledoc "Tiny demo library used by the grader self-test."

  @doc """
  Greet a name. Bug: only the binary clause is present, so `greet(nil)`
  raises `FunctionClauseError`. The hidden test exposes this; the gold
  patch adds the nil clause.
  """
  def greet(name) when is_binary(name), do: "Hello, " <> name <> "!"
end
