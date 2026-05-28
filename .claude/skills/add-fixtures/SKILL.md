---
name: add-fixtures
description: >-
  Add N new SWE-bench-Elixir fixtures from a source repo's merged PRs. Use when
  asked to "add fixtures", "harvest fixtures", "find more benchmark instances",
  or grow the corpus for a given repo. Drives the harvest -> judge -> scaffold ->
  derive -> validate -> commit loop until N fixtures pass validation.
---

# Adding fixtures

Goal: add a target number `N` of **validated** fixtures from a source repo,
each backed by a real linked issue, touching a few files, with an empirically
derived `fail_to_pass` set and a thoughtfully chosen `pass_to_pass` set.

The mechanical stages are mix tasks; your job is the **judgment** in step 2 and
the `pass_to_pass` choice in step 5. The validation gate (step 6) is ground
truth — never hand-edit a fixture to make it "look" valid; if it fails the gate,
fix the inputs or discard it.

## Preconditions

- `gh auth status` succeeds (GitHub API access).
- The repo is in `priv/source_repos.json`. If not, add an entry (otp/elixir/
  services) first. If its `services` list is non-empty (e.g. Ecto, Oban), the
  grader cannot validate it yet — **stop and tell the user**; pick a
  service-free repo instead.

## Loop (repeat until `N` fixtures are committed)

### 1. Harvest a ranked candidate queue (once per repo)

```
mix swebench.harvest --repo OWNER/NAME --limit <~3*N> --out tmp/candidates.json
```

If it returns far fewer than `N` candidates, raise `--limit` (low-yield repos
have many PRs with no linked issue). Read `tmp/candidates.json`; work top-down
by `score`.

### 2. Judge each candidate (this is the part only you can do)

Open the PR and its linked issue (`gh pr view <pr> --repo R`, `gh issue view
<issue> --repo R`). **Skip** the candidate if any of these hold:

- The "issue" is really a feature/PR-description, not a user-facing bug or
  behaviour report. (Reproduction steps / a real complaint = good.)
- The patch entangles unrelated changes, is a pure refactor/rename, or has no
  meaningful **new** test (a test edit that only adjusts existing assertions is weak).
- The issue text leaks the answer ("the fix is to change `lib/x.ex` line 12").
- The fix depends on other unmerged PRs at `base_commit`.

Prefer small, self-contained bug fixes with a tight new test. When in doubt, skip
— a smaller high-quality corpus beats a noisy one.

### 3. Scaffold

```
mix swebench.scaffold --repo OWNER/NAME --pr <pr> [--difficulty easy|medium|hard]
```

Writes `priv/fixtures/instances/<id>/` with `gold.patch`, `test.patch`, and a
draft `instance.json` (issue title/body verbatim, versions from the registry,
`fail_to_pass`/`pass_to_pass` empty, `verification_status: "draft"`). Note the
assigned `<id>`.

### 4. Prepare + derive fail_to_pass

```
mix swebench.prepare_fixture <id> --no-validate     # clone + deps
mix swebench.derive_tests <id>                       # run tests, fill fail_to_pass
```

`derive_tests` runs the touched test files without then with the fix and writes
the tests that newly pass. If it derives **0**, the candidate is broken (bad base
commit, patch split, or the test isn't actually new) — discard and move on.

### 5. Choose pass_to_pass + rationale (judgment)

Pick 2–4 **pre-existing** tests in the same test file(s) that exercise the same
surface the fix touches — they guard against the fix regressing nearby behavior.
Use post-`test.patch` line numbers (apply the test patch in the prepared
`repo/` to read them). Write them into `instance.json` along with a one-sentence
`pass_to_pass_rationale` explaining why those tests guard this change. Set
`difficulty` if not already.

### 6. Validate (ground-truth gate)

```
mix swebench.prepare_fixture <id>
```

Must print `OK  gold resolves, empty does not`. If it fails:
- gold didn't resolve → wrong base commit, bad patch split, or wrong
  pass_to_pass line numbers — investigate or discard.
- empty resolved → the test patch doesn't actually depend on the fix — discard.

On success, set `verification_status: "verified"`.

### 7. Commit

Commit the new fixture (`instance.json`, `gold.patch`, `test.patch` — the
`repo/` clone is gitignored). One commit per fixture or a batch, e.g.:

```
git add priv/fixtures/instances/<id>
git commit -m "Add <id> fixture (<repo>#<pr> -> issue #<issue>)"
```

## Report

When done, summarize: which `<id>`s were added (with PR/issue links), and which
candidates you skipped and why. If you fell short of `N`, say so and whether
harvesting deeper (`--limit`) or another repo is the next move.

## Scaling notes

- Candidates are independent; if processing many, the per-candidate prepare/
  derive can be parallelized with `git worktree`, or promoted to a Workflow with
  `isolation: 'worktree'`. Only worth it for large batches.
- Dedup is automatic — `harvest` excludes PRs/issues already used by existing
  fixtures, so re-running it never re-proposes committed work.
