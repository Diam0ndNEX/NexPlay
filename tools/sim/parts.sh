#!/usr/bin/env bash
# NexPlay 11.2.0: the Simulator tests, one part per call, so a test run only does what is needed (quick-test.yml gives
# every part its own step and time limit). build_sim.sh must have built the app before.
# Usage: parts.sh <part>      with MOBAI_SIM_UDID = the booted simulator
#   prepare   install NexPlay and put the test games in
#   checks    the checks inside the app (SimChecks.swift); NEXPLAY_CHECKS="downloads spotlight backup macros intents"
#   games     play the test games; NEXPLAY_GAMES=<pattern> only those, NEXPLAY_AUTOTEST_SECONDS each
#   look      the main screens in light mode        tour   every screen
#   ipad      every screen on an iPad               side   the main screens on an iPad on its side
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
DD="$ROOT/DerivedData"
APP="$DD/Build/Products/Debug-iphonesimulator/NexPlay.app"
test -d "$APP" || { echo "::error::no NexPlay.app: run tools/sim/build_sim.sh first"; exit 1; }
: "${MOBAI_SIM_UDID:?}"
EXTRA=()
if [ -d "$APP/Frameworks/MkxpCore.framework" ]; then
  EXTRA+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG NEXPLAY_MKXP" "GCC_PREPROCESSOR_DEFINITIONS=DEBUG=1 NEXPLAY_MKXP=1")
fi

# 9.7.1: test games for every engine, put into the app's Documents before MobAI shares the simulator
# (NexPlay imports them once at launch, SimTestGames.swift). Installing here keeps the data when mobai-ci
# installs the same app again. Failures only skip the test games.
put_test_games() {
  bash tools/sim/make_test_games.sh "$ROOT/build/sim-testgames" || return 1
  # Only checks asked for: five small games are enough (importing all twelve took two minutes).
  if [ "${PARTS:-}" = " checks " ]; then
    find "$ROOT/build/sim-testgames" -mindepth 1 -maxdepth 1 -type d ! -name "Bench Twine" ! -name "Bench Harlowe" ! -name "Bench Flash" ! -name "Bench VX Ace" ! -name "*MZ*" ! -name "Community*" -exec rm -rf {} +
  fi
  xcrun simctl bootstatus "$MOBAI_SIM_UDID" -b >/dev/null || return 1
  xcrun simctl install "$MOBAI_SIM_UDID" "$APP" || return 1
  local data
  data="$(xcrun simctl get_app_container "$MOBAI_SIM_UDID" com.nexplay.app data)" || return 1
  # A rebuild on a live simulator: the games were imported already.
  if [ -f "$data/Documents/NexPlayTestGames/.imported" ]; then
    echo "==> test games already imported"
    return 0
  fi
  rm -rf "$data/Documents/NexPlayTestGames"
  mkdir -p "$data/Documents"
  cp -R "$ROOT/build/sim-testgames" "$data/Documents/NexPlayTestGames" || return 1
  echo "==> test games copied into the simulator"
}
# 11.0.0: when the app log says the main thread is stuck, take a stack sample at once (where is it stuck?).
watch_freezes() { # folder for the samples
  local dir="$1"
  # No subshell of its own: the caller's kill must end the loop, or it keeps the CI step open for ever.
  local last="" taken=0 box now pid
    while [ $taken -lt 3 ]; do
      sleep 2
      box="$(xcrun simctl get_app_container "$MOBAI_SIM_UDID" com.nexplay.app data 2>/dev/null)" || continue
      now="$(grep -c 'has not answered' "$box/Library/Caches/NexPlay-app.log" 2>/dev/null || true)"
      [ -n "$last" ] || last="${now:-0}"
      if [ "${now:-0}" -gt "$last" ]; then
        pid="$(pgrep -f "NexPlay.app/NexPlay( |$)" | head -1)"
        [ -n "$pid" ] || echo "[tour] main thread stuck, but NexPlay's process was not found"
        if [ -n "$pid" ]; then
          sample "$pid" 2 -file "$dir/stack.txt" >/dev/null 2>&1
          echo "[tour] main thread stuck, stack sample:"
          awk '/Call graph:/{on=1} /Total number in stack/{exit} on' "$dir/stack.txt" | sed 's/^[ +!:|]*//' | head -260 | cut -c1-170 | sed 's/^/[tour]   /'
          taken=$((taken + 1))
        fi
      fi
      last="${now:-0}"
    done
}

# 9.8.0: the UI tour (tools/sim/UITour): a screenshot of every main screen, printed like the autotest's.
run_tour() {
  local dir="$ROOT/build/tour"
  rm -rf "$dir"; mkdir -p "$dir"
  touch "$ROOT/build/tour-start"; sleep 1
  watch_freezes "$dir" &
  local watcher=$!
  local seen
  seen="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' NexPlay/WhatsNewView.swift | head -1)"
  TEST_RUNNER_NEXPLAY_TOUR_DIR="$dir" TEST_RUNNER_NEXPLAY_WHATSNEW="$seen" \
  xcodebuild test -project NexPlay.xcodeproj -scheme NexPlay -configuration Debug \
    -destination "id=$MOBAI_SIM_UDID" -derivedDataPath "$DD" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 1800 -maximum-test-execution-time-allowance 2400 \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
    -only-testing:NexPlayUITests/NexPlayUITour/${TOUR_TEST:-testTour} \
    "${EXTRA[@]}" 2>&1 | grep --line-buffered -E "\[tour\]|error:|failed|passed|Test Case|Assertion|crash|timed out|TEST (SUCCEEDED|FAILED)"
  kill $watcher 2>/dev/null || true
  # 9.8.3: when NexPlay stopped during the tour, its crash report and the end of the app log.
  local report data
  sleep 8  # the report is written a moment after the crash
  report="$(ls -t "$HOME"/Library/Logs/DiagnosticReports/NexPlay*.ips 2>/dev/null | head -1)"
  if [ -n "$report" ] && [ "$report" -nt "$ROOT/build/tour-start" ]; then
    echo "[tour] crash report $(basename "$report"):"
    python3 tools/sim/crash_summary.py "$report" 2>&1 | sed 's/^/[tour]   /'
  fi
  # Why did it close? 11.0.0: the graphics host of the CI simulator can die and take NexPlay with it.
  ls -t "$HOME"/Library/Logs/DiagnosticReports 2>/dev/null | head -4 | sed 's/^/[tour] report file: /'
  xcrun simctl spawn "$MOBAI_SIM_UDID" log show --last 25m --style compact \
    --predicate 'eventMessage CONTAINS "SimMetalHost" OR (process == "SpringBoard" AND eventMessage CONTAINS "com.nexplay.app" AND (eventMessage CONTAINS[c] "exited" OR eventMessage CONTAINS[c] "terminat" OR eventMessage CONTAINS[c] "crash"))' \
    2>/dev/null | grep -v "^Timestamp" | cut -c1-260 | tail -12 | sed 's/^/[tour] system: /'
  data="$(xcrun simctl get_app_container "$MOBAI_SIM_UDID" com.nexplay.app data 2>/dev/null)"
  [ -n "$data" ] && tail -n 25 "$data/Library/Caches/NexPlay-app.log" 2>/dev/null | sed 's/^/[tour] app: /'
  for f in "$dir"/*.png; do
    [ -f "$f" ] || continue
    sips -Z 560 -s format jpeg -s formatOptions 50 "$f" --out "$f.jpg" >/dev/null 2>&1 || continue
    echo "NEXSHOT tour-${TOUR_PREFIX:-}$(basename "$f" .png)"
    base64 -i "$f.jpg" | tr -d '\n' | fold -w 4000
    echo
    echo "NEXSHOT END"
  done
}

# 11.0.0: the same tour on an iPad Pro. Pictures are named tour-ipad-NN-<screen>, tour-side-NN-<screen> on its side.
run_ipad_tour() { # tour | side
  local type runtime
  type="$(xcrun simctl list devicetypes -j | python3 -c 'import json,sys; l=[d["identifier"] for d in json.load(sys.stdin)["devicetypes"] if "iPad Pro" in d["name"] and "13" in d["name"]]; print(l[-1] if l else "")')"
  runtime="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; l=[r["identifier"] for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and "iOS" in r["name"]]; print(l[-1] if l else "")')"
  [ -n "$type" ] && [ -n "$runtime" ] || return 1
  local phone="$MOBAI_SIM_UDID" ok=0
  xcrun simctl shutdown "$phone" || true  # two simulators at once were too much for the runner
  MOBAI_SIM_UDID="$(xcrun simctl create NexPad "$type" "$runtime")" || { MOBAI_SIM_UDID="$phone"; return 1; }
  xcrun simctl boot "$MOBAI_SIM_UDID" || true
  put_test_games || ok=1
  if [ "$1" = side ]; then
    TOUR_TEST=testLook TOUR_PREFIX=side- TEST_RUNNER_NEXPLAY_TOUR_LANDSCAPE=1 TEST_RUNNER_NEXPLAY_TOUR_THEME=dark run_tour || ok=1
  else
    TOUR_PREFIX=ipad- TEST_RUNNER_NEXPLAY_TOUR_LANDSCAPE=0 run_tour || ok=1
  fi
  xcrun simctl shutdown "$MOBAI_SIM_UDID" || true
  MOBAI_SIM_UDID="$phone"
  xcrun simctl boot "$phone" || true
  return $ok
}

# 11.1.0: whole features checked inside the app. 11.2.0: each group is its own start of NexPlay with its own limit, so a
# simulator whose graphics driver hangs (it does, inside Metal) costs one minute and one retry, not all later checks.
run_checks() {
  python3 tools/sim/check_server.py 8791 > build/check-server.txt 2>&1 &
  local server=$! log group try from bad=0 state
  sleep 1
  xcrun simctl terminate "$MOBAI_SIM_UDID" com.nexplay.app >/dev/null 2>&1 || true
  log="$(xcrun simctl get_app_container "$MOBAI_SIM_UDID" com.nexplay.app data)/Library/Caches/NexPlay-app.log"
  # The test games are imported at the first start; the checks need them.
  xcrun simctl spawn "$MOBAI_SIM_UDID" defaults write com.nexplay.app onboarding7Seen -bool YES
  xcrun simctl launch "$MOBAI_SIM_UDID" com.nexplay.app >/dev/null || true
  local lib want
  lib="$(dirname "$log")/../Application Support/NexPlay/library.json"
  want="$(find build/sim-testgames -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  for _ in $(seq 1 60); do
    [ "$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]));print(len(d if isinstance(d,list) else d.get('games',[])))" "$lib" 2>/dev/null || echo 0)" -ge "$want" ] && break
    sleep 1
  done
  sleep 3
  for group in ${NEXPLAY_CHECKS:-downloads spotlight backup macros intents}; do
    state="no answer"
    for try in 1 2; do
      from=$(wc -c < "$log" 2>/dev/null || echo 0)
      xcrun simctl terminate "$MOBAI_SIM_UDID" com.nexplay.app >/dev/null 2>&1 || true
      xcrun simctl launch "$MOBAI_SIM_UDID" com.nexplay.app -NexChecks http://127.0.0.1:8791 -NexCheckPart "$group" >/dev/null || true
      for _ in $(seq 1 60); do
        sleep 1
        tail -c +$((from + 1)) "$log" 2>/dev/null | grep -q "check: finished" && { state=done; break; }
      done
      tail -c +$((from + 1)) "$log" 2>/dev/null | grep -E "check:|download|CRASH|freeze" | sed "s/^/[checks] /"
      [ "$state" = done ] && break
      echo "[checks] $group: not finished after 60 s (try $try)"
    done
    [ "$state" = done ] || bad=1
  done
  grep "\[server\]" build/check-server.txt | tail -n 12 | sed 's/^/[checks] /'
  kill $server 2>/dev/null || true
  xcrun simctl terminate "$MOBAI_SIM_UDID" com.nexplay.app >/dev/null 2>&1 || true
  return $bad
}

case "${1:-}" in
  prepare) put_test_games ;;
  checks) run_checks ;;
  games) NEXPLAY_AUTOTEST_MIN_GAMES="$(find build/sim-testgames -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" \
    bash tools/sim/autotest.sh "$MOBAI_SIM_UDID" "${NEXPLAY_AUTOTEST_SECONDS:-9}" ;;
  look) TOUR_TEST=testLook TOUR_PREFIX=light- run_tour ;;
  tour) run_tour ;;
  ipad) run_ipad_tour tour ;;
  side) run_ipad_tour side ;;
  *) echo "parts.sh: unknown part '${1:-}'"; exit 1 ;;
esac
