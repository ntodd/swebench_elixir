defmodule SwebenchElixir.Harness do
  @moduledoc """
  Behaviour for agent harnesses. An adapter takes an `Instance` plus a
  `ModelConfig` and returns a candidate patch wrapped in a `RunResult`.

  Grading is a separate stage; an adapter must never run hidden tests itself.
  See §5.6 of the project plan.
  """

  alias SwebenchElixir.{Instance, ModelConfig, RunConfig, RunResult}

  @doc """
  Run the agent harness against a single instance.

  Receives the instance, model config, and runtime config. Returns the
  agent's final patch as a unified diff plus telemetry. Must not run
  grading; grading is a separate stage.
  """
  @callback run(
              instance :: Instance.t(),
              model :: ModelConfig.t(),
              run_config :: RunConfig.t()
            ) :: {:ok, RunResult.t()} | {:error, term()}

  @doc "Stable identifier for the harness, including its pinned version."
  @callback identifier() :: String.t()

  @doc """
  Pre-flight check: confirm the harness binary is installed and credentials
  reach the configured provider. Called once before a sweep, not per instance.
  """
  @callback preflight(model :: ModelConfig.t()) :: :ok | {:error, term()}
end
