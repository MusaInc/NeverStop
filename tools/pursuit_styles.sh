#!/usr/bin/env bash
# Police AI evaluation: the autopilot drives each player style at each heat
# (busts off; "would-bust" counts the busts that would have happened).
#   tools/pursuit_styles.sh <label> [secs=60] ["heats"="1 3 6"] ["styles"=all] ["seeds"="5"]
# Output: build/ai/<label>_<style>_h<heat>_s<seed>.txt + build/ai/<label>_summary.txt
# Runs JOBS (default 2) at a time, headless, fixed 60 Hz.
cd "$(dirname "$0")/.."
label=${1:?label}; secs=${2:-60}; heats=${3:-"1 3 6"}
styles=${4:-"default casual drifter rammer nos erratic looper slow"}; seeds=${5:-"5"}
mkdir -p build/ai
run() {  # style heat seed
  local st=$1 h=$2 sd=$3 out=build/ai/${label}_${1}_h${2}_s${3}.txt sarg=()
  [[ $st != default ]] && sarg=(--style="$st")
  timeout 900 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --bot "${sarg[@]}" --heat="$h" --seed="$sd" \
    --quit-after="$secs" --bench --nobust --notutorial --save=user://bench_save.json 2>&1 \
    | grep -E "^BENCH|SCRIPT ERROR|^ERROR" > "$out"
}
for sd in $seeds; do for h in $heats; do for st in $styles; do
  run "$st" "$h" "$sd" &
  while (( $(jobs -rp | wc -l) >= ${JOBS:-2} )); do wait -n; done
done; done; done
wait
python3 tools/pursuit_styles_summary.py "$label" > "build/ai/${label}_summary.txt"
cat "build/ai/${label}_summary.txt"
