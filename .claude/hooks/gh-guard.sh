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
# Design: a small syntax, read exactly. The hook is only as sound as its reading of the command, and a
# reader of shell that is not the shell can be made to disagree with it: three fix rounds each closed one place
# where the scanner took text as a here-document body or a comment that the shell did not, and the next review
# found another. So the scanner no longer models those constructs. It does two things instead:
#   1. Trigger. A command that cannot hold gh passes untouched (exit 0, no output). A command could hold gh when
#      it has a gh word, or ANSI-C quoting together with a backslash (which can spell gh), or a { followed later
#      by a , or .. and then a } (a brace expansion such as {,g}h builds gh with no gh in the text; the test
#      ignores nesting, quotes and escapes, see brace_expands), or a bare glob that could match the name gh (the set may use POSIX
#      classes, as in [[:lower:]]h). Every trigger test reads the text the way the shell does before it forms
#      words: a backslash-newline pair is deleted (g, backslash, newline, h is gh, in double quotes too), a
#      $ before a quote is dropped ($'' and $"" are empty quotes: g$''h is gh), and quotes and backslashes are
#      removed. The failsafe check below does the same on the JSON text.
#   2. Subset. A command that could hold gh must be written in the small syntax below, which the scanner and the
#      shell read the same way. Anything outside it is refused, whether or not a gh call can be seen in it.
# What this costs: a command that holds gh and also uses a here-document, a comment, a substitution, a
# subshell, a backslash or a brace is refused, and the agent must rewrite it (run the gh call as its own simple
# command; give a body in single quotes or in a file with --body-file). What it buys: there is no construct left
# for the scanner and the shell to read differently, so a hidden gh call cannot sit inside a body, a comment, an
# expansion or a substitution.
# Commands with no gh in them are mostly, but not wholly, unaffected. The brace trigger below fires on any { that is
# followed later by a , or .. and then by a }, whatever lies between (nesting, quotes, escapes), so these enter the
# subset check and are refused when they use anything outside it: JSON in curl -d '{"a":1,"b":2}' is fine (quoted, no
# unsafe syntax), but awk '{print $1,$2}' inside a $( ) substitution, a heredoc commit body that holds braces and a
# comma, or {a,b} in an echo are refused. The workaround is to put the text in a file (git commit -F <file>,
# curl -d @file) or to keep the command free of substitutions, heredocs, comments and backslashes. That is the price
# of not modelling the brace grammar.
#
# The subset a command holding gh must stay inside:
#   - words; single-quoted text (anything but a single quote, a backslash included); double-quoted text with no
#     backslash, no backtick and no $ except $name, $1 and the other single-character parameters ($? $$ $! $@ $*
#     $# $-) and ${name};
#   - the separators ; & | && || and a newline, and the reserved words if, then, elif, else, while, until, do
#     and !, which are skipped to reach the command word; the words for, select, done, fi and esac end a segment;
#   - VAR=value and VAR+=value prefixes;
#   - the redirections n> n>> n< n<> n>| n>&m n<&m &> &>>, removed with their target before the command is split,
#     so the command word after 2>/dev/null is read, and a redirect target is never a gh argument. The digits are
#     a descriptor only as a whole word: in a1>x the word is a1, as in the shell.
# Refused outright when the command could hold gh (each with its own reason):
#   - a here-document or here-string (<< and <<<), a # outside quotes (a comment, or a word that could pass for
#     one), a backslash outside single quotes, a backtick, $( ), $[ ], $' ', $" ", ${...} other than ${name},
#     ( and ) (subshells, function bodies, arithmetic, case patterns, process substitution), { and } (groups,
#     brace expansion, ${...}), an array subscript before = (a[0]=x gh ...), and a quote left open.
#   gh itself covers what developers need: --body '...', --body-file <file> and --jq '...'.
#   The function keyword and its name are skipped to reach the body when the body is a compound command.
#
# What the scanner does inside the subset:
#   - Scope. The command is cut into simple commands at ; & | and newlines, with quoted text kept aside as a
#     skeleton. Every simple command whose command word is gh is judged by gh_check, with the command word read as
#     the shell reads it: quoted, or any path ending in /gh. gh is also found after find -exec, -execdir, -ok
#     and -okdir (the terminator is + or a quoted ';').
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
#   - Expansions. A gh argument holding $ (so $name, ${name}, $1) is refused: it could be an option or a body
#     the guard cannot read. A command word that holds an expansion is refused when the command text holds a gh
#     word.
#   - Globs. An unquoted * ? or [ in a gh argument is refused: the shell expands it before gh runs, so * could
#     become the names of files in the directory. A command word with a glob that is not gh-shaped is refused
#     only when the text holds a gh word. A glob whose last path component could match gh is refused outright,
#     since the shell could then run gh from the directory. Quoted text is not expanded and is read as written.
#   - Environment. An assignment to a name that changes where gh goes or what runs is refused when the command
#     runs gh (or may hold a gh word): GH_*, GITHUB_*, GIT_*, LD_*, DYLD_*, PATH, IFS, HOME, XDG_CONFIG_HOME,
#     PAGER, EDITOR, VISUAL, BROWSER, SHELL and the names orchestrator-guard.sh refuses. The assignment can
#     be a prefix, or a word such as export GH_HOST=x.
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
# shape is the one push-guard.sh uses, so the reason reaches the model whichever channel Claude Code reads. Every
# reason, the fail-closed ones too, starts with "gh-guard: ", added once in deny(), so the operator can tell which
# guard refused a call.
#
# Known limitations (not sandbox-grade; this is a guard against accidental and casual gh writes):
#   - Every refusal above, and every check, applies only to a command that could hold gh. A command word
#     assembled from an expansion with no gh text, such as g${x}h, $(printf g)h or a name split across variables,
#     is not recognised, so no rule in this file refuses it. Closing that needs a different kind of control (a
#     wrapper in PATH, or the permission rules), not a better scanner.
#   - A program run from disk (a script, a test runner, a make target that is not in the runner list) is not
#     read. A gh call inside it is not judged. Programs outside the runner list do not trigger the runner rule.
#     A program that a runner or a pipe starts and that is not in the list (a shell not named above) is not read.
#   - Argument checks are word-level, not gh's own parser; see the lib's header for what each check covers.
#   - A --body-file is judged by the name it is given. A symlink with an ordinary name that points at a secret
#     is not seen. A body piped in on stdin (--body-file -) is allowed, as the brief allows; a pipe from a
#     secret file into gh is not seen.
#   - A PR or issue body written in double quotes that holds $ is refused as an expansion. Write such a body in
#     single quotes, or in a file with --body-file. A backslash in a gh argument is refused by the lib's escape
#     rule; a body with a backslash goes in a file or is written without one.
#   - The subset is narrower than it has to be. A command that holds gh and a comment, a here-document, a
#     substitution or a subshell is refused even where the shell would run it safely. That is the design.
#   - A lone [ or [[ as a command word is not a glob; an unclosed [ is literal in the shell, and is read so.
#   - Environment rule. Besides assignment words, printf -v NAME and read NAME count as an assignment. mapfile,
#     getopts, for NAME in, declare -n and similar ways to set PATH or GH_* are not read.
#   - The failsafe (no jq, awk or lib) does not look for brace expansion or globs; it refuses only a gh word as
#     above, so {,g}h or [[:lower:]]h passes it. That path is already a degraded one.
#   - The failsafe also reads more than the shell on JSON text: an escaped backslash followed by n (g\\nh in the
#     JSON, which is g, a backslash, n, h) is read as a break, and three backslashes then n as a continuation. Both
#     err toward refusal, never toward a pass.
#   - printf -vNAME (attached) and printf -v NAME both count in the environment rule.
#   - The reason a refusal gives names what made the command readable (a gh word, a brace expansion, a glob). A
#     gh word that is only text (a commit message, say) is refused all the same when the command also uses a
#     heredoc, comment, substitution or the like: put that text in a file (git commit -F <file>) or in single quotes.

# ALLOWED: the form every refusal points back to.
ALLOWED="gh calls are judged by tier (.claude/hooks/lib/gh-rules.awk); merging, approving and the other Never items stay with the operator."

# deny <reason>: refuse the call with one actionable line.
deny() {
  # The one place the guard is named: every refusal, fail-closed ones included, passes through here.
  msg="gh-guard: $1. $ALLOWED"
  if ! jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"gh-guard: a gh call was refused; see stderr for the reason."}}'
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
    # Steps, in order: a real newline becomes SOH so sed sees one line; a backslash-newline (a line continuation, which
    # the shell deletes) is joined, both as a real newline and as its JSON spelling (three backslashes then n); the other
    # JSON escapes become spaces; a $ before a quote is dropped ($'' and $"" are empty quotes in the shell); then the
    # quotes and backslashes go and the gh word is looked for.
    SOH="$(printf '\001')"
    printf '%s' "$1" | tr '\n' '\001' | sed -e "s/\\\\${SOH}//g" -e 's/\\\\\\n//g' -e 's/\\[nrtfb]/ /g' \
      -e 's/\$\\*"/"/g' -e "s/\\\$\\\\*'/'/g" | tr '\001' ' ' | tr -d '"\\\047' | grep -Eq '(^|[^A-Za-z0-9_])gh($|[^A-Za-z0-9_.\/-])'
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
    deny "could not finish its check ($1), and the call may name gh, so the call is refused until the check can run"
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
# The program is held in single quotes, so it must contain no single quote (\047 stands for one).
AWK_GH='
function found(msg) { print msg; done = 1; exit }
function base(x) { sub(/.*\//, "", x); return x }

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

# dynword(i): word i holds an expansion, quoted or not. What it expands to is unknown.
function dynword(i) {
  return (w[i] ~ /[$]/ || qdyn(w[i]))
}

# longopt(u, full): u is a long option whose name is a prefix of full, as GNU getopt reads abbreviations.
function longopt(u, full,   n) {
  if (u !~ /^--/) return 0
  n = substr(u, 3)
  sub(/=.*/, "", n)
  return (n != "" && index(full, n) == 1)
}

# gh_text(s): true when s holds gh as a word, once quotes and backslashes are removed, so g"h" and g\h count. On the
# left any non-word character counts, so ${x:-gh} and xargs gh do. On the right the name must end: gh-guard,
# github, gh.log (a file) and gh/ (a directory) do not count. A runner refusal only fires on a gh word, so this
# keeps awk {print} gh.log allowed while xargs gh still refuses.
function gh_text(s) {
  s = joinc(s)
  gsub(/\$[\047"]/, "", s)
  gsub(/[\047"\\]/, "", s)
  return (s ~ /(^|[^A-Za-z0-9_])gh($|[^A-Za-z0-9_.\/-])/)
}

# joinc(s): s with each backslash-newline removed. The shell deletes that pair before it reads words, so g, a
# backslash, a newline and h is the word gh, in or out of double quotes. Every test that looks for gh in raw text
# joins first. (In single quotes the pair is literal text; joining there only reads more, never less.) It also
# reads more where the shell does not join: g, two backslashes, a newline, h is two words, but the second
# backslash and the newline are removed here, so the text reads gh. That errs toward refusal. A backslash and a
# carriage return before the newline are not a continuation in the shell and are not joined.
function joinc(s) {
  gsub(/\\\n/, "", s)
  return s
}

# brace_expands(s): true when s holds a { that is followed later by a , or .. and then later by a }. A brace
# expansion builds words from parts, so {,g}h is h and gh with no gh in the text. The test does not model the
# grammar: nesting, quotes and escapes between the three marks are ignored ({g,{}}h, {g,\{}h, {g,${HOME}}h all
# match), because each added rule for them was one more place for the test and the shell to disagree. It reads
# more than the shell expands (a quoted brace, JSON, awk {print $1,$2}) and never less. A match only triggers the
# read of the command; the subset rule then refuses what is outside it.
function brace_expands(s) {
  gsub(/\n/, " ", s)
  return (s ~ /[{].*(,|[.][.]).*[}]/)
}

# gh_maybe(): gh_text on the whole command, the test for a gh word the scanner cannot place.
function gh_maybe() {
  return gh_text(ENVIRON["CMD"])
}

# strip_redirs(s): removes the redirections from the skeleton, each with its target: n> n>> n< n<> n>| n>&m &> &>>
# and <&. The digit before an operator is taken with it. A redirection is not a command word, and its target is
# a file, not an argument of the command. Removing them first stops the & of 2>&1 from splitting the command, and
# stops /dev/null being read as a command word. Each pass turns one operator into a space, so it ends. Here-documents
# and here-strings never reach this point: << is refused before the skeleton is built.
function strip_redirs(s,   st, ln, d) {
  while (match(s, /[0-9]*(&>>|&>|>>|>\||>&|<&|<>|>|<)[ \t]*[^ \t;|&()\n]*/)) {
    st = RSTART; ln = RLENGTH
    # Leading digits are a file descriptor only as a whole word (2>x). In a1>x the shell reads the word a1, so
    # the digits stay with the word. A word starts at the beginning or after a space, tab, ; | & or newline.
    d = 0
    while (substr(s, st + d, 1) ~ /[0-9]/) d++
    if (d > 0 && st > 1 && substr(s, st - 1, 1) !~ /[ \t;|&\n]/) { st += d; ln -= d }
    s = substr(s, 1, st - 1) " " substr(s, st + ln)
  }
  return s
}

# class_end(t): the position of the ] that closes a bracket expression whose text t starts after the [, or 0 when
# it has none. A leading ! or ^ and a leading ] belong to the set, and the POSIX elements [:name:] [.x.] [=x=] are
# skipped whole, so [[:lower:]]h ends at the second ], as in the shell.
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

# glob_is_gh(p): true when the unquoted glob p, read as the last path component, could match the name gh.
# The shell expands such a pattern against the files in the directory, so it may name gh. * matches any run,
# ? one character, and [...] a set; every other character is literal. A [ with no closing ] is literal, as in
# the shell, so a lone [ (the test command) is not a glob.
function glob_is_gh(p,   r, i, c, j, cls) {
  p = unq(p)
  sub(/.*\//, "", p)
  r = "^"
  for (i = 1; i <= length(p); i++) {
    c = substr(p, i, 1)
    if (c == "*") r = r ".*"
    else if (c == "?") r = r "."
    else if (c == "[") {
      j = class_end(substr(p, i + 1))
      if (j == 0) { r = r "\\["; continue }
      cls = substr(p, i + 1, j - 1)
      # A set with a POSIX class, collating or equivalence element is read as any one character: it can match more
      # than it says, so this errs toward refusing, and it spares awk the class syntax (mawk 1.3.3 lacks it).
      if (cls ~ /\[[:.=]/) r = r "."
      else {
        if (substr(cls, 1, 1) == "!") cls = "^" substr(cls, 2)
        r = r "[" cls "]"
      }
      i += j
    }
    else if (c ~ /[A-Za-z0-9_-]/) r = r c
    else r = r "\\" c
  }
  return ("gh" ~ (r "$"))
}

# glob_names_gh(): true when a word of the raw command is a glob that could match the name gh (g*, ?h, [g]h, a bare *).
# Quotes and backslashes are removed first and the text is cut at the shell separators, so this reads more
# than any real command word and never less. It decides only whether the command is read at all (see the header).
function glob_names_gh(   s, nt, t, k) {
  s = joinc(ENVIRON["CMD"])
  gsub(/[\001-\006]/, "?", s)
  gsub(/\$[\047"]/, "", s)
  gsub(/[\047"\\]/, "", s)
  nt = split(s, t, /[ \t\n;|&()<>]+/)
  for (k = 1; k <= nt; k++)
    if (t[k] ~ /[*?\[]/ && glob_is_gh(t[k])) return 1
  return 0
}

# could_hold_gh(): true when the command may run gh: a gh word, ANSI-C quoting with a backslash (it can spell gh),
# or a glob that could match gh. A command for which this is false is not read further.
function could_hold_gh(   s) {
  s = joinc(ENVIRON["CMD"])
  if (gh_text(s)) { trig = "it has a gh word"; return 1 }
  if (index(s, "$\047") > 0 && index(s, "\\") > 0) { trig = "it has ANSI-C quoting with a backslash, which can spell gh"; return 1 }
  if (brace_expands(s)) { trig = "it has a brace expansion, which can build the name gh"; return 1 }
  if (glob_names_gh()) { trig = "it has a glob that could match the name gh"; return 1 }
  return 0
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
      found("`gh` has an expansion ($name, ${name} or $1) in an argument, quoted or not; the guard cannot read what it expands to, so write the argument out literally or put a body in a file")
    # An unquoted glob or bracket is expanded by the shell before gh runs, so the words gh gets are not the words
    # the guard read: * would become the names of files. Quote it, or write it out.
    if (w[m] ~ /[{}*?\[]/)
      found("`gh` has an unquoted glob or bracket in an argument (* ? [); the shell expands it before gh runs, so the guard cannot read what gh gets; quote the argument or write it out")
  }
  gh_seen = 1
  gh_check(from, last)
}

# refuse(what): the command could hold gh and is not written in the syntax the guard reads (see the header).
function refuse(what) {
  found("the command could hold a gh call (" trig ") and uses syntax the guard does not read (" what "); if gh is only text in it, such as a commit message, put that text in a file (git commit -F <file>) or in single quotes; if it is a gh call, run it as its own simple command, with a body in single quotes or in a file given to --body-file")
}

# dollar_len(c, i): the length of the expansion that starts at the $ at c[i], when it is one the guard reads:
# $name, $1 and the single-character parameters ($? $$ $! $@ $* $# $-) count 2 (the $ and one character; the rest of
# a name is ordinary text), ${name} counts its full length. Anything else ($( ), $[ ], $ followed by a quote,
# ${...} with more than a name) returns 0 and is refused.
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

BEGIN {
  # A command that cannot hold gh is not read, so nothing it holds can be refused.
  if (!could_hold_gh()) exit

  # RUN: command words that can start another program from their arguments. A gh word in the same command
  # refuses the command. Extends the brief list with the common interpreters and wrappers.
  split("xargs env command exec eval nohup timeout nice time sudo doas su runuser chroot setsid stdbuf ionice flock watch busybox strace script parallel sh bash zsh dash ksh source . builtin coproc alias make npm npx yarn pnpm bun deno node python python3 perl ruby php lua awk gawk mawk nawk sed gsed tclsh osascript ssh docker trap at tmux screen systemd-run unshare nsenter taskset vim vi nvim less man fish rbash csh tcsh expect bwrap nix-shell", rn, " ")
  for (k in rn) RUN[rn[k]] = 1
  # ENVBAD: names that are refused as assignments when the command runs gh, besides the patterns in gh_envbad.
  split("PATH IFS ENV BASH_ENV SHELLOPTS PS4 PROMPT_COMMAND HOME XDG_CONFIG_HOME PAGER EDITOR VISUAL BROWSER SHELL", ev, " ")
  for (k in ev) ENVBAD[ev[k]] = 1
  split("then do else if elif while until !", e, " ")
  for (k in e) KEYW[e[k]] = 1
  # SKIPW: words whose segment holds no command to judge. [ and [[ are the test command and test keyword, not globs.
  split("for select case done fi esac [ [[", f, " ")
  for (k in f) SKIPW[f[k]] = 1

  # --- the scanner: words, single and double quotes, and nothing else (see the header) ---
  # The skeleton sk is the command with quoted text replaced by a marker, Q, then \001, the number of the quote and
  # \002. QT[n] holds the quoted text and QD[n] is 1 for a double quote. Outside the subset it refuses and stops.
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
  # An assignment with a subscript (a[0]=x gh ...) is a command prefix that the word split would take for a command word.
  if (sk ~ /[A-Za-z_][A-Za-z0-9_]*\[/) refuse("an array subscript before =")
  sk0 = strip_redirs(sk)

  # --- simple commands ---
  # Redirections were removed by strip_redirs, so the & of 2>&1 is not a separator here.
  s = sk0
  gsub(/&&|\|\|/, "\n", s)
  gsub(/[;|&]/, "\n", s)
  nseg = split(s, seg, "\n")
  gh_seen = 0; runner_seen = 0; dyn_cmd = 0; dyn_gh = 0; envbad = ""

  for (si = 1; si <= nseg; si++) {
    nw = split(seg[si], w, /[ \t]+/)
    j = 1
    while (j <= nw && w[j] == "") j++
    if (j > nw) continue
    # An assignment to a name that changes where gh goes, anywhere in the segment, prefix or not.
    for (k = j; k <= nw; k++) {
      if (w[k] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/) {
        nm = w[k]; sub(/\+?=.*/, "", nm)
        if (gh_envbad(nm) && envbad == "") envbad = nm
      }
    }
    while (j <= nw) {
      if (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/) { j++; continue }
      # function NAME opens a function whose body is a compound command (a brace or paren body is refused earlier).
      # The name is skipped; the body follows and is judged like any other command.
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
    if (dynword(j) || w[j] ~ /[*?\[]/) { dyn_cmd = 1; continue }
    name = base(unq(w[j]))
    # printf -v NAME and read NAME set a variable without an assignment word. They count as an assignment to NAME.
    # (mapfile, getopts, for NAME in and declare -n are not read; see the known limitations.)
    if (name == "printf" || name == "read") {
      for (k = j + 1; k <= nw; k++) {
        tu = unq(w[k])
        if (name == "printf" && tu == "-v" && k < nw) tu = unq(w[k + 1])
        else if (name == "printf" && tu ~ /^-v./) tu = substr(tu, 3)
        else if (name == "printf" || tu ~ /^-/) continue
        if (gh_envbad(tu) && envbad == "") envbad = tu
      }
    }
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
    # find -exec and kin: the command after the primary is judged up to the terminator, a + or a quoted semicolon.
    if (name == "find") {
      for (k = j + 1; k <= nw; k++) {
        if (unq(w[k]) ~ /^-(exec|execdir|ok|okdir)$/ && k + 1 <= nw) {
          if (w[k + 1] ~ /[*?\[]/ && glob_is_gh(w[k + 1])) { dyn_gh = 1; continue }
          if (dynword(k + 1) || w[k + 1] ~ /[*?\[]/) { dyn_cmd = 1; continue }
          x = base(unq(w[k + 1]))
          if (x in RUN) runner_seen = 1
          if (x == "gh") {
            t = nw + 1
            for (q = k + 2; q <= nw; q++) if (unq(w[q]) == ";" || w[q] == "+") { t = q; break }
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
    found("a command word the shell expands (a glob that could name gh) cannot be read; run gh as its own command")
  if (dyn_cmd && gh_maybe())
    found("a command word that is an expansion, in a command that holds a gh word, cannot be read; run gh as its own command")
  if (envbad != "" && (gh_seen || gh_maybe()))
    found("an assignment to " envbad " can change where gh goes or what runs; gh runs with its environment as it is")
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
