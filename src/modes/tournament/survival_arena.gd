class_name TourneySurvival
extends Node3D
## Round types 2 and 3: survival in the sky.
##   tiles   "Tile Drop": stacked floors of hex tiles; a tile drops a moment
##           after a car touches it. Fall through the bottom floor and you're out.
##   spin    "Spin Out": a disc with a sweeper bar turning ever faster round a
##           pillar, while the rim falls away sector by sector.
## Like the race, everything is a function of the round clock and the seed.

const OUT_DROP := 16.0
## (A/B: TOURNEY_OLD_BOTS=1 turns the 2026-12-12 survival driving off.)
static var OLD_BOTS := OS.get_environment("TOURNEY_OLD_BOTS") != ""           # this far under the lowest floor: out

var variant := "tiles"
var title := ""
var rule := ""
var radius := 26.0
var t := 0.0
var rng := RandomNumberGenerator.new()
var cars: Array = []
var sudden := false              # escalation (survival round ran long)
var live := false                # set at GO: nothing moves or crumbles before

# --- tiles
const HEX := 2.3                 # tile circumradius
const WEAR := 1.0                # seconds of car on a tile before it starts to go
const LAYER_GAP := 13.0
const SHAKE := 0.8                # a touched tile shakes this long, then drops
const GRACE := 2.5                # after GO: tiles hold while everyone gets moving
var layers := 2
var _tiles: Array = []           # per layer: Array of {q, r, p (local), state, t, shape, idx}
var _mm: Array = []              # per layer MultiMesh
var _lookup: Array = []          # per layer: Dictionary Vector2i(q, r) -> tile index
var _layer_cols := [TourneyKit.PINK, TourneyKit.CYAN, TourneyKit.LEMON]

# --- spin
const SPIN_R := 30.0
const INNER_R := 19.0
const SECTORS := 8
var _bar: AnimatableBody3D
var _bar2: AnimatableBody3D
var _bar2_up := 0.0
var _omega := 0.7
var _angle := 0.0
var _angle2 := 0.0
var _spin_dir := 1.0
var _sectors: Array = []         # {shape, mesh, mat, at (fall time), state}
var _hit := {}


func build(seed: int, p_variant: String, final_round: bool) -> TourneySurvival:
	rng.seed = seed
	variant = p_variant
	name = "SurvivalArena"
	if variant == "tiles":
		layers = 3
		radius = 25.0 if final_round else 30.0
		title = "Tile Drop"
		rule = "Tiles drop after you touch them. Don't fall through the bottom floor."
		_build_tiles()
	else:
		radius = SPIN_R
		title = "Spin Out"
		rule = "Dodge the sweeper. The edge falls away. Stay on the platform."
		_build_spin(final_round)
	_dress()
	return self


# ------------------------------------------------------------------ tiles

static func hex_to_local(q: int, r: int) -> Vector2:
	return Vector2(HEX * sqrt(3.0) * (q + r * 0.5), HEX * 1.5 * r)


static func local_to_hex(p: Vector2) -> Vector2i:
	var qf := (sqrt(3.0) / 3.0 * p.x - 1.0 / 3.0 * p.y) / HEX
	var rf := (2.0 / 3.0 * p.y) / HEX
	var sf := -qf - rf
	var q := roundi(qf)
	var r := roundi(rf)
	var s := roundi(sf)
	var dq := absf(q - qf)
	var dr := absf(r - rf)
	var ds := absf(s - sf)
	if dq > dr and dq > ds:
		q = -r - s
	elif dr > ds:
		r = -q - s
	return Vector2i(q, r)


func layer_y(k: int) -> float:
	return -k * LAYER_GAP


func _build_tiles() -> void:
	var hm := CylinderMesh.new()
	hm.top_radius = HEX * 0.965
	hm.bottom_radius = HEX * 0.82
	hm.height = 1.1
	hm.radial_segments = 6
	hm.rings = 1
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.35
	mat.emission_enabled = true
	mat.emission = Color(0.0, 0.0, 0.0)
	var n := int(ceil(radius / HEX)) + 2
	for k in layers:
		var y := layer_y(k)
		var body := TourneyKit.static_body(self)
		body.name = "Layer%d" % k
		var list: Array = []
		var look := {}
		for q in range(-n * 2, n * 2 + 1):
			for r in range(-n * 2, n * 2 + 1):
				var p2 := hex_to_local(q, r)
				if p2.length() > radius - HEX * 0.6:
					continue
				var cs := CollisionShape3D.new()
				var sh := CylinderShape3D.new()
				sh.radius = HEX * 0.99
				sh.height = 1.1
				cs.shape = sh
				cs.position = Vector3(p2.x, y - 0.55, p2.y)
				body.add_child(cs)
				look[Vector2i(q, r)] = list.size()
				list.append({"q": q, "r": r, "p": Vector3(p2.x, y, p2.y), "state": 0, "t": 0.0, "shape": cs, "spin": rng.randf_range(-2.0, 2.0), "wear": 0.0})
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = hm
		mm.instance_count = list.size()
		for i in list.size():
			mm.set_instance_transform(i, _tile_xf(list[i], 0.0))
			mm.set_instance_color(i, _tile_col(k, list[i], 0.0))
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = mat
		mmi.name = "Tiles%d" % k
		add_child(mmi)
		_tiles.append(list)
		_mm.append(mm)
		_lookup.append(look)
		# A glowing ring marks each floor's edge, and a low kerb round it
		# (a shove into it is caught; a big hit still hops it).
		TourneyKit.ring(self, radius + 0.6, 0.25, Transform3D(Basis(), Vector3(0.0, y - 0.6, 0.0)), TourneyKit.glow(_layer_cols[k % 3], 2.4))
		var kr := radius + HEX * 0.45 + 0.4
		TourneyKit.ring(self, kr, 0.32, Transform3D(Basis(), Vector3(0.0, y + 0.38, 0.0)), TourneyKit.gloss(TourneyKit.CREAM, 0.3))
		_kerb(body, kr, y, 40)


## Collision for a round kerb: n boxes round radius r on a floor at y.
func _kerb(body: CollisionObject3D, r: float, y: float, n: int, a0 := 0.0, a1 := TAU) -> Array:
	var out: Array = []
	var span := (a1 - a0) / n
	for i in n:
		var a := a0 + span * (i + 0.5)
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(0.7, 0.75, r * span + 0.3)
		cs.shape = sh
		cs.transform = Transform3D(Basis(Vector3.UP, -a), Vector3(cos(a) * r, y + 0.37, sin(a) * r))
		body.add_child(cs)
		out.append(cs)
	return out


func _tile_xf(tl: Dictionary, age: float) -> Transform3D:
	var p: Vector3 = tl["p"]
	var st := int(tl["state"])
	var b := Basis()
	if st == 1:
		var k := age / SHAKE
		p += Vector3(sin(age * 70.0) * 0.06, -k * 0.15, cos(age * 53.0) * 0.06)
	elif st == 2:
		p.y -= 0.5 * 9.8 * age * age
		b = Basis(Vector3(1, 0, 0.4).normalized(), age * float(tl["spin"]))
		if age > 1.6:
			b = b.scaled(Vector3.ONE * maxf(0.001, 1.0 - (age - 1.6) * 3.0))
	elif st == 3:
		b = b.scaled(Vector3.ONE * 0.001)
	return Transform3D(b, p + Vector3.UP * -0.55)


func _tile_col(k: int, tl: Dictionary, age: float) -> Color:
	var base: Color = _layer_cols[k % 3]
	var shade := 0.82 + 0.18 * float((int(tl["q"]) * 7 + int(tl["r"]) * 3) % 3) / 2.0
	var c := base * shade
	c.a = 1.0
	if int(tl["state"]) == 1:
		c = c.lerp(Color(1, 1, 1), 0.4 + 0.4 * sin(age * 40.0))
	elif float(tl.get("wear", 0.0)) > 0.0:
		# Worn: darker and redder the closer it is to going.
		var w := clampf(float(tl["wear"]) / WEAR, 0.0, 1.0)
		c = c.lerp(Color(0.55, 0.08, 0.12), w * 0.6)
	return c


func _tick_tiles(dt: float) -> void:
	# Touches (not in the first seconds: a car from rest can't clear a tile).
	for car in (cars if t > GRACE else []):
		if not is_instance_valid(car):
			continue
		var lp := to_local((car as Node3D).global_position)
		for k in layers:
			var y := layer_y(k)
			if lp.y < y - 1.5 or lp.y > y + 2.6:
				continue
			var h := local_to_hex(Vector2(lp.x, lp.z))
			var idx: int = _lookup[k].get(h, -1)
			if idx >= 0:
				var tl: Dictionary = _tiles[k][idx]
				if int(tl["state"]) == 0:
					# Worn down by the time cars spend on it (a quick pass
					# doesn't drop it; parking on it does).
					tl["wear"] = float(tl["wear"]) + dt * (1.6 if sudden else 1.0)
					if float(tl["wear"]) >= WEAR:
						tl["state"] = 1
						tl["t"] = t
					else:
						_mm[k].set_instance_color(idx, _tile_col(k, tl, 0.0))
	var shake := SHAKE * (0.7 if sudden else 1.0)
	for k in layers:
		var list: Array = _tiles[k]
		var mm: MultiMesh = _mm[k]
		for i in list.size():
			var tl: Dictionary = list[i]
			var st := int(tl["state"])
			if st == 0 or st == 3:
				continue
			var age := t - float(tl["t"])
			if st == 1 and age > shake:
				tl["state"] = 2
				tl["t"] = t
				age = 0.0
				(tl["shape"] as CollisionShape3D).disabled = true
			elif st == 2 and age > 2.0:
				tl["state"] = 3
			mm.set_instance_transform(i, _tile_xf(tl, age))
			mm.set_instance_color(i, _tile_col(k, tl, age))
	# Sudden death: random tiles crumble on their own.
	if sudden and fmod(t, 0.35) < dt:
		var k2 := rng.randi() % layers
		var list2: Array = _tiles[k2]
		var tl2: Dictionary = list2[rng.randi() % list2.size()]
		if int(tl2["state"]) == 0:
			tl2["state"] = 1
			tl2["t"] = t


func tiles_left(k: int) -> int:
	var n := 0
	for tl in _tiles[k]:
		if int(tl["state"]) == 0:
			n += 1
	return n


## 1 for a fresh tile, falling toward -1 as it wears; -2.2 for a hole.
func _tile_value(p: Vector3, k: int) -> float:
	var idx: int = _lookup[k].get(local_to_hex(Vector2(p.x, p.z)), -1)
	if idx < 0 or int(_tiles[k][idx]["state"]) != 0:
		return -2.2
	return lerpf(1.0, -1.0, clampf(float(_tiles[k][idx]["wear"]) / WEAR, 0.0, 1.0))


func _solid_local(p: Vector3, k: int) -> bool:
	var idx: int = _lookup[k].get(local_to_hex(Vector2(p.x, p.z)), -1)
	return idx >= 0 and int(_tiles[k][idx]["state"]) == 0


# ------------------------------------------------------------------ spin

func _build_spin(final_round: bool) -> void:
	var body := TourneyKit.static_body(self)
	body.name = "Disc"
	var inner := TourneyKit.disc(self, INNER_R, 1.6, Transform3D(), TourneyKit.deck_mat(TourneyKit.GRAPE, TourneyKit.CREAM, TourneyKit.LEMON, Vector2(INNER_R, INNER_R), 3, 3.0, INNER_R), body, 48)
	inner.name = "Inner"
	# Rim sectors (they fall away in turn).
	var order: Array = range(SECTORS)
	for i in order.size():
		var j := rng.randi_range(i, order.size() - 1)
		var tmp = order[i]
		order[i] = order[j]
		order[j] = tmp
	var first := 32.0 if final_round else 38.0
	for s in SECTORS:
		var a0 := TAU * s / SECTORS
		var a1 := TAU * (s + 1) / SECTORS
		# (The deck tucks 3 cm under the inner disc's edge: overlapping at the
		# same height the two tops z-fought in a ring. Collision still
		# overlaps flat, so there's no seam to catch a wheel.)
		var mesh := _sector_mesh(INNER_R - 0.05, SPIN_R, a0, a1, 1.6, INNER_R)
		var col: Color = [TourneyKit.PINK, TourneyKit.CYAN][s % 2]
		var m := TourneyKit.deck_mat(col, TourneyKit.CREAM, TourneyKit.LEMON, Vector2(SPIN_R, SPIN_R), 3, 3.0, SPIN_R)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = m
		add_child(mi)
		var cs := CollisionShape3D.new()
		var sh := ConvexPolygonShape3D.new()
		var pts := PackedVector3Array()
		for k in 5:
			var a := lerpf(a0, a1, k / 4.0)
			for rr in [INNER_R - 0.05, SPIN_R]:
				pts.append(Vector3(cos(a) * rr, 0.0, sin(a) * rr))
				pts.append(Vector3(cos(a) * rr, -1.6, sin(a) * rr))
		sh.points = pts
		cs.shape = sh
		body.add_child(cs)
		var at := first + order.find(s) * (8.0 if final_round else 9.0)
		# The rim kerb rides on the sector (it goes when the sector does).
		var lip := MeshInstance3D.new()
		lip.mesh = _sector_mesh(SPIN_R - 0.7, SPIN_R, a0, a1, 0.75)
		lip.position.y = 0.75
		lip.material_override = TourneyKit.gloss(TourneyKit.CREAM, 0.3)
		mi.add_child(lip)
		# The glow band under the rim, per sector so it falls with it (one
		# ring round the whole disc hung in the air once sectors had gone).
		var band := MeshInstance3D.new()
		band.mesh = _sector_mesh(SPIN_R + 0.1, SPIN_R + 0.7, a0, a1, 0.3)
		band.position.y = -0.65
		band.material_override = TourneyKit.glow(TourneyKit.LEMON, 2.4)
		band.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.add_child(band)
		var kerbs := _kerb(body, SPIN_R - 0.35, 0.0, 5, a0, a1)
		_sectors.append({"shape": cs, "mesh": mi, "mat": m, "at": at, "state": 0, "a0": a0, "a1": a1, "kerbs": kerbs})
	TourneyKit.cyl(self, INNER_R * 0.8, 4.0, 14.0, Transform3D(Basis(), Vector3(0.0, -8.6, 0.0)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), 24)
	# Pillar and bars.
	TourneyKit.cyl(self, 2.4, 2.8, 3.4, Transform3D(Basis(), Vector3(0.0, 1.7, 0.0)), TourneyKit.gloss(TourneyKit.LEMON, 0.3), 20)
	var pc := CollisionShape3D.new()
	var ps := CylinderShape3D.new()
	ps.radius = 2.7
	ps.height = 3.4
	pc.shape = ps
	pc.position = Vector3(0.0, 1.7, 0.0)
	body.add_child(pc)
	_spin_dir = 1.0 if rng.randf() < 0.5 else -1.0
	_omega = 0.62 if final_round else 0.5
	_bar = _make_bar("Sweeper", SPIN_R - 0.5, TourneyKit.PINK)
	_bar2 = _make_bar("Sweeper2", SPIN_R * 0.62, TourneyKit.CYAN)
	_bar2.position.y = -3.0
	_bar2.visible = false


func _make_bar(nm: String, reach: float, col: Color) -> AnimatableBody3D:
	var b := TourneyKit.mover(self, TourneyKit.OBST_LAYER, nm)
	b.position = Vector3(0.0, 1.0, 0.0)
	TourneyKit.box(b, Vector3(reach * 2.0, 1.2, 1.4), Transform3D(), TourneyKit.gloss(col, 0.25), b)
	for s in [-1.0, 1.0]:
		TourneyKit.box(b, Vector3(1.8, 1.3, 1.5), Transform3D(Basis(), Vector3(s * (reach - 1.0), 0.0, 0.0)), TourneyKit.glow(TourneyKit.LEMON, 2.2), null, false)
	return b


## A ring sector: top, outer and inner walls, underside, both ends (each
## wound to face out). `tuck` > r0: the top from r0 to tuck sits 3 cm lower,
## under whatever covers that band.
func _sector_mesh(r0: float, r1: float, a0: float, a1: float, h: float, tuck := -1.0) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := 10
	var rt := tuck if tuck > r0 and tuck < r1 else r0
	var low := Vector3.DOWN * 0.03
	for k in n:
		var aa := lerpf(a0, a1, float(k) / n)
		var ab := lerpf(a0, a1, float(k + 1) / n)
		var p := [Vector3(cos(aa) * rt, 0, sin(aa) * rt), Vector3(cos(aa) * r1, 0, sin(aa) * r1),
			Vector3(cos(ab) * r1, 0, sin(ab) * r1), Vector3(cos(ab) * rt, 0, sin(ab) * rt)]
		# Top.
		st.set_normal(Vector3.UP)
		for v in [p[0], p[2], p[1], p[0], p[3], p[2]]:
			st.add_vertex(v)
		var qa := Vector3(cos(aa) * r0, 0, sin(aa) * r0)
		var qb := Vector3(cos(ab) * r0, 0, sin(ab) * r0)
		if rt > r0:
			# The tucked strip, and the 3 cm step up to the main top.
			for v in [qa + low, p[3] + low, p[0] + low, qa + low, qb + low, p[3] + low]:
				st.add_vertex(v)
			var inw := -Vector3(cos((aa + ab) * 0.5), 0, sin((aa + ab) * 0.5))
			st.set_normal(inw)
			for v in [p[0], p[3] + low, p[3], p[0], p[0] + low, p[3] + low]:
				st.add_vertex(v)
		# Inner wall (seen as a sector drops away).
		var iw := -Vector3(cos((aa + ab) * 0.5), 0, sin((aa + ab) * 0.5))
		st.set_normal(iw)
		var top_in := low if rt > r0 else Vector3.ZERO
		for v in [qa + top_in, qb + Vector3.DOWN * h, qb + top_in, qa + top_in, qa + Vector3.DOWN * h, qb + Vector3.DOWN * h]:
			st.add_vertex(v)
		# Outer wall.
		var o := Vector3(cos((aa + ab) * 0.5), 0, sin((aa + ab) * 0.5))
		st.set_normal(o)
		var d := Vector3.DOWN * h
		for v in [p[1], p[2], p[2] + d, p[1], p[2] + d, p[1] + d]:
			st.add_vertex(v)
		# Underside.
		st.set_normal(Vector3.DOWN)
		for v in [p[0] + d, p[1] + d, p[2] + d, p[0] + d, p[2] + d, p[3] + d]:
			st.add_vertex(v)
	# End walls.
	for aa in [a0, a1]:
		var nn := Vector3(-sin(aa), 0, cos(aa)) * (-1.0 if aa == a0 else 1.0)
		st.set_normal(nn)
		var q0 := Vector3(cos(aa) * r0, 0, sin(aa) * r0)
		var q1 := Vector3(cos(aa) * r1, 0, sin(aa) * r1)
		var d2 := Vector3.DOWN * h
		# Mirror the winding at the far end, or that wall faced inward and
		# was culled (a see-through end on every falling sector).
		var tri: Array = [q0, q1, q1 + d2, q0, q1 + d2, q0 + d2] if aa == a0 else [q0, q1 + d2, q1, q0, q0 + d2, q1 + d2]
		for v in tri:
			st.add_vertex(v)
	return st.commit()


func _tick_spin(dt: float) -> void:
	# Faster as the round goes on (and much faster in sudden death).
	var w := _omega + minf(t, 90.0) * 0.005 + (0.3 if sudden else 0.0)
	_angle += w * dt * _spin_dir
	_bar.rotation.y = _angle
	if t > 30.0 or sudden:
		if not _bar2.visible:
			_bar2.visible = true
		_bar2_up = move_toward(_bar2_up, 1.0, dt * 0.5)
		_bar2.position.y = lerpf(-3.0, 1.0, _bar2_up)
		_angle2 -= (w * 0.8) * dt * _spin_dir
		_bar2.rotation.y = _angle2
	for sc in _sectors:
		var st := int(sc["state"])
		var at := float(sc["at"]) - (12.0 if sudden else 0.0)
		if st == 0 and t > at - 3.0:
			sc["state"] = 1
		if st <= 1 and int(sc["state"]) == 1:
			(sc["mat"] as ShaderMaterial).set_shader_parameter("flash", 0.5 + 0.5 * sin(t * 18.0))
			if t > at:
				sc["state"] = 2
				sc["t"] = t
				(sc["shape"] as CollisionShape3D).disabled = true
				for kc: CollisionShape3D in sc["kerbs"]:
					kc.disabled = true
				(sc["mat"] as ShaderMaterial).set_shader_parameter("flash", 0.0)
		elif st == 2:
			var age := t - float(sc["t"])
			var mi: MeshInstance3D = sc["mesh"]
			mi.position.y = -0.5 * 9.8 * age * age
			mi.rotation.x = age * 0.3
			if age > 2.5:
				sc["state"] = 3
				mi.visible = false
	# Smack: bars push hard with their tangential speed.
	for car in cars:
		if not is_instance_valid(car):
			continue
		var id: int = car.get_instance_id()
		if _hit.get(id, -1.0) > t:
			continue
		var lp := to_local((car as Node3D).global_position)
		if lp.y > 3.0 or lp.y < -2.0:
			continue
		var rr := Vector2(lp.x, lp.z).length()
		if rr < 2.6:
			continue
		var a_car := atan2(lp.z, lp.x)
		for bar_i in 2:
			var ang := _angle if bar_i == 0 else _angle2
			var reach := SPIN_R if bar_i == 0 else SPIN_R * 0.62
			if bar_i == 1 and _bar2_up < 0.8:
				continue
			if rr > reach:
				continue
			for s in [0.0, PI]:
				# Godot: rotation.y = a turns +x toward -z; in atan2(z, x) terms that's -a.
				var a_bar: float = -ang + s
				var da := wrapf(a_car - a_bar, -PI, PI)
				if absf(da * rr) < 1.5:
					# The bar's angle (atan2(z, x)) runs at -spin for bar 0, +spin for bar 1.
					var f := -_spin_dir if bar_i == 0 else _spin_dir
					var tang := Vector3(-sin(a_bar), 0.0, cos(a_bar)) * f
					car.linear_velocity += global_transform.basis * (tang * clampf(w * rr * 0.7 + 3.5, 5.0, 13.0)) + Vector3.UP * clampf(w * rr * 0.18, 1.5, 4.5)
					_hit[id] = t + 0.6
					car.set_meta("smacked", t)


func _spin_solid(p: Vector3) -> bool:
	var rr := Vector2(p.x, p.z).length()
	if rr < INNER_R:
		return true
	if rr > SPIN_R:
		return false
	var a := fposmod(atan2(p.z, p.x), TAU)
	var s := clampi(int(a / (TAU / SECTORS)), 0, SECTORS - 1)
	return int(_sectors[s]["state"]) < 2


# ------------------------------------------------------------------ common

func _dress() -> void:
	# Floating hoops and balloons round the arena (looks only).
	var cols := [TourneyKit.PINK, TourneyKit.CYAN, TourneyKit.LEMON, TourneyKit.LIME, TourneyKit.GRAPE]
	for k in 10:
		var a := TAU * k / 10.0 + rng.randf() * 0.3
		var rr := radius + rng.randf_range(14.0, 26.0)
		var p := Vector3(cos(a) * rr, rng.randf_range(-6.0, 12.0), sin(a) * rr)
		if k % 2 == 0:
			var b := TourneyKit.sphere(self, rng.randf_range(2.4, 3.8), Transform3D(Basis().scaled(Vector3(1, 1.2, 1)), p), TourneyKit.gloss(cols[k % cols.size()], 0.18))
			b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		else:
			var ring := TourneyKit.ring(self, 4.5, 0.35, Transform3D(Basis(Vector3.UP, a) * Basis(Vector3.RIGHT, PI * 0.5), p), TourneyKit.glow(cols[k % cols.size()], 2.2))
			ring.set_meta("spin", rng.randf_range(-0.5, 0.5))


func lowest_y() -> float:
	return layer_y(layers - 1) if variant == "tiles" else 0.0


func is_out(car: Node3D) -> bool:
	return to_local(car.global_position).y < lowest_y() - OUT_DROP


## Spots round the top floor, facing the middle: never two cars on one
## tile, never in the sweeper's path.
func start_slots(n: int) -> Array:
	var pts: Array = []
	if variant == "tiles":
		# Distinct tile centres, spread out (greedy farthest-point from a ring).
		var cand: Array = []
		for tl in _tiles[0]:
			var p: Vector3 = tl["p"]
			var d := Vector2(p.x, p.z).length()
			if d > radius * 0.25 and d < radius * 0.8:
				cand.append(Vector3(p.x, 0.8, p.z))
		cand.sort_custom(func(a, b): return atan2(a.z, a.x) < atan2(b.z, b.x))
		while pts.size() < n and not cand.is_empty():
			var best := 0
			var best_d := -1.0
			for i in cand.size():
				var md := INF
				for q in pts:
					md = minf(md, (cand[i] as Vector3).distance_to(q))
				if pts.is_empty():
					md = Vector2(cand[i].x, cand[i].z).length()
				if md > best_d:
					best_d = md
					best = i
			pts.append(cand[best])
			cand.remove_at(best)
	else:
		var ring_r := radius * (0.62 if n > 10 else 0.5)
		for i in n:
			# Half a step round: the bar starts along x, between two cars.
			var a := TAU * (i + 0.5) / n
			pts.append(Vector3(cos(a) * ring_r, 0.8, sin(a) * ring_r))
	var out: Array = []
	for p: Vector3 in pts:
		var look := -p
		if variant == "tiles":
			# Round the ring, not into the middle (they'd all meet there).
			look = Vector3(-p.z, 0.0, p.x) - p * 0.25
		look.y = 0.0
		out.append(global_transform * Transform3D(Basis.looking_at(look.normalized(), Vector3.UP), p))
	return out


func _physics_process(dt: float) -> void:
	if not live:
		return
	t += dt
	if variant == "tiles":
		_tick_tiles(dt)
	else:
		_tick_spin(dt)


func _process(dt: float) -> void:
	for n in get_children():
		if n.has_meta("spin"):
			n.rotate_object_local(Vector3.UP, float(n.get_meta("spin")) * dt)


## Bot guidance for a car: a target to drive at and a speed cap.
## Sweeper turn rate now (rad/s), as _tick_spin moves it.
func _spin_w() -> float:
	return _omega + minf(t, 90.0) * 0.005 + (0.3 if sudden else 0.0)


## Spin: how close (m, along the arc) the nearest bar arm is to local point
## p `dt` seconds from now. INF where no bar reaches.
func _bar_gap(p: Vector3, dt: float) -> float:
	var rr := Vector2(p.x, p.z).length()
	if rr < 2.6:
		return INF
	var w := _spin_w()
	var a_p := atan2(p.z, p.x)
	var gap := INF
	for bar_i in 2:
		var reach := SPIN_R if bar_i == 0 else SPIN_R * 0.62
		if rr > reach + 1.0:
			continue
		var up := _bar2_up if bar_i == 1 else 1.0
		if bar_i == 1 and (t + dt < 30.0 and not sudden):
			continue
		if bar_i == 1 and up < 0.5 and t + dt < 32.0:
			continue
		var a_now := -_angle if bar_i == 0 else -_angle2
		var rate := -w * _spin_dir if bar_i == 0 else 0.8 * w * _spin_dir
		for sh in [0.0, PI]:
			var a_bar: float = a_now + rate * dt + sh
			gap = minf(gap, absf(wrapf(a_p - a_bar, -PI, PI)) * rr)
	return gap


## A point (local) that ends the round for a car reaching it: off the
## stage, or a hole in the bottom floor (a hole higher up only drops a floor).
func _deadly(p: Vector3, layer: int) -> bool:
	if variant == "tiles":
		var idx: int = _lookup[layer].get(local_to_hex(Vector2(p.x, p.z)), -1)
		if idx < 0:
			return true
		return layer == layers - 1 and int(_tiles[layer][idx]["state"]) != 0
	return not _spin_solid(p)


## Distance along dir (local, flat) to the first deadly point, up to max_d.
func _room(lp: Vector3, dir: Vector3, layer: int, max_d := 22.0) -> float:
	var d := 1.5
	while d <= max_d:
		if _deadly(lp + dir * d, layer):
			return d
		d += 1.5
	return max_d


func advise(car: Node3D, who: Dictionary, others: Array) -> Dictionary:
	var lp := to_local(car.global_position)
	var fwd := -(global_transform.basis.inverse() * car.global_basis).z
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length() > 0.1 else Vector3.FORWARD
	var vel := global_transform.basis.inverse() * (car as RigidBody3D).linear_velocity if car is RigidBody3D else Vector3.ZERO
	vel.y = 0.0
	var spd := maxf(vel.length(), 6.0)
	var rough := float(who.get("rough", 0.3))
	var focus := float(who.get("focus", 0.5))
	var smart := not OLD_BOTS
	var best := Vector3.ZERO
	var best_s := -INF
	var best_dir := fwd
	var layer := 0
	if variant == "tiles":
		for k in layers:
			if lp.y > layer_y(k) - 4.0:
				layer = k
				break
	for k in 16 if smart else 12:
		var a := TAU * k / (16.0 if smart else 12.0) + randf() * 0.2
		var dir := Vector3(cos(a), 0.0, sin(a))
		var s := 0.0
		for d: float in ([3.0, 6.0, 9.0, 13.0] if smart else [5.0, 9.0, 14.0]):
			var q := lp + dir * d
			var v: float
			if variant == "tiles":
				v = _tile_value(q, layer)
				if smart and _deadly(q, layer):
					v = -6.0
			else:
				v = 1.0 if _spin_solid(q) else (-6.0 if smart else -2.2)
				if smart:
					# Where the bars will be when we get there.
					var gap := _bar_gap(q, d / spd)
					if gap < 5.0:
						v -= (5.0 - gap) * 0.9 * lerpf(0.6, 1.0, focus)
					# (And a sector about to go: flashing.)
					var rr := Vector2(q.x, q.z).length()
					if rr > INNER_R and rr < SPIN_R:
						var sc_i := clampi(int(fposmod(atan2(q.z, q.x), TAU) / (TAU / SECTORS)), 0, SECTORS - 1)
						if int(_sectors[sc_i]["state"]) == 1:
							v -= 1.6
			s += v * (1.4 - d / 20.0)
		# Away from the edge, keep a heading (a car can't stop on tiles).
		var edge := Vector2(lp.x + dir.x * 10.0, lp.z + dir.z * 10.0).length()
		s -= maxf(0.0, edge - (radius - 6.0)) * (0.5 if smart else 0.25)
		s += dir.dot(fwd) * (1.2 if variant == "tiles" else 0.5)
		if smart:
			# Stay off the rim: that's where everyone goes out.
			var r8 := Vector2(lp.x + dir.x * 8.0, lp.z + dir.z * 8.0).length()
			s -= maxf(0.0, r8 - (radius - 9.0)) * 0.45
		if smart and variant == "spin":
			# Where the bars can't sweep you off: in close (a smack there is
			# soft), outside the second bar's reach once it's up.
			var r_to := Vector2(lp.x + dir.x * 8.0, lp.z + dir.z * 8.0).length()
			var band := 9.0 if t < 28.0 and not sudden else 21.5
			s -= absf(r_to - band) * 0.14
		# Keep clear of the others (a heap drops a whole patch of tiles).
		for o in others:
			if o == car or not is_instance_valid(o):
				continue
			var ol := to_local((o as Node3D).global_position) - lp
			ol.y = 0.0
			var od := ol.length()
			if od < 14.0 and od > 0.1 and dir.dot(ol / od) > 0.6:
				s -= (14.0 - od) / 14.0 * (2.2 if variant == "tiles" else 1.0) * (1.0 - rough * 0.6)
		if variant == "spin" and not smart:
			# Stay just behind the sweeper (it's moving away from there).
			var a_car := atan2(lp.z + dir.z * 8.0, lp.x + dir.x * 8.0)
			for ang in [_angle, _angle + PI]:
				var a_bar: float = -ang
				# The bar's angle (atan2(z, x)) runs at -spin: da < 0 is ahead of it (danger).
				var da := wrapf(a_car - a_bar, -PI, PI) * _spin_dir
				if da < 0.0 and da > -0.9:
					s -= 3.0 * focus
				elif da > 0.0 and da < 0.8:
					s += 0.8 * focus
		s += randf() * (1.0 - focus) * (1.2 if smart else 2.0)
		if s > best_s:
			best_s = s
			best = lp + dir * 12.0
			best_dir = dir
	# The rough ones go hunting: shove the nearest car toward the edge.
	if rough > 0.55 and randf() < rough * 0.6:
		var near: Node3D = null
		var nd := 18.0
		for o in others:
			if o == car or not is_instance_valid(o):
				continue
			var d := (o as Node3D).global_position.distance_to(car.global_position)
			if d < nd:
				nd = d
				near = o
		if near:
			var olp := to_local(near.global_position)
			var out := Vector3(olp.x, 0.0, olp.z).normalized()
			var aim := olp + out * 2.0
			var ok2 := _solid_local(aim, layer) if variant == "tiles" else _spin_solid(aim)
			# (Not a shove that carries us over after them.)
			if ok2 and (not smart or Vector2(aim.x, aim.z).length() < radius - 7.0):
				best = aim
				best_dir = (aim - lp).normalized()
	var cap := 13.0 if variant == "tiles" else 15.0
	if smart:
		# Only as fast as we can stop before the drop: along the way we're
		# going (momentum) and the way we're turning to.
		var hd := vel.normalized() if vel.length() > 3.0 else fwd
		var room := minf(_room(lp, hd, layer), _room(lp, best_dir, layer) + 4.0)
		cap = clampf(sqrt(2.0 * 7.0 * maxf(0.0, room - 3.0)), 5.0 if variant == "tiles" else 3.0, cap)
		# Nose at the drop and the way out behind: back out, don't creep on
		# turning (a car needs ~7 m to come round).
		if _room(lp, fwd, layer, 9.0) < 7.5 and best_dir.dot(fwd) < 0.2 and vel.length() < 6.0:
			return {"target": to_global(Vector3(best.x, lp.y, best.z)), "cap": cap, "reverse": true}
	return {"target": to_global(Vector3(best.x, lp.y, best.z)), "cap": cap}
