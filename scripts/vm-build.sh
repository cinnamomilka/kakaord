#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
"$ROOT/scripts/vm-sync.sh"
"$ROOT/scripts/vm-run.sh" 'cd /Users/milena/kakaord && make clean all'
