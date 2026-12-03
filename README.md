# Claude Code Plugins

Personal plugin marketplace for [Claude Code](https://docs.anthropic.com/en/docs/claude-code).

## Plugins

| Plugin | Description |
|---|---|
| [code-review-suite](plugins/code-review-suite/) | Claude Code's bundled `/code-review` plus static analysers (ESLint, Ruff, Trivy IaC, JetBrains InspectCode, dependency freshness), posted as one marked review; PR review skill, pre-review and address-pr-comments commands |
| [web-search](plugins/web-search/) | Web search via local SearXNG — self-hosted, no API key, no tracking |
| [playwright-cli](plugins/playwright-cli/) | Browser automation via `playwright-cli` — testing, form filling, screenshots, data extraction |
| [md-to-clipboard](plugins/md-to-clipboard/) | Convert Markdown to rich text on the macOS clipboard for pasting into Teams, Slack, Outlook |
| [pdf-reader](plugins/pdf-reader/) | Extract text from any PDF — native text via poppler, scanned/image via tesseract OCR |
| [roslyn-lsp](plugins/roslyn-lsp/) | Solution-aware C# LSP via Microsoft Roslyn + ClaudeCodeRoslynLspProxy — re-host of unsafePtr/ClaudeCodeRoslynLspProxy (MIT) with locally-tuned defaults |
| [spec-review](plugins/spec-review/) | Adversarial review panel for a written spec — independent subtraction, completeness and framing reviewers between design and implementation planning |
| [reply-fit](plugins/reply-fit/) | Fit a PR, issue or chat reply to what was asked, then strip AI tells — independent fit reviewer plus a vendored humanizer ([blader/humanizer](https://github.com/blader/humanizer), MIT); embedded mode for other plugins |
| [skins](plugins/skins/) | Transcript skins for the terminal and the desktop Code tab — tool rows with icons and timings, diff, table, code and Mermaid cards, a usage band, fifteen themes; reviewed copy of [hellosverre/claude-skins](https://github.com/hellosverre/claude-skins) (MIT) with its network calls removed ([UPSTREAM.md](plugins/skins/UPSTREAM.md)) |

## Installation

Register the marketplace in `~/.claude/settings.json`, then plugins auto-update from GitHub on
each session start:

```jsonc
// ~/.claude/settings.json
{
  "enabledPlugins": {
    "code-review-suite@jodre11-plugins": true,
    "web-search@jodre11-plugins": true,
    "playwright-cli@jodre11-plugins": true,
    "md-to-clipboard@jodre11-plugins": true
  },
  "extraKnownMarketplaces": {
    "jodre11-plugins": {
      "source": {
        "source": "github",
        "repo": "Jodre11/claude-code-plugins"
      }
    }
  }
}
```

Plugins are cloned from the repo to `~/.claude/plugins/marketplaces/jodre11-plugins/`. When
commits are pushed to `main`, Claude Code pulls the changes on the next session start — no
manual reinstall required. Each plugin's `bin/` directory is added to PATH automatically.

## Prerequisites

| Plugin | Dependencies |
|---|---|
| code-review-suite | Claude Code with the bundled `/code-review` (model invocation enabled); `reply-fit` plugin (installed with it as a declared dependency); `jb` (JetBrains CLI) — optional, only for C# projects; `eslint` or `biome` (project-local via `npm install`) — optional, only for JS/TS projects; `ruff` (`brew install ruff`) — optional, only for Python projects (notebooks need Ruff 0.6.0 or later); `trivy` (`brew install trivy`) — optional, only for IaC repos |
| web-search | Docker Desktop + SearXNG container (`searxng-ctl.sh start`), `jq` (`brew install jq`) |
| playwright-cli | `playwright-cli` (`brew install playwright-cli` or `npx playwright-cli`) |
| md-to-clipboard | `pandoc` (`brew install pandoc`), `md2clip` (ships with plugin — see [setup](plugins/md-to-clipboard/README.md)) |
| adoption-glance (script) | `gh` (authenticated as repo owner), `jq` (`brew install jq`) |

## Versioning

This marketplace does not use explicit version fields in `plugin.json`. Claude Code resolves
plugin versions from the git commit SHA, so every push to `main` is automatically a new version.
Users receive updates on their next session start without any manual version bumps.

See [Version resolution](https://code.claude.com/docs/en/plugin-marketplaces#version-resolution-and-release-channels)
in the Claude Code docs for details.

## Internal tooling

- [`tests/ab/`](tests/ab/README.md) — A/B test harness for the code review suite.
  Operator-driven; runs identical inputs through the suite under different
  agent parameter configurations and captures mechanical metrics.
- [`plugins/code-review-suite/bin/review-worktree`](plugins/code-review-suite/bin/review-worktree)
  — deterministic add/remove of the ephemeral, verified worktree PR reviews run
  against. By default `review-gh-pr` cuts a worktree from the exact PR head SHA
  so concurrent reviews never collide and never analyse stale code. Pass
  `--no-worktree` in the review arguments to review in place, or a
  `Worktree: <abs-path>` line to supply an externally-owned worktree (the plugin
  then neither creates nor tears it down).
- [`scripts/adoption-glance.sh`](scripts/adoption-glance.sh) — manually-run
  GitHub-traffic adoption pulse for the marketplace repo (unique cloners, total
  clones, clones/person, viewers, stars/forks). Owner-only endpoints; requires
  an authenticated `gh` owner token and `jq`. Point-in-time glance over a 14-day
  rolling window — no storage or history.

## Licence

[MIT](LICENSE)
