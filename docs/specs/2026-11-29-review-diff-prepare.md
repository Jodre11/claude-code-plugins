# `review-diff prepare`: compute the review's diff facts in code

## Summary

Before every review, the orchestrating model follows about 200 lines of prose to turn the diff into the facts the
rest of the review depends on: which lines changed, how many files and lines, and which analysers to run. A model
following prose can miscount, mis-anchor a deletion, or skip an analyser, and nothing checks it. This moves that
work into the plugin's existing `review-diff` helper, where it is deterministic and unit-tested, and shrinks the
prompt the model must follow. It is the first item on the code-review-suite backlog after the portability
programme (#157–#169).

## Problem

`includes/review-pipeline.md` (rendered into `/pre-review` and `/review-gh-pr`) has the model:

- 2.3 derive `$CHANGED_FILES` from `+++ b/` headers (the helper already writes `changed-files.txt`);
- 2.4 count `$FILE_COUNT` and `$LINE_COUNT`;
- 2.5 walk the patch with a four-variable state machine to build `$CHANGED_LINES` (added lines in new-file
  coordinates, `near N` deletion anchors with a top-of-file clamp, rename-only and deleted-file sentinels), then
  serialise it with range collapsing for runs of three or more;
- 2.6 match every changed path against five detection rule sets (C#, JS/TS, Python, IaC, housekeeping), the last
  mirroring the housekeeper engine's scope sets by hand;
- 2.85 write `changed-lines.txt` with the Write tool.

All of it is pure computation over `review-diff.patch` and `changed-files.txt`, which `review-diff emit` (Step 2.2)
already produces. `review-core.js` then parses the serialised block back (`parseChangedLines`), so a serialisation
slip by the model silently changes what can be posted.

## Design

Replace `review-diff emit` with `review-diff prepare`, same arguments:

```
review-diff prepare <repoDir> <base> <headSha> <emptyTreeMode> <pathScope> <outDir>
```

It does everything `emit` does (same validation, same syntax choice, same two artifacts), then:

1. Builds the changed-lines block from `review-diff.patch` with exactly the Step 2.5 rules and writes it to
   `<outDir>/changed-lines.txt`, including the `Changed lines:` header and the trailing blank line.
2. Detects the five flags from `changed-files.txt` with exactly the Step 2.6 rules.
3. Prints one `key=value` line each to stdout, in this order:
   `file_count`, `line_count`, `csharp`, `js`, `py`, `iac`, `housekeeping` (booleans as `true`/`false`).
4. Exits `3`, having written the patch and files artifacts but no `changed-lines.txt`, when the diff is empty, so
   the pipeline reports "No changes found against $BASE" without reading the patch. Validation failures still
   exit `1` and write nothing.

Implementation is bash with one `awk` program for the walk: no new runtime dependency (the housekeeper's
`python3` stays optional).

The pipeline prose for 2.2–2.85 becomes: call `prepare`, halt on exit 1, stop on exit 3, read the stdout values
into `$FILE_COUNT`, `$LINE_COUNT` and the five flags, and Read `changed-lines.txt` into `$CHANGED_LINES_BLOCK`.
The format description stays in the prose (shortened) because specialists and the Workflow read the block; the
algorithm moves to the helper's header comment and tests.

Unchanged: Step 1 (base resolution needs `gh`), Step 2.1 (`$HEAD_SHA`), Step 2.45 (the GitHub `changedFiles`
cross-check, now against the printed `file_count`), Step 2.9 (prompt assembly) and Step 3.5. The Workflow still
receives `changedLinesBlock` and `agentPrompt` as strings, since a Workflow script cannot read files.

`/review-doctor` prints `Bash(review-diff prepare *)` in place of `Bash(review-diff emit *)`; a user who pasted the
old rule is asked once and re-runs the doctor.

## Tests

- `tests/lib/test_review_diff.sh` keeps the existing emit cases (now against `prepare`) and adds fixture repos for:
  added lines and range collapsing (runs of 1, 2, 3+); a deletion run mid-file and at the top of file (`near 1`
  clamp); a mixed hunk; rename-only (`(empty — rename only)`); a deleted file (`(deleted): near 1`); `\ No newline
  at end of file`; a binary file; path scope; the empty diff (exit 3); each detection flag, with a negative case
  per rule (for example `mock-data.yaml` is not IaC).
- A round-trip test feeds `prepare`'s block to `review-core.js`'s `parseChangedLines` through
  `tests/lib/_tc_runner.js` and checks the postable lines equal the fixture's touched lines.
- `test_housekeeping_trigger_mirrors_engine_scope` compares the helper's suffix lists, not the prose, with the
  engine's scope sets.
- Consumer tests (`wired_into_all_three_consumers`, render check) move from `emit` to `prepare`.

## Validation

The change alters the orchestrator's prose, not a Haiku specialist's, so no per-agent sweep applies. One live
`/pre-review` on a fixture branch with a deletion, a rename and a Python file must give the same receipt and the
same `Changed lines:` block as the hand-derived expectation.

## Out of scope

- Moving Step 1 or Step 2.45 into code (both need `gh`; a later item).
- The `git -C <worktree>` prompts in PR mode (the remaining permission prompts; a later item).
- Passing artifacts to the Workflow by path.
