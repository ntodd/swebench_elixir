defmodule SwebenchElixir.Harness.Fake do
  @moduledoc """
  In-memory test harness. Returns canned patches keyed by `{instance_id, model_id}`
  (or a global default per instance), or falls back to the instance's gold patch.
  Lets us drive the orchestrator, grader, and result store without spinning up
  Docker or hitting an API.

  Backed by a singleton `Agent` so registrations survive across modules in a
  single test process tree. Concurrent test runs share state — register fresh
  entries (or `clear/0`) at the start of each test, and prefer keying by
  `(instance_id, model_id)` when more than one model uses the same Fake.
  """

  @behaviour SwebenchElixir.Harness

  alias SwebenchElixir.RunResult

  @version "0.1.0"

  defp agent_name, do: __MODULE__

  defp ensure_started do
    # Start unlinked so the agent isn't torn down when an individual test
    # process exits. Using `Agent.start_link` here used to race: two test
    # modules running async: false in parallel could see :already_started
    # for a process that had just died with the previous test, then crash
    # on the subsequent Agent.update with `no process`. The agent is
    # effectively per-OS-process state, so an unlinked, name-registered
    # process is the right shape.
    case Agent.start(fn -> %{patches: %{}, errors: %{}} end, name: agent_name()) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  @impl true
  def identifier, do: "fake@#{@version}"

  @impl true
  def preflight(_model_config), do: :ok

  @impl true
  def run(instance, model_config, _run_config) do
    ensure_started()

    state = Agent.get(agent_name(), & &1)
    key = {instance.instance_id, model_config.model_id}
    instance_key = instance.instance_id

    cond do
      err = state.errors[key] || state.errors[instance_key] ->
        {:error, err}

      true ->
        patch = state.patches[key] || state.patches[instance_key] || instance.gold_patch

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

  @doc """
  Register a canned patch. `key` is either an `instance_id` string (matches any
  model on that instance) or a `{instance_id, model_id}` tuple (specific match).
  """
  @spec register(String.t() | {String.t(), String.t()}, String.t()) :: :ok
  def register(key, patch) when is_binary(patch) do
    ensure_started()
    Agent.update(agent_name(), fn s -> put_in(s.patches[key], patch) end)
    :ok
  end

  @doc "Register that a key should fail with the given reason."
  @spec register_error(String.t() | {String.t(), String.t()}, term()) :: :ok
  def register_error(key, reason) do
    ensure_started()
    Agent.update(agent_name(), fn s -> put_in(s.errors[key], reason) end)
    :ok
  end

  @doc "Reset all registrations."
  @spec clear() :: :ok
  def clear do
    ensure_started()
    Agent.update(agent_name(), fn _ -> %{patches: %{}, errors: %{}} end)
    :ok
  end
end
