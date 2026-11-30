# Incremental re-review: review the whole change again, report on what moved, close what was fixed

## Summary

When `/review-gh-pr` runs on a pull request it has reviewed before, it does not run the review at all today: the
orchestrating model looks over the new commits itself and is told to raise only blockers. Large additions made after
the first review can slip through with that light look (#66), and since atomic posting (#176) the re-review has no
review bundle for the posting step to publish, so its output path is undefined. This change runs the full review
again on every re-review, which the thin suite has made cheap, and moves the re-review rules into code: new findings
on code that changed since the last review post as normal; findings on code the review already saw post only when
they block; an earlier comment that is still open is not posted twice; and an earlier comment whose fix has landed
is resolved by the suite itself. It is the next item on the code-review-suite backlog after atomic posting, and it
closes #66.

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
gone: the eval of 2026-11-26 (`docs/evals/2026-11-26-review-eval.md`) measured native at about $0.76 and 3.8 minutes
a review, and the thin suite (#149-#152) runs only native and the static analysers. A threshold would now save
little and add a tuning knob with no evidence to set it by.

## Design

### Shape

A re-review is a normal review with three extra inputs: the last reviewed commit, the lines that changed since it,
and the suite's earlier threads. review-core runs native and the static analysers on the whole pull request range
(`$BASE...$HEAD_SHA`), exactly as a first review does, and then applies the re-review rules in code. The bundle
gains the replies and thread resolutions those rules produce, and `review-post publish` posts them with the review.

Everything the model used to decide by judgement in re-review mode is now either code or an independent judge with a
schema. The host's Stage 2 "review the diff yourself" branch is deleted.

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
- A file with no tokens left is omitted; a file the delta does not touch at all is omitted.
- `prepare` prints a second line, `delta_count=<n>` (files in `delta-lines.txt`), after `file_count=<n>`.
- When `<lastReviewSha>` is not a commit in the repository, `prepare` runs `git fetch origin <lastReviewSha>` once
  (GitHub serves a pull request's earlier heads by SHA), and if it is still missing prints `delta_count=unavailable`,
  writes no `delta-lines.txt` and exits 0. The review then proceeds with no delta (see below).

Any other failure of the second diff exits 1 as today, and removes `delta-lines.txt` with the other artifacts.

### The earlier threads: `review-post threads`

A new read-only subcommand:

```
review-post threads --repo <owner/name> --pr <n>
```

It pages every `reviewThreads` page of the pull request and prints one JSON array of the suite's own threads: a
thread whose first comment's author is the viewer (`viewerDidAuthor`) and whose first comment's body carries the
review marker. Each entry:

```json
{ "id": "<thread node id>", "rootId": <first comment databaseId>, "isResolved": false, "isOutdated": false,
  "path": "src/a.ts", "line": 42, "subjectType": "LINE", "viewerCanResolve": true,
  "severity": "Important", "body": "<first comment body, cut to 2000 characters>",
  "replies": [ { "author": "login", "body": "<cut to 1000 characters>" } ] }
```

- `line` is GitHub's current line for the thread, `null` when the thread is outdated or file-level.
- `severity` is read in code from the first comment's leading `**Critical**`, `**Important**` or `**Suggestion**`
  (the severity line `renderCommentBody` writes); `null` when absent, which counts as not blocking.
- Resolved threads are included with `isResolved: true`, so the host and review-core see the whole history; only
  unresolved ones are judged or resolved.
- Exit 0 with the array (possibly `[]`); exit 2 with `{"error": ...}` on a GitHub failure. It never writes.

`/review-doctor` prints a rule for `review-post threads *` (read-only, like `gh pr view *`). `publish` keeps its
per-review prompt.

### review-core: the re-review rules

New optional args: `lastReviewSha` (40 hex), `deltaLinesBlock` (the text of `delta-lines.txt`, or `null` when the
delta is unavailable) and `priorThreads` (the unresolved entries of `review-post threads`, at most 50; when there are
more, the 50 most recent by root `databaseId` and a log line). All three absent means a first review, and nothing
below runs. `agentPrompt` and `changedLinesBlock` are unchanged, so the static specialists' prompts do not change.

After the existing assembly (anchoring, the personal-rule guard, the static Critical allow-list), and before the
verdict, five steps run in order.

1. **Delta scope.** A surfaced finding whose file and line are in the delta (`parseChangedLines(deltaLinesBlock)`)
   is kept. A surfaced finding outside the delta is kept only if it is blocking; a non-blocking one becomes
   `posting: 'drop', filtered: 'outside-delta'` and goes to the log only. A file-level finding is in the delta when
   its file is. Housekeeper table rows are unaffected. With the delta unavailable, every finding counts as in the
   delta (a first-review scope), and the receipt says so.

2. **Candidates.** An unresolved prior thread is a resolution candidate when its code moved: `isOutdated` is true; or
   it is a LINE thread whose `path` and `line` are in the delta; or it is a FILE thread whose `path` is in the delta.
   Every other thread is `untouched`: not judged, and it stays open. With the delta unavailable, every thread is a
   candidate.

3. **Judges.** When there is at least one candidate, three `thread-judge` agents run in parallel, each with the
   candidates (id, path, line, severity, body, replies), `repoDir`, `headSha` and the path of `review-diff.patch`.
   Each prompt starts with a different seat name, so the three prompts are not byte-identical (the panel's lesson,
   #109). Each returns `{ threads: [ { id, status: "fixed" | "open" | "unclear", evidence } ] }`. A thread is
   `fixed` only when all three say `fixed`; any `open` makes it `open`; anything else is `unclear`. A judge that
   fails or omits a thread counts as `unclear` for it. `unclear` behaves as `open` everywhere below.

4. **Collisions and duplicates.** For each surfaced finding, find the nearest unresolved prior thread on the same
   path whose current `line` is within `CLUSTER_WINDOW` of the finding's line (a FILE thread matches a file-level
   finding on its path). When one exists:
   - the thread is `open`, whatever the judges said (native has just raised the same spot again);
   - the finding is not posted as a new thread. It becomes a reply on that thread, `{ inReplyTo: rootId, body }`,
     with the body `Still present at <head sha7>.` followed by the rendered finding, and the finding is marked
     `posting: 'reply'`. It still counts towards the verdict if blocking.

5. **Carried blockers.** Every unresolved prior thread that is not `fixed` and whose `severity` is Critical or
   Important counts as one blocking item, `untouched` ones included: an Important comment the author has not acted on
   still blocks. These are counted, not re-posted; the thread itself is the comment.

The verdict becomes: native did not run, `NONE`; any blocking surfaced finding or carried blocker,
`REQUEST_CHANGES`; otherwise `APPROVE`. The user can still override it at the Class A prompt.

The bundle gains:

- `replies: [ { inReplyTo, body } ]` from step 4, bodies with the review marker;
- `resolve: [ threadId ]`, every `fixed` thread whose `viewerCanResolve` is true;
- `rereview: { lastReviewSha, delta: "ok" | "unavailable", resolved, open, untouched, carriedBlockers }`.

A first review returns `replies: []`, `resolve: []` and no `rereview` key.

The body gains one section after the headline and before `### Findings`:

```
### Since the last review (`abc1234`)

3 earlier comments resolved as fixed · 1 still open, blocking · 2 not touched by the new commits

- **[Important]** <short title> — `src/a.ts:42` ↳ still open
```

The list names each still-open or untouched blocking thread, so the verdict's reason is visible in the body. The
receipt's range reads `Reviewed <base>...<head>, changes since <last>`, or `…, prior review commit unavailable, whole
change in scope`.

`thread-judge` is a new agent (`agents/thread-judge.md`): tools Read, Grep and Glob; model sonnet. It judges whether
the code at the head now does what each comment asked, citing the lines it read; an author's reply that disputes the
comment is not a fix. It has no Bash and no write tool, so the reviewer guard (which binds `*-reviewer` Bash
calls) has nothing to bind.

### `review-post publish`: replies and resolutions

The plan gains `resolve: [ "<thread node id>" ]`. Replies already exist in the plan and need no change.

After a successful submit (exit 0 paths only), `publish` resolves each listed thread with `resolveReviewThread`
(`threadId`, `resolutionReason: ADDRESSED`). Before each, it re-reads the thread and resolves only when it is still
unresolved, its first comment is the viewer's and carries the marker, and `viewerCanResolve` is true; otherwise it
records the thread under `resolveSkipped` with the reason. A GitHub failure records it under `resolveFailed`. Neither
changes the exit status: the review is already public, and an open thread is the safe side. A cancel, a refused
submit or `submit_unknown` resolves nothing.

Resolution cannot join the pending review (GitHub has no such input), so a published review whose resolutions
partly fail is possible. That outcome only leaves a fixed thread open, which the next re-review or the author can
close.

### `review-gh-pr` prose

- **Stage 1.** "Detect self-re-review" is unchanged, except that on a self-re-review it also runs
  `review-post threads --repo "$OWNER_REPO" --pr "$ARGUMENTS"` and keeps the unresolved entries as `$PRIOR_THREADS`.
  A failure warns and continues as a first review.
- **"Self-re-review mode"** shrinks to what it now means: the pipeline runs as normal, with `$LAST_REVIEW_SHA` passed
  to `review-diff prepare` and `lastReviewSha`, `deltaLinesBlock` and `priorThreads` passed to review-core. The "What
  NOT to do" list and the "review the diff yourself" branch are deleted; review-core applies those rules.
- **Stage 3.** The reconciliation rules stay for other reviewers' threads. The suite's own threads are the bundle's:
  the host never replies to, re-raises or resolves them itself.
- **Stage 5.** The plan's `replies` are `bundle.replies` followed by Stage 3's; `resolve` is `bundle.resolve`.
- **Stage 6.** On a re-review, Class A's prompt adds one line,
  `>   Resolves <R> of your earlier comments as fixed; <O> stay open (<C> blocking)`, and the announce line adds
  ` | <R> resolved` (and ` | <F> resolutions failed` when `resolveFailed` is non-empty, listed beneath it).

`/pre-review` has no earlier review and is unchanged.

## Tests

- `test_review_diff.sh`: the delta walk on fixtures for a linear fix-up, a rebase onto a moved base (base-only lines
  absent from the delta), a merge from the base, a deletion run present in both walks, a file whose delta is empty,
  and a missing `<lastReviewSha>` that the stub fetch cannot supply (`delta_count=unavailable`, no file, exit 0).
- `test_review_post.sh`, `threads`: marker and author filtering, pagination of threads, severity parsing, body and
  reply truncation, `line: null` for outdated and file threads, and a GitHub error exiting 2.
- `test_review_post.sh`, `publish`: `resolve` runs only after a successful submit; nothing resolves on a cancel-free
  failure, a refused submit or `submit_unknown`; a thread that is resolved already, not the viewer's, without the
  marker or with `viewerCanResolve: false` lands in `resolveSkipped`; a failing resolve lands in `resolveFailed` and
  the exit stays 0.
- `test_thin_core.sh`, with stubbed agents: no re-review args leaves the bundle as today; an outside-delta Suggestion
  is dropped and an outside-delta Important kept; candidate selection (outdated, in-delta line, in-delta file,
  untouched); 3/3 `fixed` resolves, 2/3 does not, a failed judge is `unclear`; a finding beside an open thread becomes
  a reply and reopens a `fixed` thread; an untouched Important thread forces `REQUEST_CHANGES`; `viewerCanResolve:
  false` keeps a fixed thread out of `resolve`; the three judge prompts differ; the Since section and receipt text;
  delta unavailable scopes every finding and every thread in.
- Prose tests: Stage 2 no longer contains "Review the diff yourself"; Stage 5 names `bundle.replies` and
  `bundle.resolve`; `test_review_doctor.sh` expects the `review-post threads *` rule and still no `publish` rule.
- `tests/run.sh` covers the new agent's frontmatter; a structural check asserts its `tools` list holds no Bash,
  Edit or Write.

## Validation

1. **Spike, before building:** on a scratch pull request in this repository, check that `resolveReviewThread` with
   `resolutionReason: ADDRESSED` works on the user's own thread on their own pull request, that `viewerCanResolve`
   reads true there, and what it reads on a thread on someone else's pull request in a repository where the user has
   only read access (a public repository they do not own). Record the answers in `review-post`'s header.
2. **End to end,** through the dev clone on a scratch pull request with planted defects: a first review; then a push
   that fixes one Important finding, leaves a second untouched, adds a new defect, and adds a Suggestion-level smell
   on a line the first review saw. The re-review must resolve the fixed thread, keep the untouched one open and
   propose `REQUEST_CHANGES` for it, raise the new defect, and not post the old-line Suggestion. Repeat once with a
   rebase onto a moved base between the reviews.
3. The static specialists' prompts do not change, so no per-agent sweep applies. `thread-judge` is new; its n=3
   agreement on the scratch pull request is logged, and judge disagreement on real reviews is watched in the durable
   log.

## Out of scope

- Suggestion blocks, `REVIEW.md` and the other backlog items.
- Unresolving a thread the suite resolved when the problem comes back: step 4 posts a new thread for it, since the
  old one is resolved and hidden.
- Resolving other reviewers' threads, or the suite's threads that an author marked won't-fix.
- #94's turn-boundary fix.

## Assumptions

- The full pipeline runs on every re-review; #66's size threshold is dropped because native's cost no longer
  justifies one. #66 closes with a comment pointing here.
- "Code the review already saw" means the pull request's changed lines outside the delta. Blocking findings there
  still post (as the old prose's "blockers only" rule had it); non-blocking ones are dropped and logged.
- A fixed thread is resolved without asking per thread: the Class A prompt shows the count, and the user's confirm
  covers it. Three unanimous judges plus the code gate (its lines changed, nothing re-raised beside it) guard against
  resolving a live problem.
- An untouched Important thread blocks the verdict. The user can override at the prompt when the author's reply
  settled it.
- The judges run on sonnet, three seats, unanimity required; this is a starting point to revisit from the durable
  log, not a measured optimum.
- At most 50 earlier threads are judged in one re-review.
