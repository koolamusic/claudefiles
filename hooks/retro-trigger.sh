#!/bin/bash
# ---
# name: retro-trigger
# trigger: PostToolUse (Write|Edit|Bash)
# description: >
#   Detects phase completion events and triggers retrospective based on
#   .claude/retrospective.config.json mode (auto/prompt/manual).
#   For GSD projects: watches .planning/STATE.md for phase status → "complete".
#   For git projects: watches for `git tag` commands matching phase patterns.
#   Silent pass-through (exit 0) when no phase completion detected or mode is manual.
# input: Claude Code tool_input JSON on stdin (expects .tool_name, .tool_input)
# exit_codes:
#   0: no phase completion detected or mode is manual — no action
#   2: phase completion detected — message printed to stderr
# timeout: 10
# ---

set -euo pipefail

# Read hook input
INPUT=$(cat)
TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // empty')
CWD=$(echo "$INPUT" | jq -r '.cwd // empty')

# Resolve project root (use CWD from hook input, fall back to pwd)
PROJECT_ROOT="${CWD:-$(pwd)}"
CONFIG_FILE="$PROJECT_ROOT/.claude/retrospective.config.json"

# Bail early if no config exists (skill not initialized)
[[ -f "$CONFIG_FILE" ]] || exit 0

# Read config
# Not `.enabled // true` — jq's // treats false as missing
ENABLED=$(jq -r 'if .enabled == false then "false" else "true" end' "$CONFIG_FILE")
MODE=$(jq -r '.mode // "manual"' "$CONFIG_FILE")

# Bail if disabled or manual mode (hook is a no-op in manual)
[[ "$ENABLED" == "true" ]] || exit 0
[[ "$MODE" != "manual" ]] || exit 0

# --- GSD Detection: STATE.md was edited ---
if [[ "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" ]]; then
  FILE_PATH=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty')

  # Only care about STATE.md
  [[ "$FILE_PATH" == *".planning/STATE.md" ]] || exit 0

  # Check if GSD provider is enabled
  GSD_ENABLED=$(jq -r '.data_sources.providers.gsd.enabled // false' "$CONFIG_FILE")
  [[ "$GSD_ENABLED" == "true" ]] || exit 0

  # Read STATE.md for phase completion signal
  if [[ -f "$FILE_PATH" ]]; then
    # Look for completion markers: "status: complete", "✓ complete", "COMPLETE"
    if grep -qiE '(status[[:space:]:]*complete|✓.*complete|phase.*complete)' "$FILE_PATH" 2>/dev/null; then
      # Extract phase info if possible; PHASE_NUM stays empty when STATE.md has no number
      PHASE_NUM=$(grep -oiE 'phase[[:space:]:]*[0-9]+' "$FILE_PATH" 2>/dev/null | grep -oE '[0-9]+' | tail -1 || true)
      PHASE_NAME=$(grep -oE 'name[[:space:]:]*.*' "$FILE_PATH" 2>/dev/null | sed 's/name[: ]*//' | head -1 || echo "")

      if [[ "$MODE" == "auto" ]]; then
        cat >&2 <<MSG
[retro] Phase${PHASE_NUM:+ $PHASE_NUM} complete. Auto-generating retrospective...
Run: /retro${PHASE_NUM:+ $PHASE_NUM}
MSG
        exit 2
      elif [[ "$MODE" == "prompt" ]]; then
        cat >&2 <<MSG
[retro] Phase${PHASE_NUM:+ $PHASE_NUM}${PHASE_NAME:+: $PHASE_NAME} is complete. Write the retrospective now?
→ Run /retro to generate
→ Or defer — you'll be reminded next session
MSG
        # Store pending retro (phase is null when no number was found)
        TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
        jq --arg phase "$PHASE_NUM" \
           --arg name "$PHASE_NAME" \
           --arg ts "$TIMESTAMP" \
           '.pending_retro = {"phase": (if $phase == "" then null else ($phase | tonumber) end), "phase_name": $name, "deferred_at": $ts}' \
           "$CONFIG_FILE" > "${CONFIG_FILE}.tmp" && mv "${CONFIG_FILE}.tmp" "$CONFIG_FILE"
        exit 2
      fi
    fi
  fi
  exit 0
fi

# --- Git Tag Detection: `git tag` command was run ---
if [[ "$TOOL_NAME" == "Bash" ]]; then
  COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

  # Arguments of the first `git tag ...`, at the start of the command or after ; && || |
  # POSIX classes only — BSD sed on macOS has no \s or \+.
  TAG_ARGS=$(echo "$COMMAND" | grep -oE '(^|[;&|])[[:space:]]*git[[:space:]]+tag[[:space:]]+.*' | head -1 \
    | sed -E 's/^[;&|]?[[:space:]]*git[[:space:]]+tag[[:space:]]+//' || true)

  if [[ -n "$TAG_ARGS" ]]; then
    # Drop flags that take a value (-m "msg", -am 'msg', -u KEYID, -F file,
    # --sort key, --format fmt), then whatever follows the tag command.
    SQ="'"
    VAL="(\"[^\"]*\"|${SQ}[^${SQ}]*${SQ}|[^[:space:]]+)"
    TAG_ARGS=$(echo "$TAG_ARGS" | sed -E "s/(^|[[:space:]])(-[a-zA-Z]*[mFu]|--message|--file|--local-user|--cleanup|--sort|--format)(=|[[:space:]]+)${VAL}/ /g; s/[;&|].*//")

    # Listing, deleting, or verifying is not a tag creation. The filter flags
    # and -n[<num>] put git into list mode even without -l.
    if echo "$TAG_ARGS" | grep -qE '(^|[[:space:]])(--list|--delete|--verify|--(no-)?contains|--(no-)?merged|--points-at|-[a-zA-Z]*[ldvn][a-zA-Z0-9]*)(=|[[:space:]]|$)'; then
      exit 0
    fi

    # Tag name is the first word left once the remaining flags are gone
    TAG_NAME=$(echo "$TAG_ARGS" | sed -E 's/(^|[[:space:]])--?[a-zA-Z][^[:space:]]*/ /g' | awk '{print $1}')
    [[ -n "$TAG_NAME" ]] || exit 0

    # Check if git provider is enabled
    GIT_ENABLED=$(jq -r '.data_sources.providers.git.enabled // false' "$CONFIG_FILE")
    [[ "$GIT_ENABLED" == "true" ]] || exit 0

    if [[ "$MODE" == "auto" ]]; then
      cat >&2 <<MSG
[retro] New tag '${TAG_NAME}' created. Auto-generating retrospective...
Run: /retro
MSG
      exit 2
    elif [[ "$MODE" == "prompt" ]]; then
      cat >&2 <<MSG
[retro] New tag '${TAG_NAME}' created. Write a retrospective for this release?
→ Run /retro to generate
MSG
      exit 2
    fi
  fi
  exit 0
fi

exit 0
