#!/usr/bin/env bash
# BBT OS Android installer entry point (Termux).
# Usage (inside Termux):  bash install-termux.sh [provision options]
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
exec bash "$HERE/scripts/bbt-os-termux.sh" "$@"