defmodule SwebenchElixir.PatchSplit do
  @moduledoc """
  Split a unified PR diff into a `gold.patch` (source changes) and a
  `test.patch` (test changes), routing per-file sections by path prefix.

  A SWE-bench instance keeps these apart so the grader can apply the hidden
  test patch independently of the candidate's fix. Anything outside the source
  and test roots (CHANGELOG, docs, config) is collected into `:other` and
  belongs in neither patch.

  This is the Elixir equivalent of the awk recipe in the README's "adding a
  fixture" section, used by `mix swebench.scaffold`.
  """

  @type sections :: %{gold: String.t(), test: String.t(), other: String.t()}

  @doc """
  Split `diff` into `%{gold: _, test: _, other: _}`.

  Options:
    * `:source_root` — path prefix routed to `:gold` (default `"lib/"`)
    * `:test_root` — path prefix routed to `:test` (default `"test/"`)
  """
  @spec split(String.t(), keyword()) :: sections()
  def split(diff, opts \\ []) when is_binary(diff) do
    src = Keyword.get(opts, :source_root, "lib/")
    tst = Keyword.get(opts, :test_root, "test/")

    diff
    |> file_sections()
    |> Enum.group_by(fn {path, _text} -> route(path, src, tst) end, fn {_path, text} -> text end)
    |> then(fn grouped ->
      %{
        gold: join(grouped[:gold]),
        test: join(grouped[:test]),
        other: join(grouped[:other])
      }
    end)
  end

  @doc "List every file path touched by `diff`, in order of appearance."
  @spec changed_paths(String.t()) :: [String.t()]
  def changed_paths(diff) when is_binary(diff) do
    diff |> file_sections() |> Enum.map(fn {path, _text} -> path end)
  end

  # Break the diff into {path, section_text} pairs, one per `diff --git` block.
  defp file_sections(diff) do
    diff
    |> String.split(~r/^(?=diff --git )/m, trim: true)
    |> Enum.map(fn section -> {section_path(section), section} end)
    |> Enum.reject(fn {path, _} -> is_nil(path) end)
  end

  defp section_path(section) do
    case Regex.run(~r{^diff --git a/(\S+) b/}m, section) do
      [_, path] -> path
      _ -> nil
    end
  end

  defp route(path, src, tst) do
    cond do
      String.starts_with?(path, src) -> :gold
      String.starts_with?(path, tst) -> :test
      true -> :other
    end
  end

  defp join(nil), do: ""

  defp join(sections) do
    sections
    |> Enum.map(&ensure_trailing_newline/1)
    |> Enum.join()
  end

  defp ensure_trailing_newline(text) do
    if String.ends_with?(text, "\n"), do: text, else: text <> "\n"
  end
end
