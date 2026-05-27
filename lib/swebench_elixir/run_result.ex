defmodule SwebenchElixir.RunResult do
  @moduledoc """
  Output of one harness run. Contains the candidate patch and per-run
  telemetry. Grading is a separate phase and produces a `Grade` struct.
  """

  @enforce_keys [:model_patch]
  defstruct [
    :model_patch,
    :trace_path,
    wall_clock_seconds: 0.0,
    iterations: 0,
    # `tokens_input` is the total input tokens across all API calls in the
    # run — INCLUDING tokens that read from or wrote to the prompt cache.
    # The breakdown is reported separately so cost-per-resolution comparisons
    # across models with/without prompt caching stay honest: cache_read tokens
    # bill at ~10% of base input price, cache_write tokens at ~125%.
    tokens_input: 0,
    tokens_output: 0,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
    api_cost_usd: 0.0,
    stop_reason: nil,
    raw_stdout: nil,
    raw_stderr: nil
  ]

  @type t :: %__MODULE__{
          model_patch: String.t(),
          trace_path: Path.t() | nil,
          wall_clock_seconds: float(),
          iterations: non_neg_integer(),
          tokens_input: non_neg_integer(),
          tokens_output: non_neg_integer(),
          cache_read_tokens: non_neg_integer(),
          cache_write_tokens: non_neg_integer(),
          api_cost_usd: float(),
          stop_reason: atom() | nil,
          raw_stdout: String.t() | nil,
          raw_stderr: String.t() | nil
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
