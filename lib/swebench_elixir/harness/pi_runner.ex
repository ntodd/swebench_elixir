defmodule SwebenchElixir.Harness.PiRunner do
  @moduledoc """
  Subprocess interface for the `pi-coding-agent` CLI. Defines a behaviour the
  Pi harness adapter calls into so tests can drop in a no-network substitute.

  Real implementation: `SwebenchElixir.Harness.PiRunner.System` shells out
  via `System.cmd`.

  Test implementation: `SwebenchElixir.Harness.PiRunner.Stub` (in
  test/support) lets tests script the worktree mutation and trace output
  the real Pi binary would have produced.
  """

  @type version_result :: {:ok, String.t()} | {:error, term()}

  @type run_opts :: %{
          required(:cwd) => Path.t(),
          required(:env) => [{String.t(), String.t() | nil}],
          required(:timeout_ms) => pos_integer(),
          optional(:trace_path) => Path.t()
        }

  @type run_result :: %{
          required(:stdout) => String.t(),
          required(:stderr) => String.t(),
          required(:exit_code) => integer(),
          optional(:trace_path) => Path.t() | nil,
          optional(:timed_out) => boolean()
        }

  @callback version() :: version_result()
  @callback run_session(args :: [String.t()], prompt :: String.t(), opts :: run_opts()) ::
              {:ok, run_result()} | {:error, term()}
end
