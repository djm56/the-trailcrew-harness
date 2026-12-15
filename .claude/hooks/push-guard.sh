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
#         is unset; branch.<cur>.pushRemote and remote.pushDefault, when set, are origin; remote.origin.mirror
#         is not true (a mirror remote makes a bare push send every ref). A bare push with
#         push.default=upstream sends to the upstream's name, so the merge check is what keeps it off main.
#       Every form above, bare, HEAD and explicit, is refused when push.followTags is true in the repository's
#       effective config, because it would send annotated tags along and tags stay with the operator. A value
#       that is not a spelling of false counts as true, and so does an empty one.
#   - One extra shape, for a project opened with --add-dir (Claude starts in the harness folder, so a push in the
#     project needs a directory, and cd stays refused): git -C <dir> push ..., with every form above allowed after
#     push exactly as without -C. -C may appear once, directly after git, and push must follow <dir>. <dir> must be
#     an absolute path made of the allowed word characters, with no .. segment and no //, an existing directory,
#     with no symlink at any component, and inside a git work tree; otherwise the call is refused. Every
#     decision then reads that directory: the git calls are gitc (git -C "<dir>"): rev-parse (work tree test,
#     git dir), symbolic-ref (current branch), config reads (cfg, cfg_true, config --get-all remote.origin.push),
#     and show-ref (tag and ref lookup). None reads the hook's own working directory. --git-dir, --work-tree,
#     --namespace, git -c, a second -C and a relative -C stay refused.
#   - Everything else that is a push is refused with a reason: any option other than -u or --set-upstream,
#     a + refspec, a second refspec, a destination other than the source, a remote other than origin, git -c and
#     any git option other than one -C <dir>, any shell operator, quote or expansion, a newline, force, mirror, all, tags, delete and prune. A
#     call outside scope, such as git stash push or git commit -m push, is not judged by this hook.
#     Over-refusal is the design inside scope.
#
# settings.json and this hook. settings.json pre-allows only the plain forms, each a rule that starts with the
# words git push: Bash(git push origin:*), Bash(git push -u origin:*), Bash(git push) and Bash(git push -u). Every
# command those rules match starts git push, so it is always in this hook's scope and always judged here. No git -C
# form is pre-allowed: a git -C <dir> push is judged by this hook and then reaches the operator's permission prompt
# (in auto mode, the classifier). That is deliberate (2026-12-11, step 6.1). In a Claude Code rule, * matches any
# text, spaces included, so an allow rule such as Bash(git -C * push origin:*) also matched
# git -C <dir> -c core.fsmonitor=<program> status push origin, or git -C <dir> clean -fdx . push origin. This hook
# does not judge those (push is not the subcommand there), so the rule pre-approved commands nobody checked. The
# rule therefore holds in every settings scope Claude Code merges, not only this project's settings.json: the
# project's .claude/settings.local.json, the user's ~/.claude/settings.json and managed settings too, because an
# allow rule in any of them pre-approves the command. In each of them, no Bash allow rule may match a git command
# whose subcommand is not fixed. The complete rule is the allow-rule rule in INSTALL.md, section 3. It covers:
#   - a * before the rule's end, except one trailing :* (or space and *) after a fixed subcommand;
#   - a bare Bash allow entry (Bash with no parentheses allows every command);
#   - a rule beginning Bash(git -, Bash(git:*) or Bash(git *), and a wrapped spelling such as Bash(env git ...),
#     Bash(command git ...), Bash(sudo git ...) or Bash(xargs git ...). A rule on a git global option, such as
#     Bash(git --no-pager:*) or Bash(git -c:*), matches git --no-pager -c alias.zz=!./p zz push origin, which this
#     hook leaves unjudged just as it does the git -C examples;
#   - a push rule starts with the words git push. A git -C <dir> push is never pre-allowed, in any file: it is
#     answered at the operator's prompt. The obvious rule to add, Bash(git -C * push origin:*), is the one above.
# run-hook-tests.sh checks part of this against the repository's settings.json and settings.local.json (when it
# exists), and checks that no allow rule matches the git -C examples. User and managed settings are outside it and
# unchecked, so the written rule is the only control there.
# The deny list names the protected branches and the force options in their plain prefix spellings, with and
# without git -C *. A deny rule does not catch the other spellings above; this hook does. The git -C * deny rules
# over-match in the safe direction: the * lets them refuse any git -C command whose later text reads, for example,
# push origin main, such as a commit message. That costs a reworded message, never a push. Each of these rules
# ends in a plain * (Bash(git -C * push origin main*)), not :*, after Claude Code warned about the :* form. The
# trailing * also matches longer words, so main* refuses a branch named mainline and develop* one named
# development. That is the safe direction too.
#
# Failing closed for pushes:
#   When jq or tr is missing, the input is not a JSON object, or a tr call fails, the checks cannot run. The
#   hook then refuses the call when its raw text holds git and push, each as a whole word, or holds a JSON unicode
#   escape of a printable ASCII character (backslash u 00, then 2 to 7, then a hex digit), and exits 0 for any
#   other call. This is a deliberate change from the 2026-12-04 fail-open decision, scoped to pushes only: the
#   operator asked for protected branches to stay protected, and this hook is the main control for pushes. The
#   other hooks keep their fail-open behaviour. Empty input exits 0 with nothing written.
#   The raw text is JSON as written, so the word test treats a backslash and one letter directly before a word
#   as a boundary: a newline, tab or carriage return in a multi-line command is the two characters backslash and
#   n, t or r, and without that rule echo x then a newline then git push would hide. The unicode-escape refusal
#   is there because jq would decode such an escape into git or push while the word test cannot; Claude Code
#   writes printable ASCII as itself, so it costs no real command.
#   What this path does not do, so nobody leans on it:
#     - It never allows a push on its merits. Every call that names git and push is refused, including a plain
#       task-branch push, until jq and tr are installed. The fix is to install them, not to change this.
#     - It over-refuses: a commit message, an echo, or a non-Bash tool call (a Write whose content holds both words)
#       is refused, and so is any text with a backslash and a letter before git or push.
#     - It sees only the words. A push assembled by the shell is not seen: git${IFS}push, $g push, a quoted
#       fragment such as g"i"t, a script, alias or make target that runs the push. The jq path has the same
#       gaps (see Known limitations). A hook that cannot run is not a control for those either.
#     - It does not read git config, so it cannot tell a bare push that mirrors every ref from a plain one; it
#       refuses all of them by refusing all pushes.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr, and exits 2. That is
# the shape orchestrator-guard.sh and gh-guard.sh use, so the reason reaches the model whichever channel
# Claude Code reads. Every reason, the fail-closed ones too, starts with "push-guard: ", added once in refuse(),
# so the operator can tell which guard refused a call.
#
# Known limitations. This hook is a guard against accidental pushes, not a sandbox against deliberate evasion.
#   - A split-quoted spelling such as g"i"t is not recognised by the scope test. Whether Claude Code's permission
#     rules admit that spelling has not been verified.
#   - A git or push word built by the shell, such as git${IFS}push or $g push, is not recognised by the scope
#     test, which reads the text before the shell expands it. Open, deferred to the mission DEBRIEF.
#   - A value containing a space or a quote, and any value-taking git option not in the value-option arm of the
#     scope loop, takes the call out of scope. Such a call is not pre-allowed by settings.json and reaches the
#     operator's permission prompt.
#   - Git settings and environment are read only as listed above. pushInsteadOf, remote.origin.pushurl,
#     GIT_CONFIG_* environment variables and other settings that move where origin points are not checked; they
#     change the repository pushed to, not the branch name that is checked.
#   - The symlink test covers the components of <dir> as written; a symlink inside the repository, or a git
#     directory redirected by a .git file or by environment, is not examined.
#   - The checks run in the .cwd of the hook input, or in <dir> for git -C <dir> push. Claude Code documents that field as following Claude's working
#     directory, including after a cd in an earlier call, so it should be the directory the push runs in. That is
#     the documented behaviour, not something tested against a live session. If the two ever differed, a HEAD
#     push or a bare push would be judged against the wrong repository's branch and config; an explicit
#     origin <branch> push would not, because its checks read only the command text, apart from the tag
#     lookup and push.followTags.
#   - --set-upstream is not pre-allowed by settings.json and reaches the operator's permission prompt. Nor is any
#     git -C form, so a git -C <dir> push that this hook allows still asks the operator.
#   - A command that starts git -C <dir> (or git with any other global option) and has a subcommand other than push
#     is out of scope, even when the word push appears later in it: git -C <dir> status push origin, git -C <dir>
#     stash push. This hook passes those unjudged, so no settings file in any scope may pre-allow a rule that
#     matches them (see settings.json and this hook, above). run-hook-tests.sh pins both halves: the hook passes
#     them, and no allow rule in settings.json or settings.local.json matches them.
#   - Code that git itself runs during an allowed push is not examined. A pre-push hook (.git/hooks/pre-push, or
#     wherever core.hooksPath points), core.sshCommand, a credential helper or remote.origin.receivepack can run
#     any program while the push runs, and that program could push to a protected branch itself. This hook judges
#     the command text and the branch and push settings listed above, not the repository's hooks or programs.
#     With git -C, the repository can be any work tree on disk the caller can name, not only this project, so
#     the operator's prompt for a git -C push is where an unfamiliar repository is caught.
#   - Pre-push hooks. git push runs the pre-push hook of the repository (.git/hooks/pre-push, or the file that
#     core.hooksPath names) outside every guard. That hook can run any program, a push to a protected branch
#     included, and this hook does not see it. write-guard.sh refuses planting a hook by any route it reads: an Edit,
#     Write or Bash write into a .git path, a hard link or symlink into .git, and a command that sets core.hooksPath.
#     Its known limitations are listed in the header of write-guard.sh and are not repeated here. A hook already in
#     place is not refused by either guard.

# ALLOWED: the forms every refusal points back to.
ALLOWED="Allowed: git push [-u|--set-upstream] origin <branch> for a branch that is not protected; git push origin HEAD while HEAD is on a branch that is not protected; a bare git push on a branch that tracks origin under its own name. Any of these may start with git -C <absolute path of a git work tree>, used once, for a project opened with --add-dir. Protected branches (main, master, staging, development, develop) are never pushed. Merges and other pushes stay with the operator."

# refuse <reason>: refuse the call. The reason goes out as a permissionDecision "deny" object on stdout and to
# stderr, and the hook exits 2. jq builds the object; without jq a fixed reason is printed instead.
refuse() {
  # Every refusal, fail-closed ones included, passes through here, so this one prefix names the guard in all of them.
  msg="push-guard: $1"
  if ! { command -v jq >/dev/null 2>&1 && jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'; }
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"push-guard: a git push was refused; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

# deny <reason>: refuse a push with the reason and the allowed forms.
deny() {
  refuse "$1. $ALLOWED"
}

# raw_has_word <word>: 0 when the raw input text holds <word> as a whole word. It uses only the shell's own
# pattern matching, so it runs without jq or tr. The text is padded with spaces so a word at either end still has
# a boundary. A character outside letters, digits, _ and - counts as a boundary, so a path such as /usr/bin/git and
# a quote around the word both count. The raw text is JSON as written, where a newline, tab or carriage return is
# the two characters backslash and n, t or r. So a backslash and one letter directly before the word also count as a
# boundary: in echo x\ngit push the n belongs to the escape, not to the word. This over-refuses a literal backslash
# and letter before git, which is the safe direction.
raw_has_word() {
  case " $INPUT " in
    *[!A-Za-z0-9_-]"$1"[!A-Za-z0-9_-]*) return 0 ;;
    *\\[A-Za-z]"$1"[!A-Za-z0-9_-]*) return 0 ;;
  esac
  return 1
}

# raw_names_push: 0 when the raw input text may hold a git push. That is: git and push each as a whole word
# (raw_has_word), or a JSON unicode escape of a printable ASCII character (backslash, u, 00, then 2 to 7, then a hex
# digit). The second case is how git or push could be spelled so the word test does not see it, and jq would decode
# it. Claude Code writes printable ASCII as itself, so no real command carries such an escape.
raw_names_push() {
  case "$INPUT" in
    *\\u00[2-7][0-9A-Fa-f]*) return 0 ;;
  esac
  raw_has_word git && raw_has_word push
}

# failsafe <note>: the checks cannot run. A call whose raw text holds git and push is refused; any other call
# passes, with a note on stderr.
failsafe() {
  if raw_names_push; then
    refuse "could not finish its check ($1), and the call may be a git push, so it is refused until the check can run. Install jq and tr. $ALLOWED"
  fi
  printf '[push-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

# protected_name <name>: 0 when <name>, read as a branch name, is a protected branch. The name is case-folded, and
# a refs/heads/ or heads/ prefix is dropped first, because git reads both as the branch. Uses tr, so it runs only
# after the tr check has passed. A tr that fails here counts as protected, so the call is refused.
protected_name() {
  n="$(printf '%s' "$1" | tr 'A-Z' 'a-z')" || return 0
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

# use_dir <dir>: the directory of a git -C <dir> push. It must be an absolute path with no .. segment and no //,
# an existing directory, with no symlink at any component, and inside a git work tree. On success CWD becomes
# <dir>, so every later read (gitc, need_repo, cfg, cfg_true) runs against it and never against the hook's own
# working directory. Refuses otherwise. A symlinked component is refused because it would let the checked path
# and the pushed repository differ; a project reached through a symlink must be named by its real path.
use_dir() {
  d="$1"
  case "$d" in
    /*) ;;
    *) deny "the git -C directory must be an absolute path" ;;
  esac
  case "$d" in
    *//*) deny "the git -C directory may not hold //" ;;
  esac
  case "$d/" in
    */../*) deny "the git -C directory may not hold a .. segment" ;;
  esac
  [ -d "$d" ] || deny "the git -C directory does not exist or is not a directory"
  # Walk the components from the root, so a symlink anywhere on the path is seen. set -f is on, so the
  # unquoted split does not glob; set -- here changes only this function's own parameters.
  oldifs="$IFS"
  IFS=/
  set -- $d
  IFS="$oldifs"
  p=""
  for seg do
    [ -n "$seg" ] || continue
    p="$p/$seg"
    [ ! -L "$p" ] || deny "the git -C directory has a symlink in its path ($p), so it is refused"
  done
  CWD="$d"
  [ "$(gitc rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || deny "the git -C directory is not inside a git work tree"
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

# cfg_true <key>: 0 when <key> is set and is not a spelling of false. Git reads false, no, off and 0 as false and
# true, yes, on and 1 as true. A key with no value is true, and git config --get prints the same empty text for it
# as for an empty value, which git reads as false. The two cannot be told apart here, so an empty value counts as
# true: the safe direction. Any value that is not a false spelling counts as true, and a config read that fails for
# a reason other than the key being unset (exit status 1) counts as true as well.
cfg_true() {
  v="$(gitc config --get "$1" 2>/dev/null)"
  rc=$?
  [ "$rc" -eq 1 ] && return 1
  [ "$rc" -eq 0 ] || return 0
  v="$(printf '%s' "$v" | tr 'A-Z' 'a-z')" || return 0
  case "$v" in
    false | no | off | 0) return 1 ;;
  esac
  return 0
}

# follow_tags_check: refuse every push form when push.followTags is on. followTags sends the annotated tags
# reachable from the pushed branch along with it, and tags stay with the operator.
follow_tags_check() {
  ! cfg_true push.followTags || deny "push.followTags is true, so the push would also send tags; tags stay with the operator"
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
  follow_tags_check
  exit 0
}

# bare_push: a push with no refspec. Git picks the destination from push.default and the upstream, so each of
# those is checked here, with remote.origin.mirror (a mirror remote makes a bare push send every ref) and
# push.followTags. Exits 0 only when every check holds.
bare_push() {
  need_repo
  current_branch
  protected_name "$CUR" && deny "HEAD is on the protected branch $CUR"
  ! cfg_true remote.origin.mirror || deny "remote.origin.mirror is set, so a bare push would send every ref, protected branches included"
  follow_tags_check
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
  -c) deny "git -c is not allowed on a push" ;;
  -C)
    # The one extra shape: git -C <absolute directory> push. -C may appear once and nothing may sit between
    # the directory and push. use_dir validates the directory and points every later git read at it.
    [ -n "${3-}" ] || deny "git -C needs an absolute directory"
    case "${4-}" in
      -C | -c) deny "git -C may appear only once, and git -c is not allowed on a push" ;;
      push) ;;
      *) deny "the command must be git -C <absolute directory> push, with no word between the directory and push" ;;
    esac
    use_dir "$3"
    shift 3
    set -- git "$@"
    ;;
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
LC="$(printf '%s' "$SRC" | tr 'A-Z' 'a-z')" || deny "the branch name could not be case-folded, so it could not be checked"
case "$LC" in
  refs/* | heads/*) deny "the branch name may not start with refs/ or heads/" ;;
esac

# A tag, or a ref directly under refs/, with the same name would be chosen by git ahead of the branch. Tags and
# other refs stay with the operator, so the push is refused.
need_repo
follow_tags_check
if gitc show-ref --verify --quiet "refs/tags/$SRC" || gitc show-ref --verify --quiet "refs/$SRC"; then
  deny "$SRC also names a tag or a ref under refs/, so git would not push the branch; tags and other refs stay with the operator"
fi

exit 0
