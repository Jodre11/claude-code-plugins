## Phase 0.6: CI Status Gate

<!-- CANONICAL SOURCE — do not delete.
This file is the single source of truth for the CI-status gate. The text between its SOURCE
markers is copied into a generated region in review-pipeline.md, and from there into
skills/review-gh-pr/SKILL.md and commands/pre-review.md.

WHY INLINED: same rationale as review-pipeline.md — agents skip file-path references and
must see the rule in context. PR #10 incident, 2026-05-05.

In mode `local` this section is a no-op (no PR exists). In mode `pr` it halts the
review on any non-green-and-settled CI state, except a check that is red only because a
review is missing (0.6.3), which the review itself clears. The implementer is responsible for
ensuring CI is green before requesting review; if there is doubt, that is itself a
review failure. The plugin enforces this by refusing to spend tokens on a doomed run.

MAINTENANCE: Edit this file, never a generated copy, then run scripts/render-includes.py;
tests/run.sh fails while any copy is stale. Heading levels are relative — H3 here renders as
H3 in consumers. -->

<!-- BEGIN SOURCE: copied into BEGIN GENERATED regions; after editing, run scripts/render-includes.py -->
### 0.6.1 Skip in local mode

If `$REVIEW_MODE` is `local`, skip this entire section and continue to Step 1.

### 0.6.2 Fetch CI status

Run:

```bash
gh pr checks "$ARGUMENTS" --json name,state,workflow,link,description --jq '.[]'
```

Store the parsed list as `$CI_CHECKS`. If the call fails (e.g. no CI configured), set
`$CI_CHECKS = []` and continue without gating.

### 0.6.3 Classify states

A check `c` is **green-and-settled** if `c.state` is one of `SUCCESS`, `NEUTRAL`,
`SKIPPED`, or `CANCELLED`. `CANCELLED` remains in this set because multi-trigger
workflows legitimately cancel one trigger when another takes over.

Any other state — `FAILURE`, `ERROR`, `ACTION_REQUIRED`, `TIMED_OUT`, `IN_PROGRESS`,
`PENDING`, or `QUEUED` — is **non-green**. In-progress and pending checks count as
non-green because "we don't know yet" answers the question "has CI passed?" with
"doubt", which is itself a review failure.

A non-green check is **review-gated** when it is red only because a review or approval is
missing, so the review this run would post is what clears it. Treat a check as review-gated
only when its `c.name` or `c.description` says it is waiting on a review or approval — for
example a check named `Review present`, or a description such as `needs non-author APPROVED
on <sha>`, `needs a codeowner APPROVED on head`, or `changes requested by <user> and not
followed by a later approval`.

How a check was triggered does not make it review-gated: a build or test run started by a
`pull_request_review` event still tests the code. A check that runs a review or analysis of
its own and fails on what it found (a lint, a code-scanning job, a bot reviewer reporting
findings) is not review-gated either. When it is unclear which kind a check is, it is not
review-gated.

Compute `$CI_REVIEW_GATED` = list of `(c.name, c.state)` for every review-gated check, and
`$CI_NON_GREEN` = list of `(c.name, c.state)` for every other non-green check.

### 0.6.4 Halt or proceed

If `$CI_NON_GREEN` and `$CI_REVIEW_GATED` are both empty: announce
`> CI: all checks green and settled` and continue to Step 1.

If `$CI_NON_GREEN` is empty and `$CI_REVIEW_GATED` is not: announce
`> CI: all checks green and settled except review-gated <c.name (c.state)>, ...; proceeding`
and continue to Step 1. A review-gated check never halts the review.

Otherwise, halt the review. Print:

```
> Phase 0.6 halt: CI is not green.
> Non-green checks:
> <c.name (c.state)>
> <c.name (c.state)>
> ...
>
> The implementer is responsible for ensuring CI is green before requesting review.
> Wait for CI to settle (or fix the failures) and re-invoke. The plugin will not
> spend tokens on a review whose answer to "has CI passed?" is "doubt".
```

The halt is final — there is no acknowledge-to-proceed prompt. Stop the pipeline cleanly.

<!-- COUPLING: this hard halt is the only CI guard. The verdict is computed in code
(the verdict step in `workflows/review-core.js`), which never reads CI state: if review-core
is reached, every check that tests the code is green by construction.

The review-gated exemption does not breach that: such a check carries no signal about the
code, only about whether a review exists, and the review this run posts is what clears it.
Halting on it deadlocks: the gate waits for the review and the review waits for the gate.
Keep the exemption that narrow.

If this halt is ever softened further — restoring an acknowledge-to-proceed path, exempting
specific check states such as `TIMED_OUT`, or reintroducing a transient-vs-definitive
classification — add a CI rule to review-core's verdict as defence in depth. A single
softened gate with no verdict-side check would let review-core emit APPROVE on a failing CI
state, a real correctness regression. -->
<!-- END SOURCE -->

