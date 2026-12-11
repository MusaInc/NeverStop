#!/usr/bin/env bash
# Raw frames for the App Store campaign (tools/store_campaign.py composes them).
#   tools/store_campaign_shots.sh [scene...]     (default: every scene)
# Genuine game renders under Xvfb (software Vulkan, Mobile renderer) at the
# exact store sizes, --fullres (every 3D pixel native, no dynamic scaling),
# quality High. The simulation is not frame-deterministic, so each scene
# takes many moments in one run; pick the frames in store/campaign.json.
#   clean scenes (no HUD, 4:3 2752x2064 – the iPhone frame is a crop of it)
#   hud / menu scenes (rendered per device, HUD and touch controls as shipped)
# Scratch saves (user://cmp_*.json) own every car; never the player's save.
set -euo pipefail
cd "$(dirname "$0")/.."
RAW=store/screenshots/raw
COMMON="--notutorial --quality=2 --fullres"
declare -A SCENE=(
  # name = "devices|times|args"
  [hero]="ipad13|6,8,10,12,14,16,18,20,22,24|--play --bot --heat=2 --car=halcyon --cam=cinema --clean --time=18.6 --seed=11 --save=user://cmp_hero.json"
  [chaos]="ipad13|8,10,12,14,16,18,20,22,24,26|--play --bot --heat=5 --scenario=swarm --car=warden --cam=cinema --clean --time=16.5 --seed=7 --save=user://cmp_chaos.json"
  [coast]="ipad13|8,11,14,17,20|--play --bot --heat=2 --car=scout --clean --start=coast --time=19.2 --seed=4 --save=user://cmp_night.json"
  [rain]="ipad13|8,11,14,17,20|--play --bot --heat=3 --car=marlin --clean --weather=rain --time=21.5 --seed=5 --save=user://cmp_night.json"
  [tourney]="ipad13|14,18,22,26,30|--play --bot --mode=tournament --quick --car=brute --clean --seed=4 --save=user://cmp_kit.json"
  [tsurvive]="iphone69,ipad13|8,10,12,14|--play --bot --touch --mode=tournament --quick --round=1 --car=vanta --seed=21 --save=user://cmp_kit.json"
  [chase]="iphone69,ipad13|10,12,14,16,18,20,22|--play --bot --touch --heat=4 --car=stiletto --time=17.8 --seed=3 --save=user://cmp_chase.json"
  [heat]="iphone69,ipad13|14,17,20,23,26|--play --bot --touch --heat=6 --scenario=swarm --car=marlin --time=22.0 --seed=9 --save=user://cmp_night.json"
  [kit]="iphone69,ipad13|10|--menu=garage --garage-tab=workshop --time=12 --seed=1 --save=user://cmp_kit.json"
  [garage]="iphone69,ipad13|10|--menu=garage --time=12 --seed=1 --save=user://cmp_garage.json"
)
size() { [[ $1 == iphone69 ]] && echo 2868x1320 || echo 2752x2064; }
render() {  # scene device
  local name=$1 dev=$2 spec=${SCENE[$1]} res
  IFS='|' read -r _ times args <<<"$spec"
  res=$(size "$dev"); local w=${res%x*} h=${res#*x}
  mkdir -p "$RAW/$dev"
  rm -f "$RAW/$dev/${name}"_*.png
  # shellcheck disable=SC2086
  timeout 5400 xvfb-run -a -s "-screen 0 $((w + 64))x$((h + 64))x24" godot --rendering-method mobile --resolution "$res" \
    --fixed-fps 30 -- --shot="$PWD/$RAW/$dev/${name}.png" --shot-at="$times" $args $COMMON 2>&1 \
    | grep -E "SCREENSHOT|SCRIPT ERROR" | sed "s|.*/raw/||" || true
}
want=("$@"); [[ ${#want[@]} -eq 0 ]] && want=("${!SCENE[@]}")
for name in "${want[@]}"; do
  IFS='|' read -r devs _ _ <<<"${SCENE[$name]}"
  for dev in ${devs//,/ }; do
    render "$name" "$dev" &
    while (( $(jobs -rp | wc -l) >= ${JOBS:-3} )); do wait -n; done
  done
done
wait
