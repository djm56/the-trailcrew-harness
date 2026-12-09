#!/bin/sh
#
# orchestrator-guard.sh
#
# The orchestrator does not change files, except plan files, this project's Claude memory and this
# session's scratchpad (see below). This hook makes that a refusal instead of a request.
#
# PreToolUse, registered in .claude/settings.json on Edit|Write|MultiEdit|NotebookEdit|Bash.
# It acts only on the orchestrator. Every other caller passes straight through.
#
# How it tells the orchestrator from a subagent:
#   Claude Code adds `agent_id` to the hook input only when the hook fires inside a
#   subagent (a Task/Agent worker such as the junior-developer). The main thread never carries it.
#   `agent_type` is set inside subagents, and on the main thread only when the session was
#   started with `claude --agent <name>`. So the orchestrator is: no `agent_id`, and
#   `agent_type` either absent or "orchestrator". A session started with `--agent <name>`
#   for any other agent is treated as that agent, which is how a person works on one role by hand.
#
# What it does with Bash for the orchestrator — an allowlist, not a denylist:
#   - Edit, Write, MultiEdit, NotebookEdit — refused, except for these targets. Each is an absolute
#     path with no `..` anywhere, and matching quotes every variable, so input text is never a glob.
#     The path is read from .tool_input.notebook_path for NotebookEdit and from .tool_input.file_path
#     for Edit, Write and MultiEdit. No other field is read, for any tool, the plan allowance included:
#       ~/.claude/plans/                 plan files (Claude Code's plan mode writes there).
#       this project's Claude memory     $HOME/.claude/projects/<seg>/memory/ and below, where
#                                        transcript_path is $HOME/.claude/projects/<seg>/<file>.jsonl,
#                                        <seg> one segment, <file> one name ending in .jsonl with no slash.
#                                        A <seg> of "." is refused, though it resolves to this folder.
#       this session's scratchpad        /private/tmp/claude-<N>/<seg>/<session_id>/scratchpad/ and
#                                        below, or the same under /tmp/claude-<N>/. <N> is one or more
#                                        ASCII digits and nothing else. The uid is not checked: any
#                                        digit-only claude-<N> folder matches, and the session id and
#                                        project segment bind the path to this session. <seg> is the
#                                        project segment of transcript_path above, and session_id is
#                                        non-empty and made only of A-Z a-z 0-9 _ -.
#     The memory and scratchpad allowances need both session_id and transcript_path in the input, and
#     an input missing either is refused for them.
#     The scratchpad layout is Claude Code's own, not a documented API. If it changes, the allowance
#     stops matching and the guard refuses, which is the safe direction. Short of the accepted bypass
#     classes listed in this header, the orchestrator cannot create a symlink, because `ln` is not on
#     its allowlist.
#   - Bash: every simple command must start with a command word that is a plain, unquoted,
#     unescaped bare name (or an absolute path in /bin, /usr/bin, /usr/local/bin, /usr/sbin,
#     /sbin, /opt/homebrew/bin) found in the READ list in the awk program below. Anything else
#     is refused: an unlisted command (rm, xargs, sudo, env, nice, nohup, timeout, time,
#     python, make, ...), a quoted or escaped command word ('rm', r\m), or a command word made
#     of an expansion ($X, $(...)). Over-refusal is the design: the orchestrator delegates
#     instead. Leading VAR=value words and the keywords then/do/else/if/elif/while/until/!
#     are skipped to reach the command word; `command -v` and `command -V` are skipped as a
#     whole; for/select/case/done/fi/esac segments name no command. An assignment to PATH,
#     IFS, ENV, BASH_ENV, SHELLOPTS, PS4, PROMPT_COMMAND, LD_*, DYLD_*, GIT_*, GH_* or GITHUB_*
#     (the prefix, then one or more capitals or underscores) is refused.
#   - Output redirects are refused, except to /dev/null, /dev/stderr, /dev/stdout and /dev/tty
#     and fd copies (2>&1, >&2, >&-). An exception holds only when it ends at a word boundary
#     (end of text, whitespace, ; & | or a parenthesis): >&2x, >&2.md and >/dev/nullx are file
#     redirects and are refused.
#   - Syntax the quote scanner does not model is refused outright, because the shell and the
#     scanner would then disagree about where a quote opens or closes: a # that starts a word
#     (a comment), a $ followed by a single quote, << (here-documents and here-strings), and any
#     quote or substitution still open at the end of the input.
#   - $( ... ) and backtick bodies are judged as commands in their own right, wherever they sit,
#     including inside double quotes. ${NAME} is read as an expansion; any other ${...} is split
#     on its braces and normally refused. Exception: an escaped backtick inside a backtick body
#     (written as \`) is not judged, so a nested body written with escapes is read as text.
#   - Some listed readers can still write or run code through their arguments. Those get an
#     argument check, and a refusal here is not a refusal of the reader itself:
#       sed/gsed   the script must be proved read-only (see sed_script_ok): only s/re/repl/[gpiI0-9],
#                  /re/ addresses and the commands p P d D q = n N g G h H x, with no backslash,
#                  and never w, W, e, -i, --in-place or -f. -e and --expression are read.
#                  Exception: on BSD sed (macOS), a bracket expression that holds the delimiter,
#                  such as s/[/]/x/;w ./p, hides a w command from this check.
#       awk family only the options -F and -v (their values are not read). Any other option is
#                  refused, and so is any other word, program text included, that holds >, |,
#                  @ or system. That over-refuses a program such as ($1>5); the orchestrator
#                  delegates it. The check runs where awk is the command word, including
#                  find -exec awk.
#       find       -delete, -fprint*, -fls are refused. -exec/-execdir/-ok/-okdir are allowed
#                  only when the command is itself a listed reader (not find, cd or [); that
#                  command is judged by the same rules as anywhere else. Its arguments end at the
#                  find terminator: a \; word, a quoted ';', or a + directly after the {}
#                  placeholder. A standalone {} is rewritten to the control character \005. The
#                  control characters \001-\006 in the input are replaced by ? first, so no
#                  input text can stand in for it. A + anywhere else inside the arguments, a
#                  second find primary inside them, or no terminator at all, is refused. Quoted
#                  and escaped primaries are unquoted before they are compared, so \-delete and
#                  a quoted -delete are read as -delete.
#       unzip      only -l, -p, -t, -v or -Z, with plain archive names and no other option.
#       sort       -o, --output and --compress-program (and abbreviations of them) are refused.
#       tree       -o, --output (and abbreviations) and any option cluster holding R are
#                  refused (-R writes 00Tree.html files).
#       uniq       more than one operand is refused: the second one is an output file.
#                  Exception: a - operand is not counted, so uniq - out writes out.
#       date       -s and --set (and abbreviations) are refused.
#       file       -C and --compile (and abbreviations) are refused.
#       rg         --pre* and --hostname-bin are refused (they run a program).
#       curl       an allowlist: option clusters of s S I L f i v; the exact long forms --silent,
#                  --show-error, --head, --location, --fail, --include, --verbose and
#                  --compressed; -H and --header with a value; -m, --max-time and
#                  --connect-timeout with a plain number (--max-time=N too); -X or --request
#                  with GET or HEAD only; and http:// or https:// URLs. Everything else is
#                  refused, so -o -O -c -D -K -w -d -T and every long write option are out
#                  without being named. The guard cannot tell whether a GET changes a server, it does
#                  not read a .curlrc, and it does not read the value of a curl -H or --header.
#       git        only the subcommands in GITREAD, plus these listing forms: exactly `git
#                  remote` or `git remote -v` with nothing after, `branch` with no write option
#                  and no operand except the value of --list, -l, --contains, --merged,
#                  --no-merged, --points-at, --sort or --format, `config` with a read option
#                  (--get, --get-all, --get-regexp, --list, -l, --show-origin) and no write
#                  option, `tag` with nothing, -l, --list or -n first and no write option,
#                  `stash list|show`, `worktree list`, `reflog` or `reflog show`, and `notes`,
#                  `notes list` or `notes show`. -c, --config-env and --exec-path are refused,
#                  and so are --output, -O and --open-files-in-pager.
#       gh         read forms only: pr view, pr diff, pr checks, pr list, pr status; run list and
#                  run view (--log-failed and --log included); search prs; api <path> as GET, with
#                  no -f, -F, --field, --raw-field or --input; api graphql with query=... text and
#                  plain name=value variables (no @ file value), POST or GET, and no "mutation" in
#                  any letter case anywhere in the command. A global -R or --repo with a value (at
#                  most one /; see Refused outright) is allowed. --web and -w are refused, and so is
#                  any -w cluster (run list -w, which names --workflow, is refused too). pr checks
#                  refuses --watch and -i/--interval.
#                  Every other subcommand and every unknown word is refused, because aliases and
#                  extensions can run anything. The GH_* and GITHUB_* variables are refused as
#                  assignments (see above).
#                  Refused outright: any gh word carrying a backslash escape, unquoted or inside
#                  double quotes; an api endpoint containing :// or starting with //; a -R or --repo
#                  value with more than one /, in every spelling and before or after the subcommand;
#                  -H or --header values containing override, authorization or x-http in any letter
#                  case; and a second word after the api endpoint.
#                  Known limitations: the flag parsing is word-level and not gh's own parser;
#                  "mutation" is matched as text, so a query that merely mentions the word is
#                  over-refused; gh's own config and aliases are not read; a `gh api` GET can still
#                  read anything the token can read, including private repos and org data. Only the
#                  -H values named above are checked; other headers are not read. --jq, -q and
#                  --template programs are not read, so --jq '$ENV.GH_TOKEN' prints the token, which
#                  is no new capability because echo can already. --cache writes into gh's own cache
#                  directory. --paginate can run long. The -w cluster check over-refuses any
#                  short-option cluster holding a w. gh api is unreachable in its plain spelling
#                  because settings.json denies Bash(gh api:*). That deny is a prefix match, so the
#                  spelling gh -R o/r api ... misses it and reaches the operator's permission prompt.
#       sh, bash, zsh, dash, ksh   only with -n among the leading options (a syntax check);
#                  -c in any cluster and any +option are refused.
#     For sed, gsed, sort, tree, curl, git, gh, uniq, date, file, rg, the awk family and the shells,
#     any argument word that holds an expansion ($, a backtick or $( ), quoted or not, is
#     refused because it could be an option the guard cannot read: sort "$X" out and
#     sh -n "$f" are refused. Write such an argument out literally, or delegate. For find, any
#     unquoted expansion is refused, except as the value of a value-taking primary such as -name;
#     a quoted expansion is refused too once the primaries have started. A quoted expansion
#     ("$f") as a find path operand, or as an argument of a reader outside the list above
#     (cat, grep, wc and the like), is read as an operand.
#   - Long options are matched by prefix, because GNU getopt accepts abbreviations. That
#     over-refuses (sort --out) and is intended. curl is the exception: it matches exact names.
#     Exception: an escaped = (for example --output\=f) defeats the prefix match.
#   - Escaped punctuation: any escaped character that is not a letter, digit, `_ . / -` is dropped
#     before the argument checks read a word. Escaped letters, digits and those four characters stay.
#
# It is a guard, not a sandbox. It reads the command text; it cannot see what a script file
# does when run, a file whose name is an option that a glob expands to, or what a variable
# holds at run time. Quoted text is replaced by an opaque marker in the command skeleton;
# the quoted text is kept on the side and read back only where a check needs it (find
# primaries, sed scripts, option letters). For the file tools it judges the path it is given,
# not what that path points to. Subagents share the scratchpad and the memory folder and hold
# `ln`, so a subagent could plant a symlink there, and an allowed Write through that symlink
# would land in the project. The guard does not detect this. The risk is known and not mitigated.
# Accepting it is the operator's decision. That decision has not yet been recorded, and the risk
# is not in the operator's dated accepted list below.
#
# Failing safe — "an incomplete check produces nothing":
#   No jq, empty input, input that is not a JSON object, a missing awk, or an awk that exits
#   non-zero (whatever it printed is discarded): the hook prints
#   nothing on stdout and exits 0, so the call goes ahead exactly as if the hook were not
#   installed. It never refuses with a reason it could not establish. A one-line note goes
#   to stderr, which Claude Code shows only in its debug output.
#   Note: that means a machine without jq has no write ban on the orchestrator. The fix is
#   to install jq, not to change this behaviour.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr,
# and exits 2 — the same shape qa-guard.sh uses — so the reason reaches the model whichever
# channel Claude Code reads.
#
# Known limitations (accepted by the operator, 2026-12-04)
#
# This guard is a best-effort backstop against accidental writes by the orchestrator. It is not a
# sandbox against deliberate evasion. The hard part is the ban on Edit, Write, MultiEdit and
# NotebookEdit. The Bash allowlist is a second line, and a deliberate caller can walk round it.
#
# These bypass classes are open and accepted as they stand:
#   - Nested escaped backticks: echo `echo \`touch a\``
#   - A backslash-newline before $' or << hides them from the refusals: a dollar sign, a backslash
#     and a line break, then a single quote, is one $' string to the shell but not to the guard.
#   - Escaped punctuation in arguments: awk \{print\ 1\ \>\ \"o\"\} and sort --output\=f in
#   - uniq - out (the - operand is not counted, so the second word is written as output)
#   - BSD sed bracket delimiter: sed 's/[/]/x/;w ./p' f
#   - Assign-then-evaluate: X='a[$(touch b)]'; [[ $X -eq 1 ]]
#
# Decisions by the operator that bear on this file:
#   - jq or awk absent, or awk exiting non-zero: the guard allows the call (fail-open). Kept by
#     operator decision.
#   - curl POST, -d and -T are refused by design. The curl allowlist admits only GET and HEAD.

# skip <note>: the check could not run. Say so quietly and let the call through.
skip() {
  printf '[orchestrator-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

# deny <reason>: refuse the call with one actionable line.
deny() {
  msg="The orchestrator does not change files — $1. $DELEGATE"
  if ! jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"The orchestrator does not change files; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

DELEGATE="Hand the change to the junior-developer agent (code) or the doc-writer agent (docs and mission files)."

command -v jq >/dev/null 2>&1 || skip "jq not found on PATH"
command -v awk >/dev/null 2>&1 || skip "awk not found on PATH"

INPUT="$(cat)"
[ -n "$INPUT" ] || skip "no hook input on stdin"
printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1 || skip "hook input is not a JSON object"

AGENT_ID="$(printf '%s' "$INPUT" | jq -r '.agent_id // empty' 2>/dev/null)"
AGENT_TYPE="$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null)"
TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"

# Inside a subagent: not ours.
[ -z "$AGENT_ID" ] || exit 0

# Main thread of a session started as another agent (claude --agent <name>): not ours.
case "$AGENT_TYPE" in
  "" | orchestrator) ;;
  *) exit 0 ;;
esac

# project_seg: 0 when TP (the transcript_path) is $HOME/.claude/projects/<seg>/<file>.jsonl with one
# non-empty segment and one file name. Sets mseg, the project segment, which both allowances use.
# Every pattern below quotes its variables, so the values are matched literally.
project_seg() {
  case "$TP" in
    "$HOME"/.claude/projects/*) ;;
    *) return 1 ;;
  esac
  mrest="${TP#"$HOME"/.claude/projects/}"
  case "$mrest" in
    */*) ;;
    *) return 1 ;;
  esac
  mseg="${mrest%%/*}"
  mfile="${mrest#*/}"
  [ -n "$mseg" ] && [ "$mseg" != "." ] || return 1
  case "$mfile" in
    */*) return 1 ;;
    ?*.jsonl) ;;
    *) return 1 ;;
  esac
  return 0
}

# memory_target: 0 when TARGET is under $HOME/.claude/projects/<mseg>/memory/. Needs project_seg
# to have succeeded first, since it reads mseg.
memory_target() {
  MEMDIR="$HOME/.claude/projects/$mseg/memory"
  case "$TARGET" in
    "$MEMDIR"/?*) return 0 ;;
  esac
  return 1
}

# scratch_under <root>: 0 when TARGET is <root><N>/<seg>/<SID>/scratchpad/<something>. <root> is
# /private/tmp/claude- or /tmp/claude-. <N> must be one or more digits: the uid is not checked, only
# its shape. <seg> is the project segment mseg (so the scratchpad belongs to this project), and SID is
# this session's id (checked before this runs). Needs project_seg to have succeeded first.
scratch_under() {
  case "$TARGET" in
    "$1"*) ;;
    *) return 1 ;;
  esac
  srest="${TARGET#"$1"}"
  case "$srest" in
    */*) ;;
    *) return 1 ;;
  esac
  uidn="${srest%%/*}"
  case "$uidn" in
    "" | *[!0-9]*) return 1 ;;
  esac
  srest="${srest#*/}"
  case "$srest" in
    */*) ;;
    *) return 1 ;;
  esac
  sseg="${srest%%/*}"
  srest2="${srest#*/}"
  [ "$sseg" = "$mseg" ] || return 1
  case "$srest2" in
    "$SID"/scratchpad/?*) return 0 ;;
  esac
  return 1
}

# allowed_scratch: 0 when TARGET may be written by the orchestrator under the memory or scratchpad
# allowance (see the header), else 1. Uses TARGET and INPUT.
allowed_scratch() {
  case "$TARGET" in
    /*) ;;
    *) return 1 ;;
  esac
  case "$TARGET" in
    *..*) return 1 ;;
  esac
  [ -n "$HOME" ] || return 1
  TP="$(printf '%s' "$INPUT" | jq -r '.transcript_path // empty' 2>/dev/null)"
  SID="$(printf '%s' "$INPUT" | jq -r '.session_id // empty' 2>/dev/null)"
  [ -n "$TP" ] && [ -n "$SID" ] || return 1
  project_seg || return 1
  memory_target && return 0
  case "$SID" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*) return 1 ;;
  esac
  scratch_under "/private/tmp/claude-" && return 0
  scratch_under "/tmp/claude-" && return 0
  return 1
}

case "$TOOL" in
  Edit | Write | MultiEdit | NotebookEdit)
    # NotebookEdit names its path in notebook_path; the other three write tools use file_path.
    # Each tool's own field only, so a second field cannot change what is judged.
    if [ "$TOOL" = NotebookEdit ]; then
      TARGET="$(printf '%s' "$INPUT" | jq -r '.tool_input.notebook_path // empty' 2>/dev/null)"
    else
      TARGET="$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)"
    fi
    # Plan mode writes its plan file with Write. That is not a project file.
    if [ -n "$HOME" ] && [ -n "$TARGET" ]; then
      case "$TARGET" in
        "$HOME"/.claude/plans/*)
          case "$TARGET" in
            *..*) ;;
            *) exit 0 ;;
          esac
          ;;
      esac
    fi
    # This project's Claude memory, or this session's scratchpad. See the header.
    allowed_scratch && exit 0
    deny "\`$TOOL\` writes files; the orchestrator may write only plan files, this project's Claude memory folder and this session's scratchpad"
    ;;
  Bash)
    CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)"
    [ -n "$CMD" ] || skip "Bash call carried no command"
    ;;
  *)
    exit 0
    ;;
esac

# --- Bash: read the command text; allow only listed read-only commands. ---
#
# The awk program below prints one line — the problem found — or nothing.
# 1. It walks the command character by character and builds a "skeleton". Quoted text becomes
#    the marker Q\001<n>\002 (the text itself goes to QT[n], and QD[n] says whether it was
#    double-quoted); a backslash-escaped character becomes \~ followed by the character when it
#    is a letter, digit, _ . / or -, else \~ alone; an escaped ; becomes a bare \. Each $( ... )
#    and backtick body is built separately and judged as commands of its own; the word that
#    held it keeps the mark \003. Control characters \001-\006 in the input are replaced by ?
#    first, so no input text can forge a marker.
# 2. It looks for output redirects in the skeleton, after removing the harmless ones.
# 3. It splits the skeleton into simple commands, finds each command word, and requires it to
#    be a plain listed reader, then runs that reader's argument checks.
REASON="$(CMD="$CMD" awk '
function base(w) { sub(/.*\//, "", w); return w }
function found(msg) { print msg; done = 1; exit }

# unq(s): the text the shell would pass for one skeleton word. Quote markers are replaced by
# the quoted text, and the \~ escape marks are removed (the escaped letter stays).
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

# dynword(i): word i holds an expansion, quoted or not ($, a backtick or a $( substitution).
# What it expands to is unknown, and it could be an option the checks never see.
function dynword(i) {
  return (w[i] ~ /[$\003]/ || qdyn(w[i]))
}

# strip_redir(t, re): remove each match of re from t when the match ends at a word boundary
# (end of text, whitespace, ; & | or a parenthesis). A match that runs on into more word text,
# as in >&2x or >/dev/nullx, is left in place: the shell reads that as a file name.
function strip_redir(t, re,   out, m, post, nxt) {
  out = ""
  while (match(t, re)) {
    m = substr(t, RSTART, RLENGTH)
    post = substr(t, RSTART + RLENGTH)
    nxt = substr(post, 1, 1)
    if (nxt == "" || nxt ~ /[ \t\n;&|()]/) m = " "
    out = out substr(t, 1, RSTART - 1) m
    t = post
  }
  return out t
}

# longopt(u, full): u is a long option whose name (before any =) is a prefix of full, which is
# how GNU getopt reads an abbreviation.
function longopt(u, full,   n) {
  if (u !~ /^--/) return 0
  n = substr(u, 3)
  sub(/=.*/, "", n)
  return (n != "" && index(full, n) == 1)
}

# cmdword(cw): the command name when cw is a plain word (a bare name, [ or [[, or an absolute
# path in a system directory), else "" for anything quoted, escaped, expanded or elsewhere.
function cmdword(cw) {
  if (cw == "[" || cw == "[[") return "["
  if (cw ~ /^[A-Za-z][A-Za-z0-9_.+-]*$/) return cw
  if (cw ~ SYSPATH) return base(cw)
  return ""
}

# unzip_check(from, last): the unzip arguments w[from..last] must be read-only options and plain
# names. The \005 word (a find placeholder) counts as a name. Any other terminator-looking word
# (a bare "\" or a "+") is refused here: find_check has already cut the arguments at the real one.
function unzip_check(from, last,   m, ro) {
  ro = 0
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    if (w[m] ~ /^-(l|p|t|v|Z)$/) { ro = 1; continue }
    if (w[m] == "\005" || w[m] ~ /^[A-Za-z0-9._\/][A-Za-z0-9_.\/-]*$/) continue
    found(UNZIP_MSG)
  }
  # At least one read-only option must be present: a bare unzip extracts.
  if (!ro) found("`unzip` without -l, -p, -t, -v or -Z extracts the archive")
}

# fname_rewrite(t): the find placeholder {} becomes the word \005 only when it stands alone:
# start of command or whitespace before, and whitespace, +, \; (the bare "\" mark) or end of
# command after. Everywhere else {} is left for the separator rule, so A={} and X=a{} split.
function fname_rewrite(t,   out, i, L, before, after) {
  out = ""
  L = length(t)
  i = 1
  while (i <= L) {
    if (substr(t, i, 2) == "{}") {
      before = (i == 1) ? " " : substr(t, i - 1, 1)
      after = substr(t, i + 2, 1)
      if (before ~ /[ \t]/ && (after == "" || after ~ /[ \t+\\]/)) {
        out = out " \005 "
        i += 2
        continue
      }
    }
    out = out substr(t, i, 1)
    i++
  }
  return out
}

# push(k) / pop(): open and close a substitution body ($( or backtick). The body has its own
# skeleton, quote state and paren depth; on pop it is queued for judging and the word that held
# it gets the mark \003 (in the quoted text when the substitution sat inside double quotes).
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

# sed_script_ok(t): true when sed script text t can be proved free of w, W, e, r-style file
# or command actions. Whatever is left after peeling the forms below must be only the allowed
# one-letter commands, digits, and separators. A script with a backslash cannot be peeled and is
# refused, and so is one that ends in a bare address.
function sed_script_ok(t,   r) {
  if (t ~ /[,$!]$/) return 0
  r = t
  gsub(/s\/[^\/\\\n]*\/[^\/\\\n]*\/[gpiI0-9]*/, " ", r)
  gsub(/\/[^\/\\\n]*\//, " ", r)
  gsub(/[ \t\n;{}!,$0-9pPdDq=nNgGhHx]/, "", r)
  return (r == "")
}

# sed_check(from, last): read sed options and the script, then require sed_script_ok.
function sed_check(from, last,   m, u, hase, expe, scr, pos1, haspos, pos1dyn, dyn) {
  hase = 0; expe = 0; scr = ""; pos1 = ""; haspos = 0; pos1dyn = 0
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    u = unq(w[m])
    dyn = (w[m] ~ /[$\003]/ || qdyn(w[m]))
    if (expe) {
      if (dyn) found(SEDDYN)
      scr = scr "\n" u; expe = 0; continue
    }
    if (u ~ /^-[nErszub]*e$/ || u == "--expression") { hase = 1; expe = 1; continue }
    if (u ~ /^--expression=/) {
      if (dyn) found(SEDDYN)
      hase = 1; scr = scr "\n" substr(u, 14); continue
    }
    if (u ~ /^-[nErszub]+$/ || u ~ /^--(quiet|silent|regexp-extended|separate|null-data|unbuffered|posix|debug|sandbox|binary|zero-terminated)$/) continue
    if (u == "-") continue
    if (u ~ /^-/) found("`sed` has an option the guard cannot read (-i, -f and --in-place write or hide the script)")
    if (!haspos) { haspos = 1; pos1 = u; pos1dyn = dyn }
  }
  if (expe) found("`sed -e` has no script")
  if (!hase) {
    if (pos1dyn) found(SEDDYN)
    scr = pos1
  }
  if (!sed_script_ok(scr)) found("`sed` script the guard cannot prove read-only; only s/re/repl/flags, /re/ addresses and p P d D q = n N g G h H x are read (never w, W, e, backslashes)")
}

# git_check(from, last): global options, then the subcommand, which must be a reading one.
function git_check(from, last,   m, u, q, sub_, ok) {
  m = from
  while (m <= last) {
    u = unq(w[m])
    if (u == "-C") { m += 2; continue }
    if (u ~ /^-c/ || u ~ /^--(config-env|exec-path)/) found("`git -c`, --config-env and --exec-path can make git run a program")
    if (u ~ /^-/) { m++; continue }
    break
  }
  if (m > last) return
  sub_ = w[m]
  for (q = m + 1; q <= last; q++) {
    u = unq(w[q])
    if (longopt(u, "output") || longopt(u, "open-files-in-pager") || u ~ /^-O/) found("`git` option that writes a file or runs a pager")
  }
  if (sub_ in GITREAD) return
  ok = 0
  if (sub_ == "branch") {
    ok = 1
    for (q = m + 1; q <= last; q++) {
      if (w[q] ~ /^-(d|D|m|M|c|C|f|u)$/ || w[q] ~ /^--(delete|move|copy|force|set-upstream|unset-upstream|edit-description|track)/) ok = 0
      if (w[q] !~ /^-/ && w[q-1] !~ /^(--list|-l|--contains|--merged|--no-merged|--points-at|--sort|--format)$/ && w[q] != "") ok = 0
    }
  }
  if (sub_ == "remote") {
    ok = (w[m+1] == "" || w[m+1] == "-v")
    for (q = m + 2; q <= last; q++) if (w[q] != "") ok = 0
  }
  if (sub_ == "config") {
    for (q = m + 1; q <= last; q++) if (w[q] ~ /^(--get|--get-all|--get-regexp|--list|-l|--show-origin)$/) ok = 1
    for (q = m + 1; q <= last; q++) if (w[q] ~ /^(-e|--edit|--unset|--unset-all|--add|--replace-all|--remove-section|--rename-section|--set|--fixed-value)$/) ok = 0
  }
  if (sub_ == "tag") {
    ok = (w[m+1] == "" || w[m+1] == "-l" || w[m+1] == "--list" || w[m+1] == "-n")
    for (q = m + 1; q <= last; q++) if (w[q] ~ /^-[dfasumFe]$/ || w[q] ~ /^--(delete|force|annotate|sign|local-user|message|file|edit)/) ok = 0
  }
  if (sub_ == "stash") ok = (w[m+1] == "list" || w[m+1] == "show")
  if (sub_ == "worktree") ok = (w[m+1] == "list")
  if (sub_ == "reflog") ok = (w[m+1] == "" || w[m+1] == "show")
  if (sub_ == "notes") ok = (w[m+1] == "" || w[m+1] == "list" || w[m+1] == "show")
  if (!ok) found("`git " sub_ "` changes the repository; the orchestrator only reads it (status, log, diff, show, blame)")
}

# gh_web(from, last): --web opens a browser, and -w is its short form. Any short cluster holding w is
# refused too, because -w also names --workflow in some gh commands; over-refusal is the design here.
function gh_web(from, last,   q, u) {
  for (q = from; q <= last; q++) {
    if (w[q] == "") continue
    u = unq(w[q])
    if (u ~ /^--web/ || u ~ /^-[A-Za-z]*w/) found("`gh --web` (or -w) opens a browser; the orchestrator reads gh output in the terminal")
  }
}

# gh_escaped(i): true when gh word i carries a backslash escape, unquoted or inside double quotes. An
# unquoted escape is left in the skeleton as \~ (or a bare \ for an escaped ;). Double-quoted text keeps
# its backslashes in QT, so a backslash there marks the word too. Single quotes take no escape.
function gh_escaped(i,   s, p, q, idx) {
  if (w[i] ~ /\\/) return 1
  s = w[i]
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    idx = substr(s, p + 1, q - p - 1)
    if (QD[idx] && QT[idx] ~ /\\/) return 1
    s = substr(s, q + 1)
  }
  return 0
}

# gh_repo(from, last): every -R or --repo value, in any spelling and before or after the subcommand,
# must hold at most one /. A value with more is host-qualified (host/owner/repo), which is not read.
function gh_repo(from, last,   m, u, v, n, hit) {
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    u = unq(w[m])
    v = ""; hit = 0
    if (u == "-R" || u == "--repo") { hit = 1; if (m + 1 <= last) v = unq(w[m + 1]) }
    else if (u ~ /^--repo=/) { hit = 1; v = substr(u, 8) }
    else if (u ~ /^-R./) { hit = 1; v = substr(u, 3) }
    if (!hit) continue
    n = gsub(/\//, "/", v)
    if (n > 1) found("`gh` -R or --repo value has more than one /; a host-qualified repository is not read")
  }
}

# hdr_refused(v): true when a -H or --header value names a header the guard refuses: override,
# authorization or x-http, in any letter case. Other headers are not read.
function hdr_refused(v) {
  return (tolower(v) ~ /override|authorization|x-http/)
}

# gh_api(from, last): the arguments of `gh api`. A REST call is read-only only as GET, and it may carry
# no field and no --input, since those make it a request body. A graphql call may POST, but only with
# query=... text and plain name=value variables, never a file (a value starting with @), never --input,
# and never the word mutation. Option values are read as the shell passes them, quotes removed.
# The shorthand value flags are -X -F -f -H -q -t -p, and the long ones take the same values.
# GAF holds the -f, -F, --field and --raw-field values, in order.
function gh_api(from, last,   m, u, nm, val, hasval, cl, k, c, rest, path, haspath, meth, hasmeth, nin, nf, fv, fval, gql, mu, i, endopts) {
  path = ""; haspath = 0; meth = ""; hasmeth = 0; nin = 0; nf = 0; endopts = 0
  split("", GAF)
  m = from
  while (m <= last) {
    if (w[m] == "") { m++; continue }
    u = unq(w[m])
    if (!endopts && u == "--") { endopts = 1; m++; continue }
    if (endopts || u == "-" || u !~ /^-/) {
      # gh api takes one endpoint. After --, a flag-shaped word is positional, so it is refused here too.
      if (haspath) found("`gh api` takes one endpoint; a second word is refused")
      path = u; haspath = 1
      m++; continue
    }
    if (u ~ /^--/) {
      nm = substr(u, 3); hasval = 0; val = ""
      if (index(nm, "=") > 0) { val = substr(nm, index(nm, "=") + 1); nm = substr(nm, 1, index(nm, "=") - 1); hasval = 1 }
      if (nm == "method" || nm == "field" || nm == "raw-field" || nm == "header" || nm == "jq" || nm == "template" || nm == "preview" || nm == "cache") {
        if (!hasval) {
          if (m + 1 > last) found("`gh api " u "` has no value")
          val = unq(w[m + 1]); m++
        }
        if (nm == "header" && hdr_refused(val)) found("`gh api` sets a -H or --header value the guard refuses (override, authorization or x-http)")
        if (nm == "method") { hasmeth = 1; meth = val }
        else if (nm == "field" || nm == "raw-field") { nf++; GAF[nf] = val }
      }
      else if (nm == "input") {
        # --input takes a file name, which is read as its value, so the name is not a second word.
        nin = 1
        if (!hasval) { if (m + 1 > last) found("`gh api " u "` has no value"); m++ }
      }
      else if (!(nm == "include" || nm == "paginate" || nm == "slurp" || nm == "silent" || nm == "verbose"))
        found("`gh api " u "` is an option the guard does not read")
      m++; continue
    }
    cl = substr(u, 2)
    for (k = 1; k <= length(cl); k++) {
      c = substr(cl, k, 1)
      if (c == "X" || c == "F" || c == "f" || c == "H" || c == "q" || c == "t" || c == "p") {
        rest = substr(cl, k + 1)
        if (substr(rest, 1, 1) == "=") rest = substr(rest, 2)
        if (rest == "") {
          if (m + 1 > last) found("`gh api -" c "` has no value")
          rest = unq(w[m + 1]); m++
        }
        if (c == "X") { hasmeth = 1; meth = rest }
        else if (c == "F" || c == "f") { nf++; GAF[nf] = rest }
        else if (c == "H" && hdr_refused(rest)) found("`gh api` sets a -H or --header value the guard refuses (override, authorization or x-http)")
        break
      }
      if (c == "i" || c == "h") continue
      found("`gh api " u "` has an option the guard does not read")
    }
    m++
  }
  if (!haspath) found("`gh api` has no endpoint")
  if (path ~ /:\/\// || substr(path, 1, 2) == "//") found("`gh api` endpoint contains :// or starts with //; only a path under the API is read")
  gql = (path == "graphql")
  if (hasmeth) {
    mu = toupper(meth)
    if (mu != "GET" && (!gql || mu != "POST")) found("`gh api -X " meth "` can change the server; the orchestrator reads with GET (graphql may also POST)")
  }
  if (!gql) {
    if (nf > 0 || nin) found("`gh api` with -f, -F, --field, --raw-field or --input sends a request body, which is a write; the orchestrator reads with GET only")
    return
  }
  if (nin) found("`gh api graphql --input` reads the request from a file")
  for (i = 1; i <= nf; i++) {
    fv = GAF[i]
    if (fv !~ /^[A-Za-z_][A-Za-z0-9_]*=/) found("`gh api graphql` field `" fv "` is not query=... or a plain name=value")
    fval = substr(fv, index(fv, "=") + 1)
    if (substr(fval, 1, 1) == "@") found("`gh api graphql` field value starts with @, which reads a file")
  }
  if (MUTX) found("`gh api graphql` with the word mutation in the command; the orchestrator reads only")
}

# gh_check(from, last): the arguments of gh. Global -R or --repo, with a value of at most one /, is a
# read target and is allowed. Then the subcommand must be one of the listed read forms. Every other word
# is refused, and so is any unknown subcommand, because aliases and extensions can run anything. See the header.
function gh_check(from, last,   m, u, top, sec, ok, q) {
  for (m = from; m <= last; m++) if (gh_escaped(m)) found("`gh` word with a backslash escape; the orchestrator reads gh commands with no escapes")
  gh_repo(from, last)
  m = from
  while (m <= last) {
    if (w[m] == "") { m++; continue }
    u = unq(w[m])
    if (u == "-R" || u == "--repo") { m += 2; continue }
    if (u ~ /^--repo=/ || u ~ /^-R./) { m++; continue }
    if (u ~ /^-/) found("`gh " u "` is a global option the guard does not read")
    break
  }
  if (m > last) found("`gh` with no subcommand; the orchestrator runs only the listed read forms")
  top = unq(w[m])
  sec = (m + 1 <= last) ? unq(w[m + 1]) : ""
  gh_web(m, last)
  if (top == "api") { gh_api(m + 1, last); return }
  ok = 0
  if (top == "pr") ok = (sec ~ /^(view|diff|checks|list|status)$/)
  if (top == "run") ok = (sec ~ /^(list|view)$/)
  if (top == "search") ok = (sec == "prs")
  # pr checks --watch and -i/--interval poll until the checks finish, so the command may not return.
  if (top == "pr" && sec == "checks") {
    for (q = m + 1; q <= last; q++) {
      if (w[q] == "") continue
      u = unq(w[q])
      if (u ~ /^--watch/ || u ~ /^--interval/ || u ~ /^-i/) found("`gh pr checks` with --watch or -i/--interval polls until the checks finish; the orchestrator reads them once")
    }
  }
  if (!ok) found("`gh " top " " sec "` is not on the orchestrator read-only list (pr view, diff, checks, list, status; run list, view; search prs; api)")
}

# find_check(from, last): the arguments of find. See the header for the rules.
function find_check(from, last,   m, q, t, u, uu, x, pathsec) {
  pathsec = 1
  m = from
  while (m <= last) {
    u = unq(w[m])
    if (pathsec && (u ~ /^-/ || u == "!" || w[m] ~ /\\~/)) pathsec = 0
    if (u == "-delete") found("`find -delete` deletes files")
    if (u ~ /^-fprint/ || u == "-fls") found("`find " u "` writes a file")
    if (u ~ /^-(exec|execdir|ok|okdir)$/) {
      if (m + 1 > last) found("`find " u "` has no command")
      x = cmdword(w[m + 1])
      if (x == "") found("`find " u "` runs a command the guard cannot read (quoted, escaped, expanded, or not a plain name)")
      if (!(x in EXECOK)) found("`find " u " " x "` runs a command that is not on the read-only list")
      t = 0
      for (q = m + 2; q <= last; q++) {
        uu = unq(w[q])
        if (w[q] == "\\" || uu == ";") { t = q; break }
        if (uu == "+") {
          if (w[q - 1] == "\005") { t = q; break }
          found("`find " u " " x "` has a + that does not directly follow {}; the guard cannot tell where the command ends")
        }
        if (uu ~ /^-(delete|fprint|fls|exec|ok)/) found("`find " u " " x "` has a find primary among the command arguments; the guard cannot tell where the command ends")
      }
      if (t == 0) found("`find " u " " x "` has no terminator the guard can read (\\; or + after {})")
      check_reader(x, m + 2, t - 1)
      m = t + 1
      continue
    }
    if (((w[m] ~ /[$\003]/) || (!pathsec && qdyn(w[m]))) && !(m > from && (unq(w[m - 1]) in VALPRIM)))
      found("`find` has an expansion where a path or a primary could be; quote the path, write the primary out literally")
    m++
  }
}

# check_reader(v, from, last): the argument checks for listed reader v whose arguments are w[from..last].
function check_reader(v, from, last,   m, u, np, ok) {
  if (v in CHECKED) {
    for (m = from; m <= last; m++)
      if (dynword(m))
        found("`" v "` has an expansion ($, a backtick or $( ) in an argument, quoted or not; it could be an option the guard cannot read, so write the argument out literally")
  }
  if (v == "unzip") { unzip_check(from, last); return }
  if (v == "find") { find_check(from, last); return }
  if (v == "sed" || v == "gsed") { sed_check(from, last); return }
  if (v == "git") { git_check(from, last); return }
  if (v == "gh") { gh_check(from, last); return }
  if (v in SHELLS) {
    ok = 0
    for (m = from; m <= last; m++) {
      u = w[m]
      if (u ~ /^\+/) found("`" v "` with a + option can turn the syntax-check mode off")
      if (u !~ /^-/ || u == "--") break
      if (u ~ /^-[A-Za-z]*c/) found("`" v " -c` runs inline code the guard cannot inspect")
      if (u ~ /^-[A-Za-z]*n/) ok = 1
    }
    if (!ok) found("`" v "` runs a script; only `" v " -n` (syntax check) is allowed")
    return
  }
  if (v ~ /^(awk|gawk|mawk|nawk)$/) {
    m = from
    while (m <= last) {
      if (w[m] == "") { m++; continue }
      u = unq(w[m])
      if (u == "-F" || u == "-v") { m += 2; continue }
      if (u ~ /^-[Fv]/) { m++; continue }
      if (u ~ /^-./) found("`" v "` option other than -F and -v; the others read program files, load code, write files or run commands")
      if (u ~ /[>|@]/ || u ~ /system/) found("`" v "` program or operand text with > | @ or system; the guard cannot tell a string from a redirect, a pipe, an extension load or a command")
      m++
    }
    return
  }
  if (v == "curl") {
    m = from
    while (m <= last) {
      if (w[m] == "") { m++; continue }
      u = unq(w[m])
      if (u ~ /^-[sSILfiv]+$/ || u ~ /^--(silent|show-error|head|location|fail|include|verbose|compressed)$/) { m++; continue }
      if (u == "-H" || u == "--header") { m += 2; continue }
      if (u == "-m" || u == "--max-time" || u == "--connect-timeout") {
        if (m + 1 > last || unq(w[m + 1]) !~ /^[0-9]+(\.[0-9]+)?$/) found("`curl` timeout option without a plain number")
        m += 2; continue
      }
      if (u ~ /^--(max-time|connect-timeout)=[0-9]+(\.[0-9]+)?$/) { m++; continue }
      if (u == "-X" || u == "--request") {
        if (m + 1 > last || unq(w[m + 1]) !~ /^(GET|HEAD)$/) found("`curl -X` other than GET or HEAD can change the server")
        m += 2; continue
      }
      if (u ~ /^https?:\/\/[^ ]+$/) { m++; continue }
      found("`curl` argument outside the read-only allowlist (-s -S -I -L -f -i -v, -H, -m, -X GET|HEAD, a few long forms, and an http:// or https:// URL)")
    }
    return
  }
  if (v == "sort") {
    for (m = from; m <= last; m++) {
      u = unq(w[m])
      if ((u ~ /^-[A-Za-z0-9]*o/ && u !~ /^--/) || longopt(u, "output") || longopt(u, "compress-program")) found("`sort` option that writes a file or runs a program")
    }
    return
  }
  if (v == "tree") {
    for (m = from; m <= last; m++) {
      u = unq(w[m])
      if ((u ~ /^-[A-Za-z0-9]*o/ && u !~ /^--/) || longopt(u, "output")) found("`tree -o` writes a file")
      if (u ~ /^-[A-Za-z0-9]*R/ && u !~ /^--/) found("`tree -R` writes a 00Tree.html file in each directory")
    }
    return
  }
  if (v == "uniq") {
    np = 0
    for (m = from; m <= last; m++) if (w[m] != "" && unq(w[m]) !~ /^-/) np++
    if (np > 1) found("`uniq` with two operands writes the second one")
    return
  }
  if (v == "date") {
    for (m = from; m <= last; m++) {
      u = unq(w[m])
      if ((u ~ /^-[A-Za-z]*s/ && u !~ /^--/) || longopt(u, "set")) found("`date -s` sets the clock")
    }
    return
  }
  if (v == "file") {
    for (m = from; m <= last; m++) {
      u = unq(w[m])
      if ((u ~ /^-[A-Za-z]*C/ && u !~ /^--/) || longopt(u, "compile")) found("`file -C` writes a compiled magic file")
    }
    return
  }
  if (v == "rg") {
    for (m = from; m <= last; m++) if (unq(w[m]) ~ /^--(pre|hostname-bin)/) found("`rg --pre` runs a program")
    return
  }
}

BEGIN {
  UNZIP_MSG = "`unzip` is allowed only with -l, -p, -t, -v or -Z and plain, unquoted archive names"
  SEDDYN = "`sed` script made with an expansion (a double-quoted or unquoted $); write the script in single quotes"
  SYSPATH = "^(/usr/local/bin|/usr/bin|/bin|/usr/sbin|/sbin|/opt/homebrew/bin)/[A-Za-z][A-Za-z0-9_.+-]*$"

  # READ: the only commands the orchestrator may run. Everything else is refused.
  split("ls cat head tail wc grep egrep fgrep rg find diff cmp stat file date pwd which type tree sort uniq cut jq awk gawk mawk nawk sed gsed echo printf test [ sh bash zsh dash ksh git gh unzip curl cd true false basename dirname realpath readlink du tr nl sleep uname whoami id", a, " ")
  for (k in a) READ[a[k]] = 1
  # EXECOK: what find -exec may run. READ without find, cd and [.
  for (k in READ) if (k != "find" && k != "cd" && k != "[") EXECOK[k] = 1
  # CHECKED: readers whose unquoted expansion arguments are refused (they could be options).
  split("sed gsed sort tree curl git gh uniq date file rg awk gawk mawk nawk sh bash zsh dash ksh", b, " ")
  for (k in b) CHECKED[b[k]] = 1
  split("sh bash zsh dash ksh", d, " ")
  for (k in d) SHELLS[d[k]] = 1
  split("then do else if elif while until !", e, " ")
  for (k in e) KEYW[e[k]] = 1
  split("for select case done fi esac", f, " ")
  for (k in f) SKIPW[f[k]] = 1
  split("-name -iname -path -ipath -regex -iregex -wholename -iwholename -lname -ilname -type -xtype -size -mtime -atime -ctime -mmin -amin -cmin -newer -user -group -perm -maxdepth -mindepth -samefile -inum -links -uid -gid -fstype -printf", vp, " ")
  for (k in vp) VALPRIM[vp[k]] = 1
  split("status log diff show blame rev-parse ls-files ls-tree grep describe shortlog cat-file rev-list whatchanged help version count-objects merge-base name-rev for-each-ref show-ref check-ignore var", g, " ")
  for (k in g) GITREAD[g[k]] = 1

  c = ENVIRON["CMD"]
  gsub(/[\001-\006]/, "?", c)
  n = length(c)
  lvl = 0; sk[0] = ""; st[0] = 0; qt[0] = ""; kind[0] = ""; pd[0] = 0; nq = 0; bodies = ""
  # st[lvl]: 0 = plain, 1 = single quotes, 2 = double quotes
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
    # plain. An escaped ; becomes the bare find marker "\"; any other escape becomes "\~", plus the
    # character when it is a letter, digit, _ . / or -, so unq can read \-delete as -delete.
    if (ch == "\\") {
      if (nx == ";") sk[lvl] = sk[lvl] "\\"
      else if (nx ~ /[-A-Za-z0-9_.\/]/) sk[lvl] = sk[lvl] "\\~" nx
      else sk[lvl] = sk[lvl] "\\~"
      i++; continue
    }
    # Syntax the quote scanner does not model is refused, because the shell and the scanner would
    # disagree about where a quote opens or closes: a # that starts a word (a comment), a $ followed
    # by a single quote (an ANSI-C string) and << (a here-document).
    if (ch == "#" && (i == 1 || substr(c, i - 1, 1) ~ /[ \t\n;&|(){}<>`)]/)) found("a # comment; the guard does not read comments, so none is accepted")
    if (ch == "$" && nx == "\047") found("a $ followed by a single quote (ANSI-C quoting); the guard does not read it")
    if (ch == "<" && nx == "<") found("a here-document or here-string (<<); the guard does not read heredoc bodies")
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
    sk[lvl] = sk[lvl] ch
  }
  # A quote or substitution still open at the end of the input means the scanner and the shell
  # disagree about the text, so it is refused.
  if (st[0] != 0 || lvl > 0) found("an unterminated quote or substitution")
  sk0 = sk[0] "\n" bodies

  # MUTX: the word mutation in any letter case, in quoted text or outside it, anywhere in the command.
  # It blocks gh api graphql, the one place where query text could change the server.
  MUTX = 0
  for (k = 1; k <= nq; k++) if (tolower(QT[k]) ~ /mutation/) MUTX = 1
  if (tolower(unq(sk0)) ~ /mutation/) MUTX = 1

  # --- redirects ---
  # Only fd copies (2>&1, >&2, >&-) and writes to /dev/null, /dev/stderr, /dev/stdout and
  # /dev/tty are removed, and only when the match ends at a word boundary.
  r = sk0
  r = strip_redir(r, "[0-9]*>&([0-9]+-?|-)")
  r = strip_redir(r, "(&|[0-9]*)>>?\\|?[ \t]*/dev/(null|stderr|stdout|tty)")
  if (index(r, ">") > 0) found("an output redirect (> or >>) writes a file")

  # --- simple commands ---
  # A standalone find {} placeholder is one word, not a brace group: keep it whole so the find -exec
  # command reads in full. A {} inside a word is not a placeholder and falls through to the separators.
  # r already has the harmless redirects (2>&1, >/dev/null) removed, so they are not read as & or > words.
  s = fname_rewrite(r)
  gsub(/&&|\|\|/, "\n", s)
  gsub(/[;|&(){}]/, "\n", s)
  nseg = split(s, seg, "\n")

  for (si = 1; si <= nseg; si++) {
    nw = split(seg[si], w, /[ \t]+/)
    j = 1
    while (j <= nw && w[j] == "") j++
    # skip variable assignments and the keywords that introduce a command
    while (j <= nw) {
      if (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
        nm = w[j]
        sub(/=.*/, "", nm)
        if (nm ~ /^(PATH|IFS|ENV|BASH_ENV|SHELLOPTS|PS4|PROMPT_COMMAND|LD_[A-Z_]+|DYLD_[A-Z_]+|GIT_[A-Z_]+|GH_[A-Z_]+|GITHUB_[A-Z_]+)$/) found("an assignment to " nm " can change what runs")
        j++; continue
      }
      if (w[j] in KEYW) { j++; continue }
      break
    }
    if (j > nw) continue
    if (w[j] in SKIPW) continue
    if (w[j] == "command" && (w[j+1] == "-v" || w[j+1] == "-V")) continue
    v = cmdword(w[j])
    if (v == "") {
      shown = w[j]
      gsub(/[\001-\006]/, "", shown)
      found("`" shown "` is not a plain command word (quoted, escaped, expanded, or a path outside the system directories); the orchestrator runs only listed read-only commands")
    }
    if (!(v in READ)) found("`" v "` is not on the orchestrator read-only command list; delegate it")
    check_reader(v, j + 1, nw)
  }
}
' 2>/dev/null)"
AWK_RC=$?

# awk could not run the program: the check is incomplete, so it produces nothing.
[ "$AWK_RC" -eq 0 ] || skip "awk failed while reading the command"

if [ -n "$REASON" ]; then
  deny "$REASON"
fi

exit 0
