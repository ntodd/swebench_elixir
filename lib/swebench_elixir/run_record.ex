defmodule SwebenchElixir.RunRecord do
  @moduledoc """
  Persisted record for one (harness, model, instance) evaluation. Wraps the
  harness's `RunResult` plus the grader's `Grade` and identity metadata. See
  §8.5 of the project plan for the canonical JSON shape.
  """

  alias SwebenchElixir.{Grade, ModelConfig, RunResult}

  @enforce_keys [:run_id, :instance_id, :harness, :model, :result, :grade]
  defstruct [
    :run_id,
    :instance_id,
    :harness,
    :model,
    :result,
    :grade,
    :started_at,
    :finished_at,
    :error
  ]

  @type t :: %__MODULE__{
          run_id: String.t(),
          instance_id: String.t(),
          harness: String.t(),
          model: ModelConfig.t(),
          result: RunResult.t() | nil,
          grade: Grade.t() | nil,
          started_at: DateTime.t() | nil,
          finished_at: DateTime.t() | nil,
          error: term() | nil
        }

  @doc "Build a fresh run id (URL-safe base64, ~16 bytes of entropy)."
  @spec new_run_id() :: String.t()
  def new_run_id do
    :crypto.strong_rand_bytes(12) |> Base.url_encode64(padding: false)
  end

  @doc "Serialize a record to a JSON-compatible map."
  @spec to_json_map(t()) :: map()
  def to_json_map(%__MODULE__{} = record) do
    %{
      "run_id" => record.run_id,
      "instance_id" => record.instance_id,
      "harness" => record.harness,
      "model" => model_to_map(record.model),
      "result" => result_to_map(record.result),
      "grade" => grade_to_map(record.grade),
      "started_at" => iso8601(record.started_at),
      "finished_at" => iso8601(record.finished_at),
      "error" => error_to_string(record.error)
    }
  end

  defp model_to_map(nil), do: nil

  defp model_to_map(%ModelConfig{} = m) do
    %{
      "provider" => m.provider,
      "model_id" => m.model_id,
      "display_name" => m.display_name,
      "temperature" => m.temperature,
      "reasoning_effort" => m.reasoning_effort,
      "max_output_tokens" => m.max_output_tokens
    }
  end

  defp result_to_map(nil), do: nil

  defp result_to_map(%RunResult{} = r) do
    %{
      "model_patch" => r.model_patch,
      "trace_path" => r.trace_path,
      "wall_clock_seconds" => r.wall_clock_seconds,
      "iterations" => r.iterations,
      "tokens_input" => r.tokens_input,
      "tokens_output" => r.tokens_output,
      "cache_read_tokens" => r.cache_read_tokens,
      "cache_write_tokens" => r.cache_write_tokens,
      "api_cost_usd" => r.api_cost_usd,
      "stop_reason" => to_string_or_nil(r.stop_reason)
    }
  end

  defp grade_to_map(nil), do: nil

  defp grade_to_map(%Grade{} = g) do
    %{
      "resolved" => g.resolved,
      "checks" => stringify_keys(g.checks),
      "error" => error_to_string(g.error)
    }
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp iso8601(nil), do: nil
  defp iso8601(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(x), do: to_string(x)

  defp error_to_string(nil), do: nil
  defp error_to_string(term), do: inspect(term)
end
