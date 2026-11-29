---
name: review-doctor
description: Checks this machine's setup for code-review-suite and prints the permission rules a review needs
allowed-tools: Bash(review-doctor *)
---

Run this one command, exactly as written, as a single Bash call:

```bash
review-doctor --temp-dir /tmp/claude-${CLAUDE_SESSION_ID}/
```

Show its output to me verbatim, in a code block. Do not run any other command, do not change any
file, and do not add the printed rules to a settings file yourself: I decide where they go. After
the output, add at most two sentences naming any `missing` or `warn` line that blocks a review.
