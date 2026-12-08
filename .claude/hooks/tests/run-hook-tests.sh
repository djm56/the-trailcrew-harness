#!/bin/sh
#
# run-hook-tests.sh
#
# Feeds sample hook JSON to orchestrator-guard.sh and qa-guard.sh and checks each
# result: ALLOW (exit 0, nothing on stdout) or DENY (exit 2, a permissionDecision "deny" on stdout).
#
# Run from anywhere:   sh .claude/hooks/tests/run-hook-tests.sh
# Needs jq (the hooks need it too). Uses throwaway folders from mktemp, so it never touches
# this repo's own mission folders. The qa.conf it needs is written into a temp project root
# and CLAUDE_PROJECT_DIR points there, so no real .claude/qa.conf is created or read.
#
# The "missing tool" cases run the hook with a PATH that holds symlinks to every tool the hook
# needs except the one under test. Each such PATH has a control first: the tool under test must be
# absent from it and the tools kept must be present, so the case cannot pass on an empty PATH.
#
# ORCH_GUARD=<path> runs the orchestrator cases against that file instead of the real guard. It is
# how a mutated copy of the guard is tested: the cases that refuse the deleted rule must flip.
#
# Orchestrator Bash cases come in pairs: DENY cases for a refusal rule, and ALLOW cases for the same
# parse shapes with a listed reader, so a parser bug cannot hide behind a blanket refusal.

HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="${ORCH_GUARD:-$HOOKS/orchestrator-guard.sh}"
QAGUARD="$HOOKS/qa-guard.sh"
SH="$(command -v sh)"

command -v jq >/dev/null 2>&1 || { echo "jq is required to run these tests"; exit 1; }

PASS=0
FAIL=0
# RUN_PATH: when non-empty, the hook under test runs with this PATH. Empty means the real PATH.
RUN_PATH=""

# run <hook> <json> -> sets OUT, RC and RESULT (ALLOW | DENY | ERROR)
run() {
  OUT="$(printf '%s' "$2" | PATH="${RUN_PATH:-$PATH}" "$SH" "$1" 2>/dev/null)"
  RC=$?
  if [ -z "$OUT" ] && [ "$RC" -eq 0 ]; then
    RESULT=ALLOW
  elif printf '%s' "$OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    RESULT=DENY
  else
    RESULT=ERROR
  fi
}

# expect <ALLOW|DENY> <label> <hook> <json>
# A DENY must come with exit 2 and a deny object; an ALLOW must come with exit 0 and no output.
expect() {
  run "$3" "$4"
  want_rc=0
  [ "$1" = DENY ] && want_rc=2
  if [ "$RESULT" = "$1" ] && [ "$RC" -eq "$want_rc" ]; then
    PASS=$((PASS + 1))
    printf 'ok    %-5s %s\n' "$1" "$2"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL  want %s rc=%s got %s rc=%s: %s\n' "$1" "$want_rc" "$RESULT" "$RC" "$2"
    [ -n "$OUT" ] && printf '      %s\n' "$OUT"
  fi
  if [ "$RESULT" = DENY ] && [ -n "$VERBOSE" ]; then
    printf '      reason: %s\n' "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason')"
  fi
}

# tools_path <dir> <tool>...: make <dir> hold a symlink to each named tool that exists here.
tools_path() {
  d="$1"
  shift
  mkdir -p "$d"
  for t in "$@"; do
    p="$(command -v "$t")" && ln -s "$p" "$d/$t"
  done
  return 0
}

# has_tool <dir> <tool>: succeeds when <tool> resolves with PATH set to <dir> alone.
has_tool() {
  "$SH" -c 'PATH="$1"; command -v "$2" >/dev/null 2>&1' _ "$1" "$2"
}

# control <label> <dir> <absent-tool> <present-tool>...: the stripped PATH must hide the tool under
# test and keep every tool the hook still needs. Counts as one check.
control() {
  label="$1"
  dir="$2"
  absent="$3"
  shift 3
  if has_tool "$dir" "$absent"; then
    FAIL=$((FAIL + 1))
    printf 'FAIL  control %s: %s is still on the stripped PATH\n' "$label" "$absent"
    return 0
  fi
  for t in "$@"; do
    if ! has_tool "$dir" "$t"; then
      FAIL=$((FAIL + 1))
      printf 'FAIL  control %s: %s missing from the stripped PATH\n' "$label" "$t"
      return 0
    fi
  done
  PASS=$((PASS + 1))
  printf 'ok    control %s: %s absent, %s present\n' "$label" "$absent" "$*"
}

# JSON builders. jq does the quoting so commands can hold any characters.
bash_main() { jq -n -c --arg c "$1" '{hook_event_name:"PreToolUse", tool_name:"Bash", tool_input:{command:$c}}'; }
bash_sub()  { jq -n -c --arg c "$1" '{hook_event_name:"PreToolUse", tool_name:"Bash", agent_id:"a1", agent_type:"junior-developer", tool_input:{command:$c}}'; }
tool_main() { jq -n -c --arg t "$1" --arg p "$2" '{hook_event_name:"PreToolUse", tool_name:$t, tool_input:{file_path:$p, content:"x"}}'; }
tool_as()   { jq -n -c --arg t "$1" --arg p "$2" --arg a "$3" '{hook_event_name:"PreToolUse", tool_name:$t, agent_id:"a1", agent_type:$a, tool_input:{file_path:$p, content:"x"}}'; }
# nav_as <agent_type> <url>: a browser navigation from the named agent (agent_id set, as for a subagent).
nav_as()    { jq -n -c --arg a "$1" --arg u "$2" '{hook_event_name:"PreToolUse", tool_name:"mcp__playwright__browser_navigate", agent_id:"a1", agent_type:$a, tool_input:{url:$u}}'; }

echo "== orchestrator-guard.sh: file tools"
expect DENY  "main session Edit"                       "$GUARD" "$(tool_main Edit /p/src/app.js)"
expect DENY  "main session Write"                      "$GUARD" "$(tool_main Write /p/README.md)"
expect DENY  "main session MultiEdit"                  "$GUARD" "$(tool_main MultiEdit /p/a.js)"
expect DENY  "main session NotebookEdit"               "$GUARD" "$(jq -n -c '{tool_name:"NotebookEdit", tool_input:{notebook_path:"/p/n.ipynb"}}')"
expect DENY  "agent_type orchestrator, no agent_id"    "$GUARD" "$(jq -n -c '{tool_name:"Write", agent_type:"orchestrator", tool_input:{file_path:"/p/x"}}')"
expect DENY  "no agent_type, no agent_id (Write)"      "$GUARD" "$(jq -n -c '{tool_name:"Write", tool_input:{file_path:"/p/x"}}')"
expect ALLOW "subagent (junior-developer) Edit"        "$GUARD" "$(tool_as Edit /p/src/app.js junior-developer)"
expect ALLOW "subagent (doc-writer) Write"             "$GUARD" "$(tool_as Write /p/README.md doc-writer)"
expect ALLOW "main thread started with --agent junior-developer" "$GUARD" "$(jq -n -c '{tool_name:"Edit", agent_type:"junior-developer", tool_input:{file_path:"/p/x"}}')"
expect ALLOW "plan-mode plan file"                     "$GUARD" "$(tool_main Write "$HOME/.claude/plans/plan.md")"
expect DENY  "plan path with .. escape"                "$GUARD" "$(tool_main Write "$HOME/.claude/plans/../settings.json")"
expect ALLOW "main session Read (not a write tool)"    "$GUARD" "$(jq -n -c '{tool_name:"Read", tool_input:{file_path:"/p/x"}}')"

echo "== orchestrator-guard.sh: Bash, read-only (allowed)"
for c in \
  'git status' 'git log --oneline -5' 'git diff HEAD~1 -- README.md' 'git show HEAD' 'git -C /p blame x.sh' \
  'git branch' 'git branch -a' 'git remote -v' 'git config --get user.name' \
  'ls -la .claude' 'cat README.md | head -20' 'grep -rn "cp|mv" .claude' "grep -E 'a > b' f" \
  'wc -l a.md 2>/dev/null' 'find . -name "*.md" 2>&1 | sort' 'find . -name x -exec grep -l foo {} +' \
  'sh -n .claude/hooks/x.sh' 'jq . f.json' 'command -v rm' 'which tee' "awk '{print \$1}' f" \
  'echo "rm -rf /"' 'curl -sS http://localhost:8787/healthz' 'diff a b >/dev/null' \
  'test -f a && echo yes || echo no' 'for f in *.md; do wc -l "$f"; done' 'git log --grep="cp" --oneline' \
  'unzip -l a.zip' 'unzip -p a.zip README.md' 'unzip -t a.zip' 'unzip -v a.zip' 'unzip -Z a.zip' \
  'find . -name "*.zip" -exec unzip -l {} \;' 'find . -name x.zip -exec unzip -t {} +' \
  'grep -rn foo .claude' 'find . -name "*.md"' 'curl -sI http://localhost:8080/'
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: parse shapes with a listed reader (allowed; pairs for the refusals below)"
for c in \
  'ls | grep foo' '/bin/ls -la' 'X=1 ls' 'echo "x $(date) y"' 'echo ${HOME}' 'cat x 2>&1 | head' \
  'find . -type f ! -name x' 'find . \( -name a -o -name b \) -print' \
  'find . -name x -exec grep -l foo {} \;' "find . -exec grep foo {} ';'" 'find "$D" -name x' 'find . -name "$p"' \
  'if [ -f a ]; then echo y; else echo n; fi' 'test -d a || echo no' 'echo a | tr a b' 'cd /p && ls' \
  'wc -l < a.md' 'type ls' 'for f in *.sh; do sh -n a.sh; done' 'sh -n a.sh && echo ok' \
  'git -C /p log -1' 'git grep -n foo' 'git tag -l' 'git log --oneline --decorate' \
  'git diff --output-indicator-new=+' 'sed -n "1,5p" f' \
  'sort -n f' 'sort -k2,2 -r f' 'ls | uniq -c' 'uniq -c f' 'date +%Y' 'date -u' 'file x' 'tree -L 2' 'rg -n foo' \
  'curl -sS -H "Accept: x" http://localhost:8787/' 'curl --max-time 5 http://x' 'curl --head http://x' \
  'curl -sS -X GET -m 5 http://x' 'curl -sS -X HEAD http://x' 'curl --max-time=5 http://x' 'curl -sSL --fail http://x'
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: Bash, writes (refused)"
for c in \
  'echo hi > a.txt' 'echo hi >> a.txt' 'cat x 2>&1 > out.log' 'cat a | tee b' 'rm -rf build' 'mv a b' \
  'cp a b' 'mkdir x' 'mkdir -p x' 'touch new.md' 'ln -s a b' 'chmod +x a.sh' "sed -i '' 's/a/b/' f" 'sed -i.bak s/a/b/ f' \
  'sed --in-place s/a/b/ f' "perl -pi -e 's/a/b/' f" 'find . -name "*.tmp" -delete' 'find . -exec rm {} \;' \
  'curl -o out.html http://x' 'curl -sSLo out http://x' 'wget http://x' 'bash -c "echo hi"' "python3 -c 'open(\"f\",\"w\")'" \
  'node -e "1"' 'python3 - <<EOF' 'eval "$X"' 'npm install' 'make build' 'docker run x' \
  'git add .' 'git commit -m x' 'git push' 'git checkout -- a' 'git reset --hard' 'git stash' 'git branch new-thing' \
  'git branch -D old' 'ls && rm a' 'echo $(rm a)' 'echo "$(rm a)"' 'echo `touch a`' 'sudo rm a' 'xargs rm < list' \
  'cd /tmp; /bin/rm a' 'X=1 rm a' "awk '{print > \"out\"}' f" "awk 'BEGIN{system(\"rm a\")}'" 'tar -xzf a.tgz' \
  'dd if=/dev/zero of=f' 'truncate -s 0 f' 'echo a >| f' 'cat a &> out' \
  'unzip -o a.zip' 'unzip a.zip' 'unzip "-o" a.zip' 'unzip -p a.zip -d out' 'unzip -lo a.zip' \
  'OPT=-o; unzip $OPT a.zip' 'unzip -l \-o a.zip' 'xargs -n 1 rm < l' 'find . -exec rm {} \; -print' \
  'find . -exec sudo rm {} \;' 'find . -exec env rm {} \;'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: unzip reached through find and xargs (refused)"
for c in \
  'find . -name "*.zip" -exec unzip -o {} \;' \
  'find . -execdir unzip x.zip \;' \
  'find . -name x -ok unzip -o {} \;' \
  'find . -name x -okdir unzip x.zip \;' \
  'find . -name "*.zip" -exec unzip -l {} -o \;' \
  'find . -exec unzip -l \-o {} \;' \
  'find . -exec xargs unzip -o {} \;' \
  'xargs -n 1 unzip < l' \
  'xargs -n 1 unzip -l < l' \
  'xargs -I {} unzip -o {} < l'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

# xargs is not a listed reader, so any xargs in command position is refused, whatever its options or
# its command: the guard does not parse xargs. The cases below carry no "<", write word or redirect,
# so the list alone refuses them. If xargs is added to the READ list, each of them flips to ALLOW.
echo "== orchestrator-guard.sh: xargs refused by the allowlist alone (pipe-fed)"
for c in \
  "printf 'a.zip\\n' | xargs unzip -l" \
  'ls *.zip | xargs -n 1 unzip -l' \
  'ls | xargs -I {} cat {}' \
  'ls | xargs wc -l' \
  'ls | xargs --eof=X grep -l foo' \
  'xargs -n 1 grep -l foo' \
  'xargs -0 grep -l foo'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: the step 2d probes (refused)"
for c in \
  'xargs -I{} -n 1 rm {}' \
  'xargs --replace={} -r rm {}' \
  'xargs -I{} unzip -l {}' \
  "xargs '-n' 1 rm" \
  'xargs \-n 1 rm' \
  "'rm' a" \
  '"rm" a' \
  'r\m a' \
  '\rm -rf build' \
  'sudo -u root rm a' \
  'find . \-delete' \
  'find . \-exec rm {} \;' \
  'find . -exec unzip -l FNAME + -d / \;'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: xargs option clusters and long options (refused as xargs)"
for c in \
  'xargs -0n 1 unzip < l' \
  'xargs -0n 1 rm' \
  'xargs -tn 1 rm' \
  'xargs -rP 4 rm' \
  'xargs --max-args 1 rm' \
  'xargs --max-args=1 rm' \
  'xargs --max-procs 4 rm' \
  'xargs --max-procs=4 rm' \
  'xargs --arg-file f rm' \
  'xargs --delimiter x rm' \
  'xargs --delimiter=x rm' \
  'xargs --max-lines 1 rm' \
  'xargs --max-lines rm a' \
  'xargs --replace X rm' \
  'xargs --replace rm a' \
  'xargs --replace=X rm' \
  'xargs --eof X rm' \
  'xargs --eof rm a' \
  'xargs --eof=X rm' \
  'xargs --bogus-option rm' \
  'xargs -v rm' \
  'xargs - rm' \
  'xargs -n 1 -- rm a'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: {} placeholder only when it stands alone (refused)"
for c in \
  'A={} rm a' \
  'X=a{} rm a'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
# Pair: the same shapes with a listed reader run it, so the refusals above come from rm, not from the {}.
expect ALLOW "A={} ls (same shape, listed reader)" "$GUARD" "$(bash_main 'A={} ls')"
expect ALLOW "X=a{} ls (same shape, listed reader)" "$GUARD" "$(bash_main 'X=a{} ls')"

echo "== orchestrator-guard.sh: find -exec unzip terminators"
for c in \
  'find . -exec unzip -l {} \; | head' \
  'find . -exec unzip -l {} \; 2>/dev/null' \
  'find . -exec unzip -l {} \; -print' \
  'find . -exec unzip -l {} +'
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done
for c in \
  'find . -exec unzip -l {} \; > out' \
  'find . -exec unzip -l x \  -d / \;' \
  'find . -exec unzip -l x + -d / \;' \
  'find . -exec unzip -l _ -d / \;'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: command word must be plain and listed (refused). Pair: ls . below"
for c in \
  "'ls' ." '"ls" .' 'l\s .' '\ls .' '/tmp/ls' './ls' '$X .' '$(echo ls) .' '`echo ls` .' '${X} .' 'l[s] .' \
  'rm a' 'env ls' 'nice ls' 'nohup ls' 'timeout 5 ls' 'time ls' 'exec ls' 'command ls' 'builtin echo hi' \
  'xargs ls' 'sudo ls' 'python3 x.py' 'perl -c x.pl' 'make' \
  'PATH=/tmp ls' 'GIT_EXTERNAL_DIFF=x git diff' 'LD_PRELOAD=x ls'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
expect ALLOW "ls . (the plain form of the quoted, escaped and expanded cases above)" "$GUARD" "$(bash_main 'ls .')"
expect ALLOW "MYVAR=1 ls (assignment to an ordinary name)" "$GUARD" "$(bash_main 'MYVAR=1 ls')"

echo "== orchestrator-guard.sh: substitutions are judged wherever they sit (refused)"
for c in \
  'echo "x $(rm a) y"' 'echo "$(touch a)"' 'echo "`touch a`"' 'ls ${X:-$(rm a)}' 'ls $(rm a)' 'echo "$(echo "$(rm a)")"' \
  'ls; (rm a)' '{ rm a; }' 'ls & rm a' '! rm a' 'if rm a; then ls; fi' 'while rm a; do ls; done' 'for f in a; do rm $f; done' \
  'cat <<EOF
rm a
EOF'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: find primaries and -exec commands (refused)"
for c in \
  "find . '-delete'" 'find . "-delete"' "find . '-exec' rm {} \\;" 'find . -exec "grep" foo {} \;' 'find . -exec g\rep foo {} \;' \
  'find . -exec grep -l foo "{}" + -delete' 'find . -exec grep foo {} \; -delete' "find . -exec grep foo {} ';' -delete" \
  'find . -exec grep foo {} -delete \;' 'find . -exec grep foo {}' 'find . -exec sh -c x {} \;' 'find . -exec {} \;' \
  'find . -exec find . -delete \;' 'X=-delete; find . $X' 'find $D -name x' 'find . -fprint out' 'find . -fprintf o x' 'find . -fls o'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
# A real \005 in the input must not stand in for {}. The guard replaces it with ? before reading.
FORGED="find . -exec unzip -l $(printf '\005') + -d / \\;"
expect DENY "find -exec unzip with a literal control character in place of {} and a + after it" "$GUARD" "$(bash_main "$FORGED")"
# Pair: the real placeholder with the same + ends the unzip arguments and is allowed.
expect ALLOW "find -exec unzip -l {} + (real placeholder)" "$GUARD" "$(bash_main 'find . -exec unzip -l {} +')"
expect ALLOW "find -exec grep with a quoted ; terminator, then a read-only primary" "$GUARD" "$(bash_main "find . -exec grep foo {} ';' -print")"

echo "== orchestrator-guard.sh: sed scripts (refused). Pairs: sed -n 1,5p, s/a/b/, /word/p, \$p, -e p -e q are allowed above and below"
for c in \
  "sed -n 'w out' f" "sed 's/a/b/w out' f" "sed -n '/x/w out' f" "sed 's/a/b/e' f" "sed -n 'W out' f" "sed -e 'w o' f" \
  "sed --expression='w o' f" 'sed -f s.sed f' 'sed -n "$X" f' 'sed "$(echo p)" f' "sed -n 's/a\\/b/c/p' f" 'sed -i s/a/b/ f' \
  "sed -n 'p;w out' f" "sed -n '1,3p' -i f" 'sed -n "$p" f' 'sed -n $p f'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
for c in \
  "sed -n '1,5p' f" "sed 's/a/b/' f" "sed -n '/word/p' f" "sed -n '\$p' f" "sed -e p -e q f" "sed -En 's/(a)/b/gp' f" \
  "sed -n '/word/{p;q}' f" "sed 's/word/x/g;s/e/y/' f"
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: awk programs and options (refused). Pairs below"
for c in \
  "awk '{print | \"sh\"}' f" "awk '{printf \"%s\", \$1 | \"sh\"}' f" 'awk -f p.awk f' "awk -i inplace '{print}' f" "awk '{print \$1 > \"o\"}' f"
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
for c in "awk '{print \$1}' f | sort" "awk -F: '{print \$1}' f" "awk -v n=1 'NR==n' f"
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: other readers that can write through an option (refused)"
for c in \
  'sort -o out f' 'sort -ro out f' 'sort --output=out f' 'sort --out=out f' 'sort --compress-program=sh f' 'X=-o; sort $X out' \
  'tree -o out' 'tree --output out' 'uniq a b' 'date -s 12:00' 'date --set=x' 'file -C' 'rg --pre sh foo' 'rg --pre-glob x foo' \
  'curl -D h http://x' 'curl -c j http://x' 'curl -K cfg' "curl -w '%output{f}x' http://x" 'curl --dump-header=h http://x' \
  'curl --dump h http://x' 'curl --cookie-jar j http://x' 'curl --output o http://x' \
  'git -c core.pager=x log' 'git --exec-path=/x log' 'git log --output=f' 'git diff --out=f' 'git grep -Ofoo x' 'git tag -d x' \
  'git config --unset a' 'git status $X' 'git tag -l -d x' 'git config --get a --add b' \
  "sort '-o' out f" 'curl "-o" o http://x' "git '-c' core.pager=x log" \
  'sh x.sh' "sh -n -c 'rm a'" 'sh -n +n x.sh' 'bash -c ok' 'sh' 'sh -c "rm a"' 'bash x.sh -n'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

# dn / al <label> <command>: one orchestrator Bash case, for commands that hold newlines or quotes
# that do not sit well in a for-list. NL is a newline.
NL='
'
dn() { expect DENY  "$1" "$GUARD" "$(bash_main "$2")"; }
al() { expect ALLOW "$1" "$GUARD" "$(bash_main "$2")"; }

# Each case below is the only one that depends on its rule: a mutant that deletes that one rule must
# flip it. Where two rules would refuse the same text, the case is shaped so the other one does not.
echo "== orchestrator-guard.sh: syntax the quote scanner does not model (refused). Pairs below"
dn "# comment holding an apostrophe, then a write"                          "ls # it's${NL}touch a"
dn "# comment holding a quote, then a write, then a closing quote comment"  "ls # '${NL}touch a${NL}# '"
dn "\$'...' string with an escaped quote hides a write (the 2f trace)"      "echo \$'\\'' ; touch a ; echo \$'\\''"
dn "\$'...' string with an escaped quote, then a write, then an escaped quote (only the \$' rule refuses it)" "echo \$'\\'' ; touch a ; echo \\'"
dn "heredoc body with a quote, then a write, then a closing quote"          "cat <<E${NL}'${NL}E${NL}touch a${NL}'"
dn "heredoc body with a quote, then a write (the 2f trace)"                 "cat <<EOF${NL}'${NL}EOF${NL}touch a"
dn "here-string"                                                            "cat <<< x"
dn "unterminated single quote"                                              "ls 'x"
dn "unterminated double quote"                                              'ls "x'
dn "unterminated substitution"                                              'echo $(ls'
dn "# after a semicolon"                                                    "ls;# x"
al "# inside a word is not a comment"                                       'echo a#b'
al "\$# is an expansion, not a comment"                                     'echo $#'
al "a \$ before the closing single quote is not \$'"                        "grep 'a\$' f"
al "<< inside double quotes is text"                                        'echo "a<<b"'
al "apostrophe inside double quotes"                                        'echo "it'"'"'s"'
al "balanced single and double quotes"                                      "echo 'a' \"b\" c"

echo "== orchestrator-guard.sh: git subcommands with a listing form (pairs)"
for c in \
  'git remote' 'git remote -v' 'git stash list' 'git stash show' 'git worktree list' 'git reflog' 'git reflog show' \
  'git notes' 'git notes list' 'git notes show' 'git branch --list' 'git config --list' 'git tag -l' 'git -C /tmp/x log --oneline' \
  'git status' 'git diff --stat' 'git log --oneline -5'
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done
for c in \
  'git remote -v add x http://u' 'git remote -v remove x' 'git remote -v set-url x u' 'git remote -v rename a b' \
  'git remote add x u' 'git remote show origin' 'git remote get-url origin' 'git remote -v -v' \
  'git stash push' 'git stash drop' 'git stash pop' 'git worktree add ../x' 'git worktree remove x' \
  'git reflog expire --all' 'git reflog delete x' 'git notes add -m x' 'git notes remove' \
  'git branch -m a b' 'git branch new-thing' 'git tag newtag' 'git config user.name x' 'git config --global user.name x'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: redirects end at a word boundary. Pairs below"
for c in \
  'echo hi >&2.md' 'ls >&1x' 'ls >/dev/nullx' 'ls >&-x' 'ls 2>&1>out' 'ls >/dev/null/x' 'ls >&2x-' 'ls &>/dev/nullx'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
for c in \
  'ls 2>&1' 'ls 2>/dev/null' 'ls >/dev/null' 'ls >&2' 'ls >&-' 'ls 2>&1|head' 'ls 2>&1; ls' 'ls &>/dev/null' \
  'ls >>/dev/null' 'ls 2>/dev/stderr' 'ls >&2 | head' 'ls 2>&1 >/dev/null'
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: awk is read-only only without >, |, @, system and options other than -F, -v"
for c in \
  "awk 'BEGIN{print \"a;b\" > \"f\"}'" \
  "awk 'BEGIN{print \"}\" | \"sh\"}'" \
  "awk 'BEGIN{print \"x\" |& \"sh\"}'" \
  "awk 'BEGIN{system(\"touch a\")}'" \
  "awk '@load \"x\"'" \
  'awk -o f 1' 'awk --pretty-print 1' 'awk -p 1' 'awk --profile=x 1' 'awk -d 1' 'awk --dump-variables 1' 'awk -l x 1' \
  'awk -e 1' 'awk --source 1' 'awk -E p.awk f' 'awk -i inplace 1' 'awk -- 1' 'gawk -o f 1' 'mawk -W exec x' \
  "awk '(\$1>5)' f"
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
for c in \
  "awk -F'|' '{print \$1}' f" "awk -F '|' '{print \$1}' f" "awk -v 'x=a|b' 'NR==1' f" "awk -vn=1 'NR==n' f" \
  "awk '{print \$1}' f" "awk 'NR==2' f | sort"
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

# 'sh -n "$f"' is a DENY case: a quoted expansion in a checked reader could expand to an option
# (-c, -o), and the guard cannot read what it holds.
echo "== orchestrator-guard.sh: an expansion in an argument of a checked reader (refused, quoted or not). Pairs below"
for c in \
  'sort "$(echo -o)" out f' 'X=--output=f; git log "$X"' 'curl "$(echo -o)" out http://x' 'git "$(echo -c)" core.pager=x log' \
  'date "$(echo -s)" x' 'tree "$(echo -o)" out' 'rg "$(echo --pre)" sh x' 'sh -n "$f"' 'sort "$f"' 'git log "$X"' \
  'sort $(echo -o) out f' 'git log `echo --output=f`' 'date ${S} x' 'git -C "$D" log' 'file "$(echo -C)"' 'uniq "$(echo a)" b' \
  'sort "`echo -o`" out'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
for c in 'sort f' 'git log --oneline' 'wc -l "$f"' 'grep -n foo "$f"' 'echo "$X"' 'cat "$(pwd)/x"' 'ls "$D"'
do
  expect ALLOW "$c" "$GUARD" "$(bash_main "$c")"
done

echo "== orchestrator-guard.sh: tree -R and the curl allowlist"
for c in \
  'tree -R -L 1' 'tree -R -H .' 'tree -L 2 -RH x' \
  'curl -X POST http://x' 'curl -XPOST http://x' 'curl -sS -X DELETE http://x' 'curl -X http://x' \
  'curl -d http://x http://y' 'curl -T http://x http://y' 'curl -o http://x http://y' 'curl --data http://x http://y' \
  'curl --ssl-sessions http://x http://y' 'curl --ssl-sessions f http://x' 'curl -sS file:///etc/hosts' 'curl -sS localhost:8787/x' \
  'curl -m abc http://x' 'curl -m http://x' 'curl --max-time=abc http://x' 'curl -sS -K cfg http://x'
do
  expect DENY "$c" "$GUARD" "$(bash_main "$c")"
done
expect ALLOW "tree -L 2 -a (no -R)" "$GUARD" "$(bash_main 'tree -L 2 -a')"

echo "== orchestrator-guard.sh: archive names beginning with an underscore"
expect ALLOW "unzip -l _x.zip (plain archive name)"  "$GUARD" "$(bash_main 'unzip -l _x.zip')"

echo "== orchestrator-guard.sh: Bash from a subagent (allowed)"
expect ALLOW "junior-developer: echo > file"  "$GUARD" "$(bash_sub 'echo hi > a.txt')"
expect ALLOW "junior-developer: git commit"   "$GUARD" "$(bash_sub 'git commit -m x')"

echo "== orchestrator-guard.sh: incomplete check produces nothing"
expect ALLOW "empty input"            "$GUARD" ""
expect ALLOW "input is not JSON"      "$GUARD" "not json {"
expect ALLOW "JSON but not an object" "$GUARD" '"just a string"'
expect ALLOW "Bash with no command"   "$GUARD" '{"tool_name":"Bash","tool_input":{}}'

NOJQ="$(mktemp -d)"
tools_path "$NOJQ" sh cat awk sed grep dirname basename
NOAWK="$(mktemp -d)"
tools_path "$NOAWK" sh cat jq sed grep dirname basename
control "no-jq" "$NOJQ" jq sh cat grep
control "no-awk" "$NOAWK" awk sh cat jq

RUN_PATH="$NOJQ"
expect ALLOW "no jq on PATH (orchestrator Write)" "$GUARD" "$(tool_main Write /p/x)"
RUN_PATH="$NOAWK"
expect ALLOW "no awk on PATH: Bash rm -rf build (awk check skipped, documented fail-open)" "$GUARD" "$(bash_main 'rm -rf build')"
RUN_PATH=""

# awk present but failing: the check is incomplete, so nothing is refused. The stand-in awk prints a
# refusal-looking line and exits 2, so a guard that ignored awk's exit status would deny. The control
# first shows the stand-in exits non-zero and is what the stripped PATH resolves, and a twin PATH with
# the real awk refuses the same command.
FAILAWK="$(mktemp -d)"
tools_path "$FAILAWK" sh cat jq sed grep dirname basename
printf '#!/bin/sh\nprintf "a refusal-looking line\\n"\nexit 2\n' > "$FAILAWK/awk"
chmod +x "$FAILAWK/awk"
REALAWK="$(mktemp -d)"
tools_path "$REALAWK" sh cat jq sed grep dirname basename awk
"$FAILAWK/awk" >/dev/null 2>&1
STANDIN_RC=$?
if [ "$STANDIN_RC" -ne 0 ] && has_tool "$FAILAWK" awk; then
  PASS=$((PASS + 1)); echo "ok    control awk-fails: the stand-in awk exits $STANDIN_RC and resolves on its PATH"
else
  FAIL=$((FAIL + 1)); echo "FAIL  control awk-fails: stand-in awk rc=$STANDIN_RC"
fi
RUN_PATH="$REALAWK"
expect DENY  "real awk on the twin PATH: Bash rm -rf build is refused (positive control)" "$GUARD" "$(bash_main 'rm -rf build')"
RUN_PATH="$FAILAWK"
expect ALLOW "awk exits non-zero: Bash rm -rf build (check incomplete, documented fail-open)" "$GUARD" "$(bash_main 'rm -rf build')"
RUN_PATH=""

# ---------------------------------------------------------------------------------------
echo "== qa-guard.sh"
# A throwaway project root with its own qa.conf. CLAUDE_PROJECT_DIR points the guard at it.
QAROOT="$(mktemp -d)"
mkdir -p "$QAROOT/.claude"
printf 'QA_ALLOWED_ORIGINS=http://localhost:8080\n' > "$QAROOT/.claude/qa.conf"
export CLAUDE_PROJECT_DIR="$QAROOT"

expect ALLOW "junior-developer Write (qa-guard silent)"       "$QAGUARD" "$(tool_as Write "$QAROOT/src/app.js" junior-developer)"
expect ALLOW "junior-developer navigates off-list (not judged)" "$QAGUARD" "$(nav_as junior-developer https://example.com)"
expect DENY  "qa-verifier navigates to non-allowlisted https://example.com" "$QAGUARD" "$(nav_as qa-verifier https://example.com)"
expect ALLOW "qa-verifier navigates to allowlisted http://localhost:8080/"  "$QAGUARD" "$(nav_as qa-verifier http://localhost:8080/)"
expect DENY  "qa-verifier navigates to localhost on an unlisted port"       "$QAGUARD" "$(nav_as qa-verifier http://localhost:9090/)"
expect ALLOW "qa-verifier Write inside its mission qa folder" "$QAGUARD" "$(tool_as Write "$QAROOT/.claude/missions/2026-12-04-x/qa/shot.png" qa-verifier)"
expect DENY  "qa-verifier Write to a project source file"     "$QAGUARD" "$(tool_as Write "$QAROOT/src/app.js" qa-verifier)"

echo "== qa-guard.sh: the pre-filter names the agent_type key"
expect ALLOW "doc-writer Write to .claude/agents/qa-verifier.md (names the file, not the caller)" "$QAGUARD" "$(tool_as Write "$QAROOT/.claude/agents/qa-verifier.md" doc-writer)"
expect ALLOW "doc-writer Write whose content holds the agent_type text" "$QAGUARD" \
  "$(jq -n -c --arg p "$QAROOT/.claude/agents/qa-verifier.md" '{tool_name:"Write", agent_id:"a1", agent_type:"doc-writer", tool_input:{file_path:$p, content:"\"agent_type\": \"qa-verifier\""}}')"
expect ALLOW "payload naming qa-verifier with no agent_type key" "$QAGUARD" '"qa-verifier"'
expect ALLOW "empty stdin"                                    "$QAGUARD" ""
expect ALLOW "non-object JSON from a non-QA caller (string)"  "$QAGUARD" '"just a string"'
expect ALLOW "non-object JSON from a non-QA caller (array)"   "$QAGUARD" '[1,2]'
expect DENY  "qa-verifier payload that is not valid JSON"     "$QAGUARD" '{"agent_type":"qa-verifier", '
expect DENY  "qa-verifier payload with no tool_input object"  "$QAGUARD" '{"agent_type":"qa-verifier","tool_name":"Read"}'

echo "== qa-guard.sh: jq absent from PATH"
control "no-jq (qa-guard)" "$NOJQ" jq sh cat grep
RUN_PATH="$NOJQ"
expect ALLOW "no jq: doc-writer Write to .claude/agents/qa-verifier.md" "$QAGUARD" "$(tool_as Write "$QAROOT/.claude/agents/qa-verifier.md" doc-writer)"
expect ALLOW "no jq: junior-developer Write (qa-guard silent)"          "$QAGUARD" "$(tool_as Write "$QAROOT/src/app.js" junior-developer)"
expect ALLOW "no jq: empty stdin"                                       "$QAGUARD" ""
expect DENY  "no jq: qa-verifier navigation"                            "$QAGUARD" "$(nav_as qa-verifier https://example.com)"
OUT="$(printf '%s' "$(nav_as qa-verifier https://example.com)" | PATH="$NOJQ" "$SH" "$QAGUARD" 2>/dev/null)"
case "$OUT" in
  *"jq was not found"*) PASS=$((PASS + 1)); echo "ok    no jq: the refusal names jq as the cause" ;;
  *) FAIL=$((FAIL + 1)); echo "FAIL  no jq: refusal does not name jq: $OUT" ;;
esac
RUN_PATH=""

echo "== qa-guard.sh: grep absent from PATH"
NOGREP="$(mktemp -d)"
tools_path "$NOGREP" sh cat jq sed awk dirname basename
control "no-grep (qa-guard)" "$NOGREP" grep sh cat jq
RUN_PATH="$NOGREP"
expect ALLOW "no grep: junior-developer Write that does not name qa-verifier" "$QAGUARD" "$(tool_as Write "$QAROOT/src/app.js" junior-developer)"
expect DENY  "no grep: qa-verifier navigation"                                  "$QAGUARD" "$(nav_as qa-verifier https://example.com)"
expect DENY  "no grep: doc-writer Write naming qa-verifier cannot be anchored"  "$QAGUARD" "$(tool_as Write "$QAROOT/.claude/agents/qa-verifier.md" doc-writer)"
RUN_PATH=""

unset CLAUDE_PROJECT_DIR
rm -rf "$QAROOT" "$NOJQ" "$NOAWK" "$NOGREP" "$FAILAWK" "$REALAWK"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
