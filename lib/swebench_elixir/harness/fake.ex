defmodule SwebenchElixir.Harness.Fake do
  @moduledoc """
  In-memory test harness. Returns canned patches keyed by `instance_id`,
  or falls back to the instance's gold patch. Lets us drive the orchestrator,
  grader, and result store without spinning up Docker or hitting an API.

  Backed by a singleton `Agent` so registrations survive across modules in a
  single test process tree. Tests in different files should not assume isolation;
  register fresh entries (or `clear/0`) at the start of each test.
  """

  @behaviour SwebenchElixir.Harness

  alias SwebenchElixir.RunResult

  @version "0.1.0"

  defp agent_name, do: __MODULE__

  defp ensure_started do
    case Agent.start_link(fn -> %{patches: %{}, errors: %{}} end, name: agent_name()) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  @impl true
  def identifier, do: "fake@#{@version}"

  @impl true
  def preflight(_model_config), do: :ok

  @impl true
  def run(instance, _model_config, _run_config) do
    ensure_started()

    state = Agent.get(agent_name(), & &1)

    cond do
      Map.has_key?(state.errors, instance.instance_id) ->
        {:error, Map.fetch!(state.errors, instance.instance_id)}

      true ->
        patch = Map.get(state.patches, instance.instance_id, instance.gold_patch)

        {:ok,
         RunResult.new(%{
           model_patch: patch,
           iterations: 1,
           wall_clock_seconds: 0.001,
           tokens_input: 0,
           tokens_output: 0,
           api_cost_usd: 0.0,
           stop_reason: :ok
         })}
    end
  end

  @doc "Register a canned patch for a given instance_id."
  def register(instance_id, patch) when is_binary(instance_id) and is_binary(patch) do
    ensure_started()
    Agent.update(agent_name(), fn s -> put_in(s.patches[instance_id], patch) end)
    :ok
  end

  @doc "Register that an instance should fail with the given reason."
  def register_error(instance_id, reason) when is_binary(instance_id) do
    ensure_started()
    Agent.update(agent_name(), fn s -> put_in(s.errors[instance_id], reason) end)
    :ok
  end

  @doc "Reset all registrations."
  def clear do
    ensure_started()
    Agent.update(agent_name(), fn _ -> %{patches: %{}, errors: %{}} end)
    :ok
  end
end
