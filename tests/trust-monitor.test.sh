#!/usr/bin/env bash
# Regression test for the trust-monitor CLI landing on another session's
# ledger. Two sessions share one ledger directory; the other session fires
# a hook last, then /trust is run from the first session.
# Usage: tests/trust-monitor.test.sh   (exit 0 = pass)

set -u

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hooks/trust-monitor.sh"
WORK=$(mktemp -d)
trap 'rm -r "$WORK"' EXIT

# The script keeps ledgers in $TMPDIR, so a private TMPDIR isolates the test.
export TMPDIR="$WORK"
unset CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID

MINE="aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa"
OTHER="bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb"
FAILS=0

hook() { # $1: event, $2: sid
  printf '{"hook_event_name":"%s","session_id":"%s","tool_name":"Read"}' "$1" "$2" \
    | /bin/sh -c '"$0"' "$SCRIPT" >/dev/null
}

# Claude Code exports the session id to Bash tool commands under this name.
as_mine() { CLAUDE_CODE_SESSION_ID="$MINE" "$SCRIPT" "$@"; }

awards() { # $1: sid
  jq -s 'map(select(.kind == "award")) | length' "$WORK/claude-trust-$1.jsonl"
}

check() { # $1: description, $2: expected, $3: actual
  if [ "$2" = "$3" ]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1 (expected '$2', got '$3')"
    FAILS=$((FAILS + 1))
  fi
}

hook SessionStart "$MINE"
hook PreToolUse "$MINE"
hook SessionStart "$OTHER"
sleep 1
hook PreToolUse "$OTHER"   # the other session is now the most recently active

as_mine award 5 "good work" >/dev/null
check "award lands on the invoking session's ledger" 1 "$(awards "$MINE")"
check "award does not land on the other session's ledger" 0 "$(awards "$OTHER")"
check "status reads the invoking session's ledger" \
  "trust: 55/100" "$(as_mine status | cut -d' ' -f1-2)"
check "log reads the invoking session's ledger" 2 "$(as_mine log | wc -l | tr -d ' ')"

as_mine deduct minor "sloppy" >/dev/null
check "deduct lands on the invoking session's ledger" \
  "trust: 53/100" "$(as_mine status | cut -d' ' -f1-2)"
check "other session's score is untouched" \
  50 "$(jq -s 'map(.delta) | add' "$WORK/claude-trust-$OTHER.jsonl")"

if [ "$FAILS" -eq 0 ]; then echo "PASS"; else echo "FAILED: $FAILS check(s)"; fi
exit "$FAILS"
