#!/usr/bin/env bash
# Sky Arena bot eval: headless matches (player = bot) with ARENA_DEBUG
# knockout lines, then a summary of how cars go out.
#   tools/arena_eval.sh <label> ["seeds"] [secs]   -> build/arena/<label>_<seed>.txt
set -uo pipefail
cd "$(dirname "$0")/.."
label=$1; seeds=${2:-"3 7 11 19 23 31"}; secs=${3:-200}
mkdir -p build/arena
for s in $seeds; do
  (ARENA_DEBUG=1 timeout 900 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --bot --mode=sky \
    --seed=$s --quit-after=$secs --notutorial --save=user://scratch_save.json 2>&1 \
    | grep -E "^KO|SCRIPT ERROR" > build/arena/${label}_$s.txt) &
done
wait
python3 tools/arena_summary.py build/arena/${label}_*.txt
