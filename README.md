# swebench-elixir

A SWE-bench–style benchmark for evaluating LLM code-generation against
real Elixir / OTP bugs. Each instance is a hand-curated bug fix from a
public Elixir library (today: 33 instances — 11 from `elixir-plug/plug`,
13 from `mtrudel/bandit`, 9 from `rrrene/credo`) paired with the test patch the upstream PR
added. A model is given the issue text and the repo at the buggy base
SHA; the grader applies the model's patch plus the hidden test patch and
runs `mix compile` + `mix test file:line` for the FAIL_TO_PASS and
PASS_TO_PASS sets. An instance is **resolved** iff all hidden tests pass
and pre-existing tests don't regress.

Each fixture is graded under the Elixir / OTP versions its source repo
pins in `priv/source_repos.json` (Plug on 1.19 / OTP 28, Bandit on 1.18.1
/ OTP 27.2). Pinning is per fixture via a `.tool-versions` written into
the prepared repo and resolved through [mise](https://mise.jdx.dev); on a
host without mise the default `mix` on `PATH` is used. See
`SwebenchElixir.Toolchain`. Agent harnesses are external (Pi is a
TypeScript CLI invoked via `npx`); each is a thin adapter implementing the
`SwebenchElixir.Harness` behaviour.

Status: usable end-to-end on host-side fixtures. Single harness (Pi), three
repos (Plug, Bandit, Credo), 33 instances. Not yet sandboxed (no Docker), not
yet a leaderboard.

## Quick start

```bash
git clone <this-repo> && cd elixir_llm_bench
mix deps.get
mix test                          # 146 default tests
mix swebench.prepare_fixture --all  # clones each source repo into its fixtures
mix test --only real_repo         # one gold/empty control pair per fixture
```

Fixtures whose source repo pins a non-host toolchain (e.g. Bandit on
1.18.1 / OTP 27.2) need [mise](https://mise.jdx.dev) with that
Elixir/Erlang installed; `prepare_fixture` writes a `.tool-versions` and
runs `mix` through the mise shim. Without mise, those fixtures fall back to
the host `mix` and may fail to compile.

Run a single instance under a real Pi+Claude session:

```bash
export ANTHROPIC_API_KEY=...
mix swebench.run \
    --instance priv/fixtures/instances/plug-003/instance.json \
    --model anthropic/claude-sonnet-4-6 \
    --harness pi
```

Sweep every instance in parallel:

```bash
mix swebench.run --all \
    --model anthropic/claude-sonnet-4-6 \
    --harness pi \
    --concurrency 4
```

Aggregate results:

```bash
mix swebench.report                                  # full table
mix swebench.report --model claude-sonnet-4-6       # one model
mix swebench.report --format csv > out.csv          # spreadsheet shape
```

## Operational prerequisites

- Elixir 1.19+, OTP 28+
- `git` on `PATH`
- For the Pi harness: Node 18+ / `npx`; Pi is auto-fetched at the pinned
  version (`@earendil-works/pi-coding-agent@0.75.5`).
- For Pi runs: a provider API key in the environment (`ANTHROPIC_API_KEY`,
  `OPENAI_API_KEY`, `GEMINI_API_KEY`, `DEEPSEEK_API_KEY`,
  `OPENROUTER_API_KEY`, `XAI_API_KEY`, `MISTRAL_API_KEY`, or
  `GROQ_API_KEY` — `preflight/1` refuses to launch without one for the
  selected provider).
- ~500 MB of `/tmp` per concurrent run (the harness copies the fixture
  worktree into a per-run dir; not cleaned up automatically).

## Anatomy of an instance

Every instance lives at `priv/fixtures/instances/<id>/` and contains:

```
instance.json   committed; the schema record (issue body, source_pr, locators, ...)
gold.patch      committed; the upstream PR's lib/ change
test.patch      committed; the upstream PR's test/ change
repo/           gitignored; the prepared upstream clone at base_commit
```

`repo/` is gitignored because it's large (deps + sometimes _build),
reproducible by re-running `mix swebench.prepare_fixture <id>`, and not
worth committing.

The `instance.json` shape (see `SwebenchElixir.Instance`):

```jsonc
{
  "instance_id": "plug-003",
  "repo": "elixir-plug/plug",
  "base_commit": "200d432d...",        // SHA the PR branched from
  "source_pr": 1218,                   // upstream PR the patches came from
  "source_issue": 1217,                // upstream issue the text came from (required: PRs without a linked issue are excluded)
  "issue_title": "...",
  "issue_body": "...",                 // raw upstream issue body
  "gold_patch_path": "gold.patch",     // or inline "gold_patch": "..."
  "test_patch_path": "test.patch",
  "fail_to_pass": [                    // tests that pass only AFTER gold is applied
    {"file": "test/.../foo_test.exs", "line": 900, "name": "..."}
  ],
  "pass_to_pass": [                    // tests that must stay green
    {"file": "test/.../foo_test.exs", "line": 25, "name": "..."}
  ],
  "fixture_base_path": "repo",         // "repo" => real-repo; anything else => synthetic
  "otp_version": "28.3.2",
  "elixir_version": "1.19.5",
  ...
}
```

Line numbers in `fail_to_pass` / `pass_to_pass` are **after** the test
patch is applied. The grader's selector is `mix test <file>:<line>`,
which ExUnit resolves to the `test "..."` block at or before that line.

## How grading works

`SwebenchElixir.Grader.grade/2` is host-side, two-phase:

1. Copy `repo/` to a fresh tmp dir; per-grade `HOME` / `MIX_HOME` /
   `HEX_HOME` / `REBAR_CACHE_DIR` point inside that tmp dir so
   concurrent grades can't corrupt each other's caches.
2. Apply the candidate patch (the agent's output) and the hidden test
   patch via `git apply --whitespace=nowarn`. Run `mix compile --force`.
   If compile fails, return early.
3. For each `fail_to_pass` and `pass_to_pass` locator: `mix test
   <file>:<line>`, exit-code-based pass/fail. The two sets run in
   separate `mix test` invocations because they often share a file and
   we don't want a FAIL_TO_PASS failure to poison the PASS_TO_PASS exit
   code.

`grade.resolved == true` iff every check is green:
`patch_applies && compile && fail_to_pass && pass_to_pass`.

## How an instance gets validated

`mix swebench.prepare_fixture <id>` runs two controls on every prepared
fixture, regardless of whether anyone's about to use it:

- **Gold control**: applying `gold.patch` resolves the instance.
- **Empty control**: an empty candidate patch does *not* resolve it
  (i.e. the FAIL_TO_PASS tests really do fail without the fix).

If either fails the fixture is rejected — the instance is broken (lines
drifted, gold lost to a rebase, deps don't fetch, OTP version mismatch,
etc.) and any model failure or success against it would be uninterpretable.

## Adding instances

Fixtures are harvested from real merged PRs that close a linked upstream
issue. The pipeline is three stages — a deterministic finder, an
agent-driven assembly step, and the validation gate — described in full in
`fixture-harvesting-plan.md`.

### Target repos

Service-free libraries (no Postgres, etc.) are the harvestable set. Each is
graded under the Elixir/OTP it pins in `priv/source_repos.json` (installed via
mise); a repo whose base commits span many years of old toolchains is only
partly harvestable, since old transitive deps won't build on the pinned OTP:

- **`elixir-plug/plug`** — **exhausted.** All ~664 PRs have been harvested; the
  repo yields no further gradeable instances. Of its 12 linked-issue candidates,
  the rest were either too old to compile on the pinned toolchain, no longer
  reproduce on Elixir 1.19, leaked the fix in the issue text, or were pure
  feature/refactor PRs. Don't re-harvest it.
- **`mtrudel/bandit`** — mined, 13 instances (bandit-001..013). ~22
  linked-issue candidates existed; the rest were features/refactors or
  integration tests that don't produce a clean fail→pass on the host (e.g.
  hardcoded-port server tests, log-observability assertions). Re-harvesting
  may surface a few more as new PRs land.
- **`rrrene/credo`** — partly mined, 9 instances (credo-001..009). 47
  linked-issue candidates (mostly false-positive/crash fixes — clean,
  deterministic check tests), but only the recent ones grade: credo pins old
  toolchains per base commit (its committed `.tool-versions` is as old as
  `elixir 1.12.1-otp-24`), and old deps like `ssl_verify_fun` don't compile on
  the pinned OTP 27.2, so older base commits derive 0. Harvesting the rest would
  need a matrix of historical OTP versions (and some old C deps may not build on
  modern macOS at all).
- **`elixir-mint/mint`** (~22 candidates), **`phoenixframework/phoenix`**,
  **`phoenixframework/phoenix_live_view`**, **`dashbitco/broadway`** (~5) —
  service-free and not yet mined; next targets. Check for the same
  old-toolchain fragmentation credo hit before investing.
- **`elixir-ecto/ecto`**, **`oban-bg/oban`**, **`ash-project/ash`** — require a
  service (Postgres), so harvestable but **not yet validatable** (see below).

### The fast path: the `add-fixtures` skill

To add several at once, ask Claude Code to run the **`add-fixtures`** skill
(`.claude/skills/add-fixtures/`) for a repo and a target count, e.g. *"add 10
fixtures from elixir-plug/plug."* It drives the loop below, applying judgment
about which candidates are good and committing the ones that validate.

### The tasks, by hand

1. **Harvest** a ranked candidate queue (merged PRs that close an issue, touch
   2–5 `lib/`+`test/` files, aren't already used):
   ```bash
   mix swebench.harvest --repo elixir-plug/plug --limit 20 --out tmp/candidates.json
   ```
2. **Scaffold** a draft fixture from a chosen PR — fetches the linked issue,
   splits the diff into `gold.patch` / `test.patch`, writes a draft
   `instance.json` under the next free id:
   ```bash
   mix swebench.scaffold --repo elixir-plug/plug --pr 1172
   ```
3. **Prepare + derive** — clone at the base commit, then run the touched test
   files with/without the fix to fill `fail_to_pass` empirically:
   ```bash
   mix swebench.prepare_fixture <id> --no-validate
   mix swebench.derive_tests <id>
   ```
4. **Choose `pass_to_pass`** — 2–4 pre-existing tests in the same file(s) that
   guard the same surface (post-`test.patch` line numbers), plus a one-sentence
   `pass_to_pass_rationale`. Set `difficulty`.
5. **Validate** — the ground-truth gate:
   ```bash
   mix swebench.prepare_fixture <id>   # must print "OK  gold resolves, empty does not"
   ```
   Then set `verification_status: "verified"`. The integration suite (`mix test
   --only real_repo`) auto-discovers any fixture with `fixture_base_path ==
   "repo"` — no test code edits needed.

New source repos need an entry in `priv/source_repos.json` (OTP/Elixir
versions, external services). Repos whose tests need a service (Postgres for
Ecto/Oban) can be harvested but **not yet validated** — the grader doesn't
provision services.

Don't synthesize a polished issue body — real SWE-bench bodies are messy, and
prescriptive hints ("the fix lives in `lib/X.ex`") let weaker models cheat.

## Architecture

```
mix swebench.run
        │
        ▼
SwebenchElixir.Orchestrator                  (Task.async_stream over (instance, model) pairs)
        │
        ├── harness.preflight/1               (Pi version + provider env-var check)
        │
        ├── harness.run/3                     (Pi: subprocess + git diff)
        │       │
        │       └── SwebenchElixir.Harness.PiRunner.System
        │             (Port → npx → pi --mode json, streams trace.jsonl)
        │
        └── Grader.grade/3                    (cp fixture base, apply patches, mix compile/test)

results/<run_id>/record.json                  (per-run JSON)
results/sweep-<sweep_id>.json                 (per-sweep manifest)
<orchestrator_workdir>/trace.jsonl            (Pi event stream; in /tmp, not in results/)
```

Adapters implement `SwebenchElixir.Harness` (`run/3`, `preflight/1`,
`identifier/0`). The Pi adapter delegates subprocess execution to a
`PiRunner` behaviour so tests can swap in a stub without touching the
binary.

Synthetic fixtures (for unit tests) are materialized in tmp dirs by
`SwebenchElixir.TestSupport.SyntheticFixture` — no on-disk fixtures
are required for the default test run.

## What a record looks like

```json
{
  "run_id": "AAkQmpUPBFlQaVq7",
  "instance_id": "plug-003",
  "harness": "pi-coding-agent@0.75.5",
  "model": {"provider": "anthropic", "model_id": "claude-sonnet-4-6", ...},
  "result": {
    "model_patch": "diff --git a/lib/plug/cookies.ex\n...",
    "trace_path": "/tmp/swebench-orch-plug-003-.../trace.jsonl",
    "iterations": 6,
    "wall_clock_seconds": 51.0,
    "tokens_input": 41848,       // total input incl. cached
    "tokens_output": 2872,
    "cache_read_tokens": 31531,  // billed at ~10% of base
    "cache_write_tokens": 10309, // billed at ~125% of base
    "api_cost_usd": 0.0912,
    "stop_reason": "ok"
  },
  "grade": {
    "resolved": true,
    "checks": {
      "patch_applies": true,
      "compile": true,
      "fail_to_pass": true,
      "pass_to_pass": true
    }
  },
  "started_at": "2026-05-27T03:02:46.318438Z",
  "finished_at": "2026-05-27T03:02:46.459714Z"
}
```

## Known limitations

- **Host-side grading**: `mix test` runs against the host filesystem.
  Trusted-model-only. Plan §8.2 calls for Docker; not yet built.
- **Single harness**: only Pi. mini-SWE-agent and Claude Code / Codex
  CLI adapters are planned (§5.6).
- **Single repo**: every instance is from `elixir-plug/plug`. Pilot
  scope is 20-25 instances spanning Phoenix and Ecto too.
- **Tmp-dir leak**: orchestrator workdirs (`/tmp/swebench-orch-*`) are
  not auto-cleaned. Periodic `rm -rf` is fine; correctness isn't
  affected (each run gets a fresh URL-safe-base64 random subdir).
- **Issue body sourcing**: when a PR has no linked issue, we use the
  PR description verbatim. PR descriptions often name the new option /
  function being added, which leaks a hint a real GitHub issue
  wouldn't. Flagged for cleanup if it becomes a contamination concern.

## Useful commands

```bash
mix test                                      # default suite (no fixtures)
mix test --only real_repo                     # real-repo control sweep
mix swebench.prepare_fixture <id>             # one fixture
mix swebench.prepare_fixture --all            # all real-repo fixtures
mix swebench.prepare_fixture <id> --force     # re-clone from scratch
mix swebench.run --all --model ... --harness pi --concurrency 4
mix swebench.report                           # text table
mix swebench.report --format csv > out.csv
mix swebench.report --format json | jq .summary

scripts/watch.sh                              # live tail of an in-flight run
```

## Project plan

The detailed design (selection criteria, two-phase grading, Docker
runtime, leaderboard) lives in `swe-bench-elixir-plan.md` at the repo
root. Section references throughout the code (§5.6, §8.2, §11) point
into that document.
