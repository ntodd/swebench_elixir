defmodule SwebenchElixir.Harness.PiRunner.System do
  @moduledoc """
  `PiRunner` backed by an OS `Port`. Pi is `--mode json`, so it emits an
  NDJSON event stream on stdout while running. We tee that stream to a
  trace file (`opts.trace_path`) as bytes arrive so callers can `tail -f`
  in real time. The full accumulated stdout is still returned in the
  result so the Pi adapter's trace parser keeps working unchanged.

  Pinned invocation: `npx --yes -p @earendil-works/pi-coding-agent@0.75.5 pi`.
  Override with `:swebench_elixir, :pi_invocation` if you install Pi
  differently (mise, asdf, npm -g, ...).
  """

  @behaviour SwebenchElixir.Harness.PiRunner

  @default_invocation [
    "npx",
    "--yes",
    "-p",
    "@earendil-works/pi-coding-agent@0.75.5",
    "pi"
  ]

  @poll_interval_ms 250

  @impl true
  def version do
    [cmd | rest] = invocation()

    case System.cmd(cmd, rest ++ ["--version"], stderr_to_stdout: true) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, code} -> {:error, {:nonzero_exit, code, out}}
    end
  rescue
    e in ErlangError -> {:error, e}
  end

  @impl true
  def run_session(args, prompt, opts) do
    %{cwd: cwd, env: env, timeout_ms: timeout_ms} = opts
    trace_path = Map.get(opts, :trace_path)

    [cmd | rest] = invocation()
    full_args = [cmd] ++ rest ++ args ++ [prompt]

    case System.find_executable("sh") do
      nil ->
        {:error, {:executable_not_found, "sh"}}

      shell ->
        do_stream(shell, full_args, cwd, env, timeout_ms, trace_path)
    end
  rescue
    e in ErlangError -> {:error, e}
  end

  # Erlang's Port keeps the child's stdin connected to BEAM as a pipe that
  # never gets EOF. Pi (and other Node CLIs) block on a startup `stdin.read`
  # in that configuration, never emitting their session header. We spawn
  # through `sh -c '... < /dev/null'` so the child's stdin is /dev/null and
  # gives EOF immediately. Diagnostic: probing default-Port pi vs Port-pi
  # </dev/null showed 0-bytes-after-30s vs session header in 1s.
  defp do_stream(shell, argv, cwd, env, timeout_ms, trace_path) do
    trace_fd = open_trace_raw(trace_path)

    shell_cmd = "exec " <> Enum.map_join(argv, " ", &shell_escape/1) <> " < /dev/null"

    port =
      Port.open(
        {:spawn_executable, shell},
        [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          {:args, ["-c", shell_cmd]},
          {:cd, to_charlist(cwd)},
          {:env, env_for_port(env)}
        ]
      )

    deadline_ms = System.monotonic_time(:millisecond) + timeout_ms

    try do
      collect(port, trace_fd, [], deadline_ms, trace_path)
    after
      if trace_fd, do: :file.close(trace_fd)
    end
  end

  @doc false
  def shell_escape(s) when is_binary(s) do
    # POSIX shell single-quote escaping: wrap in single quotes; any embedded
    # single quote becomes `'\''` (close, escape, reopen).
    "'" <> String.replace(s, "'", "'\\''") <> "'"
  end

  defp collect(port, trace_fd, chunks, deadline_ms, trace_path) do
    now = System.monotonic_time(:millisecond)
    remaining = max(deadline_ms - now, 0)

    receive do
      {^port, {:data, chunk}} ->
        # Raw mode write: this is a direct OS write, no io-server buffering.
        # If BEAM is killed before the run finishes, what's on disk is exactly
        # what Pi has emitted so far — `tail -f` Just Works.
        if trace_fd, do: :file.write(trace_fd, chunk)
        collect(port, trace_fd, [chunk | chunks], deadline_ms, trace_path)

      {^port, {:exit_status, code}} ->
        {:ok,
         %{
           stdout: chunks |> Enum.reverse() |> IO.iodata_to_binary(),
           stderr: "",
           exit_code: code,
           trace_path: trace_path
         }}
    after
      min(remaining, @poll_interval_ms) ->
        if remaining == 0 do
          kill_port(port)

          {:ok,
           %{
             stdout: chunks |> Enum.reverse() |> IO.iodata_to_binary(),
             stderr: "",
             exit_code: -1,
             trace_path: trace_path,
             timed_out: true
           }}
        else
          collect(port, trace_fd, chunks, deadline_ms, trace_path)
        end
    end
  end

  defp kill_port(port) do
    # :erlang.port_info/1 returns nil if the port is already closed.
    case Port.info(port, :os_pid) do
      {:os_pid, os_pid} ->
        _ = System.cmd("kill", ["-TERM", Integer.to_string(os_pid)], stderr_to_stdout: true)
        # Give it a moment to exit gracefully, then SIGKILL.
        Process.sleep(500)
        _ = System.cmd("kill", ["-KILL", Integer.to_string(os_pid)], stderr_to_stdout: true)

      _ ->
        :ok
    end

    try do
      Port.close(port)
    rescue
      _ -> :ok
    end
  end

  defp open_trace_raw(nil), do: nil

  defp open_trace_raw(path) do
    File.mkdir_p!(Path.dirname(path))
    # `:raw` returns an Erlang file handle (not an io-server PID). Writes go
    # directly to the OS via the file driver — no io-server-side buffering.
    # Each `:file.write/2` is a syscall.
    {:ok, fd} = :file.open(path, [:write, :binary, :raw])
    fd
  end

  defp env_for_port(env) do
    env
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
    |> Enum.map(fn {k, v} -> {to_charlist(k), to_charlist(v)} end)
  end

  defp invocation do
    Application.get_env(:swebench_elixir, :pi_invocation, @default_invocation)
  end
end
