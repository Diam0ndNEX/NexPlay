#!/bin/bash
# NexPlay 7.1.1: everything added to the unsigned NexPlay.app after the Xcode build, before signing and zipping.
# build.yml calls only this script, so new parts don't need a new workflow file.
#   - 8.0.0: the Windows engine's app resources (vendor/bcd-engine from tools/windows/fetch_engine.sh; merge_engine.sh)
#   - EasyRPG Player's libretro core (tools/easyrpg/fetch_easyrpg.sh)
# Usage: package_extras.sh <path to NexPlay.app>   (GH_TOKEN for downloads; NEXPLAY_WINDOWS=1 when the engine is in)
set -euo pipefail
APP="$1"
DIR="$(cd "$(dirname "$0")/../.." && pwd)"
bash "$DIR/tools/windows/merge_engine.sh" "$APP"
bash "$DIR/tools/easyrpg/fetch_easyrpg.sh" "$APP"
# 8.6.4: helper memory extension (BCD's MadeiraMemoryHost): get-task-allow only, written like the JIT helper's.
HOST="$APP/PlugIns/NexPlayMemoryHost.appex"
if [ -f "$HOST/NexPlayMemoryHost" ]; then
  ldid -S"$DIR/NexPlayMemoryHost/NexPlayMemoryHost.entitlements" "$HOST/NexPlayMemoryHost"
  echo "Entitlements in the memory helper:"
  ldid -e "$HOST/NexPlayMemoryHost"
else
  echo "::warning::The memory helper is missing from the app (helper memory won't work)"
fi
# 12.0.0: NexPlay's own JIT connection.
TUNNEL="$APP/PlugIns/NexPlayTunnel.appex"
if [ -f "$TUNNEL/NexPlayTunnel" ]; then
  ldid -S"$DIR/NexPlayTunnel/NexPlayTunnel.entitlements" "$TUNNEL/NexPlayTunnel"
  echo "Entitlements in the JIT connection:"
  ldid -e "$TUNNEL/NexPlayTunnel"
else
  echo "::warning::The JIT connection is missing from the app (JIT then needs LocalDevVPN)"
fi
