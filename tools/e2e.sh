#!/bin/sh
# End-to-end test: build the .qplug, start the fake Apple TV, and run the
# plugin against it in the fake Q-SYS environment.
# Needs LuaSocket (apt install lua-socket) and Python with
#   pip install cryptography "srptools<2" pyatv==0.18.0 dnslib
# Set PYTHON to that interpreter (default: python3). E2E_VERBOSE=1 shows the
# plugin's debug output.
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
PYTHON=${PYTHON:-python3}
PORT=${E2E_PORT:-49999}
MDNS_PORT=${E2E_MDNS_PORT:-49998}
AIRPLAY_PORT=${E2E_AIRPLAY_PORT:-49997}
"$REPO/tools/build_qplug.sh"
WORK=$(mktemp -d)
cd "$WORK"
"$PYTHON" "$REPO/tests/e2e/fake_atv.py" --port "$PORT" --mdns-port "$MDNS_PORT" --airplay-port "$AIRPLAY_PORT" > fake.log 2>&1 &
FAKE=$!
trap 'kill $FAKE 2>/dev/null; rm -rf "$WORK"' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do
  grep -q READY fake.log 2>/dev/null && break
  sleep 0.5
done
if ! grep -q READY fake.log; then cat fake.log; exit 1; fi
lua5.3 "$REPO/tests/e2e/run.lua" "$REPO" "$WORK/fake.log" "$MDNS_PORT" "$AIRPLAY_PORT"
