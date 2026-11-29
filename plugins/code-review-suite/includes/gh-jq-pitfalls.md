# `gh --jq` pitfalls

<!-- The canonical source. The text between the SOURCE markers below is copied into a generated
region in every command or skill that runs `gh --jq`. Edit it here, never a generated copy,
then run scripts/render-includes.py; tests/run.sh fails while any copy is stale. It is inlined
because agents skip a "follow the instructions in <file>" reference. -->

<!-- BEGIN SOURCE: copied into BEGIN GENERATED regions; after editing, run scripts/render-includes.py -->
**`gh --jq` pitfalls.** `gh` uses `gojq` (Go jq), which does **not** support `!=`. The `!` is
also mangled by zsh shell escaping. Use the `| not` idiom instead, in every `--jq` filter:

```jq
# WRONG — will error or silently break:
select(.state != "APPROVED")

# CORRECT:
select(.state == "APPROVED" | not)
```
<!-- END SOURCE -->
