# `review-diff prepare`: compute the review's diff facts in code

## Summary

Before every review, the orchestrating model follows about 200 lines of prose to turn the diff into the facts the
rest of the review depends on: which lines changed, how many files changed, and which analysers to run. A model
following prose can miscount, mis-anchor a deletion, or skip an analyser, and nothing checks it. This moves that
work into code, where it is deterministic and unit-tested: the changed-lines block into the plugin's existing
`review-diff` helper, and the choice of analysers into the `review-core` Workflow, which already makes the dispatch
decision. The model no longer reads the patch into its context at all, which matters most on large diffs. It is the
first item on the code-review-suite backlog after the portability programme (#157–#169), and the diff-parsing,
changed-lines and routing slice of #67, which it narrows rather than closes.

## Problem

`includes/review-pipeline.md` (rendered into `/pre-review` and `/review-gh-pr`) has the model:

- 2.2 Read `review-diff.patch` into `$FULL_DIFF`;
- 2.3 derive `$CHANGED_FILES` from `+++ b/` headers (the helper already writes `changed-files.txt`);
- 2.4 count `$FILE_COUNT` and `$LINE_COUNT` (nothing reads `$LINE_COUNT`; `$FILE_COUNT` feeds only Step 2.45);
- 2.5 walk the patch with a four-variable state machine to build `$CHANGED_LINES` (added lines in new-file
  coordinates, `near N` deletion anchors with a top-of-file clamp, rename-only and deleted-file sentinels), then
  serialise it with range collapsing for runs of three or more;
- 2.6 match every changed path against five detection rule sets (C#, JS/TS, Python, IaC, housekeeping), the last
  mirroring the housekeeper engine's scope sets by hand, then copy the five booleans into the Workflow's `flags` arg;
- 2.85 write `changed-lines.txt` with the Write tool.

All of it is pure computation over `review-diff.patch` and `changed-files.txt`, which `review-diff emit` (Step 2.2)
already produces. `review-core.js` then parses the serialised block back (`parseChangedLines`), so a serialisation
slip by the model silently changes what can be posted.

The prose is also wrong for diff shapes git really emits. A pure rename, a mode-only change and a binary file have
no `+++` line, so Step 2.3 misses them and the rename-only rule, which keys on `$CHANGED_FILES`, never fires as
written. Deleting a file's last line anchors `near N` one past the end of the new file. A code walk has to settle
these; the model has been improvising them.

## Design

### `review-diff prepare`

Replace `review-diff emit` with `review-diff prepare`, with the same arguments and defaults as `emit`
(`pathScope` and `outDir` optional, `outDir` defaulting as today):

```
review-diff prepare <repoDir> <base> <headSha> <emptyTreeMode> [pathScope] [outDir]
```

It does everything `emit` does (same validation, same syntax choice, same two artifacts), with these changes:

1. **Pinned git output.** Both `git diff` calls run with `-c core.quotePath=false` and
   `--no-color --no-ext-diff --no-textconv --no-relative --src-prefix=a/ --dst-prefix=b/ -M --unified=3`, so user
   config (`color.ui`, `diff.noprefix`, `diff.mnemonicPrefix`, `diff.external`, `diff.renames`, `diff.context`,
   `diff.relative`) cannot change what the walk sees. `-M` also matches GitHub, which counts a rename as one file,
   so Step 2.45 holds. A path git still C-quotes (one holding a control character, `"` or `\`) makes `prepare`
   exit 1 with "unsupported path".
2. **File identity from `changed-files.txt`.** The walk takes each file's path from the matching line of
   `changed-files.txt`: the Nth `diff --git` header is the Nth path. Both calls use identical options, so the order
   matches; `prepare` exits 1 if the counts differ. This covers renames, mode-only changes, binary files and paths
   with spaces (no trailing-TAB `+++` header to strip), and gives a deleted file its original path.
3. **The changed-lines block**, written to `<outDir>/changed-lines.txt` with the `Changed lines:` header and the
   trailing blank line. The walk follows Step 2.5's table, with these settled:
   - a hunk header is `@@ -A[,B] +C[,D] @@`; either count may be absent (git omits a count of 1);
   - a deleted file (a `deleted file mode` header, so binary deletions with no `+++` line count) serialises as `<path> (deleted): near 1`;
   - a file with no `+` line and no `near` anchor (a pure rename, a mode-only change, a binary add or modify)
     serialises as `<path>: (empty — rename only)`, the label `static-analysis-context.md` already teaches;
   - a deletion run with no new-side line after it in its hunk (with `--unified=3`, only at end of file) anchors
     to the last new-side line before it, `near N-1`; if the hunk has none (the file was emptied but kept), the
     run adds no anchor;
   - `\ No newline at end of file` does not advance the line counter;
   - runs of three or more consecutive added lines collapse to `N-M`; `near` anchors never join a range.
4. **Stdout** is exactly one line, `file_count=<n>`, the line count of `changed-files.txt`. An empty diff exits 0
   with `file_count=0`, and the pipeline stops there.
5. **No stale artifacts.** All three files are written under temporary names in `<outDir>` and renamed into place
   only when every step succeeds. Any failure (validation, git, the walk) exits 1 and first removes any
   `review-diff.patch`, `changed-files.txt` or `changed-lines.txt` an earlier run left in `<outDir>`.

Implementation is bash with one `awk` program for the walk: no new runtime dependency (the housekeeper's
`python3` stays optional). The algorithm and the rules above go in the helper's header comment.

### Detection in `review-core.js`

The Workflow already decides which specialists to dispatch (`CONDITIONAL`, `review-core.js:172-180`). It now
computes the five flags itself: a new `detectFlags(paths)` applies the Step 2.6 rules to every path named in
`changedLinesBlock`, including deleted and `(empty …)` entries. A small `blockPaths(block)` lists those paths;
`parseChangedLines` is unchanged. The `flags` Workflow arg is dropped, and an old caller's `flags` is ignored.

The rules are Step 2.6's, with one fix: housekeeping's Dockerfile test follows the engine's `_is_dockerfile`
exactly, rejecting `Dockerfile.md` and the other doc suffixes. IaC's Dockerfile rule is unchanged.

### Pipeline prose

Steps 2.2–2.85 become: call `prepare`; halt on a non-zero exit; stop with "No changes found against $BASE" when
`file_count=0`; set `$FILE_COUNT`; Read `changed-lines.txt` into `$CHANGED_LINES_BLOCK` and paste it verbatim,
trailing blank line included. Removed outright: the walk table, the serialisation rules and the format
description (`static-analysis-context.md` teaches specialists the grammar, and `review-core.js` documents its
parser), the `$LINE_COUNT` derivation, the unreachable "Pipeline error: $CHANGED_LINES empty" halt, and the
detection rules with their `$…_DETECTED` variables. Both hosts' Workflow calls lose the `flags:` line.

One model hop remains: the model copies the block into `changedLinesBlock` and `$AGENT_PROMPT`, because a Workflow
script cannot read files. A copying slip is still possible, but it is bounded: `anchorFinding` demotes a finding
whose line is not in the parsed block to the review body rather than risk a 422.

Unchanged: Step 1 (base resolution needs `gh`), Step 2.1 (`$HEAD_SHA`), Step 2.45 (the GitHub `changedFiles`
cross-check, now against `file_count`), Step 2.9 (prompt assembly) and Step 3.5 apart from the dropped arg.

`/review-doctor` prints `Bash(review-diff prepare *)` in place of `Bash(review-diff emit *)`; a user who pasted the
old rule is asked once and re-runs the doctor.

References to Step 2.5/2.6/2.85 and `emit` outside the pipeline are updated to the new homes:
`agents/housekeeper-reviewer.md:46`, `review-core.js:172` and `:329`, `bin/housekeeper-freshness:1450` and
`tests/ab/lib/agent_dispatch.sh:71`.

## Tests

- `tests/lib/test_review_diff.sh` keeps the existing emit cases (now against `prepare`) and adds fixture repos,
  each with its expected block, for: added lines and range collapsing (runs of 1, 2, 3+); single-line hunks with an
  omitted count; a deletion run mid-file, at the top of file (`near 1` clamp) and at end of file (`near N-1`); a
  file emptied but kept; a mixed hunk; a pure rename and a mode-only change (`(empty — rename only)`); a deleted
  file and a deleted binary (`(deleted): near 1`); an added and a modified binary; `\ No newline at end of file`;
  a path with a space and a non-ASCII path; a C-quoted path (exit 1); user config `color.ui=always`,
  `diff.noprefix=true`, `diff.renames=false` and `diff.external` set, each giving the unpinned result; path scope;
  the empty diff (`file_count=0`); and a failure after an earlier run, which leaves no stale artifact.
- A round-trip test feeds `prepare`'s block to `parseChangedLines` through `tests/lib/_tc_runner.js` and checks the
  postable set equals the fixture's added lines plus its `near` anchors, excluding deleted files.
- `detectFlags` tests through `_tc_runner.js`: each flag with a positive and a negative case per rule (for example
  `mock-data.yaml` is not IaC, `Dockerfile.md` is not housekeeping), and a deleted file still raising its flag.
- `test_housekeeping_trigger_mirrors_engine_scope` compares `review-core.js`'s housekeeping lists, not the prose,
  with the engine's scope sets and doc suffixes.
- Review-core tests that pass `flags` (`test_comment_voice.sh`, `test_thin_core.sh`, `test_workflow_migration.sh`)
  pass a `changedLinesBlock` naming matching paths instead. `test_sync_notes.sh` drops the `$…_DETECTED` checks.
- Consumer tests (`wired_into_all_three_consumers`, render check) and `test_portability_runtime.sh` move from
  `emit` to `prepare`.

## Validation

No Haiku specialist's prompt changes, so no per-agent sweep applies. One live `/pre-review` on a fixture branch
with a deletion at end of file, a rename and a Python file must give the same receipt as the hand-derived
expectation, the expected `Changed lines:` block, and ruff dispatched.

## Out of scope

- Moving Step 1 or Step 2.45 into code (both need `gh`; a later item).
- The rest of #67: security-sensitive scanning, significant-deletion detection, trivial-mode evaluation, A/B
  scoring.
- The `git -C <worktree>` prompts in PR mode (the remaining permission prompts; a later item).
- Passing artifacts to the Workflow by path.
