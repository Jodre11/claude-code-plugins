#!/usr/bin/env bash
# Tests for the deterministic diff helper bin/review-diff (`prepare`) and its wiring into the three pipeline
# consumers.
#
# The helper makes two things non-negotiable. The two-arg-vs-three-dot syntax: an orchestrator hand-running two-arg
# `git diff $BASE $HEAD` against an un-rebased branch measures the stale base's newer commits as spurious deletions
# (finance-erp PR #593: 11 files/157 deletions measured vs GitHub's true 4 files/0 deletions). And the `Changed
# lines:` block, which review-core posts against: these tests pin the walk's output for every diff shape git emits.

_rd_cr_dir() {
    echo "$REPO_ROOT/plugins/code-review-suite"
}

_rd_helper() {
    echo "$REPO_ROOT/plugins/code-review-suite/bin/review-diff"
}

# _rd_seq <n>: print l1..l<n>, one per line.
_rd_seq() {
    local i
    for ((i = 1; i <= $1; i++)); do
        printf 'l%d\n' "$i"
    done
}

_rd_init() {
    git init -q -b main "$1"
    git -C "$1" config user.email "t@example.com"
    git -C "$1" config user.name "T"
}

# Build a fixture where 'feature' was cut from an older 'main' and 'main' then
# advanced independently — the exact divergence that makes two-arg vs three-dot
# diverge. Echoes: "<repoDir> <featureSha> <emptyTreeSha>". Caller rm -rf's repo.
_rd_make_divergent_fixture() {
    local work
    work=$(mktemp -d)
    _rd_init "$work"
    printf 'a\n' > "$work/f.txt"
    git -C "$work" add f.txt
    git -C "$work" commit -qm base0
    git -C "$work" checkout -q -b feature
    printf 'a\nb\n' > "$work/f.txt"
    git -C "$work" add f.txt
    git -C "$work" commit -qm feat
    # main advances with a file 'feature' never saw.
    git -C "$work" checkout -q main
    printf 'x\ny\nz\nw\n' > "$work/other.txt"
    git -C "$work" add other.txt
    git -C "$work" commit -qm advance-main
    printf '%s %s %s\n' \
        "$work" \
        "$(git -C "$work" rev-parse feature)" \
        "$(git -C "$work" hash-object -t tree /dev/null)"
}

# Build the walk fixture: one 'feature' commit on 'main' that holds every diff shape the walk settles. Echoes
# "<repoDir> <featureSha>". Caller rm -rf's repo.
_rd_make_walk_fixture() {
    local work
    work=$(mktemp -d)
    _rd_init "$work"
    _rd_seq 20 > "$work/ranges.txt"
    printf 'a\n' > "$work/one.txt"
    _rd_seq 10 > "$work/mid.txt"
    _rd_seq 10 > "$work/top.txt"
    _rd_seq 10 > "$work/eof.txt"
    printf 'a\nb\nc\n' > "$work/emptied.txt"
    _rd_seq 10 > "$work/mixed.txt"
    _rd_seq 10 > "$work/old-name.txt"
    printf '#!/bin/sh\n' > "$work/mode.sh"
    _rd_seq 5 > "$work/gone.txt"
    printf 'x\000y' > "$work/gone.bin"
    printf 'x\000y' > "$work/mod.bin"
    printf 'a\nb' > "$work/nonl.txt"
    git -C "$work" add -A
    git -C "$work" commit -qm base
    git -C "$work" checkout -q -b feature

    # Added runs of 1 (A), 2 (B, C) and 4 (D-G).
    printf 'l1\nl2\nA\nl3\nl4\nl5\nl6\nl7\nl8\nB\nC\nl9\nl10\nl11\nl12\nl13\nl14\nl15\nD\nE\nF\nG\n' \
        > "$work/ranges.txt"
    printf 'l16\nl17\nl18\nl19\nl20\n' >> "$work/ranges.txt"
    # A one-line file changed: both hunk counts omitted (`@@ -1 +1 @@`).
    printf 'b\n' > "$work/one.txt"
    printf 'l1\nl2\nl3\nl4\nl6\nl7\nl8\nl9\nl10\n' > "$work/mid.txt"
    printf 'l2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n' > "$work/top.txt"
    _rd_seq 9 > "$work/eof.txt"
    : > "$work/emptied.txt"
    printf 'l1\nl2\nl3\nl4\nX\nY\nZ\nl6\nl7\nl8\nl9\nl10\n' > "$work/mixed.txt"
    git -C "$work" mv old-name.txt new-name.txt
    chmod +x "$work/mode.sh"
    git -C "$work" rm -q gone.txt gone.bin
    printf 'x\000z' > "$work/mod.bin"
    printf 'p\000q' > "$work/new.bin"
    printf 'a\nb\nc' > "$work/nonl.txt"
    mkdir -p "$work/dir"
    printf 'one\ntwo\n' > "$work/dir/my file.py"
    printf 'x\n' > "$work/café.txt"
    git -C "$work" add -A
    git -C "$work" commit -qm feature
    printf '%s %s\n' "$work" "$(git -C "$work" rev-parse HEAD)"
}

# The block the walk fixture must produce, in git's path order.
_rd_walk_expected() {
    printf '%s\n' \
        'Changed lines:' \
        'café.txt: 1' \
        'dir/my file.py: 1, 2' \
        'emptied.txt: (empty — rename only)' \
        'eof.txt: near 9' \
        'gone.bin (deleted): near 1' \
        'gone.txt (deleted): near 1' \
        'mid.txt: near 5' \
        'mixed.txt: near 5, 5-7' \
        'mod.bin: (empty — rename only)' \
        'mode.sh: (empty — rename only)' \
        'new-name.txt: (empty — rename only)' \
        'new.bin: (empty — rename only)' \
        'nonl.txt: near 2, 2, 3' \
        'one.txt: near 1, 1' \
        'ranges.txt: 3, 10, 11, 19-22' \
        'top.txt: near 1' \
        ''
}

test_review_diff_helper_present_and_executable() {
    local helper
    helper="$(_rd_helper)"
    if [[ -x "$helper" ]]; then
        pass "review-diff: helper present and executable"
    else
        fail "review-diff: helper present and executable" "missing or not +x: $helper"
    fi
}

test_review_diff_three_dot_ignores_stale_base_commits() {
    # The core regression: three-dot must report ONLY the feature branch's own
    # change (f.txt), never main's independently-added other.txt as a deletion.
    local work feat empty out files dels
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    "$(_rd_helper)" prepare "$work" main "$feat" false "" "$out" >/dev/null

    files=$(tr '\n' ',' < "$out/changed-files.txt")
    assert_equals "f.txt," "$files" \
        "review-diff: three-dot changed-files is exactly f.txt (not other.txt)"

    # No deletion lines at all — a two-arg diff would show other.txt's 4 lines
    # as deletions.
    dels=$(grep -c '^-[^-]' "$out/review-diff.patch" || true)
    assert_equals "0" "$dels" \
        "review-diff: three-dot patch has zero spurious deletions"

    rm -rf "$work" "$out"
}

test_review_diff_two_arg_contrast_confirms_fixture() {
    # Sanity check on the fixture itself: a two-arg diff against the tip of main
    # DOES surface other.txt as a deletion. This proves the fixture reproduces
    # the #593 hazard, so the three-dot test above is meaningfully protective.
    local work feat empty dels
    read -r work feat empty < <(_rd_make_divergent_fixture)

    dels=$(git -C "$work" diff main "$feat" | grep -c '^-[^-]' || true)
    if [[ "$dels" -ge 1 ]]; then
        pass "review-diff: fixture confirmed — two-arg diff shows spurious deletions"
    else
        fail "review-diff: fixture confirmed — two-arg diff shows spurious deletions" \
            "expected >=1 deletion under two-arg, got $dels (fixture not divergent?)"
    fi

    rm -rf "$work"
}

test_review_diff_empty_tree_mode_uses_two_arg() {
    # Empty-tree mode is the ONE legitimate two-arg case: the empty tree has no
    # history for a merge base. The helper must accept it and emit the whole
    # feature tree as additions.
    local work feat empty out files
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    "$(_rd_helper)" prepare "$work" "$empty" "$feat" true "" "$out" >/dev/null

    # other.txt was added on main *after* feature diverged, so it is not in the
    # feature tree — only f.txt is.
    files=$(sort < "$out/changed-files.txt" | tr '\n' ',')
    assert_equals "f.txt," "$files" \
        "review-diff: empty-tree two-arg emits full feature tree (f.txt)"
    assert_equals "$(printf 'Changed lines:\nf.txt: 1, 2')" "$(cat "$out/changed-lines.txt")" \
        "review-diff: empty-tree block lists every line of the new file"

    rm -rf "$work" "$out"
}

test_review_diff_path_scope_restricts_output() {
    local work feat empty out files stdout
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    # Scope to a path that the feature diff does not touch -> empty result.
    stdout=$("$(_rd_helper)" prepare "$work" main "$feat" false "does-not-exist" "$out")
    files=$(tr -d '\n' < "$out/changed-files.txt")
    assert_equals "" "$files" \
        "review-diff: path scope with no matches yields empty changed-files"
    assert_equals "file_count=0" "$stdout" "review-diff: path scope with no matches prints file_count=0"
    rm -rf "$work" "$out"

    read -r work feat < <(_rd_make_walk_fixture)
    out=$(mktemp -d)
    "$(_rd_helper)" prepare "$work" main "$feat" false "dir" "$out" >/dev/null
    assert_equals "$(printf 'Changed lines:\ndir/my file.py: 1, 2')" "$(cat "$out/changed-lines.txt")" \
        "review-diff: path scope restricts the block to the scoped files"
    rm -rf "$work" "$out"
}

test_review_diff_walk_settles_every_diff_shape() {
    # Ranges of 1, 2 and 3+; omitted hunk counts; deletions mid-file, at the top (near 1) and at end of file
    # (near N-1); a file emptied but kept; a mixed hunk; a pure rename; a mode-only change; deleted text and binary
    # files; added and modified binaries; no newline at end of file; a path with a space; a non-ASCII path.
    local work feat out stdout expected actual tail
    read -r work feat < <(_rd_make_walk_fixture)
    out=$(mktemp -d)

    stdout=$("$(_rd_helper)" prepare "$work" main "$feat" false "" "$out")
    assert_equals "file_count=16" "$stdout" "review-diff walk: stdout is exactly file_count=<n>"

    expected=$(_rd_walk_expected)
    actual=$(cat "$out/changed-lines.txt")
    if [[ "$expected" == "$actual" ]]; then
        pass "review-diff walk: the block matches the hand-derived expectation"
    else
        fail "review-diff walk: the block matches the hand-derived expectation" \
            "$(diff <(printf '%s\n' "$expected") <(printf '%s\n' "$actual") || true)"
    fi

    tail=$(tail -c 2 "$out/changed-lines.txt" | od -An -tx1 | tr -d ' \n')
    assert_equals "0a0a" "$tail" "review-diff walk: the block ends with a blank line"

    assert_equals "16" "$(wc -l < "$out/changed-files.txt" | tr -d ' ')" \
        "review-diff walk: changed-files.txt names every file, renames and binaries included"
    if ls -A "$out" | grep -q '^\.'; then
        fail "review-diff walk: no temporary file is left behind" "$(ls -A "$out")"
    else
        pass "review-diff walk: no temporary file is left behind"
    fi

    rm -rf "$work" "$out"
}

test_review_diff_pins_git_output_against_user_config() {
    # color.ui, diff.noprefix, diff.renames and diff.external would each change the patch the walk reads; the pinned
    # options must give the same block as an unconfigured repo.
    local work feat out ext expected setting key value actual
    read -r work feat < <(_rd_make_walk_fixture)
    out=$(mktemp -d)
    ext="$out/ext-diff.sh"
    printf '#!/bin/sh\necho EXTERNAL\n' > "$ext"
    chmod +x "$ext"
    expected=$(_rd_walk_expected)

    for setting in "color.ui=always" "diff.noprefix=true" "diff.renames=false" "diff.external=$ext"; do
        key="${setting%%=*}"
        value="${setting#*=}"
        git -C "$work" config "$key" "$value"
        "$(_rd_helper)" prepare "$work" main "$feat" false "" "$out/run" >/dev/null
        actual=$(cat "$out/run/changed-lines.txt")
        assert_equals "$expected" "$actual" "review-diff pins: $key=${value##*/} gives the unpinned block"
        git -C "$work" config --unset "$key"
    done

    rm -rf "$work" "$out"
}

test_review_diff_refuses_quoted_path() {
    local work out rc err head
    work=$(mktemp -d)
    out=$(mktemp -d)
    _rd_init "$work"
    printf 'a\n' > "$work/a.txt"
    git -C "$work" add -A
    git -C "$work" commit -qm base
    git -C "$work" checkout -q -b feature
    printf 'b\n' > "$work/q\"x.txt"
    git -C "$work" add -A
    git -C "$work" commit -qm quoted
    head=$(git -C "$work" rev-parse HEAD)

    set +e
    err=$("$(_rd_helper)" prepare "$work" main "$head" false "" "$out" 2>&1 >/dev/null)
    rc=$?
    set -e
    assert_equals "1" "$rc" "review-diff: a path git C-quotes exits 1"
    assert_matches "unsupported path" "$err" "review-diff: the refusal says unsupported path"
    if [[ -z "$(ls -A "$out")" ]]; then
        pass "review-diff: a refused path writes nothing"
    else
        fail "review-diff: a refused path writes nothing" "$(ls -A "$out")"
    fi

    rm -rf "$work" "$out"
}

test_review_diff_empty_diff_prints_zero() {
    local work feat empty out stdout rc
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    set +e
    stdout=$("$(_rd_helper)" prepare "$work" main "$(git -C "$work" rev-parse main)" false "" "$out")
    rc=$?
    set -e
    assert_equals "0" "$rc" "review-diff: an empty diff exits 0"
    assert_equals "file_count=0" "$stdout" "review-diff: an empty diff prints file_count=0"
    assert_equals "Changed lines:" "$(cat "$out/changed-lines.txt")" "review-diff: an empty diff's block has no files"

    rm -rf "$work" "$out"
}

test_review_diff_failure_leaves_no_stale_artifact() {
    local work feat empty out rc f left
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    "$(_rd_helper)" prepare "$work" main "$feat" false "" "$out" >/dev/null
    set +e
    "$(_rd_helper)" prepare "$work" main "not-a-sha" false "" "$out" >/dev/null 2>&1
    rc=$?
    set -e
    assert_equals "1" "$rc" "review-diff: a failing run after a good one exits 1"
    left=""
    for f in review-diff.patch changed-files.txt changed-lines.txt; do
        [[ -e "$out/$f" ]] && left="$left $f"
    done
    assert_equals "" "$left" "review-diff: a failing run removes the earlier run's artifacts"

    rm -rf "$work" "$out"
}

# --- The re-review delta (seventh argument) -------------------------------------------------------------------------

# Build the delta fixture: 'main' holds f.txt (l1..l20); 'feature' commits LAST (f.txt lines 3 and 5 changed, g.txt
# added), then HEAD (line 5 changed again, line 15 changed, line 10 deleted). Echoes "<repoDir> <lastSha> <headSha>".
_rd_make_delta_fixture() {
    local work
    work=$(mktemp -d)
    _rd_init "$work"
    _rd_seq 20 > "$work/f.txt"
    git -C "$work" add f.txt
    git -C "$work" commit -qm base
    git -C "$work" checkout -q -b feature
    sed -i.bak -e 's/^l3$/L3/' -e 's/^l5$/L5/' "$work/f.txt"
    rm -f "$work/f.txt.bak"
    printf 'g\n' > "$work/g.txt"
    git -C "$work" add f.txt g.txt
    git -C "$work" commit -qm last
    local last
    last=$(git -C "$work" rev-parse HEAD)
    sed -i.bak -e 's/^L5$/LL5/' -e 's/^l15$/L15/' -e '/^l10$/d' "$work/f.txt"
    rm -f "$work/f.txt.bak"
    git -C "$work" add f.txt
    git -C "$work" commit -qm head
    printf '%s %s %s\n' "$work" "$last" "$(git -C "$work" rev-parse HEAD)"
}

test_review_diff_delta_linear_fixup() {
    local work last head out stdout
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    stdout=$("$(_rd_helper)" prepare "$work" main "$head" false "" "$out" "$last")
    assert_equals $'file_count=2\ndelta_count=1' "$stdout" "review-diff delta: prints file_count then delta_count"
    assert_equals $'Changed lines:\nf.txt: near 3, 3, near 5, 5, near 10, near 14, 14\ng.txt: 1' \
        "$(cat "$out/changed-lines.txt")" \
        "review-diff delta: the pull request block is unchanged by the seventh argument"
    assert_equals $'Changed lines:\nf.txt: near 5, 5, near 10, near 14, 14' "$(cat "$out/delta-lines.txt")" \
        "review-diff delta: only lines changed since the last review, g.txt omitted"
    rm -rf "$work" "$out"
}

test_review_diff_delta_rebase_excludes_base_lines() {
    local work last head out
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    git -C "$work" checkout -q main
    printf 'other\n' > "$work/other.txt"
    sed -i.bak -e 's/^l19$/B19/' "$work/f.txt"
    rm -f "$work/f.txt.bak"
    git -C "$work" add f.txt other.txt
    git -C "$work" commit -qm advance
    git -C "$work" checkout -q feature
    git -C "$work" rebase -q main
    head=$(git -C "$work" rev-parse HEAD)
    "$(_rd_helper)" prepare "$work" main "$head" false "" "$out" "$last" >/dev/null
    assert_equals $'Changed lines:\nf.txt: near 5, 5, near 10, near 14, 14' "$(cat "$out/delta-lines.txt")" \
        "review-diff delta: a rebase's base-only lines (f.txt:18, other.txt) stay out of the delta"
    rm -rf "$work" "$out"
}

test_review_diff_delta_merge_from_base() {
    local work last head out base
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    git -C "$work" checkout -q main
    printf 'other\n' > "$work/other.txt"
    git -C "$work" add other.txt
    git -C "$work" commit -qm advance
    base=$(git -C "$work" rev-parse main)
    git -C "$work" checkout -q feature
    git -C "$work" merge -q --no-edit main
    head=$(git -C "$work" rev-parse HEAD)
    "$(_rd_helper)" prepare "$work" "$base" "$head" false "" "$out" "$last" >/dev/null
    assert_equals $'Changed lines:\nf.txt: near 5, 5, near 10, near 14, 14' "$(cat "$out/delta-lines.txt")" \
        "review-diff delta: a merge from the base adds nothing to the delta"
    rm -rf "$work" "$out"
}

test_review_diff_delta_same_head_is_empty() {
    local work last head out stdout
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    stdout=$("$(_rd_helper)" prepare "$work" main "$head" false "" "$out" "$head")
    assert_equals $'file_count=2\ndelta_count=0' "$stdout" \
        "review-diff delta: re-run on the same head → delta_count=0"
    assert_equals 'Changed lines:' "$(cat "$out/delta-lines.txt")" "review-diff delta: same head → an empty block"
    rm -rf "$work" "$out"
}

test_review_diff_delta_unavailable() {
    local work last head out stdout rc
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    set +e
    stdout=$("$(_rd_helper)" prepare "$work" main "$head" false "" "$out" "cccccccccccccccccccccccccccccccccccccccc")
    rc=$?
    set -e
    assert_equals '0' "$rc" "review-diff delta: an unknown last-review commit still exits 0"
    assert_equals $'file_count=2\ndelta_count=unavailable' "$stdout" "review-diff delta: unknown commit → unavailable"
    [[ -e "$out/delta-lines.txt" ]] && fail "review-diff delta: unavailable writes no block" "delta-lines.txt exists" \
        || pass "review-diff delta: unavailable writes no block"
    rm -rf "$work" "$out"
}

test_review_diff_delta_stale_block_removed() {
    local work last head out stdout
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    "$(_rd_helper)" prepare "$work" main "$head" false "" "$out" "$last" >/dev/null
    stdout=$("$(_rd_helper)" prepare "$work" main "$head" false "" "$out")
    assert_equals 'file_count=2' "$stdout" "review-diff delta: no seventh argument → one line, as before"
    [[ -e "$out/delta-lines.txt" ]] && fail "review-diff delta: a first review removes a stale block" "still there" \
        || pass "review-diff delta: a first review removes a stale block"
    rm -rf "$work" "$out"
}

test_review_diff_delta_rejects_bad_sha() {
    local work last head out rc
    read -r work last head < <(_rd_make_delta_fixture)
    out=$(mktemp -d)
    set +e
    "$(_rd_helper)" prepare "$work" main "$head" false "" "$out" "HEAD~1" >/dev/null 2>&1
    rc=$?
    set -e
    assert_equals '1' "$rc" "review-diff delta: a last-review value that is not 40-hex is refused"
    rm -rf "$work" "$out"
}

test_review_diff_rejects_emit() {
    local work feat empty out rc
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    set +e
    "$(_rd_helper)" emit "$work" main "$feat" false "" "$out" >/dev/null 2>&1
    rc=$?
    set -e
    assert_equals "1" "$rc" "review-diff: the retired emit subcommand exits 1"

    rm -rf "$work" "$out"
}

test_review_diff_rejects_bad_empty_tree_mode() {
    local work feat empty out rc
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    set +e
    "$(_rd_helper)" prepare "$work" main "$feat" maybe "" "$out" >/dev/null 2>&1
    rc=$?
    set -e
    if [[ $rc -ne 0 ]]; then
        pass "review-diff: rejects emptyTreeMode other than true/false"
    else
        fail "review-diff: rejects emptyTreeMode other than true/false" "exit 0"
    fi

    rm -rf "$work" "$out"
}

test_review_diff_rejects_bad_head_sha() {
    local work feat empty out rc
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    set +e
    "$(_rd_helper)" prepare "$work" main "not-a-sha" false "" "$out" >/dev/null 2>&1
    rc=$?
    set -e
    if [[ $rc -ne 0 ]]; then
        pass "review-diff: rejects non-40-hex head SHA"
    else
        fail "review-diff: rejects non-40-hex head SHA" "exit 0"
    fi

    rm -rf "$work" "$out"
}

test_review_diff_rejects_path_scope_traversal() {
    local work feat empty out rc
    read -r work feat empty < <(_rd_make_divergent_fixture)
    out=$(mktemp -d)

    set +e
    "$(_rd_helper)" prepare "$work" main "$feat" false "../etc" "$out" >/dev/null 2>&1
    rc=$?
    set -e
    if [[ $rc -ne 0 ]]; then
        pass "review-diff: rejects path scope containing .."
    else
        fail "review-diff: rejects path scope containing .." "exit 0"
    fi

    rm -rf "$work" "$out"
}

test_review_diff_block_round_trips_through_parse_changed_lines() {
    # The postable set parseChangedLines reads from prepare's block equals the fixture's added lines plus its near
    # anchors, per file; a deleted file has no postable line.
    local work feat out block actual expected
    read -r work feat < <(_rd_make_walk_fixture)
    out=$(mktemp -d)
    "$(_rd_helper)" prepare "$work" main "$feat" false "" "$out" >/dev/null
    block=$(cat "$out/changed-lines.txt")

    actual=$(TC_CALL=parseChangedLines TC_INPUT="$(jq -cn --arg b "$block" '[$b]')" \
        WF="$(_rd_cr_dir)/workflows/review-core.js" node "$REPO_ROOT/tests/lib/_tc_runner.js" | jq -cS '.result')
    expected=$(jq -cnS '{
        "café.txt": [1], "dir/my file.py": [1, 2], "eof.txt": [9], "gone.bin": [], "gone.txt": [], "mid.txt": [5],
        "mixed.txt": [5, 6, 7], "nonl.txt": [2, 3], "one.txt": [1], "ranges.txt": [3, 10, 11, 19, 20, 21, 22],
        "top.txt": [1]
    }')
    assert_equals "$expected" "$actual" "review-diff: the block round-trips through parseChangedLines"

    rm -rf "$work" "$out"
}

test_review_diff_wired_into_all_three_consumers() {
    # The deterministic helper call must replace the hand-run git diff in all
    # three pipeline copies (canonical + two inlined). Byte-identity is enforced
    # by the render check; this is belt-and-braces against a unanimous revert.
    local cr
    cr=$(_rd_cr_dir)
    local expected='review-diff prepare "$REPO_DIR" "$BASE" "$HEAD_SHA" "$EMPTY_TREE_MODE" "$PATH_SCOPE" "$RESOLVED_TEMP_DIR"'
    local missing=()
    local f
    for f in \
        "includes/review-pipeline.md" \
        "skills/review-gh-pr/SKILL.md" \
        "commands/pre-review.md"; do
        if ! grep -qF "$expected" "$cr/$f" 2>/dev/null; then
            missing+=("$f")
        fi
    done
    if [[ ${#missing[@]} -eq 0 ]]; then
        pass "review-diff: helper invocation present in all three consumers"
    else
        fail "review-diff: helper invocation present in all three consumers" \
            "missing helper call in: ${missing[*]}"
    fi
}

test_review_diff_oracle_assertion_in_canonical() {
    # The Step 2.45 GitHub cross-check must exist in the canonical (byte-identity
    # then propagates it to the two inlined copies). Assert the halt message and
    # the oracle query are present so a future edit cannot silently gut the backstop.
    local cr canonical
    cr=$(_rd_cr_dir)
    canonical="$cr/includes/review-pipeline.md"
    if [[ ! -f "$canonical" ]]; then
        fail "review-diff: oracle assertion in canonical" "review-pipeline.md not found"
        return
    fi

    if grep -qF 'Step 2.45 halt: measured diff' "$canonical"; then
        pass "review-diff: canonical carries the Step 2.45 mismatch-halt message"
    else
        fail "review-diff: canonical carries the Step 2.45 mismatch-halt message" \
            "the deterministic backstop halt ('Step 2.45 halt: measured diff ...') is missing — a wrong base pin would ship an incorrect review with no guard"
    fi

    if grep -qF 'gh pr view "$ARGUMENTS" --repo "$OWNER_REPO" --json changedFiles' "$canonical"; then
        pass "review-diff: canonical reads GitHub changedFiles as the oracle"
    else
        fail "review-diff: canonical reads GitHub changedFiles as the oracle" \
            "Step 2.45 must query 'gh pr view ... --json changedFiles' — GitHub's merge-base count is the authoritative oracle for the cross-check"
    fi
}
