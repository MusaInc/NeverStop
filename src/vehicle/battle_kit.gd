class_name BattleKit
extends Node3D
## The player's active Workshop gear during a chase:
##   * Hydraulics: JUMP hops the car (cooldown in Car.hydraulic_jump).
##   * Rear dropper: DROP lays caltrops (punctures police tyres) or a
##     proximity mine (wrecks the police car that finds it). Charges refill
##     over time.
## Passive gear (ram bar, plating, spiked hubs) lives in the spec and in
## Car._handle_impacts.

signal used(kind: String)
signal hit(kind: String, car: Car)

const CALTROP_LIFE := 22.0
const MINE_LIFE := 50.0
const MINE_ARM := 0.7
const MINE_R := 3.6
const BLAST_R := 9.0
const MAX_DROPS := 8

var car: Car
var fx: VehicleFx
var audio: AudioDirector
var rear := ""           # "caltrops" | "mines" | ""
var charges := 0
var max_charges := 0
var recharge := 25.0
var _recharge_t := 0.0
var _drops: Array = []   # [{kind, node, t, pos}]


func setup(p_car: Car) -> void:
	car = p_car
	rear = str(car.spec.get("mod_rear", ""))
	var lvl := int(car.spec.get("mod_rear_lvl", 0))
	match rear:
		"caltrops":
			max_charges = [0, 3, 5][clampi(lvl, 0, 2)]
			recharge = 22.0 if lvl < 2 else 16.0
		"mines":
			max_charges = [0, 2, 4][clampi(lvl, 0, 2)]
			recharge = 28.0 if lvl < 2 else 20.0
	charges = max_charges
	_recharge_t = 0.0


func has_jump() -> bool:
	return car != null and int(car.spec.get("mod_jump", 0)) > 0


func has_drop() -> bool:
	return rear != "" and max_charges > 0


func jump_ready() -> float:
	if not has_jump():
		return 0.0
	var cd := 6.0 if int(car.spec.get("mod_jump", 0)) == 1 else 4.0
	return 1.0 - car.jump_cd / cd


func recharge_k() -> float:
	return 1.0 if charges >= max_charges else _recharge_t / recharge


func reset() -> void:
	charges = max_charges
	_recharge_t = 0.0
	for d in _drops:
		if is_instance_valid(d["node"]):
			(d["node"] as Node).queue_free()
	_drops.clear()


func jump() -> bool:
	if car == null or not car.hydraulic_jump():
		return false
	if audio:
		audio.play("hydraulic", -2.0)
	if fx:
		fx.jump_blast(car)
	used.emit("jump")
	return true


func drop() -> bool:
	if not has_drop() or charges <= 0 or car.disabled:
		return false
	charges -= 1
	var back := car.global_basis.z
	back.y = 0.0
	back = back.normalized()
	var size: Vector3 = car.spec["size"]
	var at := car.global_position + back * (size.z * 0.5 + 1.4)
	# Onto the road under the drop point.
	var q := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 2.0, at + Vector3.DOWN * 6.0, Car.RAY_MASK)
	q.exclude = [car.get_rid()]
	var h := get_world_3d().direct_space_state.intersect_ray(q)
	if h:
		at = h["position"]
	var node: Node3D = _caltrops(at, back) if rear == "caltrops" else _mine(at)
	var d := {"kind": rear, "node": node, "t": 0.0, "pos": at}
	# They leave the hopper under the bumper and land where they rest.
	d["from"] = node.to_local(car.global_transform * Vector3(0, float(car.spec["ride"]) + 0.25, size.z * 0.5))
	_drops.append(d)
	while _drops.size() > MAX_DROPS:
		var old: Dictionary = _drops.pop_front()
		if is_instance_valid(old["node"]):
			(old["node"] as Node).queue_free()
	if audio:
		audio.play("drop", -3.0)
	used.emit(rear)
	return true


func _physics_process(dt: float) -> void:
	if car == null:
		return
	if charges < max_charges:
		_recharge_t += dt
		if _recharge_t >= recharge:
			_recharge_t = 0.0
			charges += 1
	var keep: Array = []
	for d in _drops:
		d["t"] += dt
		var node: Node3D = d["node"]
		if not is_instance_valid(node):
			continue
		var life := CALTROP_LIFE if d["kind"] == "caltrops" else MINE_LIFE
		if d["t"] > life:
			node.queue_free()
			continue
		if float(d["t"]) < SPILL_T + 0.05:
			_spill(d)
		if d["kind"] == "mines":
			# Blink faster as it arms; then wait for a police car.
			var lamp := node.get_node_or_null("Lamp") as MeshInstance3D
			if lamp:
				lamp.visible = fmod(d["t"] * (2.0 if d["t"] > MINE_ARM else 8.0), 1.0) < 0.5
			var ring := node.get_node_or_null("Sensor") as MeshInstance3D
			if ring:
				ring.visible = d["t"] > MINE_ARM
				(ring.material_override as ShaderMaterial).set_shader_parameter("k", 0.5 + 0.5 * sin(float(d["t"]) * 6.0))
			if d["t"] > MINE_ARM:
				var victim := _police_near(d["pos"], MINE_R)
				if victim:
					_explode(d["pos"], victim)
					node.queue_free()
					continue
		else:
			for c in _police_list():
				var cc := c as Car
				if cc.puncture < 1.0 and _in_strip(cc.global_position, d):
					cc.puncture = 1.0
					cc.grip_loss = 0.8
					if fx:
						fx.tyre_burst(cc)
					hit.emit("caltrops", cc)
		keep.append(d)
	_drops = keep


func _police_list() -> Array:
	var out: Array = []
	var dir := get_node_or_null("../Pursuit") as PursuitDirector
	if dir == null:
		return out
	for u in dir.units:
		if u.car and u.alive():
			out.append(u.car)
	# Battles: the rivals are fair game for caltrops and mines.
	var ar = get_parent().get("arena")
	if ar and (ar as Arena).running:
		for c in (ar as Arena).alive:
			if c != car and is_instance_valid(c):
				out.append(c)
	return out


func _police_near(at: Vector3, r: float) -> Car:
	for c in _police_list():
		if (c as Car).global_position.distance_to(at) < r:
			return c
	return null


func _in_strip(p: Vector3, d: Dictionary) -> bool:
	var node: Node3D = d["node"]
	var local := node.global_transform.affine_inverse() * p
	return absf(local.x) < 2.6 and absf(local.z) < 1.6 and absf(local.y) < 2.0


func _explode(at: Vector3, victim: Car) -> void:
	for c in _police_list():
		var cc := c as Car
		var d := cc.global_position.distance_to(at)
		if d > BLAST_R:
			continue
		var k := 1.0 - d / BLAST_R
		var away := (cc.global_position - at)
		away.y = 0.0
		away = away.normalized() if away.length() > 0.1 else Vector3.FORWARD
		cc.linear_velocity += (away * 9.0 + Vector3.UP * 7.5) * k
		cc.angular_velocity += Vector3(randf_range(-3, 3), randf_range(-2, 2), randf_range(-3, 3)) * k
		cc.health = minf(cc.health, 0.05) if cc == victim else maxf(0.0, cc.health - 0.6 * k)
		# Panels blown off.
		for pn in Car.PARTS:
			if randf() < 0.55 * k + (0.3 if cc == victim else 0.0):
				cc._wear_part(pn, 2.0, cc.global_position, away)
		if cc == victim or cc.health < 0.12:
			hit.emit("mines", cc)
	# The player feels it too if they're close (a shove, no damage).
	var pd := car.global_position.distance_to(at)
	if pd < BLAST_R:
		var a2 := car.global_position - at
		a2.y = 0.0
		car.linear_velocity += a2.normalized() * 4.0 * (1.0 - pd / BLAST_R) + Vector3.UP * 2.0 * (1.0 - pd / BLAST_R)
	if fx:
		fx.explosion(at)
	if audio:
		audio.play_at("explosion", at, 4.0)


# ------------------------------------------------------------------ props
## Models from tools/blender/build_workshop_kit.py (kit/caltrop.glb,
## kit/mine.glb); finishes shared with the car kit (CarVisual.kit_mat).
const SPILL_T := 0.32
const N_CALTROPS := 36


func _caltrops(at: Vector3, back: Vector3) -> Node3D:
	var root := Node3D.new()
	root.name = "Caltrops"
	get_parent().add_child(root)
	root.global_transform = Transform3D(Basis.looking_at(back, Vector3.UP), at + Vector3.UP * 0.02)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = CarVisual.kit_shared("caltrop").get("caltrop")
	mm.instance_count = N_CALTROPS
	var r := RandomNumberGenerator.new()
	var rest: Array[Transform3D] = []
	for i in N_CALTROPS:
		# Denser in the middle of the strip, a few strays.
		var x := r.randfn(0.0, 1.0) * 1.1
		var z := r.randf_range(-1.4, 1.4)
		var t := Transform3D(Basis(Vector3.UP, r.randf() * TAU).scaled(Vector3.ONE * r.randf_range(1.9, 2.4)), Vector3(clampf(x, -2.5, 2.5), 0.08, z))
		rest.append(t)
		mm.set_instance_transform(i, t)
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Spikes"
	mmi.multimesh = mm
	mmi.material_override = CarVisual.kit_mat("kit_bolt")
	root.add_child(mmi)
	root.set_meta("rest", rest)
	# Hazard edges so the player can see the strip they left.
	for z in [-1.55, 1.55]:
		var bar := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(5.0, 0.02, 0.1)
		bar.mesh = bm
		bar.position = Vector3(0, 0.012, z)
		bar.material_override = CarVisual.kit_mat("hazard")
		bar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(bar)
	return root


func _mine(at: Vector3) -> Node3D:
	var root := Node3D.new()
	root.name = "Mine"
	get_parent().add_child(root)
	root.global_position = at
	root.rotation.y = randf() * TAU
	var parts := CarVisual.kit_shared("mine")
	var body := MeshInstance3D.new()
	body.name = "Body"
	body.mesh = parts.get("mine")
	if body.mesh:
		for i in body.mesh.get_surface_count():
			var src := body.mesh.surface_get_material(i)
			body.set_surface_override_material(i, CarVisual.kit_mat(src.resource_name.get_slice(".", 0) if src else "kit_steel"))
	root.add_child(body)
	var lamp := MeshInstance3D.new()
	lamp.name = "Lamp"
	lamp.mesh = parts.get("mine_lamp")
	lamp.material_override = CarVisual.kit_mat("kit_red")
	body.add_child(lamp)
	# The sensor ring: exactly the trigger radius, shown once armed.
	var ring := MeshInstance3D.new()
	ring.name = "Sensor"
	var pm := PlaneMesh.new()
	pm.size = Vector2(MINE_R * 2.0, MINE_R * 2.0)
	ring.mesh = pm
	var m := ShaderMaterial.new()
	m.shader = preload("res://src/fx/fx_ring.gdshader")
	m.set_shader_parameter("mode", 2)
	m.set_shader_parameter("tint", Color(1.0, 0.12, 0.06, 0.8))
	ring.material_override = m
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring.position.y = 0.05
	ring.visible = false
	root.add_child(ring)
	return root


## Drop animation: caltrops scatter out of the hopper in a spray; a mine
## falls from the hopper to the road.
func _spill(d: Dictionary) -> void:
	var node: Node3D = d["node"]
	var from: Vector3 = d.get("from", Vector3.ZERO)
	var k := clampf(float(d["t"]) / SPILL_T, 0.0, 1.0)
	if d["kind"] == "caltrops":
		var mmi := node.get_node_or_null("Spikes") as MultiMeshInstance3D
		var rest: Array = node.get_meta("rest", [])
		if mmi == null or rest.is_empty():
			return
		var mm := mmi.multimesh
		for i in rest.size():
			var t: Transform3D = rest[i]
			# Each one leaves a little later and arcs to its spot.
			var ki := clampf((k - (i % 7) * 0.06) / 0.6, 0.0, 1.0)
			var p := from.lerp(t.origin, ki)
			p.y += sin(ki * PI) * 0.35
			var spin := Basis(Vector3(1, 0, 0.4).normalized(), (1.0 - ki) * (6.0 + i % 5))
			mm.set_instance_transform(i, Transform3D(t.basis * spin, p))
	else:
		var body := node.get_node_or_null("Body") as Node3D
		if body == null:
			return
		var y := lerpf(maxf(from.y, 0.3), 0.0, k * k)
		body.position = Vector3(lerpf(from.x, 0.0, k), y, lerpf(from.z, 0.0, k))
