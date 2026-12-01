#!/usr/bin/env bash
# The static specialists that still run on a fork PR must not let the reviewed tree's tool config
# redirect a write: trivy loads no trivy.yaml (its output key names any file), and every ruff call
# skips the cache (its cache-dir names any directory).

test_static_tool_isolation_trivy_ignores_tree_config() {
    local agent="$REPO_ROOT/plugins/code-review-suite/agents/trivy-reviewer.md" calls bare
    calls=$(grep -c '^trivy config ' "$agent" || true)
    bare=$(grep '^trivy config ' "$agent" | grep -vc -- '--config= ' || true)
    assert_equals 1 "$calls" "trivy-reviewer has one trivy config command"
    assert_equals 0 "$bare" "every trivy config command disables trivy.yaml loading (--config=)"
}

test_static_tool_isolation_ruff_skips_cache() {
    local agent="$REPO_ROOT/plugins/code-review-suite/agents/ruff-reviewer.md" calls bare
    # A command with arguments, not the bare `ruff check` the prose names.
    calls=$(grep -oE '`ruff check [^`]*<[^`]*`' "$agent" | wc -l | tr -d ' ')
    bare=$(grep -oE '`ruff check [^`]*<[^`]*`' "$agent" | grep -vc -- '--no-cache' || true)
    assert_equals 2 "$calls" "ruff-reviewer has two ruff commands"
    assert_equals 0 "$bare" "every ruff command carries --no-cache"
}

# The housekeeper audits the review tree named by `Repo dir:`, not the session's working directory,
# which in a /review-gh-pr run is a different checkout.
test_static_tool_isolation_housekeeper_audits_repo_dir() {
    local agent="$REPO_ROOT/plugins/code-review-suite/agents/housekeeper-reviewer.md" lit bare
    for lit in \
        '## Target tree (MANDATORY)' \
        'Pass `<REPO_DIR>` as' \
        'the engine'"'"'s `--root`' \
        'Never pass the' \
        'git -C <REPO_DIR> diff --name-only'; do
        if grep -qF -- "$lit" "$agent"; then
            pass "housekeeper contract: contains '$lit'"
        else
            fail "housekeeper contract: contains '$lit'" "not found in $agent"
        fi
    done
    bare=$(grep -E '^ *git ' "$agent" | grep -vc -- 'git -C <REPO_DIR> ' || true)
    assert_equals 0 "$bare" "every housekeeper git command runs with -C <REPO_DIR>"
}

# jbinspect inspects only the tree under Repo dir (the review worktree), finds .slnx as well as .sln, runs each
# solution once in the foreground, and never reports a clean pass for a tree it did not inspect. PR 511 of a C#
# repo found no *.sln in the worktree (it uses .slnx), searched the session checkout on main instead, waited on a
# backgrounded run with tail -f, and still reported ok with 0 findings.
test_static_tool_isolation_jbinspect_targets_repo_dir() {
    local agent="$REPO_ROOT/plugins/code-review-suite/agents/jbinspect-reviewer.md" lit
    for lit in \
        '## Target tree (MANDATORY)' \
        'Never search, glob or inspect the' \
        '`**/*.slnx`' \
        'no .sln or .slnx solution under Repo dir' \
        'Run each affected solution **exactly once**, in the foreground' \
        'Never set `run_in_background`' \
        'Never run a' \
        '`ok` only when every affected solution was inspected under `$REPO_DIR`' \
        'Never report it'; do
        if grep -qF -- "$lit" "$agent"; then
            pass "jbinspect contract: contains '$lit'"
        else
            fail "jbinspect contract: contains '$lit'" "literal not found in $agent"
        fi
    done
    for lit in "find \"\$REPO_DIR\" -name '*.sln'" '0 findings — could not determine solution'; do
        if grep -qF -- "$lit" "$agent"; then
            fail "jbinspect contract: omits '$lit'" "the .sln-only search or the clean-pass skip is back"
        else
            pass "jbinspect contract: omits '$lit'"
        fi
    done
}
