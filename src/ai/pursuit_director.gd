class_name PursuitDirector
extends Node3D
## Runs the whole police response: heat escalation, dispatch, simulation
## tiers, coordinated roles, roadblocks, spike strips, the helicopter and
## the capture (bust) meter.
##
## Fairness rules:
##   * Units only appear out of the camera's view (frustum + occlusion), at
##     least SPAWN_MIN m of road from the player. The exception is a
##     roadblock, which is placed far ahead and announced (HUD + minimap).
##   * Being touched isn't being caught: the bust meter only fills while the
##     player is (nearly) stopped with police around them, or immobilised,
##     and drains the moment they get moving again – a last chance to escape.
## Scalability:
##   * One shared flow field to the player (0.5 s) and one to the predicted
##     intercept point (1.5 s) serve every unit (RoadNet.flow_field).
##   * Tiers A/B/C (see PoliceUnit); physical cars are pooled per kind and
##     capped by the quality preset; distant units are road-graph points.

signal heat_changed(level: int)
signal unit_wrecked(unit: PoliceUnit, by_player: bool)
signal roadblock_spawned(pos: Vector3)
signal roadblock_escaped
signal busted
signal spiked
signal radio(text: String)
## A forward interception was launched (HUD warning, minimap): kind, unit
## position, the junction it is going for.
signal ambush_launched(kind: String, pos: Vector3, at: Vector3)

const SPAWN_MIN := 170.0
const SPAWN_MAX := 330.0
const PROMOTE_R := 190.0      # C -> car when within this (and out of view)
const DEMOTE_R := 380.0       # car -> C beyond this (out of view)
const TIER_A_R := 90.0
## Units still on the road graph (no car yet – over the physics budget, or
## waiting to come in out of view) hold back this far from the player, so a
## minimap dot near the player is always a car you can actually see.
const HOLD_R := 150.0
const BUST_R := 9.5

## Heat thresholds (seconds survived) – a starting point; wrecking units and
## escaping roadblocks push the clock forward (heat_bonus).
const HEAT_AT := [0.0, 15.0, 35.0, 60.0, 90.0, 125.0]
const HEAT_STEP_AFTER := 45.0
## Per heat: target physical units, total units en route, roles mix, kinds.
const HEAT_PLAN := {
	1: {"units": 3, "total": 4, "kinds": ["patrol"], "roles": ["pursuer", "pursuer", "interceptor"]},
	2: {"units": 6, "total": 10, "kinds": ["patrol", "patrol", "interceptor"], "roles": ["pursuer", "aggressor", "interceptor", "pursuer"]},
	3: {"units": 10, "total": 18, "kinds": ["patrol", "interceptor", "interceptor", "heavy"], "roles": ["pursuer", "aggressor", "interceptor", "heavy", "blocker"]},
	4: {"units": 14, "total": 30, "kinds": ["patrol", "interceptor", "heavy"], "roles": ["aggressor", "aggressor", "pursuer", "interceptor", "heavy", "blocker"]},
	5: {"units": 18, "total": 45, "kinds": ["interceptor", "patrol", "heavy"], "roles": ["aggressor", "aggressor", "pursuer", "interceptor", "heavy", "blocker"]},
	6: {"units": 22, "total": 60, "kinds": ["interceptor", "heavy", "patrol", "interceptor"], "roles": ["aggressor", "aggressor", "pursuer", "interceptor", "heavy", "blocker"]},
}

var game: Node
var net: RoadNet
var player: Car
var camera: ChaseCamera
var rng := RandomNumberGenerator.new()
var active := false
var time := 0.0
var heat := 1
## Intensity (owner, 2026-12-04): every heat on the HUD is ten of the old
## scale – heat 1 is the old heat 10 (the whole city after you from the
## first second), heat 2 the old 20, and so on. `heat` is what the player
## sees; level() is what the police respond to.
const LEVEL_PER_HEAT := 10
## Units on the map at once (physical + en route): the old heat 10's 120 was
## measured flat; past it the pressure grows through who comes and how, not
## how many points the CPU walks.
const TOTAL_CAP := 150


func level() -> int:
	return heat * LEVEL_PER_HEAT
var heat_bonus := 0.0
var units: Array[PoliceUnit] = []
var pool := {}                 # kind -> Array[Car]
var max_cars := 12
var max_wrecks := 10
var chase_field: RoadNet.Field
var intercept_field: RoadNet.Field
var intercept_point := Vector3.INF
var bust := 0.0                # 0..1
var busted_flag := false
var heli: PoliceHeli
var roadblocks: Array = []     # {pos, dir, units: [ids], spikes: Node, passed, t}
var dispatched := 0            # tier D: units called in so far (for the HUD/radio)
var wrecked_count := 0
var stats := {"wrecked": 0, "roadblocks_escaped": 0, "spiked": 0, "max_units": 0}
var _field_t := 0.0
var _icpt_t := 0.0
var _spawn_t := 1.0
var _rb_t := 30.0
var _next_id := 1
var _ray := PhysicsRayQueryParameters3D.new()
var _player_lane := -1
var _player_s := 0.0
var _player_near := {}
## Fairness audit (tests): road/straight distance and visibility of every
## spawn and promotion: [kind ("spawn"|"promote"), metres, was visible].
var audit: Array = []
var _chase_job: RoadNet.FieldJob
var _icpt_job: RoadNet.FieldJob
## Forward interception (see AmbushPlanner): the main source of pressure.
var ambush: AmbushPlanner
## Physical units allowed to trail the player (the rest are recycled out of
## view and come back as interceptors ahead).
const TAIL_CAP := [2, 2, 3, 3]
const TAIL_REST := [4.0, 3.0, 2.0, 1.2]   # s between tail attackers, by heat


func setup(p_game: Node, p_net: RoadNet, p_player: Car, p_camera: ChaseCamera) -> void:
	game = p_game
	net = p_net
	player = p_player
	camera = p_camera
	_ray.collision_mask = 1
	_chase_job = RoadNet.FieldJob.new(net)
	_icpt_job = RoadNet.FieldJob.new(net)
	ambush = AmbushPlanner.new(self)
	var st := get_node_or_null("/root/Settings")
	if st:
		max_cars = st.preset()["cars_near"]
		max_wrecks = maxi(4, max_cars - 2)


func start(p_heat := 1) -> void:
	clear()
	active = true
	time = HEAT_AT[clampi(p_heat - 1, 0, HEAT_AT.size() - 1)]
	if p_heat > HEAT_AT.size():
		time = HEAT_AT[-1] + (p_heat - HEAT_AT.size()) * HEAT_STEP_AFTER
	heat = p_heat
	heat_bonus = 0.0
	bust = 0.0
	busted_flag = false
	_spawn_t = 0.3
	_rb_t = 16.0
	stats = {"wrecked": 0, "roadblocks_escaped": 0, "spiked": 0, "max_units": 0}
	pressure = {"samples": 0, "windshield": 0, "ahead": 0, "behind": 0, "side": 0, "close_ahead": 0, "close_behind": 0}
	_close_seen = {}
	_tail_id = -1
	_tail_until = 0.0
	_tail_rest_until = 0.0
	dispatched = 0
	_refresh_player_lane()
	chase_field = net.flow_field(player.global_position, -player.global_basis.z)
	heat_changed.emit(heat)


func _exit_tree() -> void:
	# Field searches run on worker threads over the road graph: let them
	# finish before the scene (and the graph) is freed.
	if _chase_job:
		_chase_job.finish()
	if _icpt_job:
		_icpt_job.finish()


func clear() -> void:
	if ambush:
		ambush.clear()
	for u in units:
		_release(u)
	units.clear()
	for rb in roadblocks:
		if is_instance_valid(rb["spikes"]):
			rb["spikes"].queue_free()
	roadblocks.clear()
	if heli:
		heli.queue_free()
		heli = null
	active = false


func heat_for_time(t: float) -> int:
	var h := 1
	for i in HEAT_AT.size():
		if t >= HEAT_AT[i]:
			h = i + 1
	if t > HEAT_AT[-1]:
		h = HEAT_AT.size() + int((t - HEAT_AT[-1]) / HEAT_STEP_AFTER)
	return h


func plan() -> Dictionary:
	var lv := level()
	var h := mini(lv, 6)
	var p: Dictionary = HEAT_PLAN[h].duplicate()
	if lv > 6:
		# Level 7+: the whole city mobilises.
		p["units"] = 22 + (lv - 6) * 3
		p["total"] = mini(60 + (lv - 6) * 15, TOTAL_CAP)
	if lv >= 30:
		p["kinds"] = ["interceptor", "heavy", "heavy", "interceptor"]
		p["roles"] = ["aggressor", "aggressor", "aggressor", "interceptor", "heavy", "blocker"]
	elif lv >= 20:
		p["kinds"] = ["interceptor", "interceptor", "heavy", "patrol"]
		p["roles"] = ["aggressor", "aggressor", "pursuer", "interceptor", "heavy", "blocker"]
	p["units"] = mini(p["units"], max_cars)
	return p


func physical_count() -> int:
	var n := 0
	for u in units:
		if u.car and u.alive():
			n += 1
	return n


func alive_count() -> int:
	var n := 0
	for u in units:
		if u.alive():
			n += 1
	return n


# ---------------------------------------------------------------- frame
func _physics_process(dt: float) -> void:
	Prof.begin("director")
	if not active or player == null:
		Prof.end("director")
		return
	time += dt
	var h := heat_for_time(time + heat_bonus)
	if h != heat:
		heat = h
		heat_changed.emit(heat)
		radio.emit(_heat_radio(heat))
	_refresh_player_lane()
	_field_t -= dt
	if _field_t <= 0.0:
		_field_t = 0.5
		if _chase_job.done:
			_chase_job.start(player.global_position, _player_heading())
	_icpt_t -= dt
	if _icpt_t <= 0.0:
		_icpt_t = 1.5
		_update_intercept()
	# Field jobs: ~1.2 ms a frame between them; swap in when finished.
	Prof.begin("dir_fields")
	if not _chase_job.done and _chase_job.step(900):
		chase_field = _chase_job.field
	if not _icpt_job.done and _icpt_job.step(500):
		intercept_field = _icpt_job.field
	Prof.end("dir_fields")
	Prof.begin("dir_dispatch")
	_dispatch(dt)
	Prof.end("dir_dispatch")
	Prof.begin("ambush")
	ambush.update(dt)
	Prof.end("ambush")
	var space := get_world_3d().direct_space_state
	var pp := player.global_position
	Prof.begin("dir_units")
	for u in units:
		_update_unit(u, dt, space, pp)
	Prof.end("dir_units")
	Prof.begin("dir_tiers")
	_tiers(pp, dt)
	Prof.end("dir_tiers")
	Prof.begin("dir_rest")
	_roadblocks_update(dt)
	_heli_update()
	_bust_update(dt, pp)
	_cleanup(pp)
	Prof.end("dir_rest")
	stats["max_units"] = maxi(stats["max_units"], alive_count())
	_sample_pressure(dt, pp)
	Prof.end("director")


func _player_heading() -> Vector3:
	var v := player.linear_velocity
	v.y = 0.0
	if v.length() > 3.0:
		return v.normalized()
	var f := -player.global_basis.z
	f.y = 0.0
	return f.normalized()


func _refresh_player_lane() -> void:
	_player_near = net.nearest(player.global_position, _player_heading(), 40.0)
	if not _player_near.is_empty():
		_player_lane = _player_near["lane"]
		_player_s = _player_near["s"]


## Where the player will be in ~10-14 s if they keep going: walk the graph
## along the player's heading, picking the straightest way at junctions.
func _update_intercept() -> void:
	if _player_lane < 0:
		return
	var ahead := clampf(player.speed * 11.0, 120.0, 420.0)
	var lane := _player_lane
	var s := _player_s
	var d := _player_heading()
	var travelled := 0.0
	var guard := 0
	var p := player.global_position
	while travelled < ahead and guard < 40:
		guard += 1
		var id := net.node_after(lane, s)
		if id < 0:
			break
		var seg := maxf(0.0, net.node_s[id] - s)
		if travelled + seg >= ahead:
			p = net.lane_point(lane, s + (ahead - travelled))
			travelled = ahead
			break
		travelled += seg
		p = net.node_pos[id]
		var oe: PackedInt32Array = net.out_edges[id]
		var best := -1
		var bd := -2.0
		for v in oe:
			var vl := net.node_lane[v]
			var dir := net.lane_dir(vl, net.node_s[v] + 3.0)
			var score := dir.dot(d)
			if score > bd:
				bd = score
				best = v
		if best < 0:
			break
		d = d.lerp(net.lane_dir(net.node_lane[best], net.node_s[best] + 3.0), 0.5).normalized()
		s = net._advance_s(id, best)
		lane = net.node_lane[best]
	intercept_point = p
	if _icpt_job.done:
		_icpt_job.start(p)


# ---------------------------------------------------------------- dispatch
func _dispatch(dt: float) -> void:
	_spawn_t -= dt
	if _spawn_t > 0.0:
		return
	var p := plan()
	_spawn_t = rng.randf_range(0.6, 1.4) / (1.0 + (level() - 1) * 0.3)
	# Units en route (tier C) plus cars: keep the total topped up, several
	# at a time once the heat is on (the whole city converges fast).
	var want_total: int = p["total"]
	for k in clampi(1 + level() / 2, 1, 4):
		if alive_count() >= want_total:
			return
		var kinds: Array = p["kinds"]
		var roles: Array = p["roles"]
		var role: String = roles[rng.randi() % roles.size()]
		var kind: String = kinds[rng.randi() % kinds.size()]
		if role == "heavy":
			kind = "heavy" if level() >= 3 else "patrol"
		var u := _new_unit(kind, role)
		if u == null:
			return
		dispatched += 1
		if dispatched == 1:
			radio.emit("Units responding. Suspect vehicle heading %s." % _compass(_player_heading()))


func _new_unit(kind: String, role: String) -> PoliceUnit:
	var spot := _spawn_spot(role)
	if spot.is_empty():
		return null
	var u := PoliceUnit.new()
	u.id = _next_id
	_next_id += 1
	u.kind = kind
	u.role = role
	u.lane = spot["lane"]
	u.s = spot["s"]
	u.pos = net.lane_point(u.lane, u.s)
	u.heading = net.lane_dir(u.lane, u.s)
	u.skill = clampf(rng.randf_range(0.74, 0.92) + level() * 0.01, 0.7, 0.98)
	u.aggression = clampf(rng.randf_range(0.3, 0.8) + level() * 0.04, 0.0, 1.0)
	u.flank = rng.randf_range(-2.5, 2.5)
	u.road_speed = (CarCatalog.police_spec(kind)["top_speed"] as float) * 0.8
	u.tier = PoliceUnit.Tier.C
	u.spawn_time = time
	u.state = "intercept" if role == "interceptor" else "respond"
	units.append(u)
	if audit.size() < 500:
		audit.append(["spawn", u.pos.distance_to(player.global_position), _visible(u.pos + Vector3.UP), _ahead_of_player(u.pos)])
	return u


## A lane point out of view, SPAWN_MIN..SPAWN_MAX m of road from the player,
## AHEAD of them: on one of the routes they could take next (a random onward
## route through the road graph), usually just round a corner off it, so the
## police come at the player rather than up from behind. Interceptors go near
## the predicted intercept point instead. Never closer than SPAWN_MIN, never
## visible; only if nothing ahead works, somewhere to the side (never behind).
func _spawn_spot(role: String) -> Dictionary:
	var pp := player.global_position
	var near_icpt := role == "interceptor" and intercept_point != Vector3.INF and intercept_field != null
	var fwd := _player_heading()
	var routes: Array = []
	if _player_lane >= 0:
		for k in 3:
			var w := net.wander(_player_lane, _player_s, SPAWN_MAX + 60.0, rng, 0.5)
			if w.size() > 2:
				routes.append(w)
	for attempt in 32:
		var ang := rng.randf() * TAU
		var r := rng.randf_range(SPAWN_MIN, SPAWN_MAX)
		var c := pp + Vector3(cos(ang), 0.0, sin(ang)) * r
		if near_icpt:
			c = intercept_point + Vector3(cos(ang), 0.0, sin(ang)) * rng.randf_range(60.0, 160.0)
		elif attempt < 22 and not routes.is_empty():
			# A point on a possible route ahead, nudged off it (round the corner).
			var route: PackedVector3Array = routes[attempt % routes.size()]
			var at := route[route.size() - 1]
			var acc := 0.0
			var want := rng.randf_range(SPAWN_MIN, SPAWN_MAX)
			for i in range(1, route.size()):
				acc += route[i].distance_to(route[i - 1])
				if acc >= want:
					at = route[i]
					break
			c = at + Vector3(cos(ang), 0.0, sin(ang)) * rng.randf_range(0.0, 60.0)
		else:
			# Fallback: anywhere in front or to the sides.
			var side := fwd.rotated(Vector3.UP, rng.randf_range(-1.6, 1.6))
			c = pp + side * r
		if not near_icpt:
			var dir := c - pp
			dir.y = 0.0
			if dir.normalized().dot(fwd) < (0.25 if attempt < 22 else -0.1):
				continue  # behind the player
		var n := net.nearest(c, Vector3.ZERO, 40.0, -1, true)
		if n.is_empty():
			continue
		var p: Vector3 = n["pos"]
		if p.distance_to(pp) < SPAWN_MIN * 0.75:
			continue
		var rd := net.field_distance(chase_field, n["lane"], n["s"]) if chase_field else INF
		if rd == INF or rd < SPAWN_MIN or rd > SPAWN_MAX * 2.2:
			continue
		if _visible(p + Vector3.UP):
			continue
		# A lane that leads toward the player (not straight away).
		var ahead := net.field_distance(chase_field, n["lane"], n["s"] + 20.0)
		if ahead > rd + 5.0:
			continue
		return n
	return {}


## How far in front of the player a point is: dot of the player's heading
## with the direction to it (1 dead ahead, 0 beside, -1 behind).
func _ahead_of_player(p: Vector3) -> float:
	var d := p - player.global_position
	d.y = 0.0
	return _player_heading().dot(d.normalized()) if d.length() > 0.1 else 0.0


## True if a point is on screen and not hidden behind a building.
func _visible(p: Vector3) -> bool:
	var cam := camera.cam
	if cam == null or not cam.is_inside_tree():
		return false
	if not cam.is_position_in_frustum(p):
		return false
	_ray.from = cam.global_position
	_ray.to = p
	_ray.exclude = []
	var hit := get_world_3d().direct_space_state.intersect_ray(_ray)
	return hit.is_empty()


# ---------------------------------------------------------------- units
func _update_unit(u: PoliceUnit, dt: float, space: PhysicsDirectSpaceState3D, pp: Vector3) -> void:
	if u.state == "wrecked":
		u.wrecked_t += dt
		return
	if u.car:
		var c := u.car
		# Out of the chase: destroyed, on its roof, or beached for good.
		if c.disabled or c.upside_time > 2.0 or c.health < 0.12 or (c.stuck_time > 6.0 and c.health < 0.6) or c.water_t > 0.8:
			_wreck(u)
			return
		if u.state != "roadblock" and u.state != "ambush_wait" and _watchdog(u, dt, pp):
			return
		# Awareness: line of sight (or the helicopter) refreshes last-seen.
		var d := c.global_position.distance_to(pp)
		var sees := d < 220.0 and (heli != null or _los(c.global_position, pp))
		if sees:
			u.last_seen = pp
			u.seen_t = 0.0
		else:
			u.seen_t += dt
		if d < 12.0:
			u.close_time += dt
		u.visual.set_siren(true)
		if u.state.begins_with("ambush"):
			return  # driven by the AmbushPlanner
		u.think_t -= dt
		var period := 0.0 if u.tier == PoliceUnit.Tier.A else 0.2
		if u.think_t <= 0.0:
			u.think_t = period
			_think(u, d, sees)
		u.driver.update(dt, space)
	else:
		_advance_virtual(u, dt)


## Catches units the physics or the AI got wrong: a car shoved inside a
## building, wandering off the road, or going nowhere (nosed into a wreck,
## crippled and reversing in circles). The AI's own stuck recovery resets the
## car's stuck timer each time it backs out, so the director measures real
## progress instead. Out of view: put back on the road graph (it drives in
## again as a fresh car). In view: a crippled car is written off, a healthy
## one gets a little longer.
func _watchdog(u: PoliceUnit, dt: float, pp: Vector3) -> bool:
	u.watch_t -= dt
	if u.watch_t > 0.0:
		return false
	u.watch_t = 0.5
	var c := u.car
	var p := c.global_position
	var near_player := p.distance_to(pp) < 16.0
	if u.last_watch_pos != Vector3.INF and p.distance_to(u.last_watch_pos) < 1.2 and not near_player:
		u.idle_t += 0.5
	else:
		u.idle_t = maxf(0.0, u.idle_t - 1.0)
	u.last_watch_pos = p
	var nr := net.nearest(p, Vector3.ZERO, 30.0)
	# (Off the road is fine while chasing the player across a plaza or park.)
	var off_road := (nr.is_empty() or float(nr["dist"]) > 16.0) and p.distance_to(pp) > 40.0
	u.off_t = u.off_t + 0.5 if off_road else 0.0
	u.inside_t = u.inside_t + 0.5 if _inside_world(c) else 0.0
	# (Off the road out of view: back onto the graph after 4 s – at the ×10
	# heat, pile-ups knock far more cars off than they used to.)
	var bad := u.inside_t >= 1.0 or u.off_t >= 6.0 or u.idle_t >= 6.0 or (u.off_t >= 4.0 and not _visible(p + Vector3.UP))
	if not bad:
		return false
	var seen := _visible(p + Vector3.UP)
	if not seen or u.inside_t >= 1.0:
		_demote(u)
		u.state = "intercept" if u.role == "interceptor" else "respond"
	elif c.health < 0.6 or u.idle_t >= 12.0:
		_wreck(u)
	else:
		return false
	u.idle_t = 0.0
	u.off_t = 0.0
	u.inside_t = 0.0
	u.last_watch_pos = Vector3.INF
	return true


var _inside_q: PhysicsShapeQueryParameters3D
func _inside_world(c: Car) -> bool:
	if _inside_q == null:
		_inside_q = PhysicsShapeQueryParameters3D.new()
		var b := BoxShape3D.new()
		b.size = Vector3(0.6, 0.6, 0.6)
		_inside_q.shape = b
		_inside_q.collision_mask = 1
	_inside_q.transform = Transform3D(Basis(), c.global_position + Vector3.UP * 0.9)
	_inside_q.exclude = [c.get_rid()]
	return not get_world_3d().direct_space_state.intersect_shape(_inside_q, 1).is_empty()


func _los(a: Vector3, b: Vector3) -> bool:
	_ray.from = a + Vector3.UP * 1.2
	_ray.to = b + Vector3.UP * 1.0
	_ray.exclude = []
	return get_world_3d().direct_space_state.intersect_ray(_ray).is_empty()


## Decisions for a physical unit (every frame at tier A, 5 Hz at B).
func _think(u: PoliceUnit, d: float, sees: bool) -> void:
	var drv := u.driver
	var c := u.car
	var pp := player.global_position
	var pv := player.linear_velocity
	drv.ram = false
	drv.brake_hold = false
	drv.direct_target = Vector3.INF
	drv.lateral_offset = 0.0
	drv.speed_cap = 999.0
	if u.state == "roadblock":
		drv.brake_hold = true
		# A roadblock car rejoins the chase once the player is past it.
		if d > 25.0 and (pp - c.global_position).dot(u.block_dir) > 20.0:
			u.state = "pursue"
		return
	var to_player := pp - c.global_position
	var player_fwd := _player_heading()
	var ahead_of_player := to_player.dot(player_fwd) < -5.0   # unit is in front of the player
	# Coming the other way down the player's road: every attack from ahead
	# goes through the AmbushPlanner (capped, spaced out, announced) – it
	# either takes this unit as a head-on attack or the unit yields to the
	# kerb and turns in behind once the player is past (before, every unit
	# arriving from ahead swerved into the player's path at once).
	var c_fwd := -c.global_basis.z
	var head_on := ahead_of_player and d < 140.0 and c_fwd.dot(player_fwd) < -0.4 and player.speed > 8.0
	if head_on and u.state != "yield":
		var closing := player.speed + maxf(0.0, c.linear_velocity.dot(-player_fwd))
		if not ambush.claim_oncoming(u, d / maxf(closing, 1.0)):
			u.state = "yield"
			u.yield_t = 0.0
		else:
			return
	if u.state == "yield":
		u.yield_t += 0.2
		if not ahead_of_player or d > 120.0 or u.yield_t > 6.0:
			u.state = "respond"
		else:
			var right := Vector3(-c_fwd.z, 0.0, c_fwd.x)
			# (Eases over within its own lane: further out was the edge of a
			# bridge or the quay on the coast roads.)
			drv.direct_target = c.global_position + c_fwd * 12.0 + right * 1.2
			drv.speed_cap = 5.0
			drv.avoid_bias = 1.0
			return
	# Close and visible: direct pursuit by role.
	if sees and d < 70.0:
		match u.role:
			"aggressor", "heavy":
				u.state = "ram" if (u.aggression > 0.45 or level() >= 4) else "pursue"
			_:
				u.state = "ram" if (level() >= 3 and u.aggression > 0.7 and d < 25.0 and not ahead_of_player) else "pursue"
		# One attacker from behind at a time (the threat is meant to come from
		# ahead): the rest of the tail hangs back until it's their turn.
		if u.state == "ram" or (u.state == "pursue" and d < 30.0):
			if not _take_tail_slot(u):
				u.state = "pursue"
	elif u.state in ["pursue", "ram", "block"]:
		u.state = "respond" if u.role != "interceptor" else "intercept"
	match u.state:
		"pursue":
			# Tail the player, offset to one side so a pack spreads across the road.
			var side := Vector3(-player_fwd.z, 0.0, player_fwd.x)
			drv.direct_target = pp - player_fwd * clampf(6.0 + player.speed * 0.12, 5.0, 12.0) + side * u.flank
			drv.direct_vel = pv
			drv.speed_cap = maxf(player.speed + 14.0, 18.0)
			if _tail_id == u.id:
				if d < 14.0:
					drv.direct_target = pp
			elif d < 40.0 and not ahead_of_player:
				# Waiting its turn: a visible following gap, not a bumper.
				var gap := 18.0 + player.speed * 0.25
				drv.direct_target = pp - player_fwd * gap + side * u.flank * 1.6
				drv.speed_cap = maxf(player.speed + (3.0 if d > gap else -3.0), 6.0)
		"ram":
			# PIT: aim at the rear quarter, leading the player's motion.
			var side := Vector3(-player_fwd.z, 0.0, player_fwd.x)
			var q := signf(u.flank) if u.flank != 0.0 else 1.0
			drv.direct_target = pp - player_fwd * 1.6 + side * q * 1.2
			drv.direct_vel = pv
			drv.ram = true
			drv.speed_cap = player.speed + 22.0
		"block":
			# Stop across the player's path.
			drv.direct_target = c.global_position + player_fwd * -2.0
			drv.speed_cap = 4.0
			if c.speed < 6.0:
				drv.brake_hold = true
		"intercept":
			# Fell in behind the player: it's a pursuer now.
			if not ahead_of_player and d < 160.0:
				_route(u, chase_field)
			else:
				_route(u, intercept_field if intercept_field else chase_field)
			# (Reaching the intercept point used to mean stopping across the
			# road – an uncapped, unannounced block; the AmbushPlanner does
			# that now. Here it just joins the chase.)
			if intercept_point != Vector3.INF and c.global_position.distance_to(intercept_point) < 30.0:
				u.state = "respond"
		_:
			# Respond: drive the road graph to the player (or where last seen).
			_route(u, chase_field)
	if u.state != "block" and u.state != "roadblock":
		drv.avoid_bias = u.flank


func _route(u: PoliceUnit, f: RoadNet.Field) -> void:
	var c := u.car
	u.route_t -= 0.2
	if u.route_t > 0.0 and u.driver.remaining() > 12 and u.driver.off_route() < 12.0:
		return
	u.route_t = 1.0
	var near := net.nearest(c.global_position, -c.global_basis.z, 30.0)
	if near.is_empty():
		u.driver.direct_target = player.global_position
		return
	u.driver.set_path(net.route(f, near["lane"], near["s"], 160.0 + c.speed * 3.0))


## Tier C: move along the road graph toward the player at road speed.
func _advance_virtual(u: PoliceUnit, dt: float) -> void:
	var f := intercept_field if (u.state == "intercept" and intercept_field) else chase_field
	if f == null or u.lane < 0:
		return
	if player and u.pos.distance_to(player.global_position) < HOLD_R:
		return
	var step := u.road_speed * dt
	u.s += step
	if u.s >= net.lane_len[u.lane] - 0.5 or net.node_after(u.lane, u.s) >= 0:
		var id := net.node_after(u.lane, u.s)
		if id >= 0 and net.node_s[id] <= u.s + 0.01:
			var best := -1
			var bd := INF
			var oe: PackedInt32Array = net.out_edges[id]
			var oc: PackedFloat32Array = net.out_cost[id]
			for k in oe.size():
				var dd := f.dist[oe[k]] + oc[k]
				if dd < bd:
					bd = dd
					best = oe[k]
			if best >= 0:
				u.s = net._advance_s(id, best)
				u.lane = net.node_lane[best]
	if net.lane_loop[u.lane] == 1:
		u.s = fposmod(u.s, net.lane_len[u.lane])
	u.pos = net.lane_point(u.lane, u.s)
	u.heading = net.lane_dir(u.lane, u.s)


## Promote / demote between road-graph points and physical cars.
func _tiers(pp: Vector3, dt := 0.0) -> void:
	var cars := physical_count()
	var p := plan()
	var want_cars: int = p["units"]
	# Candidates for promotion: nearest virtual units first.
	var virt: Array = []
	for u in units:
		if not u.alive():
			continue
		if u.car:
			var d := u.car.global_position.distance_to(pp)
			u.tier = PoliceUnit.Tier.A if d < TIER_A_R else PoliceUnit.Tier.B
			if d > DEMOTE_R and not _visible(u.car.global_position + Vector3.UP) and u.state != "roadblock" and not u.state.begins_with("ambush"):
				_demote(u)
				cars -= 1
		else:
			virt.append(u)
	_trim_tail(pp)
	virt.sort_custom(func(a, b): return a.pos.distance_squared_to(pp) < b.pos.distance_squared_to(pp))
	for u: PoliceUnit in virt:
		var d := u.pos.distance_to(pp)
		if cars < want_cars and (d < PROMOTE_R or (d < SPAWN_MAX and cars < mini(want_cars, 2))):
			if not _visible(u.pos + Vector3.UP) and d > 45.0 and _clear(u.pos):
				_promote(u)
				cars += 1
				continue
		# A unit with no car must not sit by the player (a map dot with
		# nothing there): if the player drove up to it, or it has waited in
		# plain view, it slips round to an out-of-view spot at the hold ring.
		u.hold_t = u.hold_t + dt if d < HOLD_R + 5.0 else 0.0
		if d < HOLD_R - 25.0 or u.hold_t > 3.0:
			_reposition(u, pp)
			u.hold_t = 0.0


## Moves a virtual unit to a lane point HOLD_R..HOLD_R+70 m from the player,
## out of the camera's view: ahead of the player off to one side (round a
## corner from where they're going), else further round, never straight behind.
func _reposition(u: PoliceUnit, pp: Vector3) -> void:
	var fwd := _player_heading()
	for k in 12:
		var a := (0.45 + (k / 2) * 0.25) * (1.0 if k % 2 == 0 else -1.0)
		var dir := fwd.rotated(Vector3.UP, a)
		var probe := pp + dir * (HOLD_R + 30.0)
		var nr := net.nearest(probe, Vector3.ZERO, 50.0, -1, true)
		if nr.is_empty():
			continue
		var p: Vector3 = nr["pos"]
		var d := p.distance_to(pp)
		if d < HOLD_R or d > HOLD_R + 70.0 or _visible(p + Vector3.UP):
			continue
		u.lane = nr["lane"]
		u.s = nr["s"]
		u.pos = p
		u.heading = net.lane_dir(u.lane, u.s)
		return


## Keeps the pack behind the player small: physical units trailing (behind,
## > 45 m, out of view) past the tail cap go back onto the graph, where the
## AmbushPlanner can stage them ahead again.
func _trim_tail(pp: Vector3) -> void:
	var cap: int = TAIL_CAP[clampi(heat - 1, 0, TAIL_CAP.size() - 1)]
	var fwd := _player_heading()
	var tail: Array = []
	for u in units:
		if u.car == null or not u.alive() or u.state == "roadblock" or u.state.begins_with("ambush"):
			continue
		var d := u.car.global_position - pp
		d.y = 0.0
		if d.length() > 1.0 and fwd.dot(d.normalized()) < -0.35:
			tail.append(u)
	if tail.size() <= cap:
		return
	tail.sort_custom(func(a, b): return a.car.global_position.distance_squared_to(pp) > b.car.global_position.distance_squared_to(pp))
	var extra := tail.size() - cap
	for u: PoliceUnit in tail:
		if extra <= 0:
			break
		var p := u.car.global_position
		if p.distance_to(pp) > 45.0 and not _visible(p + Vector3.UP):
			demote_away(u)
			extra -= 1


## The single tail unit allowed to close in / ram (see _think). Held for a
## few seconds, then passed on after a breather.
var _tail_id := -1
var _tail_until := 0.0
var _tail_rest_until := 0.0


func _take_tail_slot(u: PoliceUnit) -> bool:
	var now := time
	if _tail_id == u.id:
		if now < _tail_until:
			return true
		_tail_id = -1
		_tail_rest_until = now + TAIL_REST[clampi(heat - 1, 0, TAIL_REST.size() - 1)]
		return false
	if _tail_id != -1:
		var cur: PoliceUnit = _unit_by_id(_tail_id)
		if cur != null and cur.alive() and cur.car != null and now < _tail_until:
			return false
		_tail_id = -1
	if now < _tail_rest_until:
		return false
	_tail_id = u.id
	_tail_until = now + 5.0
	return true


func _unit_by_id(id: int) -> PoliceUnit:
	for u in units:
		if u.id == id:
			return u
	return null


## Frees one physical slot: the furthest unseen unit behind the player.
func recycle_tail(need_unseen := true) -> bool:
	var pp := player.global_position
	var fwd := _player_heading()
	var best: PoliceUnit = null
	var bd := 0.0
	for u in units:
		if u.car == null or not u.alive() or u.state == "roadblock" or u.state.begins_with("ambush"):
			continue
		var d := u.car.global_position - pp
		var dist := d.length()
		if dist < 40.0 or (fwd.dot(d / maxf(dist, 0.1)) > 0.2 and dist < 200.0):
			continue
		if need_unseen and _visible(u.car.global_position + Vector3.UP):
			continue
		if dist > bd:
			bd = dist
			best = u
	if best == null:
		return false
	demote_away(best)
	return true


## Back onto the road graph, and – if that leaves a map dot near the player
## with no car under it – out to the hold ring, out of view.
func demote_away(u: PoliceUnit) -> void:
	_demote(u)
	u.state = "respond"
	if u.pos.distance_to(player.global_position) < HOLD_R + 10.0:
		_reposition(u, player.global_position)


## Puts a (virtual) unit's car on its lane point, facing u.heading, moving
## at `speed` (AmbushPlanner staging).
func place_physical(u: PoliceUnit, speed: float) -> void:
	if audit.size() < 500:
		audit.append(["stage", u.pos.distance_to(player.global_position), _visible(u.pos + Vector3.UP), _ahead_of_player(u.pos)])
	var car := _take_car(u.kind)
	u.car = car
	car.place(Transform3D(Basis.looking_at(u.heading, Vector3.UP), u.pos + Vector3.UP * 0.4), u.heading * speed)
	car.reset_damage()
	u.visual = car.visual as CarVisual
	u.visual.reset_dents()
	u.visual.set_siren(true)
	u.driver = AIDriver.new(car)
	u.driver.skill = u.skill
	u.tier = PoliceUnit.Tier.B
	u.route_t = 0.0
	u.think_t = 0.0
	u.idle_t = 0.0
	u.last_watch_pos = Vector3.INF


## AmbushPlanner launched an attack: warn the player; on a pull-out at
## higher heat the nearest tail unit goes for a ram at the same time (box).
func on_ambush_launched(a: Dictionary) -> void:
	var u: PoliceUnit = a["unit"]
	ambush_launched.emit(a["kind"], u.car.global_position, a["junction_pos"])
	if a["kind"] == "pullout" and heat >= 2:
		var pp := player.global_position
		var best: PoliceUnit = null
		var bd := 60.0
		for o in units:
			if o.car and o.alive() and o != u and not o.state.begins_with("ambush") and o.state != "roadblock":
				var dd := o.car.global_position.distance_to(pp)
				if dd < bd:
					bd = dd
					best = o
		if best:
			best.state = "ram"
			best.aggression = maxf(best.aggression, 0.9)


func _clear(p: Vector3) -> bool:
	var q := PhysicsShapeQueryParameters3D.new()
	var b := BoxShape3D.new()
	b.size = Vector3(3.0, 1.6, 6.0)
	q.shape = b
	q.transform = Transform3D(Basis(), p + Vector3.UP * 1.1)
	q.collision_mask = 1 | (1 << 2)
	return get_world_3d().direct_space_state.intersect_shape(q, 1).is_empty()


func _promote(u: PoliceUnit) -> void:
	if audit.size() < 500:
		audit.append(["promote", u.pos.distance_to(player.global_position), _visible(u.pos + Vector3.UP), _ahead_of_player(u.pos)])
	var car := _take_car(u.kind)
	u.car = car
	var dir := u.heading
	car.place(Transform3D(Basis.looking_at(dir, Vector3.UP), u.pos + Vector3.UP * 0.4), dir * u.road_speed * 0.7)
	car.reset_damage()
	u.visual = car.visual as CarVisual
	u.visual.reset_dents()
	u.visual.set_siren(true)
	u.driver = AIDriver.new(car)
	u.driver.skill = u.skill
	u.tier = PoliceUnit.Tier.B
	u.route_t = 0.0
	u.think_t = 0.0
	if u.role == "interceptor":
		u.state = "intercept"


func _demote(u: PoliceUnit) -> void:
	var near := net.nearest(u.car.global_position, -u.car.global_basis.z, 40.0, -1, true)
	if near.is_empty():
		near = net.nearest(u.car.global_position, Vector3.ZERO, 300.0, -1, true)
	if not near.is_empty():
		u.lane = near["lane"]
		u.s = near["s"]
		u.pos = net.lane_point(u.lane, u.s)
		u.heading = net.lane_dir(u.lane, u.s)
	else:
		u.pos = u.car.global_position
	_return_car(u)
	u.tier = PoliceUnit.Tier.C


func _take_car(kind: String) -> Car:
	var list: Array = pool.get(kind, [])
	var car: Car
	if not list.is_empty():
		car = list.pop_back()
		car.visible = true
		car.process_mode = Node.PROCESS_MODE_INHERIT
		car.freeze = false
	else:
		car = Car.new()
		car.setup(CarCatalog.police_spec(kind), "police")
		car.name = "Police_%s_%d" % [kind, _next_id]
		add_child(car)
		var v := CarVisual.new()
		car.add_child(v)
		v.setup(car)
		car.visual = v
		car.impact.connect(_on_police_impact.bind(car))
	return car


func _return_car(u: PoliceUnit) -> void:
	if u.car == null:
		return
	var car := u.car
	u.car = null
	u.visual = null
	u.driver = null
	car.visual.set_beacon_lights(false)
	# A pooled car keeps no dented mesh copy (each one is a full body's
	# arrays: 30+ of them were ~150 MB after a long chase).
	(car.visual as CarVisual).reset_dents()
	car.freeze = true
	car.visible = false
	car.process_mode = Node.PROCESS_MODE_DISABLED
	car.global_position = Vector3(0, -500, 0)
	if not pool.has(car.spec["id"].trim_prefix("police_")):
		pool[car.spec["id"].trim_prefix("police_")] = []
	pool[car.spec["id"].trim_prefix("police_")].append(car)


func _release(u: PoliceUnit) -> void:
	_return_car(u)


func _wreck(u: PoliceUnit) -> void:
	u.state = "wrecked"
	u.wrecked_t = 0.0
	u.car.disabled = true
	u.visual.set_siren(false)
	u.visual.set_beacon_lights(false)
	if not u.counted_wreck:
		u.counted_wreck = true
		stats["wrecked"] += 1
		wrecked_count += 1
		heat_bonus += 6.0
		unit_wrecked.emit(u, true)
		if stats["wrecked"] in [1, 5, 10, 25, 50]:
			radio.emit("We've lost %d units! Requesting backup." % stats["wrecked"] if stats["wrecked"] > 1 else "Unit down! Unit down!")


func _on_police_impact(strength: float, at: Vector3, n: Vector3, other: Object, car: Car) -> void:
	if strength > 6.0:
		car.visual.dent(at, -n, clampf(strength / 70.0, 0.03, 0.22))
		var fx := get_node_or_null("../Fx")
		if fx and strength > 8.0 and other != player:
			fx.impact(at, n, strength * 0.7, car.spec["paint"])
	if other == player:
		for u in units:
			if u.car == car:
				u.hit_player_t = time


func _cleanup(pp: Vector3) -> void:
	# Wrecks stay where they died (pile-ups!) until well out of view, and
	# the oldest go first when there are too many.
	var wrecks: Array = []
	for u in units:
		if u.state == "wrecked" and u.car:
			wrecks.append(u)
	wrecks.sort_custom(func(a, b): return a.wrecked_t > b.wrecked_t)
	for i in wrecks.size():
		var u: PoliceUnit = wrecks[i]
		var far := u.car.global_position.distance_to(pp) > 160.0 and not _visible(u.car.global_position + Vector3.UP)
		var sunk := u.car.in_water and u.wrecked_t > 1.5
		# (A wreck a pile-up shoved into a wall: cleared once out of view.)
		var buried := u.wrecked_t > 1.0 and _inside_world(u.car) and not _visible(u.car.global_position + Vector3.UP)
		if far or sunk or buried or (i < wrecks.size() - max_wrecks and u.wrecked_t > 4.0):
			_return_car(u)
	var keep: Array[PoliceUnit] = []
	for u in units:
		if u.state == "wrecked" and u.car == null:
			continue
		keep.append(u)
	units = keep
	# Cars past the physics budget near a wreck pile: still fine (wrecks are cheap).


# ---------------------------------------------------------------- roadblocks
func _roadblocks_update(dt: float) -> void:
	if level() >= 2:
		_rb_t -= dt
		if _rb_t <= 0.0:
			_rb_t = rng.randf_range(20.0, 30.0) / (1.0 + (level() - 2) * 0.15)
			_spawn_roadblock()
	var pp := player.global_position
	var keep: Array = []
	for rb in roadblocks:
		var past: bool = (pp - (rb["pos"] as Vector3)).dot(rb["dir"]) > 15.0 and pp.distance_to(rb["pos"]) < 60.0
		if past and not rb["passed"]:
			rb["passed"] = true
			stats["roadblocks_escaped"] += 1
			heat_bonus += 8.0
			roadblock_escaped.emit()
			radio.emit("Suspect is through the roadblock!")
		rb["t"] += dt
		var gone: bool = rb["passed"] and pp.distance_to(rb["pos"]) > 200.0
		if rb["t"] > 90.0 and pp.distance_to(rb["pos"]) > 250.0:
			gone = true
		if gone:
			if is_instance_valid(rb["spikes"]):
				(rb["spikes"] as Node).queue_free()
			continue
		keep.append(rb)
	roadblocks = keep


## A roadblock across a straight stretch of the predicted route, 200-300 m
## ahead and out of sight – announced to the player as soon as it's placed.
func _spawn_roadblock() -> void:
	# (Any reason it can't go here: try again in a few seconds.)
	var retry := func(): _rb_t = 3.0
	if intercept_point == Vector3.INF or physical_count() + 3 > max_cars + 2:
		retry.call()
		return
	var near := net.nearest(intercept_point, Vector3.ZERO, 40.0, -1, true)
	if near.is_empty():
		retry.call()
		return
	var lane: int = near["lane"]
	var s: float = near["s"]
	var p := net.lane_point(lane, s)
	if p.distance_to(player.global_position) < 150.0 or _visible(p + Vector3.UP):
		retry.call()
		return
	var dir := net.lane_dir(lane, s)
	# Is it straight here? (a roadblock round a blind bend would be unfair)
	if net.lane_dir(lane, s - 25.0).dot(dir) < 0.92:
		retry.call()
		return
	# Centre it on the road, not the lane: the lane is offset from the middle.
	var right0 := Vector3(-dir.z, 0.0, dir.x)
	var other := net.nearest(p - right0 * 6.0, -dir, 9.0, lane, true)
	if not other.is_empty():
		p = (p + (other["pos"] as Vector3)) * 0.5
	var right := Vector3(-dir.z, 0.0, dir.x)
	var rb := {"pos": p, "dir": dir, "units": [], "spikes": null, "passed": false, "t": 0.0}
	var n := 2 if level() < 5 else 3
	var gap := rng.randi() % (n + 1)  # a gap somewhere – escapable by design
	var slots := [-6.0, 0.0, 6.0] if n == 3 else [-3.5, 3.5]
	for i in slots.size():
		if i == gap and n == 3:
			continue
		var kind := "heavy" if level() >= 4 and i == 1 else ("interceptor" if level() >= 30 else "patrol")
		var u := PoliceUnit.new()
		u.id = _next_id
		_next_id += 1
		u.kind = kind
		u.role = "blocker"
		u.state = "roadblock"
		u.block_dir = dir
		var at := p + right * float(slots[i]) * 1.1 + Vector3.UP * 0.4
		var car := _take_car(kind)
		u.car = car
		var yaw_dir := right if i % 2 == 0 else -right
		car.place(Transform3D(Basis.looking_at(yaw_dir.rotated(Vector3.UP, rng.randf_range(-0.3, 0.3)), Vector3.UP), at))
		car.reset_damage()
		u.visual = car.visual as CarVisual
		u.visual.reset_dents()
		u.visual.set_siren(true)
		u.driver = AIDriver.new(car)
		u.driver.brake_hold = true
		u.tier = PoliceUnit.Tier.B
		u.spawn_time = time
		units.append(u)
		(rb["units"] as Array).append(u.id)
	if level() >= 3:
		var sp := SpikeStrip.new()
		sp.player = player
		add_child(sp)
		sp.global_transform = Transform3D(Basis.looking_at(dir, Vector3.UP), p - dir * 14.0 + right * rng.randf_range(-3.0, 3.0))
		sp.spiked.connect(func(): stats["spiked"] += 1; spiked.emit())
		rb["spikes"] = sp
	roadblocks.append(rb)
	roadblock_spawned.emit(p)
	radio.emit("Roadblock set up on the suspect's route!")


# ---------------------------------------------------------------- helicopter
func _heli_update() -> void:
	if level() >= 3 and heli == null:
		heli = PoliceHeli.new()
		heli.target = player
		add_child(heli)
		heli.global_position = player.global_position + Vector3(-200, 90, -200)
		radio.emit("Air support is overhead.")


# ---------------------------------------------------------------- capture
## Benchmarks / pressure tests (--nobust): the chase never ends.
var no_bust := false
func _bust_update(dt: float, pp: Vector3) -> void:
	if busted_flag or no_bust:
		return
	var near := 0
	for u in units:
		if u.car and u.alive() and u.car.global_position.distance_to(pp) < BUST_R:
			near += 1
	var slow := player.speed < 3.5
	var rate := 0.0
	if player.disabled:
		rate = 0.45 + near * 0.15
	elif slow and near > 0:
		rate = 0.22 + 0.14 * near
	if rate > 0.0:
		bust = minf(1.0, bust + rate * dt)
	else:
		bust = maxf(0.0, bust - dt * (0.9 if player.speed > 8.0 else 0.35))
	if bust >= 1.0:
		busted_flag = true
		busted.emit()


## Where the pressure comes from (benchmarks, tests): sampled 4x a second.
##   samples       seconds sampled (x4)
##   windshield    samples with a police car visible AHEAD within 140 m
##   ahead / behind / side   car-samples of physical police within 150 m
##   close_ahead / close_behind  units that first came within 14 m from that side
var pressure := {"samples": 0, "windshield": 0, "ahead": 0, "behind": 0, "side": 0, "close_ahead": 0, "close_behind": 0}
var _press_t := 0.0
var _close_seen := {}


func _sample_pressure(dt: float, pp: Vector3) -> void:
	_press_t -= dt
	if _press_t > 0.0:
		return
	_press_t = 0.25
	pressure["samples"] += 1
	var fwd := _player_heading()
	var ws := false
	for u in units:
		if u.car == null or not u.alive() or u.state == "roadblock":
			continue
		var d := u.car.global_position - pp
		d.y = 0.0
		var dist := d.length()
		if dist > 150.0 or dist < 0.1:
			continue
		var a := fwd.dot(d / dist)
		if a > 0.35:
			pressure["ahead"] += 1
			if dist < 140.0 and not ws and _visible(u.car.global_position + Vector3.UP):
				ws = true
		elif a < -0.35:
			pressure["behind"] += 1
		else:
			pressure["side"] += 1
		if dist < 14.0 and not _close_seen.has(u.id):
			_close_seen[u.id] = true
			pressure["close_ahead" if a > 0.0 else "close_behind"] += 1
	if ws:
		pressure["windshield"] += 1


func nearby_police(p: Vector3, r: float) -> int:
	var n := 0
	for u in units:
		if u.car and u.alive() and u.car.global_position.distance_to(p) < r:
			n += 1
	return n


## For the minimap and audio: [[pos, kind, state], ...]
func unit_markers() -> Array:
	var out: Array = []
	for u in units:
		out.append([u.world_pos(), u.kind, u.state, u.car != null])
	return out


func _heat_radio(h: int) -> String:
	match h:
		2: return "All units: interceptors and heavy units only. Ram on sight."
		3: return "Citywide lockdown. Heavy armour on every road."
	return "Heat level %d. Nothing is held back." % h


static func _compass(d: Vector3) -> String:
	var a := fposmod(rad_to_deg(atan2(d.x, -d.z)), 360.0)
	return ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][int((a + 22.5) / 45.0) % 8]
