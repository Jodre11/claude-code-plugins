#!/usr/bin/env bash
# Thin-core tests: review-core.js's native capture (the bundled /code-review, run by
# agents/native-reviewer.md) and the in-code guards around it. Pure helpers run in the
# call mode of tests/lib/_tc_runner.js; the flow runs end to end through the same runner.

_TC_REPO='/tmp/fx-repo'
_TC_BASE='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
_TC_HEAD='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
_TC_EMPTY='4b825dc642cb6eb9a060e54bf8d69288fbee4904'

_tc_wf() {
    echo "$REPO_ROOT/plugins/code-review-suite/workflows/review-core.js"
}

# Calls a hoisted review-core function. $1 name, $2 the arguments as a JSON array.
# Prints the function's result as JSON.
_tc_call() {
    WF="$(_tc_wf)" TC_CALL="$1" TC_INPUT="$2" node "$REPO_ROOT/tests/lib/_tc_runner.js" 2>&1 \
        | jq -c '.result' 2>/dev/null || echo 'RUNNER_FAILED'
}

# parseNativeText on $1 (raw text). Prints the result as JSON.
_tc_parse() {
    _tc_call parseNativeText "$(jq -cn --arg t "$1" '[$t]')"
}

_tc_fence() {
    printf '```json\n%s\n```' "$1"
}

_TC_GOOD='[{"file":"stats.py","line":17,"summary":"Off by one. Fix: add 1.","failure_scenario":"f([1,2,3],3) returns []","severity":"important"}]'

# --- parseNativeText ---------------------------------------------------------------

test_thin_core_parse_array_with_header() {
    local out
    out=$(_tc_parse "$(printf 'Skill "code-review" completed\n\nI found 1 problem.\n\n%s' "$(_tc_fence "$_TC_GOOD")")")
    assert_equals 'true' "$(echo "$out" | jq -r '.ok')" "parse: header and prose before the array → ok"
    assert_equals '17' "$(echo "$out" | jq -r '.findings[0].line')" "parse: header form keeps the finding"
}

test_thin_core_parse_array_without_header() {
    local out
    out=$(_tc_parse "$(_tc_fence "$_TC_GOOD")")
    assert_equals 'true' "$(echo "$out" | jq -r '.ok')" "parse: bare array, no header → ok"
    out=$(_tc_parse "$(printf 'Summary prose.\n\n%s' "$(_tc_fence "$_TC_GOOD")")")
    assert_equals 'stats.py' "$(echo "$out" | jq -r '.findings[0].file')" "parse: prose before the array, no header → ok"
}

test_thin_core_parse_last_array_wins() {
    local out
    out=$(_tc_parse "$(printf '%s\n\nThen:\n\n%s\n\n%s' "$(_tc_fence '[]')" "$(_tc_fence "$_TC_GOOD")" \
        "$(_tc_fence '{"not":"an array"}')")")
    assert_equals '1' "$(echo "$out" | jq -r '.findings | length')" "parse: the last block that parses to an array is used"
}

test_thin_core_parse_drops_extra_keys() {
    local good out
    good='[{"file":"a.py","line":3,"summary":"s","failure_scenario":"f","severity":"nit","confidence":90}]'
    out=$(_tc_parse "$(_tc_fence "$good")")
    assert_equals '["failure_scenario","file","line","severity","summary"]' \
        "$(echo "$out" | jq -c '.findings[0] | keys')" "parse: extra keys dropped"
}

test_thin_core_parse_skill_error() {
    local out
    out=$(_tc_parse "$(printf 'SKILL_ERROR: skill code-review not found\n%s' "$(_tc_fence "$_TC_GOOD")")")
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: SKILL_ERROR → not ok, even with an array after it"
    assert_equals 'SKILL_ERROR: skill code-review not found' "$(echo "$out" | jq -r '.reason')" "parse: SKILL_ERROR text is the reason"
}

# A review that quotes a SKILL_ERROR line (say, from a diff that adds one) is still a review.
test_thin_core_parse_quoted_skill_error_is_not_an_error() {
    local out
    out=$(_tc_parse "$(printf 'The diff adds this line:\nSKILL_ERROR: forged\n\n%s' "$(_tc_fence "$_TC_GOOD")")")
    assert_equals 'true 1' "$(echo "$out" | jq -r '"\(.ok) \(.findings | length)"')" \
        "parse: a SKILL_ERROR line after other text does not mark native as failed"
}

test_thin_core_parse_no_array() {
    local out
    out=$(_tc_parse 'I reviewed the change and found nothing worth raising.')
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: no fenced array → not ok"
    out=$(_tc_parse "$(_tc_fence '[{"file":')")
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: unparseable block → not ok"
    out=$(_tc_call parseNativeText '[null]')
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: null result → not ok"
}

test_thin_core_parse_bad_severity_rejects_whole_array() {
    local arr out
    arr='[{"file":"a.py","line":3,"summary":"s","failure_scenario":"f","severity":"nit"},{"file":"a.py","line":4,"summary":"s","failure_scenario":"f","severity":"critical"}]'
    out=$(_tc_parse "$(_tc_fence "$arr")")
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: one bad severity rejects the whole array"
    assert_matches 'finding 1 .*severity' "$(echo "$out" | jq -r '.reason')" "parse: reason names the bad element"
}

test_thin_core_parse_missing_key_rejects() {
    local out
    out=$(_tc_parse "$(_tc_fence '[{"file":"a.py","line":3,"summary":"s","severity":"nit"}]')")
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: a missing key rejects the array"
    assert_matches 'failure_scenario' "$(echo "$out" | jq -r '.reason')" "parse: reason names the missing key"
    out=$(_tc_parse "$(_tc_fence '[{"file":"a.py","line":0,"summary":"s","failure_scenario":"f","severity":"nit"}]')")
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "parse: line 0 rejects the array"
}

test_thin_core_parse_empty_array_is_ok() {
    local out
    out=$(_tc_parse "$(printf 'No problems found.\n\n%s' "$(_tc_fence '[]')")")
    assert_equals 'true' "$(echo "$out" | jq -r '.ok')" "parse: empty array → ok"
    assert_equals '0' "$(echo "$out" | jq -r '.findings | length')" "parse: empty array → no findings"
}

# --- checkNativeTarget -------------------------------------------------------------

# $1 target string. Prints {ok, reason?} for repoDir $_TC_REPO and head $_TC_HEAD.
_tc_target() {
    _tc_call checkNativeTarget "$(jq -cn --arg t "$1" --arg r "$_TC_REPO" --arg h "$_TC_HEAD" '[$t, $r, $h]')"
}

test_thin_core_target_forms() {
    assert_equals 'true' "$(_tc_target "$_TC_REPO $_TC_BASE...$_TC_HEAD" | jq -r '.ok')" "target: <path> <sha>...<sha> accepted"
    assert_equals 'true' "$(_tc_target "$_TC_REPO $_TC_EMPTY $_TC_HEAD" | jq -r '.ok')" "target: <path> <empty tree> <sha> accepted"
    assert_equals 'true' "$(_tc_target "$_TC_REPO $_TC_BASE...$_TC_HEAD -- src/lib/*" | jq -r '.ok')" "target: range with a path scope accepted"
    assert_equals 'true' "$(_tc_target "$_TC_REPO $_TC_EMPTY $_TC_HEAD -- docs" | jq -r '.ok')" "target: empty tree with a path scope accepted"
}

test_thin_core_target_rejects() {
    assert_equals 'false' "$(_tc_target "$_TC_REPO --comment $_TC_BASE...$_TC_HEAD" | jq -r '.ok')" "target: a flag before the range rejected"
    assert_equals 'false' "$(_tc_target "$_TC_REPO $_TC_BASE...$_TC_HEAD --fix" | jq -r '.ok')" "target: a trailing flag rejected"
    assert_equals 'false' "$(_tc_target "$_TC_REPO $_TC_BASE...$_TC_HEAD -- --max-findings" | jq -r '.ok')" "target: a flag as the scope rejected"
    assert_equals 'false' "$(_tc_target "$_TC_REPO $_TC_BASE...$_TC_HEAD -- ../etc" | jq -r '.ok')" "target: a traversal scope rejected"
    assert_equals 'false' "$(_tc_target "/tmp/other $_TC_BASE...$_TC_HEAD" | jq -r '.ok')" "target: a path other than repoDir rejected"
    assert_equals 'false' "$(_tc_target "tmp/fx-repo $_TC_BASE...$_TC_HEAD" | jq -r '.ok')" "target: a relative path rejected"
    assert_equals 'false' "$(_tc_target "$_TC_REPO main...$_TC_HEAD" | jq -r '.ok')" "target: a branch name as base rejected"
    assert_equals 'false' "$(_tc_target "$_TC_REPO $_TC_BASE...$_TC_BASE" | jq -r '.ok')" "target: a head other than headSha rejected"
    assert_equals 'false' "$(_tc_target "$_TC_REPO $_TC_BASE $_TC_HEAD" | jq -r '.ok')" "target: two-dot form with a non-empty-tree base rejected"
    assert_equals 'false' "$(_tc_target '' | jq -r '.ok')" "target: empty string rejected"
}

# $1 target, $2 base, $3 emptyTreeMode (true/false), $4 pathScope. Prints {ok, reason?}.
_tc_target_full() {
    _tc_call checkNativeTarget "$(jq -cn --arg t "$1" --arg r "$_TC_REPO" --arg h "$_TC_HEAD" --arg b "$2" \
        --argjson e "$3" --arg s "$4" '[$t, $r, $h, $b, $e, $s]')"
}

test_thin_core_target_matches_review_range() {
    assert_equals 'true' "$(_tc_target_full "$_TC_REPO $_TC_BASE...$_TC_HEAD" "$_TC_BASE" false '' | jq -r '.ok')" \
        "target: base, form and scope that match the review → accepted"
    assert_equals 'true' "$(_tc_target_full "$_TC_REPO $_TC_BASE...$_TC_HEAD -- src" origin/main false src | jq -r '.ok')" \
        "target: a branch-name base (local mode) is not compared"
    assert_equals 'true' "$(_tc_target_full "$_TC_REPO $_TC_EMPTY $_TC_HEAD" "$_TC_EMPTY" true '' | jq -r '.ok')" \
        "target: empty-tree form under emptyTreeMode → accepted"
    local stale='cccccccccccccccccccccccccccccccccccccccc'
    assert_matches 'base' "$(_tc_target_full "$_TC_REPO $stale...$_TC_HEAD" "$_TC_BASE" false '' | jq -r '.reason')" \
        "target: a base other than the review base rejected"
    assert_matches 'empty-tree' "$(_tc_target_full "$_TC_REPO $_TC_EMPTY $_TC_HEAD" "$_TC_EMPTY" false '' | jq -r '.reason')" \
        "target: empty-tree form without emptyTreeMode rejected"
    assert_matches 'empty-tree' "$(_tc_target_full "$_TC_REPO $_TC_BASE...$_TC_HEAD" "$_TC_BASE" true '' | jq -r '.reason')" \
        "target: range form under emptyTreeMode rejected"
    assert_matches 'scope' "$(_tc_target_full "$_TC_REPO $_TC_BASE...$_TC_HEAD" "$_TC_BASE" false src | jq -r '.reason')" \
        "target: a missing scope rejected"
    assert_matches 'scope' "$(_tc_target_full "$_TC_REPO $_TC_BASE...$_TC_HEAD -- docs" "$_TC_BASE" false src \
        | jq -r '.reason')" "target: a different scope rejected"
    assert_matches 'scope' "$(_tc_target_full "$_TC_REPO $_TC_BASE...$_TC_HEAD -- src" "$_TC_BASE" false '' \
        | jq -r '.reason')" "target: a scope the review does not have rejected"
}

test_thin_core_target_whitespace_repo_reason() {
    local out
    out=$(_tc_call checkNativeTarget "$(jq -cn --arg h "$_TC_HEAD" --arg b "$_TC_BASE" \
        '["/tmp/My Repos/app \($b)...\($h)", "/tmp/My Repos/app", $h]')")
    assert_equals 'false' "$(echo "$out" | jq -r '.ok')" "target: a repo path with a space is rejected"
    assert_matches 'whitespace' "$(echo "$out" | jq -r '.reason')" "target: the reason names the whitespace"
}

# --- stripRepoDir ------------------------------------------------------------------

# $1 finding json, $2 repoDir. Prints the stripped finding.
_tc_strip() {
    _tc_call stripRepoDir "$(jq -cn --argjson f "$1" --arg r "$2" '[$f, $r]')"
}

test_thin_core_strip_repo_dir_forms() {
    local f out
    f='{"file":"/tmp/t//review-worktrees/wt-1/a.py","line":3,"description":"see /private/tmp/t/review-worktrees/wt-1/b.py","suggested_fix":"edit /tmp/t/review-worktrees/wt-1/c.py","failure_scenario":"x"}'
    out=$(_tc_strip "$f" '/tmp/t//review-worktrees/wt-1')
    assert_equals 'a.py' "$(echo "$out" | jq -r '.file')" "strip: an absolute file is made repo-relative"
    assert_equals 'see b.py' "$(echo "$out" | jq -r '.description')" "strip: the macOS /private realpath form is stripped"
    assert_equals 'edit c.py' "$(echo "$out" | jq -r '.suggested_fix')" "strip: the collapsed-slash form is stripped"
    out=$(_tc_strip '{"file":"a.py","line":1,"description":"d","suggested_fix":"","failure_scenario":"f"}' '/tmp/t')
    assert_equals 'a.py' "$(echo "$out" | jq -r '.file')" "strip: a repo-relative file is unchanged"
}

# --- normaliseNative ---------------------------------------------------------------

# $1 severity, $2 summary. Prints the one normalised finding.
_tc_norm() {
    _tc_call normaliseNative "$(jq -cn --arg s "$1" --arg m "$2" \
        '[[{file: "a.py", line: 5, summary: $m, failure_scenario: "fs", severity: $s}]]')" | jq -c '.[0]'
}

test_thin_core_normalise_severities() {
    local out
    out=$(_tc_norm important 'Bug. Fix: x')
    assert_equals 'Important true null' "$(echo "$out" | jq -r '"\(.severity) \(.blocking) \(.annotation)"')" "normalise: important → Important, blocking"
    out=$(_tc_norm nit 'Style. Fix: x')
    assert_equals 'Suggestion false null' "$(echo "$out" | jq -r '"\(.severity) \(.blocking) \(.annotation)"')" "normalise: nit → Suggestion, not blocking"
    out=$(_tc_norm pre_existing 'Old bug. Fix: x')
    assert_equals 'Suggestion false pre-existing' "$(echo "$out" | jq -r '"\(.severity) \(.blocking) \(.annotation)"')" "normalise: pre_existing → Suggestion, annotated, not blocking"
    assert_equals 'native fs' "$(echo "$out" | jq -r '"\(.source) \(.failure_scenario)"')" "normalise: source native, failure_scenario kept"
}

test_thin_core_normalise_fix_split() {
    local out
    out=$(_tc_norm nit 'The loop stops one early. Fix: use range(n + 1).')
    assert_equals 'The loop stops one early.' "$(echo "$out" | jq -r '.description')" "normalise: description is the text before Fix:"
    assert_equals 'use range(n + 1).' "$(echo "$out" | jq -r '.suggested_fix')" "normalise: suggested_fix drops the Fix: label"
    out=$(_tc_norm nit 'Prefix: the value is wrong.')
    assert_equals 'Prefix: the value is wrong.' "$(echo "$out" | jq -r '.description')" "normalise: no Fix: → whole summary is the description"
    assert_equals '' "$(echo "$out" | jq -r '.suggested_fix')" "normalise: no Fix: → empty suggested_fix"
}

# --- citesOutsideRule (personal-rule guard) ----------------------------------------

# $1 text. Prints true/false for repoDir $_TC_REPO.
_tc_cites() {
    _tc_call citesOutsideRule "$(jq -cn --arg t "$1" --arg r "$_TC_REPO" '[$t, $r]')"
}

test_thin_core_personal_rule_dropped() {
    # The S1 spike's citation shapes, with the session path neutralised.
    assert_equals 'true' "$(_tc_cites 'Breaks ~/.claude/CLAUDE.md: "a brief summary doc comment on public/exported APIs". `def shout(text):` has no docstring.')" \
        "personal rule: Breaks ~/… : cited → dropped"
    assert_equals 'true' "$(_tc_cites 'This breaks the rule in ~/.claude/CLAUDE.md: "If list has more than 3 items: each on its own line".')" \
        "personal rule: breaks the rule in ~/…: → dropped"
    assert_equals 'true' "$(_tc_cites 'The user-level ~/.claude/CLAUDE.md rule reads: "a brief summary doc comment".')" \
        "personal rule: <path> rule reads → dropped"
    assert_equals 'true' "$(_tc_cites 'Breaks /home/someone/CLAUDE.md: "no print".')" \
        "personal rule: absolute path outside repoDir → dropped"
}

test_thin_core_repo_rule_kept() {
    assert_equals 'false' "$(_tc_cites 'Breaks CLAUDE.md: "use logging, not print".')" \
        "repo rule: repo-relative CLAUDE.md cited → kept"
    assert_equals 'false' "$(_tc_cites 'This breaks the rule in /tmp/fx-repo/CLAUDE.md: "use logging, not print".')" \
        "repo rule: absolute repoDir CLAUDE.md cited → kept"
    assert_equals 'false' "$(_tc_cites 'Breaks lib/CLAUDE.md: "no globals".')" \
        "repo rule: nested repo CLAUDE.md cited → kept"
    # The review eval's native arm cited the repo's rules this way in 20 of 108 citations.
    assert_equals 'false' "$(_tc_cites "Breaks the /CLAUDE.md rule 'Error Types Must Use thiserror'.")" \
        "repo rule: root-relative /CLAUDE.md cited → kept"
    assert_equals 'true' "$(_tc_cites 'Breaks /etc/CLAUDE.md: "no print".')" \
        "personal rule: any other absolute path outside repoDir → dropped"
}

test_thin_core_personal_path_mention_kept() {
    assert_equals 'false' "$(_tc_cites 'A user who keeps settings in ~/.claude/CLAUDE.md loses them when install.sh overwrites the file.')" \
        "mention: user-level path mentioned, not cited → kept"
    assert_equals 'false' "$(_tc_cites 'Editing rule-sources.md changes how ~/.claude/CLAUDE.md content is screened.')" \
        "mention: rule-sources.md is not a citation keyword → kept"
    assert_equals 'false' "$(_tc_cites 'The installer breaks when ~/.claude/CLAUDE.md is missing because read_file() throws.')" \
        "mention: a bug about code that reads the file, with break earlier in the sentence → kept"
    assert_equals 'false' "$(_tc_cites 'The guard drops `Breaks /private/tmp/x/wt-1/CLAUDE.md: "no print"` as a personal rule.')" \
        "mention: a citation quoted as an example inside a longer code span → kept"
}

# Native's own text from the branch's /pre-review, quotes lightly trimmed. The first two are
# real bugs the earlier guard dropped as personal rules; the third is a personal rule.
test_thin_core_personal_rule_guard_on_real_findings() {
    assert_equals 'false' "$(_tc_cites 'Native may print the normalised `/tmp/claude-<id>/review-worktrees/...` or the realpath `/private/tmp/...`. Neither starts with `root`, so `Breaks /private/tmp/.../wt-x/CLAUDE.md: "..."` is dropped as `rule-source`. A blocking finding is lost.')" \
        "real finding: a quoted example citation in a code span → kept"
    assert_equals 'false' "$(_tc_cites 'In a repo whose code reads `~/.claude/CLAUDE.md` (config repos and hooks), native reports important: `The installer breaks when ~/.claude/CLAUDE.md is missing because read_file() throws.` `\bbreak` matches earlier in the sentence.')" \
        "real finding: a bug in code that reads the file → kept"
    assert_equals 'true' "$(_tc_cites 'Breaks ~/.claude/CLAUDE.md, Code Conventions > Style: "Max line length: 120 characters".')" \
        "real finding: a personal line-length rule → dropped"
}

# The guard fails closed: a personal rule that slips through is quoted in a posted comment.
test_thin_core_personal_rule_guard_fails_closed() {
    assert_equals 'true' "$(_tc_cites 'Loading fails on ~/.claude/CLAUDE.md: the parser throws on a BOM.')" \
        "fail closed: any path-then-colon counts as a citation"
    assert_equals 'true' "$(_tc_cites 'This violates the line-length rule in ~/.claude/CLAUDE.md for new code.')" \
        "fail closed: a rule word earlier in the sentence counts as a citation"
    assert_equals 'true' "$(_tc_cites 'The new lines break the convention set in ~/.claude/CLAUDE.md for wrapping.')" \
        "fail closed: break + determiner counts as a citation"
}

test_thin_core_personal_rule_citation_forms() {
    assert_equals 'true' "$(_tc_cites 'This breaks the rule in `~/.claude/CLAUDE.md`: "Comments: a brief summary doc comment".')" \
        "personal rule: path in its own code span, then colon and quote → dropped"
    assert_equals 'true' "$(_tc_cites 'Breaks ~/.claude/CLAUDE.md, Code Conventions > Style: "Max line length: 120 characters".')" \
        "personal rule: Breaks <path>, section: → dropped"
    assert_equals 'true' "$(_tc_cites 'Per ~/.claude/CLAUDE.md, public functions need a doc comment.')" \
        "personal rule: Per <path> → dropped"
}

test_thin_core_repo_rule_kept_under_path_forms() {
    assert_equals 'false' "$(_tc_call citesOutsideRule "$(jq -cn \
        '["Breaks /private/tmp/t/review-worktrees/wt-1/CLAUDE.md: \"use utf-8\".", "/tmp/t//review-worktrees/wt-1"]')")" \
        "repo rule: realpath and collapsed-slash forms of repoDir are inside the repo → kept"
}

# --- staticCriticalAllowed ---------------------------------------------------------

# $1 domain, $2 finding json. Prints true/false.
_tc_allowed() {
    _tc_call staticCriticalAllowed "$(jq -cn --arg d "$1" --argjson f "$2" '[$d, $f]')"
}

test_thin_core_static_critical_allow_list() {
    assert_equals 'true' "$(_tc_allowed ruff '{"rule_id":"S105","description":"x"}')" "allow-list: ruff S105 allowed"
    assert_equals 'false' "$(_tc_allowed ruff '{"rule_id":"F401","description":"x"}')" "allow-list: ruff F401 not allowed"
    assert_equals 'true' "$(_tc_allowed eslint '{"rule_id":"security/detect-child-process","description":"x"}')" \
        "allow-list: eslint plugin rule matches without the eslint-plugin- prefix"
    assert_equals 'true' "$(_tc_allowed trivy '{"rule_id":"AVD-GEN-SECRET-0001","description":"x"}')" "allow-list: trivy SECRET glob"
    assert_equals 'true' "$(_tc_allowed trivy '{"rule_id":"AVD-AWS-0017","description":"x"}')" "allow-list: trivy explicit ID"
    assert_equals 'true' "$(_tc_allowed trivy '{"rule_id":"AVD-AWS-9999","description":"Private key committed"}')" \
        "allow-list: trivy title pattern matched against the description"
    assert_equals 'false' "$(_tc_allowed trivy '{"rule_id":"DS-0002","description":"Image runs as root"}')" "allow-list: trivy other rule not allowed"
    assert_equals 'false' "$(_tc_allowed jbinspect '{"rule_id":"PossibleNullReferenceException","description":"x"}')" \
        "allow-list: jbinspect list is empty"
}

# STATIC_CRITICAL_ALLOW is a copy of each static agent's `## Critical-allow-list:` section; the
# two drift silently unless compared. housekeeper has no section and must allow nothing.
test_thin_core_static_critical_allow_list_matches_agents() {
    local out tool
    out=$(CR="$REPO_ROOT/plugins/code-review-suite" node "$REPO_ROOT/tests/lib/_allow_parity.js" 2>&1 || true)
    if ! echo "$out" | jq -e 'type == "object"' >/dev/null 2>&1; then
        fail "allow-list parity: extractor ran" "${out:0:200}"
        return 0
    fi
    for tool in ruff eslint trivy jbinspect; do
        assert_equals "$(echo "$out" | jq -c --arg t "$tool" '.[$t].doc')" \
            "$(echo "$out" | jq -c --arg t "$tool" '.[$t].code')" \
            "allow-list parity: review-core matches agents/$tool-reviewer.md"
    done
    assert_equals '{"ids":[],"idPatterns":[],"titleWords":[]}' "$(echo "$out" | jq -c '.housekeeper.code')" \
        "allow-list parity: housekeeper allows no Critical"
    assert_equals '["eslint","housekeeper","jbinspect","ruff","trivy"]' "$(echo "$out" | jq -c 'keys')" \
        "allow-list parity: one entry per static tool"
}

# --- The thin flow, end to end -----------------------------------------------------

_TC_CHANGED='Changed lines:\nstats.py: 10-20\nlib/a.py: 1-5\n'

# Review args. $1 review mode (pr|local), $2 nativeTarget (defaults to a valid range).
_tc_args() {
    local mode="${1:-pr}" target="${2-$_TC_REPO $_TC_BASE...$_TC_HEAD}"
    jq -cn --arg mode "$mode" --arg cl "$(printf '%b' "$_TC_CHANGED")" --arg t "$target" \
        --arg r "$_TC_REPO" --arg h "$_TC_HEAD" \
        '{agentPrompt: "static prompt", reviewMode: $mode,
          base: "main", headSha: $h, emptyTreeMode: false, pathScope: "", tempDir: "/tmp/claude-test/x",
          repoDir: $r, changedLinesBlock: $cl, nativeTarget: $t, cliVersion: "2.1.332"}'
}

# Native's result text for a findings array. $1 the array JSON.
_tc_native_text() {
    jq -cn --arg a "$1" '"I found some problems.\n\n```json\n" + $a + "\n```"'
}

# Runs review-core. $1 args, $2 native result (a JSON string literal, or null), $3 specialists
# json, $4 editor json (or THROW).
_tc_run() {
    WF="$(_tc_wf)" TC_ARGS="$1" TC_NATIVE="$2" TC_SPECIALISTS="${3:-{\}}" TC_EDITOR="${4:-null}" \
        node "$REPO_ROOT/tests/lib/_tc_runner.js" 2>&1 || true
}

_TC_NAT_IMPORTANT='[{"file":"stats.py","line":17,"summary":"Off by one. Fix: add 1.","failure_scenario":"f([1,2,3],3) returns []","severity":"important"}]'
_TC_NAT_NIT='[{"file":"stats.py","line":12,"summary":"Name is vague. Fix: rename.","failure_scenario":"A reader guesses wrong.","severity":"nit"}]'

test_thin_core_verdict_request_changes() {
    local out
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")")
    assert_equals 'REQUEST_CHANGES' "$(echo "$out" | jq -r '.bundle.verdict')" "verdict: native important → REQUEST_CHANGES"
    assert_matches '^\*\*REQUEST_CHANGES\*\* — 1 blocking finding' "$(echo "$out" | jq -r '.bundle.bodyText')" "verdict: headline carries the reason"
    assert_equals 'true ' "$(echo "$out" | jq -r '"\(.bundle.native.ran) \(.bundle.native.reason)"')" "bundle: native.ran true, empty reason"
}

test_thin_core_verdict_approve() {
    local out
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_NIT")")
    assert_equals 'APPROVE' "$(echo "$out" | jq -r '.bundle.verdict')" "verdict: only a nit → APPROVE"
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[]')")
    assert_equals 'APPROVE' "$(echo "$out" | jq -r '.bundle.verdict')" "verdict: empty array → APPROVE"
    assert_matches 'no blocking findings' "$(echo "$out" | jq -r '.bundle.bodyText')" "verdict: APPROVE reason"
}

test_thin_core_verdict_static_blocks() {
    local specs out
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"S105","severity":"Critical","description":"Hardcoded password.","suggested_fix":"Use a secret store."}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[]')" "$specs")
    assert_equals 'REQUEST_CHANGES' "$(echo "$out" | jq -r '.bundle.verdict')" "verdict: allow-listed static Critical blocks"
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"E501","severity":"Important","description":"Line too long.","suggested_fix":"Wrap."}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[]')" "$specs")
    assert_equals 'REQUEST_CHANGES' "$(echo "$out" | jq -r '.bundle.verdict')" "verdict: static Important blocks"
}

test_thin_core_static_critical_not_allow_listed() {
    local specs out
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"F401","severity":"Critical","description":"Unused import.","suggested_fix":"Remove it."}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[]')" "$specs")
    assert_equals 'APPROVE' "$(echo "$out" | jq -r '.bundle.verdict')" "static guard: non-listed Critical does not block"
    assert_equals '1' "$(echo "$out" | jq '.bundle.comments | length')" "static guard: non-listed Critical still posts"
    assert_matches "^\*\*Critical\*\* — not blocking \(rule not on the tool's Critical allow-list\)" \
        "$(echo "$out" | jq -r '.bundle.comments[0].body')" "static guard: comment carries the A8 note"
    assert_equals 'severity-unreachable false' \
        "$(echo "$out" | jq -r '.bundle.log.findings[] | select(.source == "ruff") | "\(.filtered) \(.blocking)"')" \
        "static guard: logged filtered severity-unreachable, not blocking"
}

test_thin_core_native_not_run_causes() {
    local out reason
    out=$(_tc_run "$(_tc_args)" '"SKILL_ERROR: skill not found"')
    assert_equals 'NONE' "$(echo "$out" | jq -r '.bundle.verdict')" "not run: SKILL_ERROR → NONE"
    out=$(_tc_run "$(_tc_args)" '"No array here."')
    assert_equals 'NONE' "$(echo "$out" | jq -r '.bundle.verdict')" "not run: no array → NONE"
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[{"file":"a.py","line":1,"summary":"s","failure_scenario":"f","severity":"high"}]')")
    assert_equals 'NONE' "$(echo "$out" | jq -r '.bundle.verdict')" "not run: bad element → NONE"
    out=$(_tc_run "$(_tc_args)" 'null')
    assert_equals 'NONE' "$(echo "$out" | jq -r '.bundle.verdict')" "not run: null agent result → NONE"
    out=$(_tc_run "$(_tc_args pr "$_TC_REPO --comment $_TC_BASE...$_TC_HEAD")" "$(_tc_native_text "$_TC_NAT_IMPORTANT")")
    assert_equals 'NONE' "$(echo "$out" | jq -r '.bundle.verdict')" "not run: bad nativeTarget → NONE"
    assert_equals '0' "$(echo "$out" | jq '[.dispatches[] | select(.label == "native")] | length')" \
        "not run: bad nativeTarget → native never dispatched"
    reason=$(echo "$out" | jq -r '.bundle.native.reason')
    assert_matches 'native target' "$reason" "not run: bundle.native.reason names the cause"
}

# --- The review receipt -----------------------------------------------------------

test_thin_core_receipt_on_pr_body() {
    local specs out body
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"E501","severity":"Suggestion","description":"Long.","suggested_fix":"Wrap."}],"housekeeper":{"status":"skipped","statusReason":"no `registry`\naccess","findings":[]}}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")" "$specs")
    body=$(echo "$out" | jq -r '.bundle.bodyText')
    assert_matches 'Reviewed `main\.\.\.bbbbbbb` · native: ran, 1 finding · ruff: ok, 1 finding · housekeeper: skipped \(no registry access\) · not triggered: jbinspect, eslint, trivy · Claude Code 2\.1\.332' \
        "$body" "receipt: range, each specialist's status, the untriggered ones and the CLI version"
    assert_matches '2\.1\.332

<!-- code-review-suite -->$' "$body" "receipt: last before the review marker"
}

# --- Fork PRs ----------------------------------------------------------------------

# Every static specialist triggered; $1 the forkHead value (JSON), or empty to omit the field.
_tc_fork_args() {
    local args
    args=$(_tc_args | jq -c '.changedLinesBlock += "\nsrc/A.cs: 1\nweb/app.ts: 1\ninfra/main.tf: 1\n"')
    if [[ -n "${1-}" ]]; then args=$(echo "$args" | jq -c --argjson f "$1" '.forkHead = $f'); fi
    printf '%s' "$args"
}

test_thin_core_fork_head_skips_head_code_specialists() {
    local out body skip
    out=$(_tc_run "$(_tc_fork_args true)" "$(_tc_native_text '[]')")
    assert_equals '["housekeeper","native","ruff","trivy"]' \
        "$(echo "$out" | jq -c '[.dispatches[].label] | sort')" \
        "fork: eslint and jbinspect not dispatched; ruff, trivy, the housekeeper and native are"
    body=$(echo "$out" | jq -r '.bundle.bodyText')
    skip="skipped \(fork PR: the tool would run the PR's code\)"
    assert_matches "jbinspect: $skip · eslint: $skip · ruff: ok" "$body" "fork: the receipt shows both skips with the reason"
    assert_equals 'skipped skipped' \
        "$(echo "$out" | jq -r '[.bundle.log.cogs[] | select(.domain == "eslint" or .domain == "jbinspect")
            | .output.status] | join(" ")')" "fork: the log records both as skipped, not clean"
    assert_not_matches 'eslint: ok|jbinspect: ok' "$body" "fork: never reported as clean"
}

test_thin_core_fork_head_false_runs_all() {
    local out
    out=$(_tc_run "$(_tc_fork_args false)" "$(_tc_native_text '[]')")
    assert_equals '["eslint","housekeeper","jbinspect","native","ruff","trivy"]' \
        "$(echo "$out" | jq -c '[.dispatches[].label] | sort')" "not a fork (forkHead false): every specialist runs"
    assert_not_matches 'fork PR' "$(echo "$out" | jq -r '.bundle.bodyText')" "not a fork: no fork skip in the receipt"
}

# A PR review fails closed: forkHead absent, or anything but the boolean false, counts as a fork.
test_thin_core_fork_head_fails_closed() {
    local out f
    for f in '' '"false"' 'null' '0'; do
        out=$(_tc_run "$(_tc_fork_args "$f")" "$(_tc_native_text '[]')")
        assert_equals '["housekeeper","native","ruff","trivy"]' \
            "$(echo "$out" | jq -c '[.dispatches[].label] | sort')" "fork fails closed (forkHead ${f:-absent})"
    done
}

test_thin_core_fork_head_ignored_in_local_mode() {
    local out
    out=$(_tc_run "$(_tc_fork_args true | jq -c '.reviewMode = "local"')" "$(_tc_native_text '[]')")
    assert_equals '6' "$(echo "$out" | jq '.dispatches | length')" "local mode reviews your own tree: nothing skipped"
}

test_thin_core_receipt_counts_personal_rule_drops() {
    local nat out
    nat='[{"file":"stats.py","line":12,"summary":"No docstring. Fix: add one.","failure_scenario":"Breaks ~/.claude/CLAUDE.md: \"doc comments\".","severity":"nit"},{"file":"stats.py","line":17,"summary":"Off by one. Fix: add 1.","failure_scenario":"f([1,2,3],3) returns []","severity":"important"}]'
    out=$(_tc_run "$(_tc_args local)" "$(_tc_native_text "$nat")")
    assert_matches 'native: ran, 2 findings, 1 dropped as personal rules' "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "receipt: native's total and the personal-rule drops, in the local report"
}

test_thin_core_receipt_when_native_did_not_run() {
    local out body
    out=$(_tc_run "$(_tc_args local)" '"SKILL_ERROR: boom"')
    body=$(echo "$out" | jq -r '.bundle.bodyText')
    assert_matches 'native: did not run \(SKILL_ERROR: boom\)' "$body" "receipt: native not run, with the reason"
    assert_not_matches 'native: ran' "$body" "receipt: never claims native ran when it did not"
}

test_thin_core_receipt_empty_tree_and_scope() {
    local args out
    args=$(_tc_args local "$_TC_REPO $_TC_EMPTY $_TC_HEAD -- lib" | jq -c '.emptyTreeMode = true | .base = "'"$_TC_EMPTY"'" | .pathScope = "lib"')
    out=$(_tc_run "$args" "$(_tc_native_text '[]')")
    assert_matches 'Reviewed `empty tree\.\.\.bbbbbbb` in `lib` · native: ran, 0 findings' \
        "$(echo "$out" | jq -r '.bundle.bodyText')" "receipt: an empty-tree review and its path scope"
}

test_thin_core_blocking_marker() {
    local nat out blocking plain
    nat='[{"file":"stats.py","line":17,"summary":"Off by one.","failure_scenario":"x","severity":"important"},
          {"file":"lib/a.py","line":2,"summary":"Vague name.","failure_scenario":"x","severity":"nit"}]'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    blocking=$(echo "$out" | jq -r '.bundle.comments[] | select(.path == "stats.py") | .body')
    plain=$(echo "$out" | jq -r '.bundle.comments[] | select(.path == "lib/a.py") | .body')
    assert_matches $'\n\n<!-- code-review-suite:blocking -->\n\n<!-- code-review-suite -->$' "$blocking" \
        "blocking marker: a blocking comment carries it as the paragraph before the review marker"
    assert_not_matches 'code-review-suite:blocking' "$plain" "blocking marker: a non-blocking comment has none"
    assert_matches $'\n\n<!-- code-review-suite -->$' "$plain" "blocking marker: the review marker stays last"
    nat='[{"file":"stats.py","line":17,"summary":"Off by one.","failure_scenario":"x","severity":"important"},
          {"file":"stats.py","line":18,"summary":"Vague name.","failure_scenario":"x","severity":"nit"}]'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    assert_matches 'code-review-suite:blocking' "$(echo "$out" | jq -r '.bundle.comments[0].body')" \
        "blocking marker: a group with any blocking member carries it"
}

test_thin_core_blocking_marker_not_for_unlisted_critical() {
    local specs out
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"E999","severity":"Critical","description":"Odd.","suggested_fix":"Fix."}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[]')" "$specs")
    assert_not_matches 'code-review-suite:blocking' "$(echo "$out" | jq -r '.bundle.comments[0].body')" \
        "blocking marker: an off-allow-list static Critical is not blocking, so has none"
}

test_thin_core_none_carries_static_comments() {
    local specs out
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"E501","severity":"Important","description":"Line too long.","suggested_fix":"Wrap."}]}'
    out=$(_tc_run "$(_tc_args)" '"SKILL_ERROR: boom"' "$specs")
    assert_equals 'NONE' "$(echo "$out" | jq -r '.bundle.verdict')" "NONE: verdict"
    assert_equals '1' "$(echo "$out" | jq '.bundle.comments | length')" "NONE: static comments still carried"
    assert_matches '^\*\*COMMENT\*\* — native review did not run \(SKILL_ERROR: boom\); static-analysis findings only' \
        "$(echo "$out" | jq -r '.bundle.bodyText')" "NONE: A9 headline"
    assert_equals 'false' "$(echo "$out" | jq -r '.bundle.native.ran')" "NONE: native.ran false"
}

test_thin_core_anchor_routes() {
    local nat out
    nat='[{"file":"stats.py","line":17,"summary":"In diff.","failure_scenario":"x","severity":"nit"},
          {"file":"stats.py","line":40,"summary":"Unchanged line.","failure_scenario":"x","severity":"nit"},
          {"file":"other.py","line":3,"summary":"Not in diff.","failure_scenario":"x","severity":"nit"}]'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    assert_equals '17' "$(echo "$out" | jq -r '.bundle.comments[] | select(.line) | .line')" "anchor: changed line → inline"
    assert_equals 'file' "$(echo "$out" | jq -r '[.bundle.comments[] | select(.subjectType)][0].subjectType')" \
        "anchor: unchanged line (e.g. an uncommitted change) → file-level"
    assert_equals '2' "$(echo "$out" | jq '.bundle.comments | length')" "anchor: file not in diff → no comment"
    assert_matches '### Body notes' "$(echo "$out" | jq -r '.bundle.bodyText')" "anchor: file not in diff → body note"
    assert_matches '`other.py:3` — Not in diff' "$(echo "$out" | jq -r '.bundle.bodyText')" "anchor: body note keeps where it pointed"
}

test_thin_core_anchor_path_scope() {
    local args out
    # A scoped review's changed-lines block names only the scoped files, so a stray finding
    # outside the scope lands in the body by the file-not-in-diff rule.
    args=$(_tc_args pr "$_TC_REPO $_TC_BASE...$_TC_HEAD -- lib" | jq -c '.pathScope = "lib" | .changedLinesBlock = "Changed lines:\nlib/a.py: 1-5\n"')
    out=$(_tc_run "$args" "$(_tc_native_text "$_TC_NAT_NIT")")
    assert_equals 'APPROVE 0' "$(echo "$out" | jq -r '"\(.bundle.verdict) \(.bundle.comments | length)"')" "path scope: out-of-scope finding posts no comment"
    assert_matches '`stats.py:12`' "$(echo "$out" | jq -r '.bundle.bodyText')" "path scope: out-of-scope finding is a body note"
}

test_thin_core_native_and_ruff_merge() {
    local specs out
    specs='{"ruff":[{"file":"stats.py","line":18,"rule_id":"F841","severity":"Suggestion","description":"Unused variable.","suggested_fix":"Remove it."}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")" "$specs")
    assert_equals '1' "$(echo "$out" | jq '.bundle.comments | length')" "merge: native and ruff on adjacent lines → one comment"
    assert_matches '^\*\*Important\*\* — 2 findings at this location' "$(echo "$out" | jq -r '.bundle.comments[0].body')" \
        "merge: the more severe finding heads the group"
    assert_matches 'Unused variable' "$(echo "$out" | jq -r '.bundle.comments[0].body')" "merge: the ruff finding is in the merged comment"
}

test_thin_core_pre_existing_never_blocks() {
    local nat out
    nat='[{"file":"stats.py","line":12,"summary":"Old bug. Fix: clamp.","failure_scenario":"last_n([1],5) is wrong.","severity":"pre_existing"}]'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$nat")")
    assert_equals 'APPROVE' "$(echo "$out" | jq -r '.bundle.verdict')" "pre-existing: never blocks"
    assert_matches '^\*\*Suggestion\*\* — Pre-existing, not blocking' "$(echo "$out" | jq -r '.bundle.comments[0].body')" \
        "pre-existing: annotation renders on the first line"
    assert_matches 'last_n\(\[1\],5\) is wrong\.' "$(echo "$out" | jq -r '.bundle.comments[0].body')" "comment: failure_scenario rendered verbatim"
    assert_matches '\*\*Suggested fix:\*\* clamp\.' "$(echo "$out" | jq -r '.bundle.comments[0].body')" "comment: suggested fix rendered"
}

test_thin_core_personal_rule_filtered_in_flow() {
    local nat out
    nat='[{"file":"stats.py","line":12,"summary":"No docstring. Fix: add one.","failure_scenario":"Breaks ~/.claude/CLAUDE.md: \"doc comments\".","severity":"nit"}]'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$nat")")
    assert_equals '0' "$(echo "$out" | jq '.bundle.comments | length')" "personal rule: cited finding not posted"
    assert_equals 'rule-source drop' "$(echo "$out" | jq -r '.bundle.log.findings[0] | "\(.filtered) \(.posting)"')" \
        "personal rule: logged filtered rule-source"
}

# Native cites repo files by the worktree's absolute path; posted text shows them repo-relative.
test_thin_core_repo_dir_stripped_from_native_text() {
    local nat out body
    nat=$(jq -cn --arg r "$_TC_REPO" '[{file: "stats.py", line: 12, severity: "nit",
        summary: ("Prints to stdout; see " + $r + "/stats.py. Fix: log instead."),
        failure_scenario: ("This breaks " + $r + "/CLAUDE.md: \"no print()\".")}]')
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$nat")")
    body=$(echo "$out" | jq -r '.bundle.comments[0].body')
    assert_not_matches "$_TC_REPO" "$body" "repo dir: the worktree path never reaches a posted comment"
    assert_matches 'This breaks CLAUDE\.md: "no print\(\)"\.' "$body" "repo dir: the cited file reads repo-relative"
    assert_matches 'see stats\.py\.' "$body" "repo dir: stripped from the description too"
}

test_thin_core_local_mode() {
    local out body
    out=$(_tc_run "$(_tc_args local)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")")
    body=$(echo "$out" | jq -r '.bundle.bodyText')
    assert_equals 'NONE 0' "$(echo "$out" | jq -r '"\(.bundle.verdict) \(.bundle.comments | length)"')" "local: no verdict, no comments"
    assert_not_matches 'REQUEST_CHANGES|APPROVE' "$body" "local: no headline"
    assert_not_matches 'code-review-suite -->' "$body" "local: no marker"
    assert_matches '\*\*Important\*\* \(native\)' "$body" "local: each finding names its source"
    out=$(_tc_run "$(_tc_args local)" 'null')
    assert_matches '^> Native review did not run' "$(echo "$out" | jq -r '.bundle.bodyText')" "local: native-not-run note leads"
}

test_thin_core_native_dispatch_shape() {
    local out
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text '[]')")
    assert_equals 'code-review-suite:native-reviewer 600000 false' \
        "$(echo "$out" | jq -r '.dispatches[] | select(.label == "native") | "\(.opts.agentType) \(.opts.stallMs) \(.opts.hasSchema)"')" \
        "dispatch: native-reviewer type, 600 s stall budget, no schema"
    assert_matches "^Skill args: high $_TC_REPO $_TC_BASE\.\.\.$_TC_HEAD\$" \
        "$(echo "$out" | jq -r '.dispatches[] | select(.label == "native") | .prompt' | head -1)" "dispatch: Skill args line is high + the target"
    assert_equals 'housekeeper,native,ruff' "$(echo "$out" | jq -r '[.dispatches[].label] | sort | join(",")')" \
        "dispatch: native plus the flagged static specialists only"
}

test_thin_core_voice_native_only() {
    local specs out
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"E501","severity":"Suggestion","description":"Line too long.","suggested_fix":"Wrap."}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")" "$specs" '{"edits":[{"index":0,"description":"One short.","suggested_fix":"add 1."}]}')
    assert_equals '1' "$(echo "$out" | jq '.editorCalls | length')" "voice: one editor call"
    assert_not_matches 'Line too long' "$(echo "$out" | jq -r '.editorCalls[0].prompt')" "voice: static findings never sent"
    assert_not_matches 'returns \[\]' "$(echo "$out" | jq -r '.editorCalls[0].prompt')" "voice: failure_scenario never sent"
    assert_matches 'One short\.' "$(echo "$out" | jq -r '.bundle.comments[] | select(.path == "stats.py") | .body')" "voice: accepted edit renders"
}

test_thin_core_log_shape() {
    local specs out schema
    schema="$REPO_ROOT/plugins/code-review-suite/includes/finding-schema.json"
    specs='{"ruff":[{"file":"lib/a.py","line":2,"rule_id":"E501","severity":"Suggestion","description":"Line too long.","suggested_fix":"Wrap.","confidence":100}]}'
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")" "$specs")
    assert_equals 'native 2.1.332' "$(echo "$out" | jq -r '.bundle.log.meta | "\(.finder) \(.cli_version)"')" "log: meta finder and cli_version"
    assert_equals '1' "$(echo "$out" | jq '[.bundle.log.cogs[] | select(.phase == "native")] | length')" "log: one native cog"
    assert_equals 'Off by one. Fix: add 1.' "$(echo "$out" | jq -r '.bundle.log.cogs[] | select(.phase == "native") | .output.findings[0].summary')" \
        "log: native cog keeps the raw array before normalisation"
    assert_equals '[]' "$(echo "$out" | jq -c --slurpfile s "$schema" \
        '([.bundle.log.findings[] | keys[]] | unique) - ($s[0]["$defs"].sealedBundle.properties.log.properties.findings.items.properties | keys)')" \
        "log: every finding-record key is in the schema"
    assert_equals '[]' "$(echo "$out" | jq -c --slurpfile s "$schema" \
        '[$s[0]["$defs"].sealedBundle.properties.log.properties.findings.items.required[] as $k
          | .bundle.log.findings[] | select(has($k) | not) | $k] | unique')" "log: every finding record has the required keys"
    assert_equals '[]' "$(echo "$out" | jq -c --slurpfile s "$schema" \
        '(.bundle.log.meta | keys) - ($s[0]["$defs"].sealedBundle.properties.log.properties.meta.properties | keys)')" \
        "log: every meta key is in the schema"
    assert_equals '[]' "$(echo "$out" | jq -c --slurpfile s "$schema" \
        '(.bundle | keys) - ($s[0]["$defs"].sealedBundle.properties | keys)')" "bundle: every top-level key is in the schema"
    assert_equals 'null' "$(echo "$out" | jq -r '.bundle.log.findings[] | select(.source == "ruff") | .confidence')" "log: static confidence dropped"
    assert_equals '{"Critical":0,"Important":1,"Suggestion":1}' "$(echo "$out" | jq -c '.bundle.counts.severity')" "counts: by severity"
    assert_equals '{"native":1,"ruff":1}' "$(echo "$out" | jq -c '.bundle.counts.source')" "counts: by source"
}

test_thin_core_bare_invocation_inert() {
    local out
    out=$(_tc_run '{"agentPrompt":"x","route":"full"}' 'null')
    assert_equals 'NONE 0' "$(echo "$out" | jq -r '"\(.bundle.verdict) \(.dispatches | length)"')" \
        "bare: no nativeTarget → inert bundle, nothing dispatched"
}

# --- parseChangedLines (moved from the retired panel suite) -------------------------

_tc_changed() {
    _tc_call parseChangedLines "$(jq -cn --arg b "$1" '[$b]')"
}

# parseChangedLines expands N-M ranges, keeps bare ints and `near N` anchors, and gives a
# (deleted) file an empty set and an (empty — rename only) file no entry.
test_thin_core_parse_changed_lines_grammar() {
    local out
    out=$(_tc_changed 'Changed lines:
a.cs: 12-14, 17, near 22
b.cs: 5
r.txt: (empty — rename only)
d.cs (deleted): near 1
')
    assert_equals '[12,13,14,17,22]' "$(echo "$out" | jq -c '.["a.cs"]')" "changed lines: N-M range expands, bare int and near anchor kept"
    assert_equals '[5]' "$(echo "$out" | jq -c '.["b.cs"]')" "changed lines: bare integer parsed"
    assert_equals '[]' "$(echo "$out" | jq -c '.["d.cs"] // "absent"')" "changed lines: deleted file has no postable lines"
    assert_equals 'null' "$(echo "$out" | jq -c '.["r.txt"]')" "changed lines: rename-only file absent"
}

# An empty block parses to {}: the fail-safe that moves every finding to the body.
test_thin_core_parse_changed_lines_empty_is_failsafe() {
    assert_equals '{}' "$(_tc_changed '')" "changed lines: empty block → {}"
}

# The tokens never hold a colon, so a block line splits at its last one and a path with a colon keeps it.
test_thin_core_parse_changed_lines_path_with_colon() {
    local out
    out=$(_tc_changed 'Changed lines:
a:b.py: 3, near 5
x:1 (deleted): near 1
')
    assert_equals '[3,5]' "$(echo "$out" | jq -c '.["a:b.py"]')" "changed lines: a path holding a colon keeps it"
    assert_equals '[]' "$(echo "$out" | jq -c '.["x:1"] // "absent"')" "changed lines: a deleted path holding a colon"
}

# --- blockPaths and detectFlags ----------------------------------------------------

test_thin_core_block_paths_lists_every_entry() {
    local out
    local block='Changed lines:
a.cs: 12-14, near 22
r.txt: (empty — rename only)
d.py (deleted): near 1

'
    out=$(_tc_call blockPaths "$(jq -cn --arg b "$block" '[$b]')")
    assert_equals '["a.cs","r.txt","d.py"]' "$out" "blockPaths: every entry, deleted and (empty …) included, in order"
    assert_equals '[]' "$(_tc_call blockPaths '[""]')" "blockPaths: an empty block names no path"
}

# detectFlags on one path. $1 path, $2 flag. Prints true or false.
_tc_flag() {
    _tc_call detectFlags "$(jq -cn --arg p "$1" '[[$p]]')" | jq -r --arg f "$2" '.[$f]'
}

test_thin_core_detect_flags_rules() {
    local row path flag want
    # path|flag|expected
    for row in \
        'src/A.cs|csharp|true' 'Views/A.cshtml|csharp|false' 'script.csx|csharp|false' \
        'web/app.tsx|js|true' 'ui/Widget.svelte|js|true' 'lib/m.cjs|js|true' 'styles.css|js|false' \
        'app.json|js|false' \
        'a.py|py|true' 'n.ipynb|py|true' 'stubs/a.pyi|py|false' 'a.pyc|py|false' \
        'infra/main.tf|iac|true' 'prod.tfvars|iac|true' 'x.tf.json|iac|true' 'Dockerfile|iac|true' \
        'api/Dockerfile.prod|iac|true' 'Containerfile|iac|true' 'x.dockerfile|iac|true' \
        'infra/k8s/deployment.yaml|iac|true' 'charts/app/templates/svc.tpl|iac|true' 'stack.cfn.yml|iac|true' \
        'x.template.json|iac|true' 'mock-data.yaml|iac|false' 'docs/k8s.yaml|iac|false' \
        'Dockerfile.md|iac|true' \
        '.github/workflows/ci.yml|housekeeping|true' '.github/ci.yml|housekeeping|false' \
        'web/package.json|housekeeping|true' 'src/App.csproj|housekeeping|true' \
        'Directory.Build.props|housekeeping|true' 'packages.lock.json|housekeeping|true' \
        'pyproject.toml|housekeeping|true' 'requirements-dev.txt|housekeeping|true' 'lib/a.pyi|housekeeping|true' \
        'src/a.ts|housekeeping|true' 'svc/Dockerfile.prod|housekeeping|true' 'x.dockerfile|housekeeping|true' \
        'Dockerfile.md|housekeeping|false' 'Dockerfile.txt|housekeeping|false' 'Containerfile|housekeeping|false' \
        'n.ipynb|housekeeping|false' 'README.md|housekeeping|false'; do
        IFS='|' read -r path flag want <<<"$row"
        assert_equals "$want" "$(_tc_flag "$path" "$flag")" "detectFlags: $path → $flag $want"
    done
}

# A deleted or rename-only entry still names its path, so it still calls for its analyser.
test_thin_core_detect_flags_deleted_and_renamed_entries() {
    local out
    out=$(WF="$(_tc_wf)" TC_ARGS="$(_tc_args | jq -c \
        '.changedLinesBlock = "Changed lines:\nold.py (deleted): near 1\ninfra/main.tf: (empty — rename only)\n"')" \
        TC_NATIVE="$(_tc_native_text '[]')" node "$REPO_ROOT/tests/lib/_tc_runner.js" 2>&1 || true)
    assert_equals '["housekeeper","native","ruff","trivy"]' "$(echo "$out" | jq -c '[.dispatches[].label] | sort')" \
        "detectFlags: a deleted .py and a renamed .tf still dispatch ruff, the housekeeper and trivy"
}

# An older host's flags arg no longer selects analysers: only the block's paths do.
test_thin_core_flags_arg_ignored() {
    local out
    out=$(WF="$(_tc_wf)" TC_ARGS="$(_tc_args | jq -c \
        '.flags = {csharp: true, js: true, iac: true} | .changedLinesBlock = "Changed lines:\nn.ipynb: 1\n"')" \
        TC_NATIVE="$(_tc_native_text '[]')" node "$REPO_ROOT/tests/lib/_tc_runner.js" 2>&1 || true)
    assert_equals '["native","ruff"]' "$(echo "$out" | jq -c '[.dispatches[].label] | sort')" \
        "detectFlags: an old caller's flags arg is ignored"
}

# --- re-review ------------------------------------------------------------------------

_TC_LAST='cccccccccccccccccccccccccccccccccccccccc'

# Re-review args: $1 the delta block (a JSON string or null), $2 the prior threads (JSON array).
_tc_rr_args() {
    _tc_args | jq -c --arg l "$_TC_LAST" --argjson d "$1" --argjson t "${2:-[]}" \
        '. + {lastReviewSha: $l, deltaLinesBlock: $d, priorThreads: $t,
              agentPrompt: "static prompt\nFull diff file: /tmp/claude-test/x/review-diff.patch\n"}'
}

# One prior thread: $1 id, $2 rootId, $3 path, $4 line (or null), $5 subjectType, $6 blocking, $7 isOutdated.
_tc_thread() {
    jq -cn --arg id "$1" --argjson r "$2" --arg p "$3" --argjson l "$4" --arg st "$5" --argjson b "$6" \
        --argjson o "${7:-false}" \
        '(if $b then "Important" else "Suggestion" end) as $sev
         | {id: $id, rootId: $r, isOutdated: $o, path: $p, line: $l, subjectType: $st, viewerCanResolve: true,
            severity: $sev, blocking: $b, replies: [], repliesTruncated: false,
            body: "**\($sev)**\n\nEarlier problem \($id).\n\n<!-- code-review-suite -->"}'
}

# Judge seats that returned nothing, a raw result per label: {"thread-judge-1": {...}, ...}.
_tc_judges() {
    jq -cn --argjson a "$1" --argjson b "$2" --argjson c "$3" \
        '{"thread-judge-1": {threads: $a}, "thread-judge-2": {threads: $b}, "thread-judge-3": {threads: $c}}'
}

# Votes for _tc_judges: "T1:fixed:stats.py:17 T2:open" → [{id, status, evidence}]; evidence defaults to "x".
_tc_votes() {
    jq -cn --arg v "$1" '[$v | split(" ")[] | select(. != "") | split(":")
        | {id: .[0], status: .[1], evidence: (.[2:] | join(":") | if . == "" then "x" else . end)}]'
}

_tc_judge_prompt() { echo "$1" | jq -r '.dispatches[] | select(.label == "thread-judge-1") | .prompt'; }
_tc_judge_count() { echo "$1" | jq -r '[.dispatches[] | select(.label | startswith("thread-judge"))] | length'; }

_TC_DELTA='"Changed lines:\nstats.py: 15-20\n"'

test_thin_core_rereview_first_review_unchanged() {
    local out
    out=$(_tc_run "$(_tc_args)" "$(_tc_native_text "$_TC_NAT_IMPORTANT")")
    assert_equals '[]|[]|false' \
        "$(echo "$out" | jq -r '.bundle | "\(.replies)|\(.resolve)|\(has("rereview"))"')" \
        "rereview: a first review has empty replies and resolve, and no rereview key"
    assert_not_matches 'Since the last review|changes since' "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "rereview: a first review's body has no Since section or since range"
    out=$(_tc_run "$(_tc_args | jq -c '. + {lastReviewSha: "nope"}')" "$(_tc_native_text "$_TC_NAT_IMPORTANT")")
    assert_equals 'false|0' "$(echo "$out" | jq -r '.bundle | has("rereview")')|$(_tc_judge_count "$out")" \
        "rereview: a malformed lastReviewSha is a first review"
    assert_matches 'not a 40-hex sha' "$(echo "$out" | jq -r '.logs | join("\n")')" "rereview: the bad sha is logged"
}

test_thin_core_rereview_delta_scope() {
    local nat specs out
    nat='[{"file":"stats.py","line":17,"summary":"In delta.","failure_scenario":"x","severity":"important"},
          {"file":"stats.py","line":12,"summary":"Old important.","failure_scenario":"x","severity":"important"},
          {"file":"stats.py","line":11,"summary":"Old nit.","failure_scenario":"x","severity":"nit"},
          {"file":"stats.py","line":40,"summary":"Off-diff important.","failure_scenario":"x","severity":"important"},
          {"file":"lib/a.py","line":2,"summary":"Untouched file.","failure_scenario":"x","severity":"important"}]'
    specs='{"ruff":[{"file":"lib/a.py","line":3,"rule_id":"S105","severity":"Critical",
            "description":"Hardcoded password.","suggested_fix":"Remove."}]}'
    specs=$(echo "$specs" | jq -c .)
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA")" "$(_tc_native_text "$(echo "$nat" | jq -c .)")" "$specs")
    assert_equals 'inline:true|drop:false|drop:false|drop:false|drop:false|inline:true' \
        "$(echo "$out" | jq -r '[.bundle.log.findings[] | "\(.posting):\(.blocking)"] | join("|")')" \
        "rereview: outside the delta (pre-anchor line) an Important and a nit drop, a Critical stays"
    assert_equals 'outside-delta' "$(echo "$out" | jq -r '.bundle.log.findings[2].filtered')" \
        "rereview: a dropped outside finding is logged as outside-delta"
    assert_equals 'REQUEST_CHANGES|2' "$(echo "$out" | jq -r '"\(.bundle.verdict)|\(.bundle.counts.blocking)"')" \
        "rereview: only the in-delta Important and the allow-listed Critical block"
    assert_equals '0' "$(echo "$out" | jq -r '[.bundle.comments[] | select(.line == 12)] | length')" \
        "rereview: an outside-delta Important posts no inline comment"
    assert_matches 'changes since `ccccccc`' "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "rereview: the receipt names the last review"
    out=$(_tc_run "$(_tc_rr_args null)" "$(_tc_native_text "$(echo "$nat" | jq -c .)")" "$specs")
    assert_equals '0' \
        "$(echo "$out" | jq -r '[.bundle.log.findings[] | select(.filtered == "outside-delta")] | length')" \
        "rereview: with the delta unavailable every changed line is in scope"
    assert_matches 'prior review commit unavailable, whole change in scope' \
        "$(echo "$out" | jq -r '.bundle.bodyText')" "rereview: the receipt says the prior commit was unavailable"
}

test_thin_core_rereview_collisions() {
    local nat threads out reply
    nat='[{"file":"stats.py","line":17,"summary":"Still wrong.","failure_scenario":"x","severity":"important"},
          {"file":"stats.py","line":12,"summary":"Untouched spot.","failure_scenario":"x","severity":"important"}]'
    # T2 blocks, so the outside-delta finding beside it restates it and survives step 1 to be absorbed.
    threads="[$(_tc_thread T1 101 stats.py 18 LINE true),$(_tc_thread T2 201 stats.py 11 LINE true)]"
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    reply=$(echo "$out" | jq -r '.bundle.replies[0].body')
    assert_equals '1|101|stats.py:17|0' \
        "$(echo "$out" | jq -r '.bundle | "\(.replies | length)|\(.replies[0].inReplyTo)|\(
            .replies[0].fallback.path):\(.replies[0].fallback.line)|\(.comments | length)"')" \
        "rereview: a group beside a moved thread becomes one reply with a fallback; nothing posts as a new thread"
    assert_matches '^Still present at `bbbbbbb`\.' "$reply" "rereview: the reply names the head"
    assert_matches 'code-review-suite:blocking -->'$'\n\n''<!-- code-review-suite -->$' "$reply" \
        "rereview: the reply carries the markers"
    assert_equals 'reply:-|drop:already-open' \
        "$(echo "$out" | jq -r '[.bundle.log.findings[] | "\(.posting):\(.filtered // "-")"] | join("|")')" \
        "rereview: a group beside an untouched thread is absorbed"
    assert_matches 'stats.py:17` ↳ reply on earlier comment' "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "rereview: the index marks a reply"
    assert_equals '0|1' "$(_tc_judge_count "$out")|$(echo "$out" | jq -r '.bundle.counts.blocking')" \
        "rereview: matched threads are not judged; a reply still counts"
    assert_equals 'REQUEST_CHANGES|2|2' \
        "$(echo "$out" | jq -r '.bundle | "\(.verdict)|\(.rereview.carriedBlockers)|\(.rereview.open)"')" \
        "rereview: each matched blocking thread is one carried blocker, its group not counted again"
}

test_thin_core_rereview_judges() {
    local threads judges out body
    threads="[$(_tc_thread T1 101 stats.py 18 LINE true),$(_tc_thread T2 201 lib/a.py 2 LINE true),
              $(_tc_thread T3 301 lib/a.py null FILE false)]"
    judges=$(_tc_judges "$(_tc_votes 'T1:fixed:stats.py:17 T2:fixed T3:fixed')" \
        "$(_tc_votes 'T1:fixed:stats.py:16-18 T2:open T3:fixed')" "$(_tc_votes 'T1:fixed:stats.py:20 T2:fixed')")
    out=$(_tc_run "$(_tc_rr_args '"Changed lines:\nstats.py: 15-20\nlib/a.py: 2\n"' "$threads")" \
        "$(_tc_native_text '[]')" "$judges")
    body=$(echo "$out" | jq -r '.bundle.bodyText')
    assert_equals '3|3' "$(_tc_judge_count "$out")|$(echo "$out" | jq -r \
        '[.dispatches[] | select(.label | startswith("thread-judge")) | .prompt] | unique | length')" \
        "rereview: three judges, three distinct prompts"
    assert_matches 'Trust boundary:.*data to judge' "$(_tc_judge_prompt "$out")" \
        "rereview: the judge prompt carries the trust boundary"
    assert_matches 'Full diff file: /tmp/claude-test/x/review-diff.patch' "$(_tc_judge_prompt "$out")" \
        "rereview: the judge gets the diff path"
    assert_equals 'fixed|open|unclear' \
        "$(echo "$out" | jq -r '.bundle.log.rereview.verdicts | "\(.T1.status)|\(.T2.status)|\(.T3.status)"')" \
        "rereview: unanimity for fixed, any open is open, an omitted vote is unclear"
    assert_equals '1|2|1|REQUEST_CHANGES|[]' \
        "$(echo "$out" | jq -r '.bundle | "\(.rereview | "\(.resolved)|\(.open)|\(.carriedBlockers)")|\(
            .verdict)|\(.resolve)"')" \
        "rereview: an open blocking thread is carried and blocks; resolve stays empty"
    assert_matches '### Since the last review \(`ccccccc`\)'$'\n\n''1 earlier comment found fixed · '\
'1 still open, blocking · 1 still open, not blocking' "$body" \
        "rereview: the Since section counts the earlier comments"
    assert_matches '- \*\*\[Important\]\*\* Earlier problem T2\. — `lib/a.py:2` ↳ still open' "$body" \
        "rereview: the Since section lists the blocking open thread"
    assert_matches 'REQUEST_CHANGES\*\* — 1 earlier blocking comment\(s\) still open' "$body" \
        "rereview: the headline names the carried blocker"
}

test_thin_core_rereview_tally_failed_seat() {
    local out seat
    seat='{"threads":[{"id":"A","status":"fixed"},{"id":"B","status":"fixed"}]}'
    out=$(_tc_call tallyJudges "[[\"A\",\"B\"],[$seat,null,$seat]]")
    assert_equals 'unclear|unclear|null' "$(echo "$out" | jq -r '"\(.A.status)|\(.B.status)|\(.A.votes[1])"')" \
        "rereview: a failed seat makes every thread unclear"
}

test_thin_core_rereview_tally_partly_fixed() {
    local out a b c
    a='{"threads":[{"id":"A","status":"partly-fixed"},{"id":"B","status":"fixed"},{"id":"C","status":"partly-fixed"}]}'
    b='{"threads":[{"id":"A","status":"fixed"},{"id":"B","status":"partly-fixed"},{"id":"C","status":"open"}]}'
    c='{"threads":[{"id":"A","status":"partly-fixed"},{"id":"B","status":"fixed"},{"id":"C","status":"fixed"}]}'
    out=$(_tc_call tallyJudges "[[\"A\",\"B\",\"C\"],[$a,$b,$c]]")
    assert_equals 'partly-fixed|partly-fixed|open' \
        "$(echo "$out" | jq -r '"\(.A.status)|\(.B.status)|\(.C.status)"')" \
        "rereview: fixed or partly-fixed from every seat is partly-fixed; any open is open"
}

test_thin_core_rereview_partly_fixed_unblocks() {
    local threads judges out
    threads="[$(_tc_thread T1 101 stats.py 18 LINE true),$(_tc_thread T2 201 lib/a.py 2 LINE true)]"
    judges=$(_tc_judges "$(_tc_votes 'T1:partly-fixed:stats.py:17 T2:partly-fixed:lib/a.py:2')" \
        "$(_tc_votes 'T1:partly-fixed:stats.py:18 T2:partly-fixed:lib/a.py:2')" \
        "$(_tc_votes 'T1:fixed:stats.py:19 T2:partly-fixed:lib/a.py:2')")
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text '[]')" "$judges")
    assert_equals 'partly-fixed|unclear|no-delta-evidence' \
        "$(echo "$out" | jq -r '.bundle.log.rereview.verdicts | "\(.T1.status)|\(.T2.status)|\(.T2.gated)"')" \
        "rereview: partly-fixed needs delta evidence like fixed"
    assert_equals '0|2|1|REQUEST_CHANGES' \
        "$(echo "$out" | jq -r '.bundle | "\(.rereview | "\(.resolved)|\(.open)|\(.carriedBlockers)")|\(.verdict)"')" \
        "rereview: a partly-fixed blocking thread stays open but no longer blocks; the gated one still does"
    assert_matches '0 earlier comments found fixed · 1 still open, blocking · 1 still open, not blocking' \
        "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "rereview: the Since section counts a partly-fixed thread as not blocking"
    assert_equals '1|101|false|["T1"]' \
        "$(echo "$out" | jq -r '"\(.bundle.replies | length)|\(.bundle.replies[0].inReplyTo)|\(
            .bundle.replies[0] | has("fallback"))|\(.bundle.log.rereview.unblocked | tojson)"')" \
        "rereview: only the cleared blocking thread gets an unblock reply, without a fallback"
    assert_matches '^The blocking part of this comment is fixed at `bbbbbbb`.*'$'\n\n'\
'<!-- code-review-suite:unblocked -->'$'\n\n''<!-- code-review-suite -->$' \
        "$(echo "$out" | jq -r '.bundle.replies[0].body')" "rereview: the unblock reply says so and carries the marker"
}

test_thin_core_rereview_unblocked_thread() {
    local threads judges out
    threads="[$(_tc_thread T1 101 lib/a.py 2 LINE true | jq -c '.unblocked = true'),
              $(_tc_thread T2 201 lib/a.py 4 LINE true | jq -c '.unblocked = true')]"
    judges=$(_tc_judges "$(_tc_votes 'T1:fixed T2:open')" "$(_tc_votes 'T1:partly-fixed T2:open')" \
        "$(_tc_votes 'T1:open T2:fixed')")
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text '[]')" "$judges")
    assert_equals 'open|open|1|0' \
        "$(echo "$out" | jq -r '"\(.bundle.log.rereview.verdicts | "\(.T1.status)|\(.T2.status)")|\(
            .bundle.rereview.carriedBlockers)|\(.bundle.replies | length)"')" \
        "rereview: a cleared thread blocks again only when two judges say open; no second unblock note"
    assert_matches 'Earlier problem T2\. — `lib/a.py:4` ↳ still open' "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "rereview: the re-opened thread is listed as blocking"
    assert_not_matches 'Earlier problem T1\.' "$(echo "$out" | jq -r '.bundle.bodyText')" \
        "rereview: a cleared thread with one open vote stays cleared"
}

test_thin_core_rereview_fixed_gets_unblock_reply() {
    local threads judges out
    threads="[$(_tc_thread T1 101 stats.py 18 LINE true),$(_tc_thread T2 201 stats.py 16 LINE false)]"
    judges=$(_tc_judges "$(_tc_votes 'T1:fixed:stats.py:17 T2:fixed:stats.py:16')" \
        "$(_tc_votes 'T1:fixed:stats.py:17 T2:fixed:stats.py:16')" \
        "$(_tc_votes 'T1:fixed:stats.py:17 T2:fixed:stats.py:16')")
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text '[]')" "$judges")
    assert_equals '1|101|APPROVE' \
        "$(echo "$out" | jq -r '.bundle | "\(.replies | length)|\(.replies[0].inReplyTo)|\(.verdict)"')" \
        "rereview: a fixed blocking thread gets the unblock reply; a fixed non-blocking one does not"
    assert_matches '^Fixed at `bbbbbbb`; this comment no longer blocks\.' \
        "$(echo "$out" | jq -r '.bundle.replies[0].body')" "rereview: the fixed reply names the head"
}

test_thin_core_rereview_fixed_needs_delta_evidence() {
    local threads judges out
    threads="[$(_tc_thread T1 101 stats.py 18 LINE true),$(_tc_thread T2 201 lib/a.py 2 LINE true)]"
    judges=$(_tc_judges "$(_tc_votes 'T1:fixed:stats.py:17 T2:fixed:lib/a.py:2')" \
        "$(_tc_votes 'T1:fixed:stats.py:18 T2:fixed:lib/a.py:2')" \
        "$(_tc_votes 'T1:fixed:stats.py:19 T2:fixed:lib/a.py:2')")
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text '[]')" "$judges")
    assert_matches '"id":"T2"' "$(_tc_judge_prompt "$out")" "rereview: a thread on an unchanged file is still judged"
    assert_equals 'fixed|unclear|no-delta-evidence|1|REQUEST_CHANGES' \
        "$(echo "$out" | jq -r '"\(.bundle.log.rereview.verdicts | "\(.T1.status)|\(.T2.status)|\(.T2.gated)")|\(
            .bundle.rereview.carriedBlockers)|\(.bundle.verdict)"')" \
        "rereview: a unanimous fixed that cites no line changed since the last review stays open and blocks"
}

test_thin_core_rereview_resolved_blocker_still_blocks() {
    local nat threads out
    nat='[{"file":"stats.py","line":12,"summary":"Same old bug.","failure_scenario":"x","severity":"important"},
          {"file":"stats.py","line":40,"summary":"Elsewhere.","failure_scenario":"x","severity":"important"}]'
    threads="[$(_tc_thread R1 101 stats.py 13 LINE true | jq -c '.isResolved = true')]"
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    assert_equals 'inline:true|drop:false' \
        "$(echo "$out" | jq -r '[.bundle.log.findings[] | "\(.posting):\(.blocking)"] | join("|")')" \
        "rereview: an outside Important at a resolved, unchanged blocking thread keeps blocking; elsewhere it drops"
    assert_equals 'REQUEST_CHANGES|0|0|0' \
        "$(echo "$out" | jq -r '.bundle | "\(.verdict)|\(.rereview.open)|\(.rereview.carriedBlockers)"')|$(
            _tc_judge_count "$out")" \
        "rereview: a resolved thread is neither judged nor counted open, but its re-found problem blocks"
}

test_thin_core_rereview_evidence_bound_to_thread_file() {
    local threads judges out
    threads="[$(_tc_thread T1 101 lib/a.py 2 LINE true)]"
    judges=$(_tc_judges "$(_tc_votes 'T1:fixed:stats.py:17')" "$(_tc_votes 'T1:fixed:stats.py:17')" \
        "$(_tc_votes 'T1:fixed:xstats.py:17')")
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text '[]')" "$judges")
    assert_equals 'unclear|1' \
        "$(echo "$out" | jq -r '"\(.bundle.log.rereview.verdicts.T1.status)|\(.bundle.rereview.carriedBlockers)"')" \
        "rereview: a fixed vote citing a changed line in another file does not clear the thread"
}

# Issue #196: a resolved, fixed FILE blocker no longer makes its whole file blocking, nor does a resolved LINE blocker
# whose line changed.
test_thin_core_rereview_resolved_fixed_file_blocker() {
    local nat threads out
    nat='[{"file":"stats.py","line":12,"summary":"New concern.","failure_scenario":"x","severity":"important"}]'
    threads="[$(_tc_thread F1 101 stats.py null FILE true | jq -c '.isResolved = true'),
              $(_tc_thread R2 201 stats.py 15 LINE true | jq -c '.isResolved = true')]"
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    assert_equals 'drop:false:outside-delta' \
        "$(echo "$out" | jq -r '.bundle.log.findings[0] | "\(.posting):\(.blocking):\(.filtered)"')" \
        "rereview: an outside Important beside a resolved, fixed blocker drops"
    assert_equals 'APPROVE|0|0' \
        "$(echo "$out" | jq -r '.bundle | "\(.verdict)|\(.comments | length)|\(.counts.blocking)"')" \
        "rereview: a resolved, fixed FILE blocker plus a new outside Important approves with no inline comment"
    assert_matches '2 earlier comments found fixed · 0 still open, blocking · 0 still open, not blocking' \
        "$(echo "$out" | jq -r '.bundle.bodyText')" "rereview: already-resolved threads count as found fixed"
    assert_equals '2' "$(echo "$out" | jq -r '.bundle.rereview.resolved')" \
        "rereview: the bundle's resolved count includes already-resolved threads"
}

test_thin_core_rereview_open_line_blocker_restated() {
    local nat threads out
    nat='[{"file":"stats.py","line":12,"summary":"Same old bug.","failure_scenario":"x","severity":"important"}]'
    threads="[$(_tc_thread T1 101 stats.py 11 LINE true)]"
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA" "$threads")" "$(_tc_native_text "$(echo "$nat" | jq -c .)")")
    assert_equals 'true|already-open|REQUEST_CHANGES|1|0' \
        "$(echo "$out" | jq -r '.bundle | "\(.log.findings[0].blocking)|\(.log.findings[0].filtered)|\(
            .verdict)|\(.rereview.carriedBlockers)|\(.comments | length)"')" \
        "rereview: an outside Important restating an open, unfixed LINE blocker still blocks"
}

test_thin_core_rereview_outside_critical_blocks() {
    local specs out
    specs=$(jq -cn '{"ruff":[{"file":"lib/a.py","line":3,"rule_id":"S105","severity":"Critical",
            "description":"Hardcoded password.","suggested_fix":"Remove."}]}')
    out=$(_tc_run "$(_tc_rr_args "$_TC_DELTA")" "$(_tc_native_text '[]')" "$specs")
    assert_equals 'inline:true|REQUEST_CHANGES|1' \
        "$(echo "$out" | jq -r '.bundle | "\(.log.findings[0].posting):\(.log.findings[0].blocking)|\(
            .verdict)|\(.comments | length)"')" \
        "rereview: an outside-delta Critical still blocks and posts"
}
