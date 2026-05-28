defmodule SwebenchElixir.Harness.Pi do
  @moduledoc """
  `SwebenchElixir.Harness` adapter for the [Pi coding agent](https://github.com/earendil-works/pi-mono).

  ## Execution model

  Pi is invoked as a subprocess outside the evaluation container, with the
  repo worktree visible to it as a plain directory. For v1 fixtures we run
  fully host-side — the worktree is a temp dir copied from the instance's
  `fixture_base_path` and Pi's built-in `bash` tool executes against the host.

  For real Elixir repos (v1 production target, plan §8.2) the same Pi
  invocation gets composed with a host-side mount of the worktree into a
  per-evaluation Docker container plus a Pi extension that wraps the `bash`
  tool to `docker exec <eval-container>`. That extension lives outside this
  adapter — see the §5.6 Pi spike notes — and slots in via the
  `:pi_extensions` config without changing this module's contract.

  Either way, this adapter is **phase 1** of the two-phase agent/grading
  separation. The hidden test patch is never on disk in the worktree Pi
  sees; only `Grader.grade/2` materializes it, in a fresh worktree, after
  this adapter returns.

  ## Diff extraction

  The candidate patch is extracted by `git diff` against a stable ref
  (`refs/swebench/base`) that this adapter pins right after the base
  worktree is committed. Diffing against a ref (rather than `HEAD`) means
  the candidate patch is still captured even if the agent commits its own
  changes during the run. `git add -N` is run first so files Pi created
  (rather than edited) also show up in the diff. Build and dep directories
  are excluded so the diff stays focused on source changes.

  We deliberately do *not* trust patch output from Pi's trace; the
  filesystem state Pi leaves behind is the source of truth.

  ## Live introspection

  The Pi subprocess is spawned through a `Port`, and its `--mode json` event
  stream is tee'd to `<run_config.workdir>/trace.jsonl` as bytes arrive. The
  trace path is also recorded in `RunResult.trace_path` for the persisted
  `RunRecord`. Use `scripts/watch.sh` to follow an in-flight run in real time.
  Note: Pi is Node-based so its stdout to a pipe is block-buffered — events
  arrive in chunks, not strictly one-by-one.

  ## Testing

  All tests inject `SwebenchElixir.Harness.PiRunner.Stub` via the
  `:swebench_elixir, :pi_runner` config key, so no API keys or network
  access are required to exercise the adapter end-to-end.
  """

  @behaviour SwebenchElixir.Harness

  alias SwebenchElixir.{Instance, RunResult}

  @version "0.75.5"
  @json_event_split ~r/\n/

  @impl true
  def identifier, do: "pi-coding-agent@#{@version}"

  @impl true
  def preflight(model_config) do
    with :ok <- check_pi_version(),
         :ok <- check_provider_credentials(model_config) do
      :ok
    end
  end

  defp check_pi_version do
    case runner().version() do
      {:ok, v} ->
        if String.contains?(v, @version),
          do: :ok,
          else: {:error, {:pi_version_mismatch, expected: @version, got: v}}

      {:error, reason} ->
        {:error, {:pi_unavailable, reason}}
    end
  end

  defp check_provider_credentials(model_config) do
    case env_var_for_provider(model_config.provider) do
      nil ->
        # Unknown provider — defer to Pi's own auth resolution.
        :ok

      var ->
        case System.get_env(var) do
          nil -> {:error, {:missing_env_var, var, for_provider: model_config.provider}}
          "" -> {:error, {:missing_env_var, var, for_provider: model_config.provider}}
          _ -> :ok
        end
    end
  end

  @doc false
  @spec env_var_for_provider(String.t()) :: String.t() | nil
  def env_var_for_provider(provider) do
    case provider do
      "anthropic" -> "ANTHROPIC_API_KEY"
      "openai" -> "OPENAI_API_KEY"
      "google" -> "GEMINI_API_KEY"
      "deepseek" -> "DEEPSEEK_API_KEY"
      "openrouter" -> "OPENROUTER_API_KEY"
      "xai" -> "XAI_API_KEY"
      "mistral" -> "MISTRAL_API_KEY"
      "groq" -> "GROQ_API_KEY"
      _ -> nil
    end
  end

  @impl true
  def run(%Instance{} = instance, model_config, run_config) do
    started_at = monotonic_now_ms()

    with {:ok, workdir} <- setup_worktree(instance, run_config),
         trace_path = Path.join(run_config.workdir, "trace.jsonl"),
         {:ok, raw_result} <- invoke_pi(instance, model_config, run_config, workdir, trace_path),
         :ok <- ensure_pi_exited_cleanly(raw_result),
         {:ok, diff} <- compute_diff(workdir, raw_result) do
      finished_at = monotonic_now_ms()
      trace = parse_trace(raw_result.stdout)
      usage = summarize_usage(trace)

      {:ok,
       RunResult.new(%{
         model_patch: diff,
         trace_path: Map.get(raw_result, :trace_path, trace_path),
         wall_clock_seconds: (finished_at - started_at) / 1000,
         iterations: count_iterations(trace),
         tokens_input: usage.tokens_input,
         tokens_output: usage.tokens_output,
         cache_read_tokens: usage.cache_read_tokens,
         cache_write_tokens: usage.cache_write_tokens,
         api_cost_usd: usage.api_cost_usd,
         stop_reason: stop_reason_from(raw_result),
         raw_stdout: raw_result.stdout,
         raw_stderr: raw_result.stderr
       })}
    end
  end

  defp ensure_pi_exited_cleanly(%{exit_code: 0}), do: :ok

  defp ensure_pi_exited_cleanly(%{exit_code: code, stdout: stdout, stderr: stderr}) do
    {:error, {:pi_nonzero_exit, code, snippet(stdout), snippet(stderr)}}
  end

  # Keep error tails short so they don't dominate the persisted record.
  defp snippet(nil), do: nil
  defp snippet(""), do: nil

  defp snippet(s) when is_binary(s) do
    s |> String.split("\n") |> Enum.take(-20) |> Enum.join("\n")
  end

  # Directories that must never bleed from the fixture base into a fresh
  # worktree. These are *regenerable artifacts*: `.expert/` is Pi's own
  # LSP cache, `_build/` is mix's compile output, `.swebench-cache/` is the
  # grader's per-grade cache. They get rebuilt as needed; copying them just
  # risks staleness from a prior run.
  #
  # `deps/` is intentionally NOT excluded — for real-repo fixtures it's part
  # of the prepared base, vendored at `mix swebench.prepare_fixture` time so
  # Pi can run `mix test` inside the worktree without re-fetching from hex.
  # The grading-phase `git diff` still excludes `deps/` from the candidate
  # patch (see `compute_diff/2`).
  @worktree_excludes [".expert", "_build", ".swebench-cache"]

  defp setup_worktree(instance, run_config) do
    case instance.fixture_base_path do
      nil ->
        {:error, :no_fixture_base_path}

      base ->
        unless File.dir?(base) do
          throw({:bad_fixture_base, base})
        end

        workdir = Path.join(run_config.workdir, "pi-#{instance.instance_id}")
        File.mkdir_p!(workdir)
        copy_clean!(base, workdir)
        init_git!(workdir)
        {:ok, workdir}
    end
  end

  defp copy_clean!(src, dst) do
    src
    |> File.ls!()
    |> Enum.reject(&(&1 in @worktree_excludes))
    |> Enum.each(fn entry ->
      File.cp_r!(Path.join(src, entry), Path.join(dst, entry))
    end)
  end

  @base_ref "refs/swebench/base"

  # Two cases:
  #
  # 1. Synthetic fixture: the copied worktree is a plain directory with no
  #    .git/. We `git init`, commit everything as the base, then pin
  #    `refs/swebench/base` to that commit. Test suites use this shape via
  #    `SwebenchElixir.TestSupport.SyntheticFixture`.
  #
  # 2. Real-repo fixture (plug-003 etc): the copied worktree is already a
  #    clone at the pinned base SHA. `git init` is idempotent there, but
  #    `git add -A` then `git commit` would fail with "nothing to commit,
  #    working tree clean" — the working tree is already clean at the
  #    intended base. In that case we just pin `refs/swebench/base` to
  #    the existing HEAD and let Pi edit on top.
  defp init_git!(dir) do
    if File.dir?(Path.join(dir, ".git")) do
      pin_base_ref!(dir)
    else
      init_fresh_repo!(dir)
    end

    :ok
  end

  defp init_fresh_repo!(dir) do
    {_, 0} =
      System.cmd("git", ["init", "-q"], cd: dir, stderr_to_stdout: true, env: git_env())

    {_, 0} =
      System.cmd("git", ["config", "user.email", "pi@swebench.local"], cd: dir, env: git_env())

    {_, 0} = System.cmd("git", ["config", "user.name", "pi"], cd: dir, env: git_env())
    {_, 0} = System.cmd("git", ["add", "-A"], cd: dir, env: git_env())

    {_, 0} =
      System.cmd("git", ["commit", "-q", "-m", "base"],
        cd: dir,
        stderr_to_stdout: true,
        env: git_env()
      )

    pin_base_ref!(dir)
  end

  defp pin_base_ref!(dir) do
    {_, 0} =
      System.cmd("git", ["update-ref", @base_ref, "HEAD"],
        cd: dir,
        stderr_to_stdout: true,
        env: git_env()
      )
  end

  defp git_env do
    [
      {"PATH", System.get_env("PATH")},
      {"HOME", System.get_env("HOME") || "/tmp"},
      {"GIT_TERMINAL_PROMPT", "0"}
    ]
  end

  defp invoke_pi(instance, model_config, run_config, workdir, trace_path) do
    args = base_args(model_config)
    prompt = build_prompt(instance, workdir)

    env =
      (provider_env(model_config) ++
         [
           {"PATH", System.get_env("PATH")},
           {"HOME", System.get_env("HOME") || workdir},
           {"PI_OFFLINE", System.get_env("PI_OFFLINE")},
           # Best-effort flush hints for Node-based subprocesses. Pi is TypeScript
           # so its stdout is block-buffered when written to a pipe; these env vars
           # don't fix that fully, but disabling color reduces buffering artifacts.
           {"NO_COLOR", "1"},
           {"FORCE_COLOR", "0"}
         ])
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    opts = %{
      cwd: workdir,
      env: env,
      timeout_ms: run_config.wall_clock_seconds * 1000,
      trace_path: trace_path
    }

    runner().run_session(args, prompt, opts)
  end

  @doc """
  Build the Pi CLI arguments for a given model config.

  Discovery-disabling flags (`-nc`, `-ns`, `-ne`, `-np`) and `--no-session`
  are non-negotiable for benchmark fairness — they prevent local AGENTS.md,
  extensions, skills, prompt templates, and session reuse from leaking
  per-environment behaviour into the run (plan §5.4).
  """
  @spec base_args(SwebenchElixir.ModelConfig.t()) :: [String.t()]
  def base_args(model_config) do
    [
      "--provider",
      model_config.provider,
      "--model",
      model_config.model_id,
      "-p",
      "--no-session",
      "-nc",
      "-ns",
      "-ne",
      "-np",
      "--mode",
      "json"
    ]
  end

  @doc """
  Build the user-facing prompt the agent sees.

  Mirrors SWE-agent's `instance_template` (the canonical Princeton/SWE-bench
  agent prompt — `config/default.yaml` in github.com/SWE-agent/SWE-agent) so
  results stay comparable with published Verified numbers, with two
  intentional deviations:

    * Elixir-adapted: "python code repository" → "Elixir code repository",
      `python <filename.py>` reproducer step dropped in favor of `mix test`
      (Elixir has no single-file reproducer norm).
    * `<hints>` block appended when `instance.hints_text` is non-empty. The
      upstream SWE-bench dataset has a `hints_text` field but the official
      inference scripts do not include it; we use it sparingly to
      disambiguate API-surface choices the issue body leaves underspecified
      (see SWE-bench issue #133).
  """
  @spec build_prompt(SwebenchElixir.Instance.t(), Path.t()) :: String.t()
  def build_prompt(%Instance{} = instance, working_dir) when is_binary(working_dir) do
    """
    <uploaded_files>
    #{working_dir}
    </uploaded_files>
    I've uploaded an Elixir code repository in the directory #{working_dir}. Consider the following issue description:

    <pr_description>
    #{instance.issue_title}

    #{instance.issue_body}
    </pr_description>
    #{hints_section(instance)}
    Can you help me implement the necessary changes to the repository so that the requirements specified in the <pr_description> are met?
    I've already taken care of all changes to any of the test files described in the <pr_description>. This means you DON'T have to modify the testing logic or any of the tests in any way!
    Your task is to make the minimal changes to non-test files in the #{working_dir} directory to ensure the <pr_description> is satisfied.
    Follow these steps to resolve the issue:
    1. As a first step, it might be a good idea to find and read code relevant to the <pr_description>
    2. Edit the source code of the repo to resolve the issue
    3. Run `mix test` using the bash tool to confirm the fix and check that nothing has regressed
    4. Think about edgecases and make sure your fix handles them as well
    Your thinking should be thorough and so it's fine if it's very long.
    """
    |> String.trim()
  end

  defp hints_section(%Instance{hints_text: hints}) when is_binary(hints) do
    case String.trim(hints) do
      "" -> ""
      trimmed -> "\n<hints>\n" <> trimmed <> "\n</hints>\n"
    end
  end

  defp hints_section(_), do: ""

  @doc """
  Translate the model config's provider into the env-var pair Pi expects.
  Unknown providers fall back to no env injection — Pi will use its own auth
  resolution (auth.json, OAuth tokens, etc.).
  """
  @spec provider_env(SwebenchElixir.ModelConfig.t()) :: [{String.t(), String.t()}]
  def provider_env(model_config) do
    case model_config.provider do
      "anthropic" -> [{"ANTHROPIC_API_KEY", System.get_env("ANTHROPIC_API_KEY")}]
      "openai" -> [{"OPENAI_API_KEY", System.get_env("OPENAI_API_KEY")}]
      "google" -> [{"GEMINI_API_KEY", System.get_env("GEMINI_API_KEY")}]
      "deepseek" -> [{"DEEPSEEK_API_KEY", System.get_env("DEEPSEEK_API_KEY")}]
      "openrouter" -> [{"OPENROUTER_API_KEY", System.get_env("OPENROUTER_API_KEY")}]
      "xai" -> [{"XAI_API_KEY", System.get_env("XAI_API_KEY")}]
      "mistral" -> [{"MISTRAL_API_KEY", System.get_env("MISTRAL_API_KEY")}]
      "groq" -> [{"GROQ_API_KEY", System.get_env("GROQ_API_KEY")}]
      _ -> []
    end
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp compute_diff(workdir, _raw_result) do
    # Stage untracked files as "intent to add" so they show up in the diff,
    # then diff against the immutable base ref (not HEAD, in case the agent
    # committed). Exclude common build artifacts so the diff isn't enormous.
    {_, _} =
      System.cmd("git", ["add", "-N", "."],
        cd: workdir,
        stderr_to_stdout: true,
        env: git_env()
      )

    case System.cmd(
           "git",
           [
             "diff",
             "--no-color",
             @base_ref,
             "--",
             ".",
             ":(exclude)_build",
             ":(exclude)deps",
             ":(exclude).expert",
             ":(exclude).swebench-cache"
           ],
           cd: workdir,
           stderr_to_stdout: true,
           env: git_env()
         ) do
      {out, 0} -> {:ok, out}
      {out, code} -> {:error, {:git_diff_failed, code, out}}
    end
  end

  defp parse_trace(stdout) when is_binary(stdout) do
    stdout
    |> String.split(@json_event_split)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&safe_decode/1)
    |> Enum.reject(&is_nil/1)
  end

  defp safe_decode(line) do
    case Jason.decode(line) do
      {:ok, m} -> m
      _ -> nil
    end
  end

  defp count_iterations(events) do
    Enum.count(events, fn ev -> ev["type"] == "turn_end" end)
  end

  # Pi's `--mode json` emits one `message_end` event per completed API call,
  # each carrying the final `message.usage` for that call:
  #
  #     %{"input" => n, "output" => n, "cacheRead" => n,
  #       "cacheWrite" => n, "totalTokens" => n,
  #       "cost" => %{"total" => f, ...}}
  #
  # Sum across all `message_end` events to get the per-run totals.
  # `tokens_input` rolls up *all* input (uncached + cacheRead + cacheWrite)
  # so cost comparison stays honest; the cache breakdown is exposed
  # separately because cached tokens bill at very different rates than
  # uncached ones.
  defp summarize_usage(events) do
    Enum.reduce(
      events,
      %{
        tokens_input: 0,
        tokens_output: 0,
        cache_read_tokens: 0,
        cache_write_tokens: 0,
        api_cost_usd: 0.0
      },
      fn ev, acc ->
        case ev do
          %{"type" => "message_end", "message" => %{"usage" => usage}} when is_map(usage) ->
            add_usage(acc, usage)

          _ ->
            acc
        end
      end
    )
  end

  defp add_usage(acc, usage) do
    input = get_int(usage, "input")
    output = get_int(usage, "output")
    cache_read = get_int(usage, "cacheRead")
    cache_write = get_int(usage, "cacheWrite")
    cost = usage |> Map.get("cost", %{}) |> get_float("total")

    %{
      tokens_input: acc.tokens_input + input + cache_read + cache_write,
      tokens_output: acc.tokens_output + output,
      cache_read_tokens: acc.cache_read_tokens + cache_read,
      cache_write_tokens: acc.cache_write_tokens + cache_write,
      api_cost_usd: acc.api_cost_usd + cost
    }
  end

  defp get_int(map, key) do
    case Map.get(map, key) do
      n when is_integer(n) -> n
      _ -> 0
    end
  end

  defp get_float(map, key) do
    case Map.get(map, key) do
      n when is_float(n) -> n
      n when is_integer(n) -> n / 1.0
      _ -> 0.0
    end
  end

  defp stop_reason_from(%{exit_code: 0}), do: :ok
  defp stop_reason_from(%{exit_code: code}), do: {:nonzero_exit, code}

  defp runner do
    Application.get_env(
      :swebench_elixir,
      :pi_runner,
      SwebenchElixir.Harness.PiRunner.System
    )
  end

  defp monotonic_now_ms, do: System.monotonic_time(:millisecond)
end
