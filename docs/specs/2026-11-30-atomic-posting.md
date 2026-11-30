# Atomic posting: a review reaches the pull request whole or not at all

## Summary

When `/review-gh-pr` posts a review, each comment goes up on its own and the verdict follows separately, after the
user confirms. If the run fails part-way through, or the user cancels at the confirmation prompt, the pull request
is left with some of the comments and no verdict, which reads as a finished review that says less than the real
one. This change stages the whole review as a draft that only the reviewer can see, and publishes it in one step
once the user confirms; a cancel or a failure discards the draft, so the author sees all of the review or none of
it. The posting moves from model-followed prose into a small tested helper, as `review-diff prepare` (#172) did for
the diff facts. It is the next item on the code-review-suite backlog after #171.

## Problem

`skills/review-gh-pr/SKILL.md` posts in two stages:

- **Stage 5** posts every `bundle.comments[i]` with its own `gh api .../pulls/{pr}/comments` call (a line comment,
  a file comment with `subject_type=file`, or a reply with `in_reply_to`). Each call publishes immediately as a
  single-comment review.
- **Stage 6** then runs Class B (PR closed or merged, head advanced) and the Class A confirmation prompt, and only
  then submits the verdict with `gh pr review`.

So the comments are public before the user has confirmed anything. `[n]` at the Class A prompt, a Class B refusal,
or `n` at the `NONE` prompt all leave the comments posted with no verdict. Class C's failure rule ("stop, ask retry
/ skip / cancel; no silent partial submissions") cannot keep that promise: by the time a comment fails, the earlier
ones are already public, and "cancel the whole submission" cannot take them back.

Three further defects sit on the same path:

1. The verdict command, `gh pr review "$ARGUMENTS" --<flag> --input -`, uses a flag `gh pr review` does not have
   (it takes `-b` or `-F/--body-file`). It works only when the model improvises around it.
2. Stage 4 says to move `commit_id` to a newly pushed head; Class B.2 says comments anchor to the analysed
   `$HEAD_SHA`. The two contradict each other. B.2 is right: the lines were checked against `$HEAD_SHA`.
3. A comment GitHub rejects for its line (a 422 because the line is not in the diff GitHub holds) can only be
   retried or skipped, and skipping drops the finding.

## GitHub API facts this design rests on

Checked on 2026-11-30 against the REST docs and by introspecting the live GraphQL schema.

- REST `POST /repos/{o}/{r}/pulls/{pr}/reviews` takes `event`, `body`, `commit_id` and `comments[]`, but a
  `comments[]` item has only `path`, `position`, `body`, `line`, `side`, `start_line` and `start_side`; there is
  **no `subject_type`**. A file-level comment cannot go into that one call, so one REST call is not enough.
- GraphQL `addPullRequestReview` (no `event`) creates a **pending** review, visible only to its author, and takes
  `threads: [DraftPullRequestReviewThread]` (`path`, `line`, `side`, `startLine`, `startSide`, `body`, and no
  `subjectType`) and `commitOID`.
- `addPullRequestReviewThread` takes `pullRequestReviewId` and `subjectType` (`LINE` or `FILE`), so file-level
  threads can join the pending review.
- `addPullRequestReviewThreadReply` takes `pullRequestReviewId` and `pullRequestReviewThreadId`, so replies to
  other reviewers' threads can join it too.
- `submitPullRequestReview` publishes it with an `event` and a `body`; `deletePullRequestReview` discards it.
- A user has at most one pending review per pull request.
- The REST docs state no limit on comment count; content creation can trigger secondary rate limits.

Not documented, and settled by the scratch-PR validation below: whether one bad line in `addPullRequestReview`'s
`threads` fails the whole call, and the exact error GitHub returns for a bad line.

## Design

### `bin/review-post`

A new bash helper (with `jq` and `gh`, the same dependencies as `durable-log-write`) owns every GitHub write a
review makes. It builds each GraphQL request with `jq` and sends it with `gh api graphql --input -`, so no comment
body ever passes through shell quoting. Each subcommand prints one JSON object on stdout and exits 0 on success,
1 on a usage or validation error, and 2 on a GitHub refusal it has reported in the JSON.

```
review-post stage   --repo <owner/name> --pr <n> --commit <40-hex> --plan <path>
review-post submit  --repo <owner/name> --pr <n> --review <node-id> --event APPROVE|REQUEST_CHANGES|COMMENT
review-post discard --repo <owner/name> --pr <n> --review <node-id>
```

**The plan file** is the bundle's post-set plus the replies the orchestrator wrote in Stage 3:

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
Stage 1's query returns it; the helper looks up the thread's node ID itself, so the Stage 1/4 GraphQL queries and
their sync note do not change. `stage` checks the plan before writing anything: valid JSON, a non-empty `body`, every
comment with a `path` and a `body` and exactly one of `line` + `side` (`side` `LEFT` or `RIGHT`) or
`subjectType: "file"`, and every reply with an integer `inReplyTo` and a `body`. A bad plan exits 1.

**`stage`** builds the pending review:

1. **Clear the way.** Query the viewer's pending reviews on the pull request. A pending review whose body carries
   the review marker `<!-- code-review-suite -->` is a draft from an interrupted run: delete it and report its ID
   under `cleared`. Any other pending review is the user's own draft: exit 2 with
   `{"error":"pending_review_exists","review":"<id>"}` and touch nothing.
2. **Create** the pending review with `addPullRequestReview` (`commitOID` = `--commit`, `body` = the plan's body)
   and every line comment as a `threads` entry, in plan order. The body goes in at creation so step 1 recognises an
   abandoned draft.
3. **Isolate a bad line.** If the create call fails for a thread, create the review with no threads instead and add
   each line comment on its own with `addPullRequestReviewThread` (`subjectType: LINE`). A line GitHub refuses is
   retried once as a file-level thread on the same path; that is a **demotion**, reported under `demoted` with its
   path and line. If the file-level retry also fails (the path is not in the pull request), the comment goes under
   `unanchored`.
4. **File-level comments** go in with `addPullRequestReviewThread` (`subjectType: FILE`); a refusal goes under
   `unanchored`.
5. **Replies** go in with `addPullRequestReviewThreadReply` (`pullRequestReviewId` = the pending review). A reply
   whose thread cannot be found, or whose thread GitHub refuses, goes under `skippedReplies`; a reply is never
   turned into a new thread.
6. **Keep unanchored findings.** If anything is `unanchored`, `stage` appends a `### Not anchored` section to the
   review body, one entry per comment (`` `path` `` and the comment's body), using `updatePullRequestReview`, so
   no finding is lost. This is a deterministic, code-owned addition to `bundle.bodyText` and is the only change
   ever made to it.

Any other failure (authentication, network, rate limit, a malformed response) deletes the pending review and exits
2 with the error, so a failed `stage` never leaves a draft behind. It prints:

```json
{ "review": "<node-id>", "threads": 14, "replies": 2,
  "demoted": [ { "path": "...", "line": 40 } ], "unanchored": [], "skippedReplies": [], "cleared": null }
```

A secondary-rate-limit response (a 403 or 429 with `retry-after`, or a body naming the secondary rate limit) is
retried after the stated delay, at most three times, before it counts as a failure.

**`submit`** calls `submitPullRequestReview` with the event (the body is already on the review) and prints
`{"url": "<review html url>"}`. A refusal (for example GitHub refusing `APPROVE` on the reviewer's own pull request)
exits 2 and leaves the pending review in place for the caller to decide.

**`discard`** calls `deletePullRequestReview` and is idempotent: a review that is already gone is success.

### `review-gh-pr` stages

The stage numbers and the Class A/B/C headings stay, so the structure tests keep their anchors; their content
changes.

- **Stage 4** keeps its re-fetch. Its instruction to move `commit_id` to a new head is removed: the review anchors to
  the analysed `$HEAD_SHA`, as B.2 already says.
- **Stage 5 becomes "Stage the review".** Under `$ANALYSIS_ONLY = true` it is skipped entirely (the existing guard
  sentence stays word for word). Otherwise: run Class B (moved here from the start of Stage 6, unchanged, so a
  closed or merged pull request stops before anything is written); `Write` the plan to
  `$RESOLVED_TEMP_DIR/review-plan.json`; run `review-post stage --commit $HEAD_SHA`. On exit 2 with
  `pending_review_exists`, tell the user they have a draft review on this pull request in GitHub, and stop without
  posting; on any other exit 2, show the error and stop (nothing was posted). For a `NONE` bundle, staging runs as
  for any other verdict.
- **Stage 6** keeps the `NONE` prompt and Class A; their counts line gains the staging result when non-empty
  (`> Staged: 14 comments, 2 replies; 1 moved to file level; 0 not anchored`). Then:
  - submit as proposed or overridden → `review-post submit --event <FINAL_VERDICT>` and announce the URL as today;
  - cancel (`[n]`, or `n` at the `NONE` prompt) → `review-post discard`, and say nothing was posted;
  - a `submit` refusal → show GitHub's reason and ask: submit as `COMMENT` `[c]`, keep it as a draft in GitHub for
    the user to finish there `[k]`, or discard `[d]` (default).
- **Class C** is rewritten to describe the helper: the plan's contents, the order (stage, confirm, submit or
  discard), demotion and the `Not anchored` section, and that nothing is public until `submit`. The per-comment
  `gh api` blocks, the `EOF_COMMENT_BODY` convention, "each comment must be a separate API call" and the
  `gh pr review --input -` block are deleted. "Each comment is its own thread and resolves independently" stays
  true: every comment is still its own thread.
- **Self-re-review detection** (Stage 1) discards entries whose `state` is `PENDING`, so a draft left by an
  interrupted run is never read as a prior review.

`/review-doctor` prints `Bash(review-post *)`. The helper's `gh` calls happen inside it, so no `gh api` rule is
needed.

### Relation to #94

#94 (posting can drop silently under `claude -p`, because the Workflow's result arrives on a later turn) stays a
separate issue. This change does not touch the turn boundary, but it shrinks what has to happen after it to a
`Write` and two `review-post` calls, which makes #94's third option (a headless entry point that posts the bundle
itself) a thin wrapper over `review-post`. #94 gets a comment saying so.

## Tests

`tests/lib/test_review_post.sh`, with a stub `gh` first on `PATH` that records each request body and answers from
per-case fixtures:

- plan validation: each malformed shape exits 1 and makes no `gh` call;
- the happy path: one `addPullRequestReview` carrying every line thread and the body, then one
  `addPullRequestReviewThread` per file comment, then one reply call per reply; output counts match;
- a create call refused for a thread: the fallback adds threads one by one; the refused line is retried as `FILE`
  and reported under `demoted`; a path refused at both levels lands in `unanchored`, and the `Not anchored` section
  is appended in plan order;
- a reply whose `inReplyTo` matches no thread lands in `skippedReplies` and creates no thread;
- a marker-bearing pending review is deleted and reported in `cleared`; any other pending review exits 2 with
  `pending_review_exists` and makes no write;
- a hard failure after creation deletes the pending review and exits 2;
- a secondary rate limit is retried after `retry-after`, and gives up after three attempts;
- comment bodies with quotes, backticks, `$`, a line holding only `EOF`, and non-ASCII text reach the request body
  byte for byte;
- `submit` sends the event; a refusal exits 2 and sends no delete; `discard` of a missing review exits 0.

Prose tests:

- `test_output_presentation.sh`'s `subject_type` check now asserts Class C hands file-level entries to
  `review-post` (`subjectType: "file"` in the plan) rather than a `gh api ... subject_type=file` call.
- `test_sync_notes.sh`: the Stage 5 analysis-only guard keeps its sentence under the new heading (the extraction
  regex follows the heading rename); Stage 6 must not contain `gh pr review` or `pulls/{pr}/comments`; Stage 1's
  self-re-review rule must discard `PENDING`.
- `test_review_doctor.sh` expects `Bash(review-post *)`.
- The conventions tests already cover the new file's executable bit and line endings.

## Validation

Live, on a scratch pull request in this repository (as #140 was), with the dev clone's `bin/review-post` run by
hand against a hand-written plan:

1. Settle the undocumented facts: a `threads` entry on a line outside the diff (does the whole create fail, and
   with what error), and a reply into a pending review on another user's thread.
2. Stage a plan with line, file and reply comments and one bad line; confirm with an unauthenticated read of the
   pull request's reviews and comments (the repository is public) that nothing is visible; then `submit --event COMMENT` and confirm everything appears as one review with
   the demotion in place.
3. Stage and `discard`; confirm nothing remains, and that a second `stage` after a killed one clears the leftover.

Then one end-to-end `/review-gh-pr` on the scratch pull request through the dev clone, cancelling at `[n]` once
(nothing appears) and submitting once. No Haiku specialist's prompt changes, so no per-agent sweep applies.

## Out of scope

- #94's turn-boundary fix.
- `/address-pr-comments`' replies, which post one at a time by design (each answers one thread as it is handled).
- Multi-line comments (`startLine`): the bundle carries none today.
- Incremental re-review that resolves the suite's own earlier threads (the next backlog item).

## Assumptions

- A line GitHub refuses is demoted to a file-level comment without asking, in line with the suite's rule that a bad
  anchor demotes a finding and never drops it.
- A pending review the user wrote by hand is never deleted or added to; the run stops and says so.
- On a `submit` refusal the default is to discard, because the report is already on screen and a stray draft blocks
  the next run's staging.
- A `NONE` bundle is staged before its prompt, like any other, so the prompt can report demotions; a `n` answer
  discards it.
