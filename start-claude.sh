#!/usr/bin/env bash
# start-claude.sh — launch Claude Code from this harness root, with any
# directory arguments added as working directories.
#
# Usage:
#   start-claude.sh [ARG...]
#
#   Any ARG that is an existing directory is added with --add-dir. Every other
#   ARG passes to claude unchanged. Claude always starts in this script's own
#   directory (the harness root), whatever the caller's cwd is.
#
# Examples:
#   ./start-claude.sh                                     # harness root only
#   ./start-claude.sh --model opus                        # plus a claude flag
#   ./start-claude.sh /path/to/project -p "fix the bug"   # extra dir + a prompt
#
# Requires: claude on PATH. Bash 3.2 compatible.
#   Symlinks to this script are not supported; invoke it directly or by its full path.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ADD_ARGS holds every --add-dir pair. PLAIN_ARGS holds everything else, in its
# original order. Both may stay empty; expansions below use the bash 3.2-safe
# ${arr[@]+...} form.
ADD_ARGS=()
PLAIN_ARGS=()

# Sort the caller's arguments. A directory is resolved to an absolute path now,
# because the cd below would otherwise change what a relative path means.
while [ "$#" -gt 0 ]; do
  if [ -d "$1" ]; then
    ADD_ARGS+=(--add-dir "$(cd -- "$1" && pwd)")
  else
    PLAIN_ARGS+=("$1")
  fi
  shift
done

cd -- "$SCRIPT_DIR"

# --add-dir goes before the plain arguments so that the flags sit together.
exec claude ${ADD_ARGS[@]+"${ADD_ARGS[@]}"} ${PLAIN_ARGS[@]+"${PLAIN_ARGS[@]}"}
