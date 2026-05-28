# Fixture Harvesting: Design & Plan

Concrete implementation of §4.4 ("Mining and curation pipeline") of
`swe-bench-elixir-plan.md`. Goal: go from a handful of hand-curated Plug
fixtures to **100+ verified instances across many repos**, with the slow
human-judgment step compressed into an agent-driven loop gated by the
deterministic validation we already have.

This doc is design only — no code is written until it's approved.

---

## 1. Why this is a hybrid (script + skill), not one or the other

The task decomposes into three stages with fundamentally different natures:

| Stage | Work | Nature | Status |
|-------|------|--------|--------|
| **A. Harvest** | Find merged PRs that close a real issue, touch 2–5 `lib/`+`test/` files, aren't already used; rank them | Deterministic — `gh` GraphQL + set math + cheap scoring | **To build** (`mix swebench.harvest`) |
| **B. Assemble** | Judge "good issue / good patch / good fit"; split patches; write `issue_title`/`body` from the real issue; identify `fail_to_pass`/`pass_to_pass`; tag | Judgment + content generation — needs an LLM | **To build** (`add-fixtures` skill) |
| **C. Verify** | Clone at base, fetch deps, apply gold → must resolve, apply empty → must not | Deterministic, **ground truth** | **Already built** (`Fixture.validate/1`) |

Neither a pure script nor a pure skill is sufficient:

- A script can't judge whether an issue gives enough context to write the fix,
  or whether a patch is a clean self-contained bug fix vs. an entangled refactor.
- A skill doing everything freehand would re-derive the deterministic filtering
  every time, burn judgment tokens on obvious rejects, and produce inconsistent
  results across 100+ instances.

**The key leverage:** Stage C is ground truth. The agent in Stage B does **not**
need to be correct — if it splits a patch wrong or misidentifies `fail_to_pass`,
`Fixture.validate/1` rejects the instance (gold won't resolve). So the agent can
be liberal and fast; the deterministic gate is what guarantees corpus quality.
This is what turns "verify 4–8 instances/hour by hand" (§4.4) into an automated loop.

---

## 2. Stage A — `mix swebench.harvest` (deterministic)

```
mix swebench.harvest --repo elixir-plug/plug [--limit 50] [--since 2023-01-01]
                     [--min-files 2] [--max-files 5] [--out tmp/candidates.json]
```

### 2.1 Source: GitHub GraphQL via `gh`

Page `repository.pullRequests(states: MERGED, orderBy: {field: UPDATED_AT})`,
selecting per PR:

```graphql
number title mergedAt additions deletions changedFiles
baseRefName
mergeCommit { oid parents(first: 1) { nodes { oid } } }
closingIssuesReferences(first: 5) { nodes { number title body } }
files(first: 100) { nodes { path } }
reviews { totalCount }
```

`gh api graphql --paginate` handles cursors and rate-limit point budgeting.

### 2.2 Hard filters (reject)

- `state == MERGED` (was accepted).
- `closingIssuesReferences` length ≥ 1 — **the linked-issue policy** we already
  enforce; `source_issue` comes straight from here.
- Of the changed files, ≥1 under `lib/` (or repo's source root) **and** ≥1 under
  `test/`; total relevant files in `[min-files, max-files]` (default 2–5).
- No changes to `mix.exs` / `mix.lock` (dependency shifts complicate the pinned
  base and deps fetch).
- `source_pr` and `source_issue` not in the **used-set** (existing instances'
  `source_pr` ∪ `source_issue` across all fixtures).

### 2.3 Soft score (rank, never reject)

Cheap signals that approximate "good fit," used only to order the queue so the
agent sees the most promising candidates first:

- diff size (`additions + deletions`) and hunk count — smaller is better.
- test-to-lib ratio — a real new test plus a small lib change scores well.
- issue body has a fenced code block / "Steps to reproduce" — better context.
- `reviews.totalCount` > 0 — was actually reviewed.
- single source file touched → easy; 2–3 → medium (pre-tags `difficulty`).

### 2.4 `base_commit` derivation

Default: `base_commit = mergeCommit.parents[0].oid` (the first parent of the merge
commit = the tip the PR was merged onto). Works for squash and standard merges.
A wrong base is self-correcting — the gold patch won't apply in Stage C and the
candidate is rejected — so this is a heuristic, not a correctness risk.

### 2.5 Output

A ranked `candidates.json` queue:

```jsonc
[
  {
    "repo": "elixir-plug/plug",
    "source_pr": 1218,
    "source_issue": 1217,
    "issue_title": "...",
    "base_commit": "73092587...",
    "lib_files": ["lib/plug/conn.ex"],
    "test_files": ["test/plug/conn_test.exs"],
    "additions": 9, "deletions": 2,
    "score": 0.81,
    "difficulty_guess": "easy"
  }
]
```

### 2.6 Testability

Pure functions for filtering/scoring (input: a list of PR maps → output: ranked
candidates) are unit-testable with no network, mirroring how `Fixture` injects
`:cloner`/`:deps_fetcher`. The `gh` call is a thin injectable boundary.

---

## 3. Stage B — `add-fixtures` skill (judgment)

The front door for "add 20 good fixtures." Pseudocode of the loop:

```
candidates = run `mix swebench.harvest --repo R --limit 3N`
warm_clone  = clone R once into a scratch dir (reused across candidates)
kept = []
for c in candidates (best-scored first) until len(kept) == N:
    1. RUBRIC GATE (judgment): read issue body + PR diff. Reject if:
         - issue is a feature/PR-description, not a real bug/behaviour report
         - patch entangles unrelated changes, is a pure refactor, or has no
           meaningful new test
         - fix is "obvious from the issue text" in a way that leaks the answer
    2. ASSEMBLE: in a `git worktree` at base_commit:
         - split the PR diff → gold.patch (source) / test.patch (test/)
         - write instance.json: issue_title/body verbatim from the linked
           issue, source_pr, source_issue, otp/elixir versions from the repo
           registry, difficulty, tags
    3. IDENTIFY TESTS: git apply test.patch; run `mix test <touched test files>`
         - failing tests (name + line) → fail_to_pass
         - then git apply gold.patch; rerun → those must now pass
         - pick a few pre-existing green tests in the same files → pass_to_pass,
           with a one-line pass_to_pass_rationale
    4. VERIFY GATE (deterministic): `mix swebench.prepare_fixture <id>`
         - keep only if "gold resolves, empty does not"; else discard or retry
    5. set verification_status = "verified"; add to kept
commit kept fixtures; report kept vs rejected (with reasons)
```

The skill encodes two things a script can't: the **rubric** (step 1) and the
**assembly judgment** (which files are "the fix," how to phrase nothing, which
pass_to_pass tests are relevant). Everything else delegates to the harvester
(step 0) and the existing validation (step 4).

### 3.1 Efficiency at scale

- **Warm clone per repo.** `prepare_fixture` clones into per-instance `repo/`
  dirs — fine as the final committed shape, wasteful during exploration. The
  skill keeps one clone per repo and `git worktree add` per candidate so
  checkouts don't collide.
- **Test only touched files**, not the full suite, when identifying fail/pass.
- **Parallelism (optional, later).** Candidates are independent; with one
  `git worktree` each they can be processed concurrently. This is the natural
  point to introduce a Workflow with `isolation: 'worktree'` if we want to
  harvest a whole repo in one shot. Not needed for the first version.

---

## 4. Stage C — verification (already built)

`mix swebench.prepare_fixture <id>` → `Fixture.prepare/2` → `Fixture.validate/1`
runs both grader controls: gold patch must resolve, empty patch must not. The
`:real_repo` integration suite auto-discovers any new fixture with
`fixture_base_path == "repo"`, so no test edits are needed per instance. Nothing
to build here; the skill just calls it as its admission gate.

---

## 5. Source-repo registry

Required schema fields `otp_version`, `elixir_version`, and `external_services`
vary per repo, so harvesting multiple repos needs a small config. Seed from
§4.2 of the project plan.

`priv/source_repos.json` (proposed):

```jsonc
{
  "elixir-plug/plug":            { "otp": "28.3.2", "elixir": "1.19.5", "services": [] },
  "phoenixframework/phoenix":    { "otp": "27.x",   "elixir": "1.17.x", "services": [] },
  "elixir-ecto/ecto":            { "otp": "27.x",   "elixir": "1.17.x", "services": ["postgres:15"] },
  "oban-bg/oban":                { "otp": "27.x",   "elixir": "1.17.x", "services": ["postgres:15"] },
  "dashbitco/broadway":          { "otp": "27.x",   "elixir": "1.17.x", "services": [] }
}
```

In scope (per your selection): Plug first, then the Phoenix ecosystem
(`phoenix`, `phoenix_live_view`, `ecto`) and broad community libs
(`oban`, `broadway`, `nimble_*`, `tesla`, etc.). Repos needing
`external_services` (DB-backed: Ecto, Oban) are lower priority for the first
pass since the grader must stand up those services — flagged as an open
question below.

---

## 6. Risks & open questions

1. **DB-backed repos (Ecto, Oban).** Their tests need Postgres. Does the grader
   already support `external_services`, or do we restrict the first harvest to
   service-free repos (Plug, Phoenix, Broadway, Bandit, libs) and tackle DB
   setup as a follow-up?
2. **`base_commit` for rebase-merged PRs.** First-parent heuristic can be wrong;
   the verify gate catches it but at the cost of a wasted candidate. Acceptable?
3. **Version drift.** A PR merged years ago may not build under current OTP/Elixir.
   The registry pins per-repo versions, but old `base_commit`s may still fail
   `deps.get`. Expect a retention cut (§4.4 estimated 40–60%); the harvester
   should over-fetch (`--limit 3N` to net `N`).
4. **Squash-merge diffs.** The `.diff` for a squashed PR is the full squashed
   change — fine. But PRs with follow-up "address review" commits are already
   squashed, so this is mostly a non-issue.
5. **Skill vs. workflow.** Start as a sequential skill. Promote the per-candidate
   loop to a `Workflow` with worktree isolation only if single-repo throughput
   becomes the bottleneck.

---

## 7. Build sequence

1. **Harvester task** (`mix swebench.harvest`) + unit tests on the pure
   filter/score functions. Prove it emits a clean ranked queue for Plug, and
   that its used-set dedup excludes the existing 5 fixtures. ← smallest
   shippable increment.
2. **Source registry** (`priv/source_repos.json`) + a loader.
3. **`add-fixtures` skill** wrapping harvest → rubric → assemble → identify →
   verify → commit, with the warm-clone/worktree mechanics. Validate end-to-end
   by producing ~5 new Plug fixtures, then scale to other service-free repos.
4. (Optional) Parallelize the candidate loop via Workflow worktrees.

## 8. Acceptance criteria

- `mix swebench.harvest --repo elixir-plug/plug` returns merged, issue-linked,
  2–5-file PRs not already used, ranked, in < ~30s.
- Running the skill with target N produces N fixtures that **all** pass
  `mix swebench.prepare_fixture` (gold resolves, empty does not), each with a
  real `source_issue`, and a report of rejected candidates with reasons.
- The `:real_repo` suite stays green after the new fixtures land.
