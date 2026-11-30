# Plan: incremental re-review, PR 1 (re-review on the pipeline)

Implements PR 1 of [the incremental re-review spec](../specs/2026-11-30-incremental-re-review.md) (its Delivery
section): blocking markers, the delta, `review-post threads`, review-core's re-review steps 1-4, the bundle's
`replies` and `rereview`, the reply fallback in `publish`, the Since section and the host prose, with `resolve` always
empty. One implementation PR on `feat/re-review-pipeline`, cut from `main` after the spec merged (#177). PR 2
(thread resolution) gets its own plan. `tests/run.sh` stays green at every commit.

Housekeeping was checked on 2026-11-30: `actions/checkout` v7.0.1 and `gitleaks/gitleaks-action` v3.0.0 are the
latest releases, runners are `ubuntu-26.04`, and the repository has no package manifests or IaC. No housekeeping PR.

## Assumptions

Defaults chosen where the spec is silent; each is listed in the PR body.

- **A1. The pre-anchor line is kept on the finding.** `anchorFinding` overwrites `line` with 0 for an off-diff line,
  so review-core records the finding's own line as `namedLine` before anchoring, and step 1 reads `namedLine`. It is
  not rendered and not logged separately (the log's `origin` already covers fileless findings).
- **A2. Judges are dispatched in review-core's dispatch phase, after native.** They need native's findings for step
  2's matching, so they run in a second `parallel()` after assembly, under a `rereview` phase. Labels
  `thread-judge-1`..`3`; seat names are three fixed words inlined in the script (the panel's TDZ lesson, #109).
- **A3. `thread-judge` prompt carries the threads as JSON.** One prompt per seat: the seat line, the trust-boundary
  line, `Repo dir`, `Head SHA`, `Full diff file`, then the threads array (`id`, `path`, `line`, `severity`, `body`,
  `replies`). Schema `{ threads: [{ id, status, evidence }] }`, `status` an enum.
- **A4. `rereview` counts.** `resolved` is the number of `fixed` threads (PR 1 resolves none but still reports how
  many the judges found fixed, so the Since line reads "found fixed" until PR 2 lands and then "resolved as fixed");
  `open` is unresolved threads not `fixed`; `carriedBlockers` is step 4's count.
- **A5. `fallback` comes from the group's rendered comment.** review-core renders the would-be comment with the same
  `renderComments` code, so the fallback is byte-identical to what a first review would post.
- **A6. `review-post threads` reuses `publish`'s request function.** Same rate-limit retry, same CRLF header split;
  the paging walks `reviewThreads(first: 100, after:)` and each thread's `comments(first: 100)`, keeping the first
  comment and up to 99 replies (a longer thread's later replies are cut, and the entry says `repliesTruncated: true`).
- **A7. The doctor rule is `Bash(review-post threads *)`.** The guard denies compound commands, so the prefix cannot
  carry a `publish`.
- **A8. A `fixed` verdict must cite a changed line.** Every unresolved thread is still judged (the user's call), but
  a thread stays `fixed` only when each seat's `evidence` cites a `path:line` or `path:start-end` on the thread's own
  file touching a line changed since the last review; otherwise it is `unclear` (logged `gated: no-delta-evidence`).
  The judges read author-written replies, so code bounds what they can clear. A fix made only in another file leaves
  the thread open (the safe side; the user can override at the prompt), which narrows the spec's "a fix made
  elsewhere is noticed" to fixes on the commented file. Added after two security reviews of Task 5.
- **A9. Resolved suite threads still guard step 1.** `review-post threads` returns them with `isResolved: true`;
  review-core ignores them except that an outside-delta Important at the spot of an earlier blocking thread, open or
  resolved, keeps blocking (the user's call after the same security review).
- **A10. `review-post threads` runs in Step 3.5, not Stage 1.** `$OWNER_REPO` is derived in Phase -1, after Stage 1,
  so the call sits in the pipeline include under `$LAST_REVIEW_SHA`, beside the args it feeds. `/pre-review` never
  sets `$LAST_REVIEW_SHA`, so it never runs it.
- **A11. A grouped thread can be `partly-fixed`.** Found in the live run: a thread grouping an Important and a
  Suggestion stayed blocking after the Important was fixed. A judge now says `partly-fixed` when every Critical and
  Important in the thread is fixed and only a Suggestion remains; unanimity over `fixed`/`partly-fixed` makes the
  thread open but not blocking, under the same delta-evidence gate as `fixed`. PR 2 resolves only `fixed` threads.
- **A12. The durable log records the re-review.** `durable-log-write` writes the payload's `rereview` object as one
  `type: "rereview"` line after the findings; the live run showed it had been dropped.
- **A13. A cleared blocker is recorded on its thread.** A8's gate reads only the delta since the last review, so a
  thread fixed in one round would block again in the next, once its fix had left the delta. When the judges clear a
  blocking thread (`fixed` or `partly-fixed`, gate passed), the bundle carries a reply on it ending with
  `<!-- code-review-suite:unblocked -->`, with no fallback. `review-post threads` reports `unblocked: true` only when
  one of the viewer's replies is exactly that note (one sentence, the unblocked marker, the review marker, nothing
  else), so a marker quoted from the reviewed code inside another suite reply never counts, and a reply from anyone
  else does not either. `blocking` keeps the posted state; review-core treats a thread as blocking when it is
  `blocking` and not `unblocked`. A cleared thread blocks again when at least two of the three judges now say `open`
  (one noisy seat does not re-block it), and a regression re-found at the thread blocks through step 2's matching.

## Tasks

1. **Blocking marker.** In `workflows/review-core.js`, `renderComments` adds `<!-- code-review-suite:blocking -->`
   before the review marker on a group with a blocking member; a `BLOCKING_MARKER` constant beside `REVIEW_MARKER`.
   Tests in `test_thin_core.sh`: present exactly on blocking groups, absent otherwise, the review marker unchanged
   and last.
2. **`review-diff prepare` delta.** Optional seventh argument, validated as 40-hex. Second diff two-arg with the same
   pinned options, walked by the same awk program into a temporary block; intersected per file with
   `changed-lines.txt`'s tokens (expanding ranges, comparing `near N` as tokens, re-collapsing ranges); written as
   `delta-lines.txt`. `git cat-file -e <sha>^{commit}` decides `unavailable`. A stale `delta-lines.txt` is removed at
   the start of every run and on failure. Second stdout line `delta_count=<n|unavailable>` only when the argument is
   given, so existing callers see one line. Header comment updated. Tests in `test_review_diff.sh` per the spec.
3. **`review-post threads`.** New subcommand per the spec and A6: viewer, marker and unresolved filtering, `severity`
   and `blocking` parsed in `jq` (blocking marker line, else the legacy first-line rule), truncation, `line: null`
   for outdated and file threads. Header comment updated with the subcommand. Tests in `test_review_post.sh`.
4. **`review-post publish` reply fallback.** The thread map records `isResolved`; a reply whose thread is resolved or
   missing posts its `fallback` through the existing comment ladder and is reported under `replyFallbacks`; without
   `fallback` it is skipped as today, reason `thread resolved` when it was. Plan validation accepts `fallback` with
   the comment shape. Tests per the spec.
5. **review-core re-review steps.** Args `lastReviewSha`, `deltaLinesBlock`, `priorThreads` (validated: SHA shape,
   string or null, array of objects; a bad value is treated as absent and logged). `namedLine` recorded (A1). Steps
   1-4 as pure functions (`scopeToDelta`, `matchThreads`, `tallyJudges`, `carriedBlockers`) so `TC_CALL` can test
   each; the judge dispatch (A2, A3); `annotation: 'missed'` rendered by `renderCommentBody`; `posting: 'reply'`
   findings in counts, the voice pass and the index (`↳ reply on earlier comment`); the verdict folding carried
   blockers; the bundle's `replies`, `resolve: []` and `rereview`; the Since section in `buildBody`; the receipt's
   range text; the log records. A first review's bundle stays byte-identical apart from the new empty keys. Tests in
   `test_thin_core.sh` per the spec, with judges stubbed through `TC_SPECIALISTS` by label.
6. **`agents/thread-judge.md`.** Frontmatter (`name`, `description`, `tools: Read, Grep, Glob`, `model: sonnet`), the
   judging rule from the spec (the code must now do what the comment asked; a dispute is not a fix; cite lines read),
   the trust boundary, and the output contract. Structural test: no Bash, Edit or Write in `tools`.
7. **Host prose.**
   - `includes/review-pipeline.md` Step 2.2 and Step 3.5: the `$LAST_REVIEW_SHA`-conditional seventh argument,
     `delta_count`, `$DELTA_LINES_BLOCK`, and the three Workflow args; then `scripts/render-includes.py`.
   - `skills/review-gh-pr/SKILL.md`: Stage 1 runs `review-post threads`; "Self-re-review mode" rewritten; Stage 2's
     self-re-review branch deleted; Stage 3's own-threads rule; Stage 5's `replies`; Stage 6's prompt line (counts
     only, no resolution wording until PR 2) and analysis-only rendering of replies.
   - `bin/review-doctor`: the `review-post threads *` rule (A7); `test_review_doctor.sh`.
   - Prose tests per the spec in `test_sync_notes.sh` / `test_output_presentation.sh`.
   - README: one line under the review flow on what a re-review does.
8. **Validation.** Spec Validation steps 2 (without the resolution check) and 3, on a scratch pull request in this
   repository through the dev clone (`--plugin-dir`, review-core by name per the `--plugin-dir` memory). Record the
   judge agreement and the convergence counts in the PR body. Close the scratch pull request; its branch is deleted
   only with the user's OK.
9. **Ship.**
   - PR, CI green, merge;
   - `claude plugin update code-review-suite@jodre11-plugins`, then ask the user to run `/reload-plugins`;
   - comment on #66 that PR 1 closes it; update the backlog memory; PR 2's plan next.
