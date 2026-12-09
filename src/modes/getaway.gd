class_name Getaway
extends Node3D
## Pursuit: GETAWAY checkpoints. One gate at a time somewhere across the
## city (320–650 m away, favouring the way you're already heading), with a
## clock set by the distance. Make it in time and the getaway streak grows:
## every skill point you score is multiplied by the streak's multiplier
## (×1.25 per gate, up to ×2.5), you get a NOS top-up, and every fourth
## gate shakes the heat down one level (the police lose you for a moment).
## Miss the clock and the streak is gone – the chase goes on, a new gate
## appears. It gives an endless chase a direction and a reason to take risks.

signal reached(n: int, streak: int, at: Vector3, heat_drop: bool)
signal missed(streak_lost: int)
signal appeared(at: Vector3)

const REACH_R := 7.5
const DIST := Vector2(320.0, 650.0)
const PACE := 21.0            # m/s of road the clock allows (after the detour factor)
const DETOUR := 1.45          # road distance / straight distance
const GRACE := 9.0            # s on top
const FIRST_AFTER := 6.0
const NEXT_AFTER := 2.5
const AFTER_MISS := 4.0
const STEP := 0.25
const MULT_MAX := 2.5
const HEAT_DROP_EVERY := 4
const COL := Color(1.0, 0.2, 0.16)

var net: RoadNet
var player: Car
var director: PursuitDirector
var active := false
var target := Vector3.INF
var target_dir := Vector3.FORWARD
var limit := 0.0
var time_left := 0.0
var streak := 0
var best_streak := 0
var count := 0                # gates reached this run
var misses := 0
var heat_drops := 0
var rng := RandomNumberGenerator.new()
var near := false             # captures (--gate-near): the gate 50–90 m away
var _wait := 0.0
var _node: Node3D
var _pulse := 0.0             # HUD: seconds since the last reach (pop)


func setup(p_net: RoadNet, p_player: Car, p_director: PursuitDirector) -> void:
	net = p_net
	player = p_player
	director = p_director


func begin(seed := -1) -> void:
	clear()
	if seed >= 0:
		rng.seed = seed
	else:
		rng.randomize()
	active = true
	streak = 0
	best_streak = 0
	count = 0
	misses = 0
	heat_drops = 0
	_wait = FIRST_AFTER


func clear() -> void:
	active = false
	target = Vector3.INF
	if _node and is_instance_valid(_node):
		_node.queue_free()
	_node = null


## Score multiplier the streak is worth right now.
func multiplier() -> float:
	return minf(MULT_MAX, 1.0 + STEP * streak)


func has_target() -> bool:
	return active and target != Vector3.INF


func pulse() -> float:
	return _pulse


func _physics_process(dt: float) -> void:
	_pulse += dt
	if not active or player == null or not is_instance_valid(player):
		return
	if target == Vector3.INF:
		_wait -= dt
		if _wait <= 0.0 and not _spawn():
			_wait = 1.0
		return
	time_left -= dt
	var pp := player.global_position
	if Vector2(pp.x - target.x, pp.z - target.z).length() < REACH_R and absf(pp.y - target.y) < 5.0:
		_reach()
	elif time_left <= 0.0:
		var lost := streak
		streak = 0
		misses += 1
		_drop_gate()
		_wait = AFTER_MISS
		missed.emit(lost)


func _reach() -> void:
	var at := target
	count += 1
	streak += 1
	best_streak = maxi(best_streak, streak)
	var drop := streak % HEAT_DROP_EVERY == 0
	if drop and director and director.active:
		_shake_heat()
	player.nitro_amount = minf(1.0, player.nitro_amount + 0.5)
	_drop_gate()
	_wait = NEXT_AFTER
	_pulse = 0.0
	reached.emit(count, streak, at, drop)


## The police lose you for a moment: heat back one level (the clock behind
## it moves back to the start of the level below) and the trailing units out
## of sight are sent away.
func _shake_heat() -> void:
	heat_drops += 1
	if director.heat > 1:
		var t_now := director.time + director.heat_bonus
		var lo: float = PursuitDirector.HEAT_AT[clampi(director.heat - 2, 0, PursuitDirector.HEAT_AT.size() - 1)]
		if director.heat - 1 > PursuitDirector.HEAT_AT.size():
			lo = PursuitDirector.HEAT_AT[-1] + (director.heat - 1 - PursuitDirector.HEAT_AT.size()) * PursuitDirector.HEAT_STEP_AFTER
		director.heat_bonus -= maxf(0.0, t_now - lo - 1.0)
	for i in 4:
		if not director.recycle_tail(true):
			break


func _drop_gate() -> void:
	target = Vector3.INF
	if _node and is_instance_valid(_node):
		var n := _node
		var tw := n.create_tween()
		tw.tween_property(n, "scale", Vector3(1.6, 0.01, 1.6), 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_IN)
		tw.tween_callback(n.queue_free)
	_node = null


## A lane point DIST away, ahead of the player's heading if it can be.
func _spawn() -> bool:
	if net == null or net.lanes.is_empty():
		return false
	var pp := player.global_position
	var fwd := player.linear_velocity
	fwd.y = 0.0
	if fwd.length() < 3.0:
		fwd = -player.global_basis.z
		fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length() > 0.01 else Vector3.FORWARD
	var best := {}
	var bs := -INF
	if near:
		# Captures: straight up the road we're on.
		var nr := net.nearest(pp, fwd, 30.0)
		if not nr.is_empty():
			var li0: int = nr["lane"]
			var s0: float = float(nr["s"]) + 55.0
			if s0 < net.lane_len[li0] - 4.0:
				best = {"at": net.lane_point(li0, s0), "dir": net.lane_dir(li0, s0), "dist": 55.0}
				bs = INF
	for attempt in (0 if bs == INF else 60):
		var li := rng.randi() % net.lane_len.size()
		if net.lane_conn.size() > li and net.lane_conn[li] == 1:
			continue
		var L: float = net.lane_len[li]
		if L < 14.0:
			continue
		var s := rng.randf_range(6.0, L - 6.0)
		var at := net.lane_point(li, s)
		var d := Vector2(at.x - pp.x, at.z - pp.z)
		var dist := d.length()
		var band := Vector2(50.0, 90.0) if near else DIST
		if dist < band.x or dist > band.y or absf(at.y - pp.y) > 40.0:
			continue
		var ahead := fwd.dot(Vector3(d.x, 0.0, d.y) / dist)
		if near and ahead < 0.8:
			continue
		var sc := ahead * 1.5 + rng.randf()
		if sc > bs:
			bs = sc
			best = {"at": at, "dir": net.lane_dir(li, s), "dist": dist}
	if best.is_empty():
		return false
	target = best["at"]
	target_dir = best["dir"]
	limit = float(best["dist"]) * DETOUR / PACE + GRACE
	time_left = limit
	_node = _make(target, target_dir)
	appeared.emit(target)
	return true


# ------------------------------------------------------------------ the gate
static var _mats := {}


func _make(at: Vector3, dir: Vector3) -> Node3D:
	var root := Node3D.new()
	root.name = "Checkpoint"
	add_child(root)
	root.global_position = at
	var d := Vector3(dir.x, 0.0, dir.z)
	if d.length() > 0.1:
		root.global_basis = Basis.looking_at(d.normalized(), Vector3.UP)
	# Two chequered posts across the lane, a banner between them, a ring on
	# the road and a tall red beacon (seen over the rooftops).
	for side in [-1.0, 1.0]:
		var post := MeshInstance3D.new()
		var pm := BoxMesh.new()
		pm.size = Vector3(0.5, 6.0, 0.5)
		post.mesh = pm
		post.material_override = _mat("post")
		post.position = Vector3(side * 6.2, 3.0, 0.0)
		root.add_child(post)
		var cap := MeshInstance3D.new()
		var cm := BoxMesh.new()
		cm.size = Vector3(0.8, 0.5, 0.8)
		cap.mesh = cm
		cap.material_override = _mat("glow")
		cap.position = Vector3(side * 6.2, 6.25, 0.0)
		root.add_child(cap)
	var banner := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(12.4, 1.1, 0.25)
	banner.mesh = bm
	banner.material_override = _mat("banner")
	banner.position = Vector3(0.0, 5.6, 0.0)
	root.add_child(banner)
	var ring := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = REACH_R - 0.6
	tm.outer_radius = REACH_R
	tm.rings = 40
	tm.ring_segments = 6
	ring.mesh = tm
	ring.material_override = _mat("glow")
	ring.position.y = 0.06
	ring.scale = Vector3(1.0, 0.15, 1.0)
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(ring)
	var beam := MeshInstance3D.new()
	beam.mesh = RepairPickups._mesh("beam")
	beam.material_override = _mat("beam")
	beam.position.y = RepairPickups.BEACON_H * 0.5
	beam.scale = Vector3(1.6, 1.0, 1.6)
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(beam)
	root.scale = Vector3(0.01, 0.01, 0.01)
	root.create_tween().tween_property(root, "scale", Vector3.ONE, 0.45).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	return root


static func _mat(key: String) -> Material:
	if _mats.has(key):
		return _mats[key]
	var m: Material
	match key:
		"post":
			var s := StandardMaterial3D.new()
			s.albedo_color = Color(0.92, 0.92, 0.94)
			s.emission_enabled = true
			s.emission = Color(0.9, 0.9, 0.95)
			s.emission_energy_multiplier = 0.6
			m = s
		"glow":
			var s2 := StandardMaterial3D.new()
			s2.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			s2.albedo_color = COL
			m = s2
		"banner":
			var s3 := StandardMaterial3D.new()
			s3.albedo_color = Color(0.08, 0.08, 0.09)
			s3.emission_enabled = true
			s3.emission = COL
			s3.emission_energy_multiplier = 1.6
			m = s3
		"beam":
			var sm := (RepairPickups._mat("beam") as ShaderMaterial).duplicate() as ShaderMaterial
			sm.set_shader_parameter("col", Vector3(COL.r, COL.g * 1.2, COL.b))
			m = sm
	_mats[key] = m
	return m
