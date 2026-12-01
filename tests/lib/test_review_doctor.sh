#!/usr/bin/env bash
# Tests for bin/review-doctor: each check against a fixture HOME and a stub PATH, and the
# printed permission rules.

_rd_bin() { echo "$REPO_ROOT/plugins/code-review-suite/bin/review-doctor"; }

# _rd_env <dir> <claude-version> [with-jq]: a fixture HOME, repo and stub PATH under <dir>.
_rd_env() {
    local dir="$1" version="$2" with_jq="${3:-1}"
    mkdir -p "$dir/home/.claude" "$dir/repo" "$dir/stub"
    git init -q "$dir/repo"
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$version" > "$dir/stub/claude"
    chmod +x "$dir/stub/claude"
    if [[ "$with_jq" == 1 ]]; then
        ln -s "$(command -v jq)" "$dir/stub/jq"
    fi
}

# _rd_run <dir>: run the doctor with only the stub dir and the system dirs on PATH.
_rd_run() {
    local dir="$1"
    HOME="$dir/home" PATH="$dir/stub:/usr/bin:/bin" \
        "$(_rd_bin)" --repo "$dir/repo" --temp-dir "$dir/tmp/claude-x/"
}

test_review_doctor_warns_on_old_claude() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.100"
    out=$(_rd_run "$dir")
    assert_matches 'warn +Claude Code 2\.1\.100: needs 2\.1\.332' "$out" \
        "review-doctor: a Claude Code older than the minimum is a warn"
    rm -rf "$dir"
}

test_review_doctor_accepts_current_claude() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    out=$(_rd_run "$dir")
    assert_matches 'ok +Claude Code 2\.1\.400' "$out" "review-doctor: a current Claude Code is ok"
    rm -rf "$dir"
}

test_review_doctor_flags_code_review_override() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    printf '{"skillOverrides":{"code-review":"user-invocable-only"}}\n' > "$dir/home/.claude/settings.json"
    out=$(_rd_run "$dir")
    assert_matches 'warn .*skillOverrides\.code-review to "user-invocable-only".*native reviewer cannot run' \
        "$out" "review-doctor: a user-invocable-only override on code-review is a warn"
    rm -rf "$dir"
}

test_review_doctor_reports_missing_jq() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400" 0
    out=$(_rd_run "$dir")
    if [[ -x /usr/bin/jq ]]; then
        pass "review-doctor: missing jq (skipped: the system ships jq in /usr/bin)"
    else
        assert_matches 'missing +jq: .*reviewer guard' "$out" "review-doctor: a missing jq names the reviewer guard"
    fi
    rm -rf "$dir"
}

test_review_doctor_prints_project_local_eslint_rule() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    mkdir -p "$dir/repo/node_modules/.bin"
    printf '#!/bin/sh\n' > "$dir/repo/node_modules/.bin/eslint"
    chmod +x "$dir/repo/node_modules/.bin/eslint"
    out=$(_rd_run "$dir")
    assert_matches "Bash\\($dir/repo/node_modules/.bin/eslint --format=json --no-warn-ignored -- \\*\\)" "$out" \
        "review-doctor: a project-local ESLint gets a rule naming its absolute path"
    rm -rf "$dir"
}

test_review_doctor_rules_are_valid_json() {
    local dir out json
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    out=$(_rd_run "$dir")
    json=$(printf '%s\n' "$out" | sed -n '/^{$/,/^}$/p')
    # A wildcard Edit rule would let the model write a JS file and load it with an ESLint flag.
    local filter='.permissions.allow | index("Edit(//tmp/claude-*/changed-lines.txt)")
        and (map(select(test("^Edit\\(.*/\\*\\*?\\)$"))) | length == 0)'
    if printf '%s' "$json" | jq -e "$filter" >/dev/null; then
        pass "review-doctor: the printed rules parse as JSON and allow writes only to the files the suite names"
    else
        fail "review-doctor: the printed rules parse as JSON and allow writes only to the files the suite names" "$json"
    fi
    rm -rf "$dir"
}

# Each analyser rule ends in `-- *`, so its wildcard admits only paths, and each agent runs exactly
# that prefix with `--` before its paths: a rule and its agent drifting apart would prompt every run.
test_review_doctor_analyser_rules_end_options() {
    local dir out agents="$REPO_ROOT/plugins/code-review-suite/agents" tool agent prefix cmd
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    mkdir -p "$dir/repo/node_modules/.bin"
    for tool in eslint biome; do
        printf '#!/bin/sh\n' > "$dir/repo/node_modules/.bin/$tool"
        chmod +x "$dir/repo/node_modules/.bin/$tool"
    done
    out=$(_rd_run "$dir")
    # agent file | command prefix in the rule | the prefix as the agent writes it, when different
    while IFS='|' read -r agent prefix cmd; do
        cmd="${cmd:-$prefix}"
        if printf '%s\n' "$out" | grep -qF "\"Bash($prefix -- *)\""; then
            pass "review-doctor: the rule for '$cmd' ends in -- *"
        else
            fail "review-doctor: the rule for '$cmd' ends in -- *" "$out"
        fi
        if grep -qF -- "$cmd -- <" "$agents/$agent"; then
            pass "$agent runs '$cmd -- <paths>'"
        else
            fail "$agent runs '$cmd -- <paths>'" "not found in $agent"
        fi
    done <<LIST
ruff-reviewer.md|ruff check --no-cache --output-format=json
trivy-reviewer.md|trivy config --config= --format=json --severity=MEDIUM,HIGH,CRITICAL --exit-code=0
jbinspect-reviewer.md|jb inspectcode --stdout --format=Xml --severity=WARNING
eslint-reviewer.md|$dir/repo/node_modules/.bin/eslint --format=json --no-warn-ignored|<bin> --format=json --no-warn-ignored
eslint-reviewer.md|$dir/repo/node_modules/.bin/biome check --reporter=json --files-ignore-unknown=true|<bin> check --reporter=json --files-ignore-unknown=true
LIST
    assert_not_matches '"Bash\([^"]* \* [^"]*\)"' "$out" "review-doctor: no rule has a wildcard before its last word"
    rm -rf "$dir"
}

# The housekeeper's root is the review worktree, a path that changes every run, so it goes last and
# the rule pins the first option instead: a rule pinning `--root .` would allow only the wrong tree.
test_review_doctor_housekeeper_rule_matches_agent() {
    local dir out agent="$REPO_ROOT/plugins/code-review-suite/agents/housekeeper-reviewer.md" cmd
    cmd='housekeeper-freshness --changed-files-from <changed-files-path>'
    cmd+=' --changed-lines-from <changed-lines-path> --root <REPO_DIR>'
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    out=$(_rd_run "$dir")
    assert_matches '"Bash\(housekeeper-freshness --changed-files-from \*\)"' "$out" \
        "review-doctor: the housekeeper rule pins --changed-files-from and ends in *"
    assert_equals '1' "$(grep -c 'Bash(housekeeper-freshness --' <<<"$out")" \
        "review-doctor: one rule runs the housekeeper engine"
    assert_not_matches 'housekeeper-freshness --root' "$out" "review-doctor: no housekeeper rule pins a root"
    if grep -qF -- "$cmd" "$agent"; then
        pass "housekeeper-reviewer runs the engine with --root <REPO_DIR> last"
    else
        fail "housekeeper-reviewer runs the engine with --root <REPO_DIR> last" "not found in $agent"
    fi
    assert_equals '0' "$(grep -c -- '--root \.' "$agent")" "housekeeper-reviewer never passes --root ."
    rm -rf "$dir"
}

# Writing the posting plan is local; publishing it is outward-facing and keeps its prompt.
test_review_doctor_posting_keeps_its_prompt() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    out=$(_rd_run "$dir")
    assert_matches '"Edit\(//tmp/claude-\*/review-plan\.json\)"' "$out" "review-doctor: allows writing the posting plan"
    assert_not_matches 'review-post publish' "$out" "review-doctor: prints no rule for review-post publish"
    assert_matches '"Bash\(review-post threads \*\)"' "$out" "review-doctor: allows the read-only review-post threads"
    assert_equals '1' "$(grep -c 'review-post' <<<"$out")" "review-doctor: threads is the only review-post rule"
    rm -rf "$dir"
}

# git fetch parses options after the remote, so a prefix rule would also admit --upload-pack.
test_review_doctor_pins_git_fetch_exactly() {
    local dir out
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    out=$(_rd_run "$dir")
    assert_matches '"Bash\(git fetch\)"' "$out" "review-doctor: allows the bare git fetch"
    assert_not_matches '"Bash\(git [^"]*fetch [^"]*\)"' "$out" "review-doctor: prints no open-ended git fetch rule"
    rm -rf "$dir"
}

test_review_doctor_changes_nothing() {
    local dir before after
    dir=$(mktemp -d)
    _rd_env "$dir" "2.1.400"
    # Only where the doctor could write: tools it probes keep their own state elsewhere in HOME
    # (gh writes ~/.local/state/gh/device-id on first run).
    mkdir -p "$dir/tmp"
    before=$(find "$dir/repo" "$dir/home/.claude" "$dir/tmp" | sort)
    _rd_run "$dir" >/dev/null
    after=$(find "$dir/repo" "$dir/home/.claude" "$dir/tmp" | sort)
    assert_equals "$before" "$after" "review-doctor: writes nothing"
    rm -rf "$dir"
}
