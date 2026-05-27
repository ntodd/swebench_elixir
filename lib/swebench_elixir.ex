defmodule SwebenchElixir do
  @moduledoc """
  SWE-bench-Elixir: a benchmark for evaluating LLM code generation on
  real Elixir/OTP software engineering tasks.

  See `swe-bench-elixir-plan.md` for the full project plan. Quick orientation:

  - `SwebenchElixir.Instance` — one benchmark task.
  - `SwebenchElixir.ModelConfig` / `SwebenchElixir.RunConfig` — what to run, how.
  - `SwebenchElixir.Harness` — behaviour each agent harness implements.
  - `SwebenchElixir.Harness.Fake` — in-memory test harness.
  - `SwebenchElixir.Harness.Pi` — Pi coding-agent adapter (production).
  - `SwebenchElixir.Grader` / `SwebenchElixir.Grade` — patch verdict.
  - `SwebenchElixir.RunResult` / `SwebenchElixir.RunRecord` — outputs.
  - `SwebenchElixir.Orchestrator` — drives sweeps over `(instance, model)` pairs.
  - `SwebenchElixir.Storage` — JSON-on-disk persistence.

  Run a sweep from the command line via `mix swebench.run` — see
  `Mix.Tasks.Swebench.Run` for usage.
  """

  @doc "Pinned benchmark schema version. Bump when the result-record shape changes."
  @spec schema_version() :: String.t()
  def schema_version, do: "0.1.0"
end
