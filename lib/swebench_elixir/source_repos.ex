defmodule SwebenchElixir.SourceRepos do
  @moduledoc """
  Per-repo configuration for fixture harvesting: the OTP/Elixir versions a
  fixture from that repo should pin, any external services its tests need, and
  the source/test path roots.

  Backed by `priv/source_repos.json`. Seeded from §4.2 of the project plan.
  Repos with non-empty `services` are not gradable yet (the grader doesn't
  provision external services), so harvesting them is allowed but flagged.
  """

  @defaults %{source_root: "lib/", test_root: "test/"}

  @type entry :: %{
          otp: String.t(),
          elixir: String.t(),
          services: [String.t()],
          source_root: String.t(),
          test_root: String.t()
        }

  @doc "Path to the shipped registry JSON."
  @spec registry_path() :: Path.t()
  def registry_path do
    Application.app_dir(:swebench_elixir, ["priv", "source_repos.json"])
  end

  @doc "Load the shipped registry as a raw `%{slug => attrs}` map."
  @spec load() :: map()
  def load do
    registry_path() |> File.read!() |> Jason.decode!()
  end

  @doc """
  Look up a repo's config. Returns a normalized `entry` map with path-root
  defaults filled in, or `nil` if the repo isn't registered. Pass a `registry`
  map to override the shipped one (used in tests).
  """
  @spec get(String.t(), map() | nil) :: entry() | nil
  def get(repo, registry \\ nil) do
    registry = registry || load()

    case Map.get(registry, repo) do
      nil ->
        nil

      attrs ->
        Map.merge(@defaults, %{
          otp: attrs["otp"],
          elixir: attrs["elixir"],
          services: attrs["services"] || []
        })
    end
  end

  @doc "True if the repo declares external services the grader can't provision yet."
  @spec service_backed?(String.t(), map() | nil) :: boolean()
  def service_backed?(repo, registry \\ nil) do
    case get(repo, registry) do
      %{services: [_ | _]} -> true
      _ -> false
    end
  end
end
