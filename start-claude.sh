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
# Environments (optional, all gitignored):
#   --env NAME selects .claude/local/NAME/. With no --env, "local" is used if
#   that folder exists. The folder may hold:
#     ENVIRONMENT.md  non-secret facts (URLs, paths, "this is non-production").
#                     Appended to the session's system prompt, so Claude knows
#                     which environment it works in.
#     secrets.env     KEY=value lines, sourced into this process so tools and
#                     hooks inherit them. Never put in ENVIRONMENT.md.
#   --env is consumed here and never reaches claude. Also: HARNESS_ENV=NAME.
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
ENV_NAME="${HARNESS_ENV:-}"

# Sort the caller's arguments. A directory is resolved to an absolute path now,
# because the cd below would otherwise change what a relative path means.
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--env" ]; then
    [ "$#" -ge 2 ] || { echo "start-claude.sh: --env needs a name" >&2; exit 2; }
    ENV_NAME="$2"
    shift
  elif [ -d "$1" ]; then
    ADD_ARGS+=(--add-dir "$(cd -- "$1" && pwd)")
  else
    PLAIN_ARGS+=("$1")
  fi
  shift
done

cd -- "$SCRIPT_DIR"

# Resolve the environment. A name is checked so it cannot point outside
# .claude/local/. An explicit but missing environment is an error; the implicit
# default is skipped silently.
ENV_ARGS=()
if [ -z "$ENV_NAME" ] && [ -d ".claude/local/local" ]; then
  ENV_NAME="local"
elif [ -n "$ENV_NAME" ]; then
  case "$ENV_NAME" in
    *[!A-Za-z0-9._-]*|.|..) echo "start-claude.sh: bad environment name: $ENV_NAME" >&2; exit 2 ;;
  esac
  [ -d ".claude/local/$ENV_NAME" ] || { echo "start-claude.sh: no environment folder .claude/local/$ENV_NAME" >&2; exit 2; }
fi
if [ -n "$ENV_NAME" ]; then
  ENV_DIR=".claude/local/$ENV_NAME"
  if [ -f "$ENV_DIR/secrets.env" ]; then
    set -a
    # shellcheck disable=SC1090,SC1091
    . "$ENV_DIR/secrets.env"
    set +a
  fi
  export HARNESS_ENV="$ENV_NAME"
  if [ -f "$ENV_DIR/ENVIRONMENT.md" ]; then
    ENV_ARGS=(--append-system-prompt "ACTIVE ENVIRONMENT: $ENV_NAME (from $ENV_DIR/ENVIRONMENT.md)
$(cat "$ENV_DIR/ENVIRONMENT.md")")
  fi
  echo "start-claude.sh: environment '$ENV_NAME'" >&2
fi

# --add-dir goes before the plain arguments so that the flags sit together.
exec claude ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} ${ADD_ARGS[@]+"${ADD_ARGS[@]}"} ${PLAIN_ARGS[@]+"${PLAIN_ARGS[@]}"}
