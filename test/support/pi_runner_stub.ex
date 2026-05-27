defmodule SwebenchElixir.Harness.PiRunner.Stub do
  @moduledoc """
  In-process `PiRunner` stub for tests. Tests register a scripted response per
  `(provider, model)` pair (or globally) before invoking the Pi adapter.

  A scripted response can also include a `:mutate` function that receives the
  worktree path so the stub can simulate the file edits Pi would have made.
  """

  @behaviour SwebenchElixir.Harness.PiRunner

  use Agent

  def start_link(_opts \\ []) do
    Agent.start_link(fn -> default_state() end, name: __MODULE__)
  end

  defp default_state do
    %{
      version: {:ok, "0.75.5"},
      scripts: []
    }
  end

  defp ensure_started do
    case start_link() do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  @doc "Reset the stub state."
  def reset do
    ensure_started()
    Agent.update(__MODULE__, fn _ -> default_state() end)
  end

  @doc "Set what `version/0` returns."
  def set_version(value) do
    ensure_started()
    Agent.update(__MODULE__, fn s -> %{s | version: value} end)
  end

  @doc """
  Register a scripted response. The first script whose `match` returns true
  for the given `(args, prompt, opts)` triple is used and removed (FIFO).

  ## Options

  - `:match` - `(args, prompt, opts) -> boolean`, defaults to `fn _, _, _ -> true end`
  - `:mutate` - `(workdir) -> any`, run before the response is returned
  - `:stdout` - the stdout string to return (default: an empty agent_end trace)
  - `:stderr` - the stderr string (default `""`)
  - `:exit_code` - the exit code (default `0`)
  - `:return` - if set, returned directly (e.g. `{:error, :timeout}`)
  """
  def script(opts \\ []) do
    ensure_started()

    script = %{
      match: Keyword.get(opts, :match, fn _, _, _ -> true end),
      mutate: Keyword.get(opts, :mutate),
      stdout: Keyword.get(opts, :stdout, default_trace()),
      stderr: Keyword.get(opts, :stderr, ""),
      exit_code: Keyword.get(opts, :exit_code, 0),
      return: Keyword.get(opts, :return)
    }

    Agent.update(__MODULE__, fn s -> %{s | scripts: s.scripts ++ [script]} end)
    :ok
  end

  @impl true
  def version do
    ensure_started()
    Agent.get(__MODULE__, & &1.version)
  end

  @impl true
  def run_session(args, prompt, opts) do
    ensure_started()

    script = pop_matching_script(args, prompt, opts)

    case script do
      nil ->
        {:error, {:no_script, args, prompt, opts}}

      %{return: ret} when ret != nil ->
        ret

      %{mutate: mutate} = s ->
        if is_function(mutate, 1), do: mutate.(opts.cwd)

        # Honor trace_path so tests can verify the streaming-trace contract.
        trace_path = Map.get(opts, :trace_path)

        if trace_path do
          File.mkdir_p!(Path.dirname(trace_path))
          File.write!(trace_path, s.stdout)
        end

        {:ok,
         %{
           stdout: s.stdout,
           stderr: s.stderr,
           exit_code: s.exit_code,
           trace_path: trace_path
         }}
    end
  end

  defp pop_matching_script(args, prompt, opts) do
    Agent.get_and_update(__MODULE__, fn state ->
      case Enum.split_with(state.scripts, fn s -> s.match.(args, prompt, opts) end) do
        {[match | rest_matches], unmatched} ->
          new_scripts = rest_matches ++ unmatched
          {match, %{state | scripts: new_scripts}}

        {[], _all} ->
          {nil, state}
      end
    end)
  end

  defp default_trace do
    Jason.encode!(%{type: "session", version: 3, id: "stub", cwd: "/"}) <>
      "\n" <>
      Jason.encode!(%{type: "agent_start"}) <>
      "\n" <>
      Jason.encode!(%{type: "agent_end", messages: []}) <> "\n"
  end
end
