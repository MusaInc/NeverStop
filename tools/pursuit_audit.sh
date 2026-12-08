#!/usr/bin/env bash
# Gameplay audit: every car through a long pursuit (escalating heat, busts
# off so the chase keeps going), the districts in rotation; headless, fixed
# 60 Hz, same seed. One BENCH run line per car + pursuit/pressure lines.
#   tools/pursuit_audit.sh <label> [seconds=150] [cars...]
# Output: build/audit/<label>.txt
cd "$(dirname "$0")/.."
label=${1:?label}; secs=${2:-150}; shift; shift || true
mkdir -p build/audit
out=build/audit/$label.txt; : > "$out"
cars=("$@")
if [[ ${#cars[@]} -eq 0 ]]; then
  cars=($(grep -m1 "const ORDER" src/vehicle/car_catalog.gd | grep -o '"[a-z_]*"' | tr -d '"'))
fi
starts=(downtown docks oldtown coast westbank)
i=0
for c in "${cars[@]}"; do
  st=${starts[$((i % ${#starts[@]}))]}; i=$((i+1))
  echo "== $c @ $st" | tee -a "$out"
  timeout 1500 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --bot --seed=5 --bench --nobust --notutorial \
    --car="$c" --start="$st" --quit-after="$secs" --save=user://audit_save.json 2>&1 \
    | grep -E "^BENCH (run|pursuit|pressure|spikes)|SCRIPT ERROR" | tee -a "$out"
done
