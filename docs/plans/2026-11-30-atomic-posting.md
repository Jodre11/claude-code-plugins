# Plan: atomic posting

Implements [the atomic posting spec](../specs/2026-11-30-atomic-posting.md): a new `bin/review-post publish` builds
the review as a GraphQL pending review, submits it, and deletes it on any failure; `review-gh-pr` confirms first,
writes a plan file and makes one helper call. One implementation PR on `feat/atomic-posting`, cut from `main` after
the spec merged (#174). `tests/run.sh` stays green at every commit.

## Assumptions

Defaults chosen where the spec is silent or where the repo overrides it; each is listed in the PR body.

- **A1. No allow rule for posting.** The spec has `/review-doctor` print `Bash(review-post publish *)`. The README
  (Troubleshooting) keeps posting behind a permission prompt by design, because it is outward-facing. The doctor
  therefore does not print the rule; a review now asks once to post instead of once per comment. The spec's line is
  amended in this PR.
- **A2. A per-comment refusal is classified, everything else is fatal.** A thread or reply mutation that GitHub
  answers with a GraphQL error naming the comment's anchor or path (the exact shape is settled by Task 0) is a
  per-comment refusal; any other error, or one the helper cannot classify, is a hard failure that deletes the draft.
  Misclassifying towards "fatal" costs a retry; towards "refusal" could hide a broken review.
- **A3. Body limit.** 65,536 characters unless Task 0 shows otherwise; the helper keeps it in one constant.
- **A4. IDs and URL from GraphQL.** The helper resolves the pull request's node ID and the viewer's pending reviews
  in one query (`repository.pullRequest(number:)`, `reviews(states: PENDING)` with `viewerDidAuthor`), and takes the
  published URL from `submitPullRequestReview`'s `pullRequestReview.url`.
- **A5. Test seams by environment, as `durable-log-write` does.** `REVIEW_POST_SLEEP` names the sleep command (tests
  record instead of waiting); the stub `gh` is found through `PATH`. No flag exists for either, so no permission
  rule can reach them.
- **A6. `jq` missing is a usage error.** `publish` exits 1 with "jq is required" before any GitHub call. The README's
  `jq` line names the helper as well as the reviewer guard.
- **A7. Reply probe on the reviewer's own thread.** Task 0 cannot reply to another user's thread without a second
  account; it replies to a thread the reviewer opened in an earlier, submitted review, which exercises the same
  mutation. Recorded as a limit of the validation.

## Tasks

0. **Probe.** On a scratch pull request in this repository (a one-line change on `scratch/atomic-posting-probe`), by
   hand with `gh api graphql`: create a pending review; add a `LINE` thread on a line outside the diff and record the
   error; add a `FILE` thread on a path not in the pull request and record the error; reply into the pending review
   on an earlier thread (A7); try a body over 65,536 characters; delete the draft. Record the error shapes in the
   helper's header comment and fix A2's classifier and A3's constant from them. The scratch pull request stays open
   for Task 5.
1. **`bin/review-post`.** Bash, `set -euo pipefail`, 4-space indent, header comment carrying the contract, the steps
   and the probed error shapes. `publish` parses flags (validating `--repo` as `owner/name`, `--pr` as an integer,
   `--commit` as 40-hex, `--event` from the three values), validates the plan with `jq`, then runs the spec's steps
   1–7. One function sends every request (`jq -n` builds `{query, variables}`, `gh api graphql --include --input -`),
   applies the rate-limit retry (`retry-after` or 60 s, three attempts), and splits headers from the JSON body. Reply
   lookup pages `reviewThreads(first: 100, after:)` and the comments within each thread, mapping `databaseId` to the
   thread node ID. Every hard-failure path runs one cleanup that deletes the draft, reads the review's state first
   when `submit` failed, and reports a failed delete. Output JSON is built with `jq -n`.
2. **Tests.** `tests/lib/test_review_post.sh` per the spec's Tests section. The stub `gh` is a script in a per-test
   temporary directory that appends each request body to a log and answers from an ordered list of canned responses
   (with headers, for the rate-limit cases); assertions read the log with `jq`.
3. **`review-gh-pr` prose.** In `skills/review-gh-pr/SKILL.md`, per the spec's stage list:
   - Stage 1: self-re-review discards `PENDING`;
   - Stage 4: the new-commits bullet points to Class B.2;
   - Stage 5: rename it to "Prepare the Posting Plan", keep the guard sentence, add the plan `Write`, drop the
     `NONE` skip and the `gh api` blocks;
   - Stage 6: publish on submit, the exit-2 handling, the announce line, and Class C rewritten;
   - the analysis-only guard reworded.
   The skill's posting text is not a generated region (it sits outside the `review-pipeline.md` include), so no
   render step is needed.
4. **Other references.**
   - README `jq` line (A6);
   - README Troubleshooting: posting asks once per review, through `review-post publish`;
   - the spec's `/review-doctor` line amended (A1);
   - `test_output_presentation.sh`, `test_sync_notes.sh` and `test_review_doctor.sh` per the spec (the doctor test
     asserts the rule is absent, A1).
5. **Validation.** The spec's Validation steps 2 and 3 on the scratch pull request with the dev helper, then one
   end-to-end `/review-gh-pr` on it through the dev clone (`--plugin-dir`), cancelling once and submitting once
   as `COMMENT`. Then close the scratch pull request; its branch is deleted only with the user's OK.
6. **Ship.**
   - PR, CI green, merge;
   - `claude plugin update code-review-suite@jodre11-plugins`, then ask the user to run `/reload-plugins`;
   - update the backlog memory.
