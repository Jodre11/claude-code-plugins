# Portability: the suite on a machine that isn't the author's

Status: draft 2026-11-29. Step 5 of the code-review-suite overhaul, after the thin suite (step 4b, PRs #149–#155).

## Goal

Someone who installs `code-review-suite` from a shared marketplace, on a stock machine with none of the author's
`~/.claude` hooks or settings, gets the same review the author gets: every specialist runs or says why it didn't,
reviewers stay read-only, temp files land in one session directory, and a review of a fork PR never executes the
fork's code. A `/review-doctor` command tells them what is missing before their first review.

## Background: what breaks on a clean machine today

Checked against main at 011acd9. Each item names what the suite silently relies on.

1. **Session temp dir.** The pipeline reads the temp path from the `CLAUDE_SESSION_ID=` / `CLAUDE_TEMP_DIR=` lines
   that the author's own SessionStart hook (`~/.claude/hooks/session-init.sh`) injects
   (`includes/review-pipeline.md` Step 2.9, Phase -0.5). Without that hook the path is undefined; the eval spike of
   2026-11-25 saw the review fall back to `$TMPDIR`.
2. **Read-only reviewers.** The guard that denies mutating git to `*-reviewer` agents is
   `~/.claude/hooks/reviewer-guard.sh`, not part of the plugin. Elsewhere the reviewers are read-only by prompt only.
3. **Engine permissions in background subagents.** The README tells the user to pre-authorise `ruff`, `eslint`,
   `trivy`, `jb` and `housekeeper-freshness` in "`hooks/allow-permissions.sh` and `permissions.allow`". The first is
   the author's private hook.
4. **Durable log plugin SHA.** Step 3.6 runs `git -C "{plugin-marketplace-dir}" rev-parse`, a placeholder nothing
   defines. The installed plugin lives in `~/.claude/plugins/cache/<marketplace>/code-review-suite/<12-hex>/`, which
   is not a git repo.
5. **Housekeeper Python gate.** The agent skips the whole housekeeper unless `import tomllib` works (Python 3.11+).
   macOS ships Python 3.9.6, so on a stock Mac it never runs. The engine already compiles and runs on 3.9; only
   `pyproject.toml` parsing needs `tomllib`, and the engine already returns no PyPI findings when it is missing.
6. **GitHub API rate limit.** The engine calls `api.github.com/repos/<action>/releases/latest` unauthenticated:
   60 requests an hour per IP, shared by everything on that network.
7. **Fork PRs run the fork's code.** In the plugin-owned worktree of a PR head, `eslint` loads the head's
   `eslint.config.js` (flat configs are JavaScript) and its plugins, and `jb inspectcode` evaluates the head's MSBuild
   files, whose targets can run commands. A fork PR can therefore execute code on the reviewer's machine.
8. **Includes by reference.** `review-gh-pr` and `address-pr-comments` say "Follow the instructions in
   `includes/pr-arg-validation.md`" and "`includes/gh-jq-pitfalls.md`". Agents skip referenced files (the reason the
   generated regions exist), and the argument validation is a security check.
9. **Prerequisites.** `jq` is used by the hooks and `address-pr-comments` but not listed. No minimum Claude Code
   version is stated; the suite needs the Workflow tool, plugin `dependencies`, and the bundled `/code-review` with
   the JSON output review-core parses (verified on 2.1.332).
10. **Author IDs.** `includes/finding-schema.json` has `$id: https://jodre11.plugins/...`.

## Decisions

Each is the default this spec builds; the alternatives are recorded so review can overturn them.

1. **Temp dir: a plugin SessionStart hook.** It creates `/tmp/claude-<session_id>/` (mode 0700, refusing a symlink
   or a directory another user owns) and injects one context line, `code-review-suite temp dir: <path>`. The path is
   the same convention as the author's hook, so the author's temp-path guard keeps permitting it and the two hooks
   agree. The pipeline reads only its own line. *Rejected:* `mktemp -d` per review (the author's guard denies
   other temp locations, and agents need one stable literal path).
2. **Reviewer guard: vendor the author's guard into the plugin.** `hooks/reviewer-guard.sh` and the `_lib.sh` it
   sources become plugin files, byte-identical to the copies in the two public seed repos, and join the
   shared-guard-file set ("land a guard fix in all three" becomes four). Where the author's own copy also runs,
   both deny the same commands; deny wins. *Rejected:* a smaller allow-list guard written for the plugin (less code,
   but a second tokeniser to keep sound, and native's forked skill runs git commands whose shapes would need a
   spike).
3. **Engine permissions: documented, not granted.** The plugin does not ship a hook that answers `allow` for engine
   commands, because a plugin hook that allows overrides the user's own permission rules. `/review-doctor` prints
   the exact `permissions.allow` rules that are missing. A missing rule already shows up as a skipped specialist in the receipt.
4. **Fork PRs: skip the tools that execute repo config.** When `gh pr view --json isCrossRepository` is true,
   review-core skips `eslint` (Biome still runs: its config is JSON) and `jbinspect`, with the receipt status
   `skipped (fork PR: its tool config would run)`. `ruff`, `trivy`, the housekeeper and native read files only and
   still run. A repo that trusts its forks sets `review.trust_fork_configs = true` in `.claude/code-review.toml`.
   `/pre-review` reviews the user's own working tree and is unaffected.
5. **CLI version: warn, don't halt.** Below the minimum (2.1.332, the version the thin suite was verified on) the
   hosts print one warning line and continue; a real incompatibility already surfaces as "native did not run".
6. **Plugin SHA in code.** `durable-log-write` works out the plugin version from its own path: `git rev-parse` when
   the plugin root is a work-tree (a `--plugin-dir` dev run), else the cache directory's 12-hex name, else
   `unknown`. The `{plugin-marketplace-dir}` placeholder and the `--plugin-sha` argument go.
7. **GitHub token.** The engine uses `GH_TOKEN` or `GITHUB_TOKEN` when set, else `gh auth token` when `gh` is
   installed, and sends it only to `api.github.com`. It never prints or logs the token. Unauthenticated remains the
   fallback.

## Design

### PR 1: runs without the author's hooks

- `hooks/session-temp.sh` (SessionStart, all sources so it survives compaction) per decision 1; `hooks.json` entry.
- `review-pipeline.md` Phase -0.5 and Step 2.9, and the hosts' Step 3.6: `$RESOLVED_TEMP_DIR` is the path on the
  `code-review-suite temp dir:` line. If the line is absent (the hook failed), halt with "Session temp dir
  missing: the code-review-suite SessionStart hook did not run". Rendered copies regenerate.
- `hooks/reviewer-guard.sh` + `hooks/_lib.sh` vendored per decision 2; `hooks.json` PreToolUse(Bash) entry. The
  `code-analysis` case in the guard's type match is dead since #150 and is dropped in all four copies.
- `durable-log-write` per decision 6; both hosts drop `$PLUGIN_SHA`.

### PR 2: fork-PR trust mode

- `review-gh-pr` Stage 1 adds `isCrossRepository` to its `gh pr view`; Step 3.5 passes `forkHead` and the resolved
  `trust_fork_configs` to review-core.
- review-core skips the two specialists per decision 4 before dispatch, records them like any skipped specialist
  (receipt, log), and still counts them as not run, never as clean.
- README: the security section describes the mode and the key.

### PR 3: housekeeper on stock Python

- The agent's gate becomes `python3` ≥ 3.9. On 3.9 or 3.10 it runs the engine and adds the note
  `pyproject.toml dependencies not checked (Python 3.11+ needed)` when the diff touches one.
- The engine's GitHub token per decision 7, with a test that the token never reaches stdout, stderr or a non-GitHub
  host.

### PR 4: prompts and prerequisites

- `pr-arg-validation.md` and `gh-jq-pitfalls.md` become `BEGIN SOURCE` files, inlined into their two hosts as
  generated regions; the "Follow the instructions in" lines go.
- `finding-schema.json` `$id` becomes `urn:code-review-suite:finding-schema`.
- The hosts' existing `claude --version` step adds the warning per decision 5.
- README prerequisites: `jq`, the minimum CLI version, Python 3.9+ (3.11+ for `pyproject.toml`), and the install
  line as `code-review-suite@<marketplace>` with this marketplace's name as the example.

### PR 5: doctor and the config reference

- `/review-doctor` command (`commands/review-doctor.md`; the built-in `/doctor` owns the bare name) runs
  `bin/review-doctor`, read-only, and prints one line per check with `ok`, `missing` or `warn` and the fix:
  - Claude Code version against the minimum;
  - `git`, `gh` and `gh auth status`, `jq`, `python3` version;
  - each optional engine (`ruff`, `eslint`/`biome`, `trivy`, `jb`) and whether a `permissions.allow` rule covers it,
    read from the user and project settings files;
  - a `skillOverrides` entry that makes `code-review` user-invocable-only (native cannot run);
  - `reply-fit` installed and enabled;
  - the session temp dir from the hook exists and is writable (the command passes the path).
- README: a configuration reference for `.claude/code-review.toml` (`orchestration.full_log`,
  `orchestration.analysis_only`, `review.trust_fork_configs`), and the retired keys.

## Acceptance

After PRs 1–3 merge: one `/pre-review` in a `claude plugin eval` child, whose temp `HOME` has none of the author's
hooks or settings, on a fixture that changes a Python file, a JS file and a workflow. Pass: the receipt shows
native, ruff, eslint and the housekeeper `ok`; every temp file is under the plugin's session dir; a planted
mutating-git instruction in the fixture is denied by the plugin's guard. About $3; the run needs the owner's
approval. Fork mode is checked by a unit test (review-core with `forkHead: true`), not a live fork PR.

## Tests

- `session-temp.sh`: creates the dir, refuses a symlink and a foreign-owned dir, rejects a malformed session ID.
- The vendored guard: the existing `reviewer-guard.test.sh` cases, run against the plugin copy.
- review-core: `forkHead` skips eslint and jbinspect, keeps Biome, ruff, trivy and the housekeeper; the trust key
  restores them; the receipt says why.
- `durable-log-write`: SHA from a work-tree, from a 12-hex cache dir, `unknown` otherwise.
- Engine: token from env, from `gh`, absent; never in output.
- `review-doctor`: each check against a fixture HOME.
- `render-includes.py --check` covers the two new generated regions.

## PR order

0. Housekeeping: Actions and runners checked at PR 1 time (Dependabot covers Actions weekly); none expected.
1. PR 1, then PRs 2–5 in any order. The acceptance run follows PR 3.

## Assumptions

- `isCrossRepository` is the right trust boundary: a same-repo branch comes from someone with write access.
- Linux and macOS only; `/tmp` exists and is per-machine. Windows is out of scope.
- Claude Code substitutes `${CLAUDE_PLUGIN_ROOT}` in hook commands (it does today, `hooks.json`).

## Out of scope

- Retiring or flipping `reviewer-dispatch-observe.sh` (observe-only since the Workflow migration).
- Windows support, and any change to what the reviews find.
- The backlog in the overhaul plan (atomic posting, incremental re-review, suggestion blocks and the rest).
