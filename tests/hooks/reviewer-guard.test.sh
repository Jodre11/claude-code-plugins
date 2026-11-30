#!/usr/bin/env bash
# Tests for the plugin-owned plugins/code-review-suite/hooks/reviewer-guard.sh (adapted from the
# claude-settings-template seed copy): reviewer agent types are denied mutating git (deny message pinned), everything else
# gets no decision, and the hook never allows anything (the first-word allow probes). Payloads use the documented
# PreToolUse shape; agent_id marks a subagent call and agent_type names its type.
set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$DIR/../../plugins/code-review-suite/hooks/reviewer-guard.sh"
pass=0; fail=0
ok()  { printf 'PASS: %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'FAIL: %s\n' "$1"; fail=$((fail + 1)); }

# run <cmd> <agent_id> <agent_type>: the hook's stdout. Empty fields are omitted from the payload.
run() {
    jq -nc --arg c "$1" --arg i "$2" --arg a "$3" \
        '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}
            + (if $i != "" then {agent_id: $i} else {} end)
            + (if $a != "" then {agent_type: $a} else {} end)' | "$HOOK" 2>&1
}
# decision <hook-stdout>: deny / allow / ask, or none for empty or non-JSON output.
decision() {
    local d
    d=$(jq -r '.hookSpecificOutput.permissionDecision // "none"' <<<"$1" 2>/dev/null) || d=none
    printf '%s' "${d:-none}"
}
# expect <decision> <description> <cmd> [agent_type] [agent_id]
expect() {
    local got
    got=$(decision "$(run "$3" "${5-agent-test-1}" "${4-}")")
    if [[ "$got" == "$1" ]]; then ok "$2"; else bad "$2 (want $1 got $got)"; fi
}

REVIEWER=code-review-suite:ruff-reviewer

want="READ-ONLY REVIEWER VIOLATION: \"ruff-reviewer\" is a code-review specialist and MUST NOT mutate the"
want+=" repository. Blocked mutating git command. Reviewers report findings only — describe the change in the"
want+=" finding's 'Suggested fix:' field; never apply it. See the READ-ONLY MANDATE in"
want+=" includes/static-analysis-context.md."
out=$(run 'git commit -m x' agent-test-1 "$REVIEWER")
if [[ "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out" 2>/dev/null)" == "$want" ]]; then
    ok "the reviewer deny reason is pinned"
else
    bad "reviewer deny reason drifted: $out"
fi

# A command the walk cannot screen is not a git mutation, and its reason says so (#171: a housekeeper's extra
# python3 -c probe was reported as a git command, and the agent abandoned its run).
want_exec="READ-ONLY REVIEWER VIOLATION: \"ruff-reviewer\" is a code-review specialist and may run only commands"
want_exec+=" this guard can screen. Blocked an inline or stdin program (such as python3 -c or bash -c), eval, a hidden"
want_exec+=" command substitution, an env or wrapper option, an unlisted environment assignment, or an awk or sed"
want_exec+=" program that runs a command or writes a file. Run only the commands your agent file lists; this denial"
want_exec+=" ends this command only, so carry on with those steps."
for c in 'python3 -c "import tomllib"' 'bash -c true' 'eval true' 'env -S "git status"'; do
    out=$(run "$c" agent-test-1 "$REVIEWER")
    if [[ "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out" 2>/dev/null)" == "$want_exec" ]]; then
        ok "an unscreenable command gets the unscreened-command reason: $c"
    else
        bad "unscreened-command reason missing or drifted for $c: $out"
    fi
done

expect deny "a namespaced reviewer is denied git commit"       'git commit -m x'         "$REVIEWER"
expect deny "a bare reviewer type is denied git commit"        'git commit -m x'         ruff-reviewer
expect none "code-analysis (retired) gets no decision"         'git -C /repo push'       code-analysis
expect deny "another plugin's reviewer is bound too"        'git commit -m x'         spec-review:spec-reviewer
expect none "another plugin's non-reviewer gets no decision"  'git commit -m x'         other:implementer
expect deny "native-reviewer is denied git commit"            'git commit -m x'         code-review-suite:native-reviewer
expect deny "trivy-reviewer is denied git reset"        'git reset --hard HEAD'   code-review-suite:trivy-reviewer
expect deny "a reviewer run as the main agent is bound too"    'git commit -m x'         "$REVIEWER" ''
expect deny "a reviewer is denied inside a pipeline"           'git commit -m x | cat'   "$REVIEWER"
expect deny "git worktree add is denied"                'git worktree add ../wt'  "$REVIEWER"
expect deny "even git worktree list is denied"          'git worktree list'       "$REVIEWER"
expect deny "git notes add is denied"                   'git notes add -m x'      "$REVIEWER"
expect deny "git submodule update is denied"            'git submodule update'    "$REVIEWER"
expect deny "git sparse-checkout set is denied"         'git sparse-checkout set src' "$REVIEWER"
expect deny "git lfs pull is denied"                    'git lfs pull'            "$REVIEWER"
expect deny "git replace is denied"                     'git replace HEAD HEAD~1' "$REVIEWER"

hidden=('true | git commit -m x' 'command git commit -m x' 'env git commit -m x' '/usr/bin/git commit -m x'
    'GIT_DIR=.git git commit -m x' 'git status | xargs git add' 'sudo git -C /repo push' '\git commit -m x'
    "git push origin 'refs/*'" "git commit -m '\$X'")
for c in "${hidden[@]}"; do
    expect deny "a reviewer is denied a hidden mutating git: $c"  "$c"                     "$REVIEWER"
    expect none "a non-reviewer is untouched by: $c"              "$c"                     general-purpose
done
# A reviewer's commit is denied at the commit word, before any heredoc text, whatever quotes the message holds.
expect deny "a reviewer's commit heredoc with an odd quote is denied" \
    $'git commit -m "$(cat <<\'EOF\'\nSupport 3.5" drives\nEOF\n)"' "$REVIEWER"
expect none "a non-reviewer's commit heredoc with an odd quote is untouched" \
    $'git commit -m "$(cat <<\'EOF\'\nSupport 3.5" drives\nEOF\n)"' general-purpose
# A reviewer never needs the commit carve-out: a command strip_commit_heredoc would change is denied, whatever git
# subcommand the walk finds.
expect deny "a reviewer is denied a command the commit heredoc strip would change" \
    $'git log --grep commit -m "$(cat <<\'EOF\'\nmsg\nEOF\n)"' "$REVIEWER"
expect deny "a commit message with a quoted newline is denied"  $'git commit -m \'a\nb\''  "$REVIEWER"
expect deny "a quoted newline in a git option value does not end the walk" \
    $'git -c \'a\nb=c\' commit -m x' "$REVIEWER"
expect deny "a git after a quoted newline is denied"          $'echo \'a\nb\'\ngit commit -m x' "$REVIEWER"
# A marked word (a single-quoted $ here) comes as an m element in the middle of the walk and moves nothing.
expect deny "a marked word mid-walk does not hide the subcommand" "git -C '\$D' push" "$REVIEWER"
expect deny "a marked glob mid-walk does not hide the subcommand" "git -C '*' push"   "$REVIEWER"
expect none "a reviewer may echo a multi-line quoted git"      $'echo \'git commit\nx\''  "$REVIEWER"
expect deny "a | ends the walk of an earlier bare git"         'git --no-pager | git commit -m x' "$REVIEWER"
expect deny "a ; ends the walk of an earlier bare git"         'git --no-pager ; git commit -m x' "$REVIEWER"
expect deny "a git push after a newline is denied"             $'true\ngit push'         "$REVIEWER"
expect none "a reviewer may run a list of git reads"           'git status; git log -1'  "$REVIEWER"
expect none "a reviewer may run git -C dir diff"               'git -C /repo diff HEAD~1' "$REVIEWER"
expect none "a reviewer may echo the word git"                 'echo git'                "$REVIEWER"
expect none "a reviewer may pipe git log into grep"            'git log --oneline | grep fix' "$REVIEWER"
expect none "a reviewer may name a mutating word as git data"  'git log --grep=commit -- add.sh' "$REVIEWER"
expect deny "a reviewer is denied git --config-env then commit" 'git --config-env x.y=HOME commit -m x' "$REVIEWER"
expect none "a non-reviewer is untouched by git --config-env"  'git --config-env x.y=HOME commit -m x' general-purpose
expect deny "a reviewer's untokenisable command is denied"     $'git status\x1e'         "$REVIEWER"
expect none "a non-reviewer's untokenisable command is untouched" $'git status\x1e'      general-purpose

expect none "a reviewer may run git status"                    'git status'              "$REVIEWER"
expect none "a reviewer may run git diff"                      'git diff main...HEAD'    "$REVIEWER"
expect none "a reviewer may run git log"                       'git log --oneline -5'    "$REVIEWER"
expect none "a reviewer may run git branch --show-current"     'git branch --show-current' "$REVIEWER"
expect none "a reviewer may run a non-git tool"                'jq --version'            "$REVIEWER"
expect none "a general-purpose subagent is not a reviewer"     'git commit -m x'         general-purpose
expect none "an ordinary main session is untouched"            'git commit -m x'         '' ''
expect none "a payload with no command is ignored"             ''                        "$REVIEWER"
# init, clone, bisect, read-tree, checkout-index, maintenance and bundle write the repository or its working tree, and
# reflog counts in every form; stage is add; remote mutates except in its read forms (no argument, -v, show, get-url).
for c in 'git init x' 'git clone https://example.invalid/r.git' 'git bisect start' 'git read-tree -u HEAD' \
        'git checkout-index -a -f' 'git maintenance run' 'git bundle create x.bundle HEAD' 'git reflog' \
        'git reflog expire --all' 'git stage x' 'git remote update' 'git remote prune origin' \
        'git remote add x y' 'git remote set-url origin z' 'git remote -v update' 'git remote | git remote rm x'; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
for c in 'git remote' 'git remote -v' 'git remote --verbose' 'git remote show origin' 'git remote get-url origin' \
        'git remote -v | grep origin' 'git remote show origin | git log -1'; do
    expect none "a reviewer may run $c"                                 "$c"                     "$REVIEWER"
done
# Plumbing that writes refs, the object store or a working-tree file is denied in every form, read forms included.
for c in 'git pack-refs --all' 'git commit-graph write' 'git commit-graph verify' 'git multi-pack-index write' \
        'git rerere status' 'git mktree' 'git mktag' 'git unpack-objects' 'git update-server-info' \
        'git merge-file a b c' 'git prune-packed' 'git index-pack x.pack'; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done

# Configuration that runs a command or turns a read into a write: -c and --config-env admit display keys only, and an
# environment assignment may not point git at another config, editor, pager or diff program.
for c in 'git -c alias.x=commit x -m y' 'git -calias.x=commit x' 'git -c Alias.X=commit x' \
        'git --config-env=alias.x=CMD x' 'git -c core.pager=sh log' 'git -c core.hooksPath=/x log' \
        'git -c diff.external=/x diff' 'git --exec-path=/x log' 'GIT_CONFIG_COUNT=1 git log' \
        'GIT_EXTERNAL_DIFF=/x git diff' 'GIT_PAGER=sh git log' 'PAGER=sh git log' 'EDITOR=/x git log' \
        'env -i GIT_DIR=x git log' 'env -u FOO GIT_DIR=x git log' 'export GIT_DIR=x; git log' \
        "env -S 'git commit -m x'"; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
for c in 'git -c core.quotepath=off diff' 'git -c color.ui=never log' 'git -c safe.directory=/repo status' \
        'GIT_PAGER=cat git log' 'PAGER= git log' 'GIT_TERMINAL_PROMPT=0 git log' 'LC_ALL=C git log'; do
    expect none "a reviewer may run $c"                                 "$c"                     "$REVIEWER"
done
# A nested shell, eval, an interpreter's inline program or a quoted command substitution hides its git from the walk.
for c in "bash -c 'git commit -m x'" "sh -c 'echo hi'" "bash -lc 'git status'" "bash --norc -c 'x'" \
        "/bin/zsh -c 'git push'" "xargs sh -c 'git add .'" "find . -exec sh -c 'x' \\;" "eval 'git commit -m x'" \
        "command eval x" "python3 -c 'import os; os.system(\"git commit -m x\")'" "node -e 'cp.exec(\"git push\")'" \
        "perl -e 'system q(git push)'" 'echo "$(git commit -m x)"' 'echo "`git push`"'; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
# Second review round: stdin-fed and bundled forms, wrappers away from command position, a broader environment, awk
# and sed programs that run commands, and git options that point at another repository.
for c in "echo 'git commit -m x' | bash" "bash <<< 'git commit -m x'" 'bash -s < x.sh' 'sh -' 'zsh' \
        'python3 - < x.py' "echo 'x' | python3" "perl -I lib -e 'system q(git push)'" "python3 -c 'print(1)'" \
        "node -pe 'x'" "perl -ne 'x' f" "ruby -e 'x'" "php -r 'x'" "deno eval 'x'" "fish --command 'x'" \
        "pwsh -Command 'x'" 'xargs env GIT_DIR=x git log' "timeout 5 env -S 'git commit -m x'" \
        'nice env HOME=/x git log' \
        '{ eval x; }' 'if eval x; then true; fi' 'declare -x GIT_DIR=x; git log' 'HOME=/x git log' \
        'XDG_CONFIG_HOME=/x git log' 'PATH=/x git log' 'LESS=+!sh git log' 'git --git-dir=/x log' \
        'git --work-tree /x status' 'git --namespace x log' 'echo "$(date)"' "awk 'BEGIN{system(\"git push\")}'" \
        "git log | awk '{print | \"sh\"}'" "sed 's/^/git /e' f" "sed '1e git push' f" 'timeout 5 sh -c x' \
        'git branch -i newb' 'git branch --sort=refname newb' 'git branch -v newb' 'git branch -a newb' \
        'git tag -n v1' "git tag --format='%(refname)' v1"; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
# Third round: interpreter and shell options are an allowlist, attached programs included; a shell or interpreter
# named anywhere without a program file reads stdin (so a bare name passed as data, as in grep python, is denied
# too); a program operand naming stdin; lookup set only by command -v; and sed and awk programs in option form.
for c in "python3 -c'import os'" "perl -Mstrict -e x" 'node --import=data:x f.js' 'perl -esystem f' \
        'echo x | setsid bash' 'echo x | arch -arm64 bash' 'bash /dev/stdin' 'python3 /dev/fd/0' \
        "exec -a -v bash -c 'x'" "time -o out bash -c 'x'" 'git log | grep python' 'git log | grep -c bash' \
        "sed -e 's/^/git /e' f" "sed -es/^/x/e f" "sed --expression='1e x' f" "sed 's|^|git |e' f" \
        'sed -i s/a/b/ f' "sed 's/a/b/w out' f" "sed -n '/x/w out' f" "awk --source='BEGIN{system(1)}'" \
        "awk -e 'BEGIN{system(1)}'" "awk 'BEGIN{\"x\" | getline}'" 'bash -O extglob -c x' 'python3 -W x -c y' \
        "busybox sh -c 'x'" 'busybox hush' 'echo x | busybox sh' 'deno repl' "bun exec 'git push'" 'bun x cowsay' \
        'deno run https://example.invalid/x.ts' 'node data:text/javascript,x' 'pwsh -l x' 'pwsh script.ps1' \
        "sed 's/a/b/;s/x/y/e' f" "sed '\\%x%e' f" "sed 's/a/b/;s/c/d/w out' f" "sed '/x/Iw out' f"; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
# Fifth round: sed programs are an allowlist of forms (other delimiters, e, w, r and blocks fail closed), deno and bun
# subcommands are an allowlist, and a URL or package specifier operand is denied in any case.
for c in "sed 'sxaxbxe' f" "sed '1{e x'\$'\\n''}' f" "sed 'y/a/b/' f" "sed 'r /etc/passwd' f" "sed '1r x' f" \
        'sed -f prog.sed f' "sed -n -e p -e 's/a/b/e' f" "sed --expression='s/a/b/w x' f" 'deno fmt' 'bun upgrade' \
        'deno run NPM:cowsay' 'deno run jsr:@x/y' 'node HTTPS://x/y.js' 'bunx cowsay' 'pnpx cowsay' \
        "sed 's/a/b"$'\n'"e x/' f" "sed 'p"$'\r'"' f"; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
for c in "sed -n '/start/,/end/p' f" "sed '\$d' f" "sed -n '1!p' f" "sed -ne 's/a/b/p' f g" "sed -e 1d -e 2d f" \
        "sed 's/a\\/b/c/g' f" "sed -E 's/(x|y)/z/2' f" 'sed q f' 'deno test x_test.ts' 'bun ./x.ts'; do
    expect none "a reviewer may run $c"                                 "$c"                     "$REVIEWER"
done
# The housekeeper no longer probes for tomllib, so no inline program is allowed.
expect deny "a reviewer is denied python3 -c 'import tomllib'" "python3 -c 'import tomllib'" "$REVIEWER"
for c in 'python3 --version' 'node --version' 'bash script.sh' 'python3 -m json.tool f' \
        'which python3' 'command -v python3' "echo '\$(git log)'" 'bash -euo pipefail script.sh' 'bash -x s.sh' \
        'python3 -I script.py' 'python3 -u -m json.tool f' 'python3 script.py -c x' "sed -n 's/a/b/p' f" \
        "sed -E 's/(a)/\\1/g' f" 'deno run main.ts' 'bun run build.js' "sed 's/a/b/g;s/c/d/' src/web.ts" \
        "grep -n 'git push' README.md" 'grep -n eval src/a.js' 'grep -rn env src' "awk -F'|' '{print \$1}' f" \
        "awk -F '|' '{print \$1}' f" "sed -n '1,5p' f" "sed 's/a/b/g' f" 'NO_COLOR=1 git log' 'LANG=C git log' \
        "find . -name '*.py' -exec ruff check {} +" "git branch --list 'feat*'" 'git tag --contains HEAD' \
        'git branch -a --merged main' 'git tag -n --list v*'; do
    expect none "a reviewer may run $c"                                 "$c"                     "$REVIEWER"
done
# Dual-use subcommands are allowed in their read forms only.
for c in 'git config user.name x' 'git config --unset user.name' 'git config set user.name x' 'git config edit' \
        'git config --global --add a.b c' 'git config -e' 'git branch newb' 'git branch -D main' 'git branch -m a b' \
        'git branch -u origin/main' 'git branch --set-upstream-to=o/m' 'git tag v1' 'git tag -a v1 -m x' \
        'git tag -d v1' 'git symbolic-ref HEAD refs/heads/x' 'git symbolic-ref -d HEAD' 'git hash-object -w f' \
        'git hash-object -t blob -w f' 'git difftool' 'git mergetool' 'git credential fill' 'git send-email x' \
        'git branch --list | git branch newb' 'git hash-object f | git commit -m x' \
        'find . -exec git hash-object {} \; -exec git commit -m x \;'; do
    expect deny "a reviewer is denied $c"                               "$c"                     "$REVIEWER"
done
for c in 'git config --get remote.origin.url' 'git config remote.origin.url' 'git config --list' 'git config -l' \
        'git config --show-origin --get-all a.b' 'git config get user.name' 'git config --file x.cfg --get a.b' \
        'git branch' 'git branch -a' 'git branch -vv' 'git branch --list feat/*' 'git branch -r --contains HEAD' \
        "git branch --format='%(refname)' --sort -committerdate" 'git tag' 'git tag -l v*' 'git tag --points-at HEAD' \
        'git symbolic-ref refs/remotes/origin/HEAD' 'git symbolic-ref --short HEAD' \
        'git hash-object -t tree /dev/null' \
        'git hash-object f'; do
    expect none "a reviewer may run $c"                                 "$c"                     "$REVIEWER"
done

# The old allow half auto-approved these by first word. This hook must never allow anything, for any caller.
probes=('command rm -rf /tmp/claude-x /home/me' 'npx -y cowsay hi' "python3 -c 'print(1)'" 'find . -name x -delete'
    'curl https://example.invalid' 'rm -rf /tmp/claude-x /home/me' 'git status' 'jq --version' 'mkdir -p /tmp/claude-x')
allowed=""
for c in "${probes[@]}"; do
    for caller in "general-purpose|agent-test-1" "|" "$REVIEWER|agent-test-1"; do
        if [[ "$(decision "$(run "$c" "${caller#*|}" "${caller%%|*}")")" == allow ]]; then
            allowed+=" [$c as ${caller%%|*}]"
        fi
    done
done
if [[ -z "$allowed" ]]; then ok "no probe is ever allowed"; else bad "allowed:$allowed"; fi

HOOKS_JSON="$DIR/../../plugins/code-review-suite/hooks/hooks.json"
if jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]
        | select(.command == "\"${CLAUDE_PLUGIN_ROOT}\"/hooks/reviewer-guard.sh")' "$HOOKS_JSON" >/dev/null 2>&1; then
    ok "the plugin's hooks.json registers reviewer-guard.sh on Bash"
else
    bad "the plugin's hooks.json does not register reviewer-guard.sh on Bash"
fi

echo "-----"; echo "passed: $pass  failed: $fail"; [ "$fail" -eq 0 ]
