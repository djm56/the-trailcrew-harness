#!/bin/sh
#
# push-guard.sh
#
# Within its scope, refuses every git push except the plain form
#   git push [-u|--set-upstream] origin task/<name>[:task/<name>]
#
# It closes the gaps that prefix-matched permission rules leave open. A rule such as
# Bash(git push origin task/:*) matches only the start of the command, so it admits
# `git push origin task/x:main`, `git push origin task/x main` and `git push origin task/x --force`.
# This hook reads the whole command text instead.
#
# Merging stays with the operator: `gh pr merge` is denied in .claude/settings.json.
#
# PreToolUse, registered in .claude/settings.json on Bash. It applies to every caller, the main
# thread and subagents alike.
#
# What it does:
#   - Scope: the command text is cut into tokens at whitespace and at shell operators, substitutions,
#     braces and quotes (the character set is the tr call in the scope test). A call is in scope when a
#     token git (or a token ending in /git) is followed by a token push, with only git global options
#     between them: a token starting with -, or the single value word of an option in the value-option
#     arm of the scope loop. Anything else exits 0 with no output.
#   - A push passes only when the command is exactly one simple command of the plain form above:
#       <src> is task/<name>; <dst>, when present, equals <src>; <name> is made of letters, digits,
#       . _ / and -, and holds no .. and neither starts nor ends with /.
#   - Everything else that is a push is refused with a reason: any option other than -u or
#     --set-upstream, a + refspec, a second refspec, a destination other than the source, HEAD, a
#     remote other than origin, git -C and git -c, any shell operator, quote or expansion, and a
#     newline. Over-refusal is the design inside scope. A call outside scope, such as git stash push
#     or git commit -m push, is not judged by this hook.
#
# settings.json allows Bash(git push origin task/:*) and Bash(git push -u origin task/:*), and has no
# --set-upstream rule. So --set-upstream is not pre-allowed and is left to the operator's permission
# prompt. This hook keeps --set-upstream allowed; it does not change settings.json.
#
# Failing safe — "an incomplete check produces nothing":
#   Without jq the push gaps are open, and without tr the scope test cannot run. In either case the hook
#   prints nothing on stdout and exits 0, so the push goes ahead as if the hook were not installed. It
#   writes a one-line note to stderr, the same as orchestrator-guard.sh, which Claude Code shows only in
#   its debug output (not verified here). The fix is to install jq and tr, not to change this behaviour. A tr that exits
#   non-zero takes the same skip path.
#   Empty input and input that is not a JSON object take the same skip path. Any tool other than Bash
#   exits 0 with nothing written.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr, and
# exits 2 — the same shape orchestrator-guard.sh uses, so the reason reaches the model whichever
# channel Claude Code reads.
#
# Known limitation: a split-quoted spelling such as g"i"t is not recognised by the scope test. Whether
# Claude Code's permission rules admit that spelling has not been verified. A value containing a space or
# a quote, and any value-taking git option not in the value-option arm of the scope loop, takes the call
# out of scope; such a call is not pre-allowed by settings.json and reaches the operator's prompt. This
# hook is a guard against accidental pushes, not a sandbox against deliberate evasion.

# skip <note>: the check could not run. Say so quietly and let the call through.
skip() {
  printf '[push-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

# ALLOWED: the form every refusal points back to.
ALLOWED="Only git push [-u|--set-upstream] origin task/<name> is allowed; merges and other pushes stay with the operator."

# deny <reason>: refuse the call with one actionable line.
deny() {
  msg="$1. $ALLOWED"
  if ! jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"A git push was refused; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

command -v jq >/dev/null 2>&1 || skip "jq not found on PATH"
command -v tr >/dev/null 2>&1 || skip "tr not found on PATH"

INPUT="$(cat)"
[ -n "$INPUT" ] || skip "no hook input on stdin"
printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1 || skip "hook input is not a JSON object"

TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
[ "$TOOL" = Bash ] || exit 0
CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0

# Scope test. set -f stops pathname expansion. The command text is cut into tokens at whitespace and at
# the shell operators, substitution characters, braces and quotes, so a push hidden behind ; & | ( ) $ `
# or a quote is still seen. \042 is ", \047 is ' and \140 is a backtick.
set -f
TOKS="$(printf '%s' "$CMD" | tr ';&|()<>$`{}\042\047\140' ' ')" || skip "tr failed on the command text"
set -- $TOKS

# Scope: a git token, then a push token, with only git global options between them. VALUE_NEXT marks
# the separate value word of the options in the value-option arm below. Those options are scanned
# here so the scope test can see past their value; the shape checks further down refuse them.
IS_PUSH=0
GIT_SEEN=0
VALUE_NEXT=0
for w do
  if [ "$VALUE_NEXT" = 1 ]; then
    VALUE_NEXT=0
    continue
  fi
  if [ "$GIT_SEEN" = 1 ]; then
    case "$w" in
      push) IS_PUSH=1; break ;;
      -C | -c | --git-dir | --work-tree | --namespace | --super-prefix | --config-env) VALUE_NEXT=1 ;;
      -*) ;;
      *) GIT_SEEN=0 ;;
    esac
  fi
  if [ "$GIT_SEEN" = 0 ]; then
    case "$w" in
      git | */git) GIT_SEEN=1 ;;
    esac
  fi
done
[ "$IS_PUSH" = 1 ] || exit 0

# The checks below read the words of the command text itself. Quotes are kept in those words, so a
# quoted word fails them rather than being read as its unquoted text.
set -- $CMD

# A newline starts a second command, even where the words look like one command.
NL='
'
case "$CMD" in
  *"$NL"*) deny "a newline starts a second command, so the push is not one plain command" ;;
esac

# Every word must hold only letters, digits, . _ / : and -. That refuses a compound command (; & | ( )
# and so on), a quote, an expansion ($ or a backtick), a + refspec, = and any other shell syntax.
for w do
  case "$w" in
    *[!A-Za-z0-9._/:-]*)
      deny "a compound command, quote, expansion, + refspec or other shell syntax is not allowed in a push" ;;
  esac
done

# Force, mirror, all, tags, delete and prune options are refused whatever else the command holds.
for w do
  case "$w" in
    -f | --force* | --mirror | --all | --tags | --delete | -d | --prune)
      deny "force, mirror, all, tags, delete and prune options are never allowed on a push" ;;
  esac
done

# Shape: git push, then an optional -u or --set-upstream, then origin, then one refspec.
[ "$1" = git ] || deny "the command must start with git push"
case "$2" in
  -C | -c) deny "git -C and git -c are not allowed on a push" ;;
esac
[ "$2" = push ] || deny "the command must be git push, with no word between git and push"
shift 2

case "$1" in
  -u | --set-upstream) shift ;;
esac

case "$1" in
  "") deny "a push needs origin and a task/ branch" ;;
  -*) deny "the only option allowed before origin is -u or --set-upstream" ;;
  origin) ;;
  *) deny "the remote must be origin" ;;
esac
shift

[ $# -gt 0 ] || deny "a push needs a task/ branch after origin"
[ $# -eq 1 ] || deny "nothing may follow the task/ branch; a single refspec only"

# Split <src>[:<dst>]. Without a colon the destination is the source.
REF="$1"
case "$REF" in
  *:*) SRC="${REF%%:*}"; DST="${REF#*:}" ;;
  *) SRC="$REF"; DST="$REF" ;;
esac

case "$SRC" in
  task/?*) ;;
  *) deny "the source must be a task/<name> branch" ;;
esac

# The name's characters need no check of their own here: the per-word check above allows only letters,
# digits, . _ / : and -, and the : split leaves no colon in SRC, so SRC and NAME hold only the allowed set.
NAME="${SRC#task/}"
case "$NAME" in
  *..*) deny "the task/ name may not contain .." ;;
  /* | */) deny "the task/ name may not start or end with /" ;;
esac

[ "$DST" = "$SRC" ] || deny "the destination must equal the source branch"

exit 0
