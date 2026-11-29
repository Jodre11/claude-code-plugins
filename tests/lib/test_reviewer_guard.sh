#!/usr/bin/env bash
# Runs the plugin-owned reviewer guard's case list (tests/hooks/reviewer-guard.test.sh) as one test.

test_reviewer_guard_cases() {
    local out
    if out=$(bash "$REPO_ROOT/tests/hooks/reviewer-guard.test.sh" 2>&1); then
        pass "reviewer-guard: $(tail -n 1 <<<"$out")"
    else
        fail "reviewer-guard" "$(grep '^FAIL' <<<"$out" | head -n 5)"
    fi
}
