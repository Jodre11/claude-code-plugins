#!/usr/bin/env bash
# Tests for the ephemeral worktree review isolation feature:
# the repoDir Workflow arg, the bin/review-worktree helper, and the
# Phase -0.5 / Phase 0.55-gating / teardown prose.

_rw_cr_dir() {
    echo "$REPO_ROOT/plugins/code-review-suite"
}

test_review_worktree_repodir_threaded() {
    local cr
    cr=$(_rw_cr_dir)
    local missing=()
    local f
    for f in \
        "includes/review-pipeline.md" \
        "skills/review-gh-pr/SKILL.md" \
        "commands/pre-review.md"; do
        if ! grep -qF 'repoDir: $REPO_DIR' "$cr/$f" 2>/dev/null; then
            missing+=("$f")
        fi
    done
    if [[ ${#missing[@]} -eq 0 ]]; then
        pass "repoDir threaded into workflow() args in all three consumers"
    else
        fail "repoDir threaded into workflow() args in all three consumers" \
            "missing 'repoDir: \$REPO_DIR' in: ${missing[*]}"
    fi
}

# Build a fixture repo with an 'origin' remote and one commit on 'main'.
# Echoes: "<repoDir> <bareOrigin> <headSha>". Caller rm -rf's both dirs.
_rw_make_fixture() {
    local origin work
    origin=$(mktemp -d)
    work=$(mktemp -d)
    git init -q --bare "$origin"
    git init -q -b main "$work"
    git -C "$work" config user.email "t@example.com"
    git -C "$work" config user.name "T"
    echo "hello" > "$work/file.txt"
    git -C "$work" add file.txt
    git -C "$work" commit -qm "v1"
    git -C "$work" remote add origin "$origin"
    git -C "$work" push -q -u origin main
    printf '%s %s %s\n' "$work" "$origin" "$(git -C "$work" rev-parse HEAD)"
}

test_review_worktree_add_happy_path() {
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree add: happy path" "helper missing or not executable"
        return
    fi
    local root fixture work origin sha wt_path actual
    root=$(mktemp -d)
    read -r work origin sha < <(_rw_make_fixture)

    wt_path=$(CLAUDE_TEMP_DIR="$root" "$helper" add "$work" main "$sha")
    if [[ -d "$wt_path" ]]; then
        pass "review-worktree add: prints an existing worktree path"
    else
        fail "review-worktree add: prints an existing worktree path" "path: $wt_path"
    fi

    actual=$(git -C "$wt_path" rev-parse HEAD 2>/dev/null)
    assert_equals "$sha" "$actual" "review-worktree add: worktree HEAD is the expected SHA"

    # Detached HEAD -> symbolic-ref fails.
    if git -C "$wt_path" symbolic-ref -q HEAD >/dev/null 2>&1; then
        fail "review-worktree add: worktree is detached" "HEAD is on a branch"
    else
        pass "review-worktree add: worktree is detached"
    fi

    git -C "$work" worktree remove --force "$wt_path" 2>/dev/null || true
    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_add_explicit_root_no_env() {
    # Regression: the 4th positional tempRoot arg must pin the worktree parent
    # even when CLAUDE_TEMP_DIR is unset in the environment (it is present in the
    # session's conversation context but NOT exported to Bash subprocesses, so
    # relying on the env fallback silently lands under $TMPDIR). Callers pass the
    # resolved temp dir explicitly; this proves that path is honoured.
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree add: explicit root arg" "helper missing"
        return
    fi
    local root work origin sha wt_path
    root=$(mktemp -d)
    read -r work origin sha < <(_rw_make_fixture)

    # No CLAUDE_TEMP_DIR in env; pass root as the 4th positional instead.
    wt_path=$(env -u CLAUDE_TEMP_DIR "$helper" add "$work" main "$sha" "$root")

    case "$wt_path" in
        "$root/review-worktrees/"*)
            pass "review-worktree add: explicit root arg pins worktree parent" ;;
        *)
            fail "review-worktree add: explicit root arg pins worktree parent" \
                "expected under $root/review-worktrees/, got: $wt_path" ;;
    esac

    if [[ -d "$wt_path" ]]; then
        pass "review-worktree add: explicit-root worktree exists"
    else
        fail "review-worktree add: explicit-root worktree exists" "path: $wt_path"
    fi

    git -C "$work" worktree remove --force "$wt_path" 2>/dev/null || true
    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_add_trailing_slash_root() {
    # The pipeline passes the session temp dir with a trailing slash. The printed path
    # becomes $REPO_DIR, which review-core matches against native's text, so it must not
    # carry a `//`.
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    local root work origin sha wt_path
    root=$(mktemp -d)
    read -r work origin sha < <(_rw_make_fixture)

    wt_path=$(env -u CLAUDE_TEMP_DIR "$helper" add "$work" main "$sha" "$root/")

    case "$wt_path" in
        *//*)
            fail "review-worktree add: trailing-slash root gives no //" "got: $wt_path" ;;
        "$root/review-worktrees/"*)
            pass "review-worktree add: trailing-slash root gives no //" ;;
        *)
            fail "review-worktree add: trailing-slash root gives no //" "expected under $root/review-worktrees/, got: $wt_path" ;;
    esac

    git -C "$work" worktree remove --force "$wt_path" 2>/dev/null || true
    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_add_sha_mismatch_halts() {
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree add: SHA mismatch halts" "helper missing"
        return
    fi
    local root work origin sha wrong out rc before after
    root=$(mktemp -d)
    read -r work origin sha < <(_rw_make_fixture)
    wrong="0000000000000000000000000000000000000000"

    before=$(find "$root" -maxdepth 1 -type d -name 'wt-*' 2>/dev/null | wc -l | tr -d ' ')
    set +e
    out=$(CLAUDE_TEMP_DIR="$root" "$helper" add "$work" main "$wrong" 2>&1)
    rc=$?
    set -e
    after=$(find "$root" -maxdepth 1 -type d -name 'wt-*' 2>/dev/null | wc -l | tr -d ' ')

    if [[ $rc -ne 0 ]]; then
        pass "review-worktree add: SHA mismatch exits non-zero"
    else
        fail "review-worktree add: SHA mismatch exits non-zero" "exit 0, stdout: $out"
    fi
    assert_equals "$before" "$after" "review-worktree add: SHA mismatch creates no worktree"

    rm -rf "$root" "$work" "$origin"
}

# A fork author names the head branch; without the guard, git fetch reads this one as an option and
# runs the command, which against a local origin creates the marker.
test_review_worktree_add_rejects_option_branch() {
    local helper root work origin sha marker rc
    helper="$(_rw_cr_dir)/bin/review-worktree"
    root=$(mktemp -d)
    marker="$root/ran"
    read -r work origin sha < <(_rw_make_fixture)

    rc=0
    CLAUDE_TEMP_DIR="$root" "$helper" add "$work" "--upload-pack=touch $marker;git-upload-pack" "$sha" \
        >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "review-worktree add: an option-shaped branch exits 1"
    if [[ -e "$marker" ]]; then
        fail "review-worktree add: an option-shaped branch runs nothing" "marker created"
    else
        pass "review-worktree add: an option-shaped branch runs nothing"
    fi
    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_fetch_base() {
    local helper work origin sha rc marker root
    helper="$(_rw_cr_dir)/bin/review-worktree"
    root=$(mktemp -d)
    marker="$root/ran"
    read -r work origin sha < <(_rw_make_fixture)

    rc=0
    "$helper" fetch-base "$work" main "$sha" >/dev/null 2>&1 || rc=$?
    assert_equals "0" "$rc" "review-worktree fetch-base: known base exits 0"

    rc=0
    "$helper" fetch-base "$work" main "0000000000000000000000000000000000000000" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "review-worktree fetch-base: unknown base SHA exits 1"

    rc=0
    "$helper" fetch-base "$work" "--upload-pack=touch $marker;git-upload-pack" "$sha" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "review-worktree fetch-base: an option-shaped branch exits 1"
    if [[ -e "$marker" ]]; then
        fail "review-worktree fetch-base: an option-shaped branch runs nothing" "marker created"
    else
        pass "review-worktree fetch-base: an option-shaped branch runs nothing"
    fi

    rc=0
    "$helper" fetch-base "$work" main "$sha" extra >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "review-worktree fetch-base: an extra argument exits 1"
    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_base_fetch_uses_helper() {
    local cr f missing=() bare=()
    cr=$(_rw_cr_dir)
    for f in includes/review-pipeline.md skills/review-gh-pr/SKILL.md commands/pre-review.md; do
        grep -qF 'review-worktree fetch-base "$REPO_DIR" "$BASE_REF" "$EXPECTED_BASE_SHA"' "$cr/$f" \
            || missing+=("$f")
        grep -qF 'fetch origin "$BASE_REF"' "$cr/$f" && bare+=("$f")
    done
    assert_equals "" "${missing[*]}" "base fetch goes through review-worktree fetch-base in all three consumers"
    assert_equals "" "${bare[*]}" "no consumer runs git fetch origin \$BASE_REF itself"
}

test_review_worktree_add_prunes_stale() {
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree add: prunes stale worktrees" "helper missing"
        return
    fi
    local root work origin sha stale wt_path
    root=$(mktemp -d)
    read -r work origin sha < <(_rw_make_fixture)

    # Seed a stale plugin-owned dir aged past a 1-minute threshold.
    mkdir -p "$root/review-worktrees"
    stale="$root/review-worktrees/wt-staleseed000-1"
    mkdir -p "$stale"
    # Set mtime to 10 minutes ago using POSIX touch -t (works on GNU and BSD)
    touch -t "$(date -v-600S +%Y%m%d%H%M.%S 2>/dev/null || date -d '-600 seconds' +%Y%m%d%H%M.%S)" "$stale"

    wt_path=$(CLAUDE_TEMP_DIR="$root" REVIEW_WORKTREE_STALE_MINUTES=1 "$helper" add "$work" main "$sha")

    if [[ -d "$stale" ]]; then
        fail "review-worktree add: prunes stale worktrees" "stale dir survived"
    else
        pass "review-worktree add: prunes stale worktrees"
    fi

    git -C "$work" worktree remove --force "$wt_path" 2>/dev/null || true
    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_remove_idempotent() {
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree remove: idempotent" "helper missing"
        return
    fi
    local root work origin sha wt_path rc1 rc2
    root=$(mktemp -d)
    read -r work origin sha < <(_rw_make_fixture)
    wt_path=$(CLAUDE_TEMP_DIR="$root" "$helper" add "$work" main "$sha")

    set +e
    CLAUDE_TEMP_DIR="$root" "$helper" remove "$wt_path"; rc1=$?
    CLAUDE_TEMP_DIR="$root" "$helper" remove "$wt_path"; rc2=$?
    set -e

    if [[ ! -d "$wt_path" ]]; then
        pass "review-worktree remove: worktree gone after remove"
    else
        fail "review-worktree remove: worktree gone after remove" "still present"
    fi
    assert_equals "0" "$rc1" "review-worktree remove: first remove exits 0"
    assert_equals "0" "$rc2" "review-worktree remove: second remove (already gone) exits 0"

    rm -rf "$root" "$work" "$origin"
}

test_review_worktree_remove_refuses_primary_repo() {
    # Direct regression for the incident: remove must NEVER delete a primary
    # working tree. Calling remove on the fixture's *work* dir (a primary
    # worktree, not a wt-* under review-worktrees) must fail both gates.
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree remove: refuses primary repo" "helper missing"
        return
    fi
    local work origin sha rc
    read -r work origin sha < <(_rw_make_fixture)

    set +e
    "$helper" remove "$work" >/dev/null 2>&1; rc=$?
    set -e

    if [[ $rc -ne 0 ]]; then
        pass "review-worktree remove: refuses primary repo root (non-zero exit)"
    else
        fail "review-worktree remove: refuses primary repo root (non-zero exit)" "exit 0"
    fi
    if [[ -d "$work" ]]; then
        pass "review-worktree remove: primary repo root survives"
    else
        fail "review-worktree remove: primary repo root survives" "work dir deleted"
    fi

    rm -rf "$work" "$origin"
}

test_review_worktree_remove_refuses_arbitrary_dir() {
    # An arbitrary non-worktree directory must survive: it fails the structural
    # gate (not review-worktrees/wt-*) before any rm -rf can fire.
    local helper
    helper="$(_rw_cr_dir)/bin/review-worktree"
    if [[ ! -x "$helper" ]]; then
        fail "review-worktree remove: refuses arbitrary dir" "helper missing"
        return
    fi
    local victim rc
    victim=$(mktemp -d)
    echo "precious" > "$victim/keep.txt"

    set +e
    "$helper" remove "$victim" >/dev/null 2>&1; rc=$?
    set -e

    if [[ $rc -ne 0 ]]; then
        pass "review-worktree remove: refuses arbitrary dir (non-zero exit)"
    else
        fail "review-worktree remove: refuses arbitrary dir (non-zero exit)" "exit 0"
    fi
    if [[ -f "$victim/keep.txt" ]]; then
        pass "review-worktree remove: arbitrary dir survives"
    else
        fail "review-worktree remove: arbitrary dir survives" "dir/contents deleted"
    fi

    rm -rf "$victim"
}

test_review_worktree_callers_pass_temp_root() {
    # All three consumers must pass the 4th positional tempRoot arg to
    # `review-worktree add`, else worktrees land under $TMPDIR (/var/folders)
    # — the silent-landing defect behind the incident.
    local cr
    cr=$(_rw_cr_dir)
    local expected='review-worktree add "$REPO_DIR" "$HEAD_BRANCH" "$EXPECTED_HEAD_SHA" "$RESOLVED_TEMP_DIR"'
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
        pass "review-worktree add: 4-token tempRoot form in all three consumers"
    else
        fail "review-worktree add: 4-token tempRoot form in all three consumers" \
            "missing 4th-arg form in: ${missing[*]}"
    fi
}

test_review_worktree_phase_prose_present_and_synced() {
    local cr
    cr=$(_rw_cr_dir)
    local tokens=(
        '## Phase -0.5: Ephemeral worktree'
        'WORKTREE_OWNED'
        '--no-worktree'
        'Worktree:'
        'review-worktree add'
        'review-worktree remove'
    )
    local files=(
        "includes/review-pipeline.md"
        "skills/review-gh-pr/SKILL.md"
        "commands/pre-review.md"
    )
    local missing=()
    local f t
    for f in "${files[@]}"; do
        for t in "${tokens[@]}"; do
            if ! grep -qF -e "$t" "$cr/$f" 2>/dev/null; then
                missing+=("$f::$t")
            fi
        done
    done
    if [[ ${#missing[@]} -eq 0 ]]; then
        pass "worktree phase prose present in all three consumers"
    else
        fail "worktree phase prose present in all three consumers" "missing: ${missing[*]}"
    fi

    # Gate: Phase 0.55 must run only when the worktree is NOT owned.
    if grep -qF 'WORKTREE_OWNED = false' "$cr/includes/review-pipeline.md" 2>/dev/null; then
        pass "Phase 0.55 gated on \$WORKTREE_OWNED = false"
    else
        fail "Phase 0.55 gated on \$WORKTREE_OWNED = false" "gating clause not found"
    fi
}
