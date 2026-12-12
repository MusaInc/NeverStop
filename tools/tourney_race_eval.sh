#!/usr/bin/env bash
# Sky Tournament round-1 bot evaluation: falls and stall resets per obstacle,
# qualifying times, for a few seeds run side by side (headless, 60 Hz).
#   tools/tourney_race_eval.sh <label> ["seeds"="7 11 23"] [secs=200]
# Output: build/tourney/<label>_s<seed>.log + a summary on stdout.
cd "$(dirname "$0")/.."
label=${1:?label}; seeds=${2:-"7 11 23"}; secs=${3:-200}
mkdir -p build/tourney
for s in $seeds; do
  timeout 900 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --bot --mode=tournament --quick \
    --seed="$s" --tlog --tlog-all --quit-after="$secs" --notutorial --save=user://scratch_save.json 2>&1 \
    | grep -E "^TLOG|SCRIPT ERROR" > "build/tourney/${label}_s${s}.log" &
done
wait
python3 tools/tourney_race_summary.py build/tourney "$label" $seeds
