class_name AmbushPlanner
extends RefCounted
## Forward interception (2026-12 pursuit pass): the main source of pressure
## once the heat is on is police coming at you through the windshield, not a
## queue of cars up your exhaust.
##
## Twice a second the planner predicts where the player is likely to go – the
## road graph ahead from their lane, branching at junctions, the straight-on
## way most likely – and stages units where those routes pass a junction fed
## by another road (a side street, a slip road, the far end of a connector):
## parked on the feeder 35-80 m back, out of view, lights on. Each one is
## launched against the player's ETA so it reaches the junction a beat before
## them and does one of:
##   cutoff   pulls across the lane and stops (a wall to steer round / brake for)
##   pullout  joins the road ahead of the player in their direction and boxes
##            them (sits in front, moves across them), with a tail unit ramming
##   tbone    times its arrival to meet the player at the junction (the hit
##            that spins you out if you don't brake, swerve or turn off)
##   oncoming no junction to use (bridge, long straight): a unit far up the road
##            in the opposite lane swings across into the player's lane
## Fairness:
##   * staged out of the camera's view, never closer than STAGE_MIN, with
##     road enough to get going before it appears;
##   * launched only if it can still arrive with its lead – too late is
##     skipped, never a surprise from nowhere; every launch is announced
##     (HUD chevron + minimap) at least WARN_MIN seconds before contact;
##   * a cap on simultaneous attacks and a cool-down between launches;
##   * a staged unit whose junction leaves the player's likely routes (they
##     turned off, U-turned) stands down and is re-used; one that missed
##     carries on as a pursuer (or is recycled out of view).

const STAGE_MIN := 85.0          # straight-line metres from the player
const PLAN_DT := 0.5
const WARN_MIN := 1.3            # s between the HUD warning and the earliest contact

var director: PursuitDirector
var net: RoadNet
var rng := RandomNumberGenerator.new()
var active: Array = []           # ambush dictionaries (see _stage)
var routes: Array = []           # predicted: [{nodes: PackedInt32Array, dist: PackedFloat32Array, p: float}]
var stats := {"staged": 0, "launched": 0, "stood_down": 0, "skipped_late": 0, "hits": 0, "near": 0, "warn_short": 0, "by_kind": {}}
## Why a staging attempt didn't happen (tuning / tests).
var fails := {}
var _plan_t := 0.0
var _cool := 3.0
var _route_nodes := {}           # node id -> min distance ahead on any predicted route


func _init(p_director: PursuitDirector) -> void:
	director = p_director
	net = p_director.net


func clear() -> void:
	for a in active:
		var u: PoliceUnit = a["unit"]
		if u and u.state.begins_with("ambush"):
			u.state = "respond"
	active.clear()
	routes.clear()
	_route_nodes.clear()
	_cool = 4.0
	stats = {"staged": 0, "launched": 0, "stood_down": 0, "skipped_late": 0, "hits": 0, "near": 0, "warn_short": 0, "by_kind": {}}
	fails = {}


## Per heat: simultaneous attacks (staged + running), routes covered, the
## cool-down between launches and the attack mix.
func tuning() -> Dictionary:
	var h: int = director.heat
	if h <= 1:
		return {"cap": 2, "routes": 1, "cool": [6.5, 9.0], "kinds": ["cutoff", "pullout", "cutoff"]}
	if h == 2:
		return {"cap": 2, "routes": 2, "cool": [4.8, 6.8], "kinds": ["cutoff", "pullout", "tbone", "cutoff"]}
	if h <= 4:
		return {"cap": 3, "routes": 3, "cool": [3.6, 5.2], "kinds": ["cutoff", "pullout", "tbone", "tbone", "oncoming"]}
	return {"cap": 4, "routes": 3, "cool": [3.0, 4.4], "kinds": ["cutoff", "pullout", "tbone", "tbone", "oncoming"]}


func running_count() -> int:
	var n := 0
	for a in active:
		if a["phase"] != "staged":
			n += 1
	return n


func is_ambusher(u: PoliceUnit) -> bool:
	return u.state.begins_with("ambush")


## Threats for the HUD and minimap: launched attacks not yet resolved.
## [{pos, eta, kind, warned_t}]
func threats() -> Array:
	var out: Array = []
	for a in active:
		var u: PoliceUnit = a["unit"]
		if a["phase"] == "go" and u.car:
			out.append({"pos": u.car.global_position, "at": a["junction_pos"], "eta": a["eta"], "kind": a["kind"]})
	return out


# ------------------------------------------------------------------ frame
func update(dt: float) -> void:
	_cool -= dt
	_plan_t -= dt
	var player := director.player
	if _plan_t <= 0.0:
		_plan_t = PLAN_DT
		_predict()
		_resolve_stale()
		_try_stage()
	for a in active.duplicate():
		_run(a, dt, player)


# ------------------------------------------------------------------ prediction
## Likely routes ahead: depth-first through the graph from the player's lane,
## up to `horizon` metres, each branch weighted (straight on is likeliest; the
## player's current steering tips it toward that side).
func _predict() -> void:
	routes.clear()
	_route_nodes.clear()
	if director._player_lane < 0:
		return
	var player := director.player
	var spd := maxf(player.speed, 12.0)
	var horizon := clampf(spd * 8.0 + 60.0, 160.0, 420.0)
	# (A player living on NOS covers more road: look further ahead.)
	var intel: PursuitIntel = director.intel
	horizon *= 1.0 + 0.35 * director.adapt(intel.nos())
	var drifty := director.adapt(intel.drift())
	var n0 := net.node_after(director._player_lane, director._player_s)
	if n0 < 0:
		return
	var d0 := maxf(0.0, net.node_s[n0] - director._player_s)
	var heading := _dir_after(n0)
	var lean := player.steer
	# A getaway gate on the clock is where they're going: routes toward it
	# are likelier (the police plan around it).
	var gate := Vector3.INF
	if director.getaway and director.getaway.has_target():
		gate = director.getaway.target
		if gate.distance_to(player.global_position) > 750.0:
			gate = Vector3.INF
	# Best-first: always extend the likeliest partial route, so the routes
	# found are the likeliest ones (a depth-first walk ran down whichever
	# branch it pushed last and often never finished straight-on).
	var stack: Array = [[n0, d0, 1.0, PackedInt32Array([n0]), PackedFloat32Array([d0]), heading]]
	var guard := 0
	while not stack.is_empty() and guard < 600 and routes.size() < 8:
		guard += 1
		var bi := 0
		for k in range(1, stack.size()):
			if float(stack[k][2]) > float(stack[bi][2]):
				bi = k
		var e: Array = stack[bi]
		stack.remove_at(bi)
		var n: int = e[0]
		var d: float = e[1]
		var p: float = e[2]
		var nodes: PackedInt32Array = e[3]
		var dists: PackedFloat32Array = e[4]
		var hd: Vector3 = e[5]
		var oe: PackedInt32Array = net.out_edges[n]
		var oc: PackedFloat32Array = net.out_cost[n]
		if d >= horizon or oe.is_empty() or p < 0.03:
			routes.append({"nodes": nodes, "dist": dists, "p": p})
			continue
		# Weight the choices: straight on, then gentle, then turns.
		var ws: Array = []
		var total := 0.0
		for k in oe.size():
			var v := oe[k]
			var dir := _dir_after(v)
			var straight := dir.dot(hd)
			if straight < -0.3:
				ws.append(0.0)  # a U-turn connector: not a likely route at speed
				continue
			var w := 0.15 + maxf(straight, 0.0) * 1.6
			# A drifter takes the corners: turns likelier.
			if straight < 0.7:
				w *= 1.0 + 1.2 * drifty
			# The way they went out of this junction before ("same escape
			# route as last time").
			w *= 1.0 + 1.6 * director.adapt(intel.habit(net.node_lane[n], net.node_lane[v]))
			# Steering already into a side: that side's turn is likelier.
			var side := hd.cross(dir).y   # > 0: the branch goes left
			if absf(lean) > 0.25 and side * -signf(lean) > 0.2:
				w *= 2.2
			if gate != Vector3.INF:
				var np := net.lane_point(net.node_lane[v], net.node_s[v])
				var tg := gate - np
				tg.y = 0.0
				if tg.length() > 1.0:
					w *= 1.0 + 1.8 * maxf(0.0, dir.dot(tg.normalized()))
			ws.append(w)
			total += w
		if total <= 0.0:
			routes.append({"nodes": nodes, "dist": dists, "p": p})
			continue
		for k in oe.size():
			if ws[k] <= 0.0:
				continue
			var v2 := oe[k]
			var nn := nodes.duplicate()
			nn.append(v2)
			var dd := dists.duplicate()
			var step := oc[k]
			if net.node_lane[v2] == net.node_lane[n]:
				step = maxf(0.01, net.node_s[v2] - net.node_s[n])
			dd.append(d + step)
			var nh := _dir_after(v2)
			stack.append([v2, d + step, p * ws[k] / total, nn, dd, nh])
	routes.sort_custom(func(a, b): return float(a["p"]) > float(b["p"]))
	for r in routes:
		var nodes: PackedInt32Array = r["nodes"]
		var dists: PackedFloat32Array = r["dist"]
		for i in nodes.size():
			var n := nodes[i]
			if not _route_nodes.has(n) or dists[i] < float(_route_nodes[n]):
				_route_nodes[n] = dists[i]


## Direction of travel just past a node (clamped inside its lane: lane_dir
## past a lane's end falls back to a fixed vector).
func _dir_after(n: int) -> Vector3:
	var l := net.node_lane[n]
	var len := net.lane_len[l]
	var s := clampf(net.node_s[n] + 4.0, minf(0.5, len * 0.5), maxf(len - 0.5, 0.0))
	if net.lane_loop[l] == 1:
		s = fposmod(net.node_s[n] + 4.0, len)
	return net.lane_dir(l, s)


## Road distance from the player to a node if it's on a predicted route.
func dist_ahead(node: int) -> float:
	return float(_route_nodes.get(node, INF))


# ------------------------------------------------------------------ staging
func _try_stage() -> void:
	var tu := tuning()
	if active.size() >= int(tu["cap"]) or _cool > 0.0:
		return
	if routes.is_empty():
		_fail("no_routes")
		return
	var player := director.player
	if player.speed < 6.0:
		_fail("slow")
		return  # crawling / stopped: no point timing an ambush
	var kinds: Array = tu["kinds"]
	var kind: String = kinds[rng.randi() % kinds.size()]
	var intel: PursuitIntel = director.intel
	# Against a drifter, meet them on the corner exit: a unit pulling out
	# ahead in their new direction.
	if kind == "tbone" and rng.randf() < 0.6 * director.adapt(intel.drift()):
		kind = "pullout"
	var spd := maxf(player.speed, 12.0)
	# Far enough to be out of view and give a fair warning, near enough that
	# the launch comes in the next few seconds; further out against a player
	# who lives on NOS (the gap closes faster).
	var reach := 1.0 + 0.35 * director.adapt(intel.nos())
	var d_min := maxf(110.0, spd * 3.2) * reach
	var d_max := maxf(d_min + 80.0, spd * 7.5 * reach + 40.0)
	var spot := {}
	if kind != "oncoming":
		var nr := mini(int(tu["routes"]), routes.size())
		# Likelier routes first, with some chance (several hypotheses covered
		# over time, not always the same one).
		var order: Array = range(nr)
		var keyed := {}
		for ri in order:
			keyed[ri] = float(routes[ri]["p"]) * rng.randf_range(0.4, 1.6)
		order.sort_custom(func(a, b): return float(keyed[a]) > float(keyed[b]))
		for ri in order:
			spot = _junction_spot(routes[ri], d_min, d_max)
			if not spot.is_empty():
				break
	if spot.is_empty():
		# Nothing to come out of (or the dice said so): head-on down the road.
		kind = "oncoming"
		spot = _oncoming_spot(d_min + 60.0, d_max + 120.0)
	if spot.is_empty():
		_fail("no_spot")
		_cool = 0.5
		return
	var u := _take_unit(spot["pos"])
	if u == null:
		_cool = 0.5
		return
	_stage(u, kind, spot)
	var c: Array = tu["cool"]
	_cool = rng.randf_range(c[0], c[1])


## A junction on the route, d_min..d_max ahead, fed by another road; the
## stage point is up that road, out of sight.
func _junction_spot(route: Dictionary, d_min: float, d_max: float) -> Dictionary:
	var nodes: PackedInt32Array = route["nodes"]
	var dists: PackedFloat32Array = route["dist"]
	var cands: Array = []
	for i in range(1, nodes.size()):
		if dists[i] < d_min or dists[i] > d_max:
			continue
		var j := nodes[i]
		var prev := nodes[i - 1]
		var ie: PackedInt32Array = net.in_edges[j]
		for a in ie:
			if a == prev or net.node_lane[a] == net.node_lane[prev]:
				continue
			cands.append([j, a, dists[i], i])
	cands.shuffle()
	if cands.is_empty():
		_fail("j_none")
	var player := director.player
	var pp := player.global_position
	for c in cands:
		var j: int = c[0]
		var back := rng.randf_range(38.0, 75.0)
		var w := _walk_back(c[1], back, j)
		if w.is_empty():
			_fail("j_walk")
			continue
		var stage: Vector3 = w["pos"]
		if stage.distance_to(pp) < STAGE_MIN or stage.distance_to(net.node_pos[j]) < 25.0:
			_fail("j_close")
			continue
		# The feeder must come at the route from the side or merge in – a
		# lane that is itself part of a predicted route is no ambush.
		if _route_nodes.has(net.node_after(w["lane"], w["s"])):
			_fail("j_onroute")
			continue
		if director._visible(stage + Vector3.UP) or director._visible(stage + Vector3.UP * 2.5):
			_fail("j_visible")
			continue
		var jdir := net.lane_dir(net.node_lane[j], net.node_s[j] + 2.0)
		var idx: int = c[3]
		return {"pos": stage, "lane": w["lane"], "s": w["s"], "path": w["path"], "junction": j,
			"junction_pos": net.node_pos[j], "jdir": jdir, "route_dist": c[2], "route": nodes.slice(idx)}
	return {}


## Walks backwards from node `a` (which leads into `into`) along the roads that
## feed it, `back` metres; returns the lane point there and the polyline
## forward from it to the junction.
func _walk_back(a: int, back: float, into: int) -> Dictionary:
	var pts: Array = [net.node_pos[into]]
	var lane := net.node_lane[a]
	var s := net.node_s[a]
	var left := back
	var guard := 0
	while guard < 12:
		guard += 1
		if s >= left:
			var s0 := s - left
			var k := s
			while k > s0:
				pts.append(net.lane_point(lane, k))
				k -= 3.0
			pts.append(net.lane_point(lane, s0))
			pts.reverse()
			return {"lane": lane, "s": s0, "pos": net.lane_point(lane, s0), "path": PackedVector3Array(pts)}
		# Whole lane piece: back to its start node, then onto a feeding lane.
		var k2 := s
		while k2 > 0.0:
			pts.append(net.lane_point(lane, k2))
			k2 -= 3.0
		left -= s
		var ids: PackedInt32Array = net.lane_nodes[lane]
		if ids.is_empty():
			return {}
		var first := ids[0]
		var ie: PackedInt32Array = net.in_edges[first]
		var best := -1
		var bd := -2.0
		var dir0 := net.lane_dir(lane, 1.0)
		for b in ie:
			if net.node_lane[b] == lane:
				continue
			# Prefer coming straight in (a street, not a U-turn connector).
			var dd := net.lane_dir(net.node_lane[b], net.node_s[b] - 2.0).dot(dir0)
			if dd > bd:
				bd = dd
				best = b
		if best < 0:
			return {}
		lane = net.node_lane[best]
		s = net.node_s[best]
	return {}


## The opposite lane of the player's road, far ahead along the likeliest
## route, out of view.
func _oncoming_spot(d_min: float, d_max: float) -> Dictionary:
	if routes.is_empty():
		return {}
	var r: Dictionary = routes[0]
	var nodes: PackedInt32Array = r["nodes"]
	var dists: PackedFloat32Array = r["dist"]
	var pp := director.player.global_position
	for i in range(nodes.size() - 1, 0, -1):
		if dists[i] > d_max or dists[i] < d_min:
			continue
		var n := nodes[i]
		var p := net.node_pos[n]
		var dir := net.lane_dir(net.node_lane[n], net.node_s[n])
		var right := Vector3(-dir.z, 0.0, dir.x)
		var opp := net.nearest(p - right * 4.0, -dir, 12.0, net.node_lane[n], true)
		if opp.is_empty():
			continue
		var op: Vector3 = opp["pos"]
		if op.distance_to(pp) < STAGE_MIN + 60.0 or director._visible(op + Vector3.UP):
			continue
		if net.lane_dir(opp["lane"], opp["s"]).dot(dir) > -0.7:
			continue
		var path := PackedVector3Array()
		for k in 40:
			path.append(net.lane_point(opp["lane"], float(opp["s"]) + k * 3.0))
		return {"pos": op, "lane": opp["lane"], "s": opp["s"], "path": path, "junction": n, "junction_pos": p,
			"jdir": dir, "route_dist": dists[i], "route": nodes.slice(i)}
	return {}


## A unit for the job: a virtual one (any – it moves out of view), else a
## physical tail unit out of sight that can be spared.
func _take_unit(_at: Vector3) -> PoliceUnit:
	var best: PoliceUnit = null
	for u in director.units:
		if u.alive() and u.car == null and not is_ambusher(u) and u.state != "roadblock":
			best = u
			break
	if best == null:
		_fail("no_virtual_unit")
		return null
	# Physical budget: make room by recycling the furthest unseen tail car.
	if director.physical_count() >= director.max_cars:
		if not director.recycle_tail(true):
			_fail("no_budget")
			return null
	return best


func _fail(why: String) -> void:
	fails[why] = int(fails.get(why, 0)) + 1


func _stage(u: PoliceUnit, kind: String, spot: Dictionary) -> void:
	u.lane = spot["lane"]
	u.s = spot["s"]
	u.pos = spot["pos"]
	var path: PackedVector3Array = spot["path"]
	var dir := (path[mini(2, path.size() - 1)] - path[0])
	dir.y = 0.0
	u.heading = dir.normalized() if dir.length() > 0.1 else net.lane_dir(u.lane, u.s)
	u.road_speed = 0.0
	director.place_physical(u, 0.0)
	u.state = "ambush_wait"
	u.driver.brake_hold = true
	var a := {"unit": u, "kind": kind, "phase": "staged", "path": path, "junction": spot["junction"],
		"junction_pos": spot["junction_pos"], "jdir": spot["jdir"], "route": spot["route"], "t": 0.0, "eta": 99.0,
		"go_t": 0.0, "warned": false, "closest": INF, "hit": false, "seen": false}
	active.append(a)
	stats["staged"] += 1


## Seconds for a car starting from rest to cover `d` metres (≈7 m/s², 26 m/s cap).
static func time_from_rest(d: float, acc := 7.0, vmax := 26.0) -> float:
	var d_acc := vmax * vmax / (2.0 * acc)
	if d <= d_acc:
		return sqrt(2.0 * d / acc)
	return vmax / acc + (d - d_acc) / vmax


func _path_len(p: PackedVector3Array) -> float:
	var l := 0.0
	for i in range(1, p.size()):
		l += p[i].distance_to(p[i - 1])
	return l


## Arrival lead (s before the player reaches the junction) per kind.
func _lead(kind: String) -> float:
	match kind:
		"cutoff": return 1.9
		"pullout": return 1.5
		"tbone": return 0.2
		"oncoming": return 0.0
	return 1.0


# ------------------------------------------------------------------ running
func _run(a: Dictionary, dt: float, player: Car) -> void:
	var u: PoliceUnit = a["unit"]
	a["t"] += dt
	if not u.alive() or u.car == null:
		active.erase(a)
		return
	var c := u.car
	var pp := player.global_position
	var jpos: Vector3 = a["junction_pos"]
	var d_ahead := dist_ahead(a["junction"])
	# Player's ETA to the junction along the predicted route (or straight
	# line once they're close / off the graph prediction).
	var spd := maxf(player.speed, 6.0)
	var eta := d_ahead / spd if d_ahead < INF else INF
	a["eta"] = eta
	var dpl := c.global_position.distance_to(pp)
	a["closest"] = minf(a["closest"], dpl)
	match a["phase"]:
		"staged":
			u.driver.brake_hold = true
			# Pointless once the player has turned away from it (U-turn,
			# different road): the junction is now behind them.
			# (Behind *and* pulling away from it: on a bend a junction the
			# route still reaches can sit briefly behind the straight-line
			# heading.)
			var dj := pp.distance_to(jpos)
			a["jmin"] = minf(float(a.get("jmin", INF)), dj)
			var behind := (jpos - pp).dot(director._player_heading()) < -15.0 and dj > float(a["jmin"]) + 25.0
			if eta == INF or behind:
				_stand_down(a)
				return
			var own := time_from_rest(_path_len(a["path"])) if a["kind"] != "oncoming" else 0.0
			var lead := _lead(a["kind"])
			if a["kind"] == "oncoming":
				# Closing head-on: launch when the gap is ~6 s of combined speed.
				var gap := c.global_position.distance_to(pp)
				if gap < (spd + 22.0) * 6.0:
					_launch(a)
				elif a["t"] > 14.0:
					_stand_down(a)
				return
			var slack := eta - (own + lead)
			if slack <= 0.15:
				if slack < -0.9 or eta < WARN_MIN + lead:
					# Too late to make it fairly: stand down, don't lunge.
					stats["skipped_late"] += 1
					_stand_down(a)
					return
				_launch(a)
			elif a["t"] > 16.0:
				_stand_down(a)
		"go":
			a["go_t"] += dt
			# Contact: was the warning long enough to react to?
			if dpl < 4.5 and not a["hit"]:
				a["hit"] = true
				if a["go_t"] < WARN_MIN:
					stats["warn_short"] += 1
					stats["warn_short_kinds"] = str(stats.get("warn_short_kinds", "")) + String(a["kind"]) + " "
			_drive_attack(a, player)
			# Resolved: the player is past the junction (or the attack ran long).
			var past := (pp - jpos).dot(a["jdir"]) > 18.0 and pp.distance_to(jpos) < 80.0
			if a["kind"] == "oncoming":
				past = (pp - c.global_position).dot(-director._player_heading()) > 8.0 or a["go_t"] > 10.0
			if past or a["go_t"] > 9.0 or (eta == INF and a["go_t"] > 2.5 and dpl > 60.0):
				_finish(a)


func _launch(a: Dictionary) -> void:
	var u: PoliceUnit = a["unit"]
	a["phase"] = "go"
	a["go_t"] = 0.0
	u.state = "ambush_go"
	u.driver.brake_hold = false
	var path: PackedVector3Array = a["path"]
	# Carry on past the junction along the player's route (pullout), or just
	# across it.
	var full := path.duplicate()
	var route: PackedInt32Array = a["route"]
	if a["kind"] == "pullout" and route.size() > 1:
		for i in range(1, mini(route.size(), 6)):
			full.append(net.node_pos[route[i]])
	u.driver.set_path(full)
	u.driver.speed_cap = 999.0
	u.driver.ram = a["kind"] == "tbone"
	stats["launched"] += 1
	var bk: Dictionary = stats["by_kind"]
	bk[a["kind"]] = int(bk.get(a["kind"], 0)) + 1
	director.on_ambush_launched(a)


func _drive_attack(a: Dictionary, player: Car) -> void:
	var u: PoliceUnit = a["unit"]
	var c := u.car
	var drv := u.driver
	var pp := player.global_position
	var jpos: Vector3 = a["junction_pos"]
	var jdir: Vector3 = a["jdir"]
	var to_j := c.global_position.distance_to(jpos)
	drv.direct_target = Vector3.INF
	drv.brake_hold = false
	drv.ram = false
	drv.chase = false
	drv.direct_omega = player.angular_velocity.y
	drv.lateral_offset = 0.0
	match a["kind"]:
		"cutoff":
			# Into the junction and stop across the lane.
			drv.speed_cap = clampf(to_j * 0.9, 4.0, 24.0)
			if to_j < 5.0:
				drv.brake_hold = true
		"pullout":
			# Join the road ahead of the player, then sit in front of them,
			# drifting across into their line (box).
			var ahead := (c.global_position - pp).dot(jdir)
			if to_j < 10.0 or ahead > 0.0 and c.global_position.distance_to(jpos) > 8.0:
				var lead_v := maxf(player.speed * 0.55, 9.0)
				drv.speed_cap = lead_v
				if ahead > 4.0 and ahead < 45.0:
					var right := Vector3(-jdir.z, 0.0, jdir.x)
					var off := (pp - c.global_position).dot(right)
					drv.direct_target = c.global_position + jdir * 14.0 + right * clampf(off, -3.5, 3.5)
					drv.direct_vel = Vector3.ZERO
			else:
				drv.speed_cap = 26.0
		"tbone":
			# Into the junction at speed; the last stretch aims at where the
			# player will be.
			drv.speed_cap = 30.0
			var dpl := c.global_position.distance_to(pp)
			if to_j < 30.0 or dpl < 35.0:
				drv.direct_target = pp
				drv.direct_vel = player.linear_velocity
				drv.ram = true
		"oncoming":
			# Down the opposite lane, then across into the player's lane.
			drv.speed_cap = 24.0
			var dpl2 := c.global_position.distance_to(pp)
			if dpl2 < 70.0:
				drv.direct_target = pp + player.linear_velocity * 0.5
				drv.direct_vel = player.linear_velocity
				drv.ram = true
	drv.update(director.get_physics_process_delta_time(), director.get_world_3d().direct_space_state)


## A unit already driving at the player head-on: becomes an "oncoming"
## attack if the cap and cool-down allow (warned like any other), else no.
func claim_oncoming(u: PoliceUnit, ttc: float) -> bool:
	var tu := tuning()
	if active.size() >= int(tu["cap"]) or _cool > 0.0 or director.heat < 2:
		return false
	# Too close to warn fairly: it yields instead.
	if ttc < WARN_MIN + 0.5:
		return false
	var pp := director.player.global_position
	var a := {"unit": u, "kind": "oncoming", "phase": "staged", "path": PackedVector3Array([u.car.global_position]), "junction": -1,
		"junction_pos": pp, "jdir": director._player_heading(), "route": PackedInt32Array(), "t": 0.0, "eta": 99.0,
		"go_t": 0.0, "warned": false, "closest": INF, "hit": false, "seen": false}
	active.append(a)
	_launch(a)
	var c: Array = tu["cool"]
	_cool = rng.randf_range(c[0], c[1])
	return true


func _stand_down(a: Dictionary) -> void:
	var u: PoliceUnit = a["unit"]
	active.erase(a)
	stats["stood_down"] += 1
	if u.car and u.alive():
		u.driver.brake_hold = false
		u.state = "respond"
		# Unseen: back onto the graph to be used again.
		if not director._visible(u.car.global_position + Vector3.UP):
			director.demote_away(u)


func _finish(a: Dictionary) -> void:
	var u: PoliceUnit = a["unit"]
	active.erase(a)
	if a["closest"] < 4.5:
		stats["hits"] += 1
	elif a["closest"] < 14.0:
		stats["near"] += 1
	if u.alive():
		u.state = "respond"   # missed or done: rejoin as a pursuer
		if u.driver:
			u.driver.brake_hold = false
			u.driver.ram = false


## The player left the predicted routes (turned off, U-turned): staged units
## whose junction isn't ahead any more stand down.
func _resolve_stale() -> void:
	for a in active.duplicate():
		if a["phase"] == "staged" and not _route_nodes.has(a["junction"]):
			_stand_down(a)
