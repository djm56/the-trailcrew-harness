#!/bin/sh
#
# gh-guard.sh
#
# Judges every gh call made through Bash, for every caller, at the tier that caller holds. The gh rules are
# not in this file. They live in .claude/hooks/lib/gh-rules.awk, the one source that orchestrator-guard.sh
# also reads. This hook loads that file with -v GH_TIER set to the caller's tier, so no rule is copied here.
#
# PreToolUse, registered in .claude/settings.json on Bash, after push-guard.sh. It applies to every caller,
# the main thread and subagents alike.
#
# Tiers, by caller, from the hook input:
#   write   agent_type junior-developer, senior-developer or doc-writer. That is a subagent of that type, or
#           the main thread of a session started with claude --agent <name>.
#   read    every other caller: the orchestrator (no agent_id, and agent_type absent or orchestrator),
#           code-reviewer, qa-verifier, an unknown agent type, and a subagent with no agent_type. The
#           orchestrator is judged by orchestrator-guard.sh as well, and the two agree by design.
#   The write tier is the read tier plus the forms in gh_write_form (lib): pr create, edit, comment and ready
#   (with --undo); issue create, comment and edit; run rerun. In the write tier --delete-last is refused, a
#   --body-file that names a secret-looking path is refused (.env, .env.*, *.pem, *.key), and --web and -w
#   are refused as in every tier. A Never item (gh_never in the lib) is refused in every tier.
#
# What it does:
#   - Scope. The command is read by a quote-aware scanner. It keeps quoted text aside and builds a skeleton,
#     as orchestrator-guard.sh does, and cuts the skeleton into simple commands at ; & | ( ) { } and newlines.
#     Every simple command whose command word is gh is judged by gh_check, with the command word read as the
#     shell reads it: quoted, escaped, bare, or any path ending in /gh. gh is also found inside $( ) and
#     backticks, which are judged as commands in their own right, and after find -exec, -execdir, -ok and
#     -okdir. Leading VAR=value words and the keywords if, then, do, else, while, until, ! and the braces { } are
#     skipped to reach the command word.
#   - Redirections. The operators n> n>> n< n<> n>| n>&m &> &>> <& and here-strings (<<<) are removed with their
#     targets before the command is split, as strip_redirs does in the lib's scanner. So the command word after
#     2>/dev/null, or after the & of 2>&1, is read, and a redirect target is never a gh argument. A redirect
#     cannot change what gh runs, so only the command and its arguments are judged.
#   - Functions. The function keyword and its name are skipped to reach the body, which is judged like any
#     other command. function f { gh pr merge 1; }; f is refused at the definition.
#   - Indirect runners. When a command word is a runner that can start another program (xargs, env, command,
#     exec, eval, nohup, timeout, nice, time, sudo, sh, bash, zsh, dash and ksh, with more of the same kind:
#     doas, su, watch, flock, source, make, the common interpreters and ssh and docker, and trap, at, tmux,
#     screen, systemd-run, unshare, nsenter, taskset, vim, vi, nvim, less, man, fish, rbash, csh, tcsh, expect,
#     bwrap and nix-shell; tar with --to-command, --use-compress-program or -I, and rsync with -e or --rsh), and a
#     gh word appears anywhere in the same command, the whole command is refused. The runner list is a deny-list:
#     it names the programs the guard knows can start another program, not every program that could. A program
#     outside it that runs gh is not seen (see the known limitations). A gh word is a word that ends at gh: gh.log
#     and gh/ are file names, not gh, so awk '{print}' gh.log passes. A git command is a runner only when it
#     has -c, --config-env, --exec-path or an alias. word, since those run a program.
#   - Expansions. A gh argument holding $, a backtick or $( ), quoted or not, is refused: it could be an
#     option or a body the guard cannot read. A command word that is an expansion is refused when the command
#     text holds a gh word.
#   - Braces and globs. An unquoted { } * ? or [ in a gh argument is refused: the shell expands it before gh
#     runs, so {-a,} could become -a, and * could become the names of files in the directory. A command word with
#     a brace, or with a glob that is not gh-shaped, is an expansion: refused only when the text holds a gh word,
#     like the other expansions above. A glob whose last path component could match gh is refused outright,
#     since the shell could then run gh from the directory. Quoted text is not expanded and is read as written.
#   - Environment. An assignment to a name that changes where gh goes or what runs is refused when the command
#     runs gh (or may hold a gh word): GH_*, GITHUB_*, GIT_*, LD_*, DYLD_*, PATH, IFS, HOME, XDG_CONFIG_HOME,
#     PAGER, EDITOR, VISUAL, BROWSER, SHELL and the names orchestrator-guard.sh refuses. The assignment can
#     be a prefix, or a word such as export GH_HOST=x.
#   - Here-documents and here-strings. A here-document's body is taken out of the command: it is data for the
#     command it feeds, not commands, and the commands after its end line are judged. A body that holds gh is
#     allowed when nothing could run it: no gh call, no expansion in an unquoted body ($ or a backtick), no runner
#     and no pipe in the command. Otherwise the command is refused (cat <<EOF | sh, bash <<EOF, or $(gh ...) in an
#     unquoted body). A here-string is treated the same way. A body with no end line is refused when the text
#     could hold gh.
#   - Assumption: the scanner and the shell agree on where a here-document starts and ends. Where they might not
#     (a # that starts a comment, a << that is arithmetic, a delimiter with a backslash or a quote in it, text
#     running on after a quoted delimiter) the command is refused when it could hold gh. Nothing else is modelled.
#   - Syntax the scanner does not model: ANSI-C quoting ($'...'), a comment, arithmetic shifts, and a quote or
#     substitution left open. A command with no gh word in it passes. One that may hold a gh word is refused,
#     because the guard cannot read it.
#     "May hold a gh word" means gh appears as a word once quotes and backslashes are removed, or the text has a
#     backslash inside ANSI-C quoting.
#   - A command with no gh word exits 0 with no output.
#
# Failing closed, for gh only. This is a deliberate exception to the fail-open decision of 2026-12-04, which
# orchestrator-guard.sh and push-guard.sh keep. When jq or awk is missing, when the input is not a JSON object,
# when the shared lib is missing, empty or unreadable, or when awk fails while reading the command, the check
# cannot finish. If the raw input text holds gh as a word, the call is refused with exit 2. Otherwise the
# hook exits 0, as the other hooks do. A failure of the lib therefore switches gh off, and nothing else. The
# raw text is read with its JSON escapes in view: \n, \t, \r, \f and \b count as word breaks, and a \uXXXX
# escape refuses the call outright, since its character cannot be decoded without jq. When awk fails, the
# check reads the decoded command, not the raw input.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr, and exits 2. The
# shape is the one push-guard.sh uses, so the reason reaches the model whichever channel Claude Code reads.
#
# Known limitations (not sandbox-grade; this is a guard against accidental and casual gh writes):
#   - A command word assembled from an expansion, such as $(printf g)h, or a name split across variables, is
#     not recognised as gh when the command text holds no gh word. The rule above is the reason.
#   - A program run from disk (a script, a test runner, a make target that is not in the runner list) is not
#     read. A gh call inside it is not judged. Programs outside the runner list do not trigger the runner rule.
#   - Argument checks are word-level, not gh's own parser; see the lib's header for what each check covers.
#   - A --body-file is judged by the name it is given. A symlink with an ordinary name that points at a secret
#     is not seen. A body piped in on stdin (--body-file -) is allowed, as the brief allows; a pipe from a
#     secret file into gh is not seen.
#   - A PR or issue body written in double quotes that holds $ or a backtick is refused as an expansion. Write
#     such a body in single quotes, or in a file with --body-file.
#   - A backslash in a gh argument is refused, inside double quotes too, by the lib's escape rule. A body with
#     a backslash in it goes in a file (--body-file) or is written without one.
#   - A heredoc or here-string with gh in its body is refused whenever a gh call sits in the same command, since
#     the guard does not read what gh receives on stdin. A pipe in such a command is refused too, because the
#     piped program is not read. Both are over-refusals by design.
#   - A comment (a # that starts a word) in a command that holds gh is refused, even after a read call such as
#     gh pr list # note. The comment is not modelled, so the rule is the same as orchestrator-guard.sh's.
#   - A program that a runner or a pipe starts and that is not in the runner list (fish, for example) is not
#     read; a gh word in a heredoc it is fed is not seen. The runner list is the boundary, as above.
#   - Out of scope for this hook, and not fixed here: a body piped on stdin into gh from a secret file
#     (-F - with a pipe from a .env file) is not seen; a command word assembled from expansions when the command
#     text has no gh word; sharing this scanner with orchestrator-guard.sh, which keeps its own copy.

# ALLOWED: the form every refusal points back to.
ALLOWED="gh calls are judged by tier (.claude/hooks/lib/gh-rules.awk); merging, approving and the other Never items stay with the operator."

# deny <reason>: refuse the call with one actionable line.
deny() {
  msg="$1. $ALLOWED"
  if ! jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"A gh call was refused; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

# raw_names_gh <text>: 0 when text could hold a gh call. It is the check that runs without jq or awk, so it reads
# text as it is. Quotes and backslashes are removed first, so g"h" and g\h count. The JSON escapes for newline, tab,
# carriage return, form feed and backspace become spaces, since each ends a word in the command; a newline in
# the command ends a command. A \uXXXX escape is refused outright, because its character cannot be read here.
# The sed step also reads an escaped backslash before n, t, r, f or b (\\n) as a break: it errs toward refusal,
# since a real backslash-n is then a break too. The right-hand boundary matches gh_text in the lib: gh.log and
# gh/ are not gh.
# It uses only sed, tr and grep. Without them it falls back to a substring test, which refuses more, never less.
raw_names_gh() {
  case "$1" in
    *'\u'[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]*) return 0 ;;
  esac
  if command -v sed >/dev/null 2>&1 && command -v tr >/dev/null 2>&1 && command -v grep >/dev/null 2>&1; then
    printf '%s' "$1" | sed 's/\\[nrtfb]/ /g' | tr -d '"\\\047' | grep -Eq '(^|[^A-Za-z0-9_])gh($|[^A-Za-z0-9_.\/-])'
  else
    case "$1" in
      *gh*) return 0 ;;
    esac
    return 1
  fi
}

# failsafe <note> [text]: the check cannot run. A call whose text names gh is refused; any other call passes. The
# text is the raw input unless the caller passes one; the awk-failure path passes the decoded command.
failsafe() {
  if raw_names_gh "${2-$INPUT}"; then
    deny "gh-guard could not finish its check ($1), and the call may name gh, so the call is refused until the check can run"
  fi
  printf '[gh-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

INPUT="$(cat)"
command -v jq >/dev/null 2>&1 || failsafe "jq not found on PATH"
command -v awk >/dev/null 2>&1 || failsafe "awk not found on PATH"
printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1 || failsafe "hook input is not a JSON object"

TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
[ "$TOOL" = Bash ] || exit 0
CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0

# The tier. Only these three subagent types write; every other caller reads.
AGENT_TYPE="$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null)"
case "$AGENT_TYPE" in
  junior-developer | senior-developer | doc-writer) TIER=write ;;
  *) TIER=read ;;
esac

# The shared rules. A missing, empty or unreadable lib fails closed for gh. TRAILCREW_GH_RULES_LIB overrides the
# path; the test suite uses it and nothing else should set it.
HOOK_DIR="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
GH_RULES="${TRAILCREW_GH_RULES_LIB:-$HOOK_DIR/lib/gh-rules.awk}"
[ -r "$GH_RULES" ] || failsafe "the shared gh rules file (lib/gh-rules.awk) is missing or unreadable"
GH_LIB="$(cat "$GH_RULES" 2>/dev/null)" || failsafe "the shared gh rules file could not be read"
[ -n "$GH_LIB" ] || failsafe "the shared gh rules file is empty"

# The awk program below prints one line, the problem found, or nothing. The lib goes in front of it, so the rule
# functions share one namespace with the scanner: w[], QT[], QD[], nq, sk0, unq(), found() and dynword().
# The scanner is a copy of the one in orchestrator-guard.sh (the same skeleton and quoted-text model). The two
# are kept in step by hand; sharing the scanner would change orchestrator-guard.sh, which this step leaves alone.
AWK_GH='
function found(msg) { print msg; done = 1; exit }
function base(x) { sub(/.*\//, "", x); return x }

# unq(s): the text the shell would pass for one skeleton word. Quote markers become the quoted text, and the
# escape marks \~ are removed. Same as orchestrator-guard.sh.
function unq(s,   out, p, q, piece) {
  out = ""
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    piece = substr(s, 1, p - 2)
    gsub(/\\~/, "", piece)
    out = out piece QT[substr(s, p + 1, q - p - 1)]
    s = substr(s, q + 1)
  }
  gsub(/\\~/, "", s)
  return out s
}

# qdyn(s): true when a double-quoted part of the word holds an expansion ($ or a substitution mark).
function qdyn(s,   p, q, idx) {
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    idx = substr(s, p + 1, q - p - 1)
    if (QD[idx] && QT[idx] ~ /[$\003]/) return 1
    s = substr(s, q + 1)
  }
  return 0
}

# dynword(i): word i holds an expansion, quoted or not. What it expands to is unknown.
function dynword(i) {
  return (w[i] ~ /[$\003]/ || qdyn(w[i]))
}

# longopt(u, full): u is a long option whose name is a prefix of full, as GNU getopt reads abbreviations.
function longopt(u, full,   n) {
  if (u !~ /^--/) return 0
  n = substr(u, 3)
  sub(/=.*/, "", n)
  return (n != "" && index(full, n) == 1)
}

# push(k) / pop(): open and close a substitution body. The body has its own skeleton and quote state; on pop it
# is queued for judging, and the word that held it gets the mark \003.
function push(k) {
  lvl++
  sk[lvl] = ""; st[lvl] = 0; qt[lvl] = ""; kind[lvl] = k; pd[lvl] = 0
}
function pop() {
  bodies = bodies "\n" sk[lvl]
  lvl--
  if (st[lvl] == 2) qt[lvl] = qt[lvl] "\003"
  else sk[lvl] = sk[lvl] "\003"
}

# gh_text(s): true when s holds gh as a word, once quotes and backslashes are removed, so g"h" and g\h count. On the
# left any non-word character counts, so ${x:-gh} and xargs gh do. On the right the name must end: gh-guard,
# github, gh.log (a file) and gh/ (a directory) do not count. A runner refusal only fires on a gh word, so this
# keeps awk '{print}' gh.log allowed while xargs gh still refuses.
function gh_text(s) {
  gsub(/[\047"\\]/, "", s)
  return (s ~ /(^|[^A-Za-z0-9_])gh($|[^A-Za-z0-9_.\/-])/)
}

# gh_maybe(): gh_text on the whole command, the test for a gh word the scanner cannot place.
function gh_maybe() {
  return gh_text(ENVIRON["CMD"])
}

# strip_redirs(s): removes the redirections from the skeleton, each with its target: n> n>> n< n<> n>| n>&m &> &>>
# <& and here-strings (<<<). The digit before an operator is taken with it. A redirection is not a command word,
# and its target is a file, not an argument of the command. Removing them first stops the & of 2>&1 from splitting
# the command, and stops /dev/null being read as a command word. Each pass turns one operator into a space, so it ends.
function strip_redirs(s) {
  while (match(s, /[0-9]*(&>>|&>|>>|>\||>&|<&|<<<|<>|>|<)[ \t]*[^ \t;|&()\n]*/))
    s = substr(s, 1, RSTART - 1) " " substr(s, RSTART + RLENGTH)
  return s
}

# glob_is_gh(p): true when the unquoted glob p, read as the last path component, could match the name gh.
# The shell expands such a pattern against the files in the directory, so it may name gh. * matches any run,
# ? one character, and [...] a set; every other character is literal.
function glob_is_gh(p,   r, i, c, j, cls) {
  p = unq(p)
  sub(/.*\//, "", p)
  r = "^"
  for (i = 1; i <= length(p); i++) {
    c = substr(p, i, 1)
    if (c == "*") r = r ".*"
    else if (c == "?") r = r "."
    else if (c == "[") {
      j = index(substr(p, i + 1), "]")
      if (j == 0) return 1
      cls = substr(p, i + 1, j - 1)
      if (substr(cls, 1, 1) == "!") cls = "^" substr(cls, 2)
      r = r "[" cls "]"
      i += j
    }
    else if (c ~ /[A-Za-z0-9_-]/) r = r c
    else r = r "\\" c
  }
  return ("gh" ~ (r "$"))
}

# gh_envbad(nm): true when an assignment to nm can change where gh goes or what runs.
function gh_envbad(nm) {
  return (nm ~ /^(LD_[A-Z_]+|DYLD_[A-Z_]+|GIT_[A-Z_]+|GH_[A-Z_]+|GITHUB_[A-Z_]+)$/ || (nm in ENVBAD))
}

# gh_call(from, last): judge the words w[from..last] as the arguments of a gh call. An expansion in them is
# refused first, since the guard cannot read it. Then the shared rules judge the call at GH_TIER.
function gh_call(from, last,   m) {
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    if (dynword(m))
      found("`gh` has an expansion ($, a backtick or $( ) in an argument, quoted or not; the guard cannot read what it expands to, so write the argument out literally or put a body in a file")
    # An unquoted brace, glob or bracket is expanded by the shell before gh runs, so the words gh gets are not the
    # words the guard read: {-a,} would become -a, and * would become the names of files. Quote it, or write it out.
    if (w[m] ~ /[{}*?\[]/)
      found("`gh` has an unquoted brace, glob or bracket in an argument ({ } * ? [); the shell expands it before gh runs, so the guard cannot read what gh gets; quote the argument or write it out")
  }
  gh_seen = 1
  gh_check(from, last)
}

BEGIN {
  # RUN: command words that can start another program from their arguments. A gh word in the same command
  # refuses the command. Extends the brief list with the common interpreters and wrappers.
  split("xargs env command exec eval nohup timeout nice time sudo doas su runuser chroot setsid stdbuf ionice flock watch busybox strace script parallel sh bash zsh dash ksh source . builtin coproc alias make npm npx yarn pnpm bun deno node python python3 perl ruby php lua awk gawk mawk nawk sed gsed tclsh osascript ssh docker trap at tmux screen systemd-run unshare nsenter taskset vim vi nvim less man fish rbash csh tcsh expect bwrap nix-shell", rn, " ")
  for (k in rn) RUN[rn[k]] = 1
  # ENVBAD: names that are refused as assignments when the command runs gh, besides the patterns in gh_envbad.
  split("PATH IFS ENV BASH_ENV SHELLOPTS PS4 PROMPT_COMMAND HOME XDG_CONFIG_HOME PAGER EDITOR VISUAL BROWSER SHELL", ev, " ")
  for (k in ev) ENVBAD[ev[k]] = 1
  split("then do else if elif while until ! { }", e, " ")
  for (k in e) KEYW[e[k]] = 1
  split("for select case done fi esac", f, " ")
  for (k in f) SKIPW[f[k]] = 1

  # --- the scanner (see the copy note above AWK_GH) ---
  c = ENVIRON["CMD"]
  gsub(/[\001-\006]/, "?", c)
  n = length(c)
  lvl = 0; sk[0] = ""; st[0] = 0; qt[0] = ""; kind[0] = ""; pd[0] = 0; nq = 0; bodies = ""
  unmod = ""; ansi = 0
  # Here-documents: npend bodies wait for the newline that ends their command. PDL is the delimiter, PDT is 1 for
  # <<- (leading tabs ignored), PDQ is 1 for a quoted delimiter (the body is not expanded). HDB collects the bodies;
  # hd_dyn is set when an unquoted body holds $ or a backtick; hd_here when a here-string is present.
  npend = 0; HDB = ""; hd_seen = 0; hd_here = 0; hd_dyn = 0
  for (i = 1; i <= n; i++) {
    ch = substr(c, i, 1)
    nx = substr(c, i + 1, 1)
    if (st[lvl] == 1) {
      if (ch == "\047") { nq++; QT[nq] = qt[lvl]; QD[nq] = 0; qt[lvl] = ""; sk[lvl] = sk[lvl] "Q\001" nq "\002"; st[lvl] = 0 }
      else qt[lvl] = qt[lvl] ch
      continue
    }
    if (st[lvl] == 2) {
      if (ch == "\\") { qt[lvl] = qt[lvl] ch nx; i++; continue }
      if (ch == "\"") { nq++; QT[nq] = qt[lvl]; QD[nq] = 1; qt[lvl] = ""; sk[lvl] = sk[lvl] "Q\001" nq "\002"; st[lvl] = 0; continue }
      if (ch == "$" && nx == "(") { push("("); i++; continue }
      if (ch == "`") { push("`"); continue }
      qt[lvl] = qt[lvl] ch
      continue
    }
    # plain: an escaped ; becomes the bare mark "\", any other escape becomes \~ (plus the character when it is
    # a letter, digit, _ . / or -, so unq reads \g\h as gh).
    if (ch == "\\") {
      if (nx == ";") sk[lvl] = sk[lvl] "\\"
      else if (nx ~ /[-A-Za-z0-9_.\/]/) sk[lvl] = sk[lvl] "\\~" nx
      else sk[lvl] = sk[lvl] "\\~"
      i++; continue
    }
    # A # that starts a word is a comment. The scanner does not model comments, and a comment can hide the start of
    # a here-document or a quote from it, so the text is refused when it could hold gh (see unmod below). The same
    # rule as orchestrator-guard.sh. A # inside a word, such as a#b or $#, is not a comment and is not refused.
    if (ch == "#" && (i == 1 || substr(c, i - 1, 1) ~ /[ \t\n;|&()]/) && unmod == "") unmod = "a comment"
    # A << the scanner would read as a here-document may be a shift in arithmetic: inside (( )), $(( )), $[ ], or
    # after let, or next to a digit or a closing ) or ]. The shell reads those as arithmetic, so the text is refused
    # when it could hold gh. The scanner and the shell must agree on where a here-document starts.
    if (ch == "<" && nx == "<" && unmod == "") {
      pre = substr(c, 1, i)
      if (index(pre, "((") > 0 || index(pre, "$[") > 0 || pre ~ /(^|[^A-Za-z0-9_])let($|[^A-Za-z0-9_])/ ||
          substr(c, i - 1, 1) ~ /[0-9)\]]/ || substr(c, i + 2, 1) ~ /[0-9]/)
        unmod = "a << the shell may read as arithmetic"
    }
    # A here-string keeps its operator in the skeleton; strip_redirs removes it with its word. A here-document is
    # read here: the operator and the delimiter word become a space, and the body is taken at the newline (below).
    if (ch == "<" && nx == "<" && substr(c, i + 2, 1) == "<") { hd_seen = 1; hd_here = 1; sk[lvl] = sk[lvl] "<<<"; i += 2; continue }
    if (ch == "<" && nx == "<") {
      hd_seen = 1
      hj = i + 2; htab = 0
      if (substr(c, hj, 1) == "-") { htab = 1; hj++ }
      while (substr(c, hj, 1) == " " || substr(c, hj, 1) == "\t") hj++
      hw = substr(c, hj, 1); hq = 0
      if (hw == "\047" || hw == "\"") {
        hk = index(substr(c, hj + 1), hw)
        if (hk == 0) { if (unmod == "") unmod = "an unclosed here-document delimiter"; break }
        hdl = substr(c, hj + 1, hk - 1); hq = 1; hj = hj + hk + 1
      } else {
        hdl = ""
        while (hj <= n && substr(c, hj, 1) ~ /[^ \t\n;|&()<>]/) { hdl = hdl substr(c, hj, 1); hj++ }
      }
      # A delimiter the shell may read differently from this scanner is refused when the text could hold gh: a
      # backslash anywhere in it, a quote in a bare word (E"O"F), or text running on after a quoted one ("EO"F).
      if (hdl ~ /[\\]/ || (!hq && hdl ~ /["\047]/) || (hq && substr(c, hj, 1) ~ /[^ \t\n;|&()<>]/)) {
        if (unmod == "") unmod = "a here-document delimiter the guard does not model"
      }
      npend++; PDL[npend] = hdl; PDT[npend] = htab; PDQ[npend] = hq
      sk[lvl] = sk[lvl] " "
      i = hj - 1
      continue
    }
    # Syntax the scanner does not model. The command is then judged by gh_maybe alone, below.
    if (ch == "$" && nx == "\047") { ansi = 1; if (unmod == "") unmod = "ANSI-C quoting" }
    if (ch == "\047") { st[lvl] = 1; qt[lvl] = ""; continue }
    if (ch == "\"") { st[lvl] = 2; qt[lvl] = ""; continue }
    if (ch == "$" && nx == "(") { push("("); i++; continue }
    if (ch == "$" && nx == "{") {
      rest = substr(c, i + 2)
      q = index(rest, "}")
      if (q > 0 && substr(rest, 1, q - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { sk[lvl] = sk[lvl] "\003"; i += q + 1; continue }
    }
    if (ch == "(") { pd[lvl]++; sk[lvl] = sk[lvl] ch; continue }
    if (ch == ")") {
      if (lvl > 0 && kind[lvl] == "(" && pd[lvl] == 0) { pop(); continue }
      pd[lvl]--; sk[lvl] = sk[lvl] ch; continue
    }
    if (ch == "`") { if (lvl > 0 && kind[lvl] == "`") pop(); else push("`"); continue }
    # The newline that ends a command with a pending here-document. The bodies start after it, one per delimiter in
    # order. Each runs to a line that is the delimiter (leading tabs ignored for <<-), which is consumed too. A body
    # with no such line is not closed, so the text is refused when it could hold gh (see unmod below).
    if (ch == "\n" && npend > 0) {
      sk[lvl] = sk[lvl] "\n"
      hp = i + 1
      for (hh = 1; hh <= npend; hh++) {
        hdone = 0
        while (hp <= n) {
          hz = index(substr(c, hp), "\n")
          hl = (hz == 0) ? substr(c, hp) : substr(c, hp, hz - 1)
          hp = (hz == 0) ? n + 1 : hp + hz
          hcmp = hl
          if (PDT[hh]) sub(/^\t+/, "", hcmp)
          if (hcmp == PDL[hh]) { hdone = 1; break }
          HDB = HDB hl "\n"
          if (!PDQ[hh] && hl ~ /[$`]/) hd_dyn = 1
        }
        if (!hdone && unmod == "") unmod = "a here-document with no end line"
      }
      npend = 0
      i = hp - 1
      continue
    }
    sk[lvl] = sk[lvl] ch
  }
  if (unmod == "" && npend > 0) unmod = "a here-document with no body"
  if (unmod == "" && (st[0] != 0 || lvl > 0)) unmod = "an open quote or substitution"
  if (unmod != "") {
    # The guard cannot read this text. It refuses only when the text could hold gh; otherwise there is no gh to judge.
    if (gh_maybe() || (ansi && index(ENVIRON["CMD"], "\\") > 0))
      found("the command holds syntax the guard does not read (" unmod ") and may hold a gh call; write a body to a file and pass --body-file, or use --body")
    exit
  }
  sk0 = strip_redirs(sk[0] "\n" bodies)

  # --- simple commands ---
  # { and } are not separators here. They stay in their words, so a brace expansion such as {-a,} is seen as
  # a word and refused, not split away from the gh call it belongs to. { and } as reserved words are keywords.
  # Redirections were removed by strip_redirs, so the & of 2>&1 is not a separator here.
  s = sk0
  gsub(/&&|\|\|/, "\n", s)
  gsub(/[;|&()]/, "\n", s)
  nseg = split(s, seg, "\n")
  gh_seen = 0; runner_seen = 0; dyn_cmd = 0; dyn_gh = 0; envbad = ""

  for (si = 1; si <= nseg; si++) {
    nw = split(seg[si], w, /[ \t]+/)
    j = 1
    while (j <= nw && w[j] == "") j++
    if (j > nw) continue
    # An assignment to a name that changes where gh goes, anywhere in the segment, prefix or not.
    for (k = j; k <= nw; k++) {
      if (w[k] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
        nm = w[k]; sub(/=.*/, "", nm)
        if (gh_envbad(nm) && envbad == "") envbad = nm
      }
    }
    while (j <= nw) {
      if (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { j++; continue }
      # function NAME [()] opens a function body. The name is skipped; the body follows, and its commands are split
      # out and judged like any others (a gh call in it is refused at its definition).
      if (w[j] == "function") { j += 2; continue }
      if (w[j] in KEYW) { j++; continue }
      break
    }
    if (j > nw) continue
    if (w[j] in SKIPW) continue
    if (w[j] == "command" && (w[j + 1] == "-v" || w[j + 1] == "-V")) continue
    # A command word that is an expansion cannot be read. It is refused only when the text holds a gh word (see the header).
    # A glob whose last path component could match gh is refused outright, because it can name gh on disk.
    if (w[j] ~ /[*?\[]/ && glob_is_gh(w[j])) { dyn_gh = 1; continue }
    if (dynword(j) || w[j] ~ /[{}*?\[]/) { dyn_cmd = 1; continue }
    name = base(unq(w[j]))
    if (name == "gh") { gh_call(j + 1, nw); continue }
    if (name in RUN) runner_seen = 1
    if (name == "git") {
      for (k = j + 1; k <= nw; k++)
        if (w[k] ~ /^-c|^--config-env|^--exec-path/ || tolower(unq(w[k])) ~ /alias\./) runner_seen = 1
    }
    # tar runs a program named by --to-command or --use-compress-program (-I); rsync runs one named by -e or --rsh.
    # The option words are read as the shell passes them, and a short cluster counts when it holds the letter.
    if (name == "tar" || name == "rsync") {
      for (k = j + 1; k <= nw; k++) {
        tu = unq(w[k])
        if (name == "tar" && (longopt(tu, "to-command") || longopt(tu, "use-compress-program") || tu ~ /^-[A-Za-z]*I/)) runner_seen = 1
        if (name == "rsync" && (longopt(tu, "rsh") || (tu ~ /^-[A-Za-z]*e/ && tu !~ /^--/))) runner_seen = 1
      }
    }
    # find -exec and kin: the command after the primary is judged up to the terminator, a bare \ or +.
    if (name == "find") {
      for (k = j + 1; k <= nw; k++) {
        if (unq(w[k]) ~ /^-(exec|execdir|ok|okdir)$/ && k + 1 <= nw) {
          if (w[k + 1] ~ /[*?\[]/ && glob_is_gh(w[k + 1])) { dyn_gh = 1; continue }
          if (dynword(k + 1) || w[k + 1] ~ /[{}*?\[]/) { dyn_cmd = 1; continue }
          x = base(unq(w[k + 1]))
          if (x in RUN) runner_seen = 1
          if (x == "gh") {
            t = nw + 1
            for (q = k + 2; q <= nw; q++) if (w[q] == "\\" || w[q] == "+") { t = q; break }
            gh_call(k + 2, t - 1)
          }
        }
      }
    }
  }

  # Indirect runners and expansion command words make the rest of the command unreadable: they are refused when
  # a gh word is in the text. An environment change is refused when the command runs gh or could hold one.
  if (runner_seen && gh_maybe())
    found("an indirect runner (xargs, env, sh -c, eval and the like) with a gh word in the same command can start gh, which the guard cannot read; run gh as its own command")
  if (dyn_gh)
    found("a command word the shell expands (a brace, or a glob that could name gh) cannot be read; run gh as its own command")
  if (dyn_cmd && gh_maybe())
    found("a command word that is an expansion, in a command that holds a gh word, cannot be read; run gh as its own command")
  if (envbad != "" && (gh_seen || gh_maybe()))
    found("an assignment to " envbad " can change where gh goes or what runs; gh runs with its environment as it is")
  # A here-document or here-string is stdin the guard does not read. It is refused when a gh call, an expansion or
  # a runner could take it. A body that could hold gh is refused when an expansion, a runner or a pipe could run it.
  # Otherwise (cat <<EOF with a gh line in the body, for instance) the body is data, and the commands around it are judged.
  hd_gh = gh_text(HDB) || (hd_here && gh_maybe())
  if (hd_seen && (gh_seen || dyn_cmd || dyn_gh || (hd_gh && (hd_dyn || runner_seen || index(sk0, "|") > 0))))
    found("a here-document or here-string feeds a command that could run gh (a gh call, an expansion, a runner or a pipe), so its text cannot be judged; write the body to a file and pass --body-file, or use --body")
}
'

# The lib goes in front of the program, so the rule functions and the scanner share one namespace.
REASON="$(CMD="$CMD" awk -v GH_TIER="$TIER" "$GH_LIB
$AWK_GH" 2>/dev/null)"
AWK_RC=$?

# awk could not finish the program: the check is incomplete, so it fails closed for gh.
[ "$AWK_RC" -eq 0 ] || failsafe "awk failed while reading the command" "$CMD"

if [ -n "$REASON" ]; then
  deny "$REASON"
fi

exit 0
