#!/bin/sh
#
# push-guard.sh
#
# Refuses a git push to a protected branch, and refuses every push that the plain forms below do not cover.
# Any other branch may be pushed to origin. The protected branches are main, master, staging, development and
# develop.
#
# A push may never name a protected branch, in any letter case and in any spelling git accepts: main,
# refs/heads/main, heads/main, HEAD:main, task/x:main, task/x:refs/heads/main, +task/x:main. A HEAD push or a
# bare push is refused while HEAD is on a protected branch. Merges stay with the operator: gh pr merge is denied
# in .claude/settings.json, and gh-guard.sh refuses it for every agent.
#
# PreToolUse, registered in .claude/settings.json on Bash. It applies to every caller, the main thread and
# subagents alike.
#
# What it does:
#   - Scope: the command text is cut into tokens at whitespace and at shell operators, substitutions,
#     braces and quotes (the character set is the tr call in the scope test). A call is in scope when a
#     token git (or a token ending in /git) is followed by a token push, with only git global options
#     between them: a token starting with -, or the single value word of an option in the value-option
#     arm of the scope loop. Anything else exits 0 with no output.
#   - Allowed shapes. The command must be exactly one simple command: no shell syntax, quotes, expansions
#     or newline. The forms are:
#       git push [-u|--set-upstream] origin <branch>
#       git push [-u|--set-upstream] origin <branch>:<same branch>
#         <branch> is not protected, is made of letters, digits, . _ / and -, has no .. and no //, neither starts
#         nor ends with /, and does not start with refs/ or heads/ in any case. It may be task/*, copilot/* or any
#         other name. It is refused when a tag, or a ref directly under refs/, has the same name, because git
#         would not then choose the branch.
#       git push [-u|--set-upstream] origin HEAD
#         Allowed when HEAD is on a branch and that branch is not protected. git names the destination after
#         the current branch, so an upstream that points elsewhere does not redirect it (checked by dry run).
#       git push [-u|--set-upstream] [origin]     (bare: no refspec)
#         Allowed only when all of these hold: HEAD is on a branch that is not protected; branch.<cur>.remote
#         is origin and branch.<cur>.merge is refs/heads/<cur>, so the upstream is the branch of the same name;
#         push.default is unset, simple, current or upstream (matching and nothing are refused); remote.origin.push
#         is unset; branch.<cur>.pushRemote and remote.pushDefault, when set, are origin. A bare push with
#         push.default=upstream sends to the upstream's name, so the merge check is what keeps it off main.
#   - Everything else that is a push is refused with a reason: any option other than -u or --set-upstream,
#     a + refspec, a second refspec, a destination other than the source, a remote other than origin, git -C and
#     git -c, any shell operator, quote or expansion, a newline, force, mirror, all, tags, delete and prune. A
#     call outside scope, such as git stash push or git commit -m push, is not judged by this hook.
#     Over-refusal is the design inside scope.
#
# settings.json allows the plain forms and denies the protected names in their plain prefix spellings. Its
# deny list is a prefix match and does not catch the other spellings above; this hook does.
#
# Failing closed for pushes:
#   When jq or tr is missing, the input is not a JSON object, or a tr call fails, the checks cannot run. The
#   hook then refuses the call when its raw text holds git and push, each as a whole word, and exits 0 for any
#   other call. This is a deliberate change from the 2026-12-04 fail-open decision, scoped to pushes only: the
#   operator asked for protected branches to stay protected, and this hook is the main control for pushes. The
#   other hooks keep their fail-open behaviour. The fail-closed path over-refuses (a commit message that holds
#   both words is refused without jq), and it reads the JSON text as written, so a JSON escape such as git
#   is not seen. The fix is to install jq and tr, not to change this behaviour.
#   Empty input and a tool other than Bash exit 0 with nothing written.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr, and exits 2. That is
# the shape orchestrator-guard.sh and gh-guard.sh use, so the reason reaches the model whichever channel
# Claude Code reads.
#
# Known limitations. This hook is a guard against accidental pushes, not a sandbox against deliberate evasion.
#   - A split-quoted spelling such as g"i"t is not recognised by the scope test. Whether Claude Code's permission
#     rules admit that spelling has not been verified.
#   - A value containing a space or a quote, and any value-taking git option not in the value-option arm of the
#     scope loop, takes the call out of scope. Such a call is not pre-allowed by settings.json and reaches the
#     operator's permission prompt.
#   - Git settings and environment are read only as listed above. pushInsteadOf, GIT_CONFIG_* environment
#     variables, and push.followTags (which pushes annotated tags reachable from the branch) are not checked.
#   - --set-upstream is not pre-allowed by settings.json and reaches the operator's permission prompt.

# ALLOWED: the forms every refusal points back to.
ALLOWED="Allowed: git push [-u|--set-upstream] origin <branch> for a branch that is not protected; git push origin HEAD while HEAD is on a branch that is not protected; a bare git push on a branch that tracks origin under its own name. Protected branches (main, master, staging, development, develop) are never pushed. Merges and other pushes stay with the operator."

# refuse <reason>: refuse the call. The reason goes out as a permissionDecision "deny" object on stdout and to
# stderr, and the hook exits 2. jq builds the object; without jq a fixed reason is printed instead.
refuse() {
  msg="$1"
  if ! { command -v jq >/dev/null 2>&1 && jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'; }
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"A git push was refused; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

# deny <reason>: refuse a push with the reason and the allowed forms.
deny() {
  refuse "$1. $ALLOWED"
}

# raw_names_push: 0 when the raw input text holds git and push, each as a whole word. It is the check that runs
# without jq or tr, so it uses only the shell's own pattern matching. The text is padded with spaces so a word at
# either end still has a boundary. A character outside letters, digits, _ and - counts as a boundary, so a path
# such as /usr/bin/git and a quote around the word both count.
raw_names_push() {
  t=" $INPUT "
  case "$t" in
    *[!A-Za-z0-9_-]git[!A-Za-z0-9_-]*) ;;
    *) return 1 ;;
  esac
  case "$t" in
    *[!A-Za-z0-9_-]push[!A-Za-z0-9_-]*) return 0 ;;
  esac
  return 1
}

# failsafe <note>: the checks cannot run. A call whose raw text holds git and push is refused; any other call
# passes, with a note on stderr.
failsafe() {
  if raw_names_push; then
    refuse "push-guard could not finish its check ($1), and the call may be a git push, so it is refused until the check can run. Install jq and tr. $ALLOWED"
  fi
  printf '[push-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

# protected_name <name>: 0 when <name>, read as a branch name, is a protected branch. The name is case-folded, and
# a refs/heads/ or heads/ prefix is dropped first, because git reads both as the branch. Uses tr, so it runs only
# after the tr check has passed.
protected_name() {
  n="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  case "$n" in
    refs/heads/*) n="${n#refs/heads/}" ;;
    heads/*) n="${n#heads/}" ;;
  esac
  case "$n" in
    main | master | staging | development | develop) return 0 ;;
  esac
  return 1
}

# gitc <args>: git run in the call's working directory. Only read commands are run through it.
gitc() {
  git -C "$CWD" "$@"
}

# need_repo: the checks read the repository, so a call whose working directory holds none is refused. The
# push itself would fail there too, but the checks cannot be made, so the call does not pass on that account.
need_repo() {
  gitc rev-parse --git-dir >/dev/null 2>&1 || deny "the push checks could not read a git repository at the call's working directory"
}

# cfg <key>: the value git reads for <key>, or nothing when the key is unset.
cfg() {
  gitc config --get "$1" 2>/dev/null
}

# current_branch: sets CUR to the branch HEAD is on. A detached HEAD refuses: there is no branch to push.
current_branch() {
  full="$(gitc symbolic-ref -q HEAD 2>/dev/null)"
  case "$full" in
    refs/heads/?*) CUR="${full#refs/heads/}" ;;
    *) deny "HEAD is not on a branch, so there is no branch to push" ;;
  esac
}

# head_push: git push origin HEAD. Allowed when HEAD is on a branch that is not protected. Git names the
# destination after that branch, so the upstream does not change where it goes.
head_push() {
  need_repo
  current_branch
  protected_name "$CUR" && deny "HEAD is on the protected branch $CUR"
  exit 0
}

# bare_push: a push with no refspec. Git picks the destination from push.default and the upstream, so each of
# those is checked here. Exits 0 only when every check holds.
bare_push() {
  need_repo
  current_branch
  protected_name "$CUR" && deny "HEAD is on the protected branch $CUR"
  [ "$(cfg "branch.$CUR.remote")" = origin ] || deny "the current branch $CUR does not track origin, so a bare push has no known destination"
  [ "$(cfg "branch.$CUR.merge")" = "refs/heads/$CUR" ] || deny "the upstream of $CUR is not the branch of the same name on origin, so a bare push could go to another branch"
  PD="$(cfg push.default)"
  case "$PD" in
    "" | simple | current | upstream) ;;
    *) deny "push.default is $PD; a bare push needs it unset or set to simple, current or upstream" ;;
  esac
  [ -z "$(gitc config --get-all remote.origin.push 2>/dev/null)" ] || deny "remote.origin.push is set, so a bare push could go somewhere other than origin"
  PR="$(cfg "branch.$CUR.pushRemote")"
  [ -z "$PR" ] || [ "$PR" = origin ] || deny "branch.$CUR.pushRemote is $PR, not origin"
  PRD="$(cfg remote.pushDefault)"
  [ -z "$PRD" ] || [ "$PRD" = origin ] || deny "remote.pushDefault is $PRD, not origin"
  exit 0
}

# Entry point. Each check below either passes, refuses, or hands over to failsafe when it cannot run.
INPUT="$(cat)"
[ -n "$INPUT" ] || exit 0
command -v jq >/dev/null 2>&1 || failsafe "jq not found on PATH"
command -v tr >/dev/null 2>&1 || failsafe "tr not found on PATH"
printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1 || failsafe "hook input is not a JSON object"

TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
[ "$TOOL" = Bash ] || exit 0
CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0
# The working directory of the call. The reads of git config and refs run there. Without one, the hook's own
# directory is used.
CWD="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
[ -n "$CWD" ] || CWD=.

# Scope test. set -f stops pathname expansion. The command text is cut into tokens at whitespace and at
# the shell operators, substitution characters, braces and quotes, so a push hidden behind ; & | ( ) $ `
# or a quote is still seen. \042 is ", \047 is ' and \140 is a backtick.
set -f
TOKS="$(printf '%s' "$CMD" | tr ';&|()<>$`{}\042\047\140' ' ')" || failsafe "tr failed on the command text"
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

# Shape: git push, then an optional -u or --set-upstream, then origin and at most one refspec. With no
# remote and no refspec, the push is bare.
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
  "") bare_push ;;
  -*) deny "the only option allowed before origin is -u or --set-upstream" ;;
  origin) shift ;;
  *) deny "the remote must be origin" ;;
esac

[ $# -gt 0 ] || bare_push
[ $# -eq 1 ] || deny "nothing may follow the branch; a single refspec only"

REF="$1"
case "$REF" in
  HEAD) head_push ;;
esac

# Split <src>[:<dst>]. Without a colon the destination is the source.
case "$REF" in
  *:*) SRC="${REF%%:*}"; DST="${REF#*:}" ;;
  *) SRC="$REF"; DST="$REF" ;;
esac

# Protected names first, so a protected destination is named as such in any spelling.
protected_name "$SRC" && deny "$SRC is a protected branch, and a protected branch is never pushed"
protected_name "$DST" && deny "$DST is a protected branch, and a protected branch is never pushed"

[ "$DST" = "$SRC" ] || deny "the destination must equal the source branch"

case "$SRC" in
  "") deny "a push needs a branch name" ;;
  HEAD) deny "HEAD takes no destination; use git push origin HEAD" ;;
  -*) deny "a branch name may not start with -" ;;
  /* | */ | *//*) deny "the branch name may not start or end with / or hold //" ;;
  *..*) deny "the branch name may not contain .." ;;
esac

# The name's characters need no check of their own here: the per-word check above allows only letters,
# digits, . _ / : and -, and the : split leaves no colon in SRC, so SRC holds only the allowed set.
LC="$(printf '%s' "$SRC" | tr 'A-Z' 'a-z')"
case "$LC" in
  refs/* | heads/*) deny "the branch name may not start with refs/ or heads/" ;;
esac

# A tag, or a ref directly under refs/, with the same name would be chosen by git ahead of the branch. Tags and
# other refs stay with the operator, so the push is refused.
need_repo
if gitc show-ref --verify --quiet "refs/tags/$SRC" || gitc show-ref --verify --quiet "refs/$SRC"; then
  deny "$SRC also names a tag or a ref under refs/, so git would not push the branch; tags and other refs stay with the operator"
fi

exit 0
