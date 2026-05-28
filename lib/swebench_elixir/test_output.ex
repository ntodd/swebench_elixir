defmodule SwebenchElixir.TestOutput do
  @moduledoc """
  Parse `mix test` console output into structured failure locators
  (`%{name, file, line}`), matching the shape of an instance's `fail_to_pass`
  / `pass_to_pass` entries.

  Used by `mix swebench.derive_tests` to discover the FAIL_TO_PASS set: run the
  touched test files with the hidden test patch applied (but without the fix),
  and every failing test becomes a candidate FAIL_TO_PASS locator.
  """

  # "  1) test some name (Some.Module)"  /  "  3) doctest Mod.fun/1 (1) (Some.Module)"
  @header ~r/^\s*\d+\)\s+(?:test|doctest)\s+(?<name>.+?)\s+\((?<mod>[^()]+)\)\s*$/
  # "     test/foo_test.exs:42"
  @location ~r/^\s+(?<file>\S+):(?<line>\d+)\s*$/

  @type locator :: %{name: String.t(), file: String.t(), line: pos_integer()}

  @doc """
  Extract failing-test locators from `mix test` output, in source order.
  """
  @spec failures(String.t()) :: [locator()]
  def failures(output) when is_binary(output) do
    output
    |> String.split("\n")
    |> Enum.reduce({[], nil}, &scan_line/2)
    |> elem(0)
    |> Enum.reverse()
  end

  @doc """
  The FAIL_TO_PASS set: locators that fail **without** the candidate fix but
  pass **with** it. Computed as the set difference of two failure lists keyed
  by `{file, line}`, preserving the order of `without_fix`.
  """
  @spec fail_to_pass([locator()], [locator()]) :: [locator()]
  def fail_to_pass(without_fix, with_fix) do
    still_failing = MapSet.new(with_fix, &{&1.file, &1.line})
    Enum.reject(without_fix, &MapSet.member?(still_failing, {&1.file, &1.line}))
  end

  # Waiting on a header: capture the test name.
  defp scan_line(line, {acc, nil}) do
    case Regex.named_captures(@header, line) do
      %{"name" => name} -> {acc, name}
      nil -> {acc, nil}
    end
  end

  # Have a pending name: the next location line completes the locator. Any other
  # line (stacktrace, blank, message) is skipped while we wait for it.
  defp scan_line(line, {acc, name}) do
    case Regex.named_captures(@location, line) do
      %{"file" => file, "line" => line_no} ->
        {[%{name: name, file: file, line: String.to_integer(line_no)} | acc], nil}

      nil ->
        {acc, name}
    end
  end
end
