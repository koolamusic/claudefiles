#!/usr/bin/env bash
# Tests the gsd feature's cleanup command in claudefiles.yaml: the run line
# that takes the GSD context monitor back out of settings.json after the GSD
# installer has added it. The command is read from the manifest, so this
# cannot drift from what /setup runs. Requires jq.
# Usage: tests/gsd-monitor-strip.test.sh   (exit 0 = pass)

set -u

MANIFEST="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/claudefiles.yaml"
WORK=$(mktemp -d)
trap 'rm -r "$WORK"' EXIT

# The command edits $HOME/.claude/settings.json, so give it a throwaway HOME.
export HOME="$WORK/home"
mkdir -p "$HOME/.claude"
SETTINGS="$HOME/.claude/settings.json"
FAILS=0

# The gsd feature's run: entries, one per line, without the leading "- ".
gsd_run_lines() {
  awk '
    /^    - name: /   { in_gsd = ($3 == "gsd"); in_run = 0; next }
    in_gsd && /^      run:/ { in_run = 1; next }
    in_run && /^        - / { sub(/^        - /, ""); print; next }
    in_run            { in_run = 0 }
  ' "$MANIFEST"
}

check() { # $1: description, $2: expected, $3: actual
  if [ "$2" = "$3" ]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1 (expected '$2', got '$3')"
    FAILS=$((FAILS + 1))
  fi
}

CMD=$(gsd_run_lines | grep 'gsd-context-monitor')
if [ "$(printf '%s' "$CMD" | grep -c .)" -ne 1 ]; then
  echo "FAIL - expected one gsd run: line mentioning gsd-context-monitor in $MANIFEST"
  exit 1
fi

check "the installer still runs before the cleanup" \
  "npx -y get-shit-done-cc@latest --claude --global" "$(gsd_run_lines | head -1)"

strip() { (cd "$WORK" && bash -c "$CMD") >/dev/null 2>"$WORK/stderr"; RC=$?; }
sorted() { jq -S "${2:-.}" "$1"; }
leftovers() { ls -A "$HOME/.claude" | grep -vx 'settings.json' | tr '\n' ' '; }

# What the GSD installer appends, next to this repo's own monitor.
GSD_ENTRY='{"matcher":"Bash|Edit|Write|MultiEdit|Agent|Task","hooks":[{"type":"command","command":"\"/opt/homebrew/bin/node\" \"/Users/someone/.claude/hooks/gsd-context-monitor.js\"","timeout":10}]}'
BASE='{
  "hooks": {
    "SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "node \"$HOME/.claude/hooks/gsd-check-update.js\""}]}],
    "PostToolUse": [
      {"matcher": "Edit|Write|Bash", "hooks": [{"type": "command", "command": "$HOME/.claude/hooks/retro-trigger.sh", "timeout": 10}]},
      {"matcher": ".*", "hooks": [{"type": "command", "command": "$HOME/.claude/hooks/context-monitor.sh", "timeout": 5}]}
    ]
  },
  "statusLine": {"type": "command", "command": "node \"$HOME/.claude/hooks/gsd-statusline.js\""},
  "enabledPlugins": {"jira@claudefiles": true},
  "permissions": {"allow": ["Bash(git status:*)"]},
  "alwaysThinkingEnabled": true
}'

echo "== entry present next to the repo's own monitor"
printf '%s\n' "$BASE" > "$WORK/want.json"
jq --argjson e "$GSD_ENTRY" '.hooks.PostToolUse += [$e]' "$WORK/want.json" > "$SETTINGS"
strip
check "exits 0" 0 "$RC"
check "GSD monitor is gone" 0 "$(grep -c 'gsd-context-monitor' "$SETTINGS")"
check "repo context-monitor.sh is kept" 1 "$(grep -c '/context-monitor.sh' "$SETTINGS")"
check "every other key is untouched" "$(sorted "$WORK/want.json")" "$(sorted "$SETTINGS")"
check "key order is untouched" "$(jq -c . "$WORK/want.json")" "$(jq -c . "$SETTINGS")"
check "nothing left beside settings.json" "" "$(leftovers)"

echo "== running it again"
cp "$SETTINGS" "$WORK/before.json"
strip
check "exits 0" 0 "$RC"
check "file is byte-identical" "" "$(cmp "$WORK/before.json" "$SETTINGS" 2>&1)"

echo "== GSD hook sharing an entry with another hook"
jq '.hooks.PostToolUse[1].hooks += [{"type":"command","command":"node /x/.claude/hooks/gsd-context-monitor.js","timeout":10}]' \
  "$WORK/want.json" > "$SETTINGS"
strip
check "exits 0" 0 "$RC"
check "only the GSD hook is dropped" "$(sorted "$WORK/want.json")" "$(sorted "$SETTINGS")"

noop() { # $1: description, $2: settings content
  echo "== $1"
  printf '%s\n' "$2" > "$SETTINGS"
  cp "$SETTINGS" "$WORK/before.json"
  strip
  check "exits 0" 0 "$RC"
  check "file is byte-identical" "" "$(cmp "$WORK/before.json" "$SETTINGS" 2>&1)"
  check "nothing left beside settings.json" "" "$(leftovers)"
}

noop "entry absent" "$BASE"
noop "no PostToolUse" '{"hooks":{"Stop":[{"matcher":".*","hooks":[{"type":"command","command":"true"}]}]},"alwaysThinkingEnabled":true}'
noop "no hooks" '{"alwaysThinkingEnabled":true}'
# The name can turn up outside a hook entry; that must not invent a hooks key.
noop "name mentioned outside hooks" '{
  "permissions": {
    "allow": [
      "Read(~/.claude/hooks/gsd-context-monitor.js)"
    ]
  }
}'

echo "== settings.json that is not valid JSON"
printf '{"hooks": gsd-context-monitor\n' > "$SETTINGS"
cp "$SETTINGS" "$WORK/before.json"
strip
check "fails" 1 "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
check "file is left as it was" "" "$(cmp "$WORK/before.json" "$SETTINGS" 2>&1)"
check "nothing left beside settings.json" "" "$(leftovers)"

if [ "$FAILS" -eq 0 ]; then echo "PASS"; else echo "FAILED: $FAILS check(s)"; fi
exit "$FAILS"
