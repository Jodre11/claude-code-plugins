# Plain commands

<!-- The canonical source. The text between the SOURCE markers below is copied into a generated
region in the review pipeline and in every agent that runs Bash. Edit it here, never a generated
copy, then run scripts/render-includes.py; tests/run.sh fails while any copy is stale.

Why it exists: Claude Code checks every part of a compound command against the user's permission
rules, and it cannot check a command that holds a substitution at all. A review that batches its
commands therefore stops for approval, or is denied, on a machine whose rules cover each command
on its own. The author's own Bash hook used to force plain commands and so hid this; the first
portability acceptance run found it. -->

<!-- BEGIN SOURCE: copied into BEGIN GENERATED regions; after editing, run scripts/render-includes.py -->
> **ONE PLAIN COMMAND PER BASH CALL — MANDATORY**
>
> Run each shell command as its own Bash call, in the form these instructions write it. Never
> join commands with `;`, `&&`, `||`, `|` or a newline, and never add `$(…)`, backticks, `cd`,
> `echo` or a redirection that the instructions do not show. To use one command's output in
> another, read it from the first call's result and write the literal value into the next
> call. To read a file, use the Read tool, not `cat`. The Bash result already reports the exit
> code, so never echo it. A batched or substituted command cannot be checked against the
> user's permission rules: it stops the review for approval, or is denied.
<!-- END SOURCE -->
