#!/usr/bin/env bash
# run-tests.sh — offline tests for harness-run.
#
# Usage:
#   tests/harness-run/run-tests.sh
#
# Needs bash, git and jq. No network and no real claude: fake-bin/claude is put first
# on PATH, so the runs never reach the real CLI. Each case works in its own folder
# under a mktemp directory, removed on exit. The existing hook tests are not run here;
# run .claude/hooks/tests/run-hook-tests.sh separately.
#
# Exit status: 0 when every case passes, 1 when any case fails.
set -u

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../.." && pwd)"
HR="$REPO_ROOT/harness-run"
FAKE_BIN="$TEST_DIR/fake-bin"
BASE_PATH="$PATH"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/harness-run-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
CASE_N=0

# pass NAME
# Counts a passing check and prints it.
pass() {
  PASS=$((PASS + 1))
  echo "ok    $1"
}

# fail NAME DETAIL
# Counts a failing check and prints it with the detail.
fail() {
  FAIL=$((FAIL + 1))
  echo "FAIL  $1 -- $2"
}

# expect_eq NAME EXPECTED ACTUAL
# Passes when the two strings are equal.
expect_eq() {
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1" "expected [$2] got [$3]"
  fi
}

# expect_true NAME COMMAND...
# Passes when the command succeeds.
expect_true() {
  local name="$1"
  shift
  if "$@"; then
    pass "$name"
  else
    fail "$name" "condition failed: $*"
  fi
}

# expect_false NAME COMMAND...
# Passes when the command fails.
expect_false() {
  local name="$1"
  shift
  if "$@"; then
    fail "$name" "condition unexpectedly held: $*"
  else
    pass "$name"
  fi
}

# new_case
# Makes a fresh case: a run folder, a temp git repo on branch task/t1/main as PROJECT,
# and a brief that contains a marker string the tests check never reaches argv.
# Sets CASE_DIR, RUN_DIR, RUN_ABS, PROJECT, PROJECT_ABS, BRIEF, ARGV, OUT, ERR, and
# exports the fake-claude and FLEET variables. Puts fake-bin first on PATH.
new_case() {
  CASE_N=$((CASE_N + 1))
  CASE_DIR="$WORK/case$CASE_N"
  RUN_DIR="$CASE_DIR/run"
  PROJECT="$CASE_DIR/project"
  BRIEF="$CASE_DIR/brief.md"
  ARGV="$CASE_DIR/argv.txt"
  OUT="$CASE_DIR/out.jsonl"
  ERR="$CASE_DIR/err.txt"
  mkdir -p "$RUN_DIR" "$PROJECT"
  git -C "$PROJECT" init -q
  git -C "$PROJECT" symbolic-ref HEAD refs/heads/task/t1/main
  git -C "$PROJECT" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m init
  printf 'SECRET-BRIEF-MARKER-7731 do the thing\n' > "$BRIEF"
  RUN_ABS="$(cd "$RUN_DIR" && pwd)"
  PROJECT_ABS="$(cd "$PROJECT" && pwd)"
  export FAKE_CLAUDE_ARGV="$ARGV"
  export FAKE_CLAUDE_SCENARIO=done
  unset FAKE_CLAUDE_SESSION
  export FLEET_RUN_DIR="$RUN_DIR"
  export FLEET_SLOT="nexus-harness-alpha"
  export PATH="$FAKE_BIN:$BASE_PATH"
}

# run_hr ARGS...
# Runs harness-run with the given arguments, stdout to OUT and stderr to ERR.
# Sets RC to the exit status.
run_hr() {
  "$HR" "$@" > "$OUT" 2> "$ERR"
  RC=$?
}

# write_answer KIND ANSWER
# Writes an answer file for the case with the given source and answer text.
# Sets ANSWER_FILE.
write_answer() {
  ANSWER_FILE="$CASE_DIR/answer.json"
  jq -cn --arg source "$1" --arg answer "$2" \
    '{source: $source, answer: $answer, answered_at: "2026-12-15T12:05:00Z"}' > "$ANSWER_FILE"
}

# last_field FILTER
# Prints the jq value of FILTER on the last line of OUT.
last_field() {
  tail -n 1 "$OUT" | jq -r "$1"
}

# stdout_all_json
# Succeeds when every line of OUT parses as JSON.
stdout_all_json() {
  jq -c . "$OUT" >/dev/null 2>&1
}

# stdout_one_final_last
# Succeeds when OUT holds exactly one final line and it is the last line.
stdout_one_final_last() {
  [ "$(jq -r 'select(.type == "final") | .status' "$OUT" | wc -l | tr -d ' ')" = 1 ] &&
    [ "$(tail -n 1 "$OUT" | jq -r '.type')" = "final" ]
}

# stdout_empty
# Succeeds when OUT is empty.
stdout_empty() {
  [ ! -s "$OUT" ]
}

# argv_line TEXT
# Succeeds when some argv element equals TEXT exactly.
argv_line() {
  grep -Fxq -- "$1" "$ARGV"
}

# argv_pair FLAG VALUE
# Succeeds when VALUE is the argv element right after FLAG.
argv_pair() {
  awk -v f="$1" -v v="$2" 'prev == f && $0 == v { found = 1 } { prev = $0 } END { exit !found }' "$ARGV"
}

# argv_has_text TEXT
# Succeeds when TEXT appears inside any argv element.
argv_has_text() {
  grep -Fq -- "$1" "$ARGV"
}

# argv_absent
# Succeeds when claude was not started (no argv record exists).
argv_absent() {
  [ ! -e "$ARGV" ]
}

# has_event_kind KIND
# Succeeds when OUT holds at least one event line of KIND.
has_event_kind() {
  [ "$(jq -r --arg k "$1" 'select(.type == "event" and .kind == $k) | .kind' "$OUT" | wc -l | tr -d ' ')" -ge 1 ]
}

# state_field FIELD
# Prints one field of the case's state.json.
state_field() {
  jq -r "$1" "$RUN_DIR/state.json"
}

# make_link_dir DIR SKIP_NAME
# Creates DIR holding a symlink to every file in /bin and /usr/bin except SKIP_NAME.
# Used to build a PATH that lacks one tool (jq, or claude) but keeps the rest.
make_link_dir() {
  local d="$1" skip="$2" f base
  mkdir -p "$d"
  for f in /bin/* /usr/bin/*; do
    base=${f##*/}
    [ -f "$f" ] && [ -x "$f" ] || continue
    [ "$base" = "$skip" ] && continue
    [ -e "$d/$base" ] || ln -s "$f" "$d/$base"
  done
}

# Make the tool-under-test runnable regardless of the checkout's file modes.
chmod +x "$HR" "$FAKE_BIN/claude"

echo "== done and blocked outcomes"

new_case
run_hr "$PROJECT" "$BRIEF" TASK-DONE-1
expect_eq "done: exit 0" 0 "$RC"
expect_eq "done: final status" done "$(last_field '.status')"
expect_eq "done: branch read from PROJECT_DIR" task/t1/main "$(last_field '.branch')"
expect_eq "done: summary from the marker" "did it" "$(last_field '.summary')"
expect_eq "done: session id from the init line" sess-fake-1 "$(last_field '.session_id')"
expect_eq "done: task id echoed" TASK-DONE-1 "$(last_field '.task_id')"
expect_eq "done: one subagent step event" "subagent hand-off: junior-developer" \
  "$(jq -r 'select(.kind == "step") | .message' "$OUT")"
expect_true "done: a start progress event" has_event_kind progress
expect_true "done: stdout is JSON Lines" stdout_all_json
expect_true "done: exactly one final line, last" stdout_one_final_last
expect_eq "done: state.json status" done "$(state_field '.status')"
expect_true "done: brief copied into the run folder" cmp -s "$BRIEF" "$RUN_DIR/brief.md"
expect_true "done: prompt is the /mission path prompt" argv_line \
  "/mission Read the brief at $RUN_ABS/brief.md and carry it out. The project directory is $PROJECT_ABS."
expect_false "done: brief text never on the argv" argv_has_text "SECRET-BRIEF-MARKER"
expect_true "done: --add-dir for PROJECT_DIR" argv_pair --add-dir "$PROJECT_ABS"
expect_true "done: --add-dir for FLEET_RUN_DIR" argv_pair --add-dir "$RUN_ABS"
expect_true "done: permission mode acceptEdits" argv_pair --permission-mode acceptEdits
expect_true "done: --permission-prompts none" argv_pair --permission-prompts none
expect_true "done: --max-turns 200" argv_pair --max-turns 200
expect_true "done: stream-json output" argv_pair --output-format stream-json
expect_true "done: HEADLESS sentence and fleet line in the system prompt" argv_has_text \
  "FLEET RUN: task_id TASK-DONE-1, slot nexus-harness-alpha. Follow the Fleet Runs subsection"
expect_false "done: never bypassPermissions" argv_has_text "bypassPermissions"
expect_false "done: never dangerously-skip-permissions" argv_has_text "dangerously-skip-permissions"
expect_eq "done: claude started in the harness root" "$(cd "$REPO_ROOT" && pwd -P)" "$(cat "$ARGV.cwd")"
expect_true "done: PROJECT_DIR left clean" test -z "$(git -C "$PROJECT" status --porcelain)"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-blocked-1
run_hr "$PROJECT" "$BRIEF" TASK-BLK-1
expect_eq "blocked routine: exit 0" 0 "$RC"
expect_eq "blocked routine: final status" blocked "$(last_field '.status')"
expect_eq "blocked routine: question" "Use the registry?" "$(last_field '.question')"
expect_eq "blocked routine: gate_class" routine "$(last_field '.gate_class')"
expect_eq "blocked routine: session id" sess-blocked-1 "$(last_field '.session_id')"
expect_true "blocked routine: exactly one final line, last" stdout_one_final_last
expect_eq "blocked routine: state.json status" blocked "$(state_field '.status')"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_human
run_hr "$PROJECT" "$BRIEF" TASK-BLK-2
expect_eq "blocked human_required: gate_class kept" human_required "$(last_field '.gate_class')"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_nogate
run_hr "$PROJECT" "$BRIEF" TASK-BLK-3
expect_eq "blocked missing gate_class: becomes human_required" human_required "$(last_field '.gate_class')"
expect_eq "blocked missing gate_class: question kept" "Which one?" "$(last_field '.question')"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_badgate
run_hr "$PROJECT" "$BRIEF" TASK-BLK-4
expect_eq "blocked unknown gate_class: becomes human_required" human_required "$(last_field '.gate_class')"

echo "== failed outcomes"

new_case
export FAKE_CLAUDE_SCENARIO=error_max_turns
run_hr "$PROJECT" "$BRIEF" TASK-ERR-1
expect_eq "error_max_turns: exit 1" 1 "$RC"
expect_eq "error_max_turns: final status" failed "$(last_field '.status')"
expect_true "error_max_turns: reason names the subtype" test "$(last_field '.reason' | grep -c error_max_turns)" -ge 1

new_case
export FAKE_CLAUDE_SCENARIO=no_marker
run_hr "$PROJECT" "$BRIEF" TASK-ERR-2
expect_eq "no marker: exit 1" 1 "$RC"
expect_eq "no marker: reason" "no fleet marker in the final output" "$(last_field '.reason')"

new_case
export FAKE_CLAUDE_SCENARIO=bad_marker
run_hr "$PROJECT" "$BRIEF" TASK-ERR-3
expect_eq "unparseable marker: exit 1" 1 "$RC"
expect_eq "unparseable marker: same reason" "no fleet marker in the final output" "$(last_field '.reason')"

new_case
export FAKE_CLAUDE_SCENARIO=exit_nonzero
run_hr "$PROJECT" "$BRIEF" TASK-ERR-4
expect_eq "claude exits non-zero: exit 1" 1 "$RC"
expect_eq "claude exits non-zero: reason names the code" "claude exited with code 7" "$(last_field '.reason')"

new_case
export FAKE_CLAUDE_SCENARIO=no_result
run_hr "$PROJECT" "$BRIEF" TASK-ERR-5
expect_eq "no result line: exit 1" 1 "$RC"
expect_eq "no result line: reason" "claude produced no result line (exit code 4)" "$(last_field '.reason')"

echo "== fresh run on a blocked task"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-blocked-1
run_hr "$PROJECT" "$BRIEF" TASK-REP-1
rm -f "$ARGV"
run_hr "$PROJECT" "$BRIEF" TASK-REP-1
expect_eq "fresh run on blocked task: exit 0" 0 "$RC"
expect_eq "fresh run on blocked task: same blocked status" blocked "$(last_field '.status')"
expect_eq "fresh run on blocked task: same question" "Use the registry?" "$(last_field '.question')"
expect_eq "fresh run on blocked task: same gate_class" routine "$(last_field '.gate_class')"
expect_true "fresh run on blocked task: claude never invoked" argv_absent

echo "== resume"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-blocked-1
run_hr "$PROJECT" "$BRIEF" TASK-RES-1
export FAKE_CLAUDE_SCENARIO=done
unset FAKE_CLAUDE_SESSION
rm -f "$ARGV"
write_answer donovan "Use the existing registry class."
run_hr "$PROJECT" "$BRIEF" TASK-RES-1 --answer-file "$ANSWER_FILE"
expect_eq "resume donovan: exit 0" 0 "$RC"
expect_eq "resume donovan: final status done" done "$(last_field '.status')"
expect_eq "resume donovan: session id is the blocked run's" sess-blocked-1 "$(last_field '.session_id')"
expect_true "resume donovan: --resume with the session id" argv_pair --resume sess-blocked-1
expect_true "resume donovan: FLEET ANSWER prompt" argv_line \
  "FLEET ANSWER (source: donovan): Use the existing registry class."
expect_true "resume donovan: --add-dir for PROJECT_DIR" argv_pair --add-dir "$PROJECT_ABS"
expect_true "resume donovan: --add-dir for FLEET_RUN_DIR" argv_pair --add-dir "$RUN_ABS"
expect_true "resume donovan: permission mode acceptEdits" argv_pair --permission-mode acceptEdits
expect_true "resume donovan: system prompt passed again" argv_has_text "Follow the Fleet Runs subsection"
expect_true "resume donovan: stdout is JSON Lines" stdout_all_json
expect_true "resume donovan: exactly one final line, last" stdout_one_final_last

new_case
run_hr "$PROJECT" "$BRIEF" TASK-NONE-1
write_answer donovan "Anything."
rm -f "$ARGV"
run_hr "$PROJECT" "$BRIEF" TASK-NONE-1 --answer-file "$ANSWER_FILE"
expect_eq "resume with nothing blocked: exit 1" 1 "$RC"
expect_eq "resume with nothing blocked: reason" "nothing to resume" "$(last_field '.reason')"
expect_true "resume with nothing blocked: claude never invoked" argv_absent

new_case
export FAKE_CLAUDE_SCENARIO=blocked_human FAKE_CLAUDE_SESSION=sess-hum-1
run_hr "$PROJECT" "$BRIEF" TASK-HUM-1
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
write_answer answerer "Go ahead and ship."
run_hr "$PROJECT" "$BRIEF" TASK-HUM-1 --answer-file "$ANSWER_FILE"
expect_eq "answerer on human_required: exit 0" 0 "$RC"
expect_eq "answerer on human_required: blocked again" blocked "$(last_field '.status')"
expect_eq "answerer on human_required: same question" "Ship to production?" "$(last_field '.question')"
expect_eq "answerer on human_required: gate stays human_required" human_required "$(last_field '.gate_class')"
expect_true "answerer on human_required: claude never invoked" argv_absent

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-rt-1
run_hr "$PROJECT" "$BRIEF" TASK-RT-1
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
write_answer answerer "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-RT-1 --answer-file "$ANSWER_FILE"
expect_eq "answerer on routine: exit 0" 0 "$RC"
expect_eq "answerer on routine: run done" done "$(last_field '.status')"
expect_true "answerer on routine: claude invoked" test -e "$ARGV"

echo "== usage errors (exit 2, no final line)"

new_case
run_hr
expect_eq "no arguments: exit 2" 2 "$RC"
expect_true "no arguments: no stdout" stdout_empty

new_case
run_hr "$PROJECT" "$BRIEF" TASK-U-1 --bogus
expect_eq "unknown option: exit 2" 2 "$RC"
expect_true "unknown option: no stdout" stdout_empty

new_case
run_hr "$PROJECT" "$BRIEF" "bad/id"
expect_eq "TASK_ID with a slash: exit 2" 2 "$RC"
expect_true "TASK_ID with a slash: no stdout" stdout_empty

new_case
run_hr "$CASE_DIR/no-such-project" "$BRIEF" TASK-U-2
expect_eq "PROJECT_DIR missing: exit 2" 2 "$RC"
expect_true "PROJECT_DIR missing: no stdout" stdout_empty

new_case
run_hr "$PROJECT" "$CASE_DIR/no-such-brief.md" TASK-U-3
expect_eq "BRIEF_FILE missing: exit 2" 2 "$RC"
expect_true "BRIEF_FILE missing: no stdout" stdout_empty

new_case
run_hr "$PROJECT" "$BRIEF" TASK-U-4 extra
expect_eq "too many arguments: exit 2" 2 "$RC"

new_case
run_hr "$PROJECT" "$BRIEF" TASK-U-5 --answer-file "$CASE_DIR/no-answer.json"
expect_eq "answer file missing: exit 2" 2 "$RC"
expect_true "answer file missing: no stdout" stdout_empty

new_case
printf 'not json at all' > "$CASE_DIR/answer.json"
run_hr "$PROJECT" "$BRIEF" TASK-U-6 --answer-file "$CASE_DIR/answer.json"
expect_eq "answer file bad JSON: exit 2" 2 "$RC"
expect_true "answer file bad JSON: no stdout" stdout_empty
expect_true "answer file bad JSON: claude never invoked" argv_absent

new_case
write_answer robot "x"
run_hr "$PROJECT" "$BRIEF" TASK-U-7 --answer-file "$ANSWER_FILE"
expect_eq "answer file unknown source: exit 2" 2 "$RC"
expect_true "answer file unknown source: no stdout" stdout_empty

new_case
write_answer donovan "   "
run_hr "$PROJECT" "$BRIEF" TASK-U-8 --answer-file "$ANSWER_FILE"
expect_eq "answer file empty answer: exit 2" 2 "$RC"
expect_true "answer file empty answer: no stdout" stdout_empty

echo "== preflight (exit 3)"

new_case
NOJQ_DIR="$CASE_DIR/bin-nojq"
make_link_dir "$NOJQ_DIR" jq
PATH="$FAKE_BIN:$NOJQ_DIR" "$HR" "$PROJECT" "$BRIEF" TASK-P-1 > "$OUT" 2> "$ERR"
RC=$?
expect_eq "jq missing: exit 3" 3 "$RC"
expect_true "jq missing: no stdout (no jq to build a line)" stdout_empty
expect_true "jq missing: reason on stderr" grep -q "jq is not on PATH" "$ERR"
expect_true "jq missing: claude never invoked" argv_absent

new_case
ALL_DIR="$CASE_DIR/bin-noclaude"
make_link_dir "$ALL_DIR" claude
expect_false "claude missing: fixture has no claude" test -e "$ALL_DIR/claude"
PATH="$ALL_DIR" "$HR" "$PROJECT" "$BRIEF" TASK-P-2 > "$OUT" 2> "$ERR"
RC=$?
expect_eq "claude missing: exit 3" 3 "$RC"
expect_eq "claude missing: failed final line written" failed "$(last_field '.status')"
expect_eq "claude missing: reason" "claude is not on PATH" "$(last_field '.reason')"
expect_true "claude missing: exactly one final line, last" stdout_one_final_last

new_case
env -u FLEET_RUN_DIR "$HR" "$PROJECT" "$BRIEF" TASK-P-3 > "$OUT" 2> "$ERR"
RC=$?
expect_eq "FLEET_RUN_DIR unset: exit 3" 3 "$RC"
expect_eq "FLEET_RUN_DIR unset: failed final line" failed "$(last_field '.status')"
expect_eq "FLEET_RUN_DIR unset: reason" "FLEET_RUN_DIR is not set" "$(last_field '.reason')"

new_case
chmod 555 "$RUN_DIR"
if [ -w "$RUN_DIR" ]; then
  echo "SKIP  FLEET_RUN_DIR not writable -- running as a user who can write read-only folders"
else
  run_hr "$PROJECT" "$BRIEF" TASK-P-4
  expect_eq "FLEET_RUN_DIR not writable: exit 3" 3 "$RC"
  expect_true "FLEET_RUN_DIR not writable: reason names it" grep -q "writable" "$OUT"
fi
chmod 755 "$RUN_DIR"

echo "== signals"

new_case
export FAKE_CLAUDE_SCENARIO=sleep
"$HR" "$PROJECT" "$BRIEF" TASK-SIG-1 > "$OUT" 2> "$ERR" &
HPID=$!
i=0
while [ ! -s "$ARGV" ] && [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
kill -TERM "$HPID" 2>/dev/null
wait "$HPID"
RC=$?
expect_eq "SIGTERM: exit 1" 1 "$RC"
expect_eq "SIGTERM: failed final line" failed "$(last_field '.status')"
expect_eq "SIGTERM: reason killed" killed "$(last_field '.reason')"
expect_true "SIGTERM: stdout is JSON Lines" stdout_all_json
expect_true "SIGTERM: exactly one final line, last" stdout_one_final_last

echo
echo "passed: $PASS  failed: $FAIL"
if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
exit 0
