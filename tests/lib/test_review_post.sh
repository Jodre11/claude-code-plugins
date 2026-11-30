#!/usr/bin/env bash
# Unit tests for bin/review-post — publishing a review whole through a GraphQL pending review. A stub `gh` first on
# PATH records each request body and answers from a numbered list of canned responses.

readonly _RP_MARKER='<!-- code-review-suite -->'
readonly _RP_SHA='0123456789abcdef0123456789abcdef01234567'

_rp_bin() { echo "$REPO_ROOT/plugins/code-review-suite/bin/review-post"; }

# _rp_setup: a fresh stub directory; echoes its path. The stub answers request N from resp.N (and exits with rc.N
# when present); the sleep stub records each wait in `sleeps`.
_rp_setup() {
    local d
    d=$(mktemp -d)
    mkdir -p "$d/bin"
    cat > "$d/bin/gh" <<'STUB'
#!/usr/bin/env bash
d="$RP_STUB_DIR"
n=$(( $(cat "$d/count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$d/count"
cat > "$d/req.$n"
if [[ ! -f "$d/resp.$n" ]]; then
    echo "stub gh: no response $n" >&2
    exit 1
fi
cat "$d/resp.$n"
if [[ -f "$d/rc.$n" ]]; then
    exit "$(cat "$d/rc.$n")"
fi
exit 0
STUB
    cat > "$d/bin/sleeprec" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "$RP_STUB_DIR/sleeps"
STUB
    chmod +x "$d/bin/gh" "$d/bin/sleeprec"
    echo 0 > "$d/next"
    echo "$d"
}

# _rp_add <dir> <json> [status] [extra-header]: queues the next response, CRLF headers as gh prints them. A JSON
# body carrying `errors` also makes gh exit 1, as the real one does.
_rp_add() {
    local d="$1" json="$2" status="${3:-200 OK}" extra="${4:-}" n
    n=$(( $(cat "$d/next") + 1 ))
    echo "$n" > "$d/next"
    {
        printf 'HTTP/2.0 %s\r\nContent-Type: application/json; charset=utf-8\r\n' "$status"
        [[ -n "$extra" ]] && printf '%s\r\n' "$extra"
        printf '\r\n%s' "$json"
    } > "$d/resp.$n"
    if [[ "$status" != 200* ]] || [[ "$json" == *'"errors"'* ]]; then
        echo 1 > "$d/rc.$n"
    fi
}

# _rp_run <dir> <plan-file> [event]: runs publish; sets RP_OUT and RP_RC.
_rp_run() {
    local d="$1" plan="$2" event="${3:-COMMENT}"
    RP_RC=0
    RP_OUT=$(RP_STUB_DIR="$d" REVIEW_POST_SLEEP="$d/bin/sleeprec" PATH="$d/bin:$PATH" "$(_rp_bin)" publish \
        --repo o/r --pr 7 --commit "$_RP_SHA" --event "$event" --plan "$plan" 2>/dev/null) || RP_RC=$?
}

_rp_calls() { cat "$1/count" 2>/dev/null || echo 0; }
_rp_req() { jq -r "$3" "$1/req.$2"; }

_rp_preflight() {
    jq -cn --argjson p "${1:-[]}" '{data: {repository: {pullRequest: {id: "PR_1", reviews: {nodes: $p}}}}}'
}
_rp_created='{"data":{"addPullRequestReview":{"pullRequestReview":{"id":"PRR_1"}}}}'
_rp_thread_ok='{"data":{"addPullRequestReviewThread":{"thread":{"id":"PRRT_x"}}}}'
_rp_thread_null='{"data":{"addPullRequestReviewThread":{"thread":null}}}'
_rp_reply_ok='{"data":{"addPullRequestReviewThreadReply":{"comment":{"id":"PRRC_x"}}}}'
_rp_update_ok='{"data":{"updatePullRequestReview":{"pullRequestReview":{"id":"PRR_1"}}}}'
_rp_submit_ok='{"data":{"submitPullRequestReview":{"pullRequestReview":{"url":"https://example.test/r/1"}}}}'
_rp_deleted='{"data":{"deletePullRequestReview":{"pullRequestReview":{"id":"PRR_1"}}}}'
# _rp_thread <id> <databaseIds-json> [commentsCursor]: one reviewThreads node; a cursor means more comments follow.
_rp_thread() {
    jq -cn --arg id "$1" --argjson ids "$2" --arg c "${3:-}" \
        '{id: $id, comments: {pageInfo: {hasNextPage: ($c != ""), endCursor: (if $c == "" then null else $c end)},
          nodes: [$ids[] | {databaseId: .}]}}'
}
# _rp_threads_page <nodes-json> [cursor]: one reviewThreads page; a cursor means another page follows.
_rp_threads_page() {
    jq -cn --argjson n "$1" --arg c "${2:-}" \
        '{data: {repository: {pullRequest: {reviewThreads: {
          pageInfo: {hasNextPage: ($c != ""), endCursor: (if $c == "" then null else $c end)}, nodes: $n}}}}}'
}
_rp_error() { jq -cn --arg t "$1" --arg m "$2" '{data: null, errors: [{type: $t, message: $m}]}'; }

# _rp_plan <dir> <json>: writes a plan file; echoes its path.
_rp_plan() {
    printf '%s' "$2" > "$1/plan.json"
    echo "$1/plan.json"
}

test_rp_rejects_bad_plans_before_any_call() {
    local d plan bad
    d=$(_rp_setup)
    local -a plans=(
        'not json'
        '{"body":""}'
        '{"body":"b","comments":[{"path":"a","line":1,"side":"RIGHT","subjectType":"file","body":"x"}]}'
        '{"body":"b","comments":[{"path":"a","line":1,"side":"UP","body":"x"}]}'
        '{"body":"b","comments":[{"path":"a","line":0,"side":"RIGHT","body":"x"}]}'
        '{"body":"b","comments":[{"line":1,"side":"RIGHT","body":"x"}]}'
        '{"body":"b","comments":[{"path":"a","subjectType":"file","side":"RIGHT","body":"x"}]}'
        '{"body":"b","replies":[{"inReplyTo":"12","body":"x"}]}'
        '{"body":"b","replies":[{"inReplyTo":12,"body":"x","fallback":{"path":"a","line":1,"body":"x"}}]}'
    )
    bad=0
    for p in "${plans[@]}"; do
        plan=$(_rp_plan "$d" "$p")
        _rp_run "$d" "$plan"
        [[ "$RP_RC" == 1 ]] || bad=$((bad + 1))
    done
    assert_equals 0 "$bad" "review-post: every malformed plan exits 1"
    assert_equals 0 "$(_rp_calls "$d")" "review-post: a malformed plan makes no gh call"
    plan=$(_rp_plan "$d" '{"body":"b"}')
    RP_RC=0
    RP_STUB_DIR="$d" PATH="$d/bin:$PATH" "$(_rp_bin)" publish --repo o/r --pr 7 --commit abc --event COMMENT \
        --plan "$plan" >/dev/null 2>&1 || RP_RC=$?
    assert_equals 1 "$RP_RC" "review-post: a short --commit is a usage error"
    rm -rf "$d"
}

test_rp_happy_path_builds_then_submits() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B\n\n<!-- code-review-suite -->",
        "comments":[{"path":"a.py","line":12,"side":"RIGHT","body":"line"},
                    {"path":"b.py","subjectType":"file","body":"file"}],
        "replies":[{"inReplyTo":77,"body":"reply"}]}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_thread_ok"
    _rp_add "$d" "$_rp_thread_ok"
    _rp_add "$d" "$(_rp_threads_page "[$(_rp_thread PRRT_9 '[77]')]")"
    _rp_add "$d" "$_rp_reply_ok"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan" REQUEST_CHANGES
    assert_equals 0 "$RP_RC" "review-post: happy path exits 0"
    assert_equals "https://example.test/r/1|2|1" "$(jq -r '"\(.url)|\(.threads)|\(.replies)"' <<<"$RP_OUT")" \
        "review-post: happy path reports url, threads and replies"
    assert_equals 7 "$(_rp_calls "$d")" "review-post: happy path makes seven calls"
    assert_equals "$_RP_SHA|B" "$(_rp_req "$d" 2 '"\(.variables.c)|\(.variables.b | split("\n")[0])"')" \
        "review-post: the pending review is created on the analysed commit with the plan body"
    assert_equals "12|RIGHT|LINE" "$(_rp_req "$d" 3 '"\(.variables.l)|\(.variables.s)|\(.variables.t)"')" \
        "review-post: a line comment is a LINE thread"
    assert_equals "null|FILE" "$(_rp_req "$d" 4 '"\(.variables.l)|\(.variables.t)"')" \
        "review-post: a file comment is a FILE thread"
    assert_equals "PRRT_9|PRR_1" "$(_rp_req "$d" 6 '"\(.variables.t)|\(.variables.r)"')" \
        "review-post: a reply goes into the pending review on the thread holding its comment"
    assert_equals "REQUEST_CHANGES" "$(_rp_req "$d" 7 '.variables.e')" "review-post: submit sends the event"
    rm -rf "$d"
}

test_rp_demotes_refused_lines_and_keeps_unanchored() {
    local d plan body
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B\n\n<!-- code-review-suite -->",
        "comments":[{"path":"a.py","line":12,"side":"RIGHT","body":"demote me"},
                    {"path":"b.py","line":3,"side":"LEFT","body":"lost line\n\n<!-- code-review-suite -->"},
                    {"path":"c.py","subjectType":"file","body":"lost file"}]}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_thread_ok"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_update_ok"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals 0 "$RP_RC" "review-post: refusals do not fail the review"
    assert_equals '[{"path":"a.py","line":12}]' "$(jq -c '.demoted' <<<"$RP_OUT")" \
        "review-post: a refused line retried as FILE is reported as demoted"
    assert_equals "FILE" "$(_rp_req "$d" 4 '.variables.t')" "review-post: the demotion retry is a FILE thread"
    assert_equals '["b.py","c.py"]' "$(jq -c '[.unanchored[].path]' <<<"$RP_OUT")" \
        "review-post: comments refused at every level are unanchored, in plan order"
    body=$(_rp_req "$d" 8 '.variables.b')
    assert_equals $'B\n\n### Not anchored\n\n#### `b.py`\n\nlost line\n\n#### `c.py`\n\nlost file\n\n'"$_RP_MARKER" \
        "$body" "review-post: the Not anchored section sits before the marker, entry markers stripped"
    rm -rf "$d"
}

test_rp_not_anchored_section_is_cut_at_the_body_limit() {
    local d plan body
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" "$(jq -cn --arg m "$_RP_MARKER" '{
        body: (("x" * 65300) + "\n\n" + $m),
        comments: [{path: "b.py", subjectType: "file", body: ("y" * 100)},
                   {path: "c.py", subjectType: "file", body: ("z" * 100)}]}')")
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_update_ok"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    body=$(_rp_req "$d" 5 '.variables.b')
    assert_equals "true|true|false|true" \
        "$(jq -rn --arg b "$body" --arg m "$_RP_MARKER" \
            '[($b | length <= 65536), ($b | contains("#### `b.py`")), ($b | contains("#### `c.py`")),
              ($b | endswith("…and 1 more\n\n" + $m))] | map(tostring) | join("|")')" \
        "review-post: an oversized section keeps whole entries, ends with …and N more, and stays within the limit"
    rm -rf "$d"
}

test_rp_reply_lookup_pages_and_skips_missing() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B","replies":[{"inReplyTo":600,"body":"r1"},{"inReplyTo":500,"body":"r2"},
        {"inReplyTo":999,"body":"r3"}]}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$(_rp_threads_page "[$(_rp_thread T1 '[1]' cc)]" c1)"
    _rp_add "$d" "$(jq -cn --argjson t "$(_rp_thread T1 '[600]')" '{data: {node: {comments: $t.comments}}}')"
    _rp_add "$d" "$(_rp_threads_page "[$(_rp_thread T2 '[500]')]")"
    _rp_add "$d" "$_rp_reply_ok"
    _rp_add "$d" "$_rp_reply_ok"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals 0 "$RP_RC" "review-post: reply lookup run exits 0"
    assert_equals "cc|c1" "$(_rp_req "$d" 4 '.variables.after')|$(_rp_req "$d" 5 '.variables.after')" \
        "review-post: the lookup pages a thread's comments and the next threads page"
    assert_equals "T1|T2" "$(_rp_req "$d" 6 '.variables.t')|$(_rp_req "$d" 7 '.variables.t')" \
        "review-post: replies land on the threads found on later pages"
    assert_equals '2|[999]' "$(jq -c '"\(.replies)|\([.skippedReplies[].inReplyTo])"' <<<"$RP_OUT" | jq -r .)" \
        "review-post: a reply whose comment is not found is skipped, never made a thread"
    rm -rf "$d"
}

test_rp_clears_own_leftover_and_stops_on_user_draft() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$(_rp_preflight '[{"id":"PRR_old","body":"x\n\n<!-- code-review-suite -->","viewerDidAuthor":true},
        {"id":"PRR_theirs","body":"someone else","viewerDidAuthor":false}]')"
    _rp_add "$d" "$_rp_deleted"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals '0|"PRR_old"' "$RP_RC|$(jq -c '.cleared' <<<"$RP_OUT")" \
        "review-post: a marker-bearing leftover draft is deleted and reported"
    assert_equals "PRR_old" "$(_rp_req "$d" 2 '.variables.id')" "review-post: the leftover is deleted before creating"
    rm -rf "$d"

    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$(_rp_preflight '[{"id":"PRR_mine","body":"my notes","viewerDidAuthor":true}]')"
    _rp_run "$d" "$plan"
    assert_equals '2|pending_review_exists|1' "$RP_RC|$(jq -r '.error' <<<"$RP_OUT")|$(_rp_calls "$d")" \
        "review-post: the user's own draft stops the run with no write"
    rm -rf "$d"
}

test_rp_hard_failure_deletes_the_draft() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B","comments":[{"path":"a.py","line":1,"side":"RIGHT","body":"x"}]}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$(_rp_error FORBIDDEN 'Resource not accessible by integration')"
    _rp_add "$d" "$_rp_deleted"
    _rp_run "$d" "$plan"
    assert_equals '2|thread|false' "$RP_RC|$(jq -r '"\(.stage)|\(.draftRemains)"' <<<"$RP_OUT")" \
        "review-post: an error on a thread is fatal and the draft is deleted"
    assert_equals "PRR_1" "$(_rp_req "$d" 4 '.variables.id')" "review-post: the cleanup deletes the pending review"
    rm -rf "$d"

    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B","comments":[{"path":"a.py","line":1,"side":"RIGHT","body":"x"}]}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$(_rp_error INTERNAL 'boom')"
    _rp_add "$d" "$(_rp_error INTERNAL 'still boom')"
    _rp_run "$d" "$plan"
    assert_equals '2|true|boom' "$RP_RC|$(jq -r '"\(.draftRemains)|\(.message)"' <<<"$RP_OUT")" \
        "review-post: a failed cleanup reports the draft that remains, with the original error"
    rm -rf "$d"
}

test_rp_submit_refusal_and_submitted_despite_error() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$(_rp_error UNPROCESSABLE 'Can not approve your own pull request')"
    _rp_add "$d" '{"data":{"node":{"state":"PENDING","url":"u"}}}'
    _rp_add "$d" "$_rp_deleted"
    _rp_run "$d" "$plan" APPROVE
    assert_equals '2|submit|Can not approve your own pull request|5' \
        "$RP_RC|$(jq -r '"\(.stage)|\(.message)"' <<<"$RP_OUT")|$(_rp_calls "$d")" \
        "review-post: a refused submit deletes the draft and reports GitHub's reason"
    rm -rf "$d"

    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" '' '502 Bad Gateway'
    _rp_add "$d" '{"data":{"node":{"state":"COMMENTED","url":"https://example.test/r/2"}}}'
    _rp_run "$d" "$plan"
    assert_equals '0|https://example.test/r/2|4' "$RP_RC|$(jq -r '.url' <<<"$RP_OUT")|$(_rp_calls "$d")" \
        "review-post: a submit that errored but went through counts as published, with no delete"
    rm -rf "$d"
}

test_rp_secondary_rate_limit_retries() {
    local d plan limited
    limited='{"message":"You have exceeded a secondary rate limit. Please wait a few minutes before you try again."}'
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$limited" '403 Forbidden' 'Retry-After: 7'
    _rp_add "$d" "$limited" '429 Too Many Requests'
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals "0|7 60" "$RP_RC|$(paste -sd' ' "$d/sleeps")" \
        "review-post: a secondary rate limit waits Retry-After, else 60 seconds, then retries"
    rm -rf "$d"

    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$limited" '403 Forbidden'
    _rp_add "$d" "$limited" '403 Forbidden'
    _rp_add "$d" "$limited" '403 Forbidden'
    _rp_add "$d" "$limited" '403 Forbidden'
    _rp_run "$d" "$plan"
    assert_equals "2|preflight|3|4" \
        "$RP_RC|$(jq -r '.stage' <<<"$RP_OUT")|$(wc -l < "$d/sleeps" | tr -d ' ')|$(_rp_calls "$d")" \
        "review-post: the rate-limit retry gives up after three waits"
    rm -rf "$d"
}

test_rp_bodies_reach_github_byte_for_byte() {
    local d plan want
    d=$(_rp_setup)
    want=$'Quotes \' and ", `ticks`, $HOME, $(id), back\\slash, é ü 漢字\nsecond line'
    plan=$(_rp_plan "$d" "$(jq -cn --arg b "$want" \
        '{body: $b, comments: [{path: "a b/é.py", line: 1, side: "RIGHT", body: $b}]}')")
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_thread_ok"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals "$want" "$(_rp_req "$d" 3 '.variables.b')" "review-post: a comment body reaches GitHub unchanged"
    assert_equals "$want"$'\n\n'"$_RP_MARKER" "$(_rp_req "$d" 2 '.variables.b')" \
        "review-post: the review body reaches GitHub unchanged, the marker appended"
    assert_equals "a b/é.py" "$(_rp_req "$d" 3 '.variables.p')" "review-post: a path reaches GitHub unchanged"
    rm -rf "$d"
}

test_rp_unanswered_submit_is_left_alone() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" '' '502 Bad Gateway'
    _rp_add "$d" '' '502 Bad Gateway'
    _rp_run "$d" "$plan"
    assert_equals '2|submit_unknown|PRR_1|4' \
        "$RP_RC|$(jq -r '"\(.error)|\(.review)"' <<<"$RP_OUT")|$(_rp_calls "$d")" \
        "review-post: a submit nobody can confirm is reported and never deleted, so a retry cannot post twice"
    rm -rf "$d"
}

test_rp_section_left_out_when_the_body_is_full() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" "$(jq -cn --arg m "$_RP_MARKER" '{
        body: (("x" * 65510) + "\n\n" + $m), comments: [{path: "b.py", subjectType: "file", body: "lost"}]}')")
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_thread_null"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals '0|false|lost|4' \
        "$RP_RC|$(jq -r '"\(.unanchoredInBody)|\(.unanchored[0].body)"' <<<"$RP_OUT")|$(_rp_calls "$d")" \
        "review-post: with no room for the section the review still posts and the JSON carries the comment"
    rm -rf "$d"
}

test_rp_body_always_carries_the_marker() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B"}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals $'B\n\n'"$_RP_MARKER" "$(_rp_req "$d" 2 '.variables.b')" \
        "review-post: a body without the marker gets it, so a leftover draft stays recognisable"
    rm -rf "$d"
}

test_rp_missing_review_id_fails_at_create() {
    local d plan
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B","comments":[{"path":"a.py","line":1,"side":"RIGHT","body":"x"}]}')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" '{"data":{"addPullRequestReview":{"pullRequestReview":null}}}'
    _rp_run "$d" "$plan"
    assert_equals '2|create|2' "$RP_RC|$(jq -r '.stage' <<<"$RP_OUT")|$(_rp_calls "$d")" \
        "review-post: a create that returns no review id fails there, before any thread call"
    rm -rf "$d"
}

test_rp_reply_fallback_on_resolved_or_missing_thread() {
    local d plan resolved
    d=$(_rp_setup)
    plan=$(_rp_plan "$d" '{"body":"B","replies":[
        {"inReplyTo":10,"body":"r1","fallback":{"path":"a.py","line":4,"side":"RIGHT","body":"f1"}},
        {"inReplyTo":20,"body":"r2","fallback":{"path":"b.py","subjectType":"file","body":"f2"}},
        {"inReplyTo":30,"body":"r3"},
        {"inReplyTo":40,"body":"r4"}]}')
    resolved=$(_rp_thread T1 '[10]' | jq -c '.isResolved = true')
    _rp_add "$d" "$(_rp_preflight)"
    _rp_add "$d" "$_rp_created"
    _rp_add "$d" "$(_rp_threads_page "[$resolved,$(_rp_thread T3 '[30]' | jq -c '.isResolved = true'),
        $(_rp_thread T4 '[40]')]")"
    _rp_add "$d" "$_rp_thread_ok"
    _rp_add "$d" "$_rp_thread_ok"
    _rp_add "$d" "$_rp_reply_ok"
    _rp_add "$d" "$_rp_submit_ok"
    _rp_run "$d" "$plan"
    assert_equals 0 "$RP_RC" "review-post: a fallback run exits 0"
    assert_equals 'LINE|4|f1|FILE|f2|T4' \
        "$(_rp_req "$d" 4 '.variables.t')|$(_rp_req "$d" 4 '.variables.l')|$(_rp_req "$d" 4 '.variables.b')|$(
            _rp_req "$d" 5 '.variables.t')|$(_rp_req "$d" 5 '.variables.b')|$(_rp_req "$d" 6 '.variables.t')" \
        "review-post: a reply into a resolved or missing thread posts its fallback down the ladder"
    assert_equals '2|1|[10,20]|["thread resolved","thread not found"]|[30]|["thread resolved"]' \
        "$(jq -r '[.threads, .replies, [.replyFallbacks[].inReplyTo], [.replyFallbacks[].reason],
            [.skippedReplies[].inReplyTo], [.skippedReplies[].reason]] | map(tojson) | join("|")' <<<"$RP_OUT")" \
        "review-post: fallbacks are reported apart; a reply without one is skipped with its reason"
    rm -rf "$d"
}

# _rp_threads_run <dir>: runs `threads`; sets RP_OUT and RP_RC.
_rp_threads_run() {
    RP_RC=0
    RP_OUT=$(RP_STUB_DIR="$1" REVIEW_POST_SLEEP="$1/bin/sleeprec" PATH="$1/bin:$PATH" "$(_rp_bin)" threads \
        --repo o/r --pr 7 2>/dev/null) || RP_RC=$?
}

# _rp_full_thread <id> <resolved> <outdated> <subjectType> <line> <comments-json> [more]: one reviewThreads node as
# `threads` queries it; comments are [{id, mine, body, author}].
_rp_full_thread() {
    jq -cn --arg id "$1" --argjson r "$2" --argjson o "$3" --arg st "$4" --argjson l "$5" --argjson c "$6" \
        --argjson more "${7:-false}" \
        '{id: $id, isResolved: $r, isOutdated: $o, path: "a.py", line: $l, subjectType: $st, viewerCanResolve: true,
          comments: {pageInfo: {hasNextPage: $more},
            nodes: [$c[] | {databaseId: .id, viewerDidAuthor: .mine, body: .body, author: {login: .author}}]}}'
}

# _rp_comments <rootId> <mine> <body>: a root comment and one reply from another author.
_rp_comments() {
    jq -cn --argjson id "$1" --argjson mine "$2" --arg body "$3" \
        '[{id: $id, mine: $mine, body: $body, author: "me"}, {id: ($id + 1), mine: false, body: "why?", author: "dev"}]'
}

test_rp_threads_filters_and_parses() {
    local d m b ca cb cc
    d=$(_rp_setup)
    m="$_RP_MARKER"
    b='<!-- code-review-suite:blocking -->'
    ca=$(_rp_comments 100 true "**Suggestion** — x"$'\n\n'"$b"$'\n\n'"$m")
    cb=$(_rp_comments 200 true "**Important**"$'\n\n'"legacy"$'\n\n'"$m")
    cc=$(_rp_comments 300 true "**Critical** — not blocking (x)"$'\n\n'"$m")
    _rp_add "$d" "$(_rp_threads_page "[
        $(_rp_full_thread A false false LINE 12 "$ca"),
        $(_rp_full_thread B false true LINE 9 "$cb" true),
        $(_rp_full_thread C false false FILE null "$cc")
        ]" c1)"
    _rp_add "$d" "$(_rp_threads_page "[
        $(_rp_full_thread D true false LINE 3 "$(_rp_comments 400 true "**Important**"$'\n\n'"$m")"),
        $(_rp_full_thread E false false LINE 3 "$(_rp_comments 500 false "**Important**"$'\n\n'"$m")"),
        $(_rp_full_thread F false false LINE 3 "$(_rp_comments 600 true "**Important** no marker")"),
        $(_rp_full_thread G false false LINE 5 "$(_rp_comments 700 true "plain"$'\n\n'"$m")")
        ]")"
    _rp_threads_run "$d"
    assert_equals 0 "$RP_RC" "review-post threads: exits 0"
    assert_equals 'c1' "$(_rp_req "$d" 2 '.variables.after')" "review-post threads: pages every reviewThreads page"
    assert_equals 'A:false,B:false,C:false,D:true,G:false' \
        "$(jq -r 'map("\(.id):\(.isResolved)") | join(",")' <<<"$RP_OUT")" \
        "review-post threads: keeps resolved threads, flagged; drops other authors' and unmarked threads"
    assert_equals 'A:Suggestion:true:12|B:Important:true:null|C:Critical:false:null|D:Important:true:3|G:null:false:5' \
        "$(jq -r 'map("\(.id):\(.severity):\(.blocking):\(.line)") | join("|")' <<<"$RP_OUT")" \
        "review-post threads: severity, blocking (marker or legacy first line) and line"
    assert_equals '100|1|dev:why?|true|false' \
        "$(jq -r '"\(.[0].rootId)|\(.[0].replies | length)|\(.[0].replies[0].author):\(.[0].replies[0].body)|\(
            .[1].repliesTruncated)|\(.[0].repliesTruncated)"' <<<"$RP_OUT")" \
        "review-post threads: root id, replies and truncation flag"
    rm -rf "$d"
}

test_rp_threads_cuts_bodies_and_fails_on_github_error() {
    local d d2 long
    d=$(_rp_setup)
    long=$(printf 'x%.0s' {1..2500})
    _rp_add "$d" "$(_rp_threads_page "[$(_rp_full_thread A false false LINE 1 "$(jq -cn --arg b "$long$_RP_MARKER" \
        '[{id: 1, mine: true, body: $b, author: "me"}, {id: 2, mine: false, body: $b, author: "dev"}]')")]")"
    _rp_threads_run "$d"
    assert_equals '2000|1000' "$(jq -r '"\(.[0].body | length)|\(.[0].replies[0].body | length)"' <<<"$RP_OUT")" \
        "review-post threads: body cut to 2000, replies to 1000"
    d2=$(_rp_setup)
    _rp_add "$d2" "$(_rp_error FORBIDDEN 'no access')"
    _rp_threads_run "$d2"
    assert_equals '2|github|threads|no access' "$RP_RC|$(jq -r '"\(.error)|\(.stage)|\(.message)"' <<<"$RP_OUT")" \
        "review-post threads: a GitHub error exits 2 with the message"
    rm -rf "$d" "$d2"
}

# _rp_unblock_thread <id> <reply-mine> <reply-body>: a blocking suite thread with one reply.
_rp_unblock_thread() {
    local root="**Important**"$'\n\n'"x"$'\n\n''<!-- code-review-suite:blocking -->'$'\n\n'"$_RP_MARKER"
    _rp_full_thread "$1" false false LINE 1 "$(jq -cn --arg r "$root" --argjson mine "$2" --arg u "$3" \
        '[{id: 1, mine: true, body: $r, author: "me"}, {id: 2, mine: $mine, body: $u, author: "x"}]')"
}

test_rp_threads_unblocked_reply() {
    local d tail note
    d=$(_rp_setup)
    tail=$'\n\n''<!-- code-review-suite:unblocked -->'$'\n\n'"$_RP_MARKER"
    note='Fixed at `abc1234`; this comment no longer blocks.'
    _rp_add "$d" "$(_rp_threads_page "[
        $(_rp_unblock_thread A true "$note$tail"),
        $(_rp_unblock_thread B false "$note$tail"),
        $(_rp_unblock_thread C true "Still present at \`abc1234\`."$'\n\n'"quoted: $note$tail"),
        $(_rp_unblock_thread D true \
            "The blocking part of this comment is fixed at \`abc1234\`; the rest stays open and does not block.$tail"),
        $(_rp_unblock_thread E true "$note"$'\n\n''<!-- code-review-suite:unblocked -->')
        ]")"
    _rp_threads_run "$d"
    assert_equals 'A:true:true|B:true:false|C:true:false|D:true:true|E:true:false' \
        "$(jq -r 'map("\(.id):\(.blocking):\(.unblocked)") | join("|")' <<<"$RP_OUT")" \
        "review-post threads: only the viewer's exact unblock note sets unblocked; blocking stays as posted"
    rm -rf "$d"
}
