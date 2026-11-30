#!/usr/bin/env bash
# reviewer-guard.sh — PreToolUse hook for Bash calls.
# Code-review-suite reviewer agents are read-only by contract: they run analysis tools and read-only git, but never
# mutate the repository. This hook denies a mutating git subcommand (git_sub_mutating in _lib.sh) from any reviewer
# type, wherever git appears in the command: it tokenises the command (shell_words) and runs the git walk from every
# word whose command name is git, so a prefix, wrapper, pipeline stage or path (/usr/bin/git) does not hide it.
# It also denies what would hide or redirect git: a -c or --config-env key that is not display-only, --git-dir,
# --work-tree and --namespace, an environment assignment outside a short allowlist (locale, terminal, colour, a cat
# pager), env -S, eval, a shell or interpreter option outside a short allowlist (so -c, -e and the like), a shell or
# interpreter reading its program from stdin, an awk or sed program that runs a command or writes a file, a live
# command substitution inside quotes, and the write forms of config, branch, tag, symbolic-ref and hash-object.
# It is a tripwire, not a sandbox: a program file a reviewer writes and then runs is beyond any word-level check.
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
# agent. Every *-reviewer type is bound, whatever plugin ships it: a reviewer agent reports and never commits, and the
# user-level guard this one replaced bound them all (spec-review:spec-reviewer has Bash too).
agent_type=$(hook_field '.agent_type')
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
# The walk's other denials are not git mutations: a command it cannot screen. Their message says so, and tells the
# agent that the denial ends that command only, so a reviewer does not abandon its listed steps over an extra probe.
msg_exec="READ-ONLY REVIEWER VIOLATION: \"${reviewer_type}\" is a code-review specialist and may run only commands"
msg_exec+=" this guard can screen. Blocked an inline or stdin program (such as python3 -c or bash -c), eval, a hidden"
msg_exec+=" command substitution, an env or wrapper option, an unlisted environment assignment, or an awk or sed"
msg_exec+=" program that runs a command or writes a file. Run only the commands your agent file lists; this denial"
msg_exec+=" ends this command only, so carry on with those steps."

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

# _assignment_ok <name=value>: 0 for an environment assignment a reviewer may make: locale, time zone, terminal and
# colour settings, git's prompt and lock switches, and a pager that is cat. Anything else (GIT_*, HOME,
# XDG_CONFIG_HOME, PATH, an editor, LESS*, MANPAGER) can point git at another config or program.
_assignment_ok() {
    local name="${1%%=*}" value="${1#*=}"
    case "$name" in
        GIT_PAGER|PAGER)
            [[ -z "$value" || "$value" == cat ]] ;;
        LANG|LANGUAGE|LC_*|TZ|TERM|NO_COLOR|FORCE_COLOR|CLICOLOR|CLICOLOR_FORCE|COLUMNS|LINES|\
        GIT_TERMINAL_PROMPT|GIT_OPTIONAL_LOCKS)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

# _sed_safe <program>: 0 if a sed program is one or more ;-separated commands of the forms a reviewer needs: an
# optional address (a line number, $, or a /regex/, singly or as a range, optionally negated) and then p, d, q, =,
# or s/regex/replacement/ with only the g, p, I, i and digit flags. Anything else (e, w, W, r, {…}, y, another
# delimiter) is not judged and so fails closed: sed can run a command (e) or write a file (w) in more spellings
# than a pattern can enumerate.
SED_ADDR='([0-9]+|\$|/([^/\\]|\\.)*/)'
SED_CMD="[[:space:]]*(${SED_ADDR}(,${SED_ADDR})?!?)?[[:space:]]*"
SED_CMD+='([pdq=]|s/([^/\\]|\\.)*/([^/\\]|\\.)*/[gpIi0-9]*)[[:space:]]*'
SED_SAFE_RE="^${SED_CMD}(;${SED_CMD})*;?[[:space:]]*\$"
_sed_safe() {
    # A newline or carriage return separates sed commands inside text the classes below would accept.
    if [[ "$1" == *$'\n'* || "$1" == *$'\r'* ]]; then
        return 1
    fi
    [[ "$1" =~ $SED_SAFE_RE ]]
}

# _lower <text>: <text> in lower case (bash 3.2 has no ${x,,}).
_lower() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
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
#   at_cmd     the word is in shell command position: first, after an assignment, or after a word that keeps it
#              (command, builtin, time, noglob, {, !, if, then, do...). Assignments are judged and eval is denied here.
#              keep_opts names the keeping word whose options follow; keep_skip marks an option's value (exec -a).
#   decl       export, declare, typeset, readonly or local appeared, so every later NAME=value word is judged.
#   wrap       env or sudo appeared anywhere (xargs env, nice env too), so its options and assignments come next;
#              wrap_skip marks the value of an option that takes one. env -S splits a string into a new command.
#   prog       a shell (sh) or an interpreter (in) appeared anywhere in the stage and its program file has not:
#              until it does, only allowlisted options pass, and prog_need denies the stage if it ends first (the
#              program comes from stdin). prog_skip marks an option's value.
#   tool       awk or sed appeared; a program that runs a command or writes a file is denied. tool_skip marks an
#              option's value.
#   lookup     the command is which, type, whereis, whence, hash or command -v, so a shell or interpreter name is data.
#   cfg_value  the previous git global option was -c or --config-env, so this word is its key=value.
#   sub        a dual-use subcommand (remote, config, branch, tag, symbolic-ref, hash-object) allowed only in its read
#              forms; sub_skip, sub_list and sub_pos hold its argument state.
#   prev_m     the m element shell_words put before this word, if any (d: every $ in it is quoted).
# A word inside a git invocation (its global options, or the arguments of a dual-use subcommand) is git's, so the
# shell-level checks skip it until find's -exec starts another command.
reset_stage() {
    at_cmd=1
    keep_opts=""
    decl=0
    wrap=""
    wrap_skip=0
    keep_skip=0
    prog=""
    prog_name=""
    prog_need=0
    prog_skip=0
    tool=""
    tool_skip=0
    sed_have=0
    sed_next=0
    lookup=0
    cfg_value=0
    sub=""
    sub_skip=0
    sub_list=0
    sub_pos=0
}
# end_stage: a shell or interpreter run as a command whose program never came reads it from stdin.
end_stage() {
    if (( prog_need )); then
        hook_deny "$msg_exec"
    fi
    reset_stage
}
ASSIGN_RE='^[A-Za-z_][A-Za-z0-9_]*='
SHELL_OPT_RE='^-[euxvnl]+$'
SHELL_OPT_VALUE_RE='^-[euxvnl]*o$'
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
            end_stage
            continue ;;
        *)
            prev_m=""
            continue ;;
    esac
    w="${el:1}"
    base="${w##*/}"
    word_m="$prev_m"
    prev_m=""

    # A live command substitution inside "…" stays one word, so the commands in it are hidden from the walk.
    # shellcheck disable=SC2016  # a literal $( is matched
    if [[ "$w" == *'`'* || ( "$w" == *'$('* && "$word_m" != *d* ) ]]; then
        hook_deny "$msg_exec"
    fi

    if (( ! GW_ACTIVE && ! cfg_value )); then
        case "$base" in
            -exec|-execdir|-ok|-okdir) sub="" ;;
        esac
    fi
    in_git=0
    if (( GW_ACTIVE || cfg_value )) || [[ -n "$sub" ]]; then
        in_git=1
    fi

    if (( ! in_git )); then
        # env and sudo, wherever they appear: their options, assignments, and then the command they run.
        if [[ -n "$wrap" ]]; then
            if (( wrap_skip )); then
                wrap_skip=0
                continue
            fi
            if [[ "$w" =~ $ASSIGN_RE ]]; then
                _assignment_ok "$w" || hook_deny "$msg_exec"
                continue
            fi
            if [[ "$w" == -* ]]; then
                case "$wrap:$w" in
                    env:--split-string*|env:-S*|env:-[A-Za-z]*S*) hook_deny "$msg_exec" ;;
                    env:-u|env:--unset|env:-C|env:--chdir|sudo:-u|sudo:-g|sudo:-C|sudo:-h|sudo:-p|sudo:-U|\
                    sudo:-r|sudo:-t|sudo:-D) wrap_skip=1 ;;
                esac
                continue
            fi
            wrap=""
        fi
        case "$base" in
            env|sudo|doas)
                wrap="sudo"
                if [[ "$base" == env ]]; then
                    wrap="env"
                fi
                at_cmd=0
                continue ;;
        esac

        if (( at_cmd )); then
            if [[ "$w" =~ $ASSIGN_RE ]]; then
                _assignment_ok "$w" || hook_deny "$msg_exec"
                continue
            fi
            if (( keep_skip )); then
                keep_skip=0
                continue
            fi
            if [[ -n "$keep_opts" && "$w" == -* ]]; then
                case "$keep_opts:$w" in
                    command:-v|command:-V) lookup=1 ;;
                    exec:-a|time:-f|time:-o|time:--format|time:--output) keep_skip=1 ;;
                esac
                continue
            fi
            keep_opts=""
            case "$base" in
                eval) hook_deny "$msg_exec" ;;
                export|declare|typeset|readonly|local)
                    decl=1 ;;
                command|builtin|exec|time|nohup|noglob|nocorrect)
                    keep_opts="$base"
                    continue ;;
                '{'|'}'|'!'|if|then|else|elif|do|while|until|fi|done)
                    continue ;;
                which|type|whereis|whence|hash)
                    lookup=1 ;;
            esac
            at_cmd=0
        elif (( decl )) && [[ "$w" =~ $ASSIGN_RE ]]; then
            _assignment_ok "$w" || hook_deny "$msg_exec"
            continue
        fi
        # A shell or interpreter runs a program this walk cannot see unless the program is a file. Before that file
        # operand only a short list of options is allowed: an inline program (-c, -e) is denied, and so is a program
        # from stdin (no operand, -, /dev/stdin). Words after the operand are the
        # program's own arguments.
        if [[ -n "$prog" ]]; then
            if (( prog_skip )); then
                prog_skip=0
            else
                # A program from stdin, or a URL or package specifier (data:, https:, npm:, jsr:...) in any case.
                case "$w" in
                    -|/dev/stdin|/dev/fd/*|/proc/self/fd/*|/dev/tty) hook_deny "$msg_exec" ;;
                esac
                if [[ "$(_lower "$w")" =~ ^[a-z][a-z0-9+.-]*: ]]; then
                    hook_deny "$msg_exec"
                fi
                if [[ "$prog" == sh ]]; then
                    if [[ "$w" =~ $SHELL_OPT_RE || "$w" == --norc || "$w" == --noprofile || "$w" == --login \
                        || "$w" == --posix ]]; then
                        :
                    elif [[ "$w" =~ $SHELL_OPT_VALUE_RE ]]; then
                        prog_skip=1
                    elif [[ "$w" == -* || "$w" == +* ]]; then
                        hook_deny "$msg_exec"
                    else
                        prog=""
                        prog_need=0
                    fi
                else
                    case "$w" in
                        --version|-V|--help|-h|-m)
                            prog=""
                            prog_need=0 ;;
                        -B|-I|-u|-E|-s|-S|-q|-O|-OO|-b|-bb|-P)
                            case "$prog_name" in
                                python*|pypy*) ;;
                                *) hook_deny "$msg_exec" ;;
                            esac ;;
                        -*)
                            hook_deny "$msg_exec" ;;
                        *)
                            # deno and bun take a subcommand first. run, test and task keep the check armed for
                            # the file operand and a file path runs that file; any other subcommand (eval, repl,
                            # x, exec...) runs code that is not a file and is denied.
                            case "$prog_name" in
                                deno|bun)
                                    case "$w" in
                                        run|test|task) ;;
                                        */*|*.*)
                                            prog=""
                                            prog_need=0 ;;
                                        *) hook_deny "$msg_exec" ;;
                                    esac ;;
                                *)
                                    prog=""
                                    prog_need=0 ;;
                            esac ;;
                    esac
                fi
            fi
        fi
        if [[ -n "$tool" ]]; then
            if (( tool_skip )); then
                tool_skip=0
            elif [[ "$tool" == awk ]]; then
                # awk runs a command through system(), getline or a | redirection; -e and --source carry a program.
                prog_text=""
                case "$w" in
                    -F|-v|-f) tool_skip=1 ;;
                    --source=*) prog_text="${w#--source=}" ;;
                    -e?*) prog_text="${w#-e}" ;;
                    -*) ;;
                    *) prog_text="$w" ;;
                esac
                case "$prog_text" in
                    *system*|*getline*|*'|'*) hook_deny "$msg_exec" ;;
                esac
            else
                # sed: only the program forms _sed_safe accepts. The program is -e's value (separate, bundled as -ne,
                # attached, or --expression=), else the first non-option word; later words are files. Options
                # outside the read-only set (-i, -f and the rest) are denied.
                prog_text=""
                prog_set=0
                if (( sed_next )); then
                    sed_next=0
                    prog_text="$w"
                    prog_set=1
                elif [[ "$w" == --expression=* ]]; then
                    prog_text="${w#--expression=}"
                    prog_set=1
                elif [[ "$w" =~ ^-[nErsuz]*e$ || "$w" == --expression ]]; then
                    sed_next=1
                elif [[ "$w" =~ ^-[nErsuz]*e(.+)$ ]]; then
                    prog_text="${BASH_REMATCH[1]}"
                    prog_set=1
                elif [[ "$w" =~ ^-[nErsuz]+$ || "$w" == -- ]]; then
                    :
                elif [[ "$w" == -l ]]; then
                    tool_skip=1
                else
                    case "$w" in
                        --posix|--debug|--quiet|--silent|--regexp-extended|--null-data|--separate|--unbuffered|\
                        --line-length=*) ;;
                        -*) hook_deny "$msg_exec" ;;
                        *)
                            if (( ! sed_have )); then
                                prog_text="$w"
                                prog_set=1
                            fi ;;
                    esac
                fi
                if (( prog_set )); then
                    sed_have=1
                    _sed_safe "$prog_text" || hook_deny "$msg_exec"
                fi
            fi
        fi
        if (( ! lookup )); then
            case "$base" in
                pwsh|powershell|bunx|pnpx)
                    # PowerShell's options share no syntax with the POSIX allowlist, and bunx and pnpx fetch and run
                    # a package; a reviewer has no use for either.
                    hook_deny "$msg_exec" ;;
                bash|sh|zsh|dash|ksh|mksh|yash|ash|hush|msh|fish|tcsh|csh)
                    # busybox is not listed: its next word is the applet, which this case then classifies.
                    prog="sh"
                    prog_name="$base"
                    prog_need=1 ;;
                python|python[0-9]*|pypy*|node|nodejs|perl|ruby|deno|bun|php|lua|osascript|Rscript|tclsh|wish)
                    prog="in"
                    prog_name="$base"
                    prog_need=1 ;;
                awk|gawk|nawk|mawk)
                    tool="awk" ;;
                sed|gsed)
                    tool="sed" ;;
            esac
        fi
    fi

    if (( cfg_value )); then
        cfg_value=0
        _config_key_ok "$w" || hook_deny "$msg"
        git_walk_word "$w"
    elif (( GW_ACTIVE )); then
        case "$w" in
            -c|--config-env) cfg_value=1 ;;
            --config-env=*) _config_key_ok "${w#--config-env=}" || hook_deny "$msg" ;;
            -c*) _config_key_ok "${w#-c}" || hook_deny "$msg" ;;
            --exec-path=*|--git-dir|--git-dir=*|--work-tree|--work-tree=*|--namespace|--namespace=*)
                hook_deny "$msg" ;;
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
                # Listing only. --list and the commit filters put git in list mode, where a name is a pattern;
                # display flags change nothing, so a name after only those creates a branch or tag. Any other flag
                # (delete, move, copy, force, upstream, annotate, sign, message) is denied.
                case "$w" in
                    --list|-l|--contains=*|--no-contains=*|--merged=*|--no-merged=*|--points-at=*)
                        sub_list=1 ;;
                    --contains|--no-contains|--merged|--no-merged|--points-at)
                        sub_list=1
                        sub_skip=1 ;;
                    -a|--all|-r|--remotes|-v|-vv|--verbose|--show-current|--column|--no-column|--color|--no-color|\
                    -i|--ignore-case|--omit-empty|--abbrev=*|--no-abbrev|-n|-n[0-9]*|--sort=*|--format=*|--color=*|\
                    --column=*)
                        ;;
                    --sort|--format)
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
end_stage

hook_pass
