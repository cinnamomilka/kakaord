#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
"$ROOT/scripts/vm-build.sh"
"$ROOT/scripts/vm-run.sh" '
set -e
pkill -f "/Kakaord.app/Contents/MacOS/Kakaord" 2>/dev/null || true
rm -rf /tmp/kakaord-run
mkdir -p /tmp/kakaord-run
ditto /Users/milena/kakaord/build/Kakaord.app /tmp/kakaord-run/Kakaord.app
open /tmp/kakaord-run/Kakaord.app
sleep 3
pgrep -fl "/Kakaord.app/Contents/MacOS/Kakaord"
printf "\n--- log ---\n"
tail -30 /Users/milena/Library/Logs/Kakaord.log 2>/dev/null || true
'
