#!/usr/bin/env bash
# reviewer-guard.sh — PreToolUse hook for Bash calls.
# Code-review-suite reviewer agents are read-only by contract: they run analysis tools and read-only git, but never
# mutate the repository. This hook denies a mutating git subcommand (git_sub_mutating in _lib.sh) from any reviewer
# type, wherever git appears in the command: it tokenises the command (shell_words) and runs the git walk from every
# word whose command name is git, so a prefix, wrapper, pipeline stage or path (/usr/bin/git) does not hide it.
# It also denies what would hide or redirect git: a -c or --config-env key that is not display-only, a GIT_*, editor
# or non-cat pager assignment, env -S, eval, a shell's -c, an interpreter's inline program that names git, a quoted
# command substitution that runs git, and the write forms of config, branch, tag, symbolic-ref and hash-object.
# The payload carries agent_type inside a subagent and also in a main session started with --agent, so a reviewer
# run as the main agent is bound too; an ordinary main session has no agent_type and is untouched.
# The hook never allows: the native permission rules, which subagents inherit, decide everything else.
# Hooks run in parallel; deny wins. It needs jq: without it hook_field cannot read agent_type and the hook passes.
# The plugin owns this guard. _lib.sh beside it is a byte-identical copy of hooks/_lib.sh in the public
# claude-settings-template repository; update it from there, never edit it here.

set -euo pipefail
source "$(dirname "$0")/_lib.sh"
hook_read_input

cmd=$(hook_field '.tool_input.command')
if [[ -z "$cmd" ]]; then
    exit 0
fi

# agent_type arrives namespaced (e.g. code-review-suite:jbinspect-reviewer), or bare when the agent runs as the main
# agent. This plugin's guard binds only its own reviewers: a namespaced type must carry this plugin's namespace.
agent_type=$(hook_field '.agent_type')
case "$agent_type" in
    code-review-suite:*) ;;
    *:*) exit 0 ;;
esac
reviewer_type="${agent_type##*:}"
case "$reviewer_type" in
    *-reviewer) ;;
    *) exit 0 ;;
esac

# From here a crash denies: this agent is a reviewer.
hook_backstop deny "reviewer-guard failed to evaluate a reviewer command; it is denied."
msg="READ-ONLY REVIEWER VIOLATION: \"${reviewer_type}\" is a code-review specialist and MUST NOT mutate"
msg+=" the repository. Blocked mutating git command. Reviewers report findings only — describe the change"
msg+=" in the finding's 'Suggested fix:' field; never apply it. See the READ-ONLY MANDATE in"
msg+=" includes/static-analysis-context.md."

# A reviewer never commits, so it has no use for the commit-message heredoc carve-out: a command that
# strip_commit_heredoc would change is denied, whatever git subcommand the walk finds.
checked=$(strip_commit_heredoc "$cmd")
if [[ "$checked" != "$cmd" ]]; then
    hook_deny "$msg"
fi
shell_words "$cmd"
if (( ! SW_OK )); then
    hook_deny "$msg"
fi

# _config_key_ok <key[=value]>: 0 for a display-only setting a reviewer may pass with git -c or --config-env. Any
# other key (an alias, a pager, a hook path, an external diff or filter, fsmonitor) can run a command or change what
# a read-only subcommand does.
_config_key_ok() {
    local key
    key=$(printf '%s' "${1%%=*}" | tr '[:upper:]' '[:lower:]')
    case "$key" in
        core.quotepath|core.abbrev|color.*|diff.noprefix|diff.mnemonicprefix|diff.renames|diff.relative|\
        log.showsignature|log.decorate|log.abbrevcommit|grep.linenumber|safe.directory)
            return 0 ;;
    esac
    return 1
}

# _assignment_ok <name=value>: 0 for an environment assignment that cannot redirect git. GIT_* (GIT_DIR, GIT_EDITOR,
# GIT_CONFIG_*, GIT_EXTERNAL_DIFF and the rest), an editor and a less preprocessor can; a pager may only be cat.
_assignment_ok() {
    local name="${1%%=*}" value="${1#*=}"
    case "$name" in
        GIT_PAGER|PAGER)
            [[ -z "$value" || "$value" == cat ]] ;;
        GIT_TERMINAL_PROMPT|GIT_OPTIONAL_LOCKS)
            return 0 ;;
        GIT_*|EDITOR|VISUAL|LESSOPEN|LESSCLOSE)
            return 1 ;;
        *)
            return 0 ;;
    esac
}

# _sub_extra_denied <subcommand>: subcommands a reviewer never needs that run external programs or reach credentials.
_sub_extra_denied() {
    case "$1" in
        difftool|mergetool|credential|credential-*|daemon|instaweb|send-email|imap-send|fsmonitor--daemon)
            return 0 ;;
    esac
    return 1
}

# The walk keeps this state for each pipeline stage, reset at every | and ;:
#   at_cmd     the word is in command position: first, or after env, export, command, exec, sudo and the like, or
#              after an assignment. Assignments and eval are judged only here.
#   after_env  the last command word was env, so an option word is env's (-S splits a string into a new command);
#              env_skip marks the value of its -u or -C.
#   shell      a shell word (bash, sh, zsh...) appeared, so a later -c option runs a program this walk cannot see.
#   interp     an interpreter word (python, node, perl...) appeared; interp_e marks the word after its -c or -e.
#   cfg_value  the previous git global option was -c or --config-env, so this word is its key=value.
#   sub        a dual-use subcommand (remote, config, branch, tag, symbolic-ref, hash-object) allowed only in its read
#              forms; sub_skip, sub_list and sub_pos hold its argument state.
#   prev_m     the m element shell_words put before this word, if any (d: every $ in it is quoted).
reset_stage() {
    at_cmd=1
    after_env=0
    env_skip=0
    shell=0
    interp=0
    interp_e=0
    cfg_value=0
    sub=""
    sub_skip=0
    sub_list=0
    sub_pos=0
}
GW_ACTIVE=0
prev_m=""
reset_stage
for el in ${SW_WORDS[@]+"${SW_WORDS[@]}"}; do
    case "$el" in
        w*) ;;
        m*)
            prev_m="${el:1}"
            continue ;;
        '|'|';')
            GW_ACTIVE=0
            prev_m=""
            reset_stage
            continue ;;
        *)
            prev_m=""
            continue ;;
    esac
    w="${el:1}"
    base="${w##*/}"
    word_m="$prev_m"
    prev_m=""

    # A command substitution inside "…" stays one word; one that runs git hides it from the walk.
    # shellcheck disable=SC2016  # a literal $( is matched
    if [[ "$w" == *git* && ( "$w" == *'`'* || ( "$w" == *'$('* && "$word_m" != *d* ) ) ]]; then
        hook_deny "$msg"
    fi

    if (( at_cmd )); then
        if (( env_skip )); then
            env_skip=0
            continue
        fi
        if (( after_env )) && [[ "$w" == -* ]]; then
            case "$w" in
                --split-string*|-S*|-[A-Za-z]*S*) hook_deny "$msg" ;;
                -u|--unset|-C|--chdir) env_skip=1 ;;
            esac
            continue
        fi
        if [[ "$w" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            _assignment_ok "$w" || hook_deny "$msg"
            continue
        fi
        case "$base" in
            eval) hook_deny "$msg" ;;
            env) after_env=1; continue ;;
            export|declare|typeset|readonly|local|command|builtin|exec|nohup|time|sudo) after_env=0; continue ;;
        esac
        after_env=0
        at_cmd=0
    fi

    # A shell's -c program and an interpreter's -c/-e program run commands this walk cannot see.
    if (( shell )) && [[ "$w" =~ ^-[A-Za-z]*c[A-Za-z]*$ ]]; then
        hook_deny "$msg"
    fi
    if (( interp_e )) && [[ "$w" == *git* ]]; then
        hook_deny "$msg"
    fi
    interp_e=0
    if (( interp )); then
        case "$w" in
            -c|-e|-E|--eval|-p|--print) interp_e=1 ;;
        esac
    fi
    case "$base" in
        bash|sh|zsh|dash|ksh|mksh|fish|busybox) shell=1 ;;
        python|python[0-9]*|node|nodejs|perl|ruby|deno|bun|php|lua|osascript) interp=1 ;;
    esac

    if (( cfg_value )); then
        cfg_value=0
        _config_key_ok "$w" || hook_deny "$msg"
        git_walk_word "$w"
    elif (( GW_ACTIVE )); then
        case "$w" in
            -c|--config-env) cfg_value=1 ;;
            --config-env=*) _config_key_ok "${w#--config-env=}" || hook_deny "$msg" ;;
            -c*) _config_key_ok "${w#-c}" || hook_deny "$msg" ;;
            --exec-path=*) hook_deny "$msg" ;;
        esac
        git_walk_word "$w"
        if (( ! GW_ACTIVE )); then
            if git_sub_mutating "$GW_SUB" || _sub_extra_denied "$GW_SUB"; then
                hook_deny "$msg"
            fi
            case "$GW_SUB" in
                remote|config|branch|tag|symbolic-ref|hash-object) sub="$GW_SUB" ;;
            esac
        fi
    elif [[ "$base" == git ]]; then
        sub=""
        git_walk_start
    elif [[ -n "$sub" ]]; then
        if (( sub_skip )); then
            sub_skip=0
            continue
        fi
        case "$sub" in
            remote)
                # git remote mutates refs or config unless its next word, past -v, is absent, show or get-url.
                case "$w" in
                    -v|--verbose) ;;
                    show|get-url) sub="" ;;
                    *) hook_deny "$msg" ;;
                esac ;;
            config)
                # Reads only: an explicit read action, or one key (a second positional is a value to write). A first
                # positional without a dot is a verb (set, unset, edit...), allowed only as get or list.
                case "$w" in
                    --get|--get-all|--get-regexp|--get-urlmatch|--list|-l) sub="" ;;
                    --global|--system|--local|--worktree|--show-origin|--show-scope|--name-only|--null|-z|\
                    --includes|--no-includes|--type=*|--default=*|--file=*|--blob=*|--bool|--int|--path) ;;
                    --file|-f|--blob|--type|--default) sub_skip=1 ;;
                    -*) hook_deny "$msg" ;;
                    get|list) (( sub_pos == 0 )) || hook_deny "$msg"; sub="" ;;
                    *.*) sub_pos=$((sub_pos + 1)); (( sub_pos < 2 )) || hook_deny "$msg" ;;
                    *) hook_deny "$msg" ;;
                esac ;;
            branch|tag)
                # Listing only. A listing flag may be followed by patterns; any other flag (delete, move, copy,
                # force, upstream, annotate, sign, message) is denied, and a name with no listing flag creates one.
                case "$w" in
                    --list|-l|-a|--all|-r|--remotes|-v|-vv|--verbose|--show-current|--column|--no-column|\
                    --color|--no-color|-i|--ignore-case|--omit-empty|--abbrev=*|--no-abbrev|-n|-n[0-9]*|\
                    --contains=*|--no-contains=*|--merged=*|--no-merged=*|--points-at=*|--sort=*|--format=*|\
                    --color=*|--column=*)
                        sub_list=1 ;;
                    --contains|--no-contains|--merged|--no-merged|--points-at|--sort|--format)
                        sub_list=1
                        sub_skip=1 ;;
                    -*) hook_deny "$msg" ;;
                    *) (( sub_list )) || hook_deny "$msg" ;;
                esac ;;
            symbolic-ref)
                # One ref reads it; a second argument writes it; -d deletes it and -m writes a reflog message.
                case "$w" in
                    -q|--quiet|--short|--no-recurse) ;;
                    -*) hook_deny "$msg" ;;
                    *) sub_pos=$((sub_pos + 1)); (( sub_pos < 2 )) || hook_deny "$msg" ;;
                esac ;;
            hash-object)
                # -w writes the object into the store; -t takes a type.
                case "$w" in
                    -t) sub_skip=1 ;;
                    -w*|-[A-Za-z]*w*) hook_deny "$msg" ;;
                esac ;;
        esac
    fi
done

hook_pass
