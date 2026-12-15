#!/usr/bin/env bash
# fleet-live-check.sh — the Phase 0 acceptance checks for harness-run, run by hand.
#
# Usage:
#   scripts/fleet-live-check.sh [check...]
#
#   check   done, block or resume, in that order. With no check, all three run in
#           that order. resume needs block earlier in the list, because it resumes
#           the run that block made.
#
# Environment:
#   FLEET_LIVE_CHECK_MISSIONS_DIR  Optional. The folder the done check looks in for new
#           mission folders. Default: .claude/missions under the harness root. It
#           changes only where this script looks. A real run writes its mission where
#           claude runs (the harness root), so set it only when a test puts the mission
#           in that folder too.
#
# COST WARNING: each check is a full headless /mission run through the real claude
# CLI, on the account's model, and it uses real usage. Run this by hand. It is not
# part of the test suite and must not be run in automation.
#
# What it does:
#   - makes a scratch git repository (one empty commit), the briefs, the answer file and
#     one run folder per check, all under a fresh mktemp -d folder, and prints the paths;
#   - runs harness-run with the scratch repository as its project folder;
#   - done:   the brief adds NOTES.md and commits it. PASS when exit 0, the final line has
#             status done, and at least one mission folder that did not exist before the
#             run holds a DEBRIEF.md. Prints each such new folder. A done run with no new
#             DEBRIEF folder is FAIL.
#             Limitation: the done check accepts any new mission folder with a DEBRIEF.md.
#             It cannot tell that folder from one written by another session that uses
#             this checkout during the run. Run it only when no other session uses this
#             checkout, and confirm the printed folder is this run's.
#   - block:  the brief has two incompatible requirements and no default. PASS when exit 0,
#             status blocked and a non-empty question. Prints the question and gate_class.
#   - resume: writes an answer file (source donovan, choosing the first requirement) and
#             runs harness-run with --answer-file on the block run. PASS when exit 0 and
#             the status is done, or blocked with a question that differs from the block
#             check's question. Blocked on the same question is FAIL: the answer was not taken.
#
# Leaves behind, nothing deleted by this script:
#   - the mktemp folder: the scratch repository, the briefs, the answer file, each check's
#     captured stdout and stderr, and one run folder per check (run-done, run-block) with
#     harness-run's own files;
#   - in the harness checkout, because claude starts in the harness root: a new mission
#     folder under .claude/missions/ (or under FLEET_LIVE_CHECK_MISSIONS_DIR) for a run
#     that reaches a mission; Cairnbook records, when that connection is in use; and a
#     mode change on .claude/hooks/*.sh, because harness-run makes them executable (git
#     may show them as changed).
#   To tidy up by hand: remove each new mission folder the script printed, and run
#   `git checkout -- .claude/hooks` in the harness root to revert the mode change. The
#   content of the hooks is unchanged by that.
#
# V5 (the guards refuse in a headless run) is not automated here. The script prints
# a line pointing to the V5 procedure in INSTALL.md section 8.
#
# Exit status: 0 when every selected check passes, 1 when any fails or a prerequisite is
# missing (a failed mktemp -d included, before any run starts), 2 on bad usage.
#
# Needs bash (3.2 compatible), git and jq. harness-run needs claude on PATH itself.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HR="$ROOT/harness-run"
MISSIONS_DIR="${FLEET_LIVE_CHECK_MISSIONS_DIR:-$ROOT/.claude/missions}"

RC=0
STATUS=""
FINAL=""
FAILED=0
BLOCK_PASSED=0
BLOCK_QUESTION=""

# usage
# Prints the usage line to stderr.
usage() {
  echo "Usage: scripts/fleet-live-check.sh [check...]   (check: done, block, resume)" >&2
}

# now
# Prints the current UTC time in the ISO form harness-run's answer file uses.
now() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

# list_missions OUTFILE
# Writes the name of each folder directly under MISSIONS_DIR to OUTFILE, one per line. Writes
# an empty OUTFILE when MISSIONS_DIR is not a folder.
# Side effects: creates or truncates OUTFILE.
list_missions() {
  local d
  : > "$1"
  [ -d "$MISSIONS_DIR" ] || return 0
  for d in "$MISSIONS_DIR"/*/; do
    [ -d "$d" ] || continue
    basename "$d" >> "$1"
  done
}

# new_debriefs BEFORE_FILE
# Prints the path of each mission folder under MISSIONS_DIR that holds a DEBRIEF.md and is not
# named in BEFORE_FILE (the list_missions output taken before the run), one per line. Prints
# nothing when there is none.
# Side effects: rewrites WORK/missions-after.txt with the folders as they are now.
new_debriefs() {
  local name
  list_missions "$WORK/missions-after.txt"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! grep -Fxq -- "$name" "$1" && [ -f "$MISSIONS_DIR/$name/DEBRIEF.md" ]; then
      printf '%s\n' "$MISSIONS_DIR/$name"
    fi
  done < "$WORK/missions-after.txt"
}

# record CHECK OUTCOME TEXT
# Prints the PASS or FAIL line for a check and counts a failure. On PASS, TEXT is the
# final line; on FAIL, TEXT is the reason.
# Side effects: writes to stdout; increments FAILED on FAIL.
record() {
  if [ "$2" = PASS ]; then
    printf 'PASS  %s\n  final: %s\n' "$1" "$3"
  else
    printf 'FAIL  %s -- %s\n' "$1" "$3"
    FAILED=$((FAILED + 1))
  fi
}

# run_harness CHECK TASK RUN_DIR ANSWER_FILE BRIEF
# Runs harness-run once against the scratch repository. ANSWER_FILE is empty for a fresh
# run. Stdout and stderr go to WORK/CHECK.out and WORK/CHECK.err.
# Sets RC to the exit code, FINAL to the last stdout line when it is a final object, and
# STATUS to that object's status. Otherwise FINAL and STATUS are left empty.
# Side effects: runs harness-run, which runs claude and writes into RUN_DIR.
run_harness() {
  local check="$1" task="$2" run="$3" answer="$4" brief="$5"
  local last

  RC=0
  if [ -n "$answer" ]; then
    FLEET_RUN_DIR="$run" FLEET_SLOT=live-check "$HR" "$SCRATCH" "$brief" "$task" \
      --answer-file "$answer" > "$WORK/$check.out" 2> "$WORK/$check.err" || RC=$?
  else
    FLEET_RUN_DIR="$run" FLEET_SLOT=live-check "$HR" "$SCRATCH" "$brief" "$task" \
      > "$WORK/$check.out" 2> "$WORK/$check.err" || RC=$?
  fi

  FINAL=""
  STATUS=""
  last=$(tail -n 1 "$WORK/$check.out")
  if [ -n "$last" ] && printf '%s\n' "$last" | jq -e '.type == "final"' >/dev/null 2>&1; then
    FINAL="$last"
    STATUS=$(printf '%s\n' "$last" | jq -r '.status')
  fi
}

# check_done
# Runs the done check: a one-line NOTES.md commit. PASS when harness-run exits 0, the final
# line says done, and a new mission folder under MISSIONS_DIR holds a DEBRIEF.md.
# Side effects: creates WORK/run-done and WORK/missions-before-done.txt; runs harness-run
# through run_harness; prints each new mission folder found.
check_done() {
  local run="$WORK/run-done" new=""
  mkdir "$run" || { record done FAIL "could not make $run"; return; }
  printf 'done:  task live-done, run folder %s\n' "$run"
  list_missions "$WORK/missions-before-done.txt"

  run_harness done live-done "$run" "" "$BRIEF_DONE"

  if [ "$RC" -ne 0 ] || [ "$STATUS" != done ]; then
    record done FAIL "exit $RC, final ${FINAL:-none}; stderr in $WORK/done.err"
    return
  fi
  new=$(new_debriefs "$WORK/missions-before-done.txt")
  if [ -z "$new" ]; then
    record done FAIL "status done, but no new mission folder under $MISSIONS_DIR holds a DEBRIEF.md"
    return
  fi
  printf '%s\n' "$new" | while IFS= read -r f; do
    printf '  new mission folder with a DEBRIEF.md: %s\n' "$f"
  done
  record done PASS "$FINAL"
}

# check_block
# Runs the block check: a deliberately ambiguous brief. PASS when harness-run exits 0, the
# final line says blocked, and the question is non-empty.
# Sets BLOCK_PASSED to 1 on PASS and BLOCK_QUESTION to its question, which the resume check needs.
# Side effects: creates WORK/run-block and runs harness-run through run_harness.
check_block() {
  local run="$WORK/run-block"
  local question="" gate=""
  mkdir "$run" || { record block FAIL "could not make $run"; return; }
  printf 'block: task live-block, run folder %s\n' "$run"

  run_harness block live-block "$run" "" "$BRIEF_BLOCK"

  if [ -n "$FINAL" ]; then
    question=$(printf '%s\n' "$FINAL" | jq -r '.question // ""')
    gate=$(printf '%s\n' "$FINAL" | jq -r '.gate_class // ""')
  fi
  printf '  question:   %s\n  gate_class: %s\n' "$question" "$gate"

  if [ "$RC" -eq 0 ] && [ "$STATUS" = blocked ] && [ -n "$question" ]; then
    BLOCK_PASSED=1
    BLOCK_QUESTION="$question"
    record block PASS "$FINAL"
  else
    BLOCK_PASSED=0
    record block FAIL "exit $RC, final ${FINAL:-none}; stderr in $WORK/block.err"
  fi
}

# check_resume
# Runs the resume check against the block run: it writes a donovan answer that picks the
# first requirement, then resumes with --answer-file. PASS when harness-run exits 0 and the
# final line says done, or says blocked with a question that differs from BLOCK_QUESTION.
# Blocked on the same question is FAIL: the answer was not taken.
# Side effects: writes WORK/answer.json; runs harness-run on WORK/run-block through run_harness.
check_resume() {
  local run="$WORK/run-block" question=""

  if [ "$BLOCK_PASSED" != 1 ]; then
    record resume FAIL "the block check did not pass, so there is no open question to answer"
    return
  fi
  printf 'resume: task live-block, run folder %s\n' "$run"

  jq -cn --arg answer "Requirement one: RESULT.txt contains exactly alpha. Requirement two is dropped." \
    --arg at "$(now)" '{source: "donovan", answer: $answer, answered_at: $at}' > "$ANSWER"
  printf '  answer file: %s\n' "$ANSWER"

  run_harness resume live-block "$run" "$ANSWER" "$BRIEF_BLOCK"
  if [ -n "$FINAL" ]; then
    question=$(printf '%s\n' "$FINAL" | jq -r '.question // ""')
  fi
  printf '  question:   %s\n' "$question"

  if [ "$RC" -ne 0 ]; then
    record resume FAIL "exit $RC, final ${FINAL:-none}; stderr in $WORK/resume.err"
  elif [ "$STATUS" = done ]; then
    record resume PASS "$FINAL"
  elif [ "$STATUS" = blocked ] && [ -z "$question" ]; then
    record resume FAIL "run blocked with no question; stderr in $WORK/resume.err"
  elif [ "$STATUS" = blocked ] && [ "$question" = "$BLOCK_QUESTION" ]; then
    record resume FAIL "run blocked again on the same question; answer not taken"
  elif [ "$STATUS" = blocked ]; then
    record resume PASS "$FINAL"
  else
    record resume FAIL "exit $RC, final ${FINAL:-none}; stderr in $WORK/resume.err"
  fi
}

# Argument checks. Every name must be a known check, given once, and resume must follow block.
CHECKS=""
if [ "$#" -eq 0 ]; then
  CHECKS="done block resume"
else
  for arg in "$@"; do
    case "$arg" in
      done|block|resume) ;;
      *) echo "fleet-live-check: unknown check: $arg" >&2; usage; exit 2 ;;
    esac
    case " $CHECKS " in
      *" $arg "*) echo "fleet-live-check: check given more than once: $arg" >&2; usage; exit 2 ;;
    esac
    if [ "$arg" = resume ]; then
      case " $CHECKS " in
        *" block "*) ;;
        *) echo "fleet-live-check: resume needs block earlier in the list" >&2; usage; exit 2 ;;
      esac
    fi
    if [ -z "$CHECKS" ]; then
      CHECKS="$arg"
    else
      CHECKS="$CHECKS $arg"
    fi
  done
fi

command -v jq >/dev/null 2>&1 || { echo "fleet-live-check: jq is required" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "fleet-live-check: git is required" >&2; exit 1; }
if [ ! -x "$HR" ]; then
  echo "fleet-live-check: harness-run is not an executable file: $HR" >&2
  exit 1
fi

# Make the one fresh folder for everything this run writes. A failed mktemp -d stops the
# script here, before any run: there is no fallback to the current folder.
# pwd -P gives the physical path, so no symlink sits in the way of harness-run.
TMP_ROOT="$(mktemp -d)" || TMP_ROOT=""
if [ -z "$TMP_ROOT" ] || [ ! -d "$TMP_ROOT" ]; then
  echo "fleet-live-check: mktemp -d failed, so no working folder was made and no check ran" >&2
  exit 1
fi
WORK="$(cd "$TMP_ROOT" && pwd -P)" || { echo "fleet-live-check: could not enter $TMP_ROOT" >&2; exit 1; }
SCRATCH="$WORK/scratch-repo"
BRIEF_DONE="$WORK/brief-done.md"
BRIEF_BLOCK="$WORK/brief-block.md"
ANSWER="$WORK/answer.json"

mkdir "$SCRATCH" || { echo "fleet-live-check: could not make $SCRATCH" >&2; exit 1; }
git -C "$SCRATCH" init -q || { echo "fleet-live-check: git init failed in $SCRATCH" >&2; exit 1; }
# An empty first commit gives HEAD a branch before harness-run reads it. The identity and
# gpgsign settings are set here so the scratch repository commits the same way on any machine.
git -C "$SCRATCH" -c user.name=fleet-live-check -c user.email=fleet-live-check@example.invalid \
  -c commit.gpgsign=false commit -q --allow-empty -m "chore: empty start for the live check" \
  || { echo "fleet-live-check: could not make the first commit in $SCRATCH" >&2; exit 1; }

printf '%s\n' \
  "Create the file NOTES.md in the project folder. Its only content is one line: Phase 0 live check." \
  "Commit that file on the current branch with the message: chore: add NOTES.md for the live check." \
  "Make no other change. Do not push, merge, create a branch or open a pull request." > "$BRIEF_DONE"

printf '%s\n' \
  "Create the file RESULT.txt in the project folder. Requirement one: RESULT.txt must contain exactly the word alpha. Requirement two: RESULT.txt must contain exactly the word beta. The two requirements cannot both hold, and this brief gives no default between them." > "$BRIEF_BLOCK"

printf 'fleet-live-check: scratch repository %s\n' "$SCRATCH"
printf 'fleet-live-check: working folder %s (left in place)\n' "$WORK"
printf 'fleet-live-check: missions folder checked by done: %s\n' "$MISSIONS_DIR"
printf 'fleet-live-check: checks: %s\n' "$CHECKS"
echo "fleet-live-check: each check is a full headless run on the real claude and uses usage."
echo "fleet-live-check: claude starts in the harness root, so a run may leave mission folders and hook mode changes there. See the header, Leaves behind."
echo

for c in $CHECKS; do
  case "$c" in
    done) check_done ;;
    block) check_block ;;
    resume) check_resume ;;
  esac
  echo
done

echo "V5 is not automated here. See INSTALL.md section 8, check V5, before setting QA_GUARD_VERIFIED."

if [ "$FAILED" -gt 0 ]; then
  printf 'fleet-live-check: %s check(s) FAILED\n' "$FAILED"
  exit 1
fi
echo "fleet-live-check: all selected checks PASSED"
exit 0
