#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

export DISPLAY=:99
Xvfb "$DISPLAY" -screen 0 1280x800x24 &
xvfb_pid=$!
trap 'wineserver -k >/dev/null 2>&1 || true; kill "$xvfb_pid" >/dev/null 2>&1 || true; wait "$xvfb_pid" >/dev/null 2>&1 || true' EXIT
sleep 2

wine /opt/ltspice/LTspice.exe -ascii -b 'Z:\home\ltspice\bootstrap.cir' &
ltspice_pid=$!

window=""
for _ in $(seq 1 40); do
  window=$(xdotool search --name 'Anonymously Share LTspice Usage Data' 2>/dev/null \
    | head -1 || true)
  [[ -n "$window" ]] && break
  sleep 0.5
done
[[ -n "$window" ]] || { echo 'LTspice telemetry choice did not appear' >&2; exit 1; }

xdotool mousemove --window "$window" 32 101 click 1
xdotool mousemove --window "$window" 375 166 click 1
wait "$ltspice_pid"

readonly settings="$HOME/.wine/drive_c/users/ltspice/AppData/Roaming/LTspice.ini"
grep -F 'CaptureAnalytics=false' "$settings" >/dev/null
grep -F "LTspice ${LTSPICE_VERSION} for Windows" "$HOME/bootstrap.log" >/dev/null
rm -f "$HOME/bootstrap.cir" "$HOME/bootstrap.log" "$HOME/bootstrap.raw"

