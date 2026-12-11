#!/usr/bin/env bash
# Repeatable performance scenarios (same seed, same autopilot, same start):
#   tools/bench_suite.sh <label> [scenario...]
# Scenarios: cpu_heat1 cpu_swarm render_cold render_swarm (default: these four);
# also cpu_sky, cpu_tourney (battle / Sky Tournament, CPU + static memory) and
# render_tourney (Sky Tournament draw calls + video memory).
# CPU runs are headless (scripts + physics + audio, no rendering); render runs
# use the Mobile renderer on software Vulkan under Xvfb – their frame times are
# NOT device numbers (no GPU here), but draw calls, primitives, memory and
# where the hitches fall are comparable before/after.
# Output: build/bench/<label>_<scenario>.txt
cd "$(dirname "$0")/.."
label=${1:?label}; shift
mkdir -p build/bench
scen=("$@"); [[ ${#scen[@]} -eq 0 ]] && scen=(cpu_heat1 cpu_swarm render_cold render_swarm)
common=(--bot --seed=5 --bench --nobust --notutorial --save=user://bench_save.json)
for s in "${scen[@]}"; do
  out=build/bench/${label}_${s}.txt
  case $s in
    cpu_heat1)   timeout 1200 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --heat=1 --quit-after=90 "${common[@]}" ;;
    cpu_swarm)   timeout 1200 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --scenario=swarm --quit-after=60 "${common[@]}" ;;
    render_cold) timeout 2400 xvfb-run -a -s "-screen 0 1280x720x24" godot --rendering-method mobile --resolution 960x540 --fixed-fps 30 res://scenes/main.tscn -- --play --heat=1 --quit-after=40 "${common[@]}" ;;
    render_swarm) timeout 2400 xvfb-run -a -s "-screen 0 1280x720x24" godot --rendering-method mobile --resolution 960x540 --fixed-fps 30 res://scenes/main.tscn -- --play --scenario=swarm --quit-after=40 "${common[@]}" ;;
    cpu_sky)     timeout 1200 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --mode=sky --quit-after=40 "${common[@]}" ;;
    cpu_tourney) timeout 1200 godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --mode=tournament --quit-after=60 "${common[@]}" ;;
    render_tourney) timeout 2400 xvfb-run -a -s "-screen 0 1280x720x24" godot --rendering-method mobile --resolution 960x540 --fixed-fps 30 res://scenes/main.tscn -- --play --mode=tournament --quit-after=40 "${common[@]}" ;;
  esac 2>&1 | grep -E "^BENCH|^PROF|^SPIKE|SCRIPT ERROR|^World \+ road graph|^CityWorld:" > "$out"
  echo "== $s"; grep -E "^BENCH|^World" "$out"
done
