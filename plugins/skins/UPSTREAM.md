# Upstream

| Field | Value |
|---|---|
| Repository | https://github.com/hellosverre/claude-skins |
| Commit | `a4cdb19de27e08f985e4842d43cd19ccda60ffea` (2026-11-22) |
| Upstream version | 0.5.16 |
| Licence | MIT ([LICENSE](LICENSE)); bundled beautiful-mermaid 1.1.3, MIT, licence in its file header |

## Left out

`.github/`, `.gitignore`, `bench/`, `scripts/` (preview generator, benchmark, and the npm build for
`hooks/vendor/mermaid-ascii.js`), `docs/brand/`, `docs/demo.gif`, `ROADMAP.md` and
`.claude-plugin/marketplace.json`.
`tsconfig.json` still lists `bench` in `include`; with no such folder it matches nothing.

## Local changes

- `hooks/updates.ts` deleted; `hooks/register.tsx` no longer checks for updates (a daily GET of upstream's
  `plugin.json`) or asks for a GitHub star. `tests/logic.test.ts` drops their two tests, and `tests/rows.test.tsx`
  replaces the update-notice test with one asserting a session start makes no fetch and shows no toast.
- `tests/rows.test.tsx`: the `AbovePrompt` fixture gains `isCollapsed`, which Claude Code 2.1.334's types require.
- `hooks/command.ts`: `hints` defaults to `false`, so the mod adds nothing to the system prompt unless enabled.
  `tests/rows.test.tsx` asserts the new default.
- `.claude-plugin/plugin.json`: no `version` (this marketplace versions by commit), expanded to 2-space JSON.
- `README.md`: install, update and develop sections rewritten for this marketplace; privacy section corrected.
- `docs/previews/*`: a final newline added to each file, as this repository's conventions require.

## Review at this commit

- Outside drawing, the module calls `$.process.run` with three fixed, read-only argv lists (`defaults read -g
  AppleInterfaceStyle`, `reg query ... AppsUseLightTheme`, `gsettings get ... color-scheme`), registers the `/skin`
  command and a design tool that only edits the mod's own settings, hooks `tool.call` to time calls without changing
  them, and keeps settings in `$.store`.
- `hooks/vendor/mermaid-ascii.js` has no `eval`, `Function`, dynamic import, network or encoded strings; it reads
  `globalThis.process.env` `TERM` and `COLORTERM` to pick a colour mode.

## Re-syncing

Clone upstream at the new commit into an empty scratch folder, diff it against this commit's upstream, review every
changed file (the same checks as above, plus `claude plugin validate`), reapply the local changes, update this file,
and land it by PR.
