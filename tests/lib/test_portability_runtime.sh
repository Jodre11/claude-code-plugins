#!/usr/bin/env bash
# Tests for the portability runtime: the session temp dir the helpers create and
# refuse (review-diff, review-worktree), and the plugin SHA durable-log-write works
# out from its own location.

_pr_cr_dir() { echo "$REPO_ROOT/plugins/code-review-suite"; }

# _pr_repo: a one-commit git repo; echoes its path and HEAD SHA.
_pr_repo() {
    local work
    work=$(mktemp -d)
    git init -q -b main "$work"
    git -C "$work" config user.email "t@example.com"
    git -C "$work" config user.name "T"
    printf 'a\n' > "$work/f.txt"
    git -C "$work" add f.txt
    git -C "$work" commit -qm base
    printf '%s %s\n' "$work" "$(git -C "$work" rev-parse HEAD)"
}

test_review_diff_creates_missing_temp_dir_0700() {
    local work head parent out mode
    read -r work head < <(_pr_repo)
    parent=$(mktemp -d)
    out="$parent/claude-test-session"
    "$(_pr_cr_dir)/bin/review-diff" prepare "$work" main "$head" false "" "$out/" >/dev/null
    mode=$(ls -ld "$out" | cut -c1-10)
    assert_equals "drwx------" "$mode" "review-diff: a missing temp dir is created with mode 0700"
    rm -rf "$work" "$parent"
}

test_review_diff_refuses_symlinked_temp_dir() {
    local work head parent rc err
    read -r work head < <(_pr_repo)
    parent=$(mktemp -d)
    mkdir "$parent/real"
    ln -s "$parent/real" "$parent/link"
    set +e
    err=$("$(_pr_cr_dir)/bin/review-diff" prepare "$work" main "$head" false "" "$parent/link/" 2>&1 >/dev/null)
    rc=$?
    set -e
    assert_equals "1" "$rc" "review-diff: a symlinked temp dir exits 1"
    assert_matches "symlink" "$err" "review-diff: the refusal names the symlink"
    if [[ -z "$(ls -A "$parent/real")" ]]; then
        pass "review-diff: nothing is written through the symlink"
    else
        fail "review-diff: nothing is written through the symlink" "files appeared in the link target"
    fi
    rm -rf "$work" "$parent"
}

test_review_worktree_refuses_symlinked_temp_root() {
    local work head parent rc err
    read -r work head < <(_pr_repo)
    parent=$(mktemp -d)
    mkdir "$parent/real"
    ln -s "$parent/real" "$parent/link"
    set +e
    err=$("$(_pr_cr_dir)/bin/review-worktree" add "$work" main "$head" "$parent/link/" 2>&1 >/dev/null)
    rc=$?
    set -e
    assert_equals "1" "$rc" "review-worktree: a symlinked temp root exits 1"
    assert_matches "symlink" "$err" "review-worktree: the refusal names the symlink"
    rm -rf "$work" "$parent"
}

# _pr_dlw_sha <pluginRoot>: the plugin_sha durable-log-write stamps when run as if installed at <pluginRoot>.
_pr_dlw_sha() {
    local out payload
    out=$(mktemp -d)
    payload="$out/payload.json"
    printf '%s' '{"bodyText":"x"}' > "$payload"
    DURABLE_LOG_OUT_DIR="$out" DURABLE_LOG_PLUGIN_ROOT="$1" "$(_pr_cr_dir)/bin/durable-log-write" \
        --repo-slug o-r --ident pr-1 --sha 0123456789ab --payload "$payload" --ts 2026-11-29T00:00:00Z >/dev/null
    jq -r 'select(.type == "meta") | .plugin_sha' "$out/o-r/pr-1-0123456789ab.jsonl"
    rm -rf "$out"
}

test_dlw_plugin_sha_from_cache_dir_name() {
    local parent
    parent=$(mktemp -d)
    mkdir "$parent/044099700b03"
    assert_equals "044099700b03" "$(_pr_dlw_sha "$parent/044099700b03")" \
        "durable-log-write: a 12-hex cache directory names the plugin version"
    rm -rf "$parent"
}

test_dlw_plugin_sha_from_this_work_tree() {
    local want
    want=$(git -C "$REPO_ROOT" rev-parse --short=12 HEAD)
    assert_equals "$want" "$(_pr_dlw_sha "$(_pr_cr_dir)")" \
        "durable-log-write: a --plugin-dir work-tree gives this repo's HEAD"
}

test_dlw_plugin_sha_unknown_in_unrelated_repo() {
    local work head
    read -r work head < <(_pr_repo)
    mkdir -p "$work/plugins/cache/code-review-suite/latest"
    assert_equals "unknown" "$(_pr_dlw_sha "$work/plugins/cache/code-review-suite/latest")" \
        "durable-log-write: a git repo that only contains the plugin is not the plugin's version"
    rm -rf "$work"
}

test_hosts_set_review_mode() {
    local cr
    cr=$(_pr_cr_dir)
    assert_matches 'Set `\$REVIEW_MODE = local`' "$(cat "$cr/commands/pre-review.md")" \
        "pre-review sets REVIEW_MODE to local"
    assert_matches '[Ss]et `\$REVIEW_MODE = pr`' "$(cat "$cr/skills/review-gh-pr/SKILL.md")" \
        "review-gh-pr sets REVIEW_MODE to pr"
}

test_owner_repo_slug_is_pr_mode_only() {
    local pipeline
    pipeline=$(cat "$(_pr_cr_dir)/includes/review-pipeline.md")
    assert_matches 'In `pr` mode, derive the GitHub slug ONCE' "$pipeline" \
        "the owner/repo slug is derived only in pr mode"
    assert_matches 'In `local` mode, skip the slug' "$pipeline" \
        "local mode skips the slug, so a repo without a GitHub origin reviews"
}

# Claude Code asks before every `git -C`, so the pipeline runs git bare while the repo is the cwd.
test_git_runs_bare_in_the_current_repo() {
    local pipeline
    pipeline=$(cat "$(_pr_cr_dir)/includes/review-pipeline.md")
    assert_matches 'While `\$REPO_IS_CWD` is `true`, run every `git` command bare' "$pipeline" \
        "git runs bare while the reviewed repo is the current directory"
    assert_not_matches 'the `-C "\$REPO_DIR"` is mandatory' "$pipeline" \
        "the pipeline no longer mandates -C unconditionally"
    assert_matches 'set `\$REPO_IS_CWD = false` and `\$WORKTREE_OWNED = true`' "$pipeline" \
        "moving to the owned worktree switches git to -C"
}
