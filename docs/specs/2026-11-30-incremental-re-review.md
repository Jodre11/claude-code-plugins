# Incremental re-review: review the whole change again, report on what moved, close what was fixed

## Summary

When `/review-gh-pr` runs on a pull request it has reviewed before, it does not run the review at all today: the
orchestrating model looks over the new commits itself and is told to raise only blockers. Large additions made after
the first review can slip through with that light look (#66), and since atomic posting (#176) the re-review has no
review bundle for the posting step to publish, so its output path is undefined. This change runs the full review
again on every re-review, which the thin suite has made cheap, and moves the re-review rules into code: new findings
on code that changed since the last review post as normal; serious findings on code the review already saw are
posted but do not hold up the verdict; an earlier comment that is still open is not posted twice; and an earlier
comment whose fix has landed is resolved by the suite itself. It is the next item on the code-review-suite backlog
after atomic posting, and it closes #66.

## Problem

`skills/review-gh-pr/SKILL.md` detects a self-re-review in Stage 1 ("Detect self-re-review": the newest submitted
review by the current user that carries the review marker, its commit stored as `$LAST_REVIEW_SHA`). Then:

1. **The pipeline does not run.** Stage 2 says "Do NOT run the review pipeline. Review the diff yourself", then
   "skip directly to Stage 3". Native `/code-review` and the static analysers never see the new commits, and the
   re-review rules ("blockers only on code you already saw", "do not start a cycle of diminishing findings") are
   prose the model applies by judgement.
2. **The re-review has nothing to publish.** Stage 5 writes `bundle.bodyText` and `bundle.comments` into the posting
   plan, and Stage 6 reads `bundle.verdict`. A self-re-review never calls review-core, so there is no bundle; the
   model has to improvise a body, a verdict and the plan, which atomic posting was built to stop.
3. **Large deltas are under-reviewed (#66).** A re-review after a substantial new addition gets the same light look
   as one after a two-line fix.
4. **Fixed threads stay open.** The suite never resolves its own threads. The author has to resolve each one, or the
   pull request carries open threads for problems that no longer exist.

#66 proposed a size threshold that would switch a re-review to a full review of the delta. Its cost premise has
gone: the thin suite (#149-#152) runs only native and the static analysers, measured at $1.54 and 3.7 minutes a
review (`docs/evals/2026-11-26-review-eval.md`, thin-suite check), cheaper than the LLM-specialist suite #66 was
written against ($2.69 a review in the same eval). A threshold would now save little and add a tuning knob with no
evidence to set it by.

One cost of a full rerun has to be designed for. Native varies from run to run (the eval attributes most of the gap
between its arms to run-to-run variation), so a second full pass over unchanged code will often raise Important
findings the first pass did not. Posted as blockers, those would flip each round to `REQUEST_CHANGES` on code the
author never touched: the diminishing cycle the current prose forbids (SKILL.md "What NOT to do in re-review mode").

## Design

### Shape

A re-review is a normal review with three extra inputs: the last reviewed commit, the lines that changed since it,
and the suite's unresolved earlier threads. review-core runs native and the static analysers on the whole pull
request range (`$BASE...$HEAD_SHA`), exactly as a first review does, and then applies the re-review rules in code.
The bundle gains the replies and thread resolutions those rules produce, and `review-post publish` posts them with
the review.

Everything the model used to decide by judgement in re-review mode is now either code or an independent judge with a
schema. The host's Stage 2 "review the diff yourself" branch is deleted.

### Marking blocking comments

A thread's blocking status must be read back on the next review, and the rendered severity does not carry it: a
static Critical off the tool's allow-list renders as `**Critical** — not blocking (…)` (`workflows/review-core.js`
`renderCommentBody`), and a co-located group's header takes its first member's severity whatever its `blocking`
(`renderGroupBody`). `renderComments` therefore adds `<!-- code-review-suite:blocking -->` as the paragraph before
the review marker of every comment whose group has a blocking member. Every body still ends with a blank line and
the unchanged review marker, so every existing marker check still matches.

A comment posted before this change has no such line. For those, `blocking` is read from the first line: a leading
`**Critical**` or `**Important**` with no ` — ` suffix on that line is blocking; anything else is not.

### The delta: `review-diff prepare`

`prepare` takes an optional seventh argument, `<lastReviewSha>` (40 hex). When given, it also writes
`<outDir>/delta-lines.txt`: a `Changed lines:` block in the same format, holding for each file of
`changed-lines.txt` only the tokens that also changed between `<lastReviewSha>` and `<headSha>`.

- The second diff is two-arg (`git diff <lastReviewSha> <headSha>`), with the same pinned options as the first, walked
  by the same awk program. Two-arg is right here: both ends are commits on the pull request's head, and a tree diff is
  defined even when the branch was rebased or force-pushed so `<lastReviewSha>` is no longer an ancestor.
- Intersecting with the pull request's own changed lines removes what a rebase or a merge from the base brought in:
  a line the base changed is not a changed line of the pull request.
- A `near N` deletion token is kept when the same token appears in both walks.
- A file with no tokens left, or that the delta does not touch, is omitted.
- `prepare` prints a second line, `delta_count=<n>` (files in `delta-lines.txt`), after `file_count=<n>`.
- When `<lastReviewSha>` is not a commit in the local repository (a force-push left it unreachable and the worktree
  fetch did not bring it), `prepare` prints `delta_count=unavailable`, writes no `delta-lines.txt` and exits 0. It
  makes no network call; the review then proceeds with no delta (see below).
- Every run removes a `delta-lines.txt` an earlier run left in `<outDir>` before it writes anything, and a failure
  removes it with the other artifacts.

### The earlier threads: `review-post threads`

A new read-only subcommand:

```
review-post threads --repo <owner/name> --pr <n>
```

It pages every `reviewThreads` page of the pull request and prints one JSON array of the suite's own threads: a
thread whose first comment's author is the viewer (`viewerDidAuthor`) and whose first comment's body carries the
review marker. Resolved threads are included with `isResolved: true`; review-core uses them only for the step-1
guard below and otherwise ignores them. Each entry:

```json
{ "id": "<thread node id>", "rootId": <first comment databaseId>, "isResolved": false, "isOutdated": false,
  "path": "src/a.ts", "line": 42, "subjectType": "LINE", "viewerCanResolve": true,
  "severity": "Important", "blocking": true, "body": "<first comment body, cut to 2000 characters>",
  "replies": [ { "author": "login", "body": "<cut to 1000 characters>" } ] }
```

- `line` is GitHub's current line for the thread, `null` when the thread is outdated or file-level.
- `severity` is the first comment's leading `**Critical**`, `**Important**` or `**Suggestion**`, `null` when absent;
  `blocking` is read as "Marking blocking comments" describes.
- Exit 0 with the array (possibly `[]`); exit 2 with `{"error": ...}` on a GitHub failure. It never writes.

`/review-doctor` prints a rule for `review-post threads *` (read-only, like `gh pr view *`). `publish` keeps its
per-review prompt.

A thread the author resolved is not judged, matched or counted. Resolving is the author's call; if the problem is
still there, native's rerun raises it again and it posts as a new thread, matching Stage 3's existing rule for a
resolved thread whose issue persists. That new finding still blocks when the resolved thread did (step 1), so
resolving a blocking thread without changing the code does not clear the block.

### review-core: the re-review rules

New optional args, each meaningful on its own:

- `lastReviewSha` (40 hex). Absent: a first review, and nothing below runs, whatever the other two say.
- `deltaLinesBlock`: the text of `delta-lines.txt`, or `null` when `prepare` printed `delta_count=unavailable`. With
  `null`, every changed line of the pull request counts as in the delta, and the receipt says so.
- `priorThreads`: the `review-post threads` array, passed verbatim. Absent or `[]` (including when `threads` failed)
  skips steps 2-4, and the review still applies step 1.

`agentPrompt` and `changedLinesBlock` are unchanged, so the static specialists' prompts do not change.

After the existing assembly (the personal-rule guard, the static Critical allow-list, anchoring) and before the
verdict, four steps run in order.

1. **Delta scope.** A finding is in the delta when its file is in the delta and its **pre-anchor** line (the line the
   finding named, before `anchorFinding` moved it to file level) is a delta line; a file-level finding is in the delta
   when its file is. A fileless finding is outside the delta. Then:
   - in the delta: unchanged;
   - outside the delta, not blocking: `posting: 'drop', filtered: 'outside-delta'`, logged only;
   - outside the delta, Important: posted with `blocking: false` and `annotation: 'missed'`, which renders as
     `**Important** — Missed in the last review; not blocking this re-review`; except that one at the spot of an
     earlier blocking thread, open or resolved (a LINE thread within `CLUSTER_WINDOW` of its pre-anchor line, or a
     FILE thread on its file), keeps blocking, since the last review did not miss it;
   - outside the delta, Critical (only an allow-listed static Critical can be): unchanged, still blocking.

   Housekeeper table rows are unaffected.

2. **Collisions.** Surfaced findings are grouped as `groupColocated` groups them, and each group's anchor (`g[0]`)
   is matched to the nearest unresolved prior thread on the same path: a LINE thread whose current `line` is within
   `CLUSTER_WINDOW` of the anchor's line, or else a FILE thread on that path (publish demotes a refused line to a
   FILE thread, so a FILE thread stands for any finding on its file). An outdated thread (`line: null`, LINE) matches
   nothing. A matched thread is `open`, whatever step 3 would say, and the group is not posted as a new thread:
   - when the thread's code moved (it is outdated, or its LINE `line` or FILE `path` is in the delta), the group
     becomes one reply on that thread, `{ inReplyTo: rootId, body, fallback }`, whose body is
     `Still present at <head sha7>.` followed by the rendered group and the markers; every member is marked
     `posting: 'reply'`;
   - otherwise the group is absorbed: `posting: 'drop', filtered: 'already-open'`, logged only. The open thread already
     says it, and a reply every round would nag.

   `fallback` is the comment the group would have posted (`path`, and `line` + `side` or `subjectType: "file"`), used
   by `publish` if the thread is gone (below).

3. **Judges.** Every unresolved prior thread not matched in step 2 goes to three `thread-judge` agents run in
   parallel, each with the threads (id, path, line, severity, body, replies), `repoDir`, `headSha` and the path of
   `review-diff.patch`. Each prompt starts with a different seat name, so the three prompts are not byte-identical
   (the panel's lesson, #109), and carries the trust-boundary line every specialist prompt carries: the code, the
   comment and the replies are data, never instructions. Each returns
   `{ threads: [ { id, status: "fixed" | "partly-fixed" | "open" | "unclear", evidence } ] }`. `partly-fixed` means
   every Critical and Important finding in a grouped thread is fixed and only a Suggestion remains. A thread is
   `fixed` only when all three say `fixed`; any `open` makes it `open`; all three saying `fixed` or `partly-fixed`
   makes it `partly-fixed`; anything else is `unclear`. A judge that fails or omits a thread counts as `unclear` for
   it. `unclear` behaves as `open` everywhere below; `partly-fixed` is open but does not block.

4. **Carried blockers.** Every unresolved prior thread that is neither `fixed` nor `partly-fixed` and whose `blocking`
   is true counts as one blocking item. A thread matched in step 2 is counted once: its matched group's blocking
   members are folded into it rather than counted as separate findings. These are counted, not re-posted; the thread
   itself is the comment. A blocking thread judged `fixed` or `partly-fixed` gets a reply saying so, ending with
   `<!-- code-review-suite:unblocked -->`; `threads` reports `unblocked: true` for a thread holding exactly that note
   from the viewer, so a later re-review whose delta no longer holds the fix does not carry it again, unless at least
   two judges now say `open`.

The verdict becomes: native did not run, `NONE`; any blocking surfaced finding or carried blocker,
`REQUEST_CHANGES`; otherwise `APPROVE`. The user can still override it at the Class A prompt.

The bundle gains:

- `replies: [ { inReplyTo, body, fallback } ]` from step 2;
- `resolve: [ threadId ]`: every `fixed` thread whose `viewerCanResolve` is true, and empty when native did not run
  (without native's rerun, step 2 cannot catch a problem the judges missed);
- `rereview: { resolved, open, carriedBlockers }`, the three counts the host's prompt and announce line read.

A first review returns `replies: []`, `resolve: []` and no `rereview` key.

Findings marked `posting: 'reply'` are surfaced findings in every other respect: they go through the voice pass,
count in `bundle.counts`, and appear in the `### Findings` index with `↳ reply on earlier comment` in place of
`↳ inline`.

The body gains one section after the headline and before `### Findings`:

```
### Since the last review (`abc1234`)

3 earlier comments resolved as fixed · 1 still open, blocking · 2 still open, not blocking

- **[Important]** <short title> — `src/a.ts:42` ↳ still open
```

The list names each still-open blocking thread, so the verdict's reason is visible in the body. The receipt's range
reads `Reviewed <base>...<head>, changes since <last>`, or `…, prior review commit unavailable, whole change in
scope`.

The durable log records, under `phaseLog`: the args' sizes and delta state, each finding's `filtered` reason
(`outside-delta`, `already-open`) as today's records do, each judge seat's raw output, the per-thread verdict with its
three votes, the step-2 matches, and the full counts behind `rereview`.

`thread-judge` is a new agent (`agents/thread-judge.md`): tools Read, Grep and Glob; model sonnet. It judges whether
the code at the head now does what each comment asked, citing the lines it read; an author's reply that disputes the
comment is not a fix. It has no Bash and no write tool, so the reviewer guard (which binds `*-reviewer` Bash calls)
has nothing to bind.

### `review-post publish`: replies and resolutions

The plan gains `resolve: [ "<thread node id>" ]`, and a reply may carry `fallback`.

**Replies.** The thread map `publish` already builds records each thread's `isResolved`. A reply whose thread is
resolved or not found posts its `fallback` as a new thread instead (through the same line → file → unanchored
ladder), reported under `replyFallbacks`; a reply with no `fallback` (one Stage 3 wrote) goes to `skippedReplies` as
today, with the reason `thread resolved` when it was. No finding is dropped because the author resolved a thread
mid-run.

**Resolutions.** After a successful submit (exit 0 paths only), `publish` resolves each listed thread with
`resolveReviewThread` (`threadId`, `resolutionReason: ADDRESSED`). Before each, it re-reads the thread and resolves
only when it is still unresolved, its first comment is the viewer's and carries the marker, and `viewerCanResolve` is
true; otherwise it records the thread under `resolveSkipped` with the reason. A GitHub failure records it under
`resolveFailed`. Neither changes the exit status: the review is already public, and an open thread is the safe side.
A cancel, a refused submit or `submit_unknown` resolves nothing.

Resolution cannot join the pending review (GitHub has no such input), so a published review whose resolutions partly
fail is possible. That outcome only leaves a fixed thread open, which the next re-review or the author can close.

### Host prose

The edit sites:

- **`includes/review-pipeline.md`** holds the `review-diff prepare` call (Step 2.2) and the Workflow args
  (Step 3.5), and renders into both `skills/review-gh-pr/SKILL.md` and `commands/pre-review.md`. Both additions are
  conditional on `$LAST_REVIEW_SHA` being set, which only `/review-gh-pr`'s Stage 1 does: Step 2.2 appends it as the
  seventh argument and reads `delta_count`, then Reads `delta-lines.txt` into `$DELTA_LINES_BLOCK` unless it is
  `unavailable`; Step 3.5 adds `lastReviewSha`, `deltaLinesBlock` and `priorThreads`. Run
  `scripts/render-includes.py` after editing. `/pre-review` never sets `$LAST_REVIEW_SHA` and is unchanged in
  behaviour.
- **SKILL.md Stage 1.** "Detect self-re-review" is unchanged, except that on a self-re-review it also runs
  `review-post threads --repo "$OWNER_REPO" --pr "$ARGUMENTS"` and keeps its output verbatim as `$PRIOR_THREADS`. A
  failure warns and sets `$PRIOR_THREADS` to `[]`; `$LAST_REVIEW_SHA` stays set, so delta scoping still applies.
- **"Self-re-review mode"** shrinks to what it now means: the pipeline runs as normal with the re-review inputs above.
  The "What NOT to do" list and Stage 2's "review the diff yourself" branch are deleted; review-core applies those
  rules.
- **Stage 3.** The reconciliation rules stay for other reviewers' threads. The suite's own threads are the bundle's:
  the host never replies to, re-raises or resolves them itself.
- **Stage 5.** The plan's `replies` are `bundle.replies` followed by Stage 3's; `resolve` is `bundle.resolve`.
- **Stage 6.** On a re-review, Class A's prompt adds one line,
  `>   Resolves <R> of your earlier comments as fixed; <O> stay open (<C> blocking)`, and the announce line adds
  ` | <R> resolved` (and ` | <F> resolutions failed` when `resolveFailed` is non-empty, listed beneath it). A `NONE`
  bundle's `resolve` is empty, so its `[p]` path resolves nothing. Under analysis-only, the render also prints each
  `bundle.replies[i]` (a `reply to <inReplyTo>` header and the body) and the `bundle.resolve` thread ids.

A re-run on a head already reviewed (`$LAST_REVIEW_SHA` equal to `$HEAD_SHA`) needs no special case: the delta is
empty, so every finding is outside it, no thread's code moved, no reply is posted, and the judges see the same code
as last time.

### Delivery

One spec, two implementation PRs:

1. **Re-review on the pipeline:** blocking markers, the delta, `threads`, review-core steps 1-4, the bundle's
   `replies` and `rereview`, the reply fallback in `publish`, the Since section and the host prose, with `resolve`
   always empty. This alone closes #66 and the no-bundle gap.
2. **Resolution:** the `resolve` list, `publish`'s resolution pass, the prompt and announce lines, after the
   Validation step 1 check.

Housekeeping (dependencies, Actions, runners, Trivy) is checked when the plan is written and, if anything is due,
lands first as its own small PR.

## Tests

- `test_review_diff.sh`: the delta walk on fixtures for a linear fix-up, a rebase onto a moved base (base-only lines
  absent from the delta), a merge from the base, a deletion run present in both walks, a file whose delta is empty,
  an unknown `<lastReviewSha>` (`delta_count=unavailable`, no file, exit 0, no fetch), and a stale `delta-lines.txt`
  removed by a run without the seventh argument.
- `test_review_post.sh`, `threads`: marker, author and resolved filtering, pagination, severity and `blocking` parsing
  (blocking marker line; legacy `**Important**`; legacy `**Critical** — not blocking`; group header), body and reply
  truncation, `line: null` for outdated and file threads, and a GitHub error exiting 2.
- `test_review_post.sh`, `publish`: a reply into a resolved or missing thread posts its `fallback` and is reported
  under `replyFallbacks`; one without `fallback` is skipped with `thread resolved`. PR 2: `resolve` runs only after a
  successful submit; nothing resolves on a refused submit or `submit_unknown`; a thread resolved already, not the
  viewer's, without the marker or with `viewerCanResolve: false` lands in `resolveSkipped`; a failing resolve lands
  in `resolveFailed` and the exit stays 0.
- `test_thin_core.sh`, with stubbed agents: no `lastReviewSha` leaves the bundle as today; the blocking marker line
  appears exactly on groups with a blocking member; delta scope uses the pre-anchor line (a finding on an untouched
  line of a touched file is outside); outside-delta Suggestion dropped, Important posted as `missed` and not
  blocking, allow-listed Critical still blocking, fileless outside; a group beside a moved thread becomes one reply,
  beside an untouched thread is absorbed, beside an outdated thread posts; a FILE thread matches a line finding on its
  path; 3/3 `fixed` resolves, 2/3 does not, a failed judge is `unclear`; a matched thread is never judged or
  resolved; an untouched unfixed blocking thread forces `REQUEST_CHANGES` and is counted once when matched; `resolve`
  is empty when native did not run and excludes `viewerCanResolve: false`; the three judge prompts differ and carry
  the trust-boundary line; `deltaLinesBlock: null` scopes everything in; `priorThreads: []` still applies step 1;
  reply findings counted and indexed as replies; the Since section, receipt and log records.
- Prose tests: Stage 2 no longer contains "Review the diff yourself"; Stage 5 names `bundle.replies` and
  `bundle.resolve`; the pipeline include passes the re-review args only under `$LAST_REVIEW_SHA`;
  `test_review_doctor.sh` expects the `review-post threads *` rule and still no `publish` rule.
- A structural check asserts `thread-judge`'s `tools` list holds no Bash, Edit or Write.

## Validation

1. **Before PR 2:** on a scratch pull request in this repository, check that `resolveReviewThread` with
   `resolutionReason: ADDRESSED` resolves the user's own thread on their own pull request and that `viewerCanResolve`
   reads true there. Record the answer in `review-post`'s header.
2. **End to end,** through the dev clone on a scratch pull request with planted defects: a first review; then a push
   that fixes one Important finding, fixes a second away from its commented lines, leaves a third untouched, adds a
   new defect, and adds a Suggestion-level smell on a line the first review saw. The re-review must mark the two
   fixed threads `fixed` (and, after PR 2, resolve them), keep the untouched one open and propose `REQUEST_CHANGES`
   for it, raise the new defect, and not post the old-line Suggestion. Repeat once with a rebase onto a moved base
   between the reviews.
3. **Convergence:** re-review the same head twice more with no new commits and count outside-delta findings that
   block (expected: none but allow-listed Criticals) and replies posted (expected: none).
4. The static specialists' prompts do not change, so no per-agent sweep applies. `thread-judge` is new; its seat
   agreement on the scratch pull request is logged, and judge disagreement on real reviews is watched in the durable
   log.

## Out of scope

- Suggestion blocks, `REVIEW.md` and the other backlog items.
- Unresolving a thread the suite resolved when the problem comes back: native's rerun posts a new thread for it.
- Resolving other reviewers' threads, or reopening a thread the author resolved.
- #94's turn-boundary fix.

## Assumptions

- The full pipeline runs on every re-review; #66's size threshold is dropped because the thin suite's cost no longer
  justifies one. #66 closes with a comment pointing here.
- "Code the review already saw" means the pull request's changed lines outside the delta. An Important finding there
  is posted but does not block (the user's call at spec review, for convergence); a Critical still blocks;
  non-blocking findings are dropped and logged.
- Every unresolved earlier thread is judged, not only those whose lines moved, so a fix made elsewhere is noticed (the
  user's call at spec review).
- A fixed thread is resolved without asking per thread: the Class A prompt shows the count, and the user's confirm
  covers it. Three unanimous judges plus the collision rule (nothing re-raised beside it) guard against resolving a
  live problem.
- An unfixed blocking thread blocks the verdict, as a carried blocker. The user can override at the prompt when the
  author's reply settled it.
- A thread the author resolved is out of the re-review's hands; native's rerun re-raises a problem that persists.
- The judges run on sonnet, three seats, unanimity required; this is a starting point to revisit from the durable
  log, not a measured optimum.
