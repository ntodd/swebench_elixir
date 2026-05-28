defmodule SwebenchElixir.Instance do
  @moduledoc """
  A single benchmark instance: a real Elixir bug fix the model is asked to reproduce.

  Backed by a JSON record on disk. See §4.3 of the project plan for the canonical
  shape. Construct via `new/1` (atom- or string-keyed map) or `from_json/1`.
  """

  alias __MODULE__

  @enforce_keys [
    :instance_id,
    :repo,
    :base_commit,
    :issue_title,
    :issue_body,
    :gold_patch,
    :test_patch,
    :fail_to_pass,
    :pass_to_pass,
    :otp_version,
    :elixir_version
  ]
  defstruct [
    :instance_id,
    :repo,
    :base_commit,
    :issue_title,
    :issue_body,
    :gold_patch,
    :test_patch,
    :fail_to_pass,
    :pass_to_pass,
    :otp_version,
    :elixir_version,
    hints_text: "",
    pass_to_pass_rationale: "",
    external_services: [],
    verification_status: "unverified",
    difficulty: "unknown",
    tags: [],
    # Optional path to the unpacked base-state worktree (host-side fixture path).
    # In production this is replaced by a Docker image; for v1 fixtures we keep
    # a static directory on disk.
    fixture_base_path: nil,
    # Upstream PR number on `repo` from which `gold_patch`, `test_patch`, and
    # `base_commit` were derived. Optional but strongly recommended for any
    # fixture sourced from a real merged PR — gives instant provenance and
    # lets reviewers cross-check the issue body against the actual GitHub
    # discussion.
    source_pr: nil,
    # Upstream issue number on `repo` that the fixture's `issue_title` /
    # `issue_body` were taken from. Fixtures must be backed by a real linked
    # issue (PRs without one are excluded), so this records that link and
    # lets reviewers verify the issue text against the actual GitHub issue.
    source_issue: nil
  ]

  @type test_locator :: %{file: String.t(), line: pos_integer(), name: String.t()}

  @type t :: %Instance{
          instance_id: String.t(),
          repo: String.t(),
          base_commit: String.t(),
          issue_title: String.t(),
          issue_body: String.t(),
          hints_text: String.t(),
          gold_patch: String.t(),
          test_patch: String.t(),
          fail_to_pass: [test_locator()],
          pass_to_pass: [test_locator()],
          pass_to_pass_rationale: String.t(),
          otp_version: String.t(),
          elixir_version: String.t(),
          external_services: [String.t()],
          verification_status: String.t(),
          difficulty: String.t(),
          tags: [String.t()],
          fixture_base_path: Path.t() | nil,
          source_pr: pos_integer() | nil,
          source_issue: pos_integer() | nil
        }

  @doc """
  Build an `Instance` from a map with either atom or string keys.
  """
  @spec new(map()) :: t()
  def new(attrs) when is_map(attrs) do
    attrs = atomize(attrs)

    fields = %{
      fail_to_pass: Enum.map(Map.fetch!(attrs, :fail_to_pass), &locator/1),
      pass_to_pass: Enum.map(Map.fetch!(attrs, :pass_to_pass), &locator/1)
    }

    filtered =
      attrs
      |> Map.merge(fields)
      |> Map.take(known_fields())

    struct!(Instance, filtered)
  end

  defp known_fields do
    __MODULE__.__info__(:struct)
    |> Enum.map(& &1.field)
  end

  @doc "Parse from a JSON string."
  @spec from_json(String.t()) :: t()
  def from_json(json) when is_binary(json) do
    json
    |> Jason.decode!()
    |> new()
  end

  @doc """
  Load an instance from a JSON file on disk.

  Resolves relative `gold_patch_path`, `test_patch_path`, and `fixture_base_path`
  fields against the JSON file's directory, then folds them back into the
  struct's inline fields. Inline `gold_patch` / `test_patch` strings in the
  JSON take precedence over `*_path` references.
  """
  @spec from_file(Path.t()) :: t()
  def from_file(path) do
    dir = Path.dirname(path)
    raw = path |> File.read!() |> Jason.decode!()

    raw =
      raw
      |> resolve_patch("gold_patch", "gold_patch_path", dir)
      |> resolve_patch("test_patch", "test_patch_path", dir)
      |> resolve_fixture_path(dir)

    new(raw)
  end

  defp resolve_patch(raw, inline_key, path_key, dir) do
    cond do
      is_binary(raw[inline_key]) and raw[inline_key] != "" ->
        raw

      is_binary(raw[path_key]) ->
        full = Path.expand(raw[path_key], dir)
        Map.put(raw, inline_key, File.read!(full))

      true ->
        raw
    end
  end

  defp resolve_fixture_path(raw, dir) do
    case raw["fixture_base_path"] do
      nil -> raw
      "" -> raw
      p when is_binary(p) -> Map.put(raw, "fixture_base_path", Path.expand(p, dir))
    end
  end

  defp atomize(%{} = m) do
    Map.new(m, fn
      {k, v} when is_binary(k) -> {safe_atom(k), v}
      {k, v} -> {k, v}
    end)
  end

  defp safe_atom(s) when is_binary(s) do
    String.to_existing_atom(s)
  rescue
    ArgumentError -> :__unknown__
  end

  defp locator(%{} = m) do
    a = atomize(m)
    %{file: Map.fetch!(a, :file), line: Map.fetch!(a, :line), name: Map.fetch!(a, :name)}
  end
end
