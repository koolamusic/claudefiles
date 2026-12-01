#!/bin/bash
# End-to-end tests for hooks/retro-trigger.sh. Feeds hook JSON on stdin and
# checks the exit code and stderr. Requires jq.
#
#   bash tests/retro-trigger.test.sh [path-to-hook]
#
# Exits non-zero if any case fails.
HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/hooks/retro-trigger.sh}"; pass=0; fail=0
P=$(mktemp -d); trap 'rm -rf "$P"' EXIT
mkdir -p "$P/.claude" "$P/.planning"
CFG="$P/.claude/retrospective.config.json"
cfg() { echo "{\"enabled\":$1,\"mode\":\"$2\",\"data_sources\":{\"providers\":{\"gsd\":{\"enabled\":$3},\"git\":{\"enabled\":$3}}}}" > "$CFG"; }
run() { ERR=$(echo "$1" | bash "$HOOK" 2>&1 >/dev/null); RC=$?; }
bashin() { jq -nc --arg c "$1" --arg d "$P" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}'; }
editin() { jq -nc --arg f "$1" --arg d "$P" '{tool_name:"Edit",cwd:$d,tool_input:{file_path:$f}}'; }
check() { # name, want_rc, want_substring
  if [[ $RC -eq $2 && ( -z "$3" || "$ERR" == *"$3"* ) ]]; then pass=$((pass+1)); echo "PASS  $1"
  else fail=$((fail+1)); echo "FAIL  $1  (rc=$RC want $2; stderr='${ERR//$'\n'/ | }' want '$3')"; fi; }
tag() { run "$(bashin "$1")"; check "tag: $1" "$2" "$3"; }

echo "== config gating"
rm -f "$CFG";            run "$(bashin 'git tag v1')"; check "no config -> silent" 0 ""
cfg false auto true;     run "$(bashin 'git tag v1')"; check "disabled -> silent" 0 ""
cfg true manual true;    run "$(bashin 'git tag v1')"; check "manual mode -> silent" 0 ""
cfg true auto false;     run "$(bashin 'git tag v1')"; check "git provider off -> silent" 0 ""

echo "== tag extraction (auto mode)"
cfg true auto true
tag 'git tag v1.2.0'                        2 "tag 'v1.2.0'"
tag 'git tag -a v1.2.0 -m "release 1.2"'    2 "tag 'v1.2.0'"
tag 'git tag -am "release 1.2" v1.2.0'      2 "tag 'v1.2.0'"
tag "git tag -s v1.2.0 -m 'signed rel'"     2 "tag 'v1.2.0'"
tag 'git tag -a -f v1.2.0'                  2 "tag 'v1.2.0'"
tag 'git tag -a v1.2.0 -m "fix -a thing"'   2 "tag 'v1.2.0'"
tag 'git tag -a v1.2.0 -m release'          2 "tag 'v1.2.0'"
tag 'git tag release-candidate'             2 "tag 'release-candidate'"
tag 'git tag release-candidate abc123'      2 "tag 'release-candidate'"
tag 'git tag v1.0-rc abc123'                2 "tag 'v1.0-rc'"
tag 'git tag --annotate v1.2.0'             2 "tag 'v1.2.0'"
tag 'git tag -u KEYID v1.2.0'               2 "tag 'v1.2.0'"

echo "== non-creation commands"
tag 'git tag -l'                            0 ""
tag 'git tag -d v1.2.0'                     0 ""
tag 'git tag --list "v*"'                   0 ""
tag 'git tag -v v1.2.0'                     0 ""
tag 'git tag'                               0 ""
tag 'git status'                            0 ""
tag 'git tag -f -d v1.2.0'                  0 ""
tag 'cd repo && git tag v1.2.0'             2 "tag 'v1.2.0'"

echo "== list-mode flags"
tag 'git tag --contains abc123'             0 ""
tag 'git tag --contains=abc123'             0 ""
tag 'git tag --no-contains abc123'          0 ""
tag 'git tag --merged main'                 0 ""
tag 'git tag --no-merged main'              0 ""
tag 'git tag --points-at HEAD'              0 ""
tag 'git tag -n'                            0 ""
tag 'git tag -n5'                           0 ""
tag 'git tag -n 5'                          0 ""
tag 'git tag --sort=-creatordate'           0 ""
tag 'git tag --sort refname'                0 ""
tag 'git tag --column'                      0 ""
tag 'git tag --format=%(refname)'           0 ""
tag 'git tag --format "%(refname) %(objectname)"' 0 ""
tag 'git tag --sort=refname --merged main'  0 ""
# git only lists for --sort when no name follows; with one it creates the tag
tag 'git tag --sort refname v1.2.0'         2 "tag 'v1.2.0'"

echo "== prompt mode (tag)"
cfg true prompt true
tag 'git tag v2.0.0'                        2 "Write a retrospective for this release?"

echo "== STATE.md detection"
ST="$P/.planning/STATE.md"
cfg true auto true
printf 'status: complete\nphase: 3\nname: Auth flow\n' > "$ST"
run "$(editin "$ST")"; check "status: complete, phase: 3 (auto)" 2 "Phase 3 complete"
printf 'status:\tcomplete\nphase 7\n' > "$ST"
run "$(editin "$ST")"; check "tab-separated status, 'phase 7'" 2 "Phase 7 complete"
printf 'Status: Complete\nPhase: 4\n' > "$ST"
run "$(editin "$ST")"; check "capitalised 'Phase: 4'" 2 "Phase 4 complete"
printf 'status: in progress\nphase: 3\n' > "$ST"
run "$(editin "$ST")"; check "in progress -> silent" 0 ""
printf 'status: complete\nphase: 3\n' > "$P/OTHER.md"
run "$(editin "$P/OTHER.md")"; check "non-STATE.md file -> silent" 0 ""
cfg true auto false
printf 'status: complete\nphase: 3\n' > "$ST"
run "$(editin "$ST")"; check "gsd provider off -> silent" 0 ""
cfg true prompt true
printf 'status: complete\nphase: 5\nname: Billing\n' > "$ST"
run "$(editin "$ST")"; check "prompt mode message" 2 "Phase 5: Billing is complete"
got=$(jq -c '.pending_retro | {phase, phase_name}' "$CFG")
RC=0; ERR="$got"; check "prompt mode stores pending_retro" 0 '{"phase":5,"phase_name":"Billing"}'

echo "== STATE.md with no phase number"
cfg true auto true
printf 'status: complete\n' > "$ST"
run "$(editin "$ST")"; check "no phase number (auto)" 2 "[retro] Phase complete."
[[ "$ERR" == *"Run: /retro" ]]; RC=$?; check "no phase number (auto) suggests bare /retro" 0 ""
cfg true prompt true
printf 'status: complete\nname: Billing\n' > "$ST"
run "$(editin "$ST")"; check "no phase number (prompt)" 2 "[retro] Phase: Billing is complete."
got=$(jq -c '.pending_retro | {phase, phase_name}' "$CFG" 2>&1)
RC=0; ERR="$got"; check "no phase number stores null phase" 0 '{"phase":null,"phase_name":"Billing"}'
[[ ! -e "$CFG.tmp" ]]; RC=$?; ERR=""; check "no stray config .tmp left behind" 0 ""
cfg true prompt true
printf 'status: complete\n' > "$ST"
run "$(editin "$ST")"; check "no phase number or name (prompt)" 2 "[retro] Phase is complete."

echo; echo "passed=$pass failed=$fail"; [[ $fail -eq 0 ]]
