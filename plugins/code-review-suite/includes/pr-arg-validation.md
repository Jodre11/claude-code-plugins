# PR argument validation

<!-- The canonical source. The text between the SOURCE markers below is copied into a generated
region in every command or skill that takes a PR argument. Edit it here, never a generated copy,
then run scripts/render-includes.py; tests/run.sh fails while any copy is stale. It is inlined
because agents skip a "follow the instructions in <file>" reference, and a plugin installed
from the marketplace has no includes/ path the model can resolve. -->

<!-- BEGIN SOURCE: copied into BEGIN GENERATED regions; after editing, run scripts/render-includes.py -->
**PR argument validation.** Validate that `$ARGUMENTS` matches `^[0-9]+$` (PR number) or
`^https://github\.com/[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+/pull/[0-9]+$` (PR URL). If neither
matches, report the error and stop. Then set `$PR_NUMBER`: the argument itself when it is a
number, otherwise the digits after `/pull/` in the URL. Use `$PR_NUMBER`, never the raw
argument, wherever a plain number is needed: a `{pr}` or `{number}` placeholder, a
`review-post --pr` flag, and a durable-log ident. `gh pr view` and `gh pr checks` accept
either form.
<!-- END SOURCE -->
