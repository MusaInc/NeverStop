class_name ArenaPowerups
extends Node3D
## Battle power-up crates. A few at a time on the arena floor (never on a
## band that's about to fall, never on a bridge), first one a few seconds
## after GO. Rivals go for them too. Drive through one:
##   SLAM    your next hit lands ×2.2 (12 s to use it)
##   SHIELD  6 s in which hits barely move you (×0.3)
##   BOOST   2 s of hard shove forward on the ground (and a full NOS tank)

signal picked(car: Car, kind: String)
signal slam_hit(by: Car, victim: Car)
signal blocked(victim: Car)

const KINDS := ["slam", "shield", "boost"]
const COLS := {"slam": Color(1.0, 0.55, 0.08), "shield": Color(0.3, 0.72, 1.0), "boost": Color(0.78, 0.96, 1.0)}
const NAMES := {"slam": "SLAM", "shield": "SHIELD", "boost": "BOOST"}
const LAST := {"slam": 12.0, "shield": 6.0, "boost": 2.0}
const SLAM_MULT := 2.2
const SHIELD_MULT := 0.3
const BOOST_ACC := 11.0
const PICK_R := 3.4
const MAX_LIVE := 3
const FIRST := 6.0
const EVERY := Vector2(7.0, 10.0)

var arena: Arena
var live: Array = []            # {pos, kind, node}
var rng := RandomNumberGenerator.new()
var _t := 0.0
var _auras := {}                # "<car id>:<kind>" -> Node3D
static var _mats := {}


func begin(seed: int) -> void:
	clear()
	rng.seed = seed
	_t = FIRST


func clear() -> void:
	for p in live:
		if is_instance_valid(p["node"]):
			(p["node"] as Node).queue_free()
	live.clear()
	for k in _auras:
		if is_instance_valid(_auras[k]):
			(_auras[k] as Node).queue_free()
	_auras.clear()
	if arena:
		for c in arena.cars:
			if is_instance_valid(c):
				for k in KINDS:
					(c as Car).remove_meta("pu_" + k)


func positions() -> Array:
	return live.map(func(p): return p["pos"])


## Nearest crate within r of p (and on the same rooftop deck), or INF.
func nearest(p: Vector3, r: float) -> Vector3:
	var best := Vector3.INF
	var bd := r
	var my_deck := arena.deck_of(p) if arena.kind == Arena.Kind.ROOFTOPS else -1
	for c in live:
		var q: Vector3 = c["pos"]
		var d := q.distance_to(p)
		if d < bd and (my_deck < 0 or arena.deck_of(q) == my_deck):
			bd = d
			best = q
	return best


## Seconds left on a car's power-up of `kind` (0 if none).
func left(c: Car, kind: String) -> float:
	if c == null or not c.has_meta("pu_" + kind):
		return 0.0
	return maxf(0.0, float(c.get_meta("pu_" + kind)) - arena.time)


## [kind, seconds left, full time] for every power-up the car holds.
func status(c: Car) -> Array:
	var out: Array = []
	for k in KINDS:
		var l := left(c, k)
		if l > 0.0:
			out.append([k, l, LAST[k]])
	return out


## The shove multiplier for a hit by `by` on `victim`; a SLAM is used up.
func on_shove(by: Car, victim: Car) -> float:
	var m := 1.0
	if left(by, "slam") > 0.0:
		m *= SLAM_MULT
		by.remove_meta("pu_slam")
		slam_hit.emit(by, victim)
	if left(victim, "shield") > 0.0:
		m *= SHIELD_MULT
		blocked.emit(victim)
	return m


var spawned := 0  # crates placed this battle (tests: rivals grab them fast)


func update(dt: float) -> void:
	if arena == null:
		return
	if arena.running and arena.countdown <= 0.0:
		_t -= dt
		if _t <= 0.0:
			_t = rng.randf_range(EVERY.x, EVERY.y)
			if live.size() < MAX_LIVE:
				_spawn()
	# Pick-ups.
	for i in range(live.size() - 1, -1, -1):
		var p: Dictionary = live[i]
		var at: Vector3 = p["pos"]
		if not arena.on_surface(at, 0.5):
			# The floor under it fell away.
			(p["node"] as Node).queue_free()
			live.remove_at(i)
			continue
		for c: Car in arena.alive:
			if not is_instance_valid(c):
				continue
			var cp := c.global_position
			if Vector2(cp.x - at.x, cp.z - at.z).length() < PICK_R and absf(cp.y - at.y) < 3.0:
				_give(c, str(p["kind"]))
				(p["node"] as Node).queue_free()
				live.remove_at(i)
				break
	# Effects on the cars that hold them.
	for c: Car in arena.alive:
		if not is_instance_valid(c):
			continue
		if left(c, "boost") > 0.0 and c.wheels_on_ground > 0:
			var f := -c.global_basis.z
			f.y = 0.0
			c.apply_central_force(f.normalized() * c.mass * BOOST_ACC)
	_update_auras()


func _give(c: Car, kind: String) -> void:
	c.set_meta("pu_" + kind, arena.time + float(LAST[kind]))
	if kind == "boost":
		c.nitro_amount = 1.0
	picked.emit(c, kind)


func _spawn() -> void:
	var limit := arena.sky_r
	if arena.kind == Arena.Kind.SKY and arena._warned >= arena._stage and arena._stage < Arena.COLLAPSE_R.size():
		limit = float(Arena.COLLAPSE_R[arena._stage])
	for attempt in 30:
		var p: Vector3
		if arena.kind == Arena.Kind.SKY:
			var a := rng.randf() * TAU
			var r := sqrt(rng.randf()) * (limit - 5.0)
			p = arena.centre + Vector3(cos(a) * r, 0.0, sin(a) * r)
		else:
			var di: int = arena.decks[rng.randi() % arena.decks.size()]
			var pc: Dictionary = arena.pieces[di]
			var half: Vector2 = pc["half"]
			var xf: Transform3D = pc["xf"]
			p = xf * Vector3(rng.randf_range(-half.x + 4.0, half.x - 4.0), 0.0, rng.randf_range(-half.y + 4.0, half.y - 4.0))
		if not arena.on_surface(p, 3.5):
			continue
		var top := arena._top_y(p)
		p.y = top
		if arena.kind == Arena.Kind.ROOFTOPS and is_inside_tree() and not arena._slot_open(p + Vector3.UP * 0.6, Transform3D(Basis(), p)):
			continue
		var crowded := false
		for q in live:
			if (q["pos"] as Vector3).distance_to(p) < 9.0:
				crowded = true
		for c: Car in arena.alive:
			if is_instance_valid(c) and c.global_position.distance_to(p) < 5.0:
				crowded = true
		if crowded:
			continue
		var kind: String = KINDS[rng.randi() % KINDS.size()]
		live.append({"pos": p, "kind": kind, "node": _make(p, kind)})
		spawned += 1
		return


func _process(_dt: float) -> void:
	var t := Time.get_ticks_msec() / 1000.0
	for p in live:
		var icon: Node3D = (p["node"] as Node3D).get_node_or_null("Icon")
		if icon:
			icon.rotation.y = t * 2.4
			icon.position.y = 1.3 + sin(t * 3.0 + (p["pos"] as Vector3).x) * 0.15


func _make(at: Vector3, kind: String) -> Node3D:
	var root := Node3D.new()
	root.name = "Crate"
	add_child(root)
	root.global_position = at
	var icon := Node3D.new()
	icon.name = "Icon"
	icon.position.y = 1.3
	root.add_child(icon)
	var box := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.3, 1.3, 1.3)
	box.mesh = bm
	box.material_override = _mat("crate_" + kind)
	box.rotation = Vector3(0.6, 0.0, 0.6)
	icon.add_child(box)
	var frame := MeshInstance3D.new()
	var fm := BoxMesh.new()
	fm.size = Vector3(1.55, 1.55, 1.55)
	frame.mesh = fm
	frame.material_override = _mat("glass_" + kind)
	frame.rotation = box.rotation
	icon.add_child(frame)
	var ring := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = PICK_R - 0.9
	tm.outer_radius = PICK_R - 0.6
	tm.rings = 28
	tm.ring_segments = 4
	ring.mesh = tm
	ring.material_override = _mat("glow_" + kind)
	ring.position.y = 0.05
	ring.scale = Vector3(1.0, 0.2, 1.0)
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(ring)
	var beam := MeshInstance3D.new()
	beam.mesh = RepairPickups._mesh("beam")
	beam.material_override = _mat("beam_" + kind)
	beam.scale = Vector3(0.9, 0.3, 0.9)
	beam.position.y = RepairPickups.BEACON_H * 0.15
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(beam)
	root.scale = Vector3.ONE * 0.01
	root.create_tween().tween_property(root, "scale", Vector3.ONE, 0.4).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	return root


## Shield bubble and slam ring on the cars holding them.
func _update_auras() -> void:
	var want := {}
	for c in arena.alive:
		if not is_instance_valid(c):
			continue
		for k in ["shield", "slam"]:
			if left(c, k) > 0.0:
				want["%d:%s" % [c.get_instance_id(), k]] = [c, k]
	for key in _auras.keys():
		if not want.has(key) or not is_instance_valid(_auras[key]):
			if is_instance_valid(_auras[key]):
				(_auras[key] as Node).queue_free()
			_auras.erase(key)
	var t := Time.get_ticks_msec() / 1000.0
	for key in want:
		var c: Car = want[key][0]
		var k: String = want[key][1]
		if not _auras.has(key):
			var mi := MeshInstance3D.new()
			var sz: Vector3 = c.spec.get("size", Vector3(2.0, 1.5, 4.5))
			if k == "shield":
				var sm := SphereMesh.new()
				sm.radius = 1.0
				sm.height = 2.0
				sm.radial_segments = 24
				sm.rings = 12
				mi.mesh = sm
				mi.scale = Vector3(sz.x * 0.75, sz.y * 0.9, sz.z * 0.62)
				mi.position.y = sz.y * 0.35
			else:
				var tm := TorusMesh.new()
				tm.inner_radius = 0.92
				tm.outer_radius = 1.0
				tm.rings = 32
				tm.ring_segments = 4
				mi.mesh = tm
				mi.scale = Vector3(sz.x * 0.85, 0.3, sz.z * 0.62)
				mi.position.y = 0.25
			mi.material_override = _mat("aura_" + k)
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.set_meta("base", mi.scale)
			c.add_child(mi)
			_auras[key] = mi
		var a: MeshInstance3D = _auras[key]
		var l := left(c, k)
		# Blinks in its last second and a half.
		a.visible = l > 1.5 or fmod(t * 8.0, 1.0) < 0.6
		if k == "slam":
			var p := 1.0 + 0.08 * sin(t * 10.0)
			a.scale = (a.get_meta("base") as Vector3) * Vector3(p, 1.0, p)


static func _mat(key: String) -> Material:
	if _mats.has(key):
		return _mats[key]
	var parts := key.split("_")
	var kind := parts[1]
	var col: Color = COLS[kind]
	var m: Material
	match parts[0]:
		"crate":
			var s := StandardMaterial3D.new()
			s.albedo_color = col.darkened(0.3)
			s.metallic = 0.5
			s.roughness = 0.4
			s.emission_enabled = true
			s.emission = col
			s.emission_energy_multiplier = 1.4
			m = s
		"glass", "aura":
			var s2 := StandardMaterial3D.new()
			s2.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			s2.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			s2.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			s2.cull_mode = BaseMaterial3D.CULL_DISABLED
			s2.albedo_color = Color(col, 0.22 if parts[0] == "glass" else (0.28 if kind == "shield" else 0.9))
			m = s2
		"glow":
			var s3 := StandardMaterial3D.new()
			s3.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			s3.albedo_color = col
			m = s3
		"beam":
			var sm := (RepairPickups._mat("beam") as ShaderMaterial).duplicate() as ShaderMaterial
			sm.set_shader_parameter("col", Vector3(col.r, col.g, col.b))
			m = sm
	_mats[key] = m
	return m
