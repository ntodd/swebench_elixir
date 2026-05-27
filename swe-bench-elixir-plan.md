# SWE-bench-Elixir: A Project Proposal

**Status:** Draft v0.6 — planning document for review
**Goal:** Build a credible, reproducible benchmark for evaluating LLM code generation on real Elixir/OTP software engineering tasks. Compare frontier API models against open-source models to quantify the gap specifically for the BEAM ecosystem.
**Changes from v0.5:** Fixed build-order contradiction between §5.6 and §13 — both now specify Fake → Pi → mini-SWE-agent. Added Week 0 Pi spike to validate the bash-wrapper assumption before architectural decisions freeze; if Pi requires invasive modification to wrap its Bash tool, fall back to mini-SWE-agent as primary. Architecture diagram in §3 updated to remove stale LiteLLM reference. Docker network rule in §8.3 corrected: `--network=none` for service-less instances, per-evaluation internal network with hostname allowlist for service-backed instances. Added explicit two-phase agent/grading sequence in §8.2 with hard separation between agent worktree and grading worktree. PASS_TO_PASS selection policy added to §6.3. Test execution clarified as exit-code-based rather than name-parsing. Image build pipeline framed as Mix task driving Docker via `Task.async_stream` (shell script acceptable only for earliest prototype). Elixir-native wording in §8.6 softened — durable benchmark logic is Elixir, external tools (Pi/TS, mini-SWE-agent/Py, vLLM/Py, Docker) cross stable adapter boundaries. UID/GID handling for mounted worktrees called out in §8.2. Octokit reference in §4.4 replaced with Tentacat or Req. Credo opt-in detection broadened beyond `.credo.exs` file check. Dialyzer viability framed as per-repo empirical determination, not assumed. Training cutoff language in §10 softened to "known or estimated cutoffs, and always after benchmark public release date." Licensing question in §12 expanded to cover code, dataset metadata, and per-repo content (patches + issue/PR text). Pilot budget updated to match new pilot scope (4 models × 2 harnesses × 20-25 instances).
**Changes from v0.4:** Promoted "the benchmark itself is built in Elixir" from a downstream consequence of the harness architecture to a foundational commitment stated up-front in §1. Reframed §8.6 stack summary around this principle.
**Changes from v0.3:** Added §5.6 specifying a `@behaviour`-based harness adapter architecture with minimal three-callback contract.
**Changes from v0.2:** Headline metric changed from weighted 0-100 score to binary `resolved_rate` with secondary tracks. ExUnit test locators corrected. Pi execution model explicitly specified as Option B. New security/sandboxing subsection. Credo and Dialyzer demoted to secondary tracks. Compile warnings made baseline-relative. Model matrix reframed as rolling config. Dataset splits section added. Pilot revised to 20-25 instances with two-harness control.
**Changes from v0.1:** Primary harness changed from mini-SWE-agent to Pi based on harness-bench results and built-in multi-provider support.

---

## 1. Motivation and Hypothesis

The public SWE-bench leaderboards are dominated by Python repositories. The "Multilingual" variants include Go, JavaScript, Java, Rust, C++, and PHP — but no Elixir. We have no rigorous public data on how any LLM actually performs on idiomatic Phoenix, Ecto, OTP, or Ash code.

This matters because the failure modes for Elixir are genuinely different from those for Python:

- Hallucinated APIs are more common because the corpus is smaller and less repeated in training data.
- Compile-time semantics (pattern matching, behaviour callbacks, dialyzer contracts) catch a different class of errors than Python's runtime model.
- OTP correctness (supervision strategy, GenServer state, message passing) is invisible to a basic "did tests pass" grader but matters enormously in production.
- Idiomatic style — pipe usage, `with` chains, `Enum` vs `Stream`, atom-keyed maps vs structs — varies wildly by model and is rarely measured.

**Core hypothesis:** the ranking of models on Elixir tasks will differ meaningfully from their ranking on Python tasks, and the open-source vs frontier gap will be wider on Elixir than on Python because niche-language quality correlates with model scale and corpus exposure.

**Secondary hypothesis:** the gap between top open-source models (DeepSeek V4-Pro, Kimi K2.6, GLM-5.1, Qwen3-Coder) and Claude Opus 4.7 / GPT-5.5 on Elixir is large enough that for production Elixir work, paying for frontier API access is currently justified — but we should measure this rather than assume it.

**Foundational commitment:** the benchmark itself is built in Elixir. A benchmark for the Elixir ecosystem should be a serious piece of Elixir software — both because it demonstrates the language can do this kind of work, and because the project's credibility with the community depends on its being a first-class member of the community. Everything that follows in this document — the harness adapter behaviour, the orchestrator architecture, the leaderboard, the curation utilities — assumes this. Cross-language seams exist (Pi is TypeScript, vLLM is Python) but only as external tools the project invokes, never as parts of the project itself.

---

## 2. Project Scope and Non-Goals

### In scope (v1)

- 200-300 curated instances drawn from 5-10 production Elixir repos.
- A reproducible Docker-based evaluation harness.
- Multi-layer grading: test pass, compile, format, Credo, dialyzer.
- Evaluation of ~8-12 models spanning frontier API, open-source via API, and locally-hosted open-source.
- Public leaderboard with raw artifacts (patches, logs) for reproducibility.

### Out of scope (v1, deferred to later versions)

- LiveView / HEEx specific evaluation (complex because rendering is part of the contract — needs headless browser integration).
- Performance regression detection via Benchee.
- AST-level idiom checking beyond what Credo provides.
- Distributed-system tasks (clustering, node failure recovery).
- Nerves / embedded Elixir.
- Multi-attempt pass@k variants — start with pass@1.

---

## 3. Architecture Overview

Three layers, each independently versionable:

```
┌─────────────────────────────────────────────────────────────┐
│  LAYER 3: Models (frontier API, open-source API, local)     │
│  Reached via provider-native APIs                           │
│  (Pi's pi-ai for primary path; vLLM HTTP for local models)  │
└─────────────────────────────────────────────────────────────┘
                          ▲
                          │ (one harness adapter per sweep,
                          │  swappable via behaviour)
                          ▼
┌─────────────────────────────────────────────────────────────┐
│  LAYER 2: Agent harness (SwebenchElixir.Harness behaviour)  │
│  Adapters: Fake, Pi, MiniSweAgent, ClaudeCode (Option B)    │
│  Runs tool loop: read files, edit, run mix, iterate         │
└─────────────────────────────────────────────────────────────┘
                          ▲
                          │ (file mount + docker exec)
                          ▼
┌─────────────────────────────────────────────────────────────┐
│  LAYER 1: Instance corpus + per-instance Docker images      │
│  Each image: pinned OTP, Elixir, deps, base commit          │
└─────────────────────────────────────────────────────────────┘
```

The key architectural decision is that **the agent harness is held constant across all model evaluations**. This is the right call for benchmark validity (you want to measure the model, not the harness) and we'll discuss the trade-offs in detail below.

---

## 4. Instance Corpus Design

### 4.1 Repo selection criteria

Each candidate repo must:

- Be in production use by at least one well-known project (not a toy).
- Have a non-trivial test suite (>50 tests, broad coverage).
- Have a public issue tracker with merged PRs that close issues.
- Be reproducible: deterministic deps, no flaky tests, fixable database state.
- Cover a meaningful subset of Elixir's idiom space (not all Phoenix controllers).

### 4.2 Initial target repos

| Repo | Why it's in | Difficulty |
|------|-------------|-----------|
| `phoenixframework/phoenix` | Web framework idioms, routing, plugs | Hard |
| `elixir-ecto/ecto` | Query DSL, changesets, multi-step transactions | Hard |
| `oban-bg/oban` | Background jobs, supervised processes, DB-backed state | Medium |
| `elixir-plug/plug` | Connection middleware, request lifecycle | Easy-Medium |
| `mtrudel/bandit` | HTTP/WebSocket server, low-level networking | Hard |
| `dashbitco/broadway` | GenStage pipelines, backpressure | Hard |
| `ash-project/ash` | DSL-heavy, resource definitions | Hard |
| `rrrene/credo` | AST manipulation, static analysis | Medium |
| `phoenixframework/phoenix_live_view` | Stateful UI, deferred to v2 likely | Very hard |
| `elixir-mint/mint` | HTTP client, stream-based | Medium |

10 repos × 25-40 instances each = 250-400 candidate instances. After verification cuts (expect 40-60% retention), this yields a 150-250 instance v1 benchmark.

### 4.3 Per-instance data model

Each instance is a JSON record:

```json
{
  "instance_id": "phoenix-1234",
  "repo": "phoenixframework/phoenix",
  "base_commit": "a1b2c3d...",
  "issue_title": "Plug.Conn.send_resp/3 raises when body is iolist with binary fragments",
  "issue_body": "...",
  "hints_text": "",
  "gold_patch": "diff --git a/lib/...",
  "test_patch": "diff --git a/test/...",
  "fail_to_pass": [
    {
      "file": "test/conn_test.exs",
      "line": 123,
      "name": "send_resp handles iolist body"
    }
  ],
  "pass_to_pass": [
    {
      "file": "test/conn_test.exs",
      "line": 87,
      "name": "send_resp with binary body"
    }
  ],
  "otp_version": "27.1",
  "elixir_version": "1.17.3",
  "external_services": ["postgres:15"],
  "verification_status": "verified",
  "difficulty": "medium",
  "tags": ["plug", "iolist", "binary-handling"]
}
```

### 4.4 Mining and curation pipeline

1. **Scrape merged PRs** that close an issue, touching both `lib/` and `test/`. Use Tentacat or direct GitHub REST/GraphQL queries via Req — both are Elixir-native.
2. **Auto-filter**: skip if no test changes, if diff > 500 LOC, if multiple unrelated changes, if dependencies of the patch weren't merged at the time.
3. **Build candidate image** and run tests with and without the gold patch. Confirm FAIL_TO_PASS and PASS_TO_PASS lists are non-empty.
4. **Human verification** (the slow step): for each instance, a reviewer confirms the issue is sufficient context to write the fix without reading external Slack/Discord history, the test patch genuinely tests the described behavior, and the gold patch is minimal.
5. **Difficulty tagging**: easy (< 20 LOC patch, single file), medium (20-100 LOC, 1-3 files), hard (>100 LOC or >3 files).

Realistic curation throughput: 1 reviewer can verify 4-8 instances per hour at sustained pace. 300 verified instances = 50-75 review hours.

---

## 5. Agent Harness: The Key Design Decision

This is the question you asked about, and it deserves a thorough answer because it shapes what the benchmark actually measures.

### 5.1 Two philosophies

**Option A: Single standardized agent harness for all models.** Every model runs through the same scaffolding — same system prompt, same tool definitions, same iteration limits, same file editing semantics. The model is a swappable backend; everything else is held constant. This is what `mini-SWE-agent` and the standardized `SEAL` harness do, and it's why those leaderboards are more trusted than raw vendor-reported numbers.

**Option B: Best-available harness per model.** Each model runs in whatever harness it was designed for — Claude in Claude Code, GPT in Codex CLI, DeepSeek in DeepClaude or via OpenRouter, etc. This measures "what's the best result you can get with this model in practice" rather than "what's this model's raw capability."

### 5.2 Recommendation: Option A, with an Option B comparison wing

For a benchmark that produces interpretable scientific data, Option A is the right primary design. Use a single agent harness for all evaluations. This is the only way to attribute score differences to the model rather than to harness/scaffolding/prompt differences.

But you should also run a smaller Option B comparison for the top 3-4 models, because vendor harnesses are how most developers actually use these tools, and the gap between "raw model in standardized harness" and "model in optimized vendor harness" is itself an interesting number (and is sometimes 15-20 points, as akitaonrails documented for DeepSeek V4 via DeepClaude).

So: **Option A is the headline result, Option B is the supplementary "real-world" wing**.

### 5.3 Specific harness candidates for Option A

I'll lay these out in rough order of how seriously to consider them, with the recommendation first.

**Pi (`pi-coding-agent` by Mario Zechner / earendil-works).** This is the recommended primary harness. Several reasons:

- *Minimal four-tool core.* Read, Write, Edit, Bash. That's the right surface area for a controlled benchmark — not so minimal that capable models are kneecapped, not so rich that you're measuring scaffolding instead of model capability.
- *Built-in multi-provider support.* The `pi-ai` package provides a unified API across Anthropic, OpenAI, Google, xAI, DeepSeek, Mistral, Groq, and OpenAI-compatible endpoints (which covers your local vLLM-hosted models). This means the harness layer doubles as the provider abstraction — no LiteLLM bolted on top.
- *Independently benchmarked at the top.* In the public harness-bench sweep against Aider, Claude Code, OpenCode, and Qwen CLI on 16 software-engineering tasks across multiple languages, Pi scored 76.9%, the top result. That's an independent comparison with hidden test graders — not Pi's own marketing.
- *Explicit non-interactive / benchmark flags.* The recommended invocation pattern is `pi --provider <p> --model <m> -p --no-session -nc -ns -ne -np "<prompt>"`. The `-nc -ns -ne -np` flags disable AGENTS.md, skills, extensions, and prompt template auto-discovery — giving you a fully controlled baseline where the only variable is the model. This is a first-class feature, not a hack.
- *TypeScript extension model for v2.* When you eventually want native Elixir tooling (`mix_test`, `mix_credo`, `mix_dialyzer` as structured tools rather than bash invocations), Pi's extension system lets you add them without forking the harness.

The trade-offs to know about: Pi is TypeScript, while we'll be calling it from Elixir. That's a subprocess boundary, not a problem — Pi runs as a child process via `Port` or `System.cmd`, parses are JSON, and the Elixir side never imports TypeScript. Pi is moving fast — version-pin in your harness config and upgrade deliberately. Bus factor is similar to other small-team harness projects; mitigate by vendoring a specific release.

**mini-SWE-agent (Princeton/SWE-bench team).** The canonical research harness for SWE-bench evaluation. Roughly 100 lines of Python, well-tested tool semantics. The main reason to consider it over Pi is direct lineage with the SWE-bench publication ecosystem — if you ever want to claim your numbers are methodologically aligned with published SWE-bench Verified results, using the same harness as the SWE-bench team strengthens that claim. In practice, vendors use their own harnesses for SWE-bench Verified anyway, so this advantage is weaker than it sounds. **Secondary choice, worth using as a sanity-check comparison harness on a subset of instances.**

**SWE-agent (full version).** More capable than mini, richer tool surface, but more opinionated about flow. Overkill for v1.

**Aider.** Mature, well-tested, has a "benchmark" mode. Aider's prompt engineering is quite specific and arguably advantages models it was tuned with. Less neutral than Pi or mini-SWE-agent for a cross-model benchmark.

**OpenHands (formerly OpenDevin).** Heavier scaffolding, longer-running agent loops, browser tool. Too much surface area for a controlled experiment but could be the Option B harness for a "full agentic" wing later.

**Custom Elixir-aware harness.** A harness with native Elixir tools (`mix_compile`, `mix_test`, `mix_format`, `mix_credo`, `mix_dialyzer`) is appealing because generic harnesses do clumsy things like `cd repo && mix test --warnings-as-errors 2>&1 | head -200` when they could call a structured tool. **Don't build this for v1, but plan for it in v2 — and build it as a Pi extension rather than a fresh harness.** Pi's extension model is the natural home for this.

**Per-model native harnesses (Claude Code, Codex CLI, etc.).** Reserve these for Option B. Note that Claude Code can run other models via the DeepClaude shim (sets `ANTHROPIC_BASE_URL` to OpenRouter), so you can run DeepSeek V4-Pro through Claude Code if you want a direct apples-to-apples Option B comparison with Opus 4.7 in Claude Code.

### 5.4 Harness configuration to standardize

Using Pi as the primary harness, lock these in writing and keep them identical across model runs:

- *Invocation pattern:* `pi --provider <p> --model <m> -p --no-session -nc -ns -ne -np "<prompt>"`. The discovery-disabling flags are non-negotiable for benchmark fairness.
- *Pinned Pi version.* Specify exact version (e.g. `@earendil-works/pi-coding-agent@<x.y.z>`) in the harness config. Upgrade only between benchmark releases, not within a sweep.
- *Maximum iterations / tool calls per task.* Suggest 50.
- *Maximum wall-clock per task.* Suggest 30 minutes.
- *Maximum cost per task.* Suggest $5 hard cap, abort and log if exceeded.
- *System prompt.* Versioned, identical across models. Minor model-name substitution is OK.
- *Test execution during the loop.* Allowed — this is realistic and matches how developers actually use these models.
- *Visibility of the test patch.* Hidden — the model sees the issue and the repo, not the held-out test patch. Otherwise the task is too easy.

### 5.5 Why "use the same agent for every model" matters

Concretely: if you let Opus 4.7 use Claude Code's `/ultrareview` and let DeepSeek use plain Pi, you're partly measuring Anthropic's investment in agentic tooling, not the model. That's a real difference and worth measuring, but it's not what you want to report as "Opus 4.7 vs DeepSeek V4-Pro on Elixir." The standardized harness — Pi, with discovery disabled — is what produces a clean, defensible, citable number.

### 5.6 Harness adapter architecture

Although Pi is the primary harness, the benchmark code should not be coupled to Pi specifically. The pilot already runs two harnesses (Pi + mini-SWE-agent as control), Option B adds vendor-native harnesses (Claude Code, Codex CLI) as a comparison wing, and v2 likely introduces an Elixir-aware Pi extension. That's at least four harnesses over the project's first year. The architecture should treat the harness as a swappable component from the start.

The Elixir-idiomatic answer is a `@behaviour` with adapter modules — the same pattern used by `Ecto.Adapter`, `Tesla.Adapter`, `Swoosh.Adapter`, and most mature Elixir libraries. Not GenServers (the adapters are stateless), not protocols (we don't dispatch on data type), not Repo (Ecto's Repo carries connection-pool and transaction semantics that don't apply here). Just a behaviour with the minimum viable contract.

**The behaviour contract:**

```elixir
defmodule SwebenchElixir.Harness do
  @moduledoc """
  Behaviour for agent harnesses that run a model against an instance
  and produce a candidate patch. Grading is a separate stage.
  """

  alias SwebenchElixir.{Instance, ModelConfig, RunConfig, RunResult}

  @doc """
  Run the agent harness against a single instance.

  Receives the instance (repo, base commit, issue text, etc.), a model
  config (provider, model_id, sampling params), and a runtime config
  (container handle, cost cap, iteration cap, wall-clock cap).

  Returns the agent's final patch as a unified diff plus telemetry.
  Must not run grading; grading is a separate stage.
  """
  @callback run(
              instance :: Instance.t(),
              model :: ModelConfig.t(),
              run_config :: RunConfig.t()
            ) :: {:ok, RunResult.t()} | {:error, term()}

  @doc "Stable identifier for the harness, including its pinned version."
  @callback identifier() :: String.t()

  @doc """
  Pre-flight check: confirm the harness is installed at the expected
  version and can reach the configured providers. Called once before
  a benchmark sweep, not per-instance.
  """
  @callback preflight(model :: ModelConfig.t()) :: :ok | {:error, term()}
end
```

Three callbacks, deliberately minimal. `run/3` is the only one that matters for evaluation. `identifier/0` is for result provenance — every result record includes the harness identifier so future readers can reproduce the run. `preflight/1` saves you from discovering at instance 47 of 250 that a binary isn't on the path.

**Adapter implementations:**

```elixir
defmodule SwebenchElixir.Harness.Pi do
  @behaviour SwebenchElixir.Harness

  @impl true
  def identifier, do: "pi-coding-agent@#{pinned_version()}"

  @impl true
  def preflight(model) do
    # Verify pi is installed at pinned version, provider plugin available
  end

  @impl true
  def run(instance, model, run_config) do
    # 1. Build pi invocation with -p --no-session -nc -ns -ne -np
    # 2. Set provider credentials in subprocess environment
    # 3. Run via System.cmd with the worktree mounted into the eval container
    # 4. Wrap Bash tool to docker exec into the container (Option B model)
    # 5. Capture stdout/stderr, parse trace, compute diff vs base commit
    # 6. Return RunResult
  end

  defp pinned_version, do: Application.fetch_env!(:swebench_elixir, :pi_version)
end

defmodule SwebenchElixir.Harness.MiniSweAgent do
  @behaviour SwebenchElixir.Harness
  # ...
end

defmodule SwebenchElixir.Harness.Fake do
  @behaviour SwebenchElixir.Harness
  @moduledoc "Returns canned patches. Used for testing the orchestrator."
  # ...
end
```

**Orchestrator picks the adapter via config:**

```elixir
# config/runtime.exs or per-sweep config
config :swebench_elixir,
  harness: SwebenchElixir.Harness.Pi,
  pi_version: "0.42.1"

# in the sweep orchestrator
harness = Application.fetch_env!(:swebench_elixir, :harness)
with :ok <- harness.preflight(model_config),
     {:ok, result} <- harness.run(instance, model_config, run_config) do
  Grader.grade(result, instance)
end
```

**What this buys you:**

- The Pi vs mini-SWE-agent pilot control comparison is one config flag, not a fork of the orchestrator.
- New harnesses are additive — when OpenHands becomes interesting, or when you build the v2 Elixir-aware Pi extension, each is a new module implementing the behaviour.
- The `Fake` adapter makes the orchestrator, grader, result storage, and leaderboard logic testable in milliseconds without spinning up Docker or hitting an API.
- The Option B real-world wing (Claude in Claude Code, GPT in Codex CLI) becomes a per-run adapter selection, not a parallel codebase.

**Build order — outside-in, contract-first:**

The first adapter to build is `Fake`. Build the orchestrator → harness → grader → result storage path end-to-end against canned patches before any real tool is involved. This forces you to nail the contract before it gets entangled with any specific tool's quirks. The full pipeline runs in milliseconds and is fully unit-tested by week's end.

The second adapter is Pi — the primary harness for the project. Building Pi second (not last) gets the real path validated quickly and lets you start the pilot's actual evaluations on schedule. Pi will probably surface some assumptions the `Fake` adapter couldn't have (subprocess management, JSON trace parsing, container exec wiring), but those are inside the adapter; the orchestrator-side contract should hold.

The third adapter is mini-SWE-agent, and this is the contract validation step. The second *real* harness adapter is what proves the behaviour isn't Pi-specific. Anything mini-SWE-agent forces you to add to the behaviour is a real interface requirement; anything you can drop without breaking either adapter was over-design. This is also the pilot's control harness — same instances, same models, both adapters, and the score variance between them tells you whether harness choice is dominating model signal.

**Pre-Pi technical spike:**

Before committing to Pi as the primary adapter, prove that Pi can be driven with host-side file tools and container-side bash (`docker exec`) without forking Pi itself. This is the assumption the entire Option B execution model rests on. If Pi cleanly supports replacing or wrapping its Bash tool through extensions or configuration, the plan works as-is. If it requires invasive modification, either build the minimum-viable Pi extension first, or fall back to making mini-SWE-agent the primary harness — mini-SWE-agent explicitly designs for swappable execution (its action layer is documented as independent `subprocess.run` calls, which makes the docker-exec substitution trivial).

Treat this as Week 0 work, before the orchestrator design freezes. The spike is small (an hour or two of poking at Pi's extension system or source) but the result determines a load-bearing architectural choice.

**On naming:**

The conventional Elixir suffix is `Adapter` (`Ecto.Adapters.Postgres`, `Tesla.Adapter.Hackney`). For brevity I'd recommend `SwebenchElixir.Harness.Pi` over `SwebenchElixir.Harness.Adapter.Pi`, but either is idiomatic. The behaviour module is just `SwebenchElixir.Harness`.

---

## 6. Grading: Primary Metric and Secondary Tracks

The SWE-bench convention is binary: an instance is resolved or it isn't, determined by hidden tests. We follow that convention for the headline metric, then report secondary tracks that capture Elixir-specific quality dimensions without polluting the primary number.

### 6.1 Primary metric: `resolved_rate`

An instance is **resolved** if and only if all of the following hold after applying the model's patch:

1. The patched repo compiles (`mix compile` succeeds — see §6.5 for warning handling).
2. The hidden FAIL_TO_PASS tests now pass.
3. The hidden PASS_TO_PASS tests still pass (no regressions).

`resolved_rate` is the fraction of instances where this is true. This is the leaderboard number. It's binary per instance, comparable to SWE-bench Verified methodology, and not contaminated by style judgments.

### 6.2 Secondary tracks

Reported alongside `resolved_rate` but not aggregated into it:

| Metric | Definition |
|--------|-----------|
| `compile_rate` | Fraction of patches where `mix compile` succeeds (regardless of test outcome). Floor metric — "can the model produce syntactically valid Elixir at all?" |
| `format_rate` | Fraction where `mix format --check-formatted` passes on changed files |
| `no_new_credo_rate` | Fraction where Credo issue count on changed files is ≤ baseline (only for repos that use Credo) |
| `no_new_dialyzer_rate` | Fraction where Dialyzer warning count is ≤ baseline (only for repos with published PLTs) |
| `no_new_warnings_rate` | Fraction where compiler warnings on changed files are ≤ baseline |
| `strict_resolved_rate` | Resolved AND format passes AND no new Credo AND no new Dialyzer (composite — for repos where all checks apply) |
| `mean_wall_clock` | Average elapsed time per instance |
| `mean_cost_usd` | Average API spend per instance |
| `mean_iterations` | Average agent loop iterations |

`strict_resolved_rate` is the "Elixir-quality-aware" version of the headline number. It will be substantially lower than `resolved_rate` for every model, which is itself informative — the gap tells you how much each model trades correctness against idiom.

### 6.3 Test selection: ExUnit-native

Tests are identified by file, line number, and test name:

```json
"fail_to_pass": [
  {
    "file": "test/conn_test.exs",
    "line": 123,
    "name": "send_resp handles iolist body"
  }
],
"pass_to_pass": [...]
```

Test execution: invoke `mix test` with a targeted file or file:line argument and **derive outcomes from exit codes**, not from name parsing. ExUnit's exit code is non-zero if any test in the targeted scope failed; that's the authoritative signal. Test names are metadata recorded in the instance JSON for human readability; the grader does not depend on them to determine pass/fail. Prefer file-level execution (`mix test test/conn_test.exs`) for reliability, falling back to line-level (`mix test test/conn_test.exs:123`) only when the test file is large or contains unrelated slow tests.

Timeout: 5 minutes per `mix test` invocation. Async test groups in the repo's existing configuration are respected.

**PASS_TO_PASS selection policy.** Choosing which tests qualify as PASS_TO_PASS is a curation decision with real consequences — too narrow and models can game the failing case while breaking adjacent behavior; too broad and flaky unrelated tests dominate the score. The policy:

- Prefer stable tests from the same files touched by the hidden test patch.
- Include nearby existing tests covering the same module or API surface.
- Avoid broad full-suite PASS_TO_PASS unless the repo is small and deterministic.
- Exclude tests with known timing, network, or process-ordering flakiness — at curation time, not at evaluation time.
- Record the selection rationale in the instance metadata (`pass_to_pass_rationale` field) so future maintainers understand the choice.

The PASS_TO_PASS list for each instance is part of what the curator verifies during the per-instance verification gate.

### 6.4 Credo: only when the repo opts into it

Credo is run if and only if the repo opts into Credo at the base commit. Most projects signal this through a `.credo.exs` config file, but some wire Credo through `mix.exs` aliases or CI configuration without a top-level config file — the curator should check both. If the repo uses Credo:

1. Run `mix credo --strict` at the base commit. Record issue count by file.
2. Run `mix credo --strict` after applying the patch.
3. Compute the diff in issue counts for files changed by the patch.
4. Score `no_new_credo`: true if the count is ≤ baseline, false otherwise.

We do not require zero Credo issues — only that the model didn't introduce new ones. We do not retrofit Credo onto repos that don't use it; that would impose a style contract the project never opted into.

### 6.5 Dialyzer: only where viable per repo, only relative to baseline

Same pattern as Credo. Dialyzer runs only for repos where Dialyzer is viable at the pinned OTP/Elixir version — and viability has to be confirmed per repo during curation, not assumed. The check is empirical: can you build a PLT and run `mix dialyzer` on the base commit without errors unrelated to source code? Some repos pass cleanly (often Phoenix, Ecto, Plug, Bandit — but verify rather than assume). Others may have legacy or dependency-related issues that make the baseline noisy. The benchmark stores a pre-built PLT per (repo, OTP version, Elixir version) tuple so the runtime cost per evaluation is just the analysis, not the PLT build.

Score `no_new_dialyzer`: warnings on changed files ≤ baseline. As with Credo, we measure deltas, not absolutes.

### 6.6 Compile warnings: baseline-relative

`mix compile` without `--warnings-as-errors` for the primary `compile_rate` metric. We record the baseline warning set from the base commit, and the `no_new_warnings_rate` secondary metric checks that the patch didn't introduce new warnings on changed files.

The reason for this is that old base commits often produce warnings under modern OTP/Elixir that are unrelated to the model's work (deprecation notices for functions removed in OTP 27, charlist syntax warnings in Elixir 1.18+, etc.). Failing the patch for warnings the base commit also produces would be unfair and would penalize repos with older commit histories.

If the repo's own CI enforces `--warnings-as-errors`, we honor that convention and use it as the compile gate for that repo. Otherwise, baseline-relative.

---

## 7. Model Matrix

**Important framing:** the model matrix is a rolling configuration, not part of the benchmark definition. The benchmark is the corpus + harness + grading. The models evaluated against it change every quarter as new releases appear and as old aliases get deprecated. The lists below reflect the May 2026 landscape; treat them as a snapshot, not a fixture.

Each model evaluation must record an exact pinned model identifier (`claude-opus-4-7-20260416`, not `claude-opus-latest`), the API provider, the evaluation date, and all sampling parameters. Aliases like "latest" silently change behavior and break reproducibility.

### 7.1 Frontier API (paid)

| Model | API Source | Why included |
|-------|-----------|-------------|
| Claude Opus 4.7 | Anthropic | Current SWE-bench leader |
| Claude Sonnet 4.6 | Anthropic | Better cost-per-task; sees heavy real-world use |
| Claude Haiku 4.5 | Anthropic | Cheapest viable frontier; cost-sensitive baseline |
| GPT-5.5 | OpenAI | OpenAI's frontier |
| GPT-5.4 | OpenAI | Cheaper alternative, still very capable |
| Gemini 3.1 Pro | Google | Google's frontier, 1M context |

### 7.2 Open-source via API (paid but cheap)

These are open-weight models but you're using them via hosted API rather than self-hosting. Massively easier than running locally and the price is still low.

| Model | API Source | Why included |
|-------|-----------|-------------|
| DeepSeek V4-Pro | DeepSeek / OpenRouter | Headline open-source frontier |
| DeepSeek V4-Flash | DeepSeek / OpenRouter | Budget tier |
| Kimi K2.6 | Moonshot / OpenRouter | Strong open-weight contender |
| GLM-5.1 | Z.ai / OpenRouter | Chinese specialist |
| Qwen3-Coder-Next | Alibaba / OpenRouter | Code-specialized |
| MiniMax M2.7 | MiniMax / OpenRouter | Recent strong release |

### 7.3 Open-source self-hosted (your server)

You mentioned you have a powerful Linux server. The relevant question is what fits in your VRAM:

- **24 GB VRAM (single 3090/4090):** Qwen3-Coder-Next, Qwen 3.5-27B, Codestral 25.12, DeepSeek-Coder V3 Distilled.
- **48 GB (dual GPU or A6000):** DeepSeek V3.2 (quantized), GLM-4.7 Flash, Llama 4 Scout.
- **80+ GB (H100 or multi-GPU):** Larger Qwen variants, MiMo-V2-Pro at smaller quants.
- **8x H100 cluster:** Full V4-Pro (865 GB raw, ~400 GB at FP4) — almost certainly out of scope unless you have access to lab-grade infrastructure.

For v1, I'd suggest running 2-3 self-hosted models that are realistic on consumer/prosumer hardware:

| Model | Hardware | Why included |
|-------|----------|-------------|
| Qwen3-Coder-Next | 24 GB VRAM | Best local-hostable code model |
| Codestral 25.12 | 16 GB VRAM | Cheaper baseline |
| Gemma 3 27B | 24 GB VRAM | Google's open model, different lineage |

Serve these via `vLLM` or `Ollama` with an OpenAI-compatible API endpoint, then point the harness at them like any other API.

### 7.4 The "via API even when local" decision

You called this out explicitly and it's the right call. Treating every model as an OpenAI-compatible HTTP endpoint means:

- The harness code is identical for all models.
- Swapping models is a config change, not a code change.
- You avoid in-process model loading, which is fragile and conflates harness issues with model issues.
- You can run the harness on a different machine than the inference server.

Use `vLLM`'s OpenAI-compatible server for local models. Pi's `pi-ai` package already provides the unified multi-provider abstraction across Anthropic, OpenAI, Google, xAI, DeepSeek, Mistral, Groq, and arbitrary OpenAI-compatible endpoints — so a local vLLM-hosted model is just another `--provider` value to Pi. No separate proxy layer (LiteLLM, etc.) is needed for v1.

---

## 8. Infrastructure Plan

### 8.1 Per-instance Docker images

Each instance has its own image, tagged with the instance ID. The image is pre-built and contains:

- Pinned Erlang/OTP version (via `kerl` or asdf).
- Pinned Elixir version.
- Repo cloned at the base commit.
- `mix deps.get` and `mix deps.compile` already run (the slow steps).
- Pre-built PLT for the OTP/Elixir version if dialyzer grading is enabled.
- Test database initialized (Postgres in a sidecar container if needed).
- Environment variables set for Ecto repo config, etc.

Building these is the one-time slow step. Store on a local registry (Harbor or `registry:2`) on your server. Expect roughly 1-3 GB per image, so 300 instances ≈ 300-900 GB. Storage on your server, not Docker Hub.

Image build pipeline: a Mix task (`mix swebench.images.build`) that reads instance JSON, drives Docker via `System.cmd`, and parallelizes via `Task.async_stream` with bounded concurrency. A shell script (`build-instance.sh`) is acceptable for the earliest prototype, but the durable v1 path is a Mix task — consistent with the Elixir-native commitment and easier to compose with the rest of the orchestrator code.

### 8.2 Per-evaluation containers and the Pi execution model

The benchmark runs Pi outside the evaluation container with the repo worktree mounted into the container as a shared volume. File operations (read, write, edit) happen on the host-side mount; shell operations (bash) are wrapped to execute inside the container via `docker exec`. This is the "Option B" execution model — Pi outside, mounted worktree, wrapped bash.

The alternative — running Pi inside the container — is simpler conceptually but harder to secure (you'd need to provide model API credentials inside the sandbox, which creates leak risk). The alternative of building a Pi extension for fully Docker-backed tools is the right long-term path but too much for v1.

Concretely, each evaluation follows a strict two-phase sequence with a hard boundary between the agent's runtime and the grading runtime.

**Phase 1 — Agent execution (the agent never sees hidden tests):**

1. Spawn a fresh container from the per-instance image with `--rm`, a memory limit, a CPU quota, and the worktree mounted at `/workspace`. Mount with explicit UID/GID matching the host user running Pi (a `--user $(id -u):$(id -g)` flag or equivalent) so files created on either side have compatible ownership.
2. Spawn any required sidecar containers (Postgres, etc.) on a per-evaluation internal Docker network with no external egress.
3. Start Pi on the host with `cwd` set to the host-side worktree mount, with its Bash tool wrapped to `docker exec <eval-container> bash -c '<cmd>'` instead of direct host execution. **This wrapping mechanism is the subject of the Week 0 Pi spike — see §5.6.**
4. Let the agent run up to the iteration / wall-clock / cost cap.
5. Terminate the agent process. Extract the candidate patch by computing `git diff` against the base commit. Store the patch.
6. Destroy the agent container, sidecars, and network.

**Phase 2 — Grading (fresh worktree, hidden tests applied here only):**

7. Create a brand-new grading container from the same base image — not the post-agent container, which is already torn down.
8. Apply the candidate patch (from step 5).
9. Apply the hidden test patch.
10. Run the grading harness inside the container: compile check, FAIL_TO_PASS execution, PASS_TO_PASS execution, optional Credo/Dialyzer/format checks.
11. Record results. Destroy the grading container.

The two-phase separation is non-negotiable. Applying hidden tests back into the same live worktree the agent used would risk leakage into traces, final diffs, or subsequent runs that reuse anything from that worktree. A fresh grading container guarantees the agent's environment and the grader's environment are never the same filesystem.

Use Docker's `--rm` flag so containers clean up after themselves. Use a per-evaluation Docker network namespace to isolate database state and prevent cross-evaluation interference.

### 8.3 Security and sandboxing

Running model-generated shell commands is the riskiest part of the benchmark. Hard rules:

- **No Docker socket inside the evaluation container.** The agent should never have access to the host's Docker daemon. This would allow it to inspect other instances, exfiltrate hidden test patches, or interfere with parallel evaluations.
- **Hidden test patches are never on disk inside the evaluation container.** They live in the grader, which only runs after the agent loop completes. The agent's view of the repository at all times is base commit + agent's own edits — never the gold patch, never the test patch.
- **No host filesystem access except the per-evaluation worktree mount.** Pi's read/write tools operate on the worktree only; everything else is outside the agent's reach.
- **Network isolation, scoped per instance type.** For instances with no service dependencies: `--network=none`. For service-backed instances (Ecto repos needing Postgres, etc.): a per-evaluation internal Docker network with no external egress, attached only to required sidecars (`postgres:5432`, etc.) on an explicit hostname allowlist. Build images with `mix deps.get` already done so no outbound internet is needed at evaluation time. The agent can talk to Postgres; it cannot talk to GitHub, OpenAI, Pastebin, or anywhere else.
- **Model API credentials live in Pi's environment on the host, not in the container.** The agent process running Pi has the API key; the container the agent inspects does not.
- **Per-evaluation resource limits.** Memory cap (suggest 4 GB), CPU quota (suggest 2 cores), pids limit (suggest 512), wall-clock cap (30 min hard kill).
- **Run containers as non-root** with a dedicated `eval` user inside the image.
- **Log everything.** Full stdout/stderr from every bash invocation, the final diff, and the agent's tool-call trace.
- **Tear down completely between evaluations.** No persistent state, no shared volumes between runs, no reuse of containers.

The integrity issue is as important as the safety issue. A loosely-sandboxed agent could find and read the hidden test patch — accidentally or via clever bash one-liners — and silently inflate its `resolved_rate`. The benchmark is only credible if there's a hard architectural guarantee that the agent can't see what it shouldn't.

### 8.4 Parallelization

A single beefy machine with 32 cores and 128 GB RAM can run probably 8-16 evaluations in parallel without thrashing. Postgres-backed instances need their own sidecar so you'll want to budget RAM accordingly (a Postgres sidecar is ~200 MB idle, more under load).

For 300 instances at 3-5 minutes per evaluation, at 12-way parallelism: 75-125 minutes per full benchmark pass per model. So a 10-model benchmark pass is roughly 12-20 hours of compute on your server. Cheap.

### 8.5 Result storage

Each evaluation produces a result record:

```json
{
  "run_id": "uuid",
  "model": {
    "provider": "anthropic",
    "model_id": "claude-opus-4-7",
    "display_name": "Claude Opus 4.7",
    "date_evaluated": "2026-05-26",
    "temperature": 0,
    "reasoning_effort": "high",
    "max_output_tokens": 16000
  },
  "harness": {
    "name": "pi-coding-agent",
    "version": "<x.y.z>",
    "config_hash": "sha256:..."
  },
  "instance_id": "phoenix-1234",
  "resolved": true,
  "checks": {
    "compile": true,
    "fail_to_pass": true,
    "pass_to_pass": true,
    "format": false,
    "no_new_credo": true,
    "no_new_dialyzer": true,
    "no_new_warnings": true
  },
  "strict_resolved": false,
  "wall_clock_seconds": 287,
  "tokens_input": 247000,
  "tokens_output": 71000,
  "api_cost_usd": 3.08,
  "iterations": 14,
  "model_patch": "diff --git ...",
  "agent_trace_url": "local:///traces/uuid/trace.jsonl"
}
```

Store in SQLite or Postgres. Full agent traces (the conversation history with tool calls) go to a separate object store — they're large but worth keeping for debugging and for letting other researchers verify your results.

### 8.6 Stack summary

The entire project is built in Elixir. This is a deliberate first-principles commitment, not a consequence of other architectural choices.

A benchmark for the Elixir ecosystem should be a serious piece of Elixir software. It demonstrates that the language can do this kind of work. It keeps the maintainers in close contact with the same toolchain they're measuring. It makes contribution accessible to the community whose adoption will ultimately determine the benchmark's credibility. And — pragmatically — it shapes how the project lands when presented to model labs: "here's what the Elixir community built to measure your performance" is a different conversation than "here's a Python project that happens to invoke `mix`."

The technical fit is good too. Orchestrating Docker containers via `System.cmd` and `Port`, parallelizing evaluations via `Task.async_stream`, structuring the runtime as a supervision tree, persisting results via Ecto, building the leaderboard in Phoenix LiveView — these are all things Elixir is genuinely well-suited for. The `@behaviour`-based harness architecture from §5.6 falls out naturally rather than being grafted on.

| Concern | Tool |
|---------|------|
| Language for orchestration | Elixir |
| Build system | Mix |
| Harness adapter contract | `SwebenchElixir.Harness` behaviour |
| Concurrent execution | `Task.async_stream` with bounded concurrency |
| Process supervision | OTP supervision tree per sweep |
| Agent harness | Pi (`@earendil-works/pi-coding-agent`), invoked as a subprocess via `Port` |
| Container runtime | Docker (or Podman), driven via `System.cmd` |
| Local model inference | vLLM with OpenAI-compatible HTTP server (separate process) |
| Image registry | Local Harbor or `registry:2` |
| Result database | Ecto + SQLite (v1) → Ecto + Postgres (later) |
| Trace storage | Local disk → MinIO if you need S3-compatible |
| Leaderboard frontend | Phoenix LiveView |
| Curation utilities | Mix tasks (preferred) or Livebook notebooks for exploratory work |
| Testing | ExUnit, with `SwebenchElixir.Harness.Fake` for orchestrator-level tests |

**Cross-language seams — the honest accounting.**

The durable code Anthropic owns and maintains — orchestration, curation, grading, result storage, leaderboard — is Elixir-native. External tools the project invokes through stable adapter boundaries are not, and that's fine:

*Pi is TypeScript.* The primary agent harness. Invoked as a subprocess via `Port`, no compile-time coupling to Elixir, version-pinned in config. The Pi adapter (`SwebenchElixir.Harness.Pi`) is the stable boundary.

*mini-SWE-agent is Python.* The control harness for pilot variance comparison. Same subprocess-with-adapter pattern.

*vLLM is Python.* The local-model inference server. Runs as a separate process, exposes an HTTP API, treated as just another provider endpoint by Pi.

*Docker is an external runtime.* Driven via `System.cmd`, no in-process integration.

The credibility argument from §1 — "this benchmark is itself serious Elixir software" — rests on the project owning the durable benchmark *logic* in Elixir, not on pretending the ecosystem boundary doesn't exist. Pi and vLLM are excellent tools; using them doesn't dilute the project's Elixir character any more than a Phoenix app using Postgres dilutes its Elixir character.

The line is clear: anything the maintainers will be reading, editing, and reviewing for years is Elixir. Anything that's a stable external tool with a clean adapter interface can be whatever it is.

---

## 9. Pilot Phase (Recommended Starting Point)

Before building 200-300 instances, prove the pipeline on a small, extremely clean subset. The pilot is about discovering harness bugs, validating reproducibility, and getting a first signal — not producing publishable leaderboard numbers.

### 9.1 Pilot scope

- **Repos:** Phoenix, Ecto, Plug only. Three mature, well-tested, broadly representative repos.
- **Instances:** 20-25 total, roughly 7-8 per repo. Fewer-and-cleaner beats more-and-noisier at this stage. A single flaky instance moves the rate by 4-5 points at this scale, so curation quality is the constraint.
- **Per-instance verification requirements** (every pilot instance must satisfy all of these before being included):
  - Base commit builds successfully.
  - At base commit, the full test suite passes except the held-out FAIL_TO_PASS tests.
  - Applying the hidden test patch (without the gold patch) produces failing tests.
  - Applying gold patch + hidden test patch makes everything pass.
  - The agent never sees the test patch — verified by inspection of the sandbox.
  - Full grading is reproducible from the instance JSON alone.
- **Harnesses:** Two-harness control design.
  - *Primary:* Pi (`-p --no-session -nc -ns -ne -np`, pinned version).
  - *Control:* mini-SWE-agent on the same instances. If the two harnesses produce wildly different scores for the same model on the same instance, that's a methodology issue we need to investigate before scaling. If they agree within reasonable variance, that's evidence the harness choice is not the dominant factor.
- **Models:** Four, chosen to span the relevant axes.
  - Claude Sonnet 4.6 (mid-tier frontier; cheaper than Opus for pilot iteration).
  - GPT-5.4 or GPT-5.5 (OpenAI representative).
  - DeepSeek V4-Pro (open-weight frontier via API).
  - One local model — Qwen3-Coder-Next or Codestral 25.12 (consumer-hardware open-source).
- **Grading:** `resolved_rate` as the headline. All secondary tracks reported but not aggregated.

### 9.2 Pilot deliverables

- Per-instance reproducibility check: pull image, run grader with gold patch hardcoded, confirm `resolved=true` for every instance. This is the regression test for the benchmark itself.
- 4 models × 2 harnesses × 20-25 instances = 160-200 evaluations end-to-end, with full traces logged.
- A blog post or README with results table, methodology, and reproducibility instructions.
- Honest write-up of what was harder than expected, what surprised you, and what would change at scale.
- Comparison of Pi vs mini-SWE-agent results on identical (model, instance) pairs.

### 9.3 Pilot decision gate

After the pilot, you should be able to answer:

- Does the model ranking on Elixir match generic SWE-bench Verified rankings? (If yes, the project is less novel. If no, it's high-value and should scale up.)
- Is the open-source vs frontier gap on Elixir wider or narrower than on Python? (The most interesting research question.)
- Is the harness producing fair, comparable results, or are we accidentally measuring harness/model interactions?
- How expensive is the full version going to be in API costs and curation labor?

If the answers point toward "this is producing genuinely novel data," scale up. If they point toward "this mostly reproduces existing rankings," consider whether the project is worth its labor cost.

### 9.4 Pilot budget

- API spend: 4 models × 2 harnesses × 20-25 instances = 160-200 evaluations, roughly **$400-700**.
- Self-hosted inference compute: free (your server).
- Curation labor: ~10-15 hours of your time for the 20-25 instances, given the strict per-instance verification gates.
- Engineering time for the behaviour + Fake adapter + Pi adapter + Docker scaffolding + grader: ~3-5 weekends.

---

## 10. Dataset Splits and Training Data Contamination

Every public benchmark built from GitHub PRs has the same problem: the patches may already be in the training data of the models being evaluated. SWE-bench faces this. SWE-bench Verified faces this. We will face it. The question is how to mitigate, not eliminate.

The approach is three splits:

| Split | Source | Use |
|-------|--------|-----|
| `public_verified` | Curated historical PRs, released openly | Public leaderboard, reproducibility, blog posts |
| `private_holdout` | Curated PRs from the same period, never released publicly | Independent validation, vendor leaderboard submissions |
| `temporal_fresh` | PRs merged after known or estimated training cutoffs of the evaluated models, and always after the benchmark's public release date | Best-effort measurement of "generalizing to new Elixir issues" |

For v1 launch, `public_verified` is the only split that needs to exist. `private_holdout` and `temporal_fresh` are quarterly-refresh additions.

**Why this matters specifically for Elixir:** The corpus is smaller than Python, which cuts both ways. It's less likely that any specific Elixir PR was heavily over-represented in training, but it's more likely that the same PR appears multiple times across model training sets (since there are fewer Elixir codebases to sample from). The contamination signal-to-noise is probably worse for Elixir than for Python, not better.

**Cost of the splits approach:**

- Adds curation burden proportional to how strict you want the holdout to be — roughly 30% extra instances need to be curated, but only ~40-50% of those become the held-out set.
- `temporal_fresh` requires ongoing curation since "fresh" decays as model cutoffs advance. Plan for quarterly additions of ~20-30 fresh instances.
- The private holdout can only be evaluated by you. If you want vendors to submit results against it, you need an evaluation-as-a-service model, which is more infrastructure than v1 needs.

For v1, my recommendation: build `public_verified` only. Reserve 30% of curated instances during the curation pass as the eventual `private_holdout` (don't publish them, just keep them aside). Plan to publish `temporal_fresh` as a v1.1 release 6 months after v1.0.

---

## 11. Full v1 Costs

Assuming you scale up after a successful pilot:

| Cost category | Estimate |
|---------------|----------|
| Curation labor (300 instances × 20 min) | ~100 hours |
| Engineering (full harness, infra, leaderboard) | ~200 hours |
| API spend per full benchmark pass (10 models, 300 instances, with caching) | $2,500-4,000 |
| Quarterly refresh runs (after launch) | $2,500-4,000 per quarter |
| Compute / hosting (your server) | $0 marginal |
| Storage (~1 TB for images + traces) | $0 marginal (assuming local disk) |
| Domain + static hosting for leaderboard | <$50/year |

**Year 1 cash budget: roughly $10K-15K** for API spend across initial launch + 4 quarterly refreshes. Labor dominates — call it 300-500 person-hours total over the year, which is the real question of whether this is fundable.

---

## 12. Open Questions and Decisions to Make

These are the things to nail down before committing to v1:

1. **Will you publish the patches?** SWE-bench publishes all agent patches. This is good for science but means future models could train on the leak. Probably yes-with-eventual-rotation: publish v1.0 patches, build v2.0 from new instances after a year.

2. **Pass@1 only or pass@k?** Recommend pass@1 for headline numbers, pass@3 as a secondary report for the top models. The cost difference is 3x.

3. **Where to draw the line on flakiness?** Some Elixir tests are timing-sensitive (Phoenix.PubSub, GenServer message ordering). Either re-run on flake-detected failures (expensive) or exclude flaky tests at curation time (more conservative). Recommend the latter.

4. **How to handle deps updates?** When Phoenix releases 1.8 and the test patches reference 1.7-era APIs, the benchmark drifts. Snapshot the deps tree per instance and pin everything.

5. **Funding model.** EEF grant? Dashbit sponsorship? Patreon? A "benchmark-as-a-service" where vendors pay to be added (controversial)? Worth thinking through before launch.

6. **Governance.** If you want this to become a community standard, who decides what gets added, when refreshes happen, etc.? Probably you alone for v1, with a stated path to a 3-5 person committee if it gets traction.

7. **Licensing.** Three layers to think through, not just one. (a) The benchmark code itself: Apache 2.0 is the obvious default. (b) The instance dataset: CC-BY 4.0 is sensible for the curated metadata. (c) The included content from each repo — patches, issue text, PR comments, test code — all inherit from the original repo's license. Most major Elixir repos are Apache 2.0 or MIT, both of which are fine for redistribution with attribution, but you need to confirm per repo before scraping at scale. Issue and PR text in particular sits in a slightly fuzzier zone than code; GitHub's Terms of Service permit reuse but the original authors retain copyright, so attribution is important.

---

## 13. Suggested Immediate Next Steps

If you decide to move forward, build outside-in: contract first, fake adapter second, real adapters third. This keeps the harness interface honest and the surrounding code testable from week one.

0. **Week 0 — Pi spike (1-2 days):** Before committing to Pi as the primary harness, prove that Pi can be driven with host-side file tools and container-side bash via `docker exec` without forking Pi itself. Test by writing a minimal extension (or running configuration) that swaps the Bash tool implementation. If clean: proceed as planned. If invasive modification is required: either commit a week to building a Pi extension upfront, or swap mini-SWE-agent into the primary slot (it explicitly designs for swappable execution). Document the result before any architectural decisions freeze.

1. **Week 1:** Define the `SwebenchElixir.Harness` behaviour, the `Instance`, `ModelConfig`, `RunConfig`, and `RunResult` structs, and the `Fake` adapter that returns canned patches. Wire the orchestrator → harness → grader → result storage path end-to-end against the fake. No Docker yet, no API calls. The entire pipeline should run in milliseconds and be fully unit-tested.

2. **Week 2:** Set up the Docker scaffolding for one Plug instance. Build the per-instance image (as a Mix task driving `docker build`), get it compiling, get the grader running against a hand-applied gold patch. This is the smallest real end-to-end loop. Confirm `resolved=true` for the gold patch. Validate the two-phase agent/grading sequence with the hand-applied patch.

3. **Week 3-4:** Build the Pi adapter (the primary harness, second adapter overall). Pin to a specific Pi version. Wire it into the Option B execution model (Pi outside, worktree mounted, bash wrapped to `docker exec`, UID/GID matched). Run against your one Plug instance using Claude Sonnet 4.6. The orchestrator code shouldn't change — only the config flag pointing at the adapter.

4. **Week 5-6:** Scale to 10 instances across Plug + Phoenix. Add a second model. Compare results.

5. **Week 7:** Build the mini-SWE-agent adapter as the pilot control and contract-validation step. This is the second *real* adapter, so it reveals whether the behaviour is Pi-specific or genuinely portable. Anything mini-SWE-agent forces you to add is a real interface requirement; anything you can drop from the behaviour without breaking it was over-design.

6. **Week 8-9:** Add Ecto, scale to 20-25 instances total. Add DeepSeek V4-Pro via OpenRouter and one local Qwen model. Run the full pilot matrix: 4 models × 2 harnesses × 20-25 instances = 160-200 evaluations.

7. **Week 10:** Write up the pilot results. Make the decision about scaling up or stopping. Key questions to answer: does the model ranking on Elixir match generic SWE-bench? Is the Pi vs mini-SWE-agent score variance small (validates harness independence) or large (means harness choice matters and needs investigation)? What was harder than expected?

8. **Quarter 2+:** If proceeding, the long curation effort to reach 200-300 instances, plus the leaderboard site, plus the launch.

A realistic 6-month timeline to public v1 if treated as a side project. 3 months if treated as full-time.

---

## 14. Why This Project Should Exist

There's a real ecosystem case for it. The Elixir community has historically punched above its weight on tooling — Mix, Hex, ExUnit, LiveBook, Tidewave. A credible LLM benchmark is a natural extension of that tooling tradition, and the absence of one is increasingly conspicuous as more Elixir developers use LLM assistance daily.

It also creates aligned pressure on the model labs. Right now there's no scoreboard incentive for Anthropic or DeepSeek to invest in Elixir-specific capabilities. A public, credible benchmark changes that calculus. The Ruby community has seen the same dynamic — RubyLLM and akitaonrails' Rails-focused benchmark have measurably affected which models invest in Rails idioms.

Finally, the cost-to-impact ratio is unusually good. The compute is cheap, the labor is moderate, and the result is a public resource that the entire Elixir LLM-tooling ecosystem could anchor on. It's the kind of thing one well-positioned person can produce in 6 months that benefits thousands of practitioners for years.

---

*Document version 0.6 — drafted as a starting point for further discussion. Specific tools, models, and numbers reflect the state of the field in May 2026 and will need refresh as the landscape evolves.*
