#!/usr/bin/env bash
# run-headless.sh — run one /mission headless against a project.
#
# Usage:
#   ./run-headless.sh /path/to/project "mission request"
#
#   The first argument is the project directory the mission works on. Every
#   argument after it is joined into the mission request. Both are required.
#   Exit 2 means bad usage; exit 1 means a preflight check failed.
#
# Requirements:
#   bash (3.2 compatible), jq and claude on PATH. Hooks in .claude/hooks/ are
#   made executable here if they are not already.
#
# Why this does not call start-claude.sh:
#   start-claude.sh turns any argument that names an existing directory into
#   --add-dir, including a value that belongs to a flag. A request or prompt
#   that happens to be a directory path would be swallowed. This script runs
#   claude directly, with the project as an explicit --add-dir, so the request
#   text reaches the -p value untouched.
#
# Permissions:
#   This script never uses --dangerously-skip-permissions or bypassPermissions.
#   Those modes skip the prompts that keep a headless run safe (plan section 6.5).
#   The run uses acceptEdits, and the allow and deny lists in .claude/settings.json
#   decide what else is permitted.
set -euo pipefail

# Resolve the harness root before anything changes directory.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ "$#" -lt 2 ]; then
  echo "Usage: run-headless.sh /path/to/project \"mission request\"" >&2
  exit 2
fi

PROJECT="$1"
shift
REQUEST="$*"

if [ -z "$(printf '%s' "$REQUEST" | tr -d '[:space:]')" ]; then
  echo "run-headless.sh: the mission request is empty" >&2
  echo "Usage: run-headless.sh /path/to/project \"mission request\"" >&2
  exit 2
fi

if [ ! -d "$PROJECT" ]; then
  echo "run-headless.sh: not a directory: $PROJECT" >&2
  exit 2
fi

# Resolved in a subshell, so the caller's relative path is read from the caller's directory.
PROJECT_ABS="$(cd -- "$PROJECT" && pwd)"

command -v jq >/dev/null 2>&1 || { echo "run-headless.sh: jq is required (hooks need it)" >&2; exit 1; }
command -v claude >/dev/null 2>&1 || { echo "run-headless.sh: claude is not on PATH" >&2; exit 1; }

# Hooks must be executable, or the guards do not run.
for hook in "$SCRIPT_DIR"/.claude/hooks/*.sh; do
  [ -e "$hook" ] || continue
  [ -x "$hook" ] || chmod +x "$hook"
done

cd -- "$SCRIPT_DIR"

exec claude --add-dir "$PROJECT_ABS" \
  -p "/mission $REQUEST" \
  --append-system-prompt "HEADLESS RUN: no operator is present. Follow the Headless Mode section of .claude/agents/orchestrator.md." \
  --permission-mode acceptEdits \
  --max-turns 200 \
  --output-format stream-json --verbose
