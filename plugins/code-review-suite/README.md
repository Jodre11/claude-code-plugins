# Code Review Plugin

Reviews a change with Claude Code's bundled `/code-review` and a set of deterministic static
analysers, and posts the result as one marked review with a verdict. Includes a PR review
skill and commands for pre-review analysis and addressing PR comments.

### CI status

**CI status (PR mode only):** before any review runs, the pipeline fetches `gh pr checks`.
Any check that is not green and settled — a failure, a time-out, or one still pending or in
progress — halts the review, with no acknowledge-to-proceed path. `CANCELLED` counts as
settled (multi-trigger workflows legitimately cancel one trigger when another takes over).
The verdict is therefore only ever computed on green CI.

### Finders

Every review runs Claude Code's bundled `/code-review` as the `native` finder, through the
`native-reviewer` agent, at the `high` effort level on the pinned range. Beside it,
conditional static analysers run by file type: `jbinspect-reviewer` (C#), `eslint-reviewer`
(JS/TS), `ruff-reviewer` (Python incl. notebooks), `trivy-reviewer` (IaC: Terraform,
Dockerfile, Kubernetes, Helm, CFN) and `housekeeper-reviewer` (dependency/version freshness
+ maintenance-health: GitHub Actions, workflow runners, npm, NuGet, Docker base images,
PyPI).

The five static-analysis specialists share the contract in
`includes/static-analysis-context.md`: the tool's severity is locked, and a `Critical` blocks
only when its rule is on the tool's `Critical-allow-list:`.

### Version-freshness rule

The `housekeeper-reviewer` verifies against the live registry that dependencies (npm,
NuGet, PyPI), GitHub Actions, runners, and Docker base images are at their latest GA
release, and flags packages the registry marks deprecated, unlisted, or yanked
(maintenance-health). Its deterministic engine
(`bin/housekeeper-freshness`) parses in-scope sources, fetches latest-GA from the
registries, and emits stale-version findings — uniform `Suggestion` severity ("staleness is
a smell, not a defect"). They render in an informational `### Dependency Freshness` table in
the review body and never affect the verdict.

## Architecture

The review pipeline (`includes/review-pipeline.md`) does inline prep, then hands every review
to the deterministic Workflow core (`workflows/review-core.js`) — the **sole orchestration
engine**. There is no inline dispatch fallback: the pipeline's Step 3.5 calls the Workflow
unconditionally, and the orchestrator only posts the sealed bundle the Workflow returns. A
plugin-shipped `PreToolUse(Agent)` hook (`hooks/reviewer-dispatch-observe.sh`) logs any
main-session reviewer dispatch in observe mode, making the single-path guarantee measurable.
A plugin-shipped `PreToolUse(Bash)` hook (`hooks/reviewer-guard.sh`, which needs `jq`) denies
mutating git, and commands that would hide it, to every `*-reviewer` agent, whichever plugin
ships it. Every temp file a review writes goes under
`/tmp/claude-<session-id>/`, which the hosts take from the session ID Claude Code substitutes
into their text.

1. **Inline prep** — target repository, ephemeral worktree (PR mode), branch freshness, the
   Phase 0.6 CI status gate, base branch determination, diff measurement and file-type
   detection. Step 3.5 builds the native target (repo path and pinned range) from those
   validated values.
2. **Dispatch** — `review-core` runs `native` and the selected static analysers in parallel.
   The native result is text ending in a fenced JSON array; code parses and checks it, and
   any failure means native did not run.
3. **Assemble** — code maps native's severities (`important` → Important and blocking, `nit`
   → Suggestion, `pre_existing` → Suggestion annotated pre-existing), drops a native finding
   that cites a `CLAUDE.md` outside the reviewed repository, demotes a static `Critical` that
   is not allow-listed, anchors every finding to the diff, and computes the verdict
   (`includes/verdict-rubric.md`): `NONE` when native did not run, `REQUEST_CHANGES` on any
   blocking finding, otherwise `APPROVE`.
4. **Output** — the review body (PR mode) and the pre-review report (local mode) are
   assembled in code. Findings on the same file within three lines merge into one inline
   comment and one index line, so the author sees one thread per issue.
5. **Wording pass** — once the verdict is fixed, a `comment-editor` agent rewords native's
   surfaced findings to the rules in `includes/comment-voice.md`. Code guards keep the
   original text of any field whose rewrite drops a code span, `path:line` reference, URL,
   code block or number, grows by more than 10%, or adds a number, verdict word or severity
   word. Static-analysis findings keep the tool's text. Every comment and review body the
   suite posts ends with the hidden marker `<!-- code-review-suite -->`, which
   `/address-pr-comments` and self-re-review detection use to tell the suite's posts from the
   user's own.
6. **Re-review** — when `/review-gh-pr` finds its own earlier review on the PR, it reruns the
   whole pipeline scoped to the lines changed since then: a finding on code the last review
   already saw is not posted unless it is Critical or restates an earlier blocking comment whose
   line is unchanged (then it blocks), a finding beside one of its open threads becomes a reply
   (or is absorbed) instead of a new thread, three `thread-judge` agents decide which earlier
   threads are fixed (unanimity, citing changed lines), and an earlier blocking thread still
   open keeps the verdict at `REQUEST_CHANGES`.

`orchestration.review_mode`, `orchestration.panel_size`, `review.anthropic_specialist` and
the `intent.*` keys are retired: the pipeline prints one notice per config file that still
sets them, then ignores them.

## Agents

| Agent | Focus |
|---|---|
| `native-reviewer` | Runs Claude Code's bundled `/code-review` on the pinned range and returns its text unchanged (dispatched by `review-core` only) |
| `jbinspect-reviewer` | JetBrains InspectCode static analysis for C# (conditional — `.cs` files only) |
| `eslint-reviewer` | ESLint or Biome static analysis for JS/TS (conditional — `.js`/`.jsx`/`.mjs`/`.cjs`/`.ts`/`.tsx`/`.mts`/`.cts`/`.vue`/`.svelte` files only) |
| `ruff-reviewer` | Ruff static analysis for Python (conditional — `.py`/`.ipynb` files only; notebooks on Ruff ≥ 0.6.0) |
| `trivy-reviewer` | `trivy config` IaC security analysis (conditional — Terraform / Dockerfile / Kubernetes / Helm / CFN files only) |
| `housekeeper-reviewer` | Dependency/version freshness + maintenance-health — flags GitHub Actions, workflow runners, npm, NuGet, Docker base images, and PyPI packages behind latest GA or marked deprecated/unlisted/yanked (conditional — workflows + `package.json` + `*.csproj`/`*.props` + `pyproject.toml`/`requirements*.txt` + Dockerfiles; registry-backed deterministic engine) |
| `comment-editor` | Rewords native's surfaced findings to the comment-voice rules without changing what they say; guarded in code (no tools beyond `Read`; dispatched by `review-core` only) |
| `thread-judge` | On a re-review, judges whether the head now does what each of the suite's earlier comments asked; three seats, unanimity for fixed (`Read`, `Grep`, `Glob` only; dispatched by `review-core` only) |

## Skill

- **review-gh-pr** — Review a GitHub PR and post one marked review with inline comments.
  Usage: `/review-gh-pr <pr-number-or-url>`

## Commands

- **pre-review** — Analyse local changes before creating a PR. Usage: `/pre-review [base-branch | EMPTY_TREE] [Path scope: <pathspec>]`
- **address-pr-comments** — Fetch unresolved PR comments and address them systematically. Each
  reply is fitted with the `reply-fit` plugin before anything is posted. The suite's own
  marker-bearing comments are addressed even though they are posted under your login; add
  `--include-self` to address every comment and review body you posted.
  Usage: `/address-pr-comments <pr-number-or-url> [--include-self]`
- **review-doctor** — Read-only setup check: Claude Code version, `git`, `gh` and its sign-in,
  `jq`, `python3`, the optional engines, a `skillOverrides` entry that would stop the native
  reviewer, and the session temp dir. It then prints the `permissions.allow` rules a review
  needs, as JSON to paste into a settings file; it never edits one. Run it from the repo you
  review, so a project-local ESLint or Biome gets its own rule. Usage: `/review-doctor`

## Known Limitations

- **Prompt injection surface:** The PR review skill and address-pr-comments command ingest PR
  titles, bodies, and review comment content from GitHub. Since this content is user-supplied, a
  malicious collaborator could craft adversarial instructions in PR descriptions or comments.
  Agent system prompts and user confirmation steps mitigate this, but treat all GitHub-sourced
  content with appropriate scepticism in multi-contributor repositories.
- **Fork PRs:** when a PR's head branch is in a fork (`isCrossRepository`), `/review-gh-pr` does
  not run the eslint and jbinspect specialists, because ESLint and Biome load their binaries and
  config from the head tree and `jb inspectcode` evaluates its MSBuild files, so either would
  run the PR's code. The receipt shows each as `skipped (fork PR: the tool would run the PR's
  code)`. There is no setting to turn this off: to lint a fork you trust, check it out and run
  `/pre-review`. ruff, trivy, the housekeeper and native still run. trivy loads no `trivy.yaml`
  and ruff writes no cache, so the fork's tool config cannot send a write elsewhere. They read
  the fork's content with Bash available, so what bounds a prompt injection there is your own
  permission rules; the reviewer guard denies mutating git, but it is a tripwire, not a sandbox.

## Prerequisites

- Claude Code 2.1.332 or later, with the bundled `/code-review` skill and model invocation
  enabled — no `user-invocable-only` override for `code-review` in your settings, or the
  `native-reviewer` agent cannot call it and every review runs on the static analysers alone
- `reply-fit` plugin (same marketplace) — declared in `plugin.json` `dependencies`, so it installs with the suite. It must be enabled in a settings source the session loads: Claude Code disables the whole suite while `reply-fit` is not enabled, with no error outside the `--debug` log (`dependency-unsatisfied`). A session started with `--setting-sources` that leaves out `user` does not see your user-level `enabledPlugins`; enable it in the project's `.claude/settings.json` instead (`"enabledPlugins": {"reply-fit@jodre11-plugins": true}`)
- `jq` — required by the plugin's reviewer guard (`hooks/reviewer-guard.sh`); without it the guard cannot tell a reviewer's call from any other and lets every command through, so reviewers lose their read-only check. `/review-gh-pr` also needs it to post: `bin/review-post` builds every GitHub request with it
- `gh` (GitHub CLI) — required for PR interactions; graceful fallback for base branch if absent
- `jb` (JetBrains CLI) — optional, only needed for C# InspectCode analysis
- `eslint` or `biome` — optional, only needed for JS/TS projects. The reviewer prefers project-local binaries (`<project>/node_modules/.bin/`) over global; install via the project's own `npm install` rather than globally.
- `ruff` (`brew install ruff`) — optional, only needed for Python projects. Jupyter notebooks need Ruff 0.6.0 or later; older versions review the `.py` files only.
- `trivy` (`brew install trivy`) — optional, only needed for IaC security analysis. First run on a clean machine fetches the policy DB (~10s slower); subsequent runs are fast.
- `python3` ≥3.9 (macOS ships 3.9) — required for the `housekeeper-reviewer` dependency-freshness engine (`bin/housekeeper-freshness`). Checking `pyproject.toml` dependencies needs 3.11+ (`tomllib`); on an older Python the review says which `pyproject.toml` files it did not check. Stdlib only; no pip packages. Live runs need outbound HTTPS to npm, PyPI, container registries, and the GitHub API.
- GitHub token (optional) — the engine looks up each Action's latest release on the GitHub API, which allows 60 unauthenticated requests an hour per IP address. Once that limit is hit it uses `GH_TOKEN` or `GITHUB_TOKEN` when set, otherwise `gh auth token` when `gh` is signed in, and then only for repositories GitHub reports as public, so a workflow in a fork PR cannot make the review reveal a private repository you can read. The token goes only to `api.github.com`, is not forwarded on a redirect, and is never printed.
- **Permission rules:** the specialists run in the background, where a command no rule allows is denied rather than asked, so the engines, the plugin's helpers and the session temp dir (`/tmp/claude-<session-id>/`, outside your project) need `permissions.allow` rules. Run `/review-doctor` and paste the rules it prints. Each agent runs one plain command per Bash call so that these rules can match; a batched command could not be checked against them.

## Configuration

The suite reads `.claude/code-review.toml` in the reviewed repo, then `~/.claude/code-review.toml`; the
first file that sets a key wins, so an explicit `false` in the repo overrides a `true` in your home
file. A missing or malformed file sets nothing. These files are the plugin's own: Claude Code's
`--setting-sources` flag does not exclude them.

```toml
[orchestration]
full_log = false       # true: write the full unfiltered record to ~/.claude/code-review-suite/logs/
analysis_only = false  # true: run /review-gh-pr to the end but print the report instead of posting
```

- `full_log` — the durable log is a tuning record for the suite's maintainers. Default `false`.
- `analysis_only` — lets a review run against a closed or merged PR, since nothing is posted. Default `false`.
- Retired keys: `orchestration.review_mode`, `orchestration.panel_size` and the other keys of the
  retired review engine are ignored; the review prints a note naming any it finds.

### Troubleshooting

- **`/pre-review`, `/review-gh-pr` and `/review-doctor` are missing:** the suite did not load. Start
  `claude --debug`, then look in the log it names for `dependency-unsatisfied`: `reply-fit` must be
  enabled in a settings source the session loads (see Prerequisites).
- **A review stops for approval:** run `/review-doctor` and add the rules it prints. `/review-gh-pr`
  still asks for its `git -C <worktree>` commands, its `gh api` calls and its one
  `review-post publish`, by design. A rule that matched `git -C *` would match any git command,
  and posting is outward-facing.

## Installation

Add the marketplace once, then install the suite as `code-review-suite@<marketplace>`, where
`<marketplace>` is the name the marketplace was added under (`jodre11-plugins` for this one):

    claude plugin marketplace add Jodre11/claude-code-plugins
    claude plugin install code-review-suite@jodre11-plugins
