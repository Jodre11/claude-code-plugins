# Portability: the suite on a machine that isn't the author's

Status: reviewed 2026-11-29 (three-lens spec panel), amended with the owner's calls on fork PRs and the guard.
Step 5 of the code-review-suite overhaul, after the thin suite (step 4b, PRs #149–#155).

## Goal

Someone who installs `code-review-suite` from a shared marketplace, on a machine with none of the author's
`~/.claude` hooks or settings, gets the same review the author gets once they have applied the fixes
`/review-doctor` prints: every specialist runs or says why it didn't, reviewers stay read-only, temp files land in
one session directory, and the suite never itself runs a tool that loads code from a fork PR's head.

## Background: what breaks on a clean machine today

Checked against main at 011acd9.

1. **Session temp dir.** The pipeline takes the temp path from the `CLAUDE_SESSION_ID=` / `CLAUDE_TEMP_DIR=` lines
   the author's SessionStart hook (`~/.claude/hooks/session-init.sh`) injects, and Step 3.6 and
   `address-pr-comments` use `$CLAUDE_TEMP_DIR` in Bash, which works only because that hook exports it through
   `CLAUDE_ENV_FILE`. Without the hook the path is undefined. (The 2026-11-25 eval spike fell back to `$TMPDIR` for
   a different reason: its sandbox denies `/tmp/claude-*`.)
2. **Read-only reviewers.** The hook that denies mutating git to `*-reviewer` agents is
   `~/.claude/hooks/reviewer-guard.sh`, outside the plugin. On a stock machine the permission rules already stop a
   background reviewer running a command nobody allowed, so the gap is narrower than "read-only by prompt only":
   the guard matters under broad `Bash(git:*)` allow rules, bypass mode, or `dontAsk` with Bash allowed.
3. **Engine permissions in background subagents.** The README tells the user to pre-authorise `ruff`, `eslint`,
   `trivy`, `jb` and `housekeeper-freshness` in "`hooks/allow-permissions.sh` and `permissions.allow`". The first is
   the author's private hook.
4. **Durable log plugin SHA.** Step 3.6 runs `git -C "{plugin-marketplace-dir}" rev-parse`, a placeholder nothing
   defines. The installed plugin lives in `~/.claude/plugins/cache/<marketplace>/code-review-suite/<12-hex>/`, which
   is not its own git repo (and when `~/.claude` is one, `git rev-parse` there returns `~/.claude`'s commit).
5. **Housekeeper Python gate.** The agent skips the whole housekeeper unless `import tomllib` works (Python 3.11+).
   macOS ships Python 3.9.6. The engine compiles and runs on 3.9; only `pyproject.toml` parsing needs `tomllib`, and
   the engine already returns no PyPI findings without it.
6. **GitHub API rate limit.** The engine calls `api.github.com/repos/<action>/releases/latest` unauthenticated:
   60 requests an hour per IP. On a company network many developers share one IP.
7. **Fork PRs run the fork's code.** In the plugin-owned worktree of a PR head, the eslint specialist resolves its
   binary from the head's `node_modules/.bin/` first (`agents/eslint-reviewer.md:35-39`) and ESLint loads the head's
   `eslint.config.js`; `jb inspectcode` evaluates the head's MSBuild files, whose targets can run commands.
8. **Includes by reference.** `review-gh-pr` and `address-pr-comments` say "Follow the instructions in
   `includes/pr-arg-validation.md`" and "`includes/gh-jq-pitfalls.md`". Agents skip referenced files (the reason the
   generated regions exist), and the argument validation is a security check.
9. **Prerequisites.** `jq` is used by the hooks and `address-pr-comments` but not listed; without it the reviewer
   guard cannot read `agent_type` and silently does nothing. No minimum Claude Code version is stated; the suite
   needs the Workflow tool, plugin `dependencies`, and the bundled `/code-review` JSON output review-core parses
   (verified on 2.1.332).
10. **Author IDs.** `includes/finding-schema.json` has `$id: https://jodre11.plugins/...`.

## Decisions

1. **Temp dir: the hosts derive it; no hook.** Claude Code substitutes `${CLAUDE_SESSION_ID}` in plugin skill
   bodies (documented) and, per the 2.1.332 binary, in command bodies. Each host sets `$RESOLVED_TEMP_DIR` to
   `/tmp/claude-${CLAUDE_SESSION_ID}/` and passes the literal path everywhere it goes today. `review-diff` and
   `review-worktree`, which already take the dir as an argument, create it with mode 0700 and refuse it when the leaf
   is a symlink or another user owns it (`/tmp` itself is a symlink on macOS, so only the leaf is tested).
   `durable-log-gate.sh` already rebuilds the same path from the hook's stdin `session_id`. The `/tmp/claude-<sid>`
   root is kept: the gate and the author's temp-path guard both expect it. *Fallback* if spike S1 fails for
   commands: a plugin SessionStart hook that injects the path, parsed without `jq`.
2. **Reviewer guard: the plugin owns it.** `hooks/reviewer-guard.sh` and `hooks/_lib.sh` are copied from the
   public `claude-settings-template` seed (the generic copy; the author's `~/.claude/hooks/_lib.sh` already differs
   from it at line 292) and registered in the plugin's `hooks.json` for PreToolUse(Bash). In the plugin copy the
   dead `code-analysis` type match goes and the deny message stops citing `includes/specialist-context.md`, which
   the plugin no longer has. Then `reviewer-guard.sh` and its test are removed from `~/.claude` (direct to `main`)
   and from the seed (a PR), so one guard exists. `_lib.sh` stays shared by the author's other hooks; the plugin's
   copy is synced from the seed by hand, and its header says so.
3. **Engine permissions: documented, not granted.** The plugin ships no hook that answers `allow` for engine
   commands, because a plugin hook that allows overrides the user's own rules. `/review-doctor` prints the rules to
   add. A missing rule already shows up as a skipped specialist in the receipt.
4. **Fork PRs: skip the specialists that load head code.** When `gh pr view --json isCrossRepository` is true,
   review-core does not dispatch the eslint specialist (ESLint and Biome both resolve binaries from the head tree)
   or jbinspect, and records each with the status `skipped (fork PR: the tool would run the PR's code)`. ruff,
   trivy, the housekeeper and native still run. There is no setting to turn this off: to lint a fork you trust,
   check it out and run `/pre-review`, which reviews your own working tree and is unaffected. The README's security
   section names the residual risk: native and the static reviewers still read hostile content with Bash
   available, and what bounds a prompt injection there is the user's permission rules.
5. **CLI version: in the README and `/review-doctor`.** The minimum is 2.1.332, the version the thin suite was
   verified on. The hosts add no warning: the receipt already stamps the version, and a real incompatibility
   surfaces as "native did not run".
6. **Plugin SHA in code.** `durable-log-write` works out the plugin version from its own path: the cache
   directory's 12-hex name when the plugin root has one; else `git rev-parse --short HEAD` when the work-tree's top
   level holds `plugins/code-review-suite/.claude-plugin/plugin.json` (a `--plugin-dir` dev run); else `unknown`.
   The `{plugin-marketplace-dir}` placeholder and the `--plugin-sha` argument go.
7. **GitHub token.** The engine uses `GH_TOKEN` or `GITHUB_TOKEN` when set, else `gh auth token --hostname
   github.com` when `gh` is installed. It sends the token only to `api.github.com`, never forwards it on a redirect
   to another host, retries a 401 unauthenticated, and never prints or logs it.

## Design

### Spike S1 (before PR 1)

A throwaway plugin with one skill and one command whose bodies print `${CLAUDE_SESSION_ID}`, loaded with
`--plugin-dir`. Pass: both print the session ID. If the command prints the literal placeholder, PR 1 uses decision
1's fallback hook.

### PR 1: runs without the author's hooks

- Temp dir per decision 1. Every consumer moves to the literal `$RESOLVED_TEMP_DIR`:
  - `review-pipeline.md` Phase -0.5, Step 2.85 and Step 2.9 (and their rendered copies), including the stale
    "`CLAUDE_TEMP_DIR` is not exported to Bash subprocesses" note;
  - both hosts' Step 3.6 (`bundle-log.json`, the breadcrumb, `tokens.jsonl`), which use `$CLAUDE_TEMP_DIR` in Bash;
  - `commands/address-pr-comments.md` step 8.1's per-reply work directories;
  - the `$CLAUDE_TEMP_DIR` in `hooks/durable-log-gate.sh`'s block reason.
- Reviewer guard per decision 2, plus the out-of-repo removals.
- `durable-log-write` per decision 6; both hosts drop `$PLUGIN_SHA`.

### PR 2: fork PRs

- `review-gh-pr` Stage 1 adds `isCrossRepository` to its `gh pr view`; Step 3.5 passes `forkHead` to review-core.
- review-core applies decision 4 before dispatch. A skipped specialist counts as not run, never as clean, in the
  receipt and the log.
- README security section per decision 4.

### PR 3: housekeeper on stock Python

- The agent's gate becomes `python3` ≥ 3.9.
- The engine, not the agent, reports `pyproject.toml dependencies not checked (Python 3.11+ needed)` whenever a
  `pyproject.toml` is in its PyPI scope (a changed `.py` pulls in its nearest-ancestor project) and `tomllib` is
  missing.
- The GitHub token per decision 7.

### PR 4: prompts and prerequisites

- `pr-arg-validation.md` and `gh-jq-pitfalls.md` become `BEGIN SOURCE` files, inlined into their two hosts as
  generated regions; the "Follow the instructions in" lines go.
- `finding-schema.json` `$id` becomes `urn:code-review-suite:finding-schema`.
- README prerequisites: `jq` (the reviewer guard needs it), Claude Code 2.1.332 or later, Python 3.9+ (3.11+ for
  `pyproject.toml`), and the install line as `code-review-suite@<marketplace>` with this marketplace's name as the
  example.

### PR 5: `/review-doctor` and the config reference

- `/review-doctor` (`commands/review-doctor.md`; the built-in `/doctor` owns the bare name) runs
  `bin/review-doctor`, read-only, and prints one line per check with `ok`, `missing` or `warn` and the fix:
  - Claude Code version against the minimum;
  - `git`, `gh` and `gh auth status`, `jq` (named as the reviewer guard's dependency), `python3` version;
  - each optional engine (`ruff`, `eslint`/`biome`, `trivy`, `jb`) on `PATH`;
  - a `skillOverrides` entry that makes `code-review` user-invocable-only (native cannot run);
  - the session temp dir is writable (the command passes the path).
- It then prints, unconditionally, the `permissions.allow` rules the background specialists need. It does not try
  to decide whether the user's existing rules cover them. ESLint and Biome run by absolute path when the project
  has its own `node_modules`, so the doctor prints a rule naming each binary it finds, on `PATH` and in the repo it
  runs from; a project-local binary in another repo needs the doctor run there.
- README: a configuration reference for `.claude/code-review.toml` (`orchestration.full_log`,
  `orchestration.analysis_only`) and the retired keys. It says that `~/.claude/code-review.toml` is the plugin's
  own config, so `--setting-sources` does not exclude it, and it has a "`/pre-review` is missing" entry: run with
  `--debug` and look for `dependency-unsatisfied` (`/review-doctor` cannot report a suite that did not load).
- Added after the first acceptance run (see Acceptance): in `--permission-mode default` the review prompted even
  with every tool rule allowed. The causes, and what PR 5 does about each:
  - The agents and the pipeline compose compound commands (`…; echo "exit=$?"`, `$(git rev-parse HEAD)`,
    `cd … &&`, pipes). Claude Code checks each part, so any part no rule covers prompts. The author's own Bash
    hook normally forces plain commands, which hid this. PR 5 adds a mandate to the pipeline and to every agent:
    one plain command per Bash call, with no `;`, `&&`, `|`, `$(…)` or `cd`. Each agent keeps its current command
    line, and `/review-doctor` prints rules pinned to its fixed prefix. A rule's trailing `*` also accepts extra
    flags; the doctor's notes say so. `bin/` wrappers that take only file paths, so that `*` can only match paths,
    are deferred to #165 (owner's decision, 2026-11-29). #165 closed it without wrappers: every analyser
    honours `--`, so each agent puts `--` before its paths and the doctor's rules end in `-- *`.
  - The session temp dir `/tmp/claude-<sid>/` is outside the workspace, so reading and writing it prompts, and the
    session ID changes every run. `/review-doctor` prints Read and Edit rules for it, in both the `/tmp` and
    `/private/tmp` forms.
  - `claude --version` and the read of `~/.claude/code-review.toml` prompt. `/review-doctor` prints rules for
    both.
  - The doctor prints no rule for `/review-gh-pr`'s `git -C <repo> fetch origin <base>`: git parses options after
    the remote, so any rule that matched it would also admit `--upload-pack=<cmd>`. PR reviews ask for it once,
    beside the `gh api` posts that ask by design. It allows only the exact `git fetch` that `/pre-review` runs.
    #165 moved the PR base fetch into `review-worktree fetch-base`, which checks the branch name, so it no longer
    asks.

## Acceptance

After PRs 1–3 merge, the owner runs one review in a session that loads no user settings
(`claude --setting-sources project,local --plugin-dir plugins/code-review-suite`, from a throwaway fixture repo),
so none of the author's hooks or permission rules apply. The fixture repo's `.claude/settings.json` holds exactly
the rules `/review-doctor` prints, and the fixture changes a Python file, a JS file with a PATH ESLint, and a
workflow. Pass: the receipt shows native, ruff, eslint and the housekeeper `ok`; `/hooks` lists the plugin's
reviewer guard; every temp file is under `/tmp/claude-<sid>/`. No eval spend: `claude plugin eval` cannot host
this check (its child has no network, cannot write `/tmp/claude-*`, and allows all Bash). Fork mode and the guard's
denials are covered by unit tests, not a live fork PR.

The first run (2026-11-29) passed the receipt, `/hooks` and temp-dir checks, and taught three things the run
itself needs:

- The fixture's `.claude/settings.json` also enables `reply-fit` under `enabledPlugins`. The suite declares it as a
  dependency, and without the `user` source Claude Code disables the suite with no visible error.
- Pass `--permission-mode default`. A launcher or settings default of `auto` approves whatever the rules miss, so
  the run proves nothing about them. In default mode the run must finish with no permission prompt; the first run
  did not (see PR 5).
- The fixture needs no remote: `/pre-review` stopped on a repo without a GitHub origin until #163 limited the
  `owner/repo` lookup to PR mode.

The default-mode run is repeated after PR 5 merges, with the fixture's rules replaced by what `/review-doctor`
prints. It is PR 5's only validation: no eval spend (owner's decision, 2026-11-29). Pass: the same receipt, and no
permission prompt from start to finish.

## Tests

- `review-diff` / `review-worktree`: create the temp dir 0700, refuse a leaf symlink and a foreign-owned dir.
- The plugin guard: the seed's `reviewer-guard.test.sh` cases against the plugin copy, with the type list updated.
- review-core: `forkHead` skips eslint and jbinspect and keeps ruff, trivy, the housekeeper and native; the receipt
  shows both skips with the reason.
- `durable-log-write`: SHA from a 12-hex cache dir, from this repo's work-tree, `unknown` inside an unrelated git
  repo (the `~/.claude` case).
- Engine: token from env, from `gh`, absent; a 401 retries without it; never in output; not forwarded on a
  redirect to another host; the `tomllib`-missing note.
- `review-doctor`: each check against a fixture HOME.
- `tests/lib/test_render_includes.sh` lists the two new source/host pairs, and `render-includes.py --check` passes.
- PR 5: `test_render_includes.sh` lists `includes/plain-commands.md` in the pipeline and every Bash-running agent.

## PR order

0. Housekeeping: Actions and runners checked at PR 1 time (Dependabot covers Actions weekly); none expected.
1. Spike S1, then PR 1, then PRs 2–5 in any order. The acceptance run follows PR 3.

## Assumptions

- `isCrossRepository` is the trust boundary: a same-repo branch comes from someone with write access.
- Linux and macOS only, with `/tmp` writable. A sandbox that denies `/tmp/claude-*` is out of scope;
  `/review-doctor` reports it.
- `--setting-sources project,local` still authenticates the owner's Bedrock session; if not, the acceptance run
  uses a throwaway `HOME` with only the provider settings.

## Out of scope

- Retiring or flipping `reviewer-dispatch-observe.sh` (observe-only since the Workflow migration).
- Windows support, and any change to what the reviews find.
- The backlog in the overhaul plan (atomic posting, incremental re-review, suggestion blocks and the rest).
