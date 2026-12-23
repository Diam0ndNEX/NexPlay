#!/bin/bash
# NexPlay 11.2.0: tests the last commit in the Simulator from here (no Mac needed) and prints the results.
# Usage: tools/ci/test.sh "<parts>" [checks] [games]      for example: test.sh checks downloads      test.sh games "" "XP|VX"
#   parts: compile, checks, games, look, tour, ipad, side, all (docs/workflow-quick-test.yml)
# Pushes HEAD to the branch quick-test (no release, no app build) and starts quick-test.yml there. When no Mac of one
# type is free within NEXPLAY_MAC_WAIT seconds (180), the same test is started on the other type; the first to get a Mac
# wins and the other is cancelled. Reads the results as soon as they are attached, not when the run has cleaned up.
# Results land in ${NEXPLAY_RESULTS:-/tmp/quick-test}. Run it in the background and work on something else meanwhile.
set -uo pipefail
R=${NEXPLAY_REPO:-Diam0ndNEX/NexPlay}
PARTS="${1:-checks}"; CHECKS="${2:-}"; GAMES="${3:-}"
OUT="${NEXPLAY_RESULTS:-/tmp/quick-test}"; WAIT="${NEXPLAY_MAC_WAIT:-180}"
LABEL="$(git rev-parse --short HEAD)-$(date +%H%M%S)"
say() { echo "$(date +%T) $*"; }
git push -q -f origin HEAD:refs/heads/quick-test 2>&1 | grep -iE "error|reject|denied"
start() { # mac -> run id
  gh workflow run quick-test.yml -R "$R" --ref quick-test -f parts="$PARTS" -f checks="$CHECKS" -f games="$GAMES" -f mac="$1" -f label="$LABEL" >/dev/null || return 1
  for _ in 1 2 3 4 5 6; do
    sleep 4
    local id
    id="$(gh api "repos/$R/actions/workflows/quick-test.yml/runs?per_page=10" -q ".workflow_runs[]|select(.display_title|contains(\"$LABEL\") and endswith(\"on $1\"))|.id" | head -1)"
    [ -n "$id" ] && { echo "$id"; return 0; }
  done
  return 1
}
state() { gh api "repos/$R/actions/runs/$1/jobs" -q '.jobs[0]|"\(.status) \(.conclusion) \(.steps|length)"' 2>/dev/null; }
RUNS=(); MACS=(macos-15 macos-latest); ID=""
T0=$(date +%s); NEXT=0
while [ -z "$ID" ]; do
  if [ $(( $(date +%s) - T0 )) -ge $(( NEXT * WAIT )) ] && [ $NEXT -lt 8 ]; then
    mac="${MACS[$((NEXT % 2))]}"; id="$(start "$mac")" && { RUNS+=("$id"); say "asked for a $mac: run $id"; }
    NEXT=$((NEXT + 1))
  fi
  for id in "${RUNS[@]}"; do
    s="$(state "$id")"
    case "$s" in in_progress*|completed*[1-9]) ID="$id"; break;; esac
  done
  [ -n "$ID" ] || sleep 10
  [ $(( $(date +%s) - T0 )) -gt 3600 ] && { say "no Mac within an hour"; exit 1; }
done
say "run $ID got a Mac after $(( $(date +%s) - T0 )) s"
for id in "${RUNS[@]}"; do [ "$id" = "$ID" ] || gh run cancel "$id" -R "$R" >/dev/null 2>&1; done
LAST=""
while true; do
  J="$(gh api "repos/$R/actions/runs/$ID/jobs" -q '.jobs[0]|([.steps[]|select(.name=="Attach the results")|.status][0]//"none")+"|"+.status+"|"+([.steps[]|select(.status=="in_progress")|.name][0]//"")' 2>/dev/null)"
  now="${J##*|}"
  [ -n "$now" ] && [ "$now" != "$LAST" ] && { say "$now"; LAST="$now"; }
  case "$J" in completed*|*"|completed|"*) break;; esac
  sleep 8
done
rm -rf "$OUT"; mkdir -p "$OUT"
gh run download "$ID" -R "$R" -n results -D "$OUT" || { say "no results attached"; exit 1; }
say "results after $(( $(date +%s) - T0 )) s"
gh api "repos/$R/actions/runs/$ID/jobs" -q '.jobs[0].steps[]|select(.completed_at!=null and .conclusion!="skipped")|"  \(((.completed_at|fromdate)-(.started_at|fromdate))) s  \(.name): \(.conclusion)"'
python3 "$(dirname "$0")/../sim/quick_summary.py" "$OUT"
cat "$OUT"/*.log > "$OUT/all.txt"
python3 "$(dirname "$0")/../sim/read_autotest.py" "$OUT/all.txt" "$OUT/pictures" >/dev/null 2>&1
echo "pictures: $(ls "$OUT/pictures" 2>/dev/null | wc -l) in $OUT/pictures"
