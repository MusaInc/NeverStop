#!/usr/bin/env bash
# Full-resolution look comparison (perf pass 2026-12): the same moments (same
# seed, fixed 30 fps, autopilot, no HUD, native 3D resolution) rendered with
# each post look, Mobile renderer under Xvfb. Output: build/compare/looks/.
#   tools/look_compare.sh [WxH] [quality]
set -euo pipefail
cd "$(dirname "$0")/.."
res=${1:-1920x886}; q=${2:-1}
w=${res%x*}; h=${res#*x}
out=build/compare/looks; mkdir -p $out
declare -A SCENES=(
  [day]="6,9 --play --bot --heat=2 --time=13 --weather=clear --seed=7"
  [rain]="6,9 --play --bot --heat=2 --time=21.5 --weather=rain --seed=7"
  [tourney]="14,18 --play --bot --mode=tournament --quick --time=17 --seed=4"
)
for scene in day rain tourney; do
  times=${SCENES[$scene]%% *}; args=${SCENES[$scene]#* }
  for look in crisp clean cinematic; do
    timeout 1800 xvfb-run -a -s "-screen 0 $((w + 64))x$((h + 64))x24" godot --rendering-method mobile --resolution "$res" \
      --fixed-fps 30 -- --shot="$PWD/$out/${scene}_q${q}_${look}.png" --shot-at="$times" $args \
      --look=$look --quality=$q --clean --fullres --notutorial --save=user://look_compare.json 2>&1 \
      | grep -E "SCREENSHOT|SCRIPT ERROR" | sed 's|.*/looks/||' || true
  done
done
