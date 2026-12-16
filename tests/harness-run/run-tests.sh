#!/usr/bin/env bash
# run-tests.sh — offline tests for harness-run.
#
# Usage:
#   tests/harness-run/run-tests.sh
#
# Needs bash, git, jq, ps and awk. No network and no real claude: fake-bin/claude is put
# first on PATH, so the runs never reach the real CLI. Each case works in its own folder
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
# Sets CASE_N, CASE_DIR, RUN_DIR, RUN_ABS, PROJECT, PROJECT_ABS, BRIEF, ARGV, OUT, ERR, and
# exports the fake-claude and FLEET variables. Puts fake-bin first on PATH. Clears the
# fake-claude variables a previous case may have left set.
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
  unset FAKE_CLAUDE_SESSION FAKE_CLAUDE_RESUME_SESSION FAKE_CLAUDE_PLANT_FILE FAKE_CLAUDE_PLANT_TARGET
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

# prompt_is TEXT
# Succeeds when the prompt claude received (the argument after -p) is exactly TEXT,
# newlines and all.
prompt_is() {
  printf '%s' "$1" > "$CASE_DIR/expected.prompt"
  cmp -s "$CASE_DIR/expected.prompt" "$ARGV.prompt"
}

# prompt_has TEXT
# Succeeds when the -p prompt claude received contains TEXT. Unlike argv_has_text, this does
# not match the system prompt.
prompt_has() {
  grep -Fq -- "$1" "$ARGV.prompt"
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

# state_snapshot
# Copies the case's state.json aside, so state_unchanged can compare later.
state_snapshot() {
  cp "$RUN_DIR/state.json" "$CASE_DIR/state.before"
}

# state_unchanged
# Succeeds when state.json is byte-for-byte what state_snapshot saved.
state_unchanged() {
  cmp -s "$CASE_DIR/state.before" "$RUN_DIR/state.json"
}

# log_has TEXT
# Succeeds when harness-run.log holds TEXT.
log_has() {
  grep -Fq -- "$1" "$RUN_DIR/harness-run.log"
}

# out_has TEXT
# Succeeds when TEXT appears on stdout, stderr or in the log.
out_has() {
  grep -Fq -- "$1" "$OUT" "$ERR" "$RUN_DIR/harness-run.log"
}

# has_note_event
# Succeeds when stdout holds a note event.
has_note_event() {
  has_event_kind note
}

# wait_for_file PATH
# Waits up to about ten seconds for PATH to exist and be non-empty.
wait_for_file() {
  local i=0
  while [ ! -s "$1" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -s "$1" ]
}

# pid_gone PID
# Waits up to about five seconds for PID to exit. Succeeds when it has gone.
pid_gone() {
  local i=0
  while kill -0 "$1" 2>/dev/null && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  ! kill -0 "$1" 2>/dev/null
}

# block_case TASK_ID
# Runs the case's task to a routine block (question "Use the registry?", session
# sess-blocked-1 unless FAKE_CLAUDE_SESSION is already set), then clears the argv record.
block_case() {
  export FAKE_CLAUDE_SCENARIO=blocked_routine
  export FAKE_CLAUDE_SESSION="${FAKE_CLAUDE_SESSION:-sess-blocked-1}"
  run_hr "$PROJECT" "$BRIEF" "$1"
  rm -f "$ARGV" "$ARGV.prompt"
  unset FAKE_CLAUDE_SESSION
  export FAKE_CLAUDE_SCENARIO=done
}

# answer_case NAME TEXT
# Blocks a fresh task, then resumes it with TEXT as a donovan answer. Checks the prompt is
# exactly the answer and that nothing in it ran. @DIR@ in TEXT stands for the case folder.
answer_case() {
  local text
  new_case
  block_case TASK-ARGV-$CASE_N
  text="${2//@DIR@/$CASE_DIR}"
  write_answer donovan "$text"
  run_hr "$PROJECT" "$BRIEF" TASK-ARGV-$CASE_N --answer-file "$ANSWER_FILE"
  expect_eq "$1: resume ends done" done "$(last_field '.status')"
  expect_true "$1: the prompt holds the answer exactly" prompt_is "FLEET ANSWER (source: donovan): $text"
  expect_true "$1: nothing in the answer ran" test ! -e "$CASE_DIR/pwned"
}

# refusal_case STATUS REASON
# Writes a state.json for TASK-SAME with STATUS, then starts a fresh run for it. Expects a
# failed final line with REASON, no claude start and an unchanged state.json.
refusal_case() {
  new_case
  printf '{"task_id":"TASK-SAME","session_id":"sess-x","status":"%s","question":"","gate_class":"","reason":""}\n' "$1" > "$RUN_DIR/state.json"
  state_snapshot
  run_hr "$PROJECT" "$BRIEF" TASK-SAME
  expect_eq "fresh run on $1: exit 1" 1 "$RC"
  expect_eq "fresh run on $1: failed" failed "$(last_field '.status')"
  expect_eq "fresh run on $1: reason" "$2" "$(last_field '.reason')"
  expect_true "fresh run on $1: claude never invoked" argv_absent
  expect_true "fresh run on $1: state.json unchanged" state_unchanged
}

# other_task_mission_case STATUS
# Writes a state.json for TASK-OTHER with STATUS and a mission_dir outside the run folder, then
# starts a fresh run for TASK-MINE. Expects the run to start: a stored mission_dir never
# refuses a run for another task, and this run uses its own mission folder.
other_task_mission_case() {
  new_case
  mkdir -p "$CASE_DIR/elsewhere"
  printf '{"task_id":"TASK-OTHER","session_id":"sess-o","status":"%s","question":"","gate_class":"","reason":"","mission_dir":"%s"}\n' \
    "$1" "$CASE_DIR/elsewhere" > "$RUN_DIR/state.json"
  run_hr "$PROJECT" "$BRIEF" TASK-MINE
  expect_eq "other task $1, other mission_dir: fresh run starts, exit 0" 0 "$RC"
  expect_eq "other task $1, other mission_dir: run done" done "$(last_field '.status')"
  expect_eq "other task $1, other mission_dir: state holds this run's mission_dir" "$RUN_ABS/mission" "$(state_field '.mission_dir')"
  expect_true "other task $1, other mission_dir: this run's mission folder created" test -d "$RUN_DIR/mission"
  expect_true "other task $1, other mission_dir: the other folder stays empty" test -z "$(ls -A "$CASE_DIR/elsewhere")"
}

# unknown_gate_case GATE
# Stores a blocked state whose gate_class is GATE ("" for none), then resumes it with an
# answerer answer. Expects the answer to be refused as human_required, without claude and
# without a state change.
unknown_gate_case() {
  new_case
  printf '{"task_id":"TASK-G","session_id":"sess-g","status":"blocked","question":"Q?","gate_class":"%s","reason":""}\n' "$1" > "$RUN_DIR/state.json"
  state_snapshot
  write_answer answerer "Go ahead."
  run_hr "$PROJECT" "$BRIEF" TASK-G --answer-file "$ANSWER_FILE"
  expect_eq "stored gate [$1]: answerer refused, exit 0" 0 "$RC"
  expect_eq "stored gate [$1]: blocked again" blocked "$(last_field '.status')"
  expect_eq "stored gate [$1]: gate reads human_required" human_required "$(last_field '.gate_class')"
  expect_true "stored gate [$1]: claude never invoked" argv_absent
  expect_true "stored gate [$1]: state.json unchanged" state_unchanged
}

# symlink_case NAME
# Plants a symlink named NAME in the run folder, pointing at a file outside it that holds
# "keep". A fresh run must refuse before writing, and the outside file must stay "keep".
symlink_case() {
  new_case
  printf 'keep\n' > "$CASE_DIR/outside-$CASE_N"
  ln -s "$CASE_DIR/outside-$CASE_N" "$RUN_DIR/$1"
  run_hr "$PROJECT" "$BRIEF" TASK-LINK-$CASE_N
  expect_eq "symlink $1: exit 1" 1 "$RC"
  expect_eq "symlink $1: failed" failed "$(last_field '.status')"
  expect_eq "symlink $1: reason" "refusing to write through a symlink in FLEET_RUN_DIR" "$(last_field '.reason')"
  expect_true "symlink $1: stdout holds one final line, last" stdout_one_final_last
  expect_eq "symlink $1: target not written" keep "$(cat "$CASE_DIR/outside-$CASE_N")"
  expect_true "symlink $1: claude never invoked" argv_absent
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
expect_true "done: prompt is the /mission path prompt, with the mission folder" prompt_is \
  "/mission Read the brief at $RUN_ABS/brief.md and carry it out. The project directory is $PROJECT_ABS. FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md, PROGRESS.md and DEBRIEF.md there, not in .claude/missions/."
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
expect_eq "blocked routine: state.json question" "Use the registry?" "$(state_field '.question')"
expect_eq "blocked routine: state.json session" sess-blocked-1 "$(state_field '.session_id')"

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
state_snapshot
rm -f "$ARGV"
run_hr "$PROJECT" "$BRIEF" TASK-REP-1
expect_eq "fresh run on blocked task: exit 0" 0 "$RC"
expect_eq "fresh run on blocked task: same blocked status" blocked "$(last_field '.status')"
expect_eq "fresh run on blocked task: same question" "Use the registry?" "$(last_field '.question')"
expect_eq "fresh run on blocked task: same gate_class" routine "$(last_field '.gate_class')"
expect_true "fresh run on blocked task: claude never invoked" argv_absent
expect_true "fresh run on blocked task: state.json unchanged" state_unchanged

echo "== fresh run on a task state already rules out"

refusal_case running "task is already running or was interrupted; resume it with an answer, or clear FLEET_RUN_DIR/state.json by hand"
refusal_case done "task is already done; clear FLEET_RUN_DIR/state.json by hand to run it again"
refusal_case failed "task is already failed; clear FLEET_RUN_DIR/state.json by hand to run it again"

new_case
printf 'not json at all\n' > "$RUN_DIR/state.json"
state_snapshot
run_hr "$PROJECT" "$BRIEF" TASK-CORRUPT-1
expect_eq "corrupt state.json: exit 1" 1 "$RC"
expect_eq "corrupt state.json: reason" "state.json in the run folder is not valid JSON" "$(last_field '.reason')"
expect_true "corrupt state.json: file left as it was" state_unchanged
expect_true "corrupt state.json: claude never invoked" argv_absent

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-other-1
run_hr "$PROJECT" "$BRIEF" TASK-A
state_snapshot
rm -f "$ARGV"
run_hr "$PROJECT" "$BRIEF" TASK-B
expect_eq "other task blocked: fresh run refused, exit 1" 1 "$RC"
expect_eq "other task blocked: reason names the other task" \
  "run folder holds task TASK-A, which is blocked; clear FLEET_RUN_DIR/state.json by hand to run TASK-B here" \
  "$(last_field '.reason')"
expect_eq "other task blocked: final session id is not the other task's" "" "$(last_field '.session_id')"
expect_true "other task blocked: claude never invoked" argv_absent
expect_true "other task blocked: state.json unchanged" state_unchanged

new_case
export FAKE_CLAUDE_SCENARIO=done
run_hr "$PROJECT" "$BRIEF" TASK-A
run_hr "$PROJECT" "$BRIEF" TASK-B
expect_eq "other task done: fresh run starts, exit 0" 0 "$RC"
expect_eq "other task done: fresh run ends done" done "$(last_field '.status')"
expect_eq "other task done: state now holds TASK-B" TASK-B "$(state_field '.task_id')"

other_task_mission_case done
other_task_mission_case failed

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
expect_eq "resume donovan: state.json status" done "$(state_field '.status')"
expect_eq "resume donovan: state.json question cleared" "" "$(state_field '.question')"
expect_eq "resume donovan: state.json gate cleared" "" "$(state_field '.gate_class')"
expect_true "resume donovan: answer logged with its source and time" \
  log_has "answer from donovan (answered_at 2026-12-15T12:05:00Z): Use the existing registry class."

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
state_snapshot
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
write_answer answerer "Go ahead and ship."
run_hr "$PROJECT" "$BRIEF" TASK-HUM-1 --answer-file "$ANSWER_FILE"
expect_eq "answerer on human_required: exit 0" 0 "$RC"
expect_eq "answerer on human_required: blocked again" blocked "$(last_field '.status')"
expect_eq "answerer on human_required: same question" "Ship to production?" "$(last_field '.question')"
expect_eq "answerer on human_required: gate stays human_required" human_required "$(last_field '.gate_class')"
expect_true "answerer on human_required: claude never invoked" argv_absent
expect_true "answerer on human_required: state.json unchanged" state_unchanged
expect_true "answerer on human_required: refused answer still logged with source and text" \
  log_has "answer from answerer (answered_at 2026-12-15T12:05:00Z): Go ahead and ship."

new_case
export FAKE_CLAUDE_SCENARIO=blocked_human FAKE_CLAUDE_SESSION=sess-hum-2
run_hr "$PROJECT" "$BRIEF" TASK-HUM-2
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
write_answer donovan "Ship it."
run_hr "$PROJECT" "$BRIEF" TASK-HUM-2 --answer-file "$ANSWER_FILE"
expect_eq "donovan clears human_required: exit 0" 0 "$RC"
expect_eq "donovan clears human_required: run done" done "$(last_field '.status')"
expect_true "donovan clears human_required: claude invoked" test -e "$ARGV"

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

unknown_gate_case ""
unknown_gate_case "maybe"

echo "== resume: state through a failed or killed run"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-rf-1
run_hr "$PROJECT" "$BRIEF" TASK-RF-1
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=resume_exit
unset FAKE_CLAUDE_SESSION
write_answer donovan "Use the registry class."
run_hr "$PROJECT" "$BRIEF" TASK-RF-1 --answer-file "$ANSWER_FILE"
expect_eq "failed resume: exit 1" 1 "$RC"
expect_eq "failed resume: final status failed" failed "$(last_field '.status')"
expect_eq "failed resume: reason" "claude produced no result line (exit code 7)" "$(last_field '.reason')"
expect_eq "failed resume: state returns to blocked" blocked "$(state_field '.status')"
expect_eq "failed resume: question kept" "Use the registry?" "$(state_field '.question')"
expect_eq "failed resume: gate kept" routine "$(state_field '.gate_class')"
expect_eq "failed resume: session kept" sess-rf-1 "$(state_field '.session_id')"
expect_eq "failed resume: reason recorded" "claude produced no result line (exit code 7)" "$(state_field '.reason')"
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
run_hr "$PROJECT" "$BRIEF" TASK-RF-1 --answer-file "$ANSWER_FILE"
expect_eq "retry after failed resume: exit 0" 0 "$RC"
expect_eq "retry after failed resume: done" done "$(last_field '.status')"
expect_true "retry after failed resume: resumes the same session" argv_pair --resume sess-rf-1
expect_eq "retry after failed resume: state done" done "$(state_field '.status')"

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-kr-1
run_hr "$PROJECT" "$BRIEF" TASK-KR-1
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=sleep
unset FAKE_CLAUDE_SESSION
write_answer donovan "Use the registry class."
"$HR" "$PROJECT" "$BRIEF" TASK-KR-1 --answer-file "$ANSWER_FILE" > "$OUT" 2> "$ERR" &
HPID=$!
wait_for_file "$ARGV"
kill -TERM "$HPID" 2>/dev/null
wait "$HPID"
RC=$?
expect_eq "killed resume: exit 1" 1 "$RC"
expect_eq "killed resume: final status failed" failed "$(last_field '.status')"
expect_eq "killed resume: reason killed" killed "$(last_field '.reason')"
expect_eq "killed resume: state returns to blocked" blocked "$(state_field '.status')"
expect_eq "killed resume: question kept" "Use the registry?" "$(state_field '.question')"
expect_eq "killed resume: gate kept" routine "$(state_field '.gate_class')"
expect_eq "killed resume: session kept" sess-kr-1 "$(state_field '.session_id')"
expect_eq "killed resume: reason recorded" killed "$(state_field '.reason')"
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
run_hr "$PROJECT" "$BRIEF" TASK-KR-1 --answer-file "$ANSWER_FILE"
expect_eq "retry after killed resume: done" done "$(last_field '.status')"
expect_true "retry after killed resume: resumes the same session" argv_pair --resume sess-kr-1

new_case
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_SESSION=sess-sc-old
run_hr "$PROJECT" "$BRIEF" TASK-SC-1
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=blocked_routine FAKE_CLAUDE_RESUME_SESSION=sess-sc-new
unset FAKE_CLAUDE_SESSION
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-SC-1 --answer-file "$ANSWER_FILE"
expect_eq "session changes on resume: blocked again, exit 0" 0 "$RC"
expect_eq "session changes on resume: final line carries the new session" sess-sc-new "$(last_field '.session_id')"
expect_eq "session changes on resume: state stores the new session" sess-sc-new "$(state_field '.session_id')"
expect_eq "session changes on resume: question kept on the new block" "Use the registry?" "$(state_field '.question')"
rm -f "$ARGV"
export FAKE_CLAUDE_SCENARIO=done
unset FAKE_CLAUDE_RESUME_SESSION
run_hr "$PROJECT" "$BRIEF" TASK-SC-1 --answer-file "$ANSWER_FILE"
expect_true "session changes on resume: next resume uses the new session" argv_pair --resume sess-sc-new
expect_eq "session changes on resume: then done" done "$(last_field '.status')"

new_case
printf '{"task_id":"TASK-INT","session_id":"","status":"running","question":"","gate_class":"","reason":""}\n' > "$RUN_DIR/state.json"
state_snapshot
write_answer donovan "Anything."
run_hr "$PROJECT" "$BRIEF" TASK-INT --answer-file "$ANSWER_FILE"
expect_eq "running with no question: resume refused" "nothing to resume" "$(last_field '.reason')"
expect_true "running with no question: state.json unchanged" state_unchanged

new_case
printf '{"task_id":"TASK-RR","session_id":"sess-rr-1","status":"running","question":"Use the registry?","gate_class":"routine","reason":""}\n' > "$RUN_DIR/state.json"
export FAKE_CLAUDE_SCENARIO=done
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-RR --answer-file "$ANSWER_FILE"
expect_eq "interrupted resume: a resume with an answer continues, exit 0" 0 "$RC"
expect_true "interrupted resume: resumes the stored session" argv_pair --resume sess-rr-1
expect_eq "interrupted resume: done" done "$(last_field '.status')"

new_case
printf '{"task_id":"TASK-OTH","session_id":"sess-o","status":"blocked","question":"Q?","gate_class":"routine","reason":""}\n' > "$RUN_DIR/state.json"
state_snapshot
write_answer donovan "Anything."
run_hr "$PROJECT" "$BRIEF" TASK-OTHER --answer-file "$ANSWER_FILE"
expect_eq "resume for another task: nothing to resume" "nothing to resume" "$(last_field '.reason')"
expect_true "resume for another task: state.json unchanged" state_unchanged

echo "== argv safety of the answer text"

answer_case "answer with quotes and a backslash" 'He said "hi" and '"'"'bye'"'"' \ end'
answer_case "answer with a newline" "$(printf 'line one\nline two')"
answer_case "answer that starts with a dash" "--help"
answer_case "answer with a command substitution" '$(touch "@DIR@/pwned")'
answer_case "answer with backticks" '`touch "@DIR@/pwned"`'

echo "== relative paths and paths with spaces"

new_case
(cd "$CASE_DIR" && "$HR" project brief.md TASK-REL-1 > "$OUT" 2> "$ERR")
RC=$?
expect_eq "relative PROJECT_DIR and BRIEF_FILE: exit 0" 0 "$RC"
expect_eq "relative PROJECT_DIR and BRIEF_FILE: done" done "$(last_field '.status')"
expect_true "relative BRIEF_FILE: brief copied" cmp -s "$BRIEF" "$RUN_DIR/brief.md"
expect_true "relative PROJECT_DIR: the absolute path reaches claude" argv_pair --add-dir "$PROJECT_ABS"

new_case
block_case TASK-REL-2
write_answer donovan "Use the existing registry class."
rm -f "$ARGV"
(cd "$CASE_DIR" && "$HR" project brief.md TASK-REL-2 --answer-file answer.json > "$OUT" 2> "$ERR")
RC=$?
expect_eq "relative --answer-file: exit 0" 0 "$RC"
expect_eq "relative --answer-file: done" done "$(last_field '.status')"
expect_true "relative --answer-file: the answer reaches claude" prompt_is \
  "FLEET ANSWER (source: donovan): Use the existing registry class."

new_case
BRIEF="$CASE_DIR/my brief.md"
printf 'SPACED-BRIEF do the thing\n' > "$BRIEF"
run_hr "$PROJECT" "$BRIEF" TASK-SP-1
expect_eq "brief path with spaces: done" done "$(last_field '.status')"
expect_true "brief path with spaces: brief copied" cmp -s "$BRIEF" "$RUN_DIR/brief.md"

new_case
RUN_DIR="$CASE_DIR/run with spaces"
mkdir -p "$RUN_DIR"
RUN_ABS="$(cd "$RUN_DIR" && pwd)"
export FLEET_RUN_DIR="$RUN_DIR"
run_hr "$PROJECT" "$BRIEF" TASK-SP-2
expect_eq "run folder with spaces: done" done "$(last_field '.status')"
expect_true "run folder with spaces: mission folder created" test -d "$RUN_DIR/mission"
expect_true "run folder with spaces: the /mission prompt names the folder" prompt_has \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md"
expect_true "run folder with spaces: the system prompt names the folder" argv_has_text \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md"
expect_true "run folder with spaces: --add-dir names the run folder" argv_pair --add-dir "$RUN_ABS"
expect_true "run folder with spaces: brief copied" cmp -s "$BRIEF" "$RUN_DIR/brief.md"
expect_eq "run folder with spaces: state.json holds mission_dir" "$RUN_ABS/mission" "$(state_field '.mission_dir')"

echo "== mission folder in the run folder"

new_case
run_hr "$PROJECT" "$BRIEF" TASK-MF-1
expect_eq "mission folder: fresh run exit 0" 0 "$RC"
expect_true "mission folder: fresh run creates <run folder>/mission" test -d "$RUN_DIR/mission"
expect_true "mission folder: the /mission prompt names it" prompt_has \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md, PROGRESS.md and DEBRIEF.md there, not in .claude/missions/."
expect_true "mission folder: the system prompt names it" argv_has_text \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md, PROGRESS.md and DEBRIEF.md there"
expect_eq "mission folder: state.json holds mission_dir" "$RUN_ABS/mission" "$(state_field '.mission_dir')"
expect_true "mission folder: sits under FLEET_RUN_DIR, which is passed with --add-dir" argv_pair --add-dir "$RUN_ABS"

new_case
block_case TASK-MF-2
printf 'keep\n' > "$RUN_DIR/mission/marker.txt"
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-MF-2 --answer-file "$ANSWER_FILE"
expect_eq "mission resume: exit 0" 0 "$RC"
expect_eq "mission resume: run done" done "$(last_field '.status')"
expect_eq "mission resume: the same folder is reused (marker kept)" keep "$(cat "$RUN_DIR/mission/marker.txt")"
expect_true "mission resume: the system prompt names the folder again" argv_has_text \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md, PROGRESS.md and DEBRIEF.md there"
expect_eq "mission resume: state.json keeps mission_dir" "$RUN_ABS/mission" "$(state_field '.mission_dir')"

new_case
block_case TASK-MF-3
jq -c 'del(.mission_dir)' "$RUN_DIR/state.json" > "$CASE_DIR/state.nomd"
cp "$CASE_DIR/state.nomd" "$RUN_DIR/state.json"
rm -rf "$RUN_DIR/mission"
expect_eq "old state: no mission_dir before the resume" "" "$(state_field '.mission_dir // ""')"
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-MF-3 --answer-file "$ANSWER_FILE"
expect_eq "old state: resume exit 0" 0 "$RC"
expect_eq "old state: run done" done "$(last_field '.status')"
expect_true "old state: the default mission folder is created" test -d "$RUN_DIR/mission"
expect_true "old state: the system prompt names the default folder" argv_has_text \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md"
expect_eq "old state: state.json now holds the default mission_dir" "$RUN_ABS/mission" "$(state_field '.mission_dir')"

new_case
block_case TASK-MF-4
mkdir -p "$CASE_DIR/elsewhere"
jq -c --arg m "$CASE_DIR/elsewhere" '.mission_dir = $m' "$RUN_DIR/state.json" > "$CASE_DIR/state.elsewhere"
cp "$CASE_DIR/state.elsewhere" "$RUN_DIR/state.json"
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-MF-4 --answer-file "$ANSWER_FILE"
expect_eq "mission_dir outside the run folder: exit 0" 0 "$RC"
expect_eq "mission_dir outside the run folder: run done" done "$(last_field '.status')"
expect_true "mission_dir outside the run folder: the run's own mission folder is named" argv_has_text \
  "FLEET MISSION FOLDER: $RUN_ABS/mission. Write BRIEF.md"
expect_eq "mission_dir outside the run folder: state.json holds the run's mission_dir" "$RUN_ABS/mission" "$(state_field '.mission_dir')"
expect_eq "mission_dir outside the run folder: the other folder stays empty" "" "$(ls -A "$CASE_DIR/elsewhere")"

new_case
mkdir -p "$CASE_DIR/real"
mv "$RUN_DIR" "$CASE_DIR/real/run"
RUN_DIR="$CASE_DIR/real/run"
RUN_ABS="$(cd "$RUN_DIR" && pwd)"
ln -s "$CASE_DIR/real" "$CASE_DIR/alias"
export FLEET_RUN_DIR="$RUN_DIR"
block_case TASK-SPELL-1
expect_eq "symlinked parent: state stores the real spelling of the mission folder" \
  "$RUN_ABS/mission" "$(state_field '.mission_dir')"
ALIAS_RUN="$(cd "$CASE_DIR/alias/run" && pwd)"
export FLEET_RUN_DIR="$CASE_DIR/alias/run"
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-SPELL-1 --answer-file "$ANSWER_FILE"
expect_eq "symlinked parent on resume: exit 0" 0 "$RC"
expect_eq "symlinked parent on resume: run done" done "$(last_field '.status')"
expect_true "symlinked parent on resume: resumes the stored session" argv_pair --resume sess-blocked-1
expect_true "symlinked parent on resume: the system prompt names the folder by the alias" argv_has_text \
  "FLEET MISSION FOLDER: $ALIAS_RUN/mission. Write BRIEF.md"
expect_true "symlinked parent on resume: the same mission folder is used" \
  test "$(cd "$CASE_DIR/alias/run/mission" && pwd -P)" = "$(cd "$RUN_DIR/mission" && pwd -P)"

new_case
mkdir -p "$CASE_DIR/outside-mission"
printf 'keep\n' > "$CASE_DIR/outside-mission/keep.txt"
ln -s "$CASE_DIR/outside-mission" "$RUN_DIR/mission"
run_hr "$PROJECT" "$BRIEF" TASK-MF-5
expect_eq "symlinked mission folder: exit 1" 1 "$RC"
expect_eq "symlinked mission folder: failed" failed "$(last_field '.status')"
expect_eq "symlinked mission folder: reason" \
  "refusing to use a symlink as the mission folder in FLEET_RUN_DIR" "$(last_field '.reason')"
expect_true "symlinked mission folder: stdout holds one final line, last" stdout_one_final_last
expect_eq "symlinked mission folder: target not written" keep "$(cat "$CASE_DIR/outside-mission/keep.txt")"
expect_eq "symlinked mission folder: target holds only its file" keep.txt "$(ls -A "$CASE_DIR/outside-mission")"
expect_true "symlinked mission folder: no brief copied" test ! -e "$RUN_DIR/brief.md"
expect_true "symlinked mission folder: no state.json written" test ! -e "$RUN_DIR/state.json"
expect_true "symlinked mission folder: claude never invoked" argv_absent

new_case
block_case TASK-MF-6
rm -rf "$RUN_DIR/mission"
mkdir -p "$CASE_DIR/outside-mission"
printf 'keep\n' > "$CASE_DIR/outside-mission/keep.txt"
ln -s "$CASE_DIR/outside-mission" "$RUN_DIR/mission"
state_snapshot
write_answer donovan "Use the registry."
run_hr "$PROJECT" "$BRIEF" TASK-MF-6 --answer-file "$ANSWER_FILE"
expect_eq "symlinked mission folder on resume: exit 1" 1 "$RC"
expect_eq "symlinked mission folder on resume: reason" \
  "refusing to use a symlink as the mission folder in FLEET_RUN_DIR" "$(last_field '.reason')"
expect_eq "symlinked mission folder on resume: target holds only its file" keep.txt "$(ls -A "$CASE_DIR/outside-mission")"
expect_true "symlinked mission folder on resume: state.json unchanged" state_unchanged
expect_true "symlinked mission folder on resume: claude never invoked" argv_absent

new_case
printf 'x\n' > "$RUN_DIR/mission"
run_hr "$PROJECT" "$BRIEF" TASK-MF-7
expect_eq "mission path is a file: exit 1" 1 "$RC"
expect_eq "mission path is a file: failed" failed "$(last_field '.status')"
expect_eq "mission path is a file: reason" \
  "the mission path in FLEET_RUN_DIR exists and is not a folder" "$(last_field '.reason')"
expect_eq "mission path is a file: file left as it was" x "$(cat "$RUN_DIR/mission")"
expect_true "mission path is a file: no brief copied" test ! -e "$RUN_DIR/brief.md"
expect_true "mission path is a file: claude never invoked" argv_absent

# A read-only FLEET_RUN_DIR fails at preflight (exit 3, above), so it cannot reach the mkdir
# branch. A shim named mkdir, first on PATH, refuses only the mission folder and passes every
# other call to /bin/mkdir. This is deterministic, and it works when run as root.
new_case
SHIM_DIR="$CASE_DIR/bin-mkdir-fails"
mkdir -p "$SHIM_DIR"
printf '#!/bin/bash\ncase "$*" in\n  *"/mission") exit 1 ;;\n  *) exec /bin/mkdir "$@" ;;\nesac\n' > "$SHIM_DIR/mkdir"
chmod +x "$SHIM_DIR/mkdir"
export PATH="$SHIM_DIR:$PATH"
run_hr "$PROJECT" "$BRIEF" TASK-MKD-1
export PATH="$FAKE_BIN:$BASE_PATH"
expect_eq "mkdir fails: exit 1" 1 "$RC"
expect_eq "mkdir fails: failed" failed "$(last_field '.status')"
expect_eq "mkdir fails: reason" "could not create the mission folder in FLEET_RUN_DIR" "$(last_field '.reason')"
expect_true "mkdir fails: stdout holds one final line, last" stdout_one_final_last
expect_true "mkdir fails: no mission folder left" test ! -e "$RUN_DIR/mission"
expect_true "mkdir fails: no brief copied" test ! -e "$RUN_DIR/brief.md"
expect_true "mkdir fails: no state.json written" test ! -e "$RUN_DIR/state.json"
expect_true "mkdir fails: claude never invoked" argv_absent

# The brief.md symlink is caught before anything is created, so no mission folder is left behind.
new_case
printf 'keep\n' > "$CASE_DIR/outside-brief"
ln -s "$CASE_DIR/outside-brief" "$RUN_DIR/brief.md"
run_hr "$PROJECT" "$BRIEF" TASK-MF-9
expect_eq "symlinked brief.md: exit 1" 1 "$RC"
expect_eq "symlinked brief.md: reason" "refusing to write through a symlink in FLEET_RUN_DIR" "$(last_field '.reason')"
expect_true "symlinked brief.md: no mission folder left behind" test ! -e "$RUN_DIR/mission"
expect_eq "symlinked brief.md: target not written" keep "$(cat "$CASE_DIR/outside-brief")"
expect_true "symlinked brief.md: claude never invoked" argv_absent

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

echo "== symlinks in the run folder"

symlink_case claude-stream.jsonl
symlink_case harness-run.log
symlink_case state.json
symlink_case state.json.tmp
symlink_case brief.md

echo "== git: the branch is read from files, never from git"

new_case
SHA=$(git -C "$PROJECT" rev-parse HEAD)
printf '%s\n' "$SHA" > "$PROJECT/.git/HEAD"
export FAKE_CLAUDE_SCENARIO=done
run_hr "$PROJECT" "$BRIEF" TASK-DET-1
expect_eq "detached HEAD on FLEET-DONE: exit 0" 0 "$RC"
expect_eq "detached HEAD on FLEET-DONE: done" done "$(last_field '.status')"
expect_eq "detached HEAD on FLEET-DONE: branch is empty" "" "$(last_field '.branch')"
expect_true "detached HEAD on FLEET-DONE: a note event says so" has_note_event

new_case
PLAIN="$CASE_DIR/plain"
mkdir -p "$PLAIN"
run_hr "$PLAIN" "$BRIEF" TASK-NG-1
expect_eq "non-git PROJECT_DIR on FLEET-DONE: exit 0" 0 "$RC"
expect_eq "non-git PROJECT_DIR on FLEET-DONE: done" done "$(last_field '.status')"
expect_eq "non-git PROJECT_DIR on FLEET-DONE: branch is empty" "" "$(last_field '.branch')"
expect_true "non-git PROJECT_DIR on FLEET-DONE: a note event says so" has_note_event

new_case
git -C "$PROJECT" worktree add -q -b task/t2/wt "$CASE_DIR/wt"
export FAKE_CLAUDE_SCENARIO=done
run_hr "$CASE_DIR/wt" "$BRIEF" TASK-WT-1
expect_eq "worktree PROJECT_DIR: done" done "$(last_field '.status')"
expect_eq "worktree PROJECT_DIR: branch read through the .git file" task/t2/wt "$(last_field '.branch')"

new_case
git -C "$PROJECT" worktree add -q -b task/t2/wt "$CASE_DIR/wt"
mkdir -p "$CASE_DIR/evil.git"
printf 'ref: refs/heads/evil\n' > "$CASE_DIR/evil.git/HEAD"
export FAKE_CLAUDE_SCENARIO=plant_gitdir
export FAKE_CLAUDE_PLANT_FILE="$CASE_DIR/wt/.git"
export FAKE_CLAUDE_PLANT_TARGET="$CASE_DIR/evil.git"
run_hr "$CASE_DIR/wt" "$BRIEF" TASK-PLANT-1
expect_eq "planted gitdir outside the common dir: exit 0" 0 "$RC"
expect_eq "planted gitdir outside the common dir: done" done "$(last_field '.status')"
expect_eq "planted gitdir outside the common dir: branch empty" "" "$(last_field '.branch')"
expect_true "planted gitdir outside the common dir: a note event says so" has_note_event

new_case
git -C "$PROJECT" worktree add -q -b task/t2/wt "$CASE_DIR/wt"
git -C "$PROJECT" worktree add -q -b task/t3/other "$CASE_DIR/wt3"
export FAKE_CLAUDE_SCENARIO=plant_gitdir
export FAKE_CLAUDE_PLANT_FILE="$CASE_DIR/wt/.git"
export FAKE_CLAUDE_PLANT_TARGET="$PROJECT_ABS/.git/worktrees/wt3"
run_hr "$CASE_DIR/wt" "$BRIEF" TASK-PLANT-2
expect_eq "planted gitdir naming another worktree: exit 0" 0 "$RC"
expect_eq "planted gitdir naming another worktree: branch empty" "" "$(last_field '.branch')"

echo "== signals"

new_case
export FAKE_CLAUDE_SCENARIO=sleep
"$HR" "$PROJECT" "$BRIEF" TASK-SIG-1 > "$OUT" 2> "$ERR" &
HPID=$!
wait_for_file "$ARGV"
kill -TERM "$HPID" 2>/dev/null
wait "$HPID"
RC=$?
expect_eq "SIGTERM: exit 1" 1 "$RC"
expect_eq "SIGTERM: failed final line" failed "$(last_field '.status')"
expect_eq "SIGTERM: reason killed" killed "$(last_field '.reason')"
expect_true "SIGTERM: stdout is JSON Lines" stdout_all_json
expect_true "SIGTERM: exactly one final line, last" stdout_one_final_last
expect_eq "SIGTERM on a fresh run: state.json failed" failed "$(state_field '.status')"

new_case
export FAKE_CLAUDE_SCENARIO=sleep_child
"$HR" "$PROJECT" "$BRIEF" TASK-SIG-2 > "$OUT" 2> "$ERR" &
HPID=$!
wait_for_file "$ARGV.child"
CPID=$(cat "$ARGV.child")
kill -TERM "$HPID" 2>/dev/null
wait "$HPID"
RC=$?
expect_eq "SIGTERM with a child: exit 1" 1 "$RC"
expect_eq "SIGTERM with a child: failed final line" failed "$(last_field '.status')"
expect_true "SIGTERM reaches claude's child: the child is gone" pid_gone "$CPID"

new_case
export FAKE_CLAUDE_SCENARIO=sleep
set -m
"$HR" "$PROJECT" "$BRIEF" TASK-SIG-3 > "$OUT" 2> "$ERR" &
HPID=$!
set +m
wait_for_file "$ARGV"
kill -INT "$HPID" 2>/dev/null
wait "$HPID"
RC=$?
expect_eq "SIGINT: exit 1" 1 "$RC"
expect_eq "SIGINT: failed final line" failed "$(last_field '.status')"
expect_eq "SIGINT: reason killed" killed "$(last_field '.reason')"
expect_true "SIGINT: exactly one final line, last" stdout_one_final_last

echo "== secrets"

new_case
export FLEET_ASANA_TOKEN=SECRET-TOKEN-4417
export FAKE_CLAUDE_SCENARIO=done
run_hr "$PROJECT" "$BRIEF" TASK-SEC-1
expect_eq "secret in the environment: run still done" done "$(last_field '.status')"
expect_false "secret in the environment: never on stdout, stderr or the log" out_has "SECRET-TOKEN-4417"
unset FLEET_ASANA_TOKEN

echo
echo "passed: $PASS  failed: $FAIL"
if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
exit 0
