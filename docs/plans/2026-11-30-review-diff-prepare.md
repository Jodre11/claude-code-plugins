# Plan: `review-diff prepare`

Implements [the review-diff prepare spec](../specs/2026-11-29-review-diff-prepare.md): the changed-lines block moves
into `bin/review-diff prepare`, analyser detection into `workflows/review-core.js`, and pipeline Steps 2.2–2.85
collapse to one helper call. One implementation PR on `feat/review-diff-prepare`, cut from `main` once the spec PR
merges. `tests/run.sh` stays green at every commit.

## Assumptions

Defaults chosen where the spec is silent; each is listed in the PR body.

- **A1. Submodule output pinned too.** Both diff calls also pass `--submodule=short`. `diff.submodule=log` replaces
  a submodule's `diff --git` header with a `Submodule …` line, which would break the Nth-header ↔ Nth-path pairing.
  Same intent as the spec's pin list; one more option.
- **A2. Split a block line at its last colon.** The token part of a `Changed lines:` line never contains `:`, so
  `blockPaths` and `parseChangedLines` both split at the last colon rather than the first. A path holding a colon
  (legal in git) otherwise loses its suffix, and with it the extension detection keys on. Lines without a colon in
  the path parse exactly as before.
- **A3. Anchor values follow the Step 2.5 table.** `near` takes the table's `$deletion_anchor` (hunk start
  `max(C,1)`, else the line after the last context line); added lines do not move it. Only the end-of-hunk case
  changes, as the spec settles it.
- **A4. Token order.** Tokens are written in walk order; a `near` token ends a range run, and a repeated `near N`
  in one file keeps its first position only.
- **A5. Cleanup only in a trusted directory.** On failure, stale artifacts are removed only when `<outDir>` already
  exists, is a directory, is not a symlink and is owned by the caller; a refused `<outDir>` is never written to.
  Temporary files are `mktemp` names inside `<outDir>`, removed on every exit path.
- **A6. Detection lists as top-level constants.** `review-core.js` declares the extension lists above
  `resolvedArgs` (temporal dead zone); the housekeeping source list is the union of the engine's
  `_NPM_SCOPE_SUFFIXES`, `_NUGET_SCOPE_SUFFIXES` and `_PYPI_SCOPE_SUFFIXES`, and the mirror test compares the two as
  sets.
- **A7. The A/B harness needs no code change.** `tests/ab/lib/agent_dispatch.sh` reads fixture artifacts, not the
  helper; only its comment's step reference moves.

## Tasks

1. **`bin/review-diff prepare`.** Rename `cmd_emit` to `cmd_prepare`; `emit` becomes an unknown subcommand.
   Resolve and vet `<outDir>` first (A5), then validate as today. Run both `git diff` calls with the spec's pins plus
   A1, into `mktemp` files in `<outDir>`. Reject a `changed-files.txt` line starting `"` ("unsupported path"). One
   `awk` program (`LC_ALL=C`) reads the path list with `getline` and walks the patch: header vs hunk state,
   `deleted file mode`, optional hunk counts, the A3 anchor, end-of-hunk anchor `near N-1` or none, `\ No newline`
   ignored, A4 order, run collapsing. It exits non-zero when the header count differs from the path count. Rename
   the three files into place; print `file_count=<n>`. Header comment carries the algorithm and rules.
2. **`review-core.js`.** Add `blockPaths(block)` and `detectFlags(paths)` with the Step 2.6 rules (housekeeping's
   Dockerfile test mirrors `_is_dockerfile`); drop `flags` from the destructuring; `flagsOn = detectFlags(...)`;
   A2 in `parseChangedLines`; update the comments at the `CONDITIONAL` and `parseChangedLines` sites.
3. **Pipeline prose.** Rewrite Steps 2.2–2.85 in `includes/review-pipeline.md` per the spec's Pipeline prose
   section; Step 2.9 bullets and Step 3.5 lose their 2.5/2.6/2.85 references and the `flags:` line. Run
   `scripts/render-includes.py`.
4. **Other references.** `bin/review-doctor` rule `Bash(review-diff prepare *)`;
   `agents/housekeeper-reviewer.md:46`; `bin/housekeeper-freshness:1450`; `tests/ab/lib/agent_dispatch.sh:71`.
5. **Tests.** Per the spec's Tests section, plus the two review-core suites the spec does not name that also pass
   `flags` (`test_output_presentation.sh`, `test_phase_efficacy.sh`), and an A2 case (a path with a colon).
6. **Validation.** Live `/pre-review` (dev clone via `--plugin-dir`) on a fixture branch with an end-of-file
   deletion, a rename and a Python file: the receipt, the `Changed lines:` block and ruff's dispatch match the
   hand-derived expectation.
7. **Ship.** PR, CI green, merge, `claude plugin update code-review-suite@jodre11-plugins`, ask for
   `/reload-plugins`.
