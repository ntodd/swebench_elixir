defmodule SwebenchElixir.RunConfig do
  @moduledoc """
  Per-evaluation runtime parameters: where the worktree lives, how long the
  agent may run, and the cost cap. These caps are enforced by the harness
  adapter, not by the orchestrator.
  """

  @enforce_keys [:workdir]
  defstruct [
    :workdir,
    :container_id,
    max_iterations: 50,
    wall_clock_seconds: 1_800,
    cost_cap_usd: 5.0
  ]

  @type t :: %__MODULE__{
          workdir: Path.t(),
          container_id: String.t() | nil,
          max_iterations: pos_integer(),
          wall_clock_seconds: pos_integer(),
          cost_cap_usd: float()
        }

  @spec new(map()) :: t()
  def new(attrs) when is_map(attrs) do
    struct!(__MODULE__, normalize(attrs))
  end

  defp normalize(attrs) do
    Map.new(attrs, fn
      {k, v} when is_binary(k) -> {safe_atom(k), v}
      {k, v} -> {k, v}
    end)
  end

  defp safe_atom(s) when is_binary(s) do
    String.to_existing_atom(s)
  rescue
    ArgumentError -> :__unknown__
  end
end
