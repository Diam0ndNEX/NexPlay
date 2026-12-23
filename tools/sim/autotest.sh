#!/usr/bin/env bash
# NexPlay 9.7.3: plays every game in the simulator's library for a while and prints what happened, so a Simulator run
# tests every engine on its own (no MobAI needed). Run by build_sim.sh after it copied the test games in.
# Per game: start NexPlay with -NexAutoPlay <id>, wait, take a screenshot, print the game log lines it
# wrote, whether NexPlay is still running and any CRASH line, then restart NexPlay for the next game.
# Screenshots are printed as small JPEGs in base64 between "NEXSHOT <name>" and "NEXSHOT END" lines, so they can be
# read back from the build log (Claude decodes them).
# Usage: autotest.sh <simulator udid> [seconds per game]
set -uo pipefail
UDID="$1"
SECONDS_PER_GAME="${2:-45}"
BUNDLE=com.nexplay.app
WORK="$(mktemp -d)"

log() { echo "[autotest] $*"; }

DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)" || { log "NexPlay is not installed"; exit 1; }
LIB="$DATA/Library/Application Support/NexPlay/library.json"
GAMELOG="$DATA/Library/Caches/NexPlay-game.log"
APPLOG="$DATA/Library/Caches/NexPlay-app.log"

# 9.7.6: simulator apps are processes of the Mac, so look for NexPlay's binary inside this simulator's folder
# (launchctl inside the simulator gave false "not running" results).
running() { pgrep -f "$UDID.*/NexPlay.app/NexPlay" >/dev/null 2>&1; }
restart() { # [game id to start]
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  sleep 1
  if [ -n "${1:-}" ]; then
    xcrun simctl launch "$UDID" "$BUNDLE" -NexAutoPlay "$1" >/dev/null || log "launch failed"
  else
    xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null || log "launch failed"
  fi
  sleep 6
}
size_of() { [ -f "$1" ] && wc -c < "$1" | tr -d ' ' || echo 0; }

# No onboarding or What's New sheet over the library: they would hold back the play links.
WHATS_NEW="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$(dirname "$0")/../../NexPlay/WhatsNewView.swift" | head -1)"
xcrun simctl spawn "$UDID" defaults write "$BUNDLE" onboarding7Seen -bool YES
xcrun simctl spawn "$UDID" defaults write "$BUNDLE" whatsNewSeen -string "$WHATS_NEW"

restart
# The test games are imported at the first launch: wait for them.
for _ in $(seq 1 90); do
  COUNT="$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]));g=d if isinstance(d,list) else d.get('games',[]);print(len(g))" "$LIB" 2>/dev/null || echo 0)"
  [ "${COUNT:-0}" -ge "${NEXPLAY_AUTOTEST_MIN_GAMES:-1}" ] && sleep 8 && break
  sleep 2
done
python3 - "$LIB" > "$WORK/games.tsv" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
games = d if isinstance(d, list) else d.get('games', [])
for g in games:
    print('%s\t%s\t%s' % (g.get('id'), g.get('engine'), g.get('name')))
PY
# 11.2.0: only the games asked for (a pattern for name or engine, for example "XP|VX|Godot").
if [ -n "${NEXPLAY_GAMES:-}" ]; then grep -iE "$NEXPLAY_GAMES" "$WORK/games.tsv" > "$WORK/some.tsv" || true; mv "$WORK/some.tsv" "$WORK/games.tsv"; fi
log "library: $(wc -l < "$WORK/games.tsv" | tr -d ' ') game(s)"

PASS=0; FAIL=0
while IFS=$'\t' read -r ID ENGINE NAME; do
  [ -n "$ID" ] || continue
  log "=== $NAME ($ENGINE)"
  # Started by a launch argument (SimTestGames.autoPlayID): simctl openurl stops at "Open in NexPlay?".
  touch "$WORK/start-$ID"
  # 9.8.6: the CI simulator itself sometimes shuts down (tour7: every game after Plonky "launch failed: Shutdown").
  if xcrun simctl list devices | grep "$UDID" | grep -q Shutdown; then
    log "simulator was shut down; booting it again"
    xcrun simctl boot "$UDID" 2>&1 | tail -1
    xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || sleep 20
  fi
  restart "$ID"
  A0="$(size_of "$APPLOG")"
  # 11.1.0: the Ruby core needs longer for its first picture (9 s showed VX Ace black).
  case "$ENGINE" in rpgXP|rpgVX|rpgVXAce) [ "$SECONDS_PER_GAME" -lt 25 ] && sleep $((25 - SECONDS_PER_GAME));; esac
  sleep "$SECONDS_PER_GAME"
  SHOT="$WORK/shot.png"
  if xcrun simctl io "$UDID" screenshot "$SHOT" >/dev/null 2>&1; then
    sips -Z 480 -s format jpeg -s formatOptions 45 "$SHOT" --out "$WORK/shot.jpg" >/dev/null 2>&1
    echo "NEXSHOT $NAME"
    base64 -i "$WORK/shot.jpg" | tr -d '\n' | fold -w 4000
    echo
    echo "NEXSHOT END"
  fi
  STATE=ok
  if ! running; then STATE="NOT RUNNING (crashed or closed)"; fi
  log "state: $STATE"
  if [ "$STATE" != ok ]; then
    # 9.7.5: the newest crash report of NexPlay (simulator crashes land in the Mac's DiagnosticReports).
    REPORT="$(ls -t "$HOME"/Library/Logs/DiagnosticReports/NexPlay*.ips 2>/dev/null | head -1)"
    if [ -n "$REPORT" ] && [ "$REPORT" -nt "$WORK/games.tsv" ] && [ "$REPORT" != "${LAST_REPORT:-}" ]; then
      LAST_REPORT="$REPORT"
      log "crash report $(basename "$REPORT"):"
      python3 "$(dirname "$0")/crash_summary.py" "$REPORT" 2>&1 | sed 's/^/    /'
    else
      log "no new crash report (closed by the system, or the screenshot came after a clean exit)"
    fi
    log "last app log lines:"
    tail -c +"$((A0 + 1))" "$APPLOG" 2>/dev/null | tail -n 12 | sed 's/^/    app: /'
  fi
  log "game log:"
  # Each web game session starts a new game log (GameLog.init moves the old one aside); XP/VX/Ace and EasyRPG
  # don't write one, so only a log newer than this game's start counts.
  if [ -f "$GAMELOG" ] && [ "$GAMELOG" -nt "$WORK/start-$ID" ]; then
    tail -n 40 "$GAMELOG" 2>/dev/null | sed 's/^/    /'
  fi
  NEWAPP="$(tail -c +"$((A0 + 1))" "$APPLOG" 2>/dev/null)"
  echo "$NEWAPP" | grep -iE "CRASH|error|failed|launch guard|mkxp|ruby|bench:" | tail -n 15 | sed 's/^/    app: /'
  if [ "$STATE" = ok ] && ! echo "$NEWAPP" | grep -q "CRASH"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fi
done < "$WORK/games.tsv"
log "done: $PASS still running, $FAIL crashed or closed"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
rm -rf "$WORK"
exit 0
