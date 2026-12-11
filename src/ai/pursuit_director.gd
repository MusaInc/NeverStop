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


## What each heat ADDS in tactics (2026-12 police intelligence pass): the
## numbers above scale the response, these make it smarter. Gated on the heat
## the player sees (level() is x10 and opened every old gate at heat 1).
##   flank     units sent down the second-likeliest predicted route
##   reserve   units held on the road graph: behind a player who keeps
##             turning round, else round the sides; they stand in for losses
##   contain   units posted on the exits of a loop the player keeps driving
##   adapt     how strongly the read on the player (PursuitIntel) shapes things
##   grace     s after a spin-out before anyone attacks again (a way out)
##   box_after s slow among police before they box the player in
##   ring      m: with the player slowed, units that aren't boxing or on an
##             attack hold a perimeter this far out, covering the exits,
##             instead of piling on (a pile of 13 cars left no way out)
##   roadblock random roadblocks (gate guards are separate); spikes with them
const TACTICS := [
	{"flank": 0, "reserve": 0, "contain": 0, "adapt": 0.3, "grace": 1.7, "box_after": 2.0, "ring": 34.0, "roadblock": false, "spikes": false, "heli": false},
	{"flank": 1, "reserve": 1, "contain": 0, "adapt": 0.55, "grace": 1.4, "box_after": 1.5, "ring": 30.0, "roadblock": false, "spikes": false, "heli": false},
	{"flank": 2, "reserve": 2, "contain": 2, "adapt": 0.75, "grace": 1.1, "box_after": 1.0, "ring": 26.0, "roadblock": true, "spikes": false, "heli": true},
	{"flank": 2, "reserve": 2, "contain": 3, "adapt": 0.9, "grace": 0.9, "box_after": 1.0, "ring": 22.0, "roadblock": true, "spikes": true, "heli": true},
	{"flank": 3, "reserve": 3, "contain": 4, "adapt": 1.0, "grace": 0.8, "box_after": 0.9, "ring": 19.0, "roadblock": true, "spikes": true, "heli": true},
	{"flank": 3, "reserve": 3, "contain": 4, "adapt": 1.0, "grace": 0.7, "box_after": 0.8, "ring": 17.0, "roadblock": true, "spikes": true, "heli": true},
]


func tactics() -> Dictionary:
	return TACTICS[clampi(heat - 1, 0, TACTICS.size() - 1)]


## How much a style score counts at this heat.
func adapt(score: float) -> float:
	return score * float(tactics()["adapt"])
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
## The read on how the player drives (this chase only).
var intel: PursuitIntel
## Flankers share one field to a point on the second-likeliest route ahead.
var flank_field: RoadNet.Field
var flank_point := Vector3.INF
var _flank_job: RoadNet.FieldJob
var _flank_t := 0.0
var _roles_t := 0.0
var _last_spin_t := -10.0
## Tactical events (bench / report): role changes and why.
var tactic_stats := {}
## Physical units allowed to trail the player (the rest are recycled out of
## view and come back as interceptors ahead).
const TAIL_CAP := [2, 3, 3, 4]
## Attackers allowed to work the player from behind at once, by heat: from
## heat 2 a second one takes the other side (a pincer).
const ATTACKERS := [4, 5, 6, 8]
const TAIL_REST := [1.5, 1.0, 0.6, 0.3]   # s between tail attackers, by heat


func setup(p_game: Node, p_net: RoadNet, p_player: Car, p_camera: ChaseCamera) -> void:
	game = p_game
	net = p_net
	player = p_player
	camera = p_camera
	_ray.collision_mask = 1
	_chase_job = RoadNet.FieldJob.new(net)
	_icpt_job = RoadNet.FieldJob.new(net)
	_flank_job = RoadNet.FieldJob.new(net)
	ambush = AmbushPlanner.new(self)
	intel = PursuitIntel.new(self)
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
	_gate_guarded = Vector3.INF
	gate_guards = 0
	bust = 0.0
	busted_flag = false
	_spawn_t = 0.3
	_rb_t = 16.0
	stats = {"wrecked": 0, "roadblocks_escaped": 0, "spiked": 0, "max_units": 0}
	pressure = {"samples": 0, "windshield": 0, "ahead": 0, "behind": 0, "side": 0, "close_ahead": 0, "close_behind": 0}
	_close_seen = {}
	for k in combat:
		combat[k] = {} if combat[k] is Dictionary else (0 if combat[k] is int else 0.0)
	_tail.clear()
	_last_pit = -10.0
	_last_spin_t = -10.0
	intel.clear()
	flank_field = null
	flank_point = Vector3.INF
	_flank_t = 0.0
	_roles_t = 1.0
	tactic_stats = {}
	_boxing = false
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
	if _flank_job:
		_flank_job.finish()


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
	_tick += 1
	var h := heat_for_time(time + heat_bonus)
	if h != heat:
		heat = h
		heat_changed.emit(heat)
		radio.emit(_heat_radio(heat))
	# The player's lane (a road-graph search): 20 Hz is plenty for what reads
	# it (flow-field seeds, intercept and ambush planning).
	if _tick % 3 == 0 or _player_lane < 0:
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
	intel.update(dt)
	_flank_t -= dt
	if _flank_t <= 0.0:
		_flank_t = 2.0
		_update_flank()
	Prof.begin("dir_fields")
	if not _chase_job.done and _chase_job.step(900):
		chase_field = _chase_job.field
	if not _icpt_job.done and _icpt_job.step(500):
		intercept_field = _icpt_job.field
	if not _flank_job.done and _flank_job.step(400):
		flank_field = _flank_job.field
	Prof.end("dir_fields")
	# Roles are re-dealt once a second (a few distance checks per unit).
	_roles_t -= dt
	if _roles_t <= 0.0:
		_roles_t = 1.0
		Prof.begin("dir_roles")
		_assign_roles()
		Prof.end("dir_roles")
	Prof.begin("dir_dispatch")
	_dispatch(dt)
	Prof.end("dir_dispatch")
	Prof.begin("ambush")
	ambush.update(dt)
	Prof.end("ambush")
	var space := get_world_3d().direct_space_state
	var pp := player.global_position
	_box_t -= dt
	if _box_t <= 0.0:
		_box_t = 0.25
		_box_update()
	_physical.clear()
	for u in units:
		if u.car and u.alive():
			_physical.append(u.car)
	Prof.begin("dir_units")
	for u in units:
		_update_unit(u, dt, space, pp)
	_check_pits()
	Prof.end("dir_units")
	# Promotion/demotion at 20 Hz (it sorts every virtual unit by distance).
	_tiers_dt += dt
	if _tick % 3 == 1:
		Prof.begin("dir_tiers")
		_tiers(pp, _tiers_dt)
		_tiers_dt = 0.0
		Prof.end("dir_tiers")
	Prof.begin("dir_rest")
	_roadblocks_update(dt)
	_gate_guard_update()
	_heli_update()
	_bust_update(dt, pp)
	# Wreck clean-up (ray casts, a sort, the unit list rebuilt): 4 Hz.
	if _tick % 15 == 2:
		_cleanup(pp)
	Prof.end("dir_rest")
	stats["max_units"] = maxi(stats["max_units"], alive_count())
	_sample_pressure(dt, pp)
	_sample_combat(dt, pp)
	Prof.end("director")


var _was_spun := false
var _was_touching := false


func _sample_combat(dt: float, pp: Vector3) -> void:
	combat["time"] += dt
	var spun := player.spin_out_t > 0.0
	if spun and not _was_spun:
		combat["spins"] += 1
		_last_spin_t = time
	_was_spun = spun
	combat["bust_peak"] = maxf(float(combat["bust_peak"]), bust)
	var nd := INF
	for u in units:
		if u.car and u.alive() and u.state != "roadblock":
			nd = minf(nd, u.car.global_position.distance_to(pp))
	if nd < 25.0:
		combat["near_t"] += dt
	var touching := false
	for b in player.get_colliding_bodies():
		if b is Car and (b as Car).role == "police":
			touching = true
			break
	if touching:
		combat["touch_t"] = float(combat.get("touch_t", 0.0)) + dt
		if not _was_touching:
			combat["touches"] = int(combat.get("touches", 0)) + 1
			if player.speed > 15.0:
				combat["fast_touches"] = int(combat.get("fast_touches", 0)) + 1
	_was_touching = touching
	if Engine.get_physics_frames() % 30 == 0:
		var hs: Dictionary = combat.get("states", {})
		for u in units:
			if u.car and u.alive() and u.car.global_position.distance_to(pp) < 60.0:
				hs[u.state] = int(hs.get(u.state, 0)) + 1
		combat["states"] = hs
	if nd < 300.0:
		combat["nearest_sum"] += nd
		combat["nearest_n"] += 1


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
		if intel and _player_lane >= 0 and int(_player_near["lane"]) != _player_lane:
			intel.on_lane_change(_player_lane, int(_player_near["lane"]))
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
	# (Above ~0.95 a driver overcooks corners into walls: smarter, not braver.)
	u.skill = clampf(rng.randf_range(0.84, 0.91) + heat * 0.015, 0.84, 0.95)
	u.aggression = clampf(rng.randf_range(0.3, 0.8) + level() * 0.04, 0.0, 1.0)
	u.flank = rng.randf_range(-2.5, 2.5)
	u.road_speed = (CarCatalog.police_spec(kind)["top_speed"] as float) * 0.8
	u.tier = PoliceUnit.Tier.C
	u.spawn_time = time
	u.state = "intercept" if role == "interceptor" else "respond"
	u.home_role = role
	u.role_t = time
	units.append(u)
	if audit.size() < 3000:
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
			var why := "disabled" if c.disabled else "upside" if c.upside_time > 2.0 else "health" if c.health < 0.12 else "stuck" if c.stuck_time > 6.0 else "water"
			var wh: Dictionary = combat.get("why", {})
			wh[why] = int(wh.get(why, 0)) + 1
			combat["why"] = wh
			_wreck(u)
			return
		Prof.begin("dir_watch")
		var gone := u.state != "roadblock" and u.state != "ambush_wait" and _watchdog(u, dt, pp)
		Prof.end("dir_watch")
		if gone:
			return
		# Awareness: line of sight (or the helicopter) refreshes last-seen.
		var d := c.global_position.distance_to(pp)
		Prof.begin("dir_los")
		var sees := d < 220.0 and (heli != null or _los(c.global_position, pp))
		Prof.end("dir_los")
		if sees:
			u.last_seen = pp
			u.seen_t = 0.0
		else:
			u.seen_t += dt
		if d < 12.0:
			u.close_time += dt
		# Catch-up out of sight: a unit far behind that you can't see runs
		# a little hotter (never in view, never close: no rubber-band you
		# could catch it doing).
		var far_behind := heat >= 3 and d > 90.0 and not sees and (c.global_position - pp).dot(_player_heading()) < 0.0
		c.pace = move_toward(c.pace, (1.12 + 0.04 * mini(heat, 3)) if far_behind else 1.0, dt * 0.5)
		u.visual.set_siren(true)
		if u.state.begins_with("ambush"):
			return  # driven by the AmbushPlanner
		u.think_t -= dt
		var period := 0.0 if u.tier == PoliceUnit.Tier.A else 0.2
		if u.think_t <= 0.0:
			u.think_t = period
			Prof.begin("dir_think")
			_think(u, d, sees)
			Prof.end("dir_think")
		Prof.begin("dir_drive")
		u.driver.update(dt, space)
		Prof.end("dir_drive")
	else:
		# Tier C (no car, never drawn): stepped at 20 Hz, a third of them each
		# tick, with the time they're owed, so they cover the same road.
		u.virt_dt += dt
		if (u.get_instance_id() + _tick) % 3 == 0:
			Prof.begin("dir_virtual")
			_advance_virtual(u, u.virt_dt)
			Prof.end("dir_virtual")
			u.virt_dt = 0.0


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
		var wh2: Dictionary = combat.get("why", {})
		wh2["watchdog"] = int(wh2.get("watchdog", 0)) + 1
		combat["why"] = wh2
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
	drv.direct_vel = Vector3.ZERO
	drv.direct_omega = player.angular_velocity.y
	drv.chase = false
	drv.closing = 8.0
	drv.lateral_offset = 0.0
	drv.speed_cap = 999.0
	drv.lead_max = 1.6
	if u.state == "roadblock":
		drv.brake_hold = true
		# A roadblock car rejoins the chase once the player is past it.
		if d > 25.0 and (pp - c.global_position).dot(u.block_dir) > 20.0:
			u.state = "pursue"
		return
	if u.state in ["contain", "reserve"] and not (sees and d < 70.0):
		# Posted: parked with the lights on, a visible threat to drive round
		# (the director releases it when the player comes near).
		drv.brake_hold = true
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
				u.state = "ram"
			_:
				u.state = "ram" if (d < 60.0 and not ahead_of_player) else "pursue"
		# A paced number of attackers from behind (the threat is meant to come
		# from ahead): the rest of the tail hangs back until it's their turn.
		if u.state == "ram" or (u.state == "pursue" and d < 30.0):
			if not _take_tail_slot(u):
				u.state = "pursue"
		# Just spun out: a moment to recover before anyone piles in (the
		# near-escape; shorter at higher heat).
		if u.state == "ram" and time - _last_spin_t < float(tactics()["grace"]):
			u.state = "pursue"
		# Slow or stopped among police: they close the gaps round you.
		if _boxing and u.box_slot >= 0 and d < 45.0:
			u.state = "box"
		# The rest hold a perimeter on the exits (see TACTICS "ring").
		elif _slow_t >= 0.5 and player.speed < 7.0 and not _tail.has(u.id) and d < float(tactics()["ring"]) + 25.0:
			u.state = "ring"
	elif u.state in ["pursue", "ram", "block", "contain", "reserve", "ring"]:
		u.state = "flank" if u.role == "flanker" else ("respond" if u.role != "interceptor" else "intercept")
	match u.state:
		"pursue":
			# Tail the player, offset to one side so a pack spreads across the road.
			var side := Vector3(-player_fwd.z, 0.0, player_fwd.x)
			drv.direct_target = pp - player_fwd * clampf(6.0 + player.speed * 0.12, 5.0, 12.0) + side * u.flank
			drv.direct_vel = pv
			drv.speed_cap = maxf(player.speed + 14.0, 18.0)
			drv.chase = true
			if _tail.has(u.id):
				if d < 14.0:
					drv.direct_target = pp
					drv.closing = 12.0
					drv.ram = true
			elif d < 40.0 and not ahead_of_player:
				# Waiting its turn: a visible following gap, not a bumper
				# (wider against a player who has been ramming police).
				var gap := (8.0 + player.speed * 0.12) * (1.0 + 0.6 * adapt(intel.ram()))
				drv.direct_target = pp - player_fwd * gap + side * u.flank * 1.6
				drv.speed_cap = maxf(player.speed + (3.0 if d > gap else -3.0), 6.0)
		"ram":
			_pit(u, d)
		"box":
			_box(u)
		"ring":
			# Out to the perimeter on its own bearing (spread round the
			# player by unit id so they don't all take the same side), then
			# hold there, nose in.
			var ring_r: float = tactics()["ring"]
			var away := c.global_position - pp
			away.y = 0.0
			away = away.normalized() if away.length() > 0.5 else player_fwd
			away = away.rotated(Vector3.UP, (float(u.id % 5) - 2.0) * 0.12)
			var spot := pp + away * ring_r
			var dd := c.global_position.distance_to(spot)
			drv.direct_target = spot
			drv.speed_cap = clampf(dd * 0.6, 0.0, 12.0)
			if dd < 4.0:
				drv.brake_hold = true
		"flank":
			# Down the alternative route; the shared field leads there.
			_route(u, flank_field if flank_field else chase_field)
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
			# The player turned off: the point it was going for is behind
			# them now. Give it up and take the chase field instead.
			elif intercept_point != Vector3.INF and (intercept_point - pp).dot(player_fwd) < -30.0 and ahead_of_player:
				u.state = "respond"
				u.route_t = 0.0
				tactic_stats["intercept:abandoned"] = int(tactic_stats.get("intercept:abandoned", 0)) + 1
		_:
			# Respond: drive the road graph to the player (or where last seen).
			_route(u, chase_field)
	if u.state != "ram":
		u.pit_phase = ""
	# Spacing: aim away from other police close by (packs used to converge
	# on the same point and take each other out).
	if drv.direct_target != Vector3.INF and u.state != "box":
		var sep := Vector3.ZERO
		var cp := c.global_position
		for o: Car in _physical:
			if o == c:
				continue
			var dv2 := cp - o.global_position
			dv2.y = 0.0
			var dl := dv2.length()
			if dl < 7.0 and dl > 0.1:
				sep += dv2 / dl * (7.0 - dl) / 7.0
		if sep != Vector3.ZERO:
			drv.direct_target += sep.limit_length(1.0) * 3.0
	if u.state != "block" and u.state != "roadblock":
		drv.avoid_bias = u.flank


## PIT manoeuvre (the real one, not a rear-end): 1) align – come up beside
## the player's rear quarter at their speed, front bumper level with their
## rear wheel; 2) strike – steer into the quarter. A clean strike (contact
## with sideways push while both are moving) spins the player out: no big
## impact speed needed, which is what made the old ram miss or just shove.
func _pit(u: PoliceUnit, d: float) -> void:
	var drv := u.driver
	var c := u.car
	var pp := player.global_position
	var pf := _player_heading()
	var side := Vector3(-pf.z, 0.0, pf.x)
	if u.pit_phase == "":
		# Straight in at the rear quarter (the align-first dance spent
		# seconds matching speed beside the player before committing); the
		# PIT twist happens once it gets alongside.
		# (Against a player who rams police: line up alongside first rather
		# than drive into the bumper they're swinging.)
		u.pit_phase = "align" if rng.randf() < adapt(intel.ram()) else "ram"
		u.pit_t = 0.0
		combat["aligns"] = int(combat.get("aligns", 0)) + 1
		# Work the side it's already on (crossing behind the player is slow).
		var rel := c.global_position - pp
		u.pit_side = signf(rel.dot(side)) if absf(rel.dot(side)) > 0.5 else (signf(u.flank) if u.flank != 0.0 else 1.0)
	u.pit_t += 0.2 if u.tier != PoliceUnit.Tier.A else get_physics_process_delta_time()
	var ps: Vector3 = player.spec["size"]
	var cs: Vector3 = c.spec["size"]
	var lat := ps.x * 0.5 + cs.x * 0.5 + 0.35
	var rel2 := c.global_position - pp
	var along := rel2.dot(pf)                 # + = ahead of the player's centre
	var across := rel2.dot(side) * u.pit_side  # + = on our side
	var dv := (c.linear_velocity - player.linear_velocity).length()
	drv.direct_vel = player.linear_velocity
	drv.ram = true
	drv.chase = true
	drv.lead_max = 0.5
	if u.pit_phase == "align":
		# Nose level with the player's rear axle, one car-width out.
		var spot := pp - pf * (ps.z * 0.5 - cs.z * 0.5 + 0.2) + side * u.pit_side * lat
		drv.direct_target = spot
		# Close the gap fast from behind, match speed when there.
		var gap := (spot - c.global_position).dot(pf)
		drv.speed_cap = maxf(player.speed + clampf(gap * 1.2, -4.0, 20.0), 6.0)
		drv.closing = clampf(6.0 + gap * 0.5, 4.0, 16.0)
		var lined_up := absf(along + (ps.z * 0.5 - cs.z * 0.5)) < cs.z * 0.7 and across > lat * 0.4 and across < lat * 2.2 and dv < 8.0
		if lined_up and player.speed > 8.0:
			u.pit_phase = "strike"
			u.pit_t = 0.0
			combat["strikes"] = int(combat.get("strikes", 0)) + 1
		elif u.pit_t > 1.4:
			# Can't line up (corners, traffic): just ram the quarter for a bit.
			u.pit_phase = "ram"
			u.pit_t = 0.0
	elif u.pit_phase == "ram":
		var beside := absf(along + (ps.z * 0.5 - cs.z * 0.5)) < cs.z * 0.6 and across > lat * 0.4 and across < lat * 1.8 and dv < 9.0
		if beside and player.speed > 8.0 and u.pit_t > 0.3:
			u.pit_phase = "strike"
			u.pit_t = 0.0
			combat["strikes"] = int(combat.get("strikes", 0)) + 1
		# (Aim through the quarter, not beside it: the old point 1.2 m out
		# just ran alongside.)
		drv.direct_target = pp - pf * (ps.z * 0.3) - side * u.pit_side * 0.5
		drv.lead_max = 1.2
		drv.closing = 14.0
		drv.speed_cap = player.speed + 22.0
		if u.pit_t > 5.0:
			u.pit_phase = "align"
			u.pit_t = 0.0
	else:
		# Strike: turn into the rear quarter, a touch faster than the player.
		# (Aim past the centre line: the nose cuts into the quarter, not beside it.)
		drv.direct_target = pp - pf * (ps.z * 0.38) - side * u.pit_side * 1.0
		drv.closing = 11.0
		drv.speed_cap = player.speed + 12.0
		if u.pit_t > 1.2:
			u.pit_phase = "ram"
			u.pit_t = 0.0


## Called every physics frame: a police car in its PIT strike touching the
## player's rear quarter with a sideways shove spins them out.
func _check_pits() -> void:
	var pit_cd := 3.0 if heat <= 2 else 2.0
	if player.spin_out_t > 0.0 or time - _last_pit < pit_cd or player.speed < 7.0:
		return
	var pf := _player_heading()
	var side := Vector3(-pf.z, 0.0, pf.x)
	var ps: Vector3 = player.spec["size"]
	for u in units:
		if u.car == null or u.pit_phase not in ["strike", "ram"] or not u.car.get_colliding_bodies().has(player):
			continue
		var rel := u.car.global_position - player.global_position
		var along := rel.dot(pf)
		if along > ps.z * 0.3:
			continue   # level with the front: a side swipe, not a PIT
		# Sideways speed into the player (police relative to player).
		var push := -(u.car.linear_velocity - player.linear_velocity).dot(side * u.pit_side)
		if push < 0.8:
			continue
		_last_pit = time
		combat["pits"] += 1
		player.spin_out_t = clampf(0.85 + push * 0.08, 0.85, 1.4)
		player.drift_mode = false
		# Shoved at the tail: the tail goes away from the police car.
		var r_arm := -pf * (ps.z * 0.4)
		var f := -side * u.pit_side
		var yaw := signf(r_arm.cross(f).y)
		var av := player.angular_velocity
		player.angular_velocity = Vector3(av.x, av.y * 0.4 + yaw * clampf(2.2 + push * 0.25, 2.2, 3.6), av.z)
		u.pit_phase = "align"
		u.pit_t = 0.0
		radio.emit("PIT! PIT! PIT!")
		break


var _last_pit := -10.0
var _box_t := 0.0


## Box-in: with the player slow (< 7 m/s) and two or more units close, up to
## four take slots round them – behind, ahead, either side – and stop there.
var _boxing := false
var _physical: Array[Car] = []   # this frame's live police cars (spacing)
var _tick := 0
var _tiers_dt := 0.0
var _slow_t := 0.0


func _box_update() -> void:
	var pp := player.global_position
	# (Slow for a moment at a junction isn't stopped: it must last.)
	_slow_t = _slow_t + 0.25 if player.speed < (9.0 if _boxing else 5.0) else 0.0
	var slow := _slow_t >= float(tactics()["box_after"])
	var near: Array = []
	for u in units:
		u.box_slot = -1
		if u.car and u.alive() and u.state not in ["roadblock", "wrecked"] and not u.state.begins_with("ambush"):
			var dd := u.car.global_position.distance_to(pp)
			if dd < 45.0:
				near.append([dd, u])
	_boxing = slow and near.size() >= 2
	if not _boxing:
		return
	near.sort_custom(func(a, b): return float(a[0]) < float(b[0]))
	# Nearest unit to each slot (greedy).
	var slots := _box_slots()
	var taken := {}
	for si in slots.size():
		var best: PoliceUnit = null
		var bd := INF
		for e in near:
			var uu: PoliceUnit = e[1]
			if taken.has(uu.id):
				continue
			var dd2 := uu.car.global_position.distance_to(slots[si])
			if dd2 < bd:
				bd = dd2
				best = uu
		if best:
			taken[best.id] = true
			best.box_slot = si


func _box_slots() -> Array:
	var pp := player.global_position
	var pf := _player_heading()
	var side := Vector3(-pf.z, 0.0, pf.x)
	var ps: Vector3 = player.spec["size"]
	var l := ps.z * 0.5 + 3.0
	var w := ps.x * 0.5 + 1.7
	return [pp - pf * l, pp + pf * l, pp + side * w, pp - side * w]


func _box(u: PoliceUnit) -> void:
	var drv := u.driver
	var slots := _box_slots()
	if u.box_slot < 0 or u.box_slot >= slots.size():
		u.state = "pursue"
		return
	var spot: Vector3 = slots[u.box_slot]
	var dd := u.car.global_position.distance_to(spot)
	drv.direct_target = spot
	drv.direct_vel = player.linear_velocity
	drv.lead_max = 0.4
	drv.ram = true
	drv.chase = true
	drv.speed_cap = clampf(dd * 0.9 + player.speed, 2.0, 22.0)
	if dd < 1.6 and player.speed < 3.0:
		drv.brake_hold = true


func _route(u: PoliceUnit, f: RoadNet.Field) -> void:
	var c := u.car
	# route_t = when this unit may re-plan (director clock). It used to count
	# down 0.2 a call, assuming a 0.2 s think period, but Tier A thinks every
	# tick: those units re-pathed ~12x more often than meant.
	if time < u.route_t and u.driver.remaining() > 12 and u.driver.off_route() < 12.0:
		return
	u.route_t = time + 1.0
	var near := net.nearest(c.global_position, -c.global_basis.z, 30.0)
	if near.is_empty():
		u.driver.direct_target = player.global_position
		return
	u.driver.set_path(net.route(f, near["lane"], near["s"], 160.0 + c.speed * 3.0))


# ------------------------------------------------------- tactical roles
## The flank point: on the SECOND-likeliest predicted route (AmbushPlanner),
## far enough ahead that a flanker coming down a parallel road gets there
## first. Several hypotheses, not one: the main route is the interceptors'
## and the ambushes'; this covers the way the player might break instead. A
## NOS-heavy player is met further out. Only while a flanker needs it.
func _update_flank() -> void:
	var need := false
	for u in units:
		if u.role == "flanker" and u.alive():
			need = true
			break
	if not need or not _flank_job.done:
		return
	var routes: Array = ambush.routes
	if routes.size() < 2:
		flank_point = intercept_point
		if flank_point != Vector3.INF:
			_flank_job.start(flank_point)
		return
	# The likeliest route that splits off the main one early.
	var main: PackedInt32Array = routes[0]["nodes"]
	var pick: Dictionary = routes[1]
	for r in routes.slice(1, 4):
		var nodes: PackedInt32Array = r["nodes"]
		var shared := 0
		while shared < mini(nodes.size(), main.size()) and nodes[shared] == main[shared]:
			shared += 1
		if shared < nodes.size() - 2:
			pick = r
			break
	var nodes2: PackedInt32Array = pick["nodes"]
	var dists: PackedFloat32Array = pick["dist"]
	var want := clampf(player.speed * 8.0, 110.0, 300.0) * (1.0 + 0.35 * adapt(intel.nos()))
	var at := nodes2.size() - 1
	for i in nodes2.size():
		if dists[i] >= want:
			at = i
			break
	var n := nodes2[at]
	flank_point = net.lane_point(net.node_lane[n], net.node_s[n])
	_flank_job.start(flank_point)


## Re-deals roles once a second, by what each unit can actually do now:
##   * an attacker that has lost touch (far behind, out of sight) is wasted
##     in the tail: it becomes a flanker (from heat 2) or drops to reserve;
##   * a flanker the player has passed, or that has made contact, rejoins as
##     a pursuer (a failed flank turns into a renewed chase);
##   * reserves and containment posts are kept filled from units on the road
##     graph, placed out of view: behind a player who keeps turning round,
##     on the exits of a loop the player keeps driving.
func _assign_roles() -> void:
	var tc := tactics()
	var pp := player.global_position
	var fwd := _player_heading()
	var flankers := 0
	var reserves := 0
	var posts := 0
	for u in units:
		if not u.alive():
			continue
		match u.role:
			"flanker":
				flankers += 1
			"reserve":
				reserves += 1
			"contain":
				posts += 1
	# 1) Physical units: lost touch -> flank / reserve; flank done -> pursue.
	for u in units:
		if not u.alive() or u.car == null or u.state == "roadblock" or u.state.begins_with("ambush"):
			continue
		var rel := u.car.global_position - pp
		var d := rel.length()
		var behind := rel.dot(fwd) < -20.0
		if u.role == "flanker":
			var passed := flank_point == Vector3.INF or (flank_point - pp).dot(fwd) < -10.0
			if (d < 55.0 and u.seen_t < 0.5) or (passed and behind and d > 90.0) or time - u.role_t > 30.0:
				_set_role(u, "pursuer", "flank_done" if d < 55.0 else "flank_failed")
				flankers -= 1
			continue
		if u.role in ["pursuer", "aggressor", "interceptor"] and behind and d > 85.0 and u.seen_t > 4.0 and time - u.role_t > 6.0:
			if flankers < int(tc["flank"]):
				_set_role(u, "flanker", "lost_touch")
				u.state = "flank"
				u.route_t = 0.0
				flankers += 1
	# 2) Virtual units: reserves and containment posts.
	var want_posts: int = int(tc["contain"]) if intel.circle > 0.5 and intel.loop_center != Vector3.INF else 0
	var want_res: int = int(tc["reserve"])
	if want_posts == 0 and posts > 0:
		for u in units:
			if u.role == "contain":
				_set_role(u, u.home_role, "contain_off")
	# Release what has done its job (player close) or waited long enough.
	for u in units:
		if not u.alive() or u.role not in ["reserve", "contain"]:
			continue
		var d2 := u.world_pos().distance_to(pp)
		var wait := 45.0 if u.role == "contain" else 30.0
		if d2 < (75.0 if u.role == "contain" else 160.0) or time - u.role_t > wait:
			_set_role(u, u.home_role, u.role + "_released")
	posts = 0
	reserves = 0
	for u in units:
		if u.alive():
			posts += 1 if u.role == "contain" else 0
			reserves += 1 if u.role == "reserve" else 0
	if posts >= want_posts and reserves >= want_res:
		return
	# Candidates: virtual, not committed to an ambush, nearest first.
	var cands: Array = []
	for u in units:
		if u.alive() and u.car == null and u.role in ["pursuer", "aggressor", "interceptor", "heavy"] and not ambush.is_ambusher(u):
			cands.append(u)
	if cands.is_empty():
		return
	cands.sort_custom(func(a, b): return a.pos.distance_squared_to(pp) < b.pos.distance_squared_to(pp))
	var ci := 0
	while posts < want_posts and ci < cands.size():
		var u: PoliceUnit = cands[ci]
		ci += 1
		var a := TAU * float(posts) / float(maxi(want_posts, 1)) + rng.randf_range(-0.3, 0.3)
		var c := intel.loop_center
		var r := clampf(intel.loop_radius + 70.0, 120.0, 320.0)
		if _post(u, c + Vector3(cos(a), 0.0, sin(a)) * r, 80.0):
			_set_role(u, "contain", "loop")
			posts += 1
	var rev := adapt(intel.reverse())
	while reserves < want_res and ci < cands.size():
		var u: PoliceUnit = cands[ci]
		ci += 1
		# A player who keeps turning round meets reserves on the way back;
		# otherwise they wait off to the sides of the way ahead.
		var dir := -fwd if rng.randf() < 0.25 + rev * 0.7 else fwd.rotated(Vector3.UP, (1.0 if reserves % 2 == 0 else -1.0) * rng.randf_range(0.9, 1.6))
		if _post(u, pp + dir * rng.randf_range(190.0, 260.0), 70.0):
			_set_role(u, "reserve", "behind" if dir.dot(fwd) < -0.5 else "side")
			reserves += 1


func _set_role(u: PoliceUnit, role: String, why: String) -> void:
	if u.home_role == "":
		u.home_role = u.role
	u.role = role
	u.role_t = time
	if role in ["pursuer", "aggressor", "heavy"] and u.state in ["flank", "contain", "reserve"]:
		u.state = "respond"
	elif role == "interceptor" and u.state in ["flank", "contain", "reserve"]:
		u.state = "intercept"
	elif role in ["contain", "reserve"]:
		u.state = role
	var key := role + ":" + why
	tactic_stats[key] = int(tactic_stats.get(key, 0)) + 1


## Puts a virtual unit on a road point near `want`, out of view and clear of
## the player's hold ring (a minimap dot moving on the graph, never a car
## appearing in sight).
func _post(u: PoliceUnit, want: Vector3, search: float) -> bool:
	var nr := net.nearest(want, Vector3.ZERO, search, -1, true)
	if nr.is_empty():
		return false
	var p: Vector3 = nr["pos"]
	if p.distance_to(player.global_position) < HOLD_R + 20.0 or _visible(p + Vector3.UP):
		return false
	u.lane = nr["lane"]
	u.s = nr["s"]
	u.pos = p
	u.heading = net.lane_dir(u.lane, u.s)
	return true


## Tier C: move along the road graph toward the player at road speed.
func _advance_virtual(u: PoliceUnit, dt: float) -> void:
	if u.state in ["contain", "reserve"]:
		return   # posted: waits where it was put
	var f := intercept_field if (u.state == "intercept" and intercept_field) else chase_field
	if u.state == "flank" and flank_field:
		f = flank_field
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


## The tail units allowed to close in / ram (see _think): ATTACKERS by
## heat (a second from heat 3, which keeps heat 1–2 threats coming from
## ahead), each held a few seconds, then passed on after a breather. A second
## attacker takes the other side of the player from the first (a pincer).
var _tail := {}                # unit id -> until (time)
var _tail_rest_until := 0.0


func _take_tail_slot(u: PoliceUnit) -> bool:
	var now := time
	if _tail.has(u.id):
		if now < float(_tail[u.id]):
			return true
		_tail.erase(u.id)
		_tail_rest_until = now + TAIL_REST[clampi(heat - 1, 0, TAIL_REST.size() - 1)]
		return false
	for id in _tail.keys():
		var cur: PoliceUnit = _unit_by_id(id)
		if cur == null or not cur.alive() or cur.car == null or now >= float(_tail[id]):
			_tail.erase(id)
	var cap: int = ATTACKERS[clampi(heat - 1, 0, ATTACKERS.size() - 1)]
	if _tail.size() >= cap or (now < _tail_rest_until and _tail.is_empty()):
		return false
	# The pincer partner works the other side.
	for id in _tail.keys():
		var other: PoliceUnit = _unit_by_id(id)
		if other and other.pit_phase != "":
			u.flank = -signf(other.pit_side) * maxf(absf(u.flank), 1.0)
			u.pit_phase = ""
	_tail[u.id] = now + 6.0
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
	if audit.size() < 3000:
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
	if audit.size() < 3000:
		audit.append(["promote", u.pos.distance_to(player.global_position), _visible(u.pos + Vector3.UP), _ahead_of_player(u.pos)])
	var car := _take_car(u.kind)
	u.car = car
	var dir := u.heading
	var v0 := 0.0 if u.state in ["contain", "reserve"] else u.road_speed * 0.7
	car.place(Transform3D(Basis.looking_at(dir, Vector3.UP), u.pos + Vector3.UP * 0.4), dir * v0)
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
	u.virt_dt = 0.0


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
	if u.car:
		u.car.pace = 1.0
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
		combat["player_wrecks" if time - u.hit_player_t < 3.0 else "self_wrecks"] += 1
		stats["wrecked"] += 1
		wrecked_count += 1
		heat_bonus += 6.0
		unit_wrecked.emit(u, true)
		if stats["wrecked"] in [1, 5, 10, 25, 50]:
			radio.emit("We've lost %d units! Requesting backup." % stats["wrecked"] if stats["wrecked"] > 1 else "Unit down! Unit down!")


func _on_police_impact(strength: float, at: Vector3, n: Vector3, other: Object, car: Car) -> void:
	if strength > 12.0:
		var kind := "world"
		if other == player:
			kind = "player"
		elif other is Car:
			kind = String((other as Car).role)
		elif other is RigidBody3D:
			kind = "debris"
		elif other is AnimatableBody3D:
			kind = "traffic_box"
		var hb: Dictionary = combat.get("hit_by", {})
		hb[kind] = int(hb.get(kind, 0)) + 1
		combat["hit_by"] = hb
	if strength > 6.0:
		car.visual.dent(at, -n, clampf(strength / 70.0, 0.03, 0.22))
		var fx := get_node_or_null("../Fx")
		if fx and strength > 8.0 and other != player:
			fx.impact(at, n, strength * 0.7, car.spec["paint"])
	if other == player:
		intel.on_contact(car, strength)
		for u in units:
			if u.car == car:
				u.hit_player_t = time
		if strength > 3.0 and time - float(_contact_cd.get(car.get_instance_id(), -10.0)) > 1.0:
			_contact_cd[car.get_instance_id()] = time
			combat["contacts"] += 1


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
	if tactics()["roadblock"]:
		_rb_t -= dt
		if _rb_t <= 0.0:
			# Heat 3: now and then; from heat 4 a regular threat.
			_rb_t = rng.randf_range(34.0, 46.0) if heat <= 3 else rng.randf_range(20.0, 30.0) / (1.0 + (heat - 4) * 0.25)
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


## The getaway gate (Getaway): the police read it as where you're going.
var getaway: Getaway
var _gate_guarded := Vector3.INF
var gate_guards := 0


## Gate guard: once you've a streak going and close on the gate, a
## roadblock goes up on its approach (out of sight, announced like any
## other): the gates get harder to make the better you're doing.
func _gate_guard_update() -> void:
	if getaway == null or not getaway.has_target() or getaway.streak < 1:
		return
	if _gate_guarded == getaway.target:
		return
	var g := getaway.target
	var d := Vector2(g.x - player.global_position.x, g.z - player.global_position.z).length()
	if d > 340.0 or d < 170.0:
		return
	_gate_guarded = g   # (one try per gate)
	if rng.randf() > (0.5 if heat <= 1 else 0.8):
		return
	var to_p := player.global_position - g
	to_p.y = 0.0
	if _spawn_roadblock(g + to_p.normalized() * 30.0):
		gate_guards += 1
		radio.emit("All units: cover the suspect's exit point!")


## A roadblock across a straight stretch of the predicted route, 200-300 m
## ahead and out of sight – announced to the player as soon as it's placed.
## `at`: somewhere else (a getaway gate's approach).
func _spawn_roadblock(at := Vector3.INF) -> bool:
	# (Any reason it can't go here: try again in a few seconds.)
	var retry := func():
		if at == Vector3.INF:
			_rb_t = 3.0
	var want := at if at != Vector3.INF else intercept_point
	if want == Vector3.INF or physical_count() + 3 > max_cars + 2:
		retry.call()
		return false
	var near := net.nearest(want, Vector3.ZERO, 40.0, -1, true)
	if near.is_empty():
		retry.call()
		return false
	var lane: int = near["lane"]
	var s: float = near["s"]
	var p := net.lane_point(lane, s)
	if p.distance_to(player.global_position) < (120.0 if at != Vector3.INF else 150.0) or _visible(p + Vector3.UP):
		retry.call()
		return false
	var dir := net.lane_dir(lane, s)
	# Is it straight here? (a roadblock round a blind bend would be unfair)
	if net.lane_dir(lane, s - 25.0).dot(dir) < 0.92:
		retry.call()
		return false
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
		var spot := p + right * float(slots[i]) * 1.1 + Vector3.UP * 0.4
		var car := _take_car(kind)
		u.car = car
		var yaw_dir := right if i % 2 == 0 else -right
		car.place(Transform3D(Basis.looking_at(yaw_dir.rotated(Vector3.UP, rng.randf_range(-0.3, 0.3)), Vector3.UP), spot))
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
	if tactics()["spikes"]:
		var sp := SpikeStrip.new()
		sp.player = player
		add_child(sp)
		sp.global_transform = Transform3D(Basis.looking_at(dir, Vector3.UP), p - dir * 14.0 + right * rng.randf_range(-3.0, 3.0))
		sp.spiked.connect(func(): stats["spiked"] += 1; spiked.emit())
		rb["spikes"] = sp
	roadblocks.append(rb)
	roadblock_spawned.emit(p)
	if at == Vector3.INF:
		radio.emit("Roadblock set up on the suspect's route!")
	return true


# ---------------------------------------------------------------- helicopter
func _heli_update() -> void:
	if tactics()["heli"] and heli == null:
		heli = PoliceHeli.new()
		heli.target = player
		add_child(heli)
		heli.global_position = player.global_position + Vector3(-200, 90, -200)
		radio.emit("Air support is overhead.")


# ---------------------------------------------------------------- capture
## Benchmarks / pressure tests (--nobust): the chase never ends.
var no_bust := false
## With busts off (benches, tests) the meter still runs in the shadow and
## counts the busts that would have happened (combat["would_bust"]).
var _shadow_bust := 0.0
func _bust_update(dt: float, pp: Vector3) -> void:
	if busted_flag:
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
	var m := _shadow_bust if no_bust else bust
	if rate > 0.0:
		m = minf(1.0, m + rate * dt)
	else:
		m = maxf(0.0, m - dt * (0.9 if player.speed > 8.0 else 0.35))
	if no_bust:
		_shadow_bust = m
		if m >= 1.0:
			_shadow_bust = 0.0
			combat["would_bust"] = int(combat.get("would_bust", 0)) + 1
			if not combat.has("first_bust_t"):
				combat["first_bust_t"] = combat["time"]
		return
	bust = m
	if bust >= 1.0:
		busted_flag = true
		busted.emit()


## Where the pressure comes from (benchmarks, tests): sampled 4x a second.
##   samples       seconds sampled (x4)
##   windshield    samples with a police car visible AHEAD within 140 m
##   ahead / behind / side   car-samples of physical police within 150 m
##   close_ahead / close_behind  units that first came within 14 m from that side
var pressure := {"samples": 0, "windshield": 0, "ahead": 0, "behind": 0, "side": 0, "close_ahead": 0, "close_behind": 0}
## How hard the police actually make it (bench / tests): contacts with the
## player, spin-outs they caused, units that wrecked themselves (not by the
## player), time with a unit within 25 m, the bust meter's peak.
var combat := {"contacts": 0, "spins": 0, "pits": 0, "self_wrecks": 0, "player_wrecks": 0, "near_t": 0.0, "time": 0.0, "bust_peak": 0.0, "nearest_sum": 0.0, "nearest_n": 0}
var _contact_cd := {}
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
