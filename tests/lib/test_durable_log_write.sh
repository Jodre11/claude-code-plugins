#!/usr/bin/env bash
# Unit tests for bin/durable-log-write — the deterministic durable-log writer.

_dlw_bin() { echo "$REPO_ROOT/plugins/code-review-suite/bin/durable-log-write"; }

# Build a payload fixture: "full" = meta + cogs + findings (normal PR/local path);
# "nocogs" = bodyText + findings only, no meta/cogs. review-core always sends meta and
# cogs; this shape proves the writer tolerates their absence.
# $1 = "full" | "nocogs"; echoes the payload file path (caller rm -rf's the dir).
_dlw_payload() {
    local mode="$1" dir
    dir=$(mktemp -d)
    if [[ "$mode" == "full" ]]; then
        cat > "$dir/payload.json" <<'JSON'
{
  "bodyText": "## Review\nLine two.",
  "meta": {"base":"abc","head_sha":"0123456789abcdef0123456789abcdef01234567","empty_tree_mode":false,"path_scope":""},
  "cogs": [{"phase":"round1","domain":"correctness","output":{"findings":[]}}],
  "findings": [{"tier":"consensus","file":"a.py","line":3,"description":"has \"quotes\" and\na newline"}]
}
JSON
    else
        cat > "$dir/payload.json" <<'JSON'
{
  "bodyText": "No findings.",
  "findings": [{"tier":"consensus","file":"a.py","line":1,"description":"plain"}]
}
JSON
    fi
    echo "$dir/payload.json"
}

test_dlw_md_header_and_body_verbatim() {
    local bin payload out md
    bin=$(_dlw_bin); payload=$(_dlw_payload full); out=$(mktemp -d)
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha deadbee \
        --payload "$payload" --ts 2026-07-09T00:00:00Z
    md="$out/o-r/pr-1-0123456789ab.md"
    assert_equals "<!-- plugin_sha: deadbee | ts: 2026-07-09T00:00:00Z -->" \
        "$(head -1 "$md")" "durable-log-write: .md line 1 is the provenance comment"
    # bodyText verbatim: second line onward equals the payload bodyText.
    assert_equals "## Review" "$(sed -n '2p' "$md")" "durable-log-write: .md body is bodyText verbatim (line 1)"
    assert_equals "Line two." "$(sed -n '3p' "$md")" "durable-log-write: .md body is bodyText verbatim (line 2)"
    rm -rf "$out" "$(dirname "$payload")"
}

test_dlw_jsonl_every_line_valid_json() {
    local bin payload out jsonl badlines
    bin=$(_dlw_bin); payload=$(_dlw_payload full); out=$(mktemp -d)
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha x \
        --payload "$payload"
    jsonl="$out/o-r/pr-1-0123456789ab.jsonl"
    badlines=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        if ! printf '%s' "$line" | jq -e . >/dev/null 2>&1; then
            badlines=$((badlines + 1))
        fi
    done < "$jsonl"
    assert_equals "0" "$badlines" "durable-log-write: every .jsonl line is valid JSON (finding with quote+newline survives)"
    rm -rf "$out" "$(dirname "$payload")"
}

test_dlw_jsonl_line_order() {
    local bin payload out jsonl types
    bin=$(_dlw_bin); payload=$(_dlw_payload full); out=$(mktemp -d)
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha x \
        --payload "$payload"
    jsonl="$out/o-r/pr-1-0123456789ab.jsonl"
    types=$(jq -r '.type' "$jsonl" | tr '\n' ' ')
    assert_equals "meta cog finding " "$types" "durable-log-write: .jsonl order is meta -> cog -> finding"
    rm -rf "$out" "$(dirname "$payload")"
}

test_dlw_nocogs_emits_meta_and_finding_only() {
    local bin payload out jsonl types
    bin=$(_dlw_bin); payload=$(_dlw_payload nocogs); out=$(mktemp -d)
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident my-branch --sha 0123456789ab --plugin-sha x \
        --payload "$payload"
    jsonl="$out/o-r/my-branch-0123456789ab.jsonl"
    types=$(jq -r '.type' "$jsonl" | tr '\n' ' ')
    assert_equals "meta finding " "$types" "durable-log-write: no-cogs payload (recovered envelope) emits meta + finding only"
    rm -rf "$out" "$(dirname "$payload")"
}

test_dlw_rereview_record_follows_findings() {
    local bin payload out jsonl
    bin=$(_dlw_bin); payload=$(_dlw_payload full); out=$(mktemp -d)
    jq '.rereview = {args: {priorThreads: 2}, verdicts: {T1: {status: "fixed", votes: ["fixed", "fixed", "fixed"]}},
        counts: {resolved: 1, open: 1, carriedBlockers: 0}}' "$payload" > "$payload.tmp"
    mv "$payload.tmp" "$payload"
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha x \
        --payload "$payload"
    jsonl="$out/o-r/pr-1-0123456789ab.jsonl"
    assert_equals "meta cog finding rereview " "$(jq -r '.type' "$jsonl" | tr '\n' ' ')" \
        "durable-log-write: a re-review's record follows the findings"
    assert_equals "fixed|1" "$(jq -r 'select(.type == "rereview") | "\(.verdicts.T1.status)|\(.counts.resolved)"' \
        "$jsonl")" "durable-log-write: the rereview record keeps the verdicts and counts"
    rm -rf "$out" "$(dirname "$payload")"
}

test_dlw_tokens_appended_and_malformed_skipped() {
    local bin payload out jsonl toks n
    bin=$(_dlw_bin); payload=$(_dlw_payload full); out=$(mktemp -d); toks=$(mktemp)
    printf '%s\n' '{"phase":"round1","tokens":10}' 'THIS IS NOT JSON' '{"phase":"panel","tokens":5}' > "$toks"
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha x \
        --payload "$payload" --tokens "$toks"
    jsonl="$out/o-r/pr-1-0123456789ab.jsonl"
    # 1 meta + 1 cog + 1 finding + 2 valid token rows (malformed skipped) = 5 lines.
    n=$(wc -l < "$jsonl" | tr -d ' ')
    assert_equals "5" "$n" "durable-log-write: valid token rows appended, malformed row skipped, still exits 0"
    rm -rf "$out" "$(dirname "$payload")" "$toks"
}

test_dlw_missing_payload_exits_1_writes_nothing() {
    local bin out rc
    bin=$(_dlw_bin); out=$(mktemp -d)
    set +e
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha x \
        --payload "$out/does-not-exist.json" >/dev/null 2>&1
    rc=$?
    set -e
    assert_equals "1" "$rc" "durable-log-write: missing --payload exits 1"
    if [[ -z "$(find "$out" -name '*.md' -o -name '*.jsonl' 2>/dev/null)" ]]; then
        pass "durable-log-write: missing --payload writes nothing"
    else
        fail "durable-log-write: missing --payload writes nothing" "files were written"
    fi
    rm -rf "$out"
}

test_dlw_malformed_payload_exits_1() {
    local bin out payload rc
    bin=$(_dlw_bin); out=$(mktemp -d); payload=$(mktemp)
    printf '%s' 'not json {' > "$payload"
    set +e
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-1 --sha 0123456789ab --plugin-sha x \
        --payload "$payload" >/dev/null 2>&1
    rc=$?
    set -e
    assert_equals "1" "$rc" "durable-log-write: non-JSON --payload exits 1"
    rm -rf "$out" "$payload"
}

test_dlw_ident_controls_filename() {
    local bin payload out
    bin=$(_dlw_bin); payload=$(_dlw_payload nocogs); out=$(mktemp -d)
    DURABLE_LOG_OUT_DIR="$out" "$bin" --repo-slug o-r --ident pr-86 --sha 0123456789ab --plugin-sha x \
        --payload "$payload"
    if [[ -f "$out/o-r/pr-86-0123456789ab.md" ]]; then
        pass "durable-log-write: --ident pr-86 yields pr-86-<sha>.md"
    else
        fail "durable-log-write: --ident pr-86 yields pr-86-<sha>.md" "file missing"
    fi
    rm -rf "$out" "$(dirname "$payload")"
}

# The suggested rule is `Bash(durable-log-write *)`, so no argument may move the write out of the log root.
test_dlw_rejects_paths_outside_the_log_root() {
    local bin payload out rc args
    bin=$(_dlw_bin); payload=$(_dlw_payload nocogs); out=$(mktemp -d)
    for args in "--repo-slug ../../commands --ident x --sha 0123456789ab" \
        "--repo-slug o-r --ident ../evil --sha 0123456789ab" \
        "--repo-slug .. --ident x --sha 0123456789ab" \
        "--repo-slug o-r --ident x --sha 0123/../ab" \
        "--repo-slug o-r --ident x --sha 0123456789ab --out-dir $out/elsewhere"; do
        rc=0
        # shellcheck disable=SC2086 # word-splitting the case is the point
        DURABLE_LOG_OUT_DIR="$out/logs" "$bin" $args --plugin-sha x --payload "$payload" >/dev/null 2>&1 || rc=$?
        assert_equals "1" "$rc" "durable-log-write: rejects $args"
    done
    if [[ -z "$(find "$out" -name '*.md' 2>/dev/null)" ]]; then
        pass "durable-log-write: a rejected call writes nothing"
    else
        fail "durable-log-write: a rejected call writes nothing" "$(find "$out" -name '*.md')"
    fi
    rm -rf "$out" "$(dirname "$payload")"
}
