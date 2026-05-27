defmodule SwebenchElixir.ModelConfig do
  @moduledoc """
  Pinned model identifier plus sampling parameters. Recorded verbatim on every
  `RunResult` so a benchmark run is reproducible to the model alias level.
  """

  @enforce_keys [:provider, :model_id]
  defstruct [
    :provider,
    :model_id,
    :display_name,
    :reasoning_effort,
    :max_output_tokens,
    :api_base,
    temperature: 0.0,
    extra: %{}
  ]

  @type t :: %__MODULE__{
          provider: String.t(),
          model_id: String.t(),
          display_name: String.t() | nil,
          temperature: float(),
          reasoning_effort: String.t() | nil,
          max_output_tokens: pos_integer() | nil,
          api_base: String.t() | nil,
          extra: map()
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
