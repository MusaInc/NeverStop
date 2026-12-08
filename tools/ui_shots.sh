#!/usr/bin/env bash
# Every interface in one run, tiled into a sheet (before/after the UI work).
#   tools/ui_shots.sh <label> [only,list] [extra args...]
# Output: screenshots/ui_<label>/*.png + screenshots/ui_<label>_sheet.png
# Desktop render (Mobile renderer, software Vulkan under Xvfb) – layout and
# look, not device frame rate. Add --resolution WxH via RES=... (default
# 1280x590, an iPhone-like 19.5:9 landscape).
set -euo pipefail
cd "$(dirname "$0")/.."
label=$1; only=${2:-}; shift $(( $# > 1 ? 2 : 1 ))
out="$PWD/screenshots/ui_$label"
rm -rf "$out"; mkdir -p "$out"
res=${RES:-1280x590}
extra=()
[ -n "$only" ] && extra+=(--uicap-only="$only")
timeout 1500 xvfb-run -a -s "-screen 0 1600x1000x24" godot --rendering-method mobile --resolution "$res" \
  -- --uicap="$out" --seed=5 --notutorial --save=user://uicap_save.json "${extra[@]}" "$@" 2>&1 \
  | grep -E "UICAP|SCRIPT ERROR|^ERROR" | grep -v leaked || true
python3 tools/grid_sheet.py screenshots/ui_${label}_sheet.png "$out"/*.png
