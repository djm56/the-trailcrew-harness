#!/bin/sh
#
# write-guard.sh
#
# Refuses the ways an agent can plant code that git or the shell then runs outside every other guard. The
# pre-allowed git commands run repository hooks (git commit runs pre-commit, git switch and git checkout run
# post-checkout, git merge and git pull run post-merge, git push runs pre-push), so a hook planted in a repository
# runs with no prompt. Three holes are closed here, all as refusals:
#   1. A write into a git directory: any Edit, Write, MultiEdit or NotebookEdit on a path with a .git component
#      (.git/hooks/*, .git/config, anything inside it), and any Bash command that writes to such a path.
#   2. Setting core.hooksPath: any git config or git -c that names hooksPath, in any letter case, and any write of
#      hooksPath into a file.
#   3. Two actions that write or run things through a command the permission rules allow: find with -exec,
#      -execdir, -ok, -okdir, -delete, -fprint, -fprint0, -fprintf or -fls, and git with --output (git log, git diff
#      and git show write the diff to a file).
#
# PreToolUse, registered in .claude/settings.json on Edit|Write|MultiEdit|NotebookEdit|Bash, as its own entry. It
# applies to every caller, the orchestrator and every specialist alike. It does not read agent_type or agent_id:
# the operator chose "every caller", and a guard that trusts the caller's name can be talked round.
#
# What it refuses, by tool:
#   File tools (Edit, Write, MultiEdit, NotebookEdit). The path comes from tool_input.file_path, and from
#     tool_input.notebook_path when present. A relative path is read against the .cwd of the hook input (the
#     hook's own directory when .cwd is absent). The path is judged three ways, and refused when any shows a
#     component equal to .git, in any letter case: lexically with . and .. resolved; physically, by following
#     every symlink that exists (the deepest existing ancestor with cd -P, and a symlink in the last component
#     with readlink, also when it points at a file that does not exist yet); and the lexical result physically.
#     So /p/src/../.git/hooks/x, a relative ../.git/x, ./link/pre-commit where link is a symlink to .git/hooks,
#     and a dangling symlink whose target sits in .git are all refused. A path that merely names .github,
#     .gitignore or foo.git is not a .git component and passes. A path that goes into .git and comes out again
#     (/p/.git/../src/a.js) resolves to /p/src/a.js and passes.
#   Bash. The command is read the way gh-guard.sh reads one (see Design). It is refused when:
#     - a write-capable command has a target with a .git component. The write-capable commands are cp, mv, ln,
#       install, tee, touch, mkdir, mkfifo, mknod, chmod, chown, chgrp, dd, rsync, scp, curl, wget, tar, unzip,
#       cpio, patch, truncate and sftp. For cp, mv, install, rsync and scp the target is the last non-option word,
#       and the word after -t or in --target-directory=; for every other one, any word counts, as does the text
#       after an = (dd of=.git/x). Any redirect (> >> >| &> <> n>) whose target has a .git component is refused too,
#       whatever command it is on (echo x > .git/hooks/pre-push). A redirect to /dev/null, /dev/stderr, /dev/stdout
#       or /dev/tty, and a descriptor copy such as 2>&1, is not a write.
#     - the working directory (.cwd) is inside a .git directory, or the command does cd or pushd into one, and the
#       command then writes anything: a write-capable command, a redirect other than the ones above, a runner,
#       or a git command that writes a named path. A relative target in a .git directory names no .git, so the
#       directory is judged instead. The Bash tool keeps its working directory between calls, so a cd .git/hooks in
#       one call makes the next call's cp x pre-commit the thing refused.
#     - a write-capable command's target resolves, through an existing symlink, into a .git directory (the
#       physical check above, run on every target and redirect target the scanner collects, whether or not the
#       command names .git).
#     - a git command names hooksPath: any git word equal to config, -c (or -cNAME=VALUE), or --config-env, in a
#       command that also holds hookspath or core.hooks in any letter case. This covers git config core.hooksPath
#       x, git config --get core.hooksPath, git -c core.hooksPath=x commit, git -C d config --global core.hookspath
#       x and --config-env=core.hooksPath=VAR. A command that holds hookspath and writes a file (a redirect or a
#       write-capable command) is refused as well, whatever its command word: printf '[core]\n hooksPath=x' > f.
#       A git config key built from an expansion (git config core.$k x, git -c "$k=x" ...) is refused, since it can
#       be hooksPath.
#     - a git command that writes a path it is given (init, clone, checkout-index, archive, format-patch, bundle,
#       worktree, submodule, apply, am), or git config without a read flag (--get*, --list, -l, --show-origin),
#       names a .git component in any argument.
#     - find has any of the actions above, as a word, whatever the path or the other words. Wrapped spellings are
#       seen: every word after env, command, xargs, nohup, nice, time, exec, builtin, setsid, stdbuf, ionice,
#       timeout, sudo, doas and busybox is judged as a command word, so env find . -delete, command find . -exec x
#       and xargs find -fprint f are refused. -exec, -execdir, -ok and -okdir run a program with the files found
#       as its arguments: find . -exec git ... is refused for being a find -exec, and the git is never reached.
#     - git has --output, --output=..., or an abbreviation of it that git accepts (--out, --outp, --outpu), in any
#       git command and any global option, so git -C d log --output=x, env git diff --output x, command git show
#       --output=x and xargs git log --output=x are refused. git log, git diff and git show without --output pass.
#     - a command that holds .git, hooksPath, a find action or --output, and also a runner (see below).
#   What passes with no refusal, on purpose: find without those actions, git log and git diff without --output,
#   cat .git/HEAD, ls .git/hooks, git config --get of any key other than hooksPath, grep -r x .git, and a commit
#   message or a gh pr body that mentions .git/hooks as quoted text.
#
# Design: a small syntax, read exactly. This copies gh-guard.sh's approach, not its code (gh-guard.sh holds its
# scanner inside the file, so there is nothing to load). A reader of shell that is not the shell can be made to
# disagree with it, so the scanner does not model here-documents, comments, substitutions or braces. It does two
# things instead:
#   1. Trigger. A command that holds none of the following is read only for its write targets (below). The trigger
#      reads text as the shell does before it forms words: a backslash-newline pair is deleted, $ before a quote
#      is dropped, quotes and backslashes are removed, case is folded. A command triggers when it has: a .git path
#      component; hookspath or core.hooks; core. followed by an expansion; a git config or -c key that starts
#      with an expansion; a find action as a word; a word starting --out; ANSI-C quoting with a backslash; a brace
#      expansion ({ then , or .. then }, ignoring nesting, quotes and escapes, as gh-guard.sh does); or a glob that
#      could match the name .git (a component that starts with . or [ and matches, for example .g*, .[g]it, .gi?).
#      A glob that starts with * or ? does not match .git in a default shell (no dotglob) and is not read.
#   2. Subset. A triggered command must be written in the same small syntax gh-guard.sh reads: words;
#      single-quoted text; double-quoted text with no backslash, backtick or $ except $name, $1, the one-character
#      parameters and ${name}; the separators ; & | && || and newline; reserved words; VAR=value prefixes; and the
#      redirections n> n>> n< n<> n>| n>&m n<&m &> &>>. A here-document or here-string, a # outside quotes, a
#      backslash outside single quotes, a backtick, $( ), $[ ], ${...} other than ${name}, ( ), { }, an array
#      subscript before = and a quote left open are refused. The refusal says to put the text in a file (git commit
#      -F <file>, gh --body-file) or in single quotes. What this costs: a command that names .git (or has a brace
#      expansion) and also uses a heredoc, comment, substitution, subshell or brace is refused. Commands that
#      trigger on nothing are not refused for their syntax; they pass unread except for the write targets the
#      scanner can read.
# Inside the subset the scanner cuts the command into simple commands at ; & | and newline, reads the command word
# as the shell does (quoted, a path ending in /name), and judges the words.
#
# Runners. A command word that can start another program from its arguments (sh, bash, zsh, dash, ksh, eval,
# source, ., python, python3, perl, ruby, php, lua, node, deno, bun, awk, gawk, mawk, nawk, sed, gsed, tclsh,
# osascript, ssh, docker, make, npm, npx, yarn, pnpm, trap, at, tmux, screen, systemd-run, unshare, nsenter,
# taskset, vim, vi, nvim, less, man, fish, rbash, csh, tcsh, expect, bwrap, nix-shell, su, runuser, chroot, flock,
# watch, strace, script, parallel and coproc) is refused when the same command holds .git, hooksPath, a find
# action or --output, since what it runs cannot be read. sed and awk are on the list because sed -i, sed w and
# awk's > write files; so sed -n 1p .git/HEAD is refused (cat, head or grep reads the same file). xargs is a
# wrapper, not a runner, but a write-capable command reached through xargs in a command that names .git is refused,
# because the paths it will write arrive on stdin and cannot be read.
#
# Failing closed. A write-capable command, a redirect or a git command that the scanner cannot read in a triggered
# command is refused with the reason. A write-capable command that has an expansion or a glob as a word, in a
# command that names .git, is refused: the word may expand to a .git path. When jq is missing, when the input is not a JSON object, or when awk
# is missing or fails while reading a Bash command, the check cannot finish. The raw text is then tested with the
# shell's own pattern matching (no tools): if it holds a .git component, hookspath, a find action as a word, a
# word starting --out, or a JSON unicode escape of a printable ASCII character (backslash u 00, then 2 to 7,
# then a hex digit), the call is refused with exit 2; any other call passes with a note on stderr. This is the
# gh-guard.sh and push-guard.sh behaviour, and it over-refuses: without jq a Write whose content mentions
# --output or .git/hooks is refused too. The fix is to install jq. An empty input exits 0 with nothing written.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr, and exits 2, the shape
# the other guards use. Every reason, the fail-closed ones too, starts with "write-guard: ", added once in deny().
#
# Known limitations (a guard against accidental and casual planting, not a sandbox):
#   - Text scanning. A path or command word assembled by the shell with no .git text in the command, such as
#     .g$(echo it) or ${a}${b} built from earlier variables, is not recognised. Closing that needs a different kind
#     of control (a wrapper in PATH, or a read-only mount of .git), not a better scanner.
#   - A program run from disk (a script, a make target, a package script) is not read. A script that writes a hook
#     is not seen. make and the interpreters in the runner list are refused only when the command names a risk.
#   - Bash targets are judged for write-capable commands in the list above, and for redirects. A program outside
#     the list that writes to its argument (a compiler with -o, an archiver not listed, git itself through a
#     subcommand not in the git list) is judged only by the .git text it carries, which is refused only for the
#     listed command words and runners.
#   - Symlinks. The physical check follows symlinks that exist when the hook runs. A symlink created earlier in the
#     same command and then written through (ln -s .git/hooks h; echo x > h/pre-commit) is caught only because ln
#     names .git. A symlink created from a name that holds no .git text is not seen until it exists.
#   - Globs and expansions in write targets are judged only in a command that names .git. cp x */pre-commit in a
#     repository where a directory is a symlink into .git is not seen.
#   - Hook configuration reached by another route is not closed: include.path and includeIf in git config (the
#     included file can set hooksPath), GIT_CONFIG_GLOBAL, GIT_CONFIG_COUNT and the other GIT_CONFIG_* variables, a
#     git init --template or init.templateDir (reinitialising a repository copies hooks from the template), and
#     core.fsmonitor, core.sshCommand, diff.external, textconv and filter drivers (out of scope for this mission).
#     A git command naming hookspath is judged; these routes do not name it.
#   - Out of scope for this mission, by the operator's decision (2026-12-14): a hook that already exists in a
#     repository (husky, pre-commit) is not refused and not examined (this guard stops new ones being planted by an
#     agent; it does not stop git running one that is there); specialists may still Edit and Write under
#     .claude/hooks/, .claude/settings*.json and .claude/agents/; and other git config that runs programs
#     (diff.external, textconv, core.fsmonitor, core.sshCommand, filter drivers) is recorded for a follow-up.
#   - Wrapped commands and a "." word. Every word after env, command, xargs and the other wrappers is judged as a
#     command word, so a "." there (env find . -delete) reads as the source command and is refused as a runner. It
#     over-refuses; it never under-refuses.
#   - Settings deny rules (the second layer) cannot express every refusal. No deny rule exists for: a redirect or
#     tee into a path that holds no .git text (a symlink into .git, or the cwd inside .git); a relative path or a
#     cwd inside .git; any spelling of hooksPath other than core.hooksPath and core.hookspath, or a -c that is not
#     the first option; the abbreviations --out, --outp and --outpu; a wrapped command (env, command, xargs, sudo);
#     a find or git word reached through a path, a variable or a quote; dd, rsync, scp, curl, wget, tar, unzip,
#     cpio, patch and truncate writing into .git; a here-document; and the physical symlink check, which is not
#     text. A rule that would name a redirect (* > *.git/*) is left out on purpose: it would also refuse a commit
#     message or a gh body that quotes the text. The deny rules over-block a git --output-indicator-* option
#     (--output*), and cp, mv, ln or install with a .git path as a source (a rule cannot tell source from target).
#     Edit(**/.git/**) and Write(**/.git/**) are the only file-tool rules; MultiEdit and NotebookEdit have none of
#     their own here, and rely on this hook.
#   - Bare repositories. A path such as repo.git/hooks has no component equal to .git and passes.
#   - shopt -s dotglob, and a glob that starts with * or ? but reaches .git through dotglob, are not read.
#   - .cwd. Claude Code documents .cwd as following the shell's working directory. That is the documented
#     behaviour, not something tested against a live session. If it ever differed from the directory the command
#     runs in, a relative target would be judged against the wrong directory.
#   - Claude Code loads hook configuration when a session starts, so this hook judges calls only in sessions
#     started after it was registered.
#   - A command that holds hookspath as plain text is judged only when it also writes a file or runs git config.
#     echo core.hooksPath and grep -r hooksPath docs pass.

# ALLOWED: the form every refusal points back to.
ALLOWED="Allowed: reads of a .git directory (cat, ls, grep, git log, find without -exec/-execdir/-ok/-okdir/-delete/-fprint*/-fls), git log/diff/show without --output, and git config --get of keys other than hooksPath. Git hooks, .git/config and core.hooksPath are changed by the operator."

# deny <reason>: refuse the call with one actionable line.
deny() {
  # The one place the guard is named: every refusal, fail-closed ones included, passes through here.
  msg="write-guard: $1. $ALLOWED"
  if ! command -v jq >/dev/null 2>&1 || ! jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"write-guard: a write was refused; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

# raw_has_tok <text> <token>: 0 when text holds token with a non-word character, or a JSON escape (backslash and one
# letter, the spelling of a newline or tab in raw JSON), directly before it. Uses only the shell's pattern matching.
raw_has_tok() {
  case "$1" in
    *[!A-Za-z0-9_-]"$2"* | *\\[nrtfb]"$2"*) return 0 ;;
  esac
  return 1
}

# raw_risky <text>: 0 when text could hold a .git path, hookspath, a find action or --output. It runs without jq,
# awk or tr, so it reads text as written: a .git component is .git with no name character on either side (so
# .github, .gitignore and x.git are not), hookspath is matched in any letter case, a find action is a word, and
# any word starting --out counts. A JSON unicode escape of a printable ASCII character is refused outright, since
# jq would decode it into text this test cannot see. It over-refuses by design.
raw_risky() {
  t=" $1 "
  case "$t" in
    *\\u00[2-7][0-9A-Fa-f]*) return 0 ;;
    *[!A-Za-z0-9_.-][.][Gg][Ii][Tt][!A-Za-z0-9_.-]* | *\\[nrtfb][.][Gg][Ii][Tt][!A-Za-z0-9_.-]*) return 0 ;;
    *[Hh][Oo][Oo][Kk][Ss][Pp][Aa][Tt][Hh]*) return 0 ;;
    *[Cc][Oo][Rr][Ee][.][Hh][Oo][Oo][Kk][Ss]*) return 0 ;;
  esac
  for tok in -exec -execdir -ok -okdir -delete -fprint -fprint0 -fprintf -fls; do
    case "$t" in
      *[!A-Za-z0-9_-]"$tok"[!A-Za-z0-9_-]* | *\\[nrtfb]"$tok"[!A-Za-z0-9_-]*) return 0 ;;
    esac
  done
  raw_has_tok "$t" "--out" && return 0
  return 1
}

# failsafe <note> [text]: the check cannot run. A call whose text could hold a risk is refused; any other call passes.
failsafe() {
  if raw_risky "${2-$INPUT}"; then
    deny "could not finish its check ($1), and the call may name a .git path, hooksPath, a find action or --output, so it is refused until the check can run. Install jq and awk"
  fi
  printf '[write-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

# has_git_comp <path>: 0 when some component of path is .git, in any letter case. Pure pattern matching.
has_git_comp() {
  case "/$1/" in
    */[.][Gg][Ii][Tt]/*) return 0 ;;
  esac
  return 1
}

# norm <absolute path>: the path with ., empty and .. components resolved lexically. Prints the result.
norm() {
  oldifs="$IFS"
  IFS=/
  set -- $1
  IFS="$oldifs"
  out=""
  for seg do
    case "$seg" in
      "" | .) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$seg" ;;
    esac
  done
  printf '%s' "${out:-/}"
}

# phys <absolute path>: the path with every symlink that exists followed, kernel style (.. after a symlink is the
# symlink target's parent). The deepest existing ancestor is resolved with cd -P and pwd -P; the part below it,
# which does not exist yet, is appended as written. A symlink in the last existing component is followed with
# readlink, so a dangling link resolves to the place a write would create. Prints the result, or ?unreadable when a
# symlink must be followed and readlink is missing (the caller treats that as inside .git).
phys() {
  head="$1"
  tail=""
  while [ -n "$head" ] && [ ! -e "$head" ] && [ ! -L "$head" ]; do
    case "$head" in
      */*) ;;
      *) break ;;
    esac
    tail="/${head##*/}$tail"
    head="${head%/*}"
  done
  [ -n "$head" ] || head=/
  n=0
  base="$head"
  while [ "$n" -lt 40 ]; do
    if [ -L "$base" ]; then
      command -v readlink >/dev/null 2>&1 || { printf '%s' '?unreadable'; return 0; }
      lt="$(readlink "$base")"
      case "$lt" in
        /*) base="$lt" ;;
        *) base="${base%/*}/$lt" ;;
      esac
      n=$((n + 1))
      continue
    fi
    if [ -d "$base" ]; then
      base="$(cd -P "$base" 2>/dev/null && pwd -P)" || base="$head"
    else
      pd="${base%/*}"
      [ -n "$pd" ] || pd=/
      pdp="$(cd -P "$pd" 2>/dev/null && pwd -P)" || pdp="$pd"
      pb="${base##*/}"
      base="${pdp%/}/$pb"
      [ -L "$base" ] && { n=$((n + 1)); continue; }
    fi
    break
  done
  printf '%s%s' "$base" "$tail"
}

# in_git <path>: 0 when path, read against the working directory CWD, has a .git component lexically (. and ..
# resolved), physically (symlinks followed), or physically after the lexical resolution. 1 otherwise.
in_git() {
  ig="$1"
  case "$ig" in
    "~/"*) ig="$HOME/${ig#\~/}" ;;
  esac
  case "$ig" in
    /*) ;;
    *) ig="$CWD/$ig" ;;
  esac
  ign="$(norm "$ig")"
  has_git_comp "$ign" && return 0
  for cand in "$ig" "$ign"; do
    igp="$(phys "$cand")"
    case "$igp" in
      '?unreadable') return 0 ;;
    esac
    has_git_comp "$igp" && return 0
  done
  return 1
}

# The scanner for a Bash command. One awk program, reading the command from the environment variable CMD and the
# working-directory flag from CWDGIT (1 when .cwd is inside a .git directory). It prints nothing when the command is
# fine, or lines of these kinds:
#   D<TAB>reason   the command is refused
#   P<TAB>word     a target of a write-capable command or of an output redirect (checked for symlinks by the shell)
#   C<TAB>word     the target of a cd or pushd
#   W<TAB>1        the command writes something (a write-capable command, or a redirect that is not a /dev sink)
# The program is held in single quotes, so it contains no single quote (\047 stands for one).
AWK_WG='
function found(msg) { print "D\t" msg; exit }
function base(x) { sub(/.*\//, "", x); return x }

# joinc(s): s with each backslash-newline removed, as the shell does before it reads words.
function joinc(s) { gsub(/\\\n/, "", s); return s }

# lowq(s): the text the shell would pass, lower case: line continuations joined, $ before a quote dropped, quotes and
# backslashes removed. Every trigger test reads this, so g"it" and .g\it are read as written by the shell.
function lowq(s) {
  s = joinc(s)
  gsub(/\$[\047"]/, "", s)
  gsub(/[\047"\\]/, "", s)
  return tolower(s)
}

# unq(s): the text the shell would pass for one skeleton word. Quote markers become the quoted text.
function unq(s,   out, p, q) {
  out = ""
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    if (q < p) break
    out = out substr(s, 1, p - 2) QT[substr(s, p + 1, q - p - 1)]
    s = substr(s, q + 1)
  }
  return out s
}

# qdyn(s): true when a double-quoted part of the word holds an expansion ($).
function qdyn(s,   p, q, idx) {
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    if (q < p) break
    idx = substr(s, p + 1, q - p - 1)
    if (QD[idx] && QT[idx] ~ /[$]/) return 1
    s = substr(s, q + 1)
  }
  return 0
}

# dynword(s): the skeleton word s holds an expansion, quoted or not. What it expands to is unknown.
function dynword(s) { return (s ~ /[$]/ || qdyn(s)) }

# globword(s): the skeleton word s holds an unquoted glob character.
function globword(s) { return (s ~ /[*?\[]/) }

# longopt(u, full): u is a long option whose name is a prefix of full, as GNU getopt reads abbreviations.
function longopt(u, full,   n) {
  if (u !~ /^--/) return 0
  n = substr(u, 3)
  sub(/=.*/, "", n)
  return (n != "" && index(full, n) == 1)
}

# has_gitcomp(s): s, split at /, has a component equal to .git (any letter case). Text after an = counts too, so
# of=.git/x and --git-dir=.git are seen.
function has_gitcomp(s,   n, t, k, e) {
  s = tolower(s)
  e = index(s, "=")
  if (e > 0 && has_gitcomp(substr(s, e + 1))) return 1
  n = split(s, t, "/")
  for (k = 1; k <= n; k++) if (t[k] == ".git") return 1
  return 0
}

# brace_expands(s): true when s holds a { that is followed later by a , or .. and then later by a }. Same test as
# gh-guard.sh: it does not model the grammar, so it reads more than the shell expands and never less.
function brace_expands(s) {
  gsub(/\n/, " ", s)
  return (s ~ /[{].*(,|[.][.]).*[}]/)
}

# class_end(t): the position of the ] that closes a bracket expression whose text t starts after the [, or 0 when it
# has none. A leading ! or ^ and a leading ] belong to the set, and the POSIX elements [:name:] [.x.] [=x=] are
# skipped whole.
function class_end(t,   k, ch, e, tp, ln) {
  ln = length(t)
  k = 1
  if (substr(t, k, 1) ~ /[!^]/) k++
  if (substr(t, k, 1) == "]") k++
  while (k <= ln) {
    ch = substr(t, k, 1)
    tp = substr(t, k + 1, 1)
    if (ch == "[" && tp ~ /[:.=]/) {
      e = index(substr(t, k + 2), tp "]")
      if (e > 0) { k += e + 3; continue }
    }
    if (ch == "]") return k
    k++
  }
  return 0
}

# glob_is_name(p, target): true when a component of the glob p could match the name target (".git"). A component
# that starts with * or ? does not match a name that starts with a dot in a default shell, so it is skipped; one
# that starts with a literal . or a [ set is tested. * is any run, ? one character, [...] a set (a POSIX class
# element reads as any one character: more than it says, so it errs toward refusing).
function glob_is_name(p, target,   n, t, k, c, r, i, ch, j, cls) {
  p = tolower(unq(p))
  n = split(p, t, "/")
  for (k = 1; k <= n; k++) {
    c = t[k]
    if (c !~ /[*?\[]/) continue
    if (substr(c, 1, 1) == "*" || substr(c, 1, 1) == "?") continue
    r = "^"
    for (i = 1; i <= length(c); i++) {
      ch = substr(c, i, 1)
      if (ch == "*") r = r ".*"
      else if (ch == "?") r = r "."
      else if (ch == "[") {
        j = class_end(substr(c, i + 1))
        if (j == 0) { r = r "\\["; continue }
        cls = substr(c, i + 1, j - 1)
        if (cls ~ /\[[:.=]/) r = r "."
        else {
          if (substr(cls, 1, 1) == "!") cls = "^" substr(cls, 2)
          r = r "[" cls "]"
        }
        i += j
      }
      else if (ch ~ /[A-Za-z0-9_-]/) r = r ch
      else r = r "\\" ch
    }
    if (target ~ (r "$")) return 1
  }
  return 0
}

# glob_names_git(): true when a word of the raw command is a glob that could match a .git component.
function glob_names_git(   s, nt, t, k) {
  s = lowq(ENVIRON["CMD"])
  gsub(/[\001-\006]/, "?", s)
  nt = split(s, t, /[ \t\n;|&()<>]+/)
  for (k = 1; k <= nt; k++)
    if (t[k] ~ /[*?\[]/ && glob_is_name(t[k], ".git")) return 1
  return 0
}

# find_trigger(): the reason the command must be read in full, or "" when it holds nothing the guard looks for. A
# find action or --output counts only as a word (find -name x-exec does not trigger).
function find_trigger(   s, tl) {
  s = joinc(ENVIRON["CMD"])
  tl = lowq(ENVIRON["CMD"])
  if (tl ~ /(^|[^a-z0-9_.-])\.git($|[^a-z0-9_.-])/) return "it names a .git path"
  if (tl ~ /hookspath|core\.hooks/) return "it names core.hooksPath"
  if (tl ~ /core\.[^ \t]*[$`*?\[{]/) return "it builds a core.* config key from an expansion"
  if (tl ~ /(^|[ \t;|&(])(config|-c)[ \t]+(-[^ \t]+[ \t]+)*[$`]/) return "a git config key comes from an expansion"
  if (tl ~ /(^|[ \t;|&(])-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)($|[ \t;|&)])/) return "it has a find action"
  if (tl ~ /(^|[ \t;|&(])--out/) return "it has --output"
  if (index(s, "$\047") > 0 && index(s, "\\") > 0) return "it has ANSI-C quoting with a backslash, which can spell .git"
  if (brace_expands(s)) return "it has a brace expansion, which can build .git"
  if (glob_names_git()) return "it has a glob that could match .git"
  return ""
}

# refuse(what): the command is not written in the syntax the guard reads. A triggered command is refused; any other
# command is not read further and passes, since nothing in it is refused for its syntax.
function refuse(what) {
  if (trig == "") exit
  found("the command could plant a hook or write a protected thing (" trig ") and uses syntax the guard does not read (" what "); put the text in a file (git commit -F <file>, gh --body-file) or in single quotes, or run the write as its own plain command")
}

# dollar_len(c, i): the length of the expansion at the $ at c[i] when the guard reads it ($name, $1, the one-character
# parameters, ${name}); 0 for anything else ($( ), $[ ], $ before a quote, ${...} with more than a name).
function dollar_len(c, i,   nx, rest, q) {
  nx = substr(c, i + 1, 1)
  if (nx ~ /[A-Za-z_0-9?@*!#$-]/) return 2
  if (nx == "{") {
    rest = substr(c, i + 2)
    q = index(rest, "}")
    if (q > 0 && substr(rest, 1, q - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*$/) return q + 2
  }
  return 0
}

# strip_redirs(s): removes the redirections from the skeleton with their targets, and records each output
# redirection target in RTG[1..nrt] (skeleton form). Output redirections are >, >>, >|, >&file, &>, &>>, <> ; input
# redirections and descriptor copies (>&2, >&-) are removed and not recorded. The array is RTG, not RT: RT is a gawk
# built-in scalar, and using it as an array is a fatal error in gawk that made every command with a redirect fail
# the whole scan (and so pass with a note, or be refused only by the raw text test). A leading digit is a descriptor only as a
# whole word (a1>x is the word a1), as in gh-guard.sh.
function strip_redirs(s,   st, ln, d, m, op, tg) {
  while (match(s, /[0-9]*(&>>|&>|>>|>\||>&|<&|<>|>|<)[ \t]*[^ \t;|&()\n]*/)) {
    st = RSTART; ln = RLENGTH
    m = substr(s, st, ln)
    d = 0
    while (substr(s, st + d, 1) ~ /[0-9]/) d++
    if (d > 0 && st > 1 && substr(s, st - 1, 1) !~ /[ \t;|&\n]/) { st += d; ln -= d; m = substr(m, d + 1) }
    sub(/^[0-9]+/, "", m)
    if (m ~ /^&>>/) op = "&>>"
    else if (m ~ /^&>/) op = "&>"
    else if (m ~ /^>>/) op = ">>"
    else if (m ~ /^>\|/) op = ">|"
    else if (m ~ /^>&/) op = ">&"
    else if (m ~ /^<&/) op = "<&"
    else if (m ~ /^<>/) op = "<>"
    else if (m ~ /^>/) op = ">"
    else op = "<"
    tg = substr(m, length(op) + 1)
    sub(/^[ \t]+/, "", tg)
    if (op != "<" && op != "<&" && !(op == ">&" && tg ~ /^([0-9]+|-)$/)) { nrt++; RTG[nrt] = tg }
    s = substr(s, 1, st - 1) " " substr(s, st + ln)
  }
  return s
}

# devsink(t): the plain text t is a /dev sink that writes nothing a hook could use.
function devsink(t) { return (t == "/dev/null" || t == "/dev/stderr" || t == "/dev/stdout" || t == "/dev/tty") }

# addpath(word): the shell resolves this write target through symlinks. It is recorded once per word. A word holding
# a newline cannot be sent on one line and is refused.
function addpath(u) {
  if (index(u, "\n") > 0) found("a write target holds a newline, which the guard cannot read")
  if (u == "" || (u in SEEN)) return
  SEEN[u] = 1; np++; PATHS[np] = u
}

# wtarget(u, raw): one candidate write target, plain text u and skeleton word raw. Refused when it names a .git
# component, or when it holds an expansion or glob in a command that names .git (it may expand to a .git path).
function wtarget(u, raw) {
  if (has_gitcomp(u)) found("a write-capable command has a target with a .git component (" u "), which could plant a git hook or change .git/config")
  if (trig != "" && (dynword(raw) || globword(raw)))
    found("a write-capable command has an expansion or glob in a word (" u ") in a command that " trig ", so the target cannot be read and may be a .git path")
  addpath(u)
}

BEGIN {
  trig = find_trigger()
  CWDGIT = (ENVIRON["CWDGIT"] == "1")
  # A call made from inside a .git directory is read in full, as if it had named .git.
  if (trig == "" && CWDGIT) trig = "its working directory is inside a .git directory"
  hp =(lowq(ENVIRON["CMD"]) ~ /hookspath|core\.hooks/)

  split("cp mv ln install tee touch mkdir mkfifo mknod chmod chown chgrp dd rsync scp curl wget tar unzip cpio patch truncate sftp", a, " ")
  for (k in a) WRITE[a[k]] = 1
  split("cp mv install rsync scp", a, " ")
  for (k in a) LASTONLY[a[k]] = 1
  # RUN: command words that can start another program or write through their own language.
  split("sh bash zsh dash ksh eval source . python python3 perl ruby php lua node deno bun awk gawk mawk nawk sed gsed tclsh osascript ssh docker make npm npx yarn pnpm trap at tmux screen systemd-run unshare nsenter taskset vim vi nvim less man fish rbash csh tcsh expect bwrap nix-shell su runuser chroot flock watch strace script parallel coproc", a, " ")
  for (k in a) RUN[a[k]] = 1
  # WRAP: command words that run the next command word. Every later word in the segment is judged as a command word.
  split("env command xargs nohup nice time exec builtin setsid stdbuf ionice timeout sudo doas busybox", a, " ")
  for (k in a) WRAP[a[k]] = 1
  # GITW: git subcommands that write a path they are given.
  split("init clone checkout-index archive format-patch bundle worktree submodule apply am", a, " ")
  for (k in a) GITW[a[k]] = 1
  split("then do else if elif while until !", a, " ")
  for (k in a) KEYW[a[k]] = 1
  split("for select case done fi esac [ [[", a, " ")
  for (k in a) SKIPW[a[k]] = 1

  # --- the scanner: words, single and double quotes, and nothing else (see the header) ---
  c = ENVIRON["CMD"]
  gsub(/[\001-\006]/, "?", c)
  n = length(c)
  sk = ""; st = 0; qt = ""; nq = 0
  for (i = 1; i <= n; i++) {
    ch = substr(c, i, 1)
    nx = substr(c, i + 1, 1)
    if (st == 1) {
      if (ch == "\047") { nq++; QT[nq] = qt; QD[nq] = 0; qt = ""; sk = sk "Q\001" nq "\002"; st = 0 }
      else qt = qt ch
      continue
    }
    if (st == 2) {
      if (ch == "\"") { nq++; QT[nq] = qt; QD[nq] = 1; qt = ""; sk = sk "Q\001" nq "\002"; st = 0; continue }
      if (ch == "\\") refuse("a backslash")
      if (ch == "`") refuse("a backtick")
      if (ch == "$") {
        k = dollar_len(c, i)
        if (k == 0) refuse("an expansion other than $name, ${name} or a one-character parameter")
        qt = qt substr(c, i, k); i += k - 1
        continue
      }
      qt = qt ch
      continue
    }
    if (ch == "\\") refuse("a backslash")
    if (ch == "`") refuse("a backtick")
    if (ch == "#") refuse("a comment: a # outside quotes")
    if (ch == "(" || ch == ")") refuse("a ( or ): a subshell, a function body, arithmetic, a case pattern or a substitution")
    if (ch == "{" || ch == "}") refuse("a { or }: a group, brace expansion or ${...}")
    if (ch == "<" && nx == "<") refuse("a here-document or here-string")
    if (ch == "$") {
      k = dollar_len(c, i)
      if (k == 0) refuse("an expansion other than $name, ${name} or a one-character parameter")
      sk = sk substr(c, i, k); i += k - 1
      continue
    }
    if (ch == "\047") { st = 1; qt = ""; continue }
    if (ch == "\"") { st = 2; qt = ""; continue }
    sk = sk ch
  }
  if (st != 0) refuse("a quote left open")
  if (sk ~ /[A-Za-z_][A-Za-z0-9_]*\[/) refuse("an array subscript before =")
  nrt = 0
  sk0 = strip_redirs(sk)

  # Output redirect targets. Refused when one names .git; any other is recorded for the symlink check.
  wrote = 0
  for (r = 1; r <= nrt; r++) {
    u = unq(RTG[r])
    if (devsink(u)) continue
    wrote = 1
    wtarget(u, RTG[r])
  }

  # --- simple commands ---
  s = sk0
  gsub(/&&|\|\|/, "\n", s)
  gsub(/[;|&]/, "\n", s)
  nseg = split(s, seg, "\n")
  runner_seen = 0; cdgit = 0; dyn_cmd = 0

  for (si = 1; si <= nseg; si++) {
    nw = split(seg[si], w, /[ \t]+/)
    j = 1
    while (j <= nw && w[j] == "") j++
    if (j > nw) continue
    while (j <= nw) {
      if (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/) { j++; continue }
      if (w[j] == "function") { j += 2; continue }
      if (w[j] in KEYW) { j++; continue }
      break
    }
    if (j > nw) continue
    if (w[j] in SKIPW) continue
    # A command word that is an expansion or a glob cannot be read.
    if (dynword(w[j]) || globword(w[j])) { dyn_cmd = 1; continue }
    name0 = base(unq(w[j]))
    cend = j
    if (name0 in WRAP) cend = nw
    for (cc = j; cc <= cend; cc++) {
      if (cc > j && (dynword(w[cc]) || globword(w[cc]))) continue
      name = base(unq(w[cc]))
      if (name in RUN) runner_seen = 1

      if (cc == j && (name == "cd" || name == "pushd")) {
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (u ~ /^-/) continue
          if (has_gitcomp(u)) cdgit = 1
          else if (dynword(w[k]) || globword(w[k])) {
            if (trig != "") found("cd or pushd with an expansion or glob in a command that " trig ": the directory may be a .git directory, where a relative write plants a hook")
          }
          else CD[++ncd] = u
        }
      }

      if (name == "find") {
        for (k = cc + 1; k <= nw; k++)
          if (unq(w[k]) ~ /^-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)$/)
            found("find " unq(w[k]) " runs a program or writes or deletes files; find without -exec, -execdir, -ok, -okdir, -delete, -fprint, -fprint0, -fprintf and -fls is allowed")
      }

      if (name == "git") {
        sub_cfg = 0; sub_c = 0; gsub_w = ""
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (u == "--output" || u ~ /^--output=/ || (longopt(u, "output") && length(u) >= 5))
            found("git " u " writes its output to a file; git log, git diff and git show without --output are allowed")
          if (u == "config") sub_cfg = k
          if (u ~ /^-c/ && u !~ /^-C/ || u ~ /^--config-env/) sub_c = k
          if (gsub_w == "" && (u in GITW)) gsub_w = u
        }
        # core.hooksPath. A git config, -c or --config-env that names hooksPath, in any letter case.
        if (hp && (sub_cfg || sub_c))
          found("git config, git -c or --config-env that names core.hooksPath would point git at a directory of hooks, which run on commit, checkout, merge and push")
        # A config or -c key built from an expansion can be hooksPath.
        if (sub_c) {
          kw = (unq(w[sub_c]) == "-c" || unq(w[sub_c]) == "--config-env") ? sub_c + 1 : sub_c
          if (kw <= nw && (dynword(w[kw]) || globword(w[kw])))
            found("a git -c key built from an expansion could be core.hooksPath")
        }
        if (sub_cfg) {
          for (k = sub_cfg + 1; k <= nw; k++) {
            if (unq(w[k]) ~ /^-/) continue
            if (dynword(w[k]) || globword(w[k])) found("a git config key built from an expansion could be core.hooksPath")
            break
          }
        }
        # git config without a read flag, or a git subcommand that writes a path, naming .git.
        rd = 0
        for (k = cc + 1; k <= nw; k++) if (unq(w[k]) ~ /^(--get|--list|-l$|--show-origin)/) rd = 1
        if ((sub_cfg && !rd) || gsub_w != "") {
          for (k = cc + 1; k <= nw; k++)
            if (has_gitcomp(unq(w[k]))) found("git " (gsub_w != "" ? gsub_w : "config") " with a .git path (" unq(w[k]) ") would write inside a git directory")
          if (CWDGIT || cdgit) found("git " (gsub_w != "" ? gsub_w : "config") " in a .git directory could write there")
        }
      }

      if (name in WRITE) {
        wrote = 1
        if (name0 == "xargs" && trig != "" && (trig ~ /\.git/ || cdgit || CWDGIT))
          found("a write-capable command run through xargs in a command that names .git takes its targets from stdin, which the guard cannot read")
        if (name in LASTONLY) {
          last = ""; lastraw = ""
          for (k = cc + 1; k <= nw; k++) {
            u = unq(w[k])
            if (u == "-t" && k < nw) { wtarget(unq(w[k + 1]), w[k + 1]); continue }
            if (u ~ /^--target-directory=/) { wtarget(substr(u, 20), w[k]); continue }
            if (u ~ /^-/) continue
            last = u; lastraw = w[k]
          }
          if (last != "") wtarget(last, lastraw)
        } else {
          for (k = cc + 1; k <= nw; k++) {
            wtarget(unq(w[k]), w[k])
            e = index(unq(w[k]), "=")
            if (e > 0) addpath(substr(unq(w[k]), e + 1))
          }
        }
      }
    }
  }

  inside = (CWDGIT || cdgit)
  if (inside && wrote)
    found("the command writes while its working directory is, or it changes into, a .git directory; a relative target there plants a hook or edits .git/config")
  if (inside && runner_seen)
    found("a runner (sh, python, awk and the like) in a .git directory could write there; read .git with cat, ls or grep")
  if (trig != "" && runner_seen)
    found("a runner (sh -c, eval, python, awk, sed, make and the like) in a command that " trig " can write what the guard cannot read; run the plain command on its own")
  if (hp && wrote)
    found("a command that names core.hooksPath and also writes a file could set it in a git config file; hooksPath is changed by the operator")
  if (trig != "" && dyn_cmd)
    found("a command word that is an expansion or glob, in a command that " trig ", cannot be read; write the command out")

  for (p = 1; p <= np; p++) print "P\t" PATHS[p]
  for (p = 1; p <= ncd; p++) print "C\t" CD[p]
  if (wrote) print "W\t1"
}
'

# Entry point. Each check below either passes, refuses, or hands over to failsafe when it cannot run.
set -f
INPUT="$(cat)"
[ -n "$INPUT" ] || exit 0
command -v jq >/dev/null 2>&1 || failsafe "jq not found on PATH"
printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1 || failsafe "hook input is not a JSON object"

TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
case "$TOOL" in
  Edit | Write | MultiEdit | NotebookEdit | Bash) ;;
  *) exit 0 ;;
esac

# The working directory of the call. Relative paths are read against it. Without one, the hook's own directory is used.
CWD="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
[ -n "$CWD" ] || CWD="$PWD"
case "$CWD" in
  /*) ;;
  *) CWD="$PWD/$CWD" ;;
esac

case "$TOOL" in
  Edit | Write | MultiEdit | NotebookEdit)
    for field in file_path notebook_path; do
      FP="$(printf '%s' "$INPUT" | jq -r --arg f "$field" '.tool_input[$f] // empty' 2>/dev/null)"
      [ -n "$FP" ] || continue
      if in_git "$FP"; then
        deny "$TOOL on $FP is refused: the path is, or resolves into, a .git directory, where a file would plant a git hook or change .git/config"
      fi
    done
    exit 0
    ;;
esac

CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0
command -v awk >/dev/null 2>&1 || failsafe "awk not found on PATH" "$CMD"

CWDGIT=0
in_git "$CWD" && CWDGIT=1

RES="$(CMD="$CMD" CWDGIT="$CWDGIT" awk "$AWK_WG" 2>/dev/null)"
AWK_RC=$?
[ "$AWK_RC" -eq 0 ] || failsafe "awk failed while reading the command" "$CMD"

TAB="$(printf '\t')"
HAS_W=0
CD_GIT=""
PATH_GIT=""
OLDIFS="$IFS"
IFS='
'
for line in $RES; do
  case "$line" in
    "D$TAB"*) deny "${line#D$TAB}" ;;
    "W$TAB"*) HAS_W=1 ;;
    "P$TAB"*) if [ -z "$PATH_GIT" ] && in_git "${line#P$TAB}"; then PATH_GIT="${line#P$TAB}"; fi ;;
    "C$TAB"*) if [ -z "$CD_GIT" ] && in_git "${line#C$TAB}"; then CD_GIT="${line#C$TAB}"; fi ;;
  esac
done
IFS="$OLDIFS"

if [ -n "$PATH_GIT" ]; then
  deny "a write-capable command or redirect has a target ($PATH_GIT) that resolves into a .git directory through a symlink or relative path, which could plant a git hook or change .git/config"
fi
if [ -n "$CD_GIT" ] && [ "$HAS_W" = 1 ]; then
  deny "the command changes into a directory ($CD_GIT) that resolves into a .git directory and then writes; a relative target there plants a hook"
fi

exit 0
