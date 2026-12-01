#!/bin/bash
# ---
# name: harmony-session-start
# trigger: SessionStart
# description: >
#   Pulls the Harmony checklist into context before the first prompt:
#   runs `studio task list --open` and `studio comments --since <last
#   session>` and prints both to stdout. Silent exit 0 when studio is
#   not on PATH, not configured, or cannot reach the service.
#   The moment of the last session is kept in
#   $XDG_STATE_HOME/studio/last-session (default ~/.local/state) and only
#   moves forward after both reads succeed, so a session that could not
#   reach the service loses no comments. First run looks back seven days.
# input: Claude Code session JSON on stdin (unused)
# exit_codes:
#   0: always — output, if any, is printed to stdout
# timeout: 10
# source: https://github.com/tecmie/harmony — hooks/session-start.sh @ adfdd91
# ---

set -euo pipefail

command -v studio >/dev/null 2>&1 || exit 0

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/studio"
last="$state_dir/last-session"
since="$(cat "$last" 2>/dev/null || true)"
[[ -n "$since" ]] || since="7d"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

open="$(studio task list --open 2>/dev/null)" || exit 0
comments="$(studio comments --since "$since" 2>/dev/null)" || exit 0

mkdir -p "$state_dir" && printf '%s\n' "$now" >"$last"

if [[ -n "$open" ]]; then
    echo "Open tasks (studio task list --open):"
    echo "$open"
fi
if [[ -n "$comments" ]]; then
    echo "Comments since $since (studio comments --since):"
    echo "$comments"
fi
exit 0
