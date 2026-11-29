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
    calls=$(grep -oE '`(ruff check|nbqa --addopts=)[^`]*<[^`]*`' "$agent" | wc -l | tr -d ' ')
    bare=$(grep -oE '`(ruff check|nbqa --addopts=)[^`]*<[^`]*`' "$agent" | grep -vc -- '--no-cache' || true)
    assert_equals 3 "$calls" "ruff-reviewer has three ruff commands"
    assert_equals 0 "$bare" "every ruff command carries --no-cache"
}
