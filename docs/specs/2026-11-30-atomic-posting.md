# Atomic posting: a review reaches the pull request whole or not at all

## Summary

When `/review-gh-pr` posts a review, each comment goes up on its own before the user has confirmed anything, and the
verdict follows separately after the confirmation prompt. If the run fails part-way through, or the user cancels at
the prompt, the pull request is left with some of the comments and no verdict, which reads as a finished review
that says less than the real one. This change posts nothing until the user confirms, then builds the whole review as
a draft only the reviewer can see and publishes it in one step; a failure discards the draft, so the author sees all
of the review or none of it. The posting moves from model-followed prose into a small tested helper, as
`review-diff prepare` (#172) did for the diff facts. It is the next item on the code-review-suite backlog after
#171.

## Problem

`skills/review-gh-pr/SKILL.md` posts in two stages:

- **Stage 5** posts every `bundle.comments[i]` with its own `gh api .../pulls/{pr}/comments` call (a line comment,
  a file comment with `subject_type=file`, or a reply with `in_reply_to`). Each call publishes immediately as a
  single-comment review. A `NONE` bundle skips this stage (SKILL.md:847).
- **Stage 6** then runs Class B (PR closed or merged, head advanced) and the Class A confirmation prompt, and only
  then submits the verdict with `gh pr review`.

So for an `APPROVE` or `REQUEST_CHANGES` bundle the comments are public before the user has confirmed anything. `[n]`
at the Class A prompt, or a Class B refusal, leaves them posted with no verdict. Class C's failure rule ("stop, ask
retry / skip / cancel; no silent partial submissions", SKILL.md:1117) cannot keep that promise: by the time a
comment fails, the earlier ones are already public, and "cancel the whole submission" cannot take them back. (A
`NONE` bundle posts only after `p` at its prompt, so its cancel path is clean today; its mid-posting failure is
not.)

Three further defects sit on the same path:

1. The verdict command, `gh pr review "$ARGUMENTS" --<flag> --input -`, uses a flag `gh pr review` does not have
   (it takes `-b` or `-F/--body-file`). It works only when the model improvises around it.
2. Stage 4's new-commits bullet (SKILL.md:836) says to move `commit_id` to the new head and to "re-fetch the diff and
   re-evaluate findings against the new head". Both contradict the sealed bundle the orchestrator "cannot alter"
   (SKILL.md:952) and Class B.2, which anchors comments to the analysed `$HEAD_SHA`. B.2 is right: the lines were
   checked against `$HEAD_SHA`.
3. review-core's `anchorFinding` (`workflows/review-core.js:460-473`) already keeps every bundle comment on a line
   the local diff says changed, demoting the rest to file level or the body. Two cases can still draw a 422 for a
   line: a standalone comment the orchestrator writes in Stage 3, which skips that guard, and a local diff that
   disagrees with the diff GitHub holds. Today such a comment can only be retried or skipped, and skipping drops the
   finding.

## GitHub API facts this design rests on

Checked on 2026-11-30 against the REST docs and by introspecting the live GraphQL schema.

- REST `POST /repos/{o}/{r}/pulls/{pr}/reviews` takes `event`, `body`, `commit_id` and `comments[]`, but a
  `comments[]` item has only `path`, `position`, `body`, `line`, `side`, `start_line` and `start_side`; there is
  **no `subject_type`**. A file-level comment cannot go into that one call, so one REST call is not enough.
- GraphQL `addPullRequestReview` with no `event` creates a **pending** review, visible only to its author; it takes
  `pullRequestId`, `commitOID` and `body`.
- `addPullRequestReviewThread` takes `pullRequestReviewId`, `path`, `line`, `side` and `subjectType` (`LINE` or
  `FILE`), so line and file threads can join the pending review.
- `addPullRequestReviewThreadReply` takes `pullRequestReviewId`, `pullRequestReviewThreadId` and `body`, so replies to
  other reviewers' threads can join it too.
- `updatePullRequestReview` changes a pending review's body.
- `submitPullRequestReview` takes `pullRequestReviewId`, `event` and `body`; `deletePullRequestReview` takes only
  `pullRequestReviewId`.
- A user has at most one pending review per pull request.
- The REST docs state no limit on comment count; content creation can trigger secondary rate limits.

Settled by the scratch-PR validation below: the error GitHub returns for a bad line in `addPullRequestReviewThread`,
whether a reply into a pending review works on another user's thread, and the review body's size limit.

## Design

### `bin/review-post publish`

A new bash helper (with `jq` and `gh`, the same dependencies as `durable-log-write`) owns every GitHub write a
review makes, in one subcommand:

```
review-post publish --repo <owner/name> --pr <n> --commit <40-hex> \
    --event APPROVE|REQUEST_CHANGES|COMMENT --plan <path>
```

It builds each GraphQL request with `jq` and sends it with `gh api graphql --input -`, so no comment body passes
through shell quoting. It prints one JSON object on stdout and exits 0 when the review is published, 1 on a usage or
plan error (no GitHub call made), and 2 on a GitHub failure it has reported in the JSON. The draft exists only for
the length of one `publish` call: it is never held across a prompt, so nothing else can find it half-built.

**The plan file** is the bundle's post-set plus what the orchestrator wrote in Stage 3:

```json
{
  "body": "<bundle.bodyText>",
  "comments": [ { "path": "...", "line": 12, "side": "RIGHT", "body": "..." },
                { "path": "...", "subjectType": "file", "body": "..." } ],
  "replies": [ { "inReplyTo": 123456789, "body": "..." } ]
}
```

`comments` is `bundle.comments` copied unchanged, followed by any standalone comments Stage 3 wrote (on a resolved
thread whose issue is still present). `replies[].inReplyTo` is the `databaseId` of any comment in an open thread, as
Stage 1's query returns it; the helper finds the thread's node ID itself, paging through every `reviewThreads` page,
so the Stage 1/4 GraphQL queries and their sync note do not change. Before any GitHub call the helper checks the
plan: valid JSON, a non-empty `body`, every comment with a `path` and a `body` and exactly one of `line` + `side`
(`LEFT` or `RIGHT`) or `subjectType: "file"`, and every reply with an integer `inReplyTo` and a `body`.

**Steps:**

1. **Clear the way.** Query the viewer's pending reviews on the pull request. One whose body carries the review
   marker `<!-- code-review-suite -->` was left by a `publish` that was killed part-way: delete it and report its ID
   under `cleared`. Any other pending review is the user's own draft: exit 2 with
   `{"error":"pending_review_exists"}` and write nothing.
2. **Create** the pending review with `addPullRequestReview` (`commitOID` = `--commit`, `body` = the plan's body).
   The body goes in at creation so step 1 recognises an abandoned draft.
3. **Line comments**, in plan order, each with `addPullRequestReviewThread` (`subjectType: LINE`). A line GitHub
   refuses is retried once as a file-level thread on the same path and reported under `demoted` with its path and
   line. If that also fails, the comment goes under `unanchored`.
4. **File-level comments** with `addPullRequestReviewThread` (`subjectType: FILE`); a refusal goes under
   `unanchored`.
5. **Replies** with `addPullRequestReviewThreadReply`. A reply whose thread cannot be found, or that GitHub refuses,
   goes under `skippedReplies`; a reply is never turned into a new thread.
6. **Keep unanchored findings.** If anything is `unanchored`, a `### Not anchored` section (one entry per comment:
   `` `path` `` and its body) is inserted into the body just before the review marker, with
   `updatePullRequestReview`. If that would pass GitHub's body limit, the section is cut at the last whole entry and
   ends with `…and N more`. This is the only change ever made to `bundle.bodyText`, and it is made in code.
7. **Submit** with `submitPullRequestReview` (`event` = `--event`).

Any failure in steps 2–7 that is not a per-comment refusal (authentication, network, a malformed response, a
`submit` refusal such as `APPROVE` on the reviewer's own pull request) deletes the pending review and exits 2 with
GitHub's message. If `submit` returns an error, the helper first reads the review's state: a review that is in fact
`SUBMITTED` counts as success; when neither the submit nor that read gets an answer, the review may be public, so
the helper deletes nothing and exits 2 with `submit_unknown`, and the skill tells the user to check the pull request
rather than retry. If the delete itself fails, the JSON says a draft remains, visible only to the user,
which the next `publish` clears. A failed `publish` therefore leaves nothing public, and re-running the same command
is always safe.

A secondary-rate-limit response (a 403 or 429 whose body names the secondary rate limit, read with
`gh api --include` so the headers are visible) is retried after its `retry-after` header, or 60 seconds when there is
none, at most three times per call, before it counts as a failure.

On success it prints:

```json
{ "url": "<review html url>", "threads": 14, "replies": 2,
  "demoted": [ { "path": "...", "line": 40 } ], "unanchored": [], "skippedReplies": [], "cleared": null }
```

### `review-gh-pr` stages

The stage numbers and the Class A/B/C headings stay inside Stage 6, so the structure tests keep their anchors; their
content changes as follows.

- **Stage 1, self-re-review detection** discards entries whose `state` is `PENDING`, so a draft left by a killed
  `publish` is never read as a prior review.
- **Stage 4** keeps its re-fetch and its duplicate and resolved-thread checks. The new-commits bullet becomes a
  pointer to Class B.2: the review stays anchored to the analysed `$HEAD_SHA` and is not re-evaluated.
- **Stage 5 becomes "Stage 5: Prepare the Posting Plan".** It keeps its analysis-only guard sentence word for word,
  then `Write`s the plan to `$RESOLVED_TEMP_DIR/review-plan.json`. It makes no GitHub call. The `NONE` skip sentence
  goes: preparing a local file is harmless whatever the verdict. The per-comment `gh api` blocks and the
  `EOF_COMMENT_BODY` convention are deleted. "Only reply to open threads" and the voice paragraph stay.
- **Stage 6** keeps Class B at its start, the `NONE` prompt and Class A unchanged. On submit (as proposed or
  overridden, or `p` at the `NONE` prompt) it runs `review-post publish --commit $HEAD_SHA --event <FINAL_VERDICT>`;
  a cancel writes nothing. The announce line gains the result when non-empty:
  `> Review submitted: <FINAL_VERDICT> (<provenance>) | URL: <url> | 1 moved to file level, 0 not anchored`.
  On exit 2:
  - `pending_review_exists` → tell the user they have a draft review on this pull request in GitHub, which must be
    submitted or discarded there first, and stop;
  - any other failure → show GitHub's message and ask: retry `[r]`, submit as `COMMENT` instead `[c]` (only when the
    verdict was not already `COMMENT`), or stop `[n]` (default). Nothing has been posted.
- **Class C** is rewritten to describe the plan and `publish`: what goes into the plan, that nothing is public until
  `publish` succeeds, demotion, the `Not anchored` section, and that re-running after a failure is safe. The
  `gh pr review --input -` block and "each comment must be a separate API call" go; every comment is still its own
  thread and resolves independently.
- **The analysis-only guard** in Stage 6 (SKILL.md:997) reads "Do NOT call `review-post`, or present any confirmation
  prompt", since `gh pr review` and `gh api .../comments` no longer appear anywhere in the skill.

`/review-doctor` prints no rule for `review-post`: posting is outward-facing, so it keeps its permission prompt (now
one per review instead of one per comment), as the README's Troubleshooting section already says of `gh api`. It
does print an `Edit` rule for the plan file, which is local. (Amended in the implementation PR; the spec first had
the doctor allow `Bash(review-post publish *)`.)

### Relation to #94

#94 (posting can drop silently under `claude -p`, because the Workflow's result arrives on a later turn) stays a
separate issue. This change does not touch the turn boundary, but it shrinks what has to happen after it to a
`Write` and one `review-post publish`, which makes #94's third option (a headless entry point that posts the bundle
itself) a thin wrapper over the helper. #94 gets a comment saying so.

## Tests

`tests/lib/test_review_post.sh`, with a stub `gh` first on `PATH` that records each request body and answers from
per-case fixtures:

- plan validation: each malformed shape exits 1 and makes no `gh` call;
- the happy path: create, one thread call per line and per file comment, one reply call per reply, submit; output
  counts match;
- a line refused as `LINE` is retried as `FILE` and reported under `demoted`; a path refused at both levels lands in
  `unanchored`, and the `Not anchored` section is inserted before the marker in plan order; an oversized section is
  cut with `…and N more`;
- a reply whose `inReplyTo` matches no thread lands in `skippedReplies` and creates no thread; a reply whose thread is
  on the second `reviewThreads` page is found;
- a marker-bearing pending review is deleted and reported in `cleared`; any other pending review exits 2 with
  `pending_review_exists` and makes no write;
- a hard failure after creation, and a `submit` refusal, each delete the pending review and exit 2; a `submit` error
  on a review whose state reads `SUBMITTED` exits 0; a failed delete is reported as a remaining draft;
- a secondary rate limit is retried after `retry-after`, after 60 seconds without it (the stub's clock is faked), and
  gives up after three attempts;
- comment bodies with quotes, backticks, `$` and non-ASCII text reach the request body byte for byte.

Prose tests:

- `test_output_presentation.sh`'s `subject_type` check now asserts Class C hands file-level entries to
  `review-post` through the plan (`subjectType: "file"`) rather than a `gh api ... subject_type=file` call.
- `test_sync_notes.sh`: the Stage 5 extraction follows the heading rename and still finds the analysis-only guard
  sentence; Stage 6 must not contain `gh pr review` or `pulls/{pr}/comments`; Class B stays inside Stage 6; Stage 1's
  self-re-review rule must discard `PENDING`.
- `test_review_doctor.sh` expects the plan file's `Edit` rule and no `review-post` rule.
- The conventions tests already cover the new file's executable bit and line endings.

## Validation

Live, on a scratch pull request in this repository (as #140 was), with the dev clone's `bin/review-post` run by
hand against hand-written plans:

1. Settle the open facts: the error for a line outside the diff, a reply into the pending review on another user's
   thread, and the body limit.
2. Publish a plan with line, file and reply comments and one bad line as `COMMENT`; confirm everything appears as one
   review with the demotion in place.
3. Kill a `publish` after the create call; confirm with an unauthenticated read of the pull request (the repository
   is public) that nothing is visible, then that the next `publish` clears the leftover.

Then one end-to-end `/review-gh-pr` on the scratch pull request through the dev clone, cancelling at `[n]` once
(nothing appears) and submitting once. No Haiku specialist's prompt changes, so no per-agent sweep applies.

## Out of scope

- #94's turn-boundary fix.
- `/address-pr-comments`' replies, which post one at a time by design (each answers one thread as it is handled).
- Multi-line comments (`startLine`): the bundle carries none today.
- Incremental re-review that resolves the suite's own earlier threads (the next backlog item).

## Assumptions

- The user confirms before anything is written, so the prompt cannot show demotions; they appear in the announce
  line. `anchorFinding` makes them rare, and holding a draft across the prompt would take the user's only
  pending-review slot on the pull request for as long as they take to answer.
- A line GitHub refuses is demoted to a file-level comment without asking, in line with the suite's rule that a bad
  anchor demotes a finding and never drops it.
- A pending review the user wrote by hand is never deleted or added to; the run stops and says so.
- A failed `publish` offers retry, `COMMENT` or stop, and stopping is the default; a draft is never kept for the user
  to finish in GitHub.
