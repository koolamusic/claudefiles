#!/bin/bash
# Tests for .githooks/post-merge (the Harmony skills sync). Runs the hook
# against a throwaway git repo with a fake `studio` on PATH and checks the
# exit code and output.
#
#   bash tests/harmony-skills-sync.test.sh [path-to-hook]
#
# Exits non-zero if any case fails.
HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/.githooks/post-merge}"; pass=0; fail=0
P=$(mktemp -d); trap 'rm -rf "$P"' EXIT
mkdir -p "$P/bin" "$P/home/.claude" "$P/home/.config/studio" "$P/repo"
git -C "$P/repo" init -q && git -C "$P/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
SHA=$(git -C "$P/repo" rev-parse HEAD); HOST=$(uname -n)
fake() { printf '#!/bin/bash\necho "studio $*" >> "%s/calls"\n%s\n' "$P" "$1" > "$P/bin/studio"; chmod +x "$P/bin/studio"; }
run() { : > "$P/calls"; OUT=$(cd "$P/repo" && HOME="$P/home" XDG_CONFIG_HOME="$P/home/.config" CLAUDE_CONFIG_DIR="$P/home/.claude" PATH="$P/bin:$PATH" STUDIO_URL='' bash "$HOOK" 2>&1); RC=$?; }
check() { # name, want_rc, want_substring
  if [[ $RC -eq $2 && ( -z "$3" || "$OUT" == *"$3"* ) ]]; then pass=$((pass+1)); echo "PASS  $1"
  else fail=$((fail+1)); echo "FAIL  $1  (rc=$RC want $2; out='${OUT//$'\n'/ | }' want '$3')"; fi; }
called() { # name, substring expected in the studio call log
  if grep -q -- "$2" "$P/calls"; then pass=$((pass+1)); echo "PASS  $1"
  else fail=$((fail+1)); echo "FAIL  $1  (calls='$(tr '\n' '|' < "$P/calls")')"; fi; }

echo "== gating"
run; check "no studio -> silent" 0 ""; [[ -z $OUT ]] || { fail=$((fail+1)); echo "FAIL  no studio printed output"; }
fake 'exit 0'
run; check "studio unconfigured -> silent" 0 ""; [[ -z $OUT ]] || { fail=$((fail+1)); echo "FAIL  unconfigured printed output"; }
: > "$P/home/.config/studio/config.toml"
run; check "feature off -> silent" 0 ""; [[ ! -s $P/calls ]] || { fail=$((fail+1)); echo "FAIL  feature off still called studio"; }

echo "== sync"
# shellcheck disable=SC2016
echo '{"hooks":{"SessionStart":[{"hooks":[{"command":"$HOME/.claude/hooks/harmony-session-start.sh"}]}]}}' > "$P/home/.claude/settings.json"
fake 'exit 0'
run; check "sync -> reports commit" 0 "skills synced from $P/repo at ${SHA:0:7}"
check "sync -> records machine" 0 "machine $HOST recorded at ${SHA:0:7}"
called "skills sync reads the checkout" "skills sync --from $P/repo"
called "bootstrap records the machine" "bootstrap --machine $HOST --ref $SHA"
called "set-ref moves the machine" "machine set-ref $HOST --ref $SHA"
fake 'echo unreachable >&2; exit 1'
run; check "sync fails -> warning, exit 0" 0 "warning: studio skills sync failed"
grep -q set-ref "$P/calls" && { fail=$((fail+1)); echo "FAIL  set-ref ran after a failed sync"; }
# shellcheck disable=SC2016
fake '[[ $1 == skills ]] && exit 0; exit 1'
run; check "machine record fails -> warning, exit 0" 0 "warning: could not record machine"

echo; echo "$pass passed, $fail failed"; [[ $fail -eq 0 ]]
