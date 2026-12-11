class_name BuildingMesher
extends RefCounted
## Turns CityLayout building specs into merged mesh arrays (one surface per
## chunk per LOD) for building.gdshader. Pure data in, Mesh arrays out, so it
## can run on a worker thread or in the offline bake.
## Winding: Godot treats clockwise triangles as front faces.

const KIND_WALL := 0.0
const KIND_TRIM := 1.0
const KIND_ROOF := 2.0
const METAL_ROOF := 8.0
const KIND_GLASS := 3.0
const KIND_SIGN := 4.0
const KIND_SHORE := 5.0   # rock / sand round the island (ground.gdshader shades it)
const KIND_STONE := 6.0   # dressed-stone base course (ashlar, no windows)
const KIND_BRIDGE_ROAD := 7.0
const TRIM_PORTAL_LAMP := 50.0    # KIND_TRIM style: warm emissive brass entrance lantern
const TRIM_BALCONY_GLASS := 52.0  # KIND_TRIM style: dark-tinted glass balustrade panel
const PITCHED_COLORS := [
	Color(0.24, 0.27, 0.31),  # slate blue-grey
	Color(0.20, 0.21, 0.23),  # dark charcoal slate
	Color(0.56, 0.28, 0.20),  # warm terracotta
	Color(0.46, 0.30, 0.24),  # weathered clay
	Color(0.28, 0.31, 0.30),  # coastal lead-slate
]
const ROOF_COLOR := Color(0.40, 0.40, 0.41)
## Roof finishes picked per building: gravel, tar, pale concrete, rust, green.
const ROOF_COLORS := [Color(0.40, 0.40, 0.41), Color(0.24, 0.25, 0.27), Color(0.6, 0.59, 0.56),
	Color(0.45, 0.33, 0.28), Color(0.36, 0.44, 0.3)]
const CRANE_YELLOW := Color(0.93, 0.68, 0.12)
const STEEL := Color(0.22, 0.23, 0.25)
const CONCRETE := Color(0.6, 0.59, 0.56)
const BRIDGE_RED := Color(0.66, 0.17, 0.12)
## Shop awnings at street level (brand-friendly, slightly muted).
const AWNING_COLORS := [Color(0.72, 0.16, 0.14), Color(0.13, 0.36, 0.3), Color(0.15, 0.22, 0.42),
	Color(0.85, 0.62, 0.18), Color(0.86, 0.82, 0.72), Color(0.42, 0.18, 0.36)]
# Match the face grid in building.gdshader. Storey boundaries are used
# for real slabs, fire escapes and façade trims.
const FACADE_BAYS := [Vector2(3.0, 3.6), Vector2(3.2, 3.0), Vector2(1.6, 3.8),
	Vector2(4.0, 4.4), Vector2(2.6, 3.6), Vector2(3.6, 4.2), Vector2(1.5, 3.7), Vector2(2.2, 3.6)]
const KERB := 0.15        # m: pavement blocks stand this far above the road
const PARAPET := 0.3       # m: roof-edge lip; under Player.STEP_MAX, so a run steps onto it
const PARAPET_T := 0.3     # m: its thickness
const LEDGE_OUT := 0.08    # m: stone courses stand this far proud of the wall (visual only)
const PLINTH_OUT := 0.15   # m: ground-floor plinth band
const PLINTH_H := 0.9
const AWNING_Y := 3.25
const AWNING_OUT := 1.3
const IRON := [Color(0.11, 0.12, 0.12), Color(0.1, 0.16, 0.13), Color(0.3, 0.12, 0.09)]
const ESCAPE_DEPTH := 1.35   # m: fire-escape platforms stand this far out
const FIN_OUT := 0.24        # m: glass-tower fins
## Outskirt backdrop blocks opt out of features (drawn plain, collide plain).
const NO_FEATURES := {"draw": [], "beams": [], "col": [], "col_human": []}

var verts := PackedVector3Array()
var normals := PackedVector3Array()
var colors := PackedColorArray()
var uvs := PackedVector2Array()
var uv2s := PackedVector2Array()
var indices := PackedInt32Array()
## Frame applied to everything drawn while set (a building's lot frame, see
## CityLayout.bxf). Identity = world.
var xf := Transform3D.IDENTITY
var _xf_on := false


func _begin(b: Dictionary) -> void:
	if float(b.get("rot", 0.0)) != 0.0:
		xf = CityLayout.bxf(b)
		_xf_on = true


func _end() -> void:
	xf = Transform3D.IDENTITY
	_xf_on = false


func is_empty() -> bool:
	return verts.is_empty()


## Closed street-front stand-ins (_street_front_proxy) go into their own
## mesh, drawn with building_fronts.gdshader: they vanish within 62 m (the
## real room streams in there) by discard, and keeping that discard out of
## the main facade shader keeps hidden-surface removal on for every other
## building pixel (Apple TBDR GPUs turn it off for a shader that discards).
var fronts: BuildingMesher


func fronts_arrays() -> Variant:
	return null if fronts == null or fronts.is_empty() else fronts.arrays()


func arrays() -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = verts
	a[Mesh.ARRAY_NORMAL] = normals
	a[Mesh.ARRAY_COLOR] = colors
	a[Mesh.ARRAY_TEX_UV] = uvs
	a[Mesh.ARRAY_TEX_UV2] = uv2s
	a[Mesh.ARRAY_INDEX] = indices
	return a


## Quad from four corners given clockwise as seen from the front.
func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, ua: Vector2, ub: Vector2,
		uc: Vector2, ud: Vector2, col: Color, kind: float, style: float, seed: float) -> void:
	if _xf_on:
		a = xf * a
		b = xf * b
		c = xf * c
		d = xf * d
		n = xf.basis * n
	var i := verts.size()
	verts.append_array([a, b, c, d])
	normals.append_array([n, n, n, n])
	var cc := Color(col.r, col.g, col.b, kind / 8.0)
	colors.append_array([cc, cc, cc, cc])
	uvs.append_array([ua, ub, uc, ud])
	var s2 := Vector2(style, seed)
	uv2s.append_array([s2, s2, s2, s2])
	indices.append_array([i, i + 1, i + 2, i, i + 2, i + 3])


## Four outward walls of an axis-aligned box, UV u running round the perimeter.
func walls(x0: float, z0: float, x1: float, z1: float, y0: float, y1: float, col: Color,
		kind: float, style: float, seed: float, uv_y0 := -1.0, hole := {}) -> void:
	var vy0 := y0 if uv_y0 < 0.0 else uv_y0
	var vy1 := vy0 + (y1 - y0)
	var corners := [Vector2(x0, z1), Vector2(x1, z1), Vector2(x1, z0), Vector2(x0, z0)]
	var ns := [Vector3.BACK, Vector3.RIGHT, Vector3.FORWARD, Vector3.LEFT]
	var u := 0.0
	for k in 4:
		var a: Vector2 = corners[k]
		var b: Vector2 = corners[(k + 1) % 4]
		var w := a.distance_to(b)
		var cuts: Array = []
		if not hole.is_empty():
			if int(hole["face"]) == k:
				cuts.append([float(hole["oa0"]), float(hole["oa1"]), float(hole["oy0"]), float(hole["oy1"])])
			for wn in hole.get("wins", []):
				if int(wn[0]) == k:
					cuts.append([float(wn[1]), float(wn[2]), float(wn[3]), float(wn[4])])
		if not cuts.is_empty():
			# A home's windows: the face drawn round its openings (columns
			# between the openings' edges, each minus the openings it crosses),
			# UVs continuous with the rest.
			var xs := [0.0, w]
			for c in cuts:
				xs.append(clampf(c[0], 0.0, w))
				xs.append(clampf(c[1], 0.0, w))
			xs.sort()
			for ci in xs.size() - 1:
				var p0: float = xs[ci]
				var p1: float = xs[ci + 1]
				if p1 - p0 < 0.001:
					continue
				var ys := [[y0, y1]]
				for c in cuts:
					if c[0] <= p0 + 0.001 and c[1] >= p1 - 0.001:
						var nys := []
						for iv in ys:
							if c[3] <= iv[0] or c[2] >= iv[1]:
								nys.append(iv)
								continue
							if c[2] > iv[0]:
								nys.append([iv[0], c[2]])
							if c[3] < iv[1]:
								nys.append([c[3], iv[1]])
						ys = nys
				for iv in ys:
					var h0: float = iv[0]
					var h1: float = iv[1]
					if h1 - h0 < 0.001:
						continue
					var pa := a.lerp(b, p0 / w)
					var pb := a.lerp(b, p1 / w)
					quad(Vector3(pa.x, h1, pa.y), Vector3(pb.x, h1, pb.y), Vector3(pb.x, h0, pb.y), Vector3(pa.x, h0, pa.y), ns[k],
						Vector2(u + p0, vy0 + h1 - y0), Vector2(u + p1, vy0 + h1 - y0), Vector2(u + p1, vy0 + h0 - y0),
						Vector2(u + p0, vy0 + h0 - y0), col, kind, style, seed)
					_face_span(w, style, seed)
					var n2 := uv2s.size()
					for q in 4:  # (the corner shading's 0..1 across the whole face)
						var t := (p0 if q == 0 or q == 3 else p1) / w
						uv2s[n2 - 4 + q].x = style + minf(t, 0.999)
			u += w
			continue
		quad(Vector3(a.x, y1, a.y), Vector3(b.x, y1, b.y), Vector3(b.x, y0, b.y), Vector3(a.x, y0, a.y), ns[k],
			Vector2(u, vy1), Vector2(u + w, vy1), Vector2(u + w, vy0), Vector2(u, vy0), col, kind, style, seed)
		_face_span(w, style, seed)
		u += w


## Tells the shader where a wall face's corners are, for corner quoins and
## edge shading: UV2.x = style + 0..1 across the face, UV2.y = width (¼ m
## steps) + seed. Quads without it (roofs, undersides) read as width 0.
func _face_span(w: float, style: float, seed: float) -> void:
	var n := uv2s.size()
	# Seed in 1/256 steps, centred, so interpolation noise can't change it.
	var wy := floorf(w * 4.0) + (floorf(seed * 256.0) + 0.5) / 256.0
	uv2s[n - 4] = Vector2(style, wy)
	uv2s[n - 3] = Vector2(style + 0.999, wy)
	uv2s[n - 2] = Vector2(style + 0.999, wy)
	uv2s[n - 1] = Vector2(style, wy)


func top(x0: float, z0: float, x1: float, z1: float, y: float, col: Color, kind: float, style: float, seed: float) -> void:
	quad(Vector3(x0, y, z0), Vector3(x1, y, z0), Vector3(x1, y, z1), Vector3(x0, y, z1), Vector3.UP,
		Vector2(x0, z0), Vector2(x1, z0), Vector2(x1, z1), Vector2(x0, z1), col, kind, style, seed)


func bottom(x0: float, z0: float, x1: float, z1: float, y: float, col: Color, kind: float, style: float, seed: float) -> void:
	quad(Vector3(x0, y, z1), Vector3(x1, y, z1), Vector3(x1, y, z0), Vector3(x0, y, z0), Vector3.DOWN,
		Vector2(x0, z1), Vector2(x1, z1), Vector2(x1, z0), Vector2(x0, z0), col, kind, style, seed)


## The frame beam() builds a box in: x across (w), y up-ish (h), z along
## (negated, so the basis is right-handed for collision shapes).
static func beam_basis(a: Vector3, b: Vector3) -> Basis:
	var f := (b - a).normalized()
	var up := Vector3.UP if absf(f.y) < 0.95 else Vector3.RIGHT
	var s := f.cross(up).normalized()
	var u := s.cross(f).normalized()
	return Basis(s, u, -f)


## Box of cross-section w x h from a to b (any direction), four sides + caps.
func beam(a: Vector3, b: Vector3, w: float, h: float, col: Color, kind := KIND_TRIM, caps := false) -> void:
	var d := b - a
	var length := d.length()
	if length < 0.001:
		return
	var f := d / length
	var up := Vector3.UP if absf(f.y) < 0.95 else Vector3.RIGHT
	var s := f.cross(up).normalized()
	var u := s.cross(f).normalized()
	var hs := s * w * 0.5
	var hu := u * h * 0.5
	var sides := [[hu, s], [hs, -u], [-hu, -s], [-hs, u]]
	for k in 4:
		var c0: Vector3 = sides[k][0]
		var c1: Vector3 = sides[(k + 1) % 4][0]
		var p0 := c0 + c1
		var p1 := c0 - c1
		var n: Vector3 = (c0).normalized()
		# Pick the winding that faces outward (clockwise seen from outside).
		var qa := a + p0
		var qb := b + p0
		var qc := b + p1
		var qd := a + p1
		if (qb - qa).cross(qc - qa).dot(n) > 0.0:
			quad(qa, qd, qc, qb, n, Vector2.ZERO, Vector2(0, length), Vector2(w, length), Vector2(w, 0), col, kind, 0, 0)
		else:
			quad(qa, qb, qc, qd, n, Vector2.ZERO, Vector2(0, length), Vector2(w, length), Vector2(w, 0), col, kind, 0, 0)
	if caps:
		for e in [[b, f], [a, -f]]:
			var o: Vector3 = e[0]
			var n2: Vector3 = e[1]
			var v := [o + hs + hu, o - hs + hu, o - hs - hu, o + hs - hu]
			if (v[1] - v[0]).cross(v[2] - v[0]).dot(n2) > 0.0:
				v.reverse()
			quad(v[0], v[1], v[2], v[3], n2, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, col, kind, 0, 0)


## Solid axis-aligned box (walls, top, bottom) in one flat colour, with optional
## KIND_TRIM shader style code and baked contact AO on small architectural trim.
func solid(x0: float, z0: float, x1: float, z1: float, y0: float, y1: float, col: Color, kind := KIND_TRIM, style := 0.0) -> void:
	var wall_start := colors.size()
	walls(x0, z0, x1, z1, y0, y1, col, kind, style, 0)
	if kind == KIND_TRIM and style < 49.0 and (y1 - y0) < 3.0:
		# Subtle bottom-edge contact AO on balconies, ledges, plinths and trim.
		for idx in range(wall_start, colors.size(), 4):
			for bot_off in [2, 3]:
				var c2: Color = colors[idx + bot_off]
				colors[idx + bot_off] = Color(c2.r * 0.88, c2.g * 0.88, c2.b * 0.88, c2.a)
	top(x0, z0, x1, z1, y1, col, kind, style, 0)
	bottom(x0, z0, x1, z1, y0, col.darkened(0.30), kind, style, 0)


## Darkens the bottom two vertices of every quad added since `start_idx` in
## `colors` (used to bake zero-cost contact AO on plinths and parapet bases).
func _bake_quad_bottom_ao(start_idx: int, factor: float) -> void:
	for idx in range(start_idx, colors.size(), 4):
		for bot_off in [2, 3]:
			var c2: Color = colors[idx + bot_off]
			colors[idx + bot_off] = Color(c2.r * factor, c2.g * factor, c2.b * factor, c2.a)


## Square lattice mast (4 chords, zig-zag bracing on every face).
func lattice(base: Vector3, height: float, size: float, col: Color, section := 4.0, detailed := true) -> void:
	var hs := size * 0.5
	var cs := [Vector3(-hs, 0, -hs), Vector3(hs, 0, -hs), Vector3(hs, 0, hs), Vector3(-hs, 0, hs)]
	if not detailed:
		solid(base.x - hs, base.z - hs, base.x + hs, base.z + hs, base.y, base.y + height, col)
		return
	for c in cs:
		beam(base + c, base + c + Vector3.UP * height, 0.45, 0.45, col)
	var n := maxi(1, int(height / section))
	var step := height / n
	for i in n:
		var y0 := base.y + i * step
		for k in 4:
			var a: Vector3 = cs[k]
			var b: Vector3 = cs[(k + 1) % 4]
			var p0 := Vector3(base.x, y0, base.z) + (a if i % 2 == 0 else b)
			var p1 := Vector3(base.x, y0 + step, base.z) + (b if i % 2 == 0 else a)
			beam(p0, p1, 0.22, 0.22, col)


## Triangular lattice girder from a to b (a jib or boom), apex on top.
func girder(a: Vector3, b: Vector3, width: float, depth: float, col: Color, detailed := true) -> void:
	var d := b - a
	var length := d.length()
	var f := d / length
	var s := f.cross(Vector3.UP).normalized() * width * 0.5
	var up := Vector3.UP * depth
	if not detailed:
		beam(a + up * 0.5, b + up * 0.5, width, depth, col, KIND_TRIM, true)
		return
	var chords := [a - s, a + s, a + up]
	for c in chords:
		beam(c, c + d, 0.4, 0.4, col)
	var n := maxi(1, int(length / 3.0))
	for i in n:
		var p := a + f * (length * i / n)
		var q := a + f * (length * (i + 1) / n)
		beam(p - s, q + up, 0.14, 0.14, col)
		beam(p + s, q + up, 0.14, 0.14, col)
		beam(q - s, q + s, 0.14, 0.14, col)


static func trim_color(b: Dictionary) -> Color:
	var c: Color = b["color"]
	match int(b["style"]):
		CityLayout.Style.GLASS, CityLayout.Style.DARK_GLASS:
			return Color(0.62, 0.66, 0.68)
		CityLayout.Style.BRICK, CityLayout.Style.WAREHOUSE:
			return Color(0.86, 0.82, 0.74)
		_:
			return c.lightened(0.12)


## Detailed LOD: walls, cornice slabs with undersides, parapet roof. Drawn in
## the building's frame (rotated lots).
func add_building(b: Dictionary, detailed: bool) -> void:
	_begin(b)
	_add_building(b, detailed)
	_end()


func _add_building(b: Dictionary, detailed: bool) -> void:
	match b["kind"]:
		"invisible", "structure":
			return
		"sign":
			_add_sign(b, detailed)
			return
		"frame":
			_add_frame(b, detailed)
			return
		"plain":
			for t in b["tiers"]:
				if b.get("ashlar", false):
					walls(t[0], t[1], t[2], t[3], t[4], t[5], b["color"], KIND_STONE, 0.0, b["seed"], 0.0)
					top(t[0], t[1], t[2], t[3], t[5], b["color"], KIND_TRIM, 0.0, 0.0)
				else:
					solid(t[0], t[1], t[2], t[3], t[4], t[5], b["color"])
			return
	var style := float(b["style"])
	var seed: float = b["seed"]
	var col: Color = b["color"]
	var glassy := style == CityLayout.Style.GLASS or style == CityLayout.Style.DARK_GLASS
	var wall_kind := KIND_GLASS if glassy else KIND_WALL
	var trim := trim_color(b)
	var roof: Color = ROOF_COLORS[int(seed * 997.0) % ROOF_COLORS.size()]
	if roof == ROOF_COLORS[4] and tiers_top(b) > 60.0:
		roof = ROOF_COLORS[0]  # green roofs on low buildings only
	var tiers: Array = b["tiers"]
	var base := base_of(b)
	var bc := base_course(b)
	if bc.has_volume():
		# On a slope the lot is level at its uphill corner; down the hill the
		# building stands on a dressed-stone base course to the street.
		# (KIND_STONE, not KIND_WALL: as a wall the facade shader painted
		# windows and shop glass on it, a strip of half-buried fake shops
		# along the foot of every building on a slope.)
		var stone := Color(0.56, 0.53, 0.48) if _glassy(b) else trim.darkened(0.18)
		# (UV.y from 0 at its foot, 0.3 m under the street: the shader's grime line.)
		# (Its "style" carries its height for building.gdshader – 10 + quarter
		# metres – so graffiti sits under its top, clear of the street.)
		walls(bc.position.x, bc.position.z, bc.end.x, bc.end.z, bc.position.y, bc.end.y, stone, KIND_STONE,
			10.0 + minf(floorf((bc.end.y - bc.position.y) * 4.0), 80.0), seed, 0.0)
		top(bc.position.x, bc.position.z, bc.end.x, bc.end.z, bc.end.y, stone.lightened(0.05), KIND_TRIM, 0, 0)
	if shaped(b):
		_add_shaped(b, detailed, style, seed, col, wall_kind, trim, roof, base, glassy)
		return
	for i in tiers.size():
		var t: Array = tiers[i]
		var x0: float = t[0]
		var z0: float = t[1]
		var x1: float = t[2]
		var z1: float = t[3]
		var y0: float = t[4]
		var y1: float = t[5]
		var apt: Dictionary = b.get("apt", {})
		var has_apt := not apt.is_empty() and int(apt["t"]) == i
		var street_front := i == 0 and b.has("street_use")
		var shell_style := style
		if i == 0 and apt.get("ground", false):
			shell_style += 60.0 if apt.get("flagship", false) else 20.0
		elif i == 0 and residential_tower(b):
			shell_style += 80.0   # (a residential street floor: building.gdshader)
		var opening := apt if has_apt and (detailed or not street_front) else {}
		if i == 0 and not apt.is_empty() and apt.has("core") and not apt.get("ground", false):
			# The home's street door into its lobby (the bottom tier).
			var door := Apartments.core_door(apt)
			if not door.is_empty():
				if opening.is_empty():
					opening = {"face": -1, "wins": [door]}
				else:
					opening = opening.duplicate()
					opening["wins"] = (opening.get("wins", []) as Array) + [door]
		_facade_tier(t, col, wall_kind, shell_style, seed, base, opening)
		if street_front and detailed:
			_street_front_proxy(t, apt, col, seed)
		if detailed and i == 0 and b["kind"] == "normal" and _on_ground(b, t):
			_frontage_courses(t, int(style), seed, col, trim, apt)
			_shopfront_frames(t, int(style), seed, col, trim, apt)
		if b["kind"] == "bridge" or _overhangs(tiers, i) or not _on_ground(b, t) and i == 0:
			# Underside: sky bridges, cantilevered tiers, towers' first tier
			# (hidden on their podium, but they never show a hole).
			bottom(x0, z0, x1, z1, y0, trim.darkened(0.18) if b["kind"] == "bridge" else col.darkened(0.32), KIND_TRIM, style, seed)
		var pitched := i == tiers.size() - 1 and _has_pitched_roof(b)
		if detailed:
			var o := cornice_out(b)
			var ch := cornice_h(b)
			var c_start := colors.size()
			walls(x0 - o, z0 - o, x1 + o, z1 + o, y1 - ch * 0.5, y1 + ch * 0.5, trim, KIND_TRIM, style, seed)
			_bake_quad_bottom_ao(c_start, 0.88)
			bottom(x0 - o, z0 - o, x1 + o, z1 + o, y1 - ch * 0.5, trim.darkened(0.28), KIND_TRIM, style, seed)
			roof_top(x0 - o, z0 - o, x1 + o, z1 + o, y1 + ch * 0.5, roof, seed, style)
			if pitched:
				_pitched_roof(b, t, y1 + ch * 0.5, o, col, trim, true)
			elif b["kind"] != "bridge":
				_parapet(x0 - o, z0 - o, x1 + o, z1 + o, y1 + ch * 0.5, trim)
			if b["kind"] != "bridge" and not glassy and not has_apt:
				_ledges(x0, z0, x1, z1, y0, y1, trim, style, seed, base)
			# Ground-floor plinth band on the base tier.
			if _has_plinth(b, i):
				var plinth_color := col.darkened(0.3)
				var dzp := Apartments.door_zone(b.get("apt", {})) if b.get("apt", {}).has("core") else AABB()
				for section in _plinth_sections(b):
					if dzp.has_volume() and section.intersects(dzp):
						continue
					var p := section.position
					var e := section.end
					var p_start := colors.size()
					walls(p.x, p.z, e.x, e.z, p.y, e.y, plinth_color, KIND_TRIM, style, seed)
					_bake_quad_bottom_ao(p_start, 0.86)
					top(p.x, p.z, e.x, e.z, e.y, plinth_color.lightened(0.05), KIND_TRIM, style, seed)
				for aw in awning_runs(b):
					_awning(aw[0], aw[1], aw[2], aw[3], (aw[3] as Color).darkened(0.15))
		else:
			roof_top(x0, z0, x1, z1, y1, roof, seed, style)
			if pitched:
				_pitched_roof(b, t, y1, 0.15, col, trim, false)


static func _facade_seed(seed: float) -> float:
	return floorf(clampf(seed, 0.0, 0.999999) * 256.0) / 256.0


## Projecting courses and piers on the two main elevations. They are
## shallow enough to sit outside the window reveals and above the room
## openings. Their faces join the chunk's existing detailed building mesh.
func _frontage_courses(t: Array, style: int, seed: float, col: Color, trim: Color, unit: Dictionary) -> void:
	if style in [CityLayout.Style.WAREHOUSE, CityLayout.Style.GLASS, CityLayout.Style.DARK_GLASS]:
		return
	var base := float(t[4])
	var ground_room := bool(unit.get("ground", false))
	var bottom := maxf(base + 3.8, float(unit["y1"]) + 0.59) if ground_room else base + 3.8
	var top_y := minf(base + 2.0 * facade_storey(style, seed) - 0.18, float(t[5]) - 0.58)
	if top_y - bottom < 0.56:
		return
	var long_side := 0 if float(t[2]) - float(t[0]) >= float(t[3]) - float(t[1]) else 1
	var masonry := style != CityLayout.Style.MODERN
	var dressed := col.lerp(trim, 0.72 if masonry else 0.37).darkened(0.12)
	var projection := 0.13 if masonry else 0.076
	for side in [long_side, long_side + 2]:
		var face := _face(t, side)
		var span: float = face[3]
		if span < 10.0:
			continue
		var grid := facade_bays(style, span, seed)
		var rail := _fbox(face, 0.08, span - 0.08, -0.008, projection, top_y - 0.105, top_y + 0.075)
		_trim_box(rail, dressed)
		# Pilasters break the elevation into groups of two or three bays.
		var pitch := 2 + int(fposmod(seed * 29.3, 1.0) > 0.48)
		var step_bays := maxi(pitch, ceili(grid.z / 5.0))
		for bay in range(step_bays, int(grid.z), step_bays):
			var centre := grid.x + grid.y * bay
			var half_width := minf(grid.y * 0.115, 0.22)
			var pier := _fbox(face, centre - half_width, centre + half_width, -0.006, projection * 0.72, bottom, top_y - 0.085)
			_fin(pier, face[2], dressed.darkened(0.11))


## Physical 3D framing for non-enterable commercial shopfronts (matches
## building.gdshader's 6 m shopfront bay grid so windows sit recessed behind
## projecting piers, fascia cornice, stall-riser sill and doorway hood).
func _shopfront_frames(t: Array, style: int, seed: float, col: Color, trim: Color, unit: Dictionary) -> void:
	if bool(unit.get("ground", false)) or style == CityLayout.Style.WAREHOUSE or (unit.has("core") and not unit.get("ground", false)):
		return
	var q := floorf(fposmod(seed, 1.0) * 256.0) / 256.0
	if fposmod(q * 5.37 + 0.21, 1.0) >= 0.5:
		return
	var base := float(t[4])
	if float(t[5]) - base < 5.0:
		return
	var curtain := style in [CityLayout.Style.GLASS, CityLayout.Style.DARK_GLASS]
	var frame_col := col.darkened(0.55) if curtain else col.lerp(trim, 0.52).darkened(0.16)
	var metal_col := Color(0.11, 0.12, 0.13)
	var long_side := 0 if float(t[2]) - float(t[0]) >= float(t[3]) - float(t[1]) else 1
	for side in [long_side, long_side + 2]:
		var face := _face(t, side)
		var span: float = face[3]
		if span < 7.0:
			continue
		# Projecting fascia cornice cap & soffit above the 3.7..4.55 m shop signboard.
		_trim_box(_fbox(face, 0.06, span - 0.06, -0.01, 0.26, base + 4.46, base + 4.64), frame_col.lightened(0.06))
		_trim_box(_fbox(face, 0.06, span - 0.06, -0.01, 0.18, base + 3.60, base + 3.74), frame_col.darkened(0.08))
		# Stall-riser plinth sill along the base of the display windows.
		_trim_box(_fbox(face, 0.06, span - 0.06, -0.01, 0.14, base + 0.52, base + 0.64), frame_col)
		# Projecting bay piers (every 6 m, aligned to continuous perimeter u matching
		# building.gdshader and awning_runs) + central recessed-door canopy hoods.
		var origin: float = face[4]
		var bay0 := ceili(origin / 6.0)
		var bay1 := floori((origin + span) / 6.0)
		for bay in range(bay0, bay1 + 1):
			var px := clampf(float(bay) * 6.0 - origin, 0.18, span - 0.18)
			_trim_box(_fbox(face, px - 0.18, px + 0.18, -0.01, 0.22, base, base + 4.52), frame_col.darkened(0.06))
		for bay in range(bay0 - 1, bay1 + 1):
			var cx := float(bay) * 6.0 + 3.0 - origin
			if cx - 0.85 > 0.25 and cx + 0.85 < span - 0.25:
				# Projecting doorway canopy / transom hood over the central shop door.
				_trim_box(_fbox(face, cx - 0.72, cx + 0.72, -0.01, 0.34, base + 2.54, base + 2.68), metal_col)
				# Vertical display mullions flanking the doorway.
				for mx in [cx - 0.62, cx + 0.62]:
					_trim_box(_fbox(face, mx - 0.045, mx + 0.045, -0.005, 0.11, base + 0.62, base + 3.62), metal_col)


func _trim_box(b: AABB, c: Color) -> void:
	var p := b.position
	var e := b.end
	walls(p.x, p.z, e.x, e.z, p.y, e.y, c, KIND_TRIM, 0.0, 0.0)
	top(p.x, p.z, e.x, e.z, e.y, c.lightened(0.09), KIND_TRIM, 0.0, 0.0)
	bottom(p.x, p.z, e.x, e.z, p.y, c.darkened(0.18), KIND_TRIM, 0.0, 0.0)


static func facade_storey(style: int, seed: float) -> float:
	var bay: Vector2 = FACADE_BAYS[style]
	return bay.y * lerpf(0.94, 1.1, fposmod(_facade_seed(seed) * 13.71 + 0.43, 1.0))


## x = corner clearance, y = fitted pitch, z = number of whole bays.
static func facade_bays(style: int, width: float, seed: float) -> Vector3:
	var q := _facade_seed(seed)
	var bay: Vector2 = FACADE_BAYS[style]
	var glazed := style in [CityLayout.Style.GLASS, CityLayout.Style.DARK_GLASS]
	# The shader reads width in quarter metres. Fit the same count in
	# those units, then convert the joints back to mesh-space metres.
	var packed_width := maxf(floorf(width * 4.0) * 0.25, 0.25)
	var stretch := width / packed_width
	var corner := minf(packed_width * 0.16, 0.36 if glazed else 0.85)
	var span := packed_width - 2.0 * corner
	var h1 := fposmod(q * 7.13 + 0.17, 1.0)
	var desired := bay.x * (lerpf(0.9, 2.1, h1) if glazed else lerpf(0.82, 1.32, h1))
	if style == CityLayout.Style.BRICK and fposmod(q * 41.93 + 0.29, 1.0) < 0.3:
		desired *= 1.45
	var count := maxi(1, floori(span / desired + 0.5))
	return Vector3(corner * stretch, span * stretch / count, float(count))


static func _window_band(y0: float, y1: float, base: float, style: int, seed: float) -> Vector2:
	var storey := facade_storey(style, seed)
	var low := y0
	var high := y1
	# A tier that starts or ends partway through a floor gets an opaque
	# base or cornice belt where a pane would otherwise be cut in half.
	if y0 > base + 0.1 and fposmod(y0 - base, storey) > storey * 0.12:
		low = minf(y1, base + ceilf((y0 - base) / storey) * storey)
	var last := base + floorf((y1 - base) / storey) * storey
	if y1 - last < storey * 0.94:
		high = maxf(low, last)
	return Vector2(low, high)


func _facade_tier(t: Array, col: Color, kind: float, style: float, seed: float, base: float, opening: Dictionary) -> void:
	var span := _window_band(t[4], t[5], base, int(style) % 20, seed)
	var solid_style := fposmod(style, 20.0) + 40.0
	if span.x > float(t[4]) + 0.001:
		walls(t[0], t[1], t[2], t[3], t[4], span.x, col, kind, solid_style, seed, float(t[4]) - base, opening)
	if span.y > span.x + 0.001:
		walls(t[0], t[1], t[2], t[3], span.x, span.y, col, kind, style, seed, span.x - base, opening)
	if float(t[5]) > span.y + 0.001:
		walls(t[0], t[1], t[2], t[3], span.y, t[5], col, kind, solid_style, seed, span.y - base, opening)


func _street_front_proxy(t: Array, opening: Dictionary, col: Color, seed: float) -> void:
	var face := _face(t, int(opening["face"]))
	var left := float(opening["oa0"]) + 0.07
	var right := float(opening["oa1"]) - 0.07
	var lo := float(opening["oy0"]) + 0.025
	var hi := float(opening["oy1"]) - 0.045
	var u := right - left
	var h := hi - lo
	if fronts == null:
		fronts = BuildingMesher.new()
	fronts.xf = xf
	fronts._xf_on = _xf_on
	fronts.quad(_fpt(face, left, -0.035, hi), _fpt(face, right, -0.035, hi),
		_fpt(face, right, -0.035, lo), _fpt(face, left, -0.035, lo), face[2],
		Vector2(0.0, h), Vector2(u, h), Vector2(u, 0.0), Vector2.ZERO, col, KIND_GLASS, 30.5, seed)



## Architectural features (features()) as their own mesh: CityWorld draws it
## over a shorter range than the detailed LOD, since it is small detail.
## Fins only need their two sides and face (6 triangles, not 12).
func add_features(b: Dictionary) -> void:
	_begin(b)
	_add_features(b)
	_end()


func _add_features(b: Dictionary) -> void:
	var f := features(b)
	for d in f["draw"]:
		var bx: AABB = d[0]
		if d.size() > 2 and d[2] is String:
			continue  # skyline pieces: drawn with the building (add_skyline)
		if d.size() > 2 and d[2] is Vector3:
			_fin(bx, d[2], d[1])
		elif d.size() > 2 and d[2] is float:
			solid(bx.position.x, bx.position.z, bx.end.x, bx.end.z, bx.position.y, bx.end.y, d[1], KIND_TRIM, float(d[2]))
		else:
			solid(bx.position.x, bx.position.z, bx.end.x, bx.end.z, bx.position.y, bx.end.y, d[1])
	for bm in f["beams"]:
		beam(bm[0], bm[1], bm[2], bm[3], bm[4])


## Feature pieces that shape the skyline (glass crowns): part of the building
## mesh at every LOD, not the short-range feature mesh.
func add_skyline(b: Dictionary) -> void:
	if b["kind"] != "normal":
		return
	_begin(b)
	for d in features(b)["draw"]:
		if d.size() > 2 and d[2] is String:
			var bx: AABB = d[0]
			if d.size() > 3 and d[3] == "roof":
				# Crown deck: the roof you land on gets the roof finish.
				walls(bx.position.x, bx.position.z, bx.end.x, bx.end.z, bx.position.y, bx.end.y, d[1], KIND_TRIM, 0, 0)
				roof_top(bx.position.x, bx.position.z, bx.end.x, bx.end.z, bx.end.y, d[1], fmod(float(b["seed"]) * 3.7, 1.0))
				continue
			solid(bx.position.x, bx.position.z, bx.end.x, bx.end.z, bx.position.y, bx.end.y, d[1])
	_end()


## A thin vertical fin standing out of a wall along `out`: face + two sides.
func _fin(bx: AABB, out: Vector3, col: Color) -> void:
	var y0 := bx.position.y
	var y1 := bx.end.y
	var lo := bx.position
	var hi := bx.end
	var c := bx.get_center()
	var side := Vector3(out.z, 0, -out.x).abs()  # along the wall
	var hw := (side * bx.size).length() * 0.5
	var depth := (out.abs() * bx.size).length()
	var base := c - out * depth * 0.5  # on the wall plane
	var tip := c + out * depth * 0.5
	var s := Vector3(out.z, 0, -out.x)  # wall tangent (right of `out`)
	var a := tip - s * hw
	var e := tip + s * hw
	_vquad(a, e, y0, y1, out, col)
	_vquad(e, base + s * hw, y0, y1, s, col.darkened(0.12))
	_vquad(base - s * hw, a, y0, y1, -s, col.darkened(0.12))


## Vertical quad from a to b (seen with `n` toward the viewer), y0..y1.
func _vquad(a: Vector3, b: Vector3, y0: float, y1: float, n: Vector3, col: Color) -> void:
	var p := [Vector3(a.x, y1, a.z), Vector3(b.x, y1, b.z), Vector3(b.x, y0, b.z), Vector3(a.x, y0, a.z)]
	if (p[1] - p[0]).cross(p[2] - p[0]).dot(n) > 0.0:
		p.reverse()
	quad(p[0], p[1], p[2], p[3], n, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, col, KIND_TRIM, 0, 0)


## Cornice: how far the roof slab overhangs the walls, and its depth (it
## straddles the tier top, so the roof surface is half of it above t[5]).
static func cornice_out(b: Dictionary) -> float:
	return 0.25 if _glassy(b) else 0.3


static func cornice_h(b: Dictionary) -> float:
	return 0.6 if _glassy(b) else 1.0


## Where a building stands: its block's terrace (0 on flat ground). Tiers,
## roofs and features are absolute; facade bands (shopfronts, ledges, plinth,
## awnings) are measured from here.
static func base_of(b: Dictionary) -> float:
	return float(b.get("base", 0.0))


## The stone base a building stands on down a slope: from its lowest street
## corner (b["foot"]) up to its lot level, a little proud of the walls.
## Empty when the lot is level.
static func base_course(b: Dictionary) -> AABB:
	var foot: float = b.get("foot", base_of(b))
	var base := base_of(b)
	if base - foot < 0.05 or b["kind"] not in ["normal", "landmark", "frame"]:
		return AABB()
	var t: Array = b["tiers"][0]
	var storefront := bool(b.get("apt", {}).get("ground", false))
	var o := 0.025 if storefront else PLINTH_OUT + 0.05
	var cap := base if storefront else base + CityTerrain.KERB
	return _aabb(t[0] - o, t[1] - o, t[2] + o, t[3] + o, foot - 0.3, cap)


## True if tier i sticks out past the tier below it (a cantilever): its
## underside shows.
static func _overhangs(tiers: Array, i: int) -> bool:
	if i == 0:
		return false
	var t: Array = tiers[i]
	var p: Array = tiers[i - 1]
	return t[0] < p[0] - 0.01 or t[1] < p[1] - 0.01 or t[2] > p[2] + 0.01 or t[3] > p[3] + 0.01


static func _on_ground(b: Dictionary, t: Array) -> bool:
	return absf(float(t[4]) - base_of(b)) < 0.01


static func _glassy(b: Dictionary) -> bool:
	return int(b["style"]) == CityLayout.Style.GLASS or int(b["style"]) == CityLayout.Style.DARK_GLASS


static func _parapeted(b: Dictionary) -> bool:
	return b["kind"] in ["normal", "landmark", "spire"]


static func _has_plinth(b: Dictionary, tier: int) -> bool:
	# (City Empire: no plinth band across a ground-floor shop's doorway.)
	if tier == 0 and bool(b.get("apt", {}).get("ground", false)):
		return false
	return tier == 0 and _on_ground(b, b["tiers"][0]) and not _glassy(b) and b["kind"] != "bridge"


static func _plinth_sections(b: Dictionary) -> Array[AABB]:
	var tier: Array = b["tiers"][0]
	var base := base_of(b)
	var sections: Array[AABB] = []
	var clear_entrances := int(b["style"]) != CityLayout.Style.WAREHOUSE and not ground_shops(b) and not residential_tower(b)
	for side in 4:
		var face := _face(tier, side)
		var length: float = face[3]
		var corner := PLINTH_OUT if side % 2 == 0 else 0.0
		if clear_entrances and length > 7.25:
			# Leave the face-centred doorway (building.gdshader) visible
			# all the way to its threshold.
			var middle := length * 0.5
			var half_gap := 0.91
			sections.append(_fbox(face, -corner, middle - half_gap, 0.0, PLINTH_OUT, base, base + PLINTH_H))
			sections.append(_fbox(face, middle + half_gap, length + corner, 0.0, PLINTH_OUT, base, base + PLINTH_H))
		else:
			sections.append(_fbox(face, -corner, length + corner, 0.0, PLINTH_OUT, base, base + PLINTH_H))
	return sections

## Height of the walkable roof of the top tier as drawn in the detailed LOD
## (props stand on it, collision matches it).
static func roof_y(b: Dictionary) -> float:
	var top: float = b["tiers"][-1][5]
	if _parapeted(b) or b["kind"] == "bridge":
		return top + cornice_h(b) * 0.5 + crown_h(b)
	return top


## Glass crowns: on some glass towers over 100 m the curtain wall carries on
## 4–7 m past the roof, with a deck across its top – the walkable roof is up
## there (an open-topped screen made every such roof a pit you couldn't run
## or swing out of). 0 = no crown. Own random stream (cached on b).
static func crown_h(b: Dictionary) -> float:
	if b.has("_crown"):
		return b["_crown"]
	var h := 0.0
	if b["kind"] == "normal" and _glassy(b) and float(b["tiers"][-1][5]) > 100.0 and not b.has("shape"):
		var r := RandomNumberGenerator.new()
		r.seed = int(float(b["seed"]) * 6151.0 * 1000.0) ^ 0xc20
		if r.randf() < 0.7:
			h = r.randf_range(4.0, 7.0)
	b["_crown"] = h
	return h


## The solid boxes of a building exactly as the detailed LOD draws it:
## walls, the cornice/roof slab with its overhang, the parapet ring, the
## ground-floor plinth and shop awnings; construction frames with their
## columns, hoarding and edge barrier. Collision is built from this, so what
## you see is what you stand on and bump into.
static func collision_boxes(b: Dictionary) -> Array[AABB]:
	var out: Array[AABB] = []
	var kind: String = b["kind"]
	var tiers: Array = b["tiers"]
	match kind:
		"invisible":
			return out  # stand-ins for landmark models, which collide with their own mesh
		"structure", "sign", "plain":
			for t in tiers:
				out.append(_aabb(t[0], t[1], t[2], t[3], t[4], t[5]))
			if kind == "sign":
				_sign_boxes(b, out)
			return out
		"frame":
			if base_course(b).has_volume():
				out.append(base_course(b))
			for t in tiers:
				out.append(_aabb(t[0], t[1], t[2], t[3], t[4], t[5]))
			var t0: Array = tiers[0]
			var ytop: float = tiers[-1][5]
			var base: float = b.get("base", 0.0)
			var nx := maxi(2, int((t0[2] - t0[0]) / 8.0) + 1)
			var nz := maxi(2, int((t0[3] - t0[1]) / 8.0) + 1)
			for i in nx:
				for j in nz:
					if i != 0 and i != nx - 1 and j != 0 and j != nz - 1:
						continue
					var x: float = lerpf(t0[0] + 0.5, t0[2] - 0.5, i / float(nx - 1))
					var z: float = lerpf(t0[1] + 0.5, t0[3] - 0.5, j / float(nz - 1))
					out.append(_aabb(x - 0.3, z - 0.3, x + 0.3, z + 0.3, base, ytop + 3.0))
			_ring(out, t0[0] - 1.5, t0[1] - 1.5, t0[2] + 1.5, t0[3] + 1.5, base, base + 2.6, 0.12)
			_ring(out, t0[0] - 0.2, t0[1] - 0.2, t0[2] + 0.2, t0[3] + 0.2, ytop + 0.1, ytop + 1.2, 0.12)
			return out
	var o := cornice_out(b)
	var ch := cornice_h(b)
	var bc := base_course(b)
	if bc.has_volume():
		out.append(bc)
	var apt: Dictionary = b.get("apt", {})
	if shaped(b):
		# (the walls themselves collide as convex prisms: collision_hulls)
		out.append_array(features(b)["col"])
		return out
	for i in tiers.size():
		var t: Array = tiers[i]
		var y1: float = t[5]
		if not apt.is_empty() and int(apt["t"]) == i:
			out.append_array(Apartments.split_tier(apt, _aabb(t[0], t[1], t[2], t[3], t[4], y1 - ch * 0.5)))
		else:
			out.append(_aabb(t[0], t[1], t[2], t[3], t[4], y1 - ch * 0.5))
		out.append(_aabb(t[0] - o, t[1] - o, t[2] + o, t[3] + o, y1 - ch * 0.5, y1 + ch * 0.5))
		if kind != "bridge" and not _has_pitched_roof(b):
			_ring(out, t[0] - o, t[1] - o, t[2] + o, t[3] + o, y1 + ch * 0.5, y1 + ch * 0.5 + PARAPET, PARAPET_T)
		if _has_plinth(b, i):
			out.append_array(_plinth_sections(b))
	for aw in awning_runs(b):
		var a: Vector3 = aw[0]
		var e: Vector3 = aw[1]
		var far: Vector3 = e + (aw[2] as Vector3)
		var ay: float = a.y  # awning_runs gives absolute points
		var lo := Vector3(minf(a.x, far.x), ay - 0.38, minf(a.z, far.z))
		var hi := Vector3(maxf(a.x, far.x), ay + 0.18, maxf(a.z, far.z))
		out.append(AABB(lo, hi - lo))
	out.append_array(features(b)["col"])
	# A home's tower core (lobby on the ground floor, the lift shaft up to
	# the home): hollowed out of every box it passes through.
	if not apt.is_empty() and apt.has("core"):
		for cut in Apartments.core_cuts(apt):
			var cut_out: Array[AABB] = []
			for bx in out:
				cut_out.append_array(Apartments.subtract(bx, cut))
			out = cut_out
	return out


## Feature boxes clear of a home's window (balconies, fire escapes, fins and
## ledges never block the opening or the view out).
static func _clear_of_apt(b: Dictionary, out: Dictionary) -> Dictionary:
	var apt: Dictionary = b.get("apt", {})
	if apt.is_empty():
		return out
	# Glass all round: nothing stuck on any face of the home's storey.
	var t: Array = (b["tiers"] as Array)[int(apt["t"])]
	var keep := AABB(Vector3(float(t[0]) - 4.0, float(apt["y0"]) - 3.0, float(t[1]) - 4.0),
		Vector3(float(t[2]) - float(t[0]) + 8.0, float(apt["y1"]) - float(apt["y0"]) + 4.0, float(t[3]) - float(t[1]) + 8.0))
	var res := {"draw": [], "col": [], "col_human": [], "beams": []}
	var dz := Apartments.door_zone(apt)
	for d in out["draw"]:
		if dz.has_volume() and (d[0] as AABB).intersects(dz):
			continue
		if not (d[0] as AABB).intersects(keep):
			res["draw"].append(d)
	# (Nothing stands in, over or invisibly across the street door either:
	# 2026-11-27, beams and features' collision were kept there.)
	for c in out["col"]:
		if not (c as AABB).intersects(keep) and not (dz.has_volume() and (c as AABB).intersects(dz)):
			res["col"].append(c)
	for c in out.get("col_human", []):
		if not (c as AABB).intersects(keep) and not (dz.has_volume() and (c as AABB).intersects(dz)):
			res["col_human"].append(c)
	for bm in out["beams"]:
		var bb := AABB(bm[0], Vector3.ZERO).expand(bm[1]).grow(0.3)
		if not bb.intersects(keep) and not (dz.has_volume() and bb.intersects(dz)):
			res["beams"].append(bm)
	for k in out:
		if not res.has(k):
			res[k] = out[k]
	return res


# ------------------------------------------------------------ features
## A wall face of a tier in the order walls() draws them (k = 0 +z, 1 +x,
## 2 −z, 3 −x): [origin at the left end, along, outward, length, u at origin]
## (u = the shader's metres round the building, so features can line up with
## its window columns and shop bays).
static func _face(t: Array, k: int) -> Array:
	var w: float = t[2] - t[0]
	var d: float = t[3] - t[1]
	match k:
		0: return [Vector3(t[0], 0, t[3]), Vector3.RIGHT, Vector3.BACK, w, 0.0]
		1: return [Vector3(t[2], 0, t[3]), Vector3.FORWARD, Vector3.RIGHT, d, w]
		2: return [Vector3(t[2], 0, t[1]), Vector3.LEFT, Vector3.FORWARD, w, w + d]
	return [Vector3(t[0], 0, t[1]), Vector3.BACK, Vector3.LEFT, d, w * 2.0 + d]


## World box from face-local ranges: along a0..a1, out o0..o1, height y0..y1.
static func _fbox(f: Array, a0: float, a1: float, o0: float, o1: float, y0: float, y1: float) -> AABB:
	var org: Vector3 = f[0]
	var p: Vector3 = org + (f[1] as Vector3) * a0 + (f[2] as Vector3) * o0
	var q: Vector3 = org + (f[1] as Vector3) * a1 + (f[2] as Vector3) * o1
	var lo := Vector3(minf(p.x, q.x), y0, minf(p.z, q.z))
	var hi := Vector3(maxf(p.x, q.x), y1, maxf(p.z, q.z))
	return AABB(lo, hi - lo)


static func _fpt(f: Array, a: float, o: float, y: float) -> Vector3:
	return (f[0] as Vector3) + (f[1] as Vector3) * a + (f[2] as Vector3) * o + Vector3(0, y, 0)


## Architectural features of a building, decided from its seed (so the mesher
## and the collision agree without storing anything): fire escapes, entrance
## portals and canopies, glass fins, chimneys and crowns.
##   draw: [[AABB, Color]] solid boxes   beams: [[a, b, w, h, Color]]
##   col:  [AABB] what you stand on / bump into (covers draw and beams)
static func features(b: Dictionary) -> Dictionary:
	return _clear_of_apt(b, _features(b))


static func _features(b: Dictionary) -> Dictionary:
	# col: collides for everyone; col_human: solid for people only
	# (CityWorld.HUMAN_LAYER) – detail added after the courses were recorded,
	# so bots and recorded flights don't depend on it.
	var out := {"draw": [], "beams": [], "col": [], "col_human": []}
	if not _parapeted(b) or b["kind"] != "normal" or b.has("shape"):
		return out  # (shaped plans: the form is the feature; nothing hangs off a cut corner)
	var rng := RandomNumberGenerator.new()
	rng.seed = int(float(b["seed"]) * 7919.0 * 1000.0) ^ 0x5f3
	var style := int(b["style"])
	var t0: Array = b["tiers"][0]
	var col: Color = b["color"]
	var trim := trim_color(b)
	var single := (b["tiers"] as Array).size() == 1
	var base := base_of(b)
	var h0: float = float(t0[5]) - base  # storeys above the terrace
	# Fire escapes: brick flats and warehouses, 2nd floor to the top floor.
	if style in [CityLayout.Style.BRICK, CityLayout.Style.WAREHOUSE] and _on_ground(b, t0) \
			and h0 > 13.0 and h0 < 75.0 and rng.randf() < 0.7:
		var n := 1 + int(rng.randf() < 0.35)
		var iron: Color = IRON[rng.randi() % IRON.size()]
		var first := rng.randi() % 4
		for i in n:
			var k := (first + i * 2) % 4
			_fire_escape(out, _face(t0, k), style, float(b["seed"]), h0, iron, rng, base)
	# Balconies on blocks of flats: stacks in front of every other window
	# bay up the longest face (and its opposite if long), slab + railing,
	# from the first floor over the shops to below the cornice.
	var flats := style in [CityLayout.Style.MODERN, CityLayout.Style.SANDSTONE] \
		or style == CityLayout.Style.BRICK and h0 >= 75.0
	var brng := RandomNumberGenerator.new()
	brng.seed = int(float(b["seed"]) * 4099.0 * 1000.0) ^ 0xba1c
	if flats and _on_ground(b, t0) and h0 > 14.0 and h0 < 120.0 and brng.randf() < 0.55:
		_balconies(out, b, t0, style, h0, base, brng)
	# Entrances: a stone portal on masonry, a steel canopy on modern/glass.
	if _on_ground(b, t0) and h0 > 24.0 and style != CityLayout.Style.WAREHOUSE:
		var k := 0
		var best := 0.0
		for kk in 4:
			var L: float = _face(t0, kk)[3]
			if L > best + 0.5:
				best = L
				k = kk
		if best > 18.0:
			var part := {"draw": [], "beams": [], "col": []}
			_portal(part, _face(t0, k), style, col, trim, rng)
			_raise_into(out, part, base)
	# Fins up the glass towers (a vertical rhythm the shader alone can't give).
	if _glassy(b) and rng.randf() < 0.6:
		var fin_col := trim.darkened(rng.randf_range(0.0, 0.5))
		for t in b["tiers"]:
			if float(t[5]) - float(t[4]) < 24.0:
				continue
			var y0: float = maxf(float(t[4]), base + 4.6)
			var y1: float = float(t[5]) - cornice_h(b) * 0.5
			for k in 4:
				var f := _face(t, k)
				var grid := facade_bays(style, float(f[3]), float(b["seed"]))
				for bay in range(1, int(grid.z), 3):
					var a := grid.x + float(bay) * grid.y
					var half_width := grid.y * 0.019
					out["draw"].append([_fbox(f, a - half_width, a + half_width, 0.0, FIN_OUT, y0, y1), fin_col, f[2]])
			out["col"].append(_aabb(t[0] - FIN_OUT, t[1] - FIN_OUT, t[2] + FIN_OUT, t[3] + FIN_OUT, y0, y1))
	var tt: Array = b["tiers"][-1]
	var ry := roof_y(b) - crown_h(b)  # (the tier's own roof)
	var o := cornice_out(b)
	# Chimney stacks near the corners of brick roofs (skip pitched roofs which
	# build their own slope-piercing chimney stacks).
	if style in [CityLayout.Style.BRICK, CityLayout.Style.SANDSTONE] and float(tt[5]) < 60.0 and not _has_pitched_roof(b):
		var stack := col.darkened(0.25)
		for c in 4:
			if rng.randf() > 0.45:
				continue
			var f := _face(tt, c)
			var a := 1.2 + rng.randf_range(0.0, 0.4)
			var hgt := rng.randf_range(1.6, 2.8)
			var bx := _fbox(f, a - 0.45, a + 0.45, -1.4, -0.6, ry, ry + hgt)
			out["draw"].append([bx, stack])
			var cap := bx.grow(0.08)
			cap.position.y = ry + hgt
			cap.size.y = 0.18
			out["draw"].append([cap, trim])
			out["col"].append(AABB(cap.position - Vector3(0, hgt, 0), Vector3(cap.size.x, hgt + 0.18, cap.size.z)))
	# Glass crowns: the curtain wall carries on past the roof as a screen with
	# a light coping band, so each tower ends in its own cap (and the plant
	# behind it is hidden).
	if crown_h(b) > 0.0:
		var ch2 := crown_h(b)
		var scr := trim.darkened(rng.randf_range(0.25, 0.55))
		var x0: float = float(tt[0]) - o
		var z0: float = float(tt[1]) - o
		var x1: float = float(tt[2]) + o
		var z1: float = float(tt[3]) + o
		var rings: Array[AABB] = []
		_ring(rings, x0, z0, x1, z1, ry, ry + ch2, 0.3)
		for r in rings:
			out["draw"].append([r, scr, "far"])
			out["col"].append(r)
		# The deck across the top: the roof you land on.
		var deck := _aabb(x0 + 0.3, z0 + 0.3, x1 - 0.3, z1 - 0.3, ry + ch2 - 0.3, ry + ch2)
		out["draw"].append([deck, ROOF_COLORS[int(float(b["seed"]) * 997.0) % 4], "far", "roof"])
		out["col"].append(deck)
		var caps: Array[AABB] = []
		_ring(caps, x0 - 0.05, z0 - 0.05, x1 + 0.05, z1 + 0.05, ry + ch2, ry + ch2 + PARAPET, 0.4)
		for r in caps:
			out["draw"].append([r, trim.lightened(0.25), "far"])
			out["col"].append(r)
	# Crowns: tall corner piers and low mid-edge finials over the parapet of
	# deco/stone towers.
	if style in [CityLayout.Style.DECO, CityLayout.Style.STONE] and float(tt[5]) > 70.0 \
			and float(tt[2]) - float(tt[0]) > 14.0 and float(tt[3]) - float(tt[1]) > 14.0:
		var ph := rng.randf_range(3.5, 6.0)
		var pc := trim.lightened(0.08)
		for k in 4:
			var f := _face(tt, k)
			var L: float = f[3]
			for a in [-o + 0.0, L * 0.5 - 0.6]:
				var w := 1.6 if a < 0.0 else 1.2
				# Mid-edge finials stay low (≤ 1.1 m): they stood where you land
				# and blocked the roof; the mantle carries you over this height.
				var bx := _fbox(f, a, a + w, -w + o, o, ry, ry + (ph if a < 0.0 else 1.1))
				out["draw"].append([bx, pc])
				out["col"].append(bx)
	_roof_crowns(out, b, tt, ry, style, trim)
	# Facade depth follows the architectural family: paired slender bronze
	# blades on office towers; stone piers on tall masonry. Shared collision
	# and opening filtering keep apartments and climbing geometry aligned.
	if h0 > 85.0 and style in [CityLayout.Style.STONE, CityLayout.Style.BRICK, CityLayout.Style.SANDSTONE, CityLayout.Style.DECO]:
		for tier: Array in b["tiers"]:
			for k in 4:
				var face := _face(tier, k)
				var grid := facade_bays(style, float(face[3]), float(b["seed"]))
				for i in range(2, int(grid.z), 3):
					var a := grid.x + grid.y * i
					var width := minf(0.25, grid.y * 0.09)
					var rib := _fbox(face, a - width, a + width, -0.08, 0.22,
						float(tier[4]) + 1.2, float(tier[5]) - 0.8)
					out["draw"].append([rib, trim])
					out["col_human"].append(rib)
	# Vertical rainwater downpipes & cornice hoppers on selected masonry corners.
	if style in [CityLayout.Style.BRICK, CityLayout.Style.SANDSTONE, CityLayout.Style.STONE] \
			and _on_ground(b, t0) and h0 >= 8.0 and h0 < 55.0:
		var drng := RandomNumberGenerator.new()
		drng.seed = int(float(b["seed"]) * 5233.0 * 1000.0) ^ 0x91e5
		if drng.randf() < 0.65:
			_downpipes(out, b, t0, base, h0, drng)
	return out


## Roof tops with character (own random stream, so nothing else moves):
## supertall towers (> 150 m – no tokens, spawns or jobs up there) get a
## spire, a helipad or a louvred plant crown with a mast, drawn at every LOD
## for the skyline; mid-rise masonry and modern blocks may get a roof garden
## (low planters inside the parapet, trees, a pergola) – all kept to the
## edges so the middle of the roof stays clear to land on.
static func _roof_crowns(out: Dictionary, b: Dictionary, tt: Array, ry: float, style: int, trim: Color) -> void:
	if crown_h(b) > 0.0 or (b.has("apt") and not b.has("street_use")):
		return
	var crng := RandomNumberGenerator.new()
	crng.seed = int(float(b["seed"]) * 2753.0 * 1000.0) ^ 0xc70
	var x0: float = tt[0]
	var z0: float = tt[1]
	var x1: float = tt[2]
	var z1: float = tt[3]
	var w := x1 - x0
	var d := z1 - z0
	var cx := (x0 + x1) * 0.5
	var cz := (z0 + z1) * 0.5
	var hgt: float = float(tt[5]) - base_of(b)
	var red := Color(0.95, 0.15, 0.12)
	if hgt > 150.0 and w > 18.0 and d > 18.0:
		match crng.randi() % 3:
			0:
				# Spire: a plinth, a shaft and a needle with an aviation light.
				var pb := _aabb(cx - 2.2, cz - 2.2, cx + 2.2, cz + 2.2, ry, ry + 5.0)
				var sh := _aabb(cx - 1.0, cz - 1.0, cx + 1.0, cz + 1.0, ry + 5.0, ry + 17.0)
				var nd := _aabb(cx - 0.35, cz - 0.35, cx + 0.35, cz + 0.35, ry + 17.0, ry + 17.0 + crng.randf_range(16.0, 30.0))
				for bx in [pb, sh, nd]:
					out["draw"].append([bx, trim.lightened(0.15), "far"])
				out["col"].append(pb)
				out["col"].append(sh)
				out["draw"].append([AABB(Vector3(cx - 0.45, nd.end.y, cz - 0.45), Vector3(0.9, 0.7, 0.9)), red, "far"])
			1:
				# Helipad: a raised deck with a square marking and an H.
				var hw := minf(minf(w, d) * 0.32, 8.5)
				var pad := _aabb(cx - hw, cz - hw, cx + hw, cz + hw, ry, ry + 0.6)
				out["draw"].append([pad, Color(0.22, 0.23, 0.25), "far", "roof"])
				out["col"].append(pad)
				var mk: Array[AABB] = []
				_ring(mk, cx - hw * 0.8, cz - hw * 0.8, cx + hw * 0.8, cz + hw * 0.8, ry + 0.6, ry + 0.63, 0.35)
				for r in mk:
					out["draw"].append([r, Color(0.95, 0.8, 0.15)])
				var hs := hw * 0.42
				out["draw"].append([_aabb(cx - hs, cz - hs, cx - hs + 0.6, cz + hs, ry + 0.6, ry + 0.63), Color.WHITE])
				out["draw"].append([_aabb(cx + hs - 0.6, cz - hs, cx + hs, cz + hs, ry + 0.6, ry + 0.63), Color.WHITE])
				out["draw"].append([_aabb(cx - hs, cz - 0.3, cx + hs, cz + 0.3, ry + 0.6, ry + 0.63), Color.WHITE])
				for p in [Vector2(cx - hw, cz - hw), Vector2(cx + hw, cz - hw), Vector2(cx + hw, cz + hw), Vector2(cx - hw, cz + hw)]:
					out["draw"].append([_aabb(p.x - 0.2, p.y - 0.2, p.x + 0.2, p.y + 0.2, ry + 0.6, ry + 0.9), Color(0.4, 1.0, 0.5)])
			_:
				# Plant crown: a louvred box set back from the edges, a mast.
				var ix := w * 0.24
				var iz := d * 0.24
				var bx := _aabb(x0 + ix, z0 + iz, x1 - ix, z1 - iz, ry, ry + 6.0)
				out["draw"].append([bx, trim.darkened(0.45), "far"])
				out["col"].append(bx)
				for k in 4:
					var y := ry + 1.0 + k * 1.3
					var lv := _aabb(x0 + ix - 0.08, z0 + iz - 0.08, x1 - ix + 0.08, z1 - iz + 0.08, y, y + 0.25)
					out["draw"].append([lv, trim.lightened(0.1), "far"])
				var mx := x1 - ix - 1.2
				var mz := z1 - iz - 1.2
				var mast := _aabb(mx - 0.3, mz - 0.3, mx + 0.3, mz + 0.3, ry + 6.0, ry + 6.0 + crng.randf_range(12.0, 22.0))
				out["draw"].append([mast, Color(0.75, 0.75, 0.77), "far"])
				out["draw"].append([AABB(Vector3(mx - 0.4, mast.end.y, mz - 0.4), Vector3(0.8, 0.6, 0.8)), red, "far"])
		return
	if hgt > 40.0 and hgt <= 150.0 and w > 16.0 and d > 16.0 and style in [CityLayout.Style.BRICK,
			CityLayout.Style.MODERN, CityLayout.Style.SANDSTONE, CityLayout.Style.STONE] and crng.randf() < 0.3:
		# Roof garden along two opposite edges, inside the parapet.
		var soil := Color(0.36, 0.27, 0.2)
		var leaf := [Color(0.22, 0.42, 0.2), Color(0.3, 0.5, 0.24), Color(0.5, 0.6, 0.25)]
		var along_x := w >= d
		for e: float in [0.0, 1.0]:
			var pl: AABB
			if along_x:
				var zz := z0 + 0.45 if e == 0.0 else z1 - 1.45
				pl = _aabb(x0 + 1.5, zz, x1 - 1.5, zz + 1.0, ry, ry + 0.34)
			else:
				var xx := x0 + 0.45 if e == 0.0 else x1 - 1.45
				pl = _aabb(xx, z0 + 1.5, xx + 1.0, z1 - 1.5, ry, ry + 0.34)
			out["draw"].append([pl, trim])
			out["col"].append(pl)
			var hedge := AABB(Vector3(pl.position.x + 0.08, ry + 0.34, pl.position.z + 0.08),
				Vector3(maxf(0.1, pl.size.x - 0.16), 0.3, maxf(0.1, pl.size.z - 0.16)))
			out["draw"].append([hedge, leaf[crng.randi() % 3]])
			# A few small trees along it.
			var n := 2 + crng.randi() % 3
			for i in n:
				var t := (i + 0.5) / n
				var p := Vector3(lerpf(pl.position.x, pl.end.x, t), ry, lerpf(pl.position.z, pl.end.z, t))
				out["draw"].append([AABB(p + Vector3(-0.1, 0.34, -0.1), Vector3(0.2, 1.4, 0.2)), Color(0.35, 0.25, 0.18)])
				var cs := crng.randf_range(1.1, 1.7)
				out["draw"].append([AABB(p + Vector3(-cs * 0.5, 1.5, -cs * 0.5), Vector3(cs, cs * 0.9, cs)), leaf[crng.randi() % 3]])
		# Pergola in a corner of the other edge.
		var px := x0 + 1.0 if crng.randf() < 0.5 else x1 - 5.0
		var pz := z0 + 1.0 if not along_x else (z0 + d * 0.5 - 2.0)
		if along_x:
			px = x0 + 1.0 if crng.randf() < 0.5 else x1 - 5.0
		var wood := Color(0.48, 0.34, 0.22)
		for q in [Vector2(px, pz), Vector2(px + 4.0, pz), Vector2(px, pz + 4.0), Vector2(px + 4.0, pz + 4.0)]:
			out["draw"].append([_aabb(q.x, q.y, q.x + 0.18, q.y + 0.18, ry, ry + 2.5), wood])
		for i in 6:
			var sx := px + i * 0.8
			out["draw"].append([_aabb(sx, pz - 0.2, sx + 0.12, pz + 4.4, ry + 2.5, ry + 2.65), wood])


## Appends `part`'s pieces to `out`, raised by dy (pieces built from 0).
static func _raise_into(out: Dictionary, part: Dictionary, dy: float) -> void:
	var up := Vector3(0, dy, 0)
	for d in part["draw"]:
		var bx: AABB = d[0]
		var nd: Array = d.duplicate()
		nd[0] = AABB(bx.position + up, bx.size)
		out["draw"].append(nd)
	for bm in part["beams"]:
		out["beams"].append([bm[0] + up, bm[1] + up, bm[2], bm[3], bm[4]])
	for bx: AABB in part["col"]:
		out["col"].append(AABB(bx.position + up, bx.size))


static func _balconies(out: Dictionary, b: Dictionary, t0: Array, style: int, h0: float, base: float,
		rng: RandomNumberGenerator) -> void:
	var storey := facade_storey(style, float(b["seed"]))
	var depth := 1.25 if style == CityLayout.Style.MODERN else 1.05
	var slab_c := Color(0.68, 0.67, 0.64) if style != CityLayout.Style.BRICK else Color(0.6, 0.58, 0.55)
	var modern := style == CityLayout.Style.MODERN
	var rail_c := Color(0.24, 0.27, 0.30) if modern else Color(0.13, 0.14, 0.15)
	var glass_c := Color(0.12, 0.18, 0.22)
	var first_floor := ceili(5.0 / storey)
	var top := h0 - cornice_h(b) - 1.4
	var best := 0
	for k in 4:
		if float(_face(t0, k)[3]) > float(_face(t0, best)[3]):
			best = k
	var faces: Array = [best]
	if float(_face(t0, (best + 2) % 4)[3]) > 24.0 and rng.randf() < 0.6:
		faces.append((best + 2) % 4)
	var phase := rng.randi() % 2
	for k in faces:
		var f := _face(t0, k)
		var grid := facade_bays(style, float(f[3]), float(b["seed"]))
		var wb := grid.y * 0.77
		for bay in range(phase, int(grid.z), 2):
			var a := grid.x + (float(bay) + 0.5) * grid.y
			var a0 := a - wb * 0.5
			var a1 := a + wb * 0.5
			for fl in range(first_floor, ceili(top / storey)):
				var y := base + (float(fl) + 0.23) * storey - 0.10
				if y + 1.05 > base + top:
					break
				# Balcony floor slab.
				out["draw"].append([_fbox(f, a0, a1, 0.0, depth, y - 0.16, y), slab_c])
				# Front corner posts (1.05 m waist height, thin 6 cm steel/iron).
				out["draw"].append([_fbox(f, a0, a0 + 0.06, depth - 0.06, depth, y, y + 1.05), rail_c])
				out["draw"].append([_fbox(f, a1 - 0.06, a1, depth - 0.06, depth, y, y + 1.05), rail_c])
				# Continuous top handrail (front + side returns back to facade).
				out["draw"].append([_fbox(f, a0, a1, depth - 0.06, depth, y + 0.99, y + 1.05), rail_c])
				out["draw"].append([_fbox(f, a0, a0 + 0.05, 0.0, depth - 0.06, y + 0.99, y + 1.05), rail_c])
				out["draw"].append([_fbox(f, a1 - 0.05, a1, 0.0, depth - 0.06, y + 0.99, y + 1.05), rail_c])
				# Bottom kick-rail.
				out["draw"].append([_fbox(f, a0 + 0.06, a1 - 0.06, depth - 0.05, depth - 0.01, y + 0.07, y + 0.12), rail_c])
				if modern:
					# Recessed dark-tinted balustrade glass panel (front + sides).
					out["draw"].append([_fbox(f, a0 + 0.06, a1 - 0.06, depth - 0.05, depth - 0.02, y + 0.12, y + 0.96), glass_c, TRIM_BALCONY_GLASS])
					out["draw"].append([_fbox(f, a0 + 0.01, a0 + 0.04, 0.04, depth - 0.06, y + 0.12, y + 0.96), glass_c, TRIM_BALCONY_GLASS])
					out["draw"].append([_fbox(f, a1 - 0.04, a1 - 0.01, 0.04, depth - 0.06, y + 0.12, y + 0.96), glass_c, TRIM_BALCONY_GLASS])
				else:
					# Open vertical iron balusters + side return bars so light passes through.
					var bars := maxi(3, int(wb / 0.48))
					for bi in range(1, bars):
						var bx := lerpf(a0 + 0.06, a1 - 0.06, float(bi) / float(bars))
						out["draw"].append([_fbox(f, bx - 0.018, bx + 0.018, depth - 0.048, depth - 0.012, y + 0.12, y + 0.99), rail_c])
					for sy: float in [0.38, 0.68]:
						out["draw"].append([_fbox(f, a0 + 0.01, a0 + 0.045, 0.0, depth - 0.06, y + sy, y + sy + 0.035), rail_c])
						out["draw"].append([_fbox(f, a1 - 0.045, a1 - 0.01, 0.0, depth - 0.06, y + sy, y + sy + 0.035), rail_c])
				out["col_human"].append(_fbox(f, a0, a1, 0.0, depth, y - 0.16, y + 1.05))


## Slim cast-iron rainwater downpipes with cornice hopper heads on masonry corners.
static func _downpipes(out: Dictionary, b: Dictionary, t0: Array, base: float, h0: float,
		rng: RandomNumberGenerator) -> void:
	var y_top := float(t0[5]) - cornice_h(b) * 0.5
	var y_bot := base + (PLINTH_H + 0.05 if _has_plinth(b, 0) else 0.15)
	if y_top - y_bot < 4.0:
		return
	var pipe_c := Color(0.14, 0.15, 0.16)
	var start_k := rng.randi() % 4
	var count := 1 + int(rng.randf() < 0.45)
	for i in count:
		var f := _face(t0, (start_k + i * 2) % 4)
		var L: float = f[3]
		if L < 6.0:
			continue
		var along := 0.34 if (i % 2 == 0) else (L - 0.34)
		var pipe := _fbox(f, along - 0.055, along + 0.055, 0.0, 0.11, y_bot, y_top)
		if b.has("venue_void") and pipe.intersects(b["venue_void"]):
			continue
		out["draw"].append([pipe, pipe_c])
		# Rainwater hopper box just below the cornice.
		var hopper := _fbox(f, along - 0.14, along + 0.14, 0.0, 0.22, y_top - 0.34, y_top - 0.04)
		out["draw"].append([hopper, pipe_c.lightened(0.06)])

static func _fire_escape(out: Dictionary, f: Array, style: int, seed: float, h: float, iron: Color,
		rng: RandomNumberGenerator, base := 0.0) -> void:
	var L: float = f[3]
	if L < 12.0:
		return
	var grid := facade_bays(style, L, seed)
	var floor_h := facade_storey(style, seed)
	var sill := 0.23 * floor_h - 0.10
	# Centre the structure on a pier between two full window bays.
	var bay := clampi(roundi((rng.randf_range(4.0, L - 4.0) - grid.x) / grid.y), 1, int(grid.z) - 1)
	var c := grid.x + float(bay) * grid.y
	var hw := grid.y - 0.18
	if c - hw < 1.2 or c + hw > L - 1.2:
		return
	var d := ESCAPE_DEPTH
	var levels: Array[float] = []
	var k := 2 if style != CityLayout.Style.WAREHOUSE else 1
	while k * floor_h + sill < h - 3.2:
		levels.append(base + k * floor_h + sill)
		k += 1
	if levels.size() < 2:
		return
	for i in levels.size():
		var y: float = levels[i]
		out["draw"].append([_fbox(f, c - hw, c + hw, 0.0, d, y - 0.08, y), iron])
		var r := 1.0
		out["beams"].append([_fpt(f, c - hw, d - 0.03, y + r), _fpt(f, c + hw, d - 0.03, y + r), 0.06, 0.06, iron])
		for e in [c - hw + 0.03, c + hw - 0.03]:
			out["beams"].append([_fpt(f, e, 0.05, y + r), _fpt(f, e, d - 0.03, y + r), 0.06, 0.06, iron])
			out["beams"].append([_fpt(f, e, d - 0.03, y), _fpt(f, e, d - 0.03, y + r), 0.05, 0.05, iron])
		if i + 1 < levels.size():
			# Zig-zag stair to the next platform, against the wall.
			var y2: float = levels[i + 1]
			var lr := 1.0 if i % 2 == 0 else -1.0
			var a := _fpt(f, c - lr * (hw - 0.4), 0.45, y)
			var e2 := _fpt(f, c + lr * (hw - 1.3), 0.45, y2 - 0.08)
			out["beams"].append([a, e2, 0.7, 0.07, iron])
			out["beams"].append([a + Vector3.UP * 0.9 + (f[2] as Vector3) * 0.32, e2 + Vector3.UP * 0.9 + (f[2] as Vector3) * 0.32,
				0.04, 0.04, iron])
	var ya: float = levels[0]
	var yb: float = levels[-1]
	out["col"].append(_fbox(f, c - hw, c + hw, 0.0, d, ya - 0.08, yb))
	out["col"].append(_fbox(f, c - hw, c + hw, d - 0.1, d, yb, yb + 1.0))
	out["col"].append(_fbox(f, c - hw, c - hw + 0.1, 0.0, d, yb, yb + 1.0))
	out["col"].append(_fbox(f, c + hw - 0.1, c + hw, 0.0, d, yb, yb + 1.0))
	# Counterweighted drop ladder under the lowest platform.
	var lx := c + hw - 0.7
	for s2 in [-0.22, 0.22]:
		out["beams"].append([_fpt(f, lx + s2, d - 0.2, ya - 2.3), _fpt(f, lx + s2, d - 0.2, ya), 0.05, 0.05, iron])
	for j in 3:
		var yy := ya - 2.0 + j * 0.8
		out["beams"].append([_fpt(f, lx - 0.22, d - 0.2, yy), _fpt(f, lx + 0.22, d - 0.2, yy), 0.03, 0.03, iron])
	out["col"].append(_fbox(f, lx - 0.27, lx + 0.27, d - 0.25, d - 0.15, ya - 2.3, ya))


static func _portal(out: Dictionary, f: Array, style: int, col: Color, trim: Color,
		rng: RandomNumberGenerator) -> void:
	var L: float = f[3]
	var u0: float = f[4]
	# On a shop-bay centre (the shader draws the door there), near the middle.
	var bay := roundf((u0 + L * 0.5 - 3.0) / 6.0)
	var c := bay * 6.0 + 3.0 - u0
	if c < 5.0 or c > L - 5.0:
		return
	var glassy := style == CityLayout.Style.GLASS or style == CityLayout.Style.DARK_GLASS
	var door := Color(0.07, 0.08, 0.1)
	if glassy or style == CityLayout.Style.MODERN:
		# Cantilevered steel-and-glass canopy over a full-height glazed lobby.
		var steel := Color(0.78, 0.8, 0.82) if rng.randf() < 0.5 else Color(0.16, 0.17, 0.19)
		var cw := rng.randf_range(4.5, 6.5)
		out["draw"].append([_fbox(f, c - 2.8, c + 2.8, 0.0, 0.2, 0.0, 4.3), door])
		var can := _fbox(f, c - cw, c + cw, 0.0, 3.2, 4.4, 4.75)
		out["draw"].append([can, steel])
		out["col"].append(_fbox(f, c - 2.8, c + 2.8, 0.0, 0.2, 0.0, 4.3))
		out["col"].append(can)
		return
	# Classical portal: two pilasters, entablature and a cornice cap.
	var stone := Color(0.7, 0.64, 0.55) if style == CityLayout.Style.BRICK else col.lightened(0.04)
	var pw := 1.0
	var ph := rng.randf_range(5.6, 6.6)
	var parts := [
		[_fbox(f, c - 2.6 - pw, c - 2.6, 0.0, 0.55, 0.0, ph), stone],
		[_fbox(f, c + 2.6, c + 2.6 + pw, 0.0, 0.55, 0.0, ph), stone],
		[_fbox(f, c - 2.9 - pw, c + 2.9 + pw, 0.0, 0.7, ph, ph + 1.1), stone],
		[_fbox(f, c - 3.1 - pw, c + 3.1 + pw, 0.0, 0.88, ph + 1.1, ph + 1.35), stone.lightened(0.08)],
		[_fbox(f, c - 2.6, c + 2.6, 0.0, 0.18, 0.0, ph - 0.9), door],
		[_fbox(f, c - 2.6, c + 2.6, 0.0, 0.12, ph - 0.9, ph), stone.darkened(0.25)],
	]
	for pt in parts:
		out["draw"].append(pt)
		out["col"].append(pt[0])
	# Emissive brass lanterns either side of the door (glow warm at night).
	for e in [c - 2.6 - pw * 0.5, c + 2.6 + pw * 0.5]:
		out["draw"].append([_fbox(f, e - 0.14, e + 0.14, 0.55, 0.85, 3.0, 3.5), Color(0.95, 0.78, 0.4), TRIM_PORTAL_LAMP])
		out["col"].append(_fbox(f, e - 0.14, e + 0.14, 0.55, 0.85, 3.0, 3.5))


## A billboard's legs and its catwalk, as _add_sign draws them.
static func _sign_boxes(b: Dictionary, out: Array[AABB]) -> void:
	var t: Array = b["tiers"][0]
	var roof: float = b.get("roof", float(t[4]) - 2.6)
	var along_x: bool = t[2] - t[0] > t[3] - t[1]
	var length: float = (t[2] - t[0]) if along_x else (t[3] - t[1])
	var n := maxi(2, int(length / 5.0) + 1)
	for i in n:
		var u := lerpf(0.1, 0.9, i / float(n - 1))
		var x: float = lerpf(t[0], t[2], u) if along_x else (t[0] + t[2]) * 0.5
		var z: float = (t[1] + t[3]) * 0.5 if along_x else lerpf(t[1], t[3], u)
		out.append(_aabb(x - 0.125, z - 0.125, x + 0.125, z + 0.125, roof, t[4]))
	var cx: float = (t[0] + t[2]) * 0.5
	var cz: float = (t[1] + t[3]) * 0.5
	var y: float = float(t[4]) - 0.1
	if along_x:
		out.append(_aabb(cx - length * 0.5, cz + 0.27 - 0.45, cx + length * 0.5, cz + 0.27 + 0.45, y - 0.06, y + 0.06))
	else:
		out.append(_aabb(cx + 0.27 - 0.45, cz - length * 0.5, cx + 0.27 + 0.45, cz + length * 0.5, y - 0.06, y + 0.06))


static func _aabb(x0: float, z0: float, x1: float, z1: float, y0: float, y1: float) -> AABB:
	return AABB(Vector3(x0, y0, z0), Vector3(x1 - x0, y1 - y0, z1 - z0))


## Four thin walls of thickness t just inside the rectangle.
static func _ring(out: Array[AABB], x0: float, z0: float, x1: float, z1: float, y0: float, y1: float, t: float) -> void:
	out.append(_aabb(x0, z0, x1, z0 + t, y0, y1))
	out.append(_aabb(x0, z1 - t, x1, z1, y0, y1))
	out.append(_aabb(x0, z0 + t, x0 + t, z1 - t, y0, y1))
	out.append(_aabb(x1 - t, z0 + t, x1, z1 - t, y0, y1))


## Low lip round a roof edge: outer and inner faces plus a top ring.
func _parapet(x0: float, z0: float, x1: float, z1: float, y: float, col: Color) -> void:
	var t := PARAPET_T
	var y1 := y + PARAPET
	walls(x0, z0, x1, z1, y, y1, col, KIND_TRIM, 0, 0)
	var in_start := colors.size()
	_inner_walls(Rect2(x0 + t, z0 + t, x1 - x0 - t * 2.0, z1 - z0 - t * 2.0), y, y1, col.darkened(0.15), KIND_TRIM)
	_bake_quad_bottom_ao(in_start, 0.80)
	top(x0, z0, x1, z0 + t, y1, col, KIND_TRIM, 0, 0)
	top(x0, z1 - t, x1, z1, y1, col, KIND_TRIM, 0, 0)
	top(x0, z0 + t, x0 + t, z1 - t, y1, col, KIND_TRIM, 0, 0)
	top(x1 - t, z0 + t, x1, z1 - t, y1, col, KIND_TRIM, 0, 0)


## Eligible low-rise residential buildings in Georgian/Old Town & Westbank get
## pitched / hipped / mansard roofs with slate or terracotta tones and chimney
## stacks. Carefully excludes apartments, rooftop props/billboards/huts, shaped
## towers, Skyport buildings and anything tall enough for roof mantling tests.
static func _has_pitched_roof(b: Dictionary) -> bool:
	if b["kind"] != "normal" or b.has("shape") or b.has("apt") \
			or b.get("roof_blocked", false) or b.has("venue_void"):
		return false
	var tiers: Array = b["tiers"]
	if tiers.size() != 1:
		return false
	var style := int(b["style"])
	if style not in [CityLayout.Style.BRICK, CityLayout.Style.SANDSTONE, CityLayout.Style.STONE]:
		return false
	var t: Array = tiers[0]
	var h0 := float(t[5]) - base_of(b)
	if h0 < 7.0 or h0 > 24.0:
		return false
	var w := float(t[2]) - float(t[0])
	var d := float(t[3]) - float(t[1])
	var mn := minf(w, d)
	var mx := maxf(w, d)
	if mn < 7.5 or mn > 16.5 or mx > 34.0:
		return false
	var cen: Vector3 = CityLayout.bxf(b) * Vector3((float(t[0]) + float(t[2])) * 0.5, 0.0, (float(t[1]) + float(t[3])) * 0.5)
	# Exclude Skyport Island local coordinates (x > 1200).
	if cen.x > 1150.0:
		return false
	var old_town := cen.x > 740.0 or cen.z < -500.0 or cen.z > 480.0
	var westbank := cen.x < 30.0
	if not (old_town or westbank):
		return false
	var seed := float(b["seed"])
	return fposmod(seed * 37.91 + 0.17, 1.0) < 0.62


## Pitched, hipped, or mansard roof with slate/terracotta tones, eaves AO,
## ridge cap and subtle chimney stacks.
func _pitched_roof(b: Dictionary, t: Array, ry: float, overhang: float, wall_col: Color,
		trim: Color, detailed: bool, collision_only := false) -> PackedVector3Array:
	var seed := float(b["seed"])
	var rng := RandomNumberGenerator.new()
	rng.seed = int(seed * 8831.0 * 1000.0) ^ 0x400f
	var x0 := float(t[0]) - overhang
	var z0 := float(t[1]) - overhang
	var x1 := float(t[2]) + overhang
	var z1 := float(t[3]) + overhang
	var w := x1 - x0
	var d := z1 - z0
	var cx := (x0 + x1) * 0.5
	var cz := (z0 + z1) * 0.5
	var roof_c: Color = PITCHED_COLORS[rng.randi() % PITCHED_COLORS.size()]
	var eave_c := roof_c.darkened(0.16)   # baked vertex contact AO at eaves
	var ridge_c := roof_c.lightened(0.06)
	var kind_roll := rng.randf()
	var along_x := w >= d
	var span := d if along_x else w
	var run := w if along_x else d
	var peak_h := clampf(span * rng.randf_range(0.22, 0.30), 2.0, 4.2)
	var p00 := Vector3(x0, ry, z0)
	var p10 := Vector3(x1, ry, z0)
	var p11 := Vector3(x1, ry, z1)
	var p01 := Vector3(x0, ry, z1)
	var ridge_a: Vector3
	var ridge_b: Vector3
	var crown := PackedVector3Array()
	if kind_roll < 0.30 and span > 10.0:
		# Mansard roof: steep slate skirt sloping inward to a flat upper deck.
		var mh := clampf(rng.randf_range(2.0, 2.7), 1.9, 2.8)
		var inset := clampf(span * 0.14, 1.2, 2.2)
		var q00 := Vector3(x0 + inset, ry + mh, z0 + inset)
		var q10 := Vector3(x1 - inset, ry + mh, z0 + inset)
		var q11 := Vector3(x1 - inset, ry + mh, z1 - inset)
		var q01 := Vector3(x0 + inset, ry + mh, z1 - inset)
		crown.append_array([q00, q10, q11, q01])
		_roof_quad(p00, p10, q10, q00, eave_c, ridge_c, seed)
		_roof_quad(p10, p11, q11, q10, eave_c, ridge_c, seed)
		_roof_quad(p11, p01, q01, q11, eave_c, ridge_c, seed)
		_roof_quad(p01, p00, q00, q01, eave_c, ridge_c, seed)
		roof_top(x0 + inset, z0 + inset, x1 - inset, z1 - inset, ry + mh, roof_c.darkened(0.10), seed)
		if detailed:
			# Thin coping lip at top of mansard apron.
			var c_col := trim.darkened(0.08)
			beam(q00, q10, 0.16, 0.14, c_col)
			beam(q10, q11, 0.16, 0.14, c_col)
			beam(q11, q01, 0.16, 0.14, c_col)
			beam(q01, q00, 0.16, 0.14, c_col)
		ridge_a = Vector3(lerpf(x0 + inset, x1 - inset, 0.3), ry + mh, lerpf(z0 + inset, z1 - inset, 0.3))
		ridge_b = Vector3(lerpf(x0 + inset, x1 - inset, 0.7), ry + mh, lerpf(z0 + inset, z1 - inset, 0.7))
	elif kind_roll < 0.72:
		# Hipped roof: four sloped faces meeting along a central ridge.
		var hip := minf(span * 0.45, run * 0.38)
		if along_x:
			ridge_a = Vector3(x0 + hip, ry + peak_h, cz)
			ridge_b = Vector3(x1 - hip, ry + peak_h, cz)
			_roof_quad(p00, p10, ridge_b, ridge_a, eave_c, ridge_c, seed)
			_roof_quad(p11, p01, ridge_a, ridge_b, eave_c, ridge_c, seed)
			_roof_tri(p01, p00, ridge_a, eave_c, eave_c, ridge_c, seed)
			_roof_tri(p10, p11, ridge_b, eave_c, eave_c, ridge_c, seed)
		else:
			ridge_a = Vector3(cx, ry + peak_h, z0 + hip)
			ridge_b = Vector3(cx, ry + peak_h, z1 - hip)
			_roof_quad(p10, p11, ridge_b, ridge_a, eave_c, ridge_c, seed)
			_roof_quad(p01, p00, ridge_a, ridge_b, eave_c, ridge_c, seed)
			_roof_tri(p00, p10, ridge_a, eave_c, eave_c, ridge_c, seed)
			_roof_tri(p11, p01, ridge_b, eave_c, eave_c, ridge_c, seed)
		if detailed:
			beam(ridge_a, ridge_b, 0.22, 0.16, roof_c.darkened(0.22))
	else:
		# Gabled roof: two main slopes + masonry gable end triangles (explicit outward normals).
		var gable_c := wall_col.darkened(0.06)
		if along_x:
			ridge_a = Vector3(x0, ry + peak_h, cz)
			ridge_b = Vector3(x1, ry + peak_h, cz)
			_roof_quad(p00, p10, ridge_b, ridge_a, eave_c, ridge_c, seed)
			_roof_quad(p11, p01, ridge_a, ridge_b, eave_c, ridge_c, seed)
			_tri(p00, p01, ridge_a, Vector3.LEFT, gable_c)
			_tri(p11, p10, ridge_b, Vector3.RIGHT, gable_c)
		else:
			ridge_a = Vector3(cx, ry + peak_h, z0)
			ridge_b = Vector3(cx, ry + peak_h, z1)
			_roof_quad(p10, p11, ridge_b, ridge_a, eave_c, ridge_c, seed)
			_roof_quad(p01, p00, ridge_a, ridge_b, eave_c, ridge_c, seed)
			_tri(p10, p00, ridge_a, Vector3.FORWARD, gable_c)
			_tri(p01, p11, ridge_b, Vector3.BACK, gable_c)
		if detailed:
			beam(ridge_a, ridge_b, 0.22, 0.16, roof_c.darkened(0.22))
	if collision_only:
		var hull := PackedVector3Array([p00, p10, p11, p01])
		if crown.is_empty():
			hull.append_array([ridge_a, ridge_b])
		else:
			hull.append_array(crown)
		return hull
	if detailed:
		# 1-2 brick/stone chimney stacks with cap and terracotta chimney pots.
		var stack_c := wall_col.darkened(0.24)
		var pot_c := Color(0.62, 0.34, 0.22)
		var n_ch := 1 + int(run > 16.0 and rng.randf() < 0.65)
		for ci in n_ch:
			var frac := 0.28 if (n_ch == 1 and rng.randf() < 0.5) else (0.24 if ci == 0 else 0.76)
			var base_p := ridge_a.lerp(ridge_b, frac)
			var side_off := (Vector3(0.0, 0.0, 1.0) if along_x else Vector3(1.0, 0.0, 0.0)) * (0.9 if (ci % 2 == 0) else -0.9)
			var cp := base_p + side_off
			var ch_top := base_p.y + rng.randf_range(0.75, 1.35)
			solid(cp.x - 0.44, cp.z - 0.36, cp.x + 0.44, cp.z + 0.36, ry + 0.2, ch_top, stack_c)
			solid(cp.x - 0.52, cp.z - 0.44, cp.x + 0.52, cp.z + 0.44, ch_top, ch_top + 0.14, trim.darkened(0.08))
			for px: float in [-0.22, 0.22]:
				solid(cp.x + px - 0.08, cp.z - 0.08, cp.x + px + 0.08, cp.z + 0.08, ch_top + 0.14, ch_top + 0.42, pot_c)

	return PackedVector3Array()

func _roof_quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, col_bot: Color, col_top: Color,
		seed: float, kind := KIND_ROOF) -> void:
	var n := (b - a).cross(d - a)
	if n.y < 0.0:
		n = -n
	n = n.normalized()
	var qa := a
	var qb := b
	var qc := c
	var qd := d
	var ca := col_bot
	var cb := col_bot
	var cc := col_top
	var cd := col_top
	if (qb - qa).cross(qc - qa).dot(n) > 0.0:
		var tv := qb; qb = qd; qd = tv
		var tc := cb; cb = cd; cd = tc
	var u_ab := a.distance_to(b)
	var u_ad := a.distance_to(d)
	var start := colors.size()
	quad(qa, qb, qc, qd, n, Vector2(0.0, 0.0), Vector2(u_ab, 0.0), Vector2(u_ab, u_ad), Vector2(0.0, u_ad),
		ca, kind, 0.0, seed)
	var cols := [ca, cb, cc, cd]
	for k in 4:
		var ck: Color = cols[k]
		colors[start + k] = Color(ck.r, ck.g, ck.b, kind / 8.0)


func _roof_tri(a: Vector3, b: Vector3, c: Vector3, ca: Color, cb: Color, cc: Color,
		seed: float, kind := KIND_ROOF) -> void:
	var n := (b - a).cross(c - a)
	if n.y < 0.0:
		n = -n
	if n.length_squared() < 1e-6:
		return
	n = n.normalized()
	var qa := a
	var qb := b
	var qc := c
	var c0 := ca
	var c1 := cb
	var c2 := cc
	if _xf_on:
		qa = xf * qa
		qb = xf * qb
		qc = xf * qc
		n = xf.basis * n
	if (qb - qa).cross(qc - qa).dot(n) > 0.0:
		var tv := qb; qb = qc; qc = tv
		var tc := c1; c1 = c2; c2 = tc
	var i := verts.size()
	verts.append_array([qa, qb, qc])
	normals.append_array([n, n, n])
	colors.append_array([
		Color(c0.r, c0.g, c0.b, kind / 8.0),
		Color(c1.r, c1.g, c1.b, kind / 8.0),
		Color(c2.r, c2.g, c2.b, kind / 8.0),
	])
	uvs.append_array([Vector2(a.x, a.z), Vector2(b.x, b.z), Vector2(c.x, c.z)])
	var s2 := Vector2(0.0, seed)
	uv2s.append_array([s2, s2, s2])
	indices.append_array([i, i + 1, i + 2])


## Projecting stone courses every few floors (relief the shader can't fake).
func _ledges(x0: float, z0: float, x1: float, z1: float, y0: float, y1: float, col: Color, style: float,
		seed: float, base := 0.0) -> void:
	var repeat_height := 4.0 * facade_storey(int(style), seed)
	var y := base + (floorf((y0 - base) / repeat_height) + 1.0) * repeat_height
	while y < y1 - 4.0:
		var o := LEDGE_OUT
		walls(x0 - o, z0 - o, x1 + o, z1 + o, y, y + 0.32, col, KIND_TRIM, style, seed)
		bottom(x0 - o, z0 - o, x1 + o, z1 + o, y, col.darkened(0.25), KIND_TRIM, style, seed)
		top(x0 - o, z0 - o, x1 + o, z1 + o, y + 0.32, col.lightened(0.1), KIND_TRIM, style, seed)
		y += repeat_height


## An apartment tower (a home with a lift core from the street): its
## ground floor is residential – an entrance lobby, not shops (2026-11-27:
## the homes used to read as converted shopfronts).
static func residential_tower(b: Dictionary) -> bool:
	var apt: Dictionary = b.get("apt", {})
	return apt.has("core") and not apt.get("ground", false)


## Does the building shader draw shopfronts along this building's ground
## floor? (Same test as building.gdshader, on the seed as the faces carry it.)
static func ground_shops(b: Dictionary) -> bool:
	if residential_tower(b):
		return false
	var q := floorf(fposmod(float(b["seed"]), 1.0) * 256.0) / 256.0
	return fposmod(q * 5.37 + 0.21, 1.0) < 0.5


## Shop awnings along the ground floor of masonry buildings, in runs with
## gaps, colours per shop: [a, b, out, colour] (a on the left looking out).
## Solid: collision_boxes() makes a slab of each, so you can land on them.
static func awning_runs(b: Dictionary) -> Array:
	var out_runs: Array = []
	if not ground_shops(b) or b.has("shape") or not _has_plinth(b, 0) or not _parapeted(b) or int(b["style"]) not in [CityLayout.Style.BRICK,
			CityLayout.Style.STONE, CityLayout.Style.SANDSTONE, CityLayout.Style.DECO]:
		return out_runs
	var t: Array = b["tiers"][0]
	var y := base_of(b) + AWNING_Y
	var avoid: Array[AABB] = []  # portals and projecting architectural details
	for bx: AABB in features(b)["col"]:
		if bx.position.y < y + 2.0:
			avoid.append(bx.grow(0.6))
	var rng := RandomNumberGenerator.new()
	rng.seed = int(float(b["seed"]) * 1000003.0) ^ 0xa3
	# Match the facade shader's six-metre shop bays. Skip partial bays
	# at corners so canopies never end across a pilaster or turn a corner.
	for side in 4:
		var face := _face(t, side)
		var length: float = face[3]
		var origin: float = face[4]
		var first := ceili(origin / 6.0)
		var last := floori((origin + length) / 6.0)
		for bay in range(first, last):
			var centre := bay * 6.0 + 3.0 - origin
			if rng.randf() >= 0.43:
				continue
			var half_width := rng.randf_range(2.15, 2.52)
			var span := _fbox(face, centre - half_width, centre + half_width, 0.0, AWNING_OUT, y - 0.38, y + 0.18)
			if avoid.any(func(obstacle: AABB) -> bool: return obstacle.intersects(span)):
				continue
			var col: Color = AWNING_COLORS[rng.randi_range(0, AWNING_COLORS.size() - 1)]
			# A carved showroom owns this void. The adjoining shell can still
			# have a street canopy when it faces away from the room.
			if b.has("venue_void") and span.intersects(b["venue_void"]):
				continue
			out_runs.append([
				_fpt(face, centre + half_width, 0.0, y),
				_fpt(face, centre - half_width, 0.0, y),
				(face[2] as Vector3) * AWNING_OUT,
				col,
			])
	return out_runs


## One awning from wall points a→b (a on the left looking out), sticking out
## by `out`: sloped canopy top, shaded underside contact AO, front valance with
## fascia trim hem, and closed side gussets (stays within ay - 0.38 .. ay + 0.18).
func _awning(a: Vector3, b: Vector3, out: Vector3, col: Color, drop: Color) -> void:
	var n := out.normalized()
	var up_wall := Vector3.UP * 0.18
	var up_front := Vector3.UP * 0.02
	var down_hem := Vector3.DOWN * 0.38
	var down_trim := Vector3.DOWN * 0.31
	var fa := a + out
	var fb := b + out
	var slope_n := (Vector3.UP * out.length() + n * 0.16).normalized()
	# Sloped canopy top (clockwise from above: a -> fa -> fb -> b).
	quad(a + up_wall, fa + up_front, fb + up_front, b + up_wall, slope_n,
		Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, col, KIND_TRIM, 0, 0)
	# Deep contact-AO shaded underside.
	quad(a, b, fb + Vector3.DOWN * 0.02, fa + Vector3.DOWN * 0.02, Vector3.DOWN,
		Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, col.darkened(0.38), KIND_TRIM, 0, 0)
	# Front valance + contrast fascia trim band along the bottom hem.
	quad(fa + up_front, fa + down_trim, fb + down_trim, fb + up_front, n,
		Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, drop, KIND_TRIM, 0, 0)
	var hem_c := col.lightened(0.26) if col.get_luminance() < 0.45 else drop.darkened(0.30)
	quad(fa + down_trim, fa + down_hem, fb + down_hem, fb + down_trim, n,
		Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, hem_c, KIND_TRIM, 0, 0)
	# Side gussets closing both ends (a side and b side, explicit outward normals).
	var side_dir := (a - b).normalized()
	var gusset_c := drop.darkened(0.14)
	var ga0 := a + up_wall
	var ga1 := fa + up_front
	var ga2 := fa + down_hem
	var ga3 := a
	for tri_v in [[ga0, ga1, ga2], [ga0, ga2, ga3]]:
		var p0: Vector3 = tri_v[0]
		var p1: Vector3 = tri_v[1]
		var p2: Vector3 = tri_v[2]
		if (p1 - p0).cross(p2 - p0).dot(side_dir) > 0.0:
			var tv := p1; p1 = p2; p2 = tv
		_tri(p0, p1, p2, side_dir, gusset_c)
	# Opposite side gusset (normal pointing along -side_dir).
	var gb0 := b + up_wall
	var gb1 := fb + up_front
	var gb2 := fb + down_hem
	var gb3 := b
	for tri_v in [[gb0, gb2, gb1], [gb0, gb3, gb2]]:
		var p0: Vector3 = tri_v[0]
		var p1: Vector3 = tri_v[1]
		var p2: Vector3 = tri_v[2]
		var gn := -side_dir
		if (p1 - p0).cross(p2 - p0).dot(gn) > 0.0:
			var tv := p1; p1 = p2; p2 = tv
		_tri(p0, p1, p2, gn, gusset_c)


static func tiers_top(b: Dictionary) -> float:
	return b["tiers"][-1][5]


func _add_sign(b: Dictionary, detailed: bool) -> void:
	var t: Array = b["tiers"][0]
	var col: Color = b["color"]
	walls(t[0], t[1], t[2], t[3], t[4], t[5], col, KIND_SIGN, 0, b["seed"], 0.0)
	top(t[0], t[1], t[2], t[3], t[5], STEEL, KIND_TRIM, 0, 0)
	bottom(t[0], t[1], t[2], t[3], t[4], STEEL, KIND_TRIM, 0, 0)
	if not detailed:
		return
	var roof: float = b.get("roof", t[4] - 2.6)
	var along_x: bool = t[2] - t[0] > t[3] - t[1]
	var length: float = (t[2] - t[0]) if along_x else (t[3] - t[1])
	var n := maxi(2, int(length / 5.0) + 1)
	for i in n:
		var u := lerpf(0.1, 0.9, i / float(n - 1))
		var x: float = lerpf(t[0], t[2], u) if along_x else (t[0] + t[2]) * 0.5
		var z: float = (t[1] + t[3]) * 0.5 if along_x else lerpf(t[1], t[3], u)
		beam(Vector3(x, roof, z), Vector3(x, t[4], z), 0.25, 0.25, STEEL)
	# Catwalk along the bottom edge.
	var o := Vector3(0, 0, 0.9) if along_x else Vector3(0.9, 0, 0)
	var c := Vector3((t[0] + t[2]) * 0.5, t[4] - 0.1, (t[1] + t[3]) * 0.5)
	var half := Vector3(length * 0.5, 0, 0) if along_x else Vector3(0, 0, length * 0.5)
	beam(c - half + o * 0.3, c + half + o * 0.3, 0.9, 0.12, STEEL)
	# A steel frame round the panel (proud of both faces), braces down to the
	# roof behind it, and gooseneck floodlights reaching out over the advert.
	var f2: Vector2 = b.get("face", Vector2(o.x, o.z).normalized())
	var fwd := Vector3(f2.x, 0, f2.y)
	var thick := 0.6
	var mid := Vector3((t[0] + t[2]) * 0.5, 0, (t[1] + t[3]) * 0.5)
	var ytop: float = t[5]
	var ybot: float = t[4]
	var dark := STEEL.darkened(0.35)
	for side: float in [1.0, -1.0]:
		var off := fwd * (thick * 0.5 + 0.06) * side
		var top_c := Vector3(mid.x, ytop - 0.12, mid.z) + off
		var bot_c := Vector3(mid.x, ybot + 0.12, mid.z) + off
		beam(top_c - half, top_c + half, 0.24, 0.24, dark)
		beam(bot_c - half, bot_c + half, 0.24, 0.24, dark)
		for e: float in [-1.0, 1.0]:
			var post := Vector3(mid.x, 0, mid.z) + half * e * 0.995 + off
			beam(Vector3(post.x, ybot, post.z), Vector3(post.x, ytop, post.z), 0.24, 0.24, dark)
	var back := -fwd
	var nl := maxi(2, int(length / 4.5))
	for i in nl:
		var u := lerpf(-0.42, 0.42, i / float(nl - 1))
		var at := Vector3(mid.x, 0, mid.z) + half * 2.0 * u
		if i % 2 == 0:
			beam(at + back * 0.3 + Vector3(0, ytop - 1.0, 0), at + back * 2.6 + Vector3(0, roof, 0), 0.14, 0.14, STEEL)
		# Gooseneck: up from the bottom rail, out over the face, a lamp head.
		var root := at + fwd * (thick * 0.5 + 0.1) + Vector3(0, ybot + 0.1, 0)
		var elbow := root + fwd * 1.4 + Vector3(0, 0.55, 0)
		beam(root, elbow, 0.11, 0.11, dark)
		var head := elbow + fwd * 0.05 + Vector3(0, 0.3, 0)
		beam(elbow - Vector3(0, 0.05, 0), head, 0.55, 0.3, Color(0.12, 0.12, 0.13))


## Construction frame: open floor slabs, columns, a safety-net band on the top floors.
func _add_frame(b: Dictionary, detailed: bool) -> void:
	var tiers: Array = b["tiers"]
	var t0: Array = tiers[0]
	var bc := base_course(b)
	if bc.has_volume():
		solid(bc.position.x, bc.position.z, bc.end.x, bc.end.z, bc.position.y, bc.end.y, CONCRETE.darkened(0.2))
	for t in tiers:
		solid(t[0], t[1], t[2], t[3], t[4], t[5], CONCRETE)
	if not detailed:
		return
	var ytop: float = tiers[-1][5]
	var base: float = b.get("base", 0.0)
	var nx := maxi(2, int((t0[2] - t0[0]) / 8.0) + 1)
	var nz := maxi(2, int((t0[3] - t0[1]) / 8.0) + 1)
	for i in nx:
		for j in nz:
			if i != 0 and i != nx - 1 and j != 0 and j != nz - 1:
				continue  # perimeter columns only
			var x: float = lerpf(t0[0] + 0.5, t0[2] - 0.5, i / float(nx - 1))
			var z: float = lerpf(t0[1] + 0.5, t0[3] - 0.5, j / float(nz - 1))
			beam(Vector3(x, base, z), Vector3(x, ytop + 3.0, z), 0.6, 0.6, CONCRETE.darkened(0.12))
	# Hoarding round the site at street level, safety screens on the top two floors.
	_frame_barrier(t0, 1.5, base, base + 2.6, Color(0.2, 0.36, 0.3))
	# Edge-protection barrier round the working floor.
	_frame_barrier(t0, 0.2, ytop + 0.1, ytop + 1.2, Color(0.95, 0.55, 0.15))


func _frame_barrier(t: Array, outset: float, bottom_y: float, top_y: float, color: Color) -> void:
	# Inner faces and the top cap match the existing 12 cm collision ring.
	# Single outer quads disappeared when viewed from the working floor.
	var boxes: Array[AABB] = []
	_ring(boxes, t[0] - outset, t[1] - outset, t[2] + outset, t[3] + outset, bottom_y, top_y, 0.12)
	for box in boxes:
		solid(box.position.x, box.position.z, box.end.x, box.end.z, box.position.y, box.end.y, color)


## Cranes and the bridge. `detailed` = lattice/girder geometry, else solid massing.
func add_structure(s: Dictionary, detailed: bool) -> void:
	var first := verts.size()
	_structure(s, detailed)
	# Structures are specified from street level 0; y0 lifts them onto their
	# block's terrace (CityLayout._lift).
	var dy: float = s.get("y0", 0.0)
	if dy != 0.0:
		for i in range(first, verts.size()):
			verts[i].y += dy


func _structure(s: Dictionary, detailed: bool) -> void:
	match s["type"]:
		"tower_crane":
			_tower_crane(s, detailed)
		"quay_crane":
			_quay_crane(s, detailed)
		"bridge":
			_bridge(s, detailed)
		"kit":
			_kit(s, detailed)


## Set pieces (SetPieces): boxes, beams and prisms; the far LOD drops thin beams.
func _kit(s: Dictionary, detailed: bool) -> void:
	for v in s["solids"]:
		solid(v[0], v[1], v[2], v[3], v[4], v[5], v[6])
	for v in s["beams"]:
		if detailed or minf(v[2], v[3]) >= 0.45:
			beam(v[0], v[1], v[2], v[3], v[4], KIND_TRIM, true)
	for v in s["prisms"]:
		prism(v[0], v[1], v[2], v[3])
	for v in s.get("deck_sections", []):
		_deck_section(v[0], v[1], v[2], v[3], v[4], v[5], v[6])


## UVs follow the carriageway on both banks and through bends. Paint and
## tarmac share the same triangles, including where the landing cambers.
func _bridge_road(a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, col: Color, along: Vector2) -> void:
	quad(a, b, c, d, n, Vector2(along.x, -10), Vector2(along.x, 10),
		Vector2(along.y, 10), Vector2(along.y, -10), col, KIND_BRIDGE_ROAD, 0, CityLayout.APPROACH_END)


func _deck_section(a: Vector3, b: Vector3, c: Vector3, d: Vector3, depth: float, col: Color, along: Vector2) -> void:
	var n := (c - a).cross(b - a).normalized()
	if n.y < 0.0:
		_deck_section(b, a, d, c, depth, col, along)
		return
	var drop := Vector3.DOWN * depth
	_bridge_road(a, b, c, d, n, col, along)
	quad(d + drop, c + drop, b + drop, a + drop, -n, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO,
		Color(0.39, 0.39, 0.38), KIND_TRIM, 0.0, 0.0)
	for edge: Array in [[a, d], [c, b]]:
		var p: Vector3 = edge[0]
		var q: Vector3 = edge[1]
		var normal := drop.cross(q - p).normalized()
		quad(p, q, q + drop, p + drop, normal, Vector2(p.x + p.z, p.y), Vector2(q.x + q.z, q.y),
			Vector2(q.x + q.z, q.y - depth), Vector2(p.x + p.z, p.y - depth), Color(0.43, 0.43, 0.41), KIND_TRIM, 0.0, 0.0)


## Vertical prism over a convex polygon given counter-clockwise or clockwise
## in (x, z): side walls, top and bottom.
func prism(pts: PackedVector2Array, y0: float, y1: float, col: Color) -> void:
	var n := pts.size()
	var c := Vector2.ZERO
	for p in pts:
		c += p
	c /= n
	for i in n:
		var a := pts[i]
		var b := pts[(i + 1) % n]
		var mid := (a + b) * 0.5
		var nrm := Vector3(b.y - a.y, 0.0, -(b.x - a.x)).normalized()
		if Vector2(nrm.x, nrm.z).dot(mid - c) < 0.0:
			nrm = -nrm
		var qa := Vector3(a.x, y1, a.y)
		var qb := Vector3(b.x, y1, b.y)
		var qc := Vector3(b.x, y0, b.y)
		var qd := Vector3(a.x, y0, a.y)
		var w := a.distance_to(b)
		if (qb - qa).cross(qc - qa).dot(nrm) > 0.0:
			quad(qa, qd, qc, qb, nrm, Vector2.ZERO, Vector2(0, y1 - y0), Vector2(w, y1 - y0), Vector2(w, 0), col, KIND_TRIM, 0, 0)
		else:
			quad(qa, qb, qc, qd, nrm, Vector2.ZERO, Vector2(w, 0), Vector2(w, y1 - y0), Vector2(0, y1 - y0), col, KIND_TRIM, 0, 0)
		# Top and bottom as fans from the centre.
		var ct := Vector3(c.x, y1, c.y)
		var cb := Vector3(c.x, y0, c.y)
		_tri(ct, qa, qb, Vector3.UP, col)
		_tri(cb, qd, qc, Vector3.DOWN, col.darkened(0.25))


func _tri(a: Vector3, b: Vector3, c: Vector3, n: Vector3, col: Color) -> void:
	if _xf_on:
		a = xf * a
		b = xf * b
		c = xf * c
		n = xf.basis * n
	if (b - a).cross(c - a).dot(n) > 0.0:
		var t := b
		b = c
		c = t
	var i := verts.size()
	verts.append_array([a, b, c])
	normals.append_array([n, n, n])
	var cc := Color(col.r, col.g, col.b, KIND_TRIM / 8.0)
	colors.append_array([cc, cc, cc])
	uvs.append_array([Vector2(a.x, a.z), Vector2(b.x, b.z), Vector2(c.x, c.z)])
	uv2s.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	indices.append_array([i, i + 1, i + 2])


func _tower_crane(s: Dictionary, detailed: bool) -> void:
	var m := Vector3(s["x"], 0.0, s["z"])
	var h: float = s["h"]
	var d2: Vector2 = s["dir"]
	var d := Vector3(d2.x, 0.0, d2.y)
	var side := Vector3(-d.z, 0.0, d.x)
	var jib: float = s["jib"]
	var counter: float = s["counter"]
	solid(m.x - 3.0, m.z - 3.0, m.x + 3.0, m.z + 3.0, 0.0, 1.2, CONCRETE)
	lattice(m, h, 2.8, CRANE_YELLOW, 4.0, detailed)
	var ytop := m + Vector3.UP * h
	# Slewing unit, cab and tower head.
	solid(m.x - 1.8, m.z - 1.8, m.x + 1.8, m.z + 1.8, h, h + 1.2, STEEL)
	var cab := ytop + side * 2.2 + d * 0.6
	solid(cab.x - 1.2, cab.z - 1.2, cab.x + 1.2, cab.z + 1.2, h - 1.2, h + 1.4, Color(0.92, 0.92, 0.9))
	var apex := ytop + Vector3.UP * 13.0
	lattice(ytop + Vector3.UP * 1.2, 11.8, 1.6, CRANE_YELLOW, 3.0, detailed)
	# Jib and counter-jib.
	var j0 := ytop + Vector3.UP * 1.2
	girder(j0, j0 + d * jib, 2.0, 2.2, CRANE_YELLOW, detailed)
	girder(j0, j0 - d * counter, 3.0, 1.8, CRANE_YELLOW, detailed)
	var back := j0 - d * counter
	var w := back + d * 2.0
	solid(minf(w.x, back.x) - 1.8 * absf(side.x) - 0.1, minf(w.z, back.z) - 1.8 * absf(side.z) - 0.1,
		maxf(w.x, back.x) + 1.8 * absf(side.x) + 0.1, maxf(w.z, back.z) + 1.8 * absf(side.z) + 0.1,
		h - 2.6, h + 1.2, CONCRETE.darkened(0.15))
	# Pendant ties from the head to the jib and counter-jib.
	beam(apex, j0 + Vector3.UP * 2.2 + d * jib * 0.62, 0.12, 0.12, STEEL)
	beam(apex, j0 + Vector3.UP * 1.8 - d * counter * 0.9, 0.12, 0.12, STEEL)
	# Trolley, hoist line and hook block (with a load of steel beams).
	var tr := j0 + d * jib * float(s["trolley"])
	solid(tr.x - 0.8, tr.z - 0.8, tr.x + 0.8, tr.z + 0.8, tr.y - 0.5, tr.y, STEEL)
	var hook_y: float = lerpf(8.0, h - 6.0, float(s["hook"]))
	beam(tr, Vector3(tr.x, hook_y + 1.4, tr.z), 0.07, 0.07, STEEL)
	solid(tr.x - 0.5, tr.z - 0.5, tr.x + 0.5, tr.z + 0.5, hook_y + 0.4, hook_y + 1.4, CRANE_YELLOW)
	# The load of beams (drawn at every distance: it collides at every distance).
	for k in 3:
		var o := side * (k - 1) * 0.5
		beam(Vector3(tr.x, hook_y - 0.5, tr.z) + o - d * 3.0, Vector3(tr.x, hook_y - 0.5, tr.z) + o + d * 3.0,
			0.35, 0.5, Color(0.5, 0.24, 0.16))
	# Red warning light on the head.
	solid(apex.x - 0.3, apex.z - 0.3, apex.x + 0.3, apex.z + 0.3, apex.y, apex.y + 0.5, Color(1.0, 0.15, 0.1))


func _quay_crane(s: Dictionary, detailed: bool) -> void:
	var qx: float = s["x"]
	var z: float = s["z"]
	var ytop: float = s["top"]
	var reach: float = s["reach"]
	var col: Color = s["color"]
	for lx: float in [qx - 3.0, qx + 13.0]:
		for lz: float in [z - 6.0, z + 6.0]:
			solid(lx - 0.8, lz - 0.8, lx + 0.8, lz + 0.8, -2.0, ytop, col)
		beam(Vector3(lx, 4.0, z - 6.0), Vector3(lx, ytop - 4.0, z + 6.0), 0.4, 0.4, col)  # solid: drawn at every distance
		beam(Vector3(lx, 4.0, z + 6.0), Vector3(lx, ytop - 4.0, z - 6.0), 0.4, 0.4, col)
	for lz: float in [z - 6.0, z + 6.0]:
		solid(qx - 3.8, lz - 0.9, qx + 13.8, lz + 0.9, ytop - 4.0, ytop, col)
		solid(qx - 3.8, lz - 0.9, qx + 13.8, lz + 0.9, 7.0, 8.4, col)
	# Boom (out over the water) and back-reach with the machinery house.
	girder(Vector3(qx - 11.0, ytop, z), Vector3(qx + reach, ytop, z), 3.6, 3.0, col, detailed)
	solid(qx - 11.0, z - 2.6, qx - 3.0, z + 2.6, ytop + 3.0, ytop + 7.0, Color(0.9, 0.9, 0.88))
	lattice(Vector3(qx + 4.5, ytop + 3.0, z), 19.0, 2.0, col, 4.0, detailed)
	var apex := Vector3(qx + 4.5, ytop + 22.0, z)
	beam(apex, Vector3(qx + reach * 0.75, ytop + 3.0, z), 0.14, 0.14, STEEL)
	beam(apex, Vector3(qx - 10.0, ytop + 3.0, z), 0.14, 0.14, STEEL)
	# Trolley with a hanging container spreader.
	var tx := qx + reach * 0.6
	solid(tx - 1.5, z - 2.0, tx + 1.5, z + 2.0, ytop - 1.0, ytop, STEEL)
	beam(Vector3(tx, ytop - 1.0, z), Vector3(tx, 14.0, z), 0.08, 0.08, STEEL)
	solid(tx - 6.0, z - 1.3, tx + 6.0, z + 1.3, 11.4, 14.0, [Color(0.2, 0.42, 0.62), Color(0.75, 0.25, 0.15),
		Color(0.2, 0.5, 0.3)][int(absf(z)) % 3])


func _bridge(s: Dictionary, detailed: bool) -> void:
	var zc: float = s["z"]
	var deck: float = s["deck"]
	var ytop: float = s["top"]
	var xe: float = s["x_east"]
	var xw: float = s["x_west"]
	# Deck: road surface, red side girders, railings.
	_bridge_road(Vector3(xw, deck, zc + 10.0), Vector3(xw, deck, zc - 10.0), Vector3(xe, deck, zc - 10.0),
		Vector3(xe, deck, zc + 10.0), Vector3.UP, Color(0.23, 0.24, 0.26), Vector2(xw, xe))
	bottom(xw, zc - 10.0, xe, zc + 10.0, deck - 2.0, BRIDGE_RED.darkened(0.4), KIND_TRIM, 0, 0)
	for sz: float in [-1.0, 1.0]:
		var z0 := zc + sz * 10.0
		solid(xw, minf(z0, z0 - sz * 1.2), xe, maxf(z0, z0 - sz * 1.2), deck - 2.4, deck + 0.4, BRIDGE_RED)
		if detailed:
			beam(Vector3(xw, deck + 1.2, z0 - sz * 0.4), Vector3(xe, deck + 1.2, z0 - sz * 0.4), 0.12, 0.12, STEEL)
	if detailed:
		for sz: float in [-1.0, 1.0]:
			var w0 := zc + sz * 8.0
			solid(xw, minf(w0, w0 + sz * 1.6), xe, maxf(w0, w0 + sz * 1.6), deck, deck + 0.22, Color(0.55, 0.54, 0.52))
		# Stiffening truss under the deck edges: Warren diagonals between a
		# top and bottom chord, the classic suspension-bridge look.
		for sz: float in [-1.0, 1.0]:
			var zt := zc + sz * 9.4
			beam(Vector3(xw, deck - 6.0, zt), Vector3(xe, deck - 6.0, zt), 0.6, 0.6, BRIDGE_RED)
			var x2 := xw
			var up := true
			while x2 < xe - 0.1:
				var nx := minf(x2 + 7.5, xe)
				beam(Vector3(x2, deck - (6.0 if up else 2.2), zt), Vector3(nx, deck - (2.2 if up else 6.0), zt), 0.35, 0.35,
					BRIDGE_RED)
				x2 = nx
				up = not up
		var x3 := xw + 15.0
		while x3 < xe:  # floor beams under the roadway
			beam(Vector3(x3, deck - 6.0, zc - 9.4), Vector3(x3, deck - 6.0, zc + 9.4), 0.5, 0.5, BRIDGE_RED.darkened(0.2))
			x3 += 15.0
	# Towers: two legs, three portal beams.
	for tx: float in s["towers"]:
		for sz: float in [-1.0, 1.0]:
			solid(tx - 3.0, minf(zc + sz * 15.0, zc + sz * 9.5), tx + 3.0, maxf(zc + sz * 15.0, zc + sz * 9.5),
				-2.0, ytop, BRIDGE_RED)
			solid(tx - 3.5, minf(zc + sz * 15.5, zc + sz * 9.0), tx + 3.5, maxf(zc + sz * 15.5, zc + sz * 9.0),
				ytop, ytop + 2.5, BRIDGE_RED.darkened(0.2))
		for yy in [[deck - 6.0, deck - 2.0], [88.0, 92.0], [ytop - 6.0, ytop - 2.0]]:
			solid(tx - 2.5, zc - 9.5, tx + 2.5, zc + 9.5, yy[0], yy[1], BRIDGE_RED)
		solid(tx - 5.0, zc - 18.0, tx + 5.0, zc + 18.0, -3.0, 1.0, Color(0.5, 0.47, 0.42))
		if detailed:
			# Recessed panels up the legs and X-bracing between the portals.
			for sz: float in [-1.0, 1.0]:
				for side: float in [-1.0, 1.0]:
					var y := deck + 6.0
					while y < ytop - 8.0:
						solid(tx + side * 3.0 - 0.06, zc + sz * 10.4 - 0.5, tx + side * 3.0 + 0.06, zc + sz * 10.4 + 0.5,
							y, y + 7.0, BRIDGE_RED.darkened(0.25))
						y += 9.0
			for yy in [[deck - 2.0, 88.0], [92.0, ytop - 6.0]]:
				beam(Vector3(tx, yy[0], zc - 9.0), Vector3(tx, yy[1], zc + 9.0), 0.9, 0.9, BRIDGE_RED)
				beam(Vector3(tx, yy[0], zc + 9.0), Vector3(tx, yy[1], zc - 9.0), 0.9, 0.9, BRIDGE_RED)
		# Aviation lights on the tower tops (glow at night: KIND_SIGN emits).
		for sz: float in [-1.0, 1.0]:
			solid(tx - 0.5, zc + sz * 12.25 - 0.5, tx + 0.5, zc + sz * 12.25 + 0.5, ytop + 2.5, ytop + 3.3,
				Color(1.0, 0.12, 0.08), KIND_SIGN)
	# Main cables and vertical suspenders down to the deck.
	for pts in s["cables"]:
		var cable: PackedVector3Array = pts
		for i in cable.size() - 1:
			beam(cable[i], cable[i + 1], 0.9, 0.9, BRIDGE_RED)
			# A string of lamps along each main cable – the bridge's night necklace.
			var nl := maxi(1, int(cable[i].distance_to(cable[i + 1]) / 9.0))
			for k in nl:
				var lp := cable[i].lerp(cable[i + 1], (k + 0.5) / nl) + Vector3.UP * 0.55
				solid(lp.x - 0.22, lp.z - 0.22, lp.x + 0.22, lp.z + 0.22, lp.y - 0.15, lp.y + 0.2,
					Color(1.0, 0.92, 0.75), KIND_SIGN)
		if not detailed:
			continue
		for i in cable.size() - 1:
			var a := cable[i]
			var b := cable[i + 1]
			var n := maxi(1, int(absf(b.x - a.x) / 7.5))
			for k in n:
				var p := a.lerp(b, (k + 0.5) / n)
				if p.y > deck + 2.0:
					beam(p, Vector3(p.x, deck + 0.4, p.z), 0.22, 0.22, BRIDGE_RED.darkened(0.15))


## Ground for one chunk: asphalt, raised pavement blocks with kerbs, park
## lawns and dashed avenue centre lines, clipped to the chunk rectangle.
const GROUND_STEP := 16.0  # m: far-shore ground tessellation
const SLAB_EDGE := 3.0     # m between boundary samples of a ground slab
const KERB_STEP := 4.0     # m: kerb / wall pieces follow the ground in steps this long


## One chunk of the island's ground (drawn = collision):
##   * the road surface: the landform over all the land in the chunk (the
##     coast minus the dock basins); everywhere a block isn't, this is road
##     (or the esplanade's foot, which is covered by its pavement);
##   * every block's pavement slab (sloping with the ground + kerb, or level
##     on a terrace), cut to the chunk, with kerbs / retaining walls round it;
##   * dock basins' quay walls, the sea walls and the shore apron.
func add_ground(layout: CityLayout, chunk_rect: Rect2) -> void:
	var asphalt := Color(0.2, 0.21, 0.23)
	var pave := Color(0.58, 0.57, 0.55)
	var kerb := Color(0.7, 0.69, 0.66)
	var grass := Color(0.32, 0.45, 0.24)
	var wall := Color(0.5, 0.46, 0.4)
	var T := layout.terrain
	var crect := CityLayout._rect_poly(chunk_rect)
	# Road surface.
	var outers: Array = []
	for q in Geometry2D.intersect_polygons(crect, layout.coast):
		if not Geometry2D.is_polygon_clockwise(q):
			outers.append(q)
	if not outers.is_empty():
		var holes: Array = []
		for bs in layout.basins:
			if (bs as Rect2).intersects(chunk_rect):
				holes.append(CityLayout._rect_poly(bs))
		_slab(T, outers, holes, func(x: float, z: float) -> float: return T.road_y(x, z), asphalt)
	# Blocks.
	for blk in layout.blocks:
		var poly: PackedVector2Array = blk["poly"]
		var bb := CityLayout._bbox(poly)
		if not bb.intersects(chunk_rect):
			continue
		var level: float = blk["level"]
		var flat := not is_nan(level)
		var kind: String = blk["kind"]
		var district_paving: Color = {"cbd": Color(0.55, 0.57, 0.59), "docks": Color(0.53, 0.52, 0.50),
			"georgian": Color(0.62, 0.55, 0.51), "waterfront": Color(0.56, 0.57, 0.54)}.get(blk["district"], pave)
		var col := grass if kind == "park" else district_paving
		var b_outers: Array = []
		for q in Geometry2D.intersect_polygons(crect, poly):
			if not Geometry2D.is_polygon_clockwise(q):
				b_outers.append(q)
		if b_outers.is_empty():
			continue
		var b_holes: Array = blk["holes"].duplicate()
		var basin: Rect2 = blk["basin"]
		if basin.has_area():
			b_holes.append(CityLayout._rect_poly(basin))
		var hf := (func(x: float, z: float) -> float: return level) if flat \
			else (func(x: float, z: float) -> float: return T.road_y(x, z) + CityTerrain.KERB)
		_slab(T, b_outers, b_holes, hf, col)
		if flat:
			for g in layout.greens:
				var gr: Rect2 = (g as Rect2).intersection(chunk_rect)
				if gr.has_area() and Geometry2D.is_point_in_polygon((g as Rect2).get_center(), poly):
					top(gr.position.x, gr.position.y, gr.end.x, gr.end.y, level + 0.02, grass, KIND_ROOF, 0, 0)
		# Kerb (sloping) or retaining wall (terrace) round the block; the
		# esplanade's kerb is round its hole (the ring road side).
		var rings: Array = blk["holes"] if kind == "esplanade" else [poly]
		for rg in rings:
			_skirt(T, layout, rg, chunk_rect, level, kerb if not flat else wall, not flat, kind == "esplanade")
		if basin.has_area():
			var w2: Rect2 = basin.intersection(chunk_rect)
			if w2.has_area():
				_inner_walls(w2, -3.0, level + 0.01, Color(0.4, 0.33, 0.28))
	_coast(layout, chunk_rect)
	_shore(layout, chunk_rect)
	# The retaining face continues under promenade openings and park joins.
	# Railing gaps only cut the coping and balustrade above the pavement.
	var x := CityLayout.FAR_SHORE if layout.is_mainland else CityLayout.RIVER_EDGE
	var outward := Vector3.RIGHT if layout.is_mainland else Vector3.LEFT
	for i in layout.coast.size():
		var a: Vector2 = layout.coast[i]
		var b: Vector2 = layout.coast[(i + 1) % layout.coast.size()]
		if absf(a.x - x) > 0.01 or absf(b.x - x) > 0.01:
			continue
		var landward_x := x - outward.x * 0.006
		if not (chunk_rect.position.x <= landward_x and chunk_rect.end.x > landward_x):
			continue
		var start := maxf(minf(a.y, b.y), chunk_rect.position.y)
		var finish := minf(maxf(a.y, b.y), chunk_rect.end.y)
		if finish <= start:
			continue
		var points := T.splits(start, finish, T.zs, KERB_STEP)
		for j in points.size() - 1:
			var p := Vector2(x, points[j])
			var q := Vector2(x, points[j + 1])
			var yp := T.road_y(p.x, p.y) + CityTerrain.KERB
			var yq := T.road_y(q.x, q.y) + CityTerrain.KERB
			_vface(Vector3(p.x, yp, p.y), Vector3(q.x, yq, q.y),
				Vector3(q.x, SEA_WALL_LOW, q.y), Vector3(p.x, SEA_WALL_LOW, p.y),
				outward, Color(0.45, 0.40, 0.34), KIND_WALL)
	if not layout.is_mainland and chunk_rect.position.x <= x and chunk_rect.end.x > x:
		var island := layout.island
		for span: Vector2 in strait_quay_spans(maxf(chunk_rect.position.y, island.position.y), minf(chunk_rect.end.y, island.end.y)):
			var z0 := span.x
			var z1 := span.y
			solid(x, z0, x + 0.6, z1, 0.0, RAIL_PLINTH, Color(0.36, 0.38, 0.39))
			_iron_bar(Vector3(x + 0.3, RAIL_H - 0.03, z0), Vector3(x + 0.3, RAIL_H - 0.03, z1), Vector3.LEFT, 0.07, 0.06)
			_iron_bar(Vector3(x + 0.3, RAIL_PLINTH + 0.3, z0), Vector3(x + 0.3, RAIL_PLINTH + 0.3, z1), Vector3.LEFT, 0.035, 0.035)
			var pz := ceilf(z0 / 2.0) * 2.0
			while pz < z1:
				_iron_post(Vector3(x + 0.3, RAIL_PLINTH, pz), RAIL_H - RAIL_PLINTH - 0.03, Vector3.LEFT)
				pz += 2.0
			_iron_post(Vector3(x + 0.3, RAIL_PLINTH, z1 - 0.05), RAIL_H - RAIL_PLINTH - 0.03, Vector3.LEFT)


## The strait quay's walled stretches between z0 and z1 (RIVER_EDGE): the
## whole run less every opening (landform joins and rail gaps) crossing it.
static func strait_quay_spans(z0: float, z1: float) -> Array:
	var spans: Array = []
	if z1 <= z0:
		return spans
	var cuts: Array = []
	var x := CityLayout.RIVER_EDGE
	for g: Rect2 in rail_gaps:
		if g.position.x <= x + 0.6 and g.end.x >= x - 0.5 and g.end.y > z0 and g.position.y < z1:
			cuts.append(Vector2(g.position.y, g.end.y))
	cuts.sort_custom(func(a, b): return a.x < b.x)
	var z := z0
	for c: Vector2 in cuts:
		if c.x > z + 0.05:
			spans.append(Vector2(z, minf(c.x, z1)))
		z = maxf(z, c.y)
	if z < z1 - 0.05:
		spans.append(Vector2(z, z1))
	return spans


## The far ground (FarCity): the same surfaces as add_ground – asphalt over
## the land, each block's paving or lawn a kerb above it – on a coarse grid,
## with no kerbs, walls or quay faces, plus the shore apron (beaches and rocks
## read from the air). Drawn only while the chunk itself isn't streamed in.
func add_far_ground(layout: CityLayout, chunk_rect: Rect2) -> void:
	const FG := 32.0
	const FE := 14.0
	var T := layout.terrain
	var crect := CityLayout._rect_poly(chunk_rect)
	var outers: Array = []
	for q in Geometry2D.intersect_polygons(crect, layout.coast):
		if not Geometry2D.is_polygon_clockwise(q):
			outers.append(q)
	if outers.is_empty():
		return
	var holes: Array = []
	for bs in layout.basins:
		if (bs as Rect2).intersects(chunk_rect):
			holes.append(CityLayout._rect_poly(bs))
	_slab(T, outers, holes, func(x: float, z: float) -> float: return T.road_y(x, z), Color(0.2, 0.21, 0.23), FG, FE)
	for blk in layout.blocks:
		var poly: PackedVector2Array = blk["poly"]
		if not CityLayout._bbox(poly).intersects(chunk_rect):
			continue
		var kind: String = blk["kind"]
		if kind == "basin":
			continue
		var level: float = blk["level"]
		var flat := not is_nan(level)
		var col: Color = Color(0.32, 0.45, 0.24) if kind == "park" else {"cbd": Color(0.55, 0.57, 0.59),
			"docks": Color(0.53, 0.52, 0.50), "georgian": Color(0.62, 0.55, 0.51),
			"waterfront": Color(0.56, 0.57, 0.54)}.get(blk["district"], Color(0.58, 0.57, 0.55))
		var b_outers: Array = []
		for q in Geometry2D.intersect_polygons(crect, poly):
			if not Geometry2D.is_polygon_clockwise(q):
				b_outers.append(q)
		if b_outers.is_empty():
			continue
		var b_holes: Array = blk["holes"].duplicate()
		var basin: Rect2 = blk["basin"]
		if basin.has_area():
			b_holes.append(CityLayout._rect_poly(basin))
		var hf := (func(x: float, z: float) -> float: return level) if flat \
			else (func(x: float, z: float) -> float: return T.road_y(x, z) + CityTerrain.KERB)
		_slab(T, b_outers, b_holes, hf, col, FG, FE)
		if flat:
			for g in layout.greens:
				var gr: Rect2 = (g as Rect2).intersection(chunk_rect)
				if gr.has_area() and Geometry2D.is_point_in_polygon((g as Rect2).get_center(), poly):
					top(gr.position.x, gr.position.y, gr.end.x, gr.end.y, level + 0.02, Color(0.32, 0.45, 0.24), KIND_ROOF, 0, 0)
	_shore(layout, chunk_rect)


## A ground surface over polygons (minus holes), following height(x, z):
## Delaunay over the landform's grid points inside plus the boundary sampled
## every SLAB_EDGE m, keeping the triangles whose centre is inside.
func _slab(T: CityTerrain, outers: Array, holes: Array, height: Callable, col: Color, g := CityTerrain.GRID, edge := SLAB_EDGE) -> void:
	for o in outers:
		var poly: PackedVector2Array = o
		var pts := PackedVector2Array()
		_densify(poly, edge, pts)
		var my_holes: Array = []
		for h in holes:
			var hp: PackedVector2Array = h
			if CityLayout._bbox(hp).intersects(CityLayout._bbox(poly)):
				my_holes.append(hp)
				var cut: Array = Geometry2D.intersect_polygons(hp, poly)
				for c in cut:
					_densify(c, edge, pts)
		var bb := CityLayout._bbox(poly)
		var x := ceilf(bb.position.x / g) * g
		while x < bb.end.x:
			var z := ceilf(bb.position.y / g) * g
			while z < bb.end.y:
				var p := Vector2(x, z)
				if Geometry2D.is_point_in_polygon(p, poly) and not _in_any(p, my_holes):
					pts.append(p)
				z += g
			x += g
		if pts.size() < 3:
			continue
		var tri := Geometry2D.triangulate_delaunay(pts)
		var hs := PackedFloat32Array()
		hs.resize(pts.size())
		for i in pts.size():
			hs[i] = height.call(pts[i].x, pts[i].y)
		# Smooth shading: each point's normal is the area-weighted mean of
		# the triangles round it. (Flat per-triangle normals lit every facet
		# of a sloping junction differently – a hard-edged dark patch with a
		# crease across it.)
		var kept := PackedInt32Array()
		var vn := PackedVector3Array()
		vn.resize(pts.size())
		for k in range(0, tri.size(), 3):
			var a := pts[tri[k]]
			var b := pts[tri[k + 1]]
			var c := pts[tri[k + 2]]
			var m := (a + b + c) / 3.0
			if not Geometry2D.is_point_in_polygon(m, poly) or _in_any(m, my_holes):
				continue
			var A := Vector3(a.x, hs[tri[k]], a.y)
			var B := Vector3(b.x, hs[tri[k + 1]], b.y)
			var C := Vector3(c.x, hs[tri[k + 2]], c.y)
			var n := (B - A).cross(C - A)
			if n.y < 0.0:
				n = -n
			for j in 3:
				vn[tri[k + j]] += n
			kept.append(k)
		for k in kept:
			var ia := tri[k]
			var ib := tri[k + 1]
			var ic := tri[k + 2]
			var A := Vector3(pts[ia].x, hs[ia], pts[ia].y)
			var B := Vector3(pts[ib].x, hs[ib], pts[ib].y)
			var C := Vector3(pts[ic].x, hs[ic], pts[ic].y)
			if (B - A).cross(C - A).y < 0.0:
				var t := B
				B = C
				C = t
				var ti := ib
				ib = ic
				ic = ti
			_ground_tri_n(A, B, C, _up_normal(vn[ia]), _up_normal(vn[ib]), _up_normal(vn[ic]), col)


## A building's flat roof. UVs run from the roof's centre and UV2.x packs its
## half-extents (negative = "roof with extents"), so building.gdshader knows
## how far each pixel is from the parapet: grime and flashing along the edges,
## drains, a walkway – all without extra vertices.
## Warehouse roofs (style 3) add METAL_ROOF to the seed: ribbed metal sheeting.
func roof_top(x0: float, z0: float, x1: float, z1: float, y: float, col: Color, seed: float, style := -1.0) -> void:
	var cx := (x0 + x1) * 0.5
	var cz := (z0 + z1) * 0.5
	var hx := minf(floorf((x1 - x0) * 2.0), 4095.0)  # half-extent in ¼ m
	var hz := minf(floorf((z1 - z0) * 2.0), 4095.0)
	var i := verts.size()
	var a := Vector3(x0, y, z0)
	var b := Vector3(x1, y, z0)
	var c := Vector3(x1, y, z1)
	var d := Vector3(x0, y, z1)
	var n := Vector3.UP
	if _xf_on:
		a = xf * a
		b = xf * b
		c = xf * c
		d = xf * d
		n = xf.basis * n
	verts.append_array([a, b, c, d])
	normals.append_array([n, n, n, n])
	var cc := Color(col.r, col.g, col.b, KIND_ROOF / 8.0)
	colors.append_array([cc, cc, cc, cc])
	uvs.append_array([Vector2(x0 - cx, z0 - cz), Vector2(x1 - cx, z0 - cz), Vector2(x1 - cx, z1 - cz), Vector2(x0 - cx, z1 - cz)])
	var s2 := Vector2(-(1.0 + hx + hz * 4096.0), seed + (METAL_ROOF if style == 3.0 else 0.0))
	uv2s.append_array([s2, s2, s2, s2])
	indices.append_array([i, i + 1, i + 2, i, i + 2, i + 3])


static func _up_normal(n: Vector3) -> Vector3:
	return n.normalized() if n.length_squared() > 1e-10 else Vector3.UP


## _ground_tri with a normal per corner (smooth-shaded ground).
func _ground_tri_n(a: Vector3, b: Vector3, c: Vector3, na: Vector3, nb: Vector3, nc: Vector3, col: Color) -> void:
	var i := verts.size()
	verts.append_array([a, c, b])
	normals.append_array([na, nc, nb])
	var cc := Color(col.r, col.g, col.b, KIND_ROOF / 8.0)
	colors.append_array([cc, cc, cc])
	uvs.append_array([Vector2(a.x, a.z), Vector2(c.x, c.z), Vector2(b.x, b.z)])
	uv2s.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	indices.append_array([i, i + 1, i + 2])


## Upward-facing triangle with world-XZ UVs (ground shader), KIND_ROOF.
func _ground_tri(a: Vector3, b: Vector3, c: Vector3, n: Vector3, col: Color) -> void:
	# quad()'s convention is clockwise seen from the front; for a triangle,
	# emit a degenerate quad (a, c, b, b) in that order.
	var i := verts.size()
	verts.append_array([a, c, b])
	normals.append_array([n, n, n])
	var cc := Color(col.r, col.g, col.b, KIND_ROOF / 8.0)
	colors.append_array([cc, cc, cc])
	uvs.append_array([Vector2(a.x, a.z), Vector2(c.x, c.z), Vector2(b.x, b.z)])
	uv2s.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	indices.append_array([i, i + 1, i + 2])


static func _in_any(p: Vector2, polys: Array) -> bool:
	for q in polys:
		if Geometry2D.is_point_in_polygon(p, q):
			return true
	return false


## Appends the polygon's boundary, sampled every `step` m, to `out`.
static func _densify(poly: PackedVector2Array, step: float, out: PackedVector2Array) -> void:
	for i in poly.size():
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var n := maxi(1, ceili(a.distance_to(b) / step))
		for k in n:
			out.append(a.lerp(b, float(k) / n))


## Kerb (sloping blocks: pavement + KERB down to under the road) or
## retaining wall (terraces: from `level`) along a block ring, the pieces
## whose middle is inside `clip`. `inward` = the face looks into the ring
## (the esplanade's hole).
func _skirt(T: CityTerrain, layout: CityLayout, ring: PackedVector2Array, clip: Rect2, level: float, col: Color,
		sloping: bool, inward: bool) -> void:
	var ccw := not Geometry2D.is_polygon_clockwise(ring)
	for i in ring.size():
		var a := ring[i]
		var b := ring[(i + 1) % ring.size()]
		var L := a.distance_to(b)
		if L < 0.01:
			continue
		var d := (b - a) / L
		# Outward normal of a ccw ring (Geometry2D's orientation) is to the right of travel.
		var out := Vector2(d.y, -d.x) if ccw else Vector2(-d.y, d.x)
		if not Geometry2D.is_point_in_polygon((a + b) * 0.5 - out * 0.5, ring):
			out = -out  # (orientation convention guard)
		if inward:
			out = -out
		var n := maxi(1, ceili(L / KERB_STEP))
		for k in n:
			var p := a.lerp(b, float(k) / n)
			var q := a.lerp(b, float(k + 1) / n)
			if not clip.has_point((p + q) * 0.5):
				continue
			var yp := T.road_y(p.x, p.y)
			var yq := T.road_y(q.x, q.y)
			var tp := yp + CityTerrain.KERB if sloping else level
			var tq := yq + CityTerrain.KERB if sloping else level
			var N := Vector3(out.x, 0.0, out.y)
			var P0 := Vector3(p.x, tp, p.y)
			var Q0 := Vector3(q.x, tq, q.y)
			var P1 := Vector3(p.x, yp - 0.3, p.y)
			var Q1 := Vector3(q.x, yq - 0.3, q.y)
			var u0 := float(k) / n * L
			var u1 := float(k + 1) / n * L
			if (Q0 - P0).cross(P1 - P0).dot(N) < 0.0:  # (front = first triangle's cross against n, as top())
				quad(P0, Q0, Q1, P1, N, Vector2(u0, tp), Vector2(u1, tq), Vector2(u1, yq - 0.3), Vector2(u0, yp - 0.3),
					col, KIND_TRIM if sloping else KIND_WALL, 5, 0.42)
			else:
				quad(Q0, P0, P1, Q1, N, Vector2(u1, tq), Vector2(u0, tp), Vector2(u0, yp - 0.3), Vector2(u1, yq - 0.3),
					col, KIND_TRIM if sloping else KIND_WALL, 5, 0.42)


const SEA_WALL_LOW := -4.0   # m: sea walls run down under the water (drawn at -1.6)
## Openings in the esplanade railing (Rect2s, x/z): where a bridge leaves
## the coast (Skyport Island's, when a game builds it). Empty by default.
static var rail_gaps: Array = []
const RAIL_H := 1.1           # m: esplanade railing
const RAIL_T := 0.5


## The coast's edges (not the straight strait quay in the west), each as
## [a, b, outward normal (2-D)], in order round from the north-west corner.
## (Westbank's straight quay is on its EAST side, at FAR_SHORE: with only the
## Commercial Island's test every Westbank edge was dropped – no sea wall or
## apron anywhere round it, the esplanade slab ending in mid-air and the
## sea floor's 16 m cells showing through the water as a brown sawtooth.)
static func coast_edges(coast: PackedVector2Array, mainland := false) -> Array:
	var n := coast.size()
	var out: Array = []
	for i in n:
		var a := coast[i]
		var b := coast[(i + 1) % n]
		if not mainland and a.x < CityLayout.RIVER_EDGE + 0.5 and b.x < CityLayout.RIVER_EDGE + 0.5:
			continue  # the strait quay
		if mainland and a.x > CityLayout.FAR_SHORE - 0.5 and b.x > CityLayout.FAR_SHORE - 0.5:
			continue  # Westbank's strait quay
		var d := (b - a).normalized()
		var o := Vector2(d.y, -d.x)
		if Geometry2D.is_point_in_polygon((a + b) * 0.5 + o * 0.5, coast):
			o = -o
		out.append([a, b, o])
	return out


## Sea walls round the coast (drawn = collision): a quay wall where the land
## is low, the cliff's top course where it's high, with a stone railing.
func _coast(layout: CityLayout, clip: Rect2) -> void:
	var T := layout.terrain
	var rail := Color(0.3, 0.32, 0.33)
	for e in coast_edges(layout.coast, layout.is_mainland):
		var a: Vector2 = e[0]
		var b: Vector2 = e[1]
		var o: Vector2 = e[2]
		var n3 := Vector3(o.x, 0.0, o.y)
		var L := a.distance_to(b)
		var m := maxi(1, ceili(L / KERB_STEP))
		for k in m:
			var p := a.lerp(b, float(k) / m)
			var q := a.lerp(b, float(k + 1) / m)
			if not clip.has_point((p + q) * 0.5):
				continue
			var under := (p + q) * 0.5 + o * 1.5
			var joined := Landforms.enabled and Landforms.contains(under.x, under.y)
			var yp := T.road_y(p.x, p.y) + CityTerrain.KERB
			var yq := T.road_y(q.x, q.y) + CityTerrain.KERB
			var high := maxf(yp, yq) > 6.0
			var face := Color(0.47, 0.43, 0.38) if high else Color(0.45, 0.4, 0.34)
			var P0 := Vector3(p.x, yp, p.y)
			var Q0 := Vector3(q.x, yq, q.y)
			var P1 := Vector3(p.x, SEA_WALL_LOW, p.y)
			var Q1 := Vector3(q.x, SEA_WALL_LOW, q.y)
			_vface(P0, Q0, Q1, P1, n3, face, KIND_WALL)
			if joined:
				continue
			# Railing: a stone plinth just inside the edge riding the slope, an
			# iron balustrade on it (posts, mid and hand rails) – a promenade
			# edge you can see the sea through, not a 1.1 m blank wall.
			var gap := false
			for g: Rect2 in rail_gaps:
				if g.has_point((p + q) * 0.5):
					gap = true
			if gap:
				continue
			var pi := p - o * RAIL_T
			var qi := q - o * RAIL_T
			var up := Vector3(0, RAIL_PLINTH, 0)
			var Pi := Vector3(pi.x, yp, pi.y)
			var Qi := Vector3(qi.x, yq, qi.y)
			_vface(P0 + up, Q0 + up, Q0, P0, n3, rail, KIND_TRIM)
			_vface(Pi + up, Qi + up, Qi, Pi, -n3, rail, KIND_TRIM)
			var top := [Pi + up, Qi + up, Q0 + up, P0 + up]
			var tn: Vector3 = ((top[1] - top[0]) as Vector3).cross(top[3] - top[0])
			if tn.y > 0.0:
				top.reverse()
			quad(top[0], top[1], top[2], top[3], Vector3.UP, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO,
				rail.lightened(0.12), KIND_TRIM, 0, 0)
			var mid_p := (P0 + Pi) * 0.5
			var mid_q := (Q0 + Qi) * 0.5
			_iron_bar(mid_p + Vector3(0, RAIL_H - 0.03, 0), mid_q + Vector3(0, RAIL_H - 0.03, 0), n3, 0.07, 0.06)
			_iron_bar(mid_p + Vector3(0, RAIL_PLINTH + 0.3, 0), mid_q + Vector3(0, RAIL_PLINTH + 0.3, 0), n3, 0.035, 0.035)
			# Posts every half segment.
			for f: float in [0.0, 0.5]:
				var c := mid_p.lerp(mid_q, f)
				_iron_post(c + Vector3(0, RAIL_PLINTH, 0), RAIL_H - RAIL_PLINTH - 0.03, n3)


const RAIL_PLINTH := 0.5
const RAIL_IRON := Color(0.17, 0.2, 0.2)


## A horizontal iron bar from a to b (box: top and both sides).
func _iron_bar(a: Vector3, b: Vector3, n3: Vector3, w: float, h: float) -> void:
	var o := n3 * w * 0.5
	var d := Vector3(0, h, 0)
	_vface(a + o + d, b + o + d, b + o, a + o, n3, RAIL_IRON, KIND_TRIM)
	_vface(a - o + d, b - o + d, b - o, a - o, -n3, RAIL_IRON, KIND_TRIM)
	var tp := [a - o + d, b - o + d, b + o + d, a + o + d]
	var tn: Vector3 = ((tp[1] - tp[0]) as Vector3).cross(tp[3] - tp[0])
	if tn.y > 0.0:
		tp.reverse()
	quad(tp[0], tp[1], tp[2], tp[3], Vector3.UP, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, RAIL_IRON, KIND_TRIM, 0, 0)


## A square iron post of height h standing on c (four sides).
func _iron_post(c: Vector3, h: float, n3: Vector3) -> void:
	var t := Vector3(-n3.z, 0, n3.x) * 0.03
	var o := n3 * 0.03
	var up := Vector3(0, h, 0)
	_vface(c + o - t + up, c + o + t + up, c + o + t, c + o - t, n3, RAIL_IRON, KIND_TRIM)
	_vface(c - o + t + up, c - o - t + up, c - o - t, c - o + t, -n3, RAIL_IRON, KIND_TRIM)
	_vface(c + t + o + up, c + t - o + up, c + t - o, c + t + o, t.normalized(), RAIL_IRON, KIND_TRIM)
	_vface(c - t - o + up, c - t + o + up, c - t + o, c - t - o, -t.normalized(), RAIL_IRON, KIND_TRIM)


## A vertical face with the winding quad() wants for normal n.
func _vface(a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, col: Color, kind: float) -> void:
	if (b - a).cross(d - a).dot(n) > 0.0:
		quad(b, a, d, c, n, Vector2(b.x + b.z, b.y), Vector2(a.x + a.z, a.y), Vector2(d.x + d.z, d.y), Vector2(c.x + c.z, c.y),
			col, kind, 5, 0.3)
	else:
		quad(a, b, c, d, n, Vector2(a.x + a.z, a.y), Vector2(b.x + b.z, b.y), Vector2(c.x + c.z, c.y), Vector2(d.x + d.z, d.y),
			col, kind, 5, 0.3)


const SHORE_STEP := 8.0      # m between shoreline samples


## The shoreline: samples along the coast (not the strait quay) as
## [point on the sea wall, outward normal, arc length].
static func shore_samples(coast: PackedVector2Array, mainland := false) -> Array:
	var out: Array = []
	var s := 0.0
	var edges := coast_edges(coast, mainland)
	for ei in edges.size():
		var e: Array = edges[ei]
		var a: Vector2 = e[0]
		var b: Vector2 = e[1]
		var o: Vector2 = e[2]
		# Smooth normals across the joints.
		var prev: Vector2 = edges[ei - 1][2] if ei > 0 else o
		var L := a.distance_to(b)
		var k := maxi(1, ceili(L / SHORE_STEP))
		for i in k:
			var f := float(i) / k
			var nn := (prev.lerp(o, clampf(0.5 + f, 0.0, 1.0)) if i == 0 else o).normalized()
			out.append([a.lerp(b, f), nn, s + L * f])
		s += L
	if not edges.is_empty():
		out.append([edges[-1][1], edges[-1][2], s])
	return out


static func _snoise(x: float) -> float:
	var i := floorf(x)
	var f := x - i
	f = f * f * (3.0 - 2.0 * f)
	var a := fmod(sin(i * 127.1) * 43758.5453, 1.0)
	var b := fmod(sin((i + 1.0) * 127.1) * 43758.5453, 1.0)
	return lerpf(absf(a), absf(b), f)


## Profile across the apron at one shoreline sample: SHORE_ROWS [distance
## out, height] rows from the sea wall's foot to the sea bed, then the rock
## share. Three kinds of coast, blended:
##   * cliffs (high ground): the esplanade's top course, a short lip, then a
##     steep craggy face (~60°, jittered along the coast into buttresses and
##     gullies) down to a boulder foot just above the water, and a short
##     rocky shelf into deep water – not the old 100 m striped slope;
##   * low engineered coasts: rock armour piled against the sea wall;
##   * sand: the North Beach and the odd cove under a low sea wall.
## Every row is clamped to under half the open water in front of it (a
## narrow inlet or a headland close by): rows from facing shores never
## cross. The docks keep a plain quay wall.
const SHORE_ROWS := 8
const SEA_SURFACE := -1.6     # the drawn sea (CityWorld._build_water, SeaAndSky.SEA_Y)
static func shore_profile(layout: CityLayout, smp: Array) -> Array:
	var T := layout.terrain
	var p: Vector2 = smp[0]
	var nrm: Vector2 = smp[1]
	var s: float = smp[2]
	var H := T.road_y(p.x, p.y)
	var x_taper := smoothstep(CityLayout.RIVER_EDGE + 10.0, CityLayout.RIVER_EDGE + 90.0, p.x)
	var dock := 1.0 - smoothstep(500.0, 590.0, p.x) if p.y > 250.0 and p.x > 0.0 else 0.0
	if layout.is_mainland:  # (its straight quay faces east, onto the strait)
		x_taper = smoothstep(CityLayout.FAR_SHORE - 10.0, CityLayout.FAR_SHORE - 90.0, p.x)
	var n1 := _snoise(s / 70.0)
	var n2 := _snoise(s / 23.0 + 40.0)
	var amt := x_taper * (1.0 - dock)
	if SkyportIsland.over_bridge_shore(p.x, p.y):
		# Under a bridge's end: a plain quay wall, straight down into the
		# water (the abutment stands on it; an apron squeezed to nothing
		# left a 0.9 m lip of sand at the wall's foot).
		return [[0.0, -1.2], [0.3, -1.8], [0.6, -2.4], [0.9, -3.0], [1.2, -3.8], [1.5, -4.5], [1.8, -6.0], [2.1, -9.0], 0.0]
	# Low engineered coasts are rock armour, with sand only in the odd cove
	# where the shore noise peaks – and on the North Beach.
	var cove := smoothstep(0.66, 0.84, n1)
	var cliff := smoothstep(5.0, 14.0, H)
	var r := maxf(smoothstep(4.0, 9.0, H), 1.0 - cove)
	var w := (16.0 + 30.0 * n1 + 6.0 * n2) * amt
	var bk := 0.0 if layout.is_mainland else CoastLife.beach_k(p)
	if bk > 0.0:
		r *= 1.0 - bk
		var bt := clampf((p.x - CoastLife.BEACH_X.x) / (CoastLife.BEACH_X.y - CoastLife.BEACH_X.x), 0.0, 1.0)
		var crescent := 0.6 + 0.62 * sin(PI * pow(bt, 0.85)) + 0.1 * (n1 - 0.5)
		w = lerpf(w, CoastLife.BEACH_W * crescent + 6.0 * n2, bk)
	# (The sea is at -1.6: the water's edge about two thirds of the way out.)
	var sand := [[0.0, 0.9], [w * 0.06, 0.88], [w * 0.2, 0.72], [w * 0.4, 0.3], [w * 0.62, -0.6], [w * 0.8, -1.5],
		[w, -3.6], [w + 16.0 * amt, -9.0]]
	# (Jitter along the coast: one value per row, slow and fast.)
	var j := func(k: int) -> float: return (_snoise(s / 29.0 + k * 17.3) - 0.5) * 0.7 + (_snoise(s / 9.0 + k * 5.1) - 0.5) * 0.3
	# Rock armour against a low wall.
	var arm := [[0.0, H - 0.45], [1.3, H - 0.8], [3.2 + 0.8 * j.call(1), lerpf(H, 0.8, 0.45)], [5.6 + 1.2 * j.call(2), 0.7],
		[8.0 + 1.5 * j.call(3), -0.1], [11.0 + 1.5 * j.call(4), -1.3], [15.0 + 2.0 * j.call(5), -3.6], [24.0, -9.0]]
	# A cliff: the face's horizontal run is ~half its height (buttresses
	# stand out, gullies cut back), a boulder foot, a short rocky shelf.
	var F := H * (0.42 + 0.16 * n2)
	var foot := 7.0 + 9.0 * _snoise(s / 41.0 + 3.0)
	# Buttresses stand out and gullies cut back (the whole face moves).
	var bu := (_snoise(s / 17.0 + 8.0) - 0.5) * 0.7 + (_snoise(s / 6.0 + 2.0) - 0.5) * 0.3
	var clf := [[0.0, H - 0.6], [0.7 + 0.5 * j.call(6), H - 1.6 - 0.6 * absf(j.call(7))],
		[F * (0.2 + 0.24 * j.call(8) + 0.3 * bu), H * (0.76 + 0.12 * j.call(9))],
		[F * (0.46 + 0.3 * j.call(10) + 0.4 * bu), H * (0.48 + 0.14 * j.call(11))],
		[F * (0.78 + 0.25 * j.call(12) + 0.35 * bu), H * (0.2 + 0.08 * j.call(13)) + 0.8],
		[F * (1.0 + 0.2 * bu) + 2.5 + 2.0 * j.call(14), 1.1 + 0.8 * absf(j.call(15))],
		[F * (1.0 + 0.2 * bu) + foot, -1.0], [F * (1.0 + 0.2 * bu) + foot + 14.0, -9.0]]
	for k in range(1, SHORE_ROWS):
		clf[k][0] = maxf(float(clf[k][0]), float(clf[k - 1][0]) + 0.4)
	var rock: Array = []
	for k in SHORE_ROWS:
		rock.append([lerpf(arm[k][0], clf[k][0], cliff), lerpf(arm[k][1], clf[k][1], cliff)])
	var out: Array = []
	for k in SHORE_ROWS:
		out.append([lerpf(sand[k][0], rock[k][0], r) * amt, lerpf(sand[k][1], rock[k][1], r)])
	# Clamp the reach to under half the open water in front.
	out = fit_row(out, shore_reach(layout, p, nrm))
	out.append(r)
	return out


## A profile ([distance out, height] rows) fitted into `reach`: where the
## profile is already under water by then it stops there (a cove's floor
## stays shallow and meets the far side's), otherwise it's squeezed (a
## cliff gets steeper, never ends in mid-air).
static func fit_row(prof: Array, reach: float) -> Array:
	var ext: float = prof[-1][0]
	if ext <= reach or ext < 0.01:
		return prof
	var y_at := float(prof[-1][1])
	for k in prof.size() - 1:
		var a: Array = prof[k]
		var b: Array = prof[k + 1]
		if reach <= float(b[0]):
			y_at = lerpf(float(a[1]), float(b[1]), clampf((reach - float(a[0])) / maxf(float(b[0]) - float(a[0]), 0.01), 0.0, 1.0))
			break
	var out: Array = []
	if y_at < SEA_SURFACE - 0.6:
		for k in prof.size():
			var d: float = prof[k][0]
			out.append([minf(d, reach), float(prof[k][1]) if d <= reach else y_at])
	else:
		var sc := reach / ext
		for k in prof.size():
			out.append([float(prof[k][0]) * sc, prof[k][1]])
	return out


## How far a shore row may reach from p along n: under half the distance
## to the next land in that direction (own coast, a landform, another
## island), at most 160 m.
static func shore_reach(layout: CityLayout, p: Vector2, n: Vector2) -> float:
	var t := 4.0
	while t < 320.0:
		var q := p + n * t
		var hit := Geometry2D.is_point_in_polygon(q, layout.coast) or (Landforms.enabled and Landforms.contains(q.x, q.y)) \
			or SkyportIsland.contains(q.x, q.y)
		if hit:
			return t * 0.45
		t += 3.0 if t < 60.0 else 6.0
	return 160.0


## Every shoreline sample's rows (world points) and rock share, once per
## layout (CityWorld warms it on the main thread before chunks build; the
## worker threads only read it). [[samples], [rows], [rocky], [covered]] –
## covered: the stretch from this sample to the next lies under a landform
## (its own ground and shore bands take over there).
static func shore_rows(layout: CityLayout) -> Array:
	if not layout.shore_cache.is_empty():
		return layout.shore_cache
	var smp := shore_samples(layout.coast, layout.is_mainland)
	var rows: Array = []
	var rocky: Array = []
	var covered: Array = []
	for i in smp.size():
		var sm: Array = smp[i]
		var prof := shore_profile(layout, sm)
		var p: Vector2 = sm[0]
		var n: Vector2 = sm[1]
		rocky.append(prof.pop_back())
		var r: Array = []
		for k in prof.size():
			var d: float = prof[k][0]
			r.append(Vector3(p.x + n.x * d, prof[k][1], p.y + n.y * d))
		SeabedMesh.tuck(r)
		rows.append(r)
		var cov := false
		if Landforms.enabled and i + 1 < smp.size():
			var m: Vector2 = (p + (smp[i + 1][0] as Vector2)) * 0.5 + n * 1.5
			cov = Landforms.contains(m.x, m.y)
		covered.append(cov)
	var out := [smp, rows, rocky, covered]
	if Landforms.enabled == (not Landforms.forms().is_empty()):
		layout.shore_cache = out
	return out


## Where the shore meets the sea, for the foam (Shoreline): each uncovered
## stretch's waterline (its rows crossing the sea surface), plus the
## straight strait quay's wall.
static func waterline_edges(layout: CityLayout) -> Array:
	var sr := shore_rows(layout)
	var smp: Array = sr[0]
	var rows: Array = sr[1]
	var covered: Array = sr[3]
	var wl: Array = []
	var ok: Array = []
	for i in smp.size():
		var row: Array = rows[i]
		var q: Vector2 = smp[i][0]
		var found := false
		for j in row.size() - 1:
			var a: Vector3 = row[j]
			var b: Vector3 = row[j + 1]
			if a.y >= SEA_SURFACE and b.y < SEA_SURFACE:
				var v := a.lerp(b, (a.y - SEA_SURFACE) / maxf(a.y - b.y, 0.001))
				q = Vector2(v.x, v.z)
				found = true
				break
		wl.append(q)
		ok.append(found)
	var out: Array = []
	for i in smp.size() - 1:
		if covered[i] or not ok[i] or not ok[i + 1] or (wl[i] as Vector2).distance_to(wl[i + 1]) > SHORE_STEP * 2.5:
			continue
		out.append([wl[i], wl[i + 1], smp[i][1]])
	var x := CityLayout.FAR_SHORE if layout.is_mainland else CityLayout.RIVER_EDGE
	for e in Shoreline.polygon_edges(layout.coast):
		if absf((e[0] as Vector2).x - x) < 0.5 and absf((e[1] as Vector2).x - x) < 0.5:
			out.append(e)
	return out


## The shore rows at the sample nearest p (Landforms stitches its bands'
## ends to the city's here): [row (world points), rock share].
static func shore_row_at(layout: CityLayout, p: Vector2) -> Array:
	var sr := shore_rows(layout)
	var smp: Array = sr[0]
	if smp.is_empty():
		return [[], 1.0]
	var bi := 0
	var bd := INF
	for i in smp.size():
		var d := (smp[i][0] as Vector2).distance_squared_to(p)
		if d < bd:
			bd = d
			bi = i
	return [sr[1][bi], sr[2][bi]]


func _shore(layout: CityLayout, clip: Rect2) -> void:
	var sr := shore_rows(layout)
	var smp: Array = sr[0]
	var rows: Array = sr[1]
	var rocky: Array = sr[2]
	var covered: Array = sr[3]
	var rock := Color(0.23, 0.225, 0.225)
	var sand := Color(0.78, 0.7, 0.52)
	for i in smp.size() - 1:
		var A: Array = rows[i]
		var B: Array = rows[i + 1]
		var mid: Vector3 = (A[0] + B[0]) * 0.5
		if not clip.has_point(Vector2(mid.x, mid.z)):
			continue
		if covered[i]:
			continue  # (under a landform: its ground and shore take over)
		if (A[0] as Vector3).distance_to(B[0]) > SHORE_STEP * 1.6:
			continue  # (across a skipped straight quay)
		var ha := Vector2((A[-1] as Vector3).x - (A[0] as Vector3).x, (A[-1] as Vector3).z - (A[0] as Vector3).z)
		var hb := Vector2((B[-1] as Vector3).x - (B[0] as Vector3).x, (B[-1] as Vector3).z - (B[0] as Vector3).z)
		if ha.length() < 0.5 and hb.length() < 0.5:
			continue  # no apron here (docks quay)
		var ra: float = rocky[i]
		var rb: float = rocky[i + 1]
		var out_n := Vector3(smp[i][1].x, 0.0, smp[i][1].y)
		for k in A.size() - 1:
			var a: Vector3 = A[k]
			var b: Vector3 = B[k]
			var c: Vector3 = B[k + 1]
			var d: Vector3 = A[k + 1]
			# (Per vertex: rock fades into sand along the coast instead of
			# switching at one quad – the old straight cut across the beach.)
			var ca := sand.lerp(rock, smoothstep(0.35, 0.65, ra))
			var cb := sand.lerp(rock, smoothstep(0.35, 0.65, rb))
			var nn := (c - a).cross(b - d)
			if nn.length_squared() < 1e-8:
				nn = (c - a).cross(d - b)
			if nn.dot(Vector3.UP + out_n) < 0.0:
				var t := b
				b = d
				d = t
				nn = -nn
				quad_c(a, b, c, d, nn.normalized(), [ca, ca, cb, cb], KIND_SHORE)
			else:
				quad_c(a, b, c, d, nn.normalized(), [ca, cb, cb, ca], KIND_SHORE)


## A quad with a colour per corner (UV = world x/z; shore bands).
func quad_c(a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, cols: Array, kind: float) -> void:
	quad(a, b, c, d, n, Vector2(a.x, a.z), Vector2(b.x, b.z), Vector2(c.x, c.z), Vector2(d.x, d.z), cols[0], kind, 0, 0)
	var nv := verts.size()
	for k in 4:
		var cc: Color = cols[k]
		cc.a = colors[nv - 4 + k].a
		colors[nv - 4 + k] = cc


## The ground over `r`, dy above the road surface (CityTerrain.road_y): a
## grid through every junction line, at most `step` apart, so it matches
## road_y everywhere (collision is built from these very triangles).
func terrain_patch(T: CityTerrain, r: Rect2, dy: float, col: Color, step := GROUND_STEP) -> void:
	var xs := T.splits(r.position.x, r.end.x, T.xs, step)
	var zs := T.splits(r.position.y, r.end.y, T.zs, step)
	var row := PackedFloat32Array()
	row.resize(xs.size() * zs.size())
	for i in xs.size():
		for j in zs.size():
			row[i * zs.size() + j] = T.road_y(xs[i], zs[j]) + dy
	for i in xs.size() - 1:
		for j in zs.size() - 1:
			var x0 := xs[i]
			var x1 := xs[i + 1]
			var z0 := zs[j]
			var z1 := zs[j + 1]
			var a := Vector3(x0, row[i * zs.size() + j], z0)
			var b := Vector3(x1, row[(i + 1) * zs.size() + j], z0)
			var c := Vector3(x1, row[(i + 1) * zs.size() + j + 1], z1)
			var d := Vector3(x0, row[i * zs.size() + j + 1], z1)
			var n := (c - a).cross(b - d).normalized()
			if n.y < 0.0:
				n = -n
			quad(a, b, c, d, n, Vector2(x0, z0), Vector2(x1, z0), Vector2(x1, z1), Vector2(x0, z1), col, KIND_ROOF, 0, 0)


## Walls round a block (only the parts inside `clip`): from below the street
## up to the pavement – a kerb where the pavement follows the street
## (level = NAN), a retaining wall up to a terrace at `level`.
func terrain_skirt(T: CityTerrain, blk: Rect2, clip: Rect2, level: float, col: Color, step := GROUND_STEP) -> void:
	var x0 := blk.position.x
	var z0 := blk.position.y
	var x1 := blk.end.x
	var z1 := blk.end.y
	# Same corner order and outward normals as walls().
	var corners := [Vector2(x0, z1), Vector2(x1, z1), Vector2(x1, z0), Vector2(x0, z0)]
	var ns := [Vector3.BACK, Vector3.RIGHT, Vector3.FORWARD, Vector3.LEFT]
	for k in 4:
		var a: Vector2 = corners[k]
		var b: Vector2 = corners[(k + 1) % 4]
		var along_x := absf(a.y - b.y) < 0.01
		var lines := T.xs if along_x else T.zs
		var u0 := a.x if along_x else a.y
		var u1 := b.x if along_x else b.y
		var cuts := T.splits(minf(u0, u1), maxf(u0, u1), lines, step)
		if u0 > u1:
			cuts.reverse()
		for m in cuts.size() - 1:
			var p := Vector2(cuts[m], a.y) if along_x else Vector2(a.x, cuts[m])
			var q := Vector2(cuts[m + 1], a.y) if along_x else Vector2(a.x, cuts[m + 1])
			var mid := (p + q) * 0.5
			if not clip.has_point(mid):
				continue
			var yp := T.road_y(p.x, p.y)
			var yq := T.road_y(q.x, q.y)
			var tp := level if not is_nan(level) else yp + CityTerrain.KERB
			var tq := level if not is_nan(level) else yq + CityTerrain.KERB
			quad(Vector3(p.x, tp, p.y), Vector3(q.x, tq, q.y), Vector3(q.x, yq - 0.3, q.y), Vector3(p.x, yp - 0.3, p.y),
				ns[k], Vector2(cuts[m], tp), Vector2(cuts[m + 1], tq), Vector2(cuts[m + 1], yq - 0.3),
				Vector2(cuts[m], yp - 0.3), col, KIND_TRIM if is_nan(level) else KIND_WALL, 5, 0.42)


## All triangles, for a ConcavePolygonShape3D (collision = what's drawn).
func faces() -> PackedVector3Array:
	var out := PackedVector3Array()
	out.resize(indices.size())
	for i in indices.size():
		out[i] = verts[indices[i]]
	return out


func _inner_walls(r: Rect2, y0: float, y1: float, col: Color, kind := KIND_WALL) -> void:
	# Walls facing inward (towards the basin centre).
	var x0 := r.position.x
	var z0 := r.position.y
	var x1 := r.end.x
	var z1 := r.end.y
	var corners := [Vector2(x0, z0), Vector2(x1, z0), Vector2(x1, z1), Vector2(x0, z1)]
	var ns := [Vector3.BACK, Vector3.LEFT, Vector3.FORWARD, Vector3.RIGHT]
	for k in 4:
		var a: Vector2 = corners[k]
		var b: Vector2 = corners[(k + 1) % 4]
		var w := a.distance_to(b)
		quad(Vector3(a.x, y1, a.y), Vector3(b.x, y1, b.y), Vector3(b.x, y0, b.y), Vector3(a.x, y0, a.y), ns[k],
			Vector2(0, y1), Vector2(w, y1), Vector2(w, y0), Vector2(0, y0), col, kind, 3, 0.5)


func _add_shaped(b: Dictionary, detailed: bool, style: float, seed: float, col: Color, wall_kind: float,
		trim: Color, roof: Color, base: float, glassy: bool) -> void:
	var tiers: Array = b["tiers"]
	var light := int(b["shape"].get("segs", 0)) > 8  # curved plans: no stone courses (vertex cost)
	for i in tiers.size():
		var t: Array = tiers[i]
		var y0: float = t[4]
		var y1: float = t[5]
		var fp := footprint(b, t)
		var span := _window_band(y0, y1, base, int(style), seed)
		if span.x > y0 + 0.001:
			walls_poly(fp, y0, span.x, col, wall_kind, style + 40.0, seed, y0 - base)
		if span.y > span.x + 0.001:
			walls_poly(fp, span.x, span.y, col, wall_kind, style, seed, span.x - base)
		if y1 > span.y + 0.001:
			walls_poly(fp, span.y, y1, col, wall_kind, style + 40.0, seed, span.y - base)
		if _overhangs(tiers, i) or not _on_ground(b, t) and i == 0:
			cap_poly(fp, y0, col.darkened(0.25), KIND_TRIM, style, seed, false)
		if not detailed:
			cap_poly(fp, y1, roof, KIND_ROOF, style, seed, true, true)
			continue
		var o := cornice_out(b)
		var ch := cornice_h(b)
		var co := footprint(b, t, o)
		walls_poly(co, y1 - ch * 0.5, y1 + ch * 0.5, trim, KIND_TRIM, style, seed)
		cap_poly(co, y1 - ch * 0.5, trim, KIND_TRIM, style, seed, false)
		var ry := y1 + ch * 0.5
		cap_poly(co, ry, roof, KIND_ROOF, style, seed, true, true)
		# Parapet: outer face, inner face, top ring.
		var inner := offset_poly(co, -PARAPET_T)
		walls_poly(co, ry, ry + PARAPET, trim, KIND_TRIM, 0, 0)
		walls_poly(inner, ry, ry + PARAPET, trim.darkened(0.15), KIND_TRIM, 0, 0, -1.0, true)
		ring_poly(co, inner, ry + PARAPET, trim)
		if not glassy and not light:
			var repeat_height := 4.0 * facade_storey(int(style), seed)
			var ly := base + (floorf((y0 - base) / repeat_height) + 1.0) * repeat_height
			var lo := offset_poly(fp, LEDGE_OUT)
			while ly < y1 - 4.0:
				walls_poly(lo, ly, ly + 0.32, trim, KIND_TRIM, style, seed)
				ring_poly(lo, fp, ly, trim.darkened(0.25), false)
				ring_poly(lo, fp, ly + 0.32, trim.lightened(0.1))
				ly += repeat_height
		if _has_plinth(b, i):
			var pp := offset_poly(fp, PLINTH_OUT)
			walls_poly(pp, base, base + PLINTH_H, col.darkened(0.3), KIND_TRIM, style, seed)
			ring_poly(pp, fp, base + PLINTH_H, col.darkened(0.3))


# ------------------------------------------------------------ shaped towers
## Buildings with b["shape"] (CityLayout._shape_for) are not boxes: each
## tier's rect is the bounding box of a footprint with chamfered, rounded or
## notched corners, round drums or a flatiron prow. shape = {"c": [corner
## treatments for corners 0..3]}, corner = [kind, size as a fraction of the
## tier's short side]: kind 0 sharp, 1 chamfer, 2 round, 3 notch.
## Corners run (x0,z1) → (x1,z1) → (x1,z0) → (x0,z0), the order walls() uses
## (negative shoelace area; outward normal of edge d is (-d.y, d.x)).
const SHAPE_SHARP := 0
const SHAPE_CHAMFER := 1
const SHAPE_ROUND := 2
const SHAPE_NOTCH := 3
const ARC_SEGS := 5          # per quarter circle (18° steps: smooth-shaded)
const SMOOTH_TURN := 0.55    # rad: vertices turning less than this shade smooth


static func shaped(b: Dictionary) -> bool:
	return b.has("shape") and b["kind"] == "normal"


## The footprint of one tier (building-local xz), in walls() order.
static func footprint(b: Dictionary, t: Array, grow := 0.0) -> PackedVector2Array:
	var x0: float = float(t[0]) - grow
	var z0: float = float(t[1]) - grow
	var x1: float = float(t[2]) + grow
	var z1: float = float(t[3]) + grow
	var cs := [Vector2(x0, z1), Vector2(x1, z1), Vector2(x1, z0), Vector2(x0, z0)]
	var short := minf(float(t[2]) - float(t[0]), float(t[3]) - float(t[1]))
	var spec: Array = b["shape"]["c"]
	var out := PackedVector2Array()
	for k in 4:
		var p: Vector2 = cs[k]
		var din: Vector2 = (p - (cs[(k + 3) % 4] as Vector2)).normalized()
		var dout: Vector2 = ((cs[(k + 1) % 4] as Vector2) - p).normalized()
		var kind: int = spec[k][0]
		var s: float = float(spec[k][1]) * short
		if kind == SHAPE_ROUND:
			s = minf(s + grow, short * 0.5 + grow - 0.001)
		elif kind == SHAPE_CHAMFER:
			s += grow * 0.414  # (keeps an outset chamfer parallel)
		match kind:
			SHAPE_CHAMFER:
				out.append(p - din * s)
				out.append(p + dout * s)
			SHAPE_ROUND:
				var c := p - din * s + dout * s
				var a0 := (-dout).angle()  # from the centre back to the incoming edge
				var a1 := din.angle()
				var da := wrapf(a1 - a0, -PI, PI)
				for i in ARC_SEGS + 1:
					var a := a0 + da * i / float(ARC_SEGS)
					out.append(c + Vector2.from_angle(a) * s)
			SHAPE_NOTCH:
				# A square bite out of the corner (an L / stepped plan); the
				# inner corner moves with the outset, so cornices follow it.
				var sn := s - grow * 2.0
				out.append(p - din * sn)
				out.append(p - din * sn + dout * sn)
				out.append(p + dout * sn)
			_:
				out.append(p)
	# Drop doubled points (a drum's arcs meet mid-face).
	var clean := PackedVector2Array()
	for q in out:
		if clean.is_empty() or q.distance_to(clean[-1]) > 0.02:
			clean.append(q)
	if clean.size() > 2 and clean[0].distance_to(clean[-1]) < 0.02:
		clean.remove_at(clean.size() - 1)
	return clean


## Mitre offset (d > 0 outward) keeping the vertex count (rings pair up).
static func offset_poly(pts: PackedVector2Array, d: float) -> PackedVector2Array:
	var n := pts.size()
	var out := PackedVector2Array()
	out.resize(n)
	for i in n:
		var a := pts[(i + n - 1) % n]
		var p := pts[i]
		var c := pts[(i + 1) % n]
		var e0 := (p - a).normalized()
		var e1 := (c - p).normalized()
		var n0 := Vector2(-e0.y, e0.x)
		var n1 := Vector2(-e1.y, e1.x)
		var m := (n0 + n1)
		if m.length_squared() < 1e-6:
			m = n0
		m = m.normalized()
		var k := maxf(m.dot(n0), 0.35)
		out[i] = p + m * (d / k)
	return out


## Walls round a footprint. Straight runs between sharp turns are faces
## (UV2 0..1 across each, like walls()); curved runs shade smooth.
func walls_poly(pts: PackedVector2Array, y0: float, y1: float, col: Color, kind: float, style: float,
		seed: float, uv_y0 := -1.0, inward := false) -> void:
	var n := pts.size()
	if n < 3:
		return
	var vy0 := y0 if uv_y0 < 0.0 else uv_y0
	var vy1 := vy0 + (y1 - y0)
	var en: Array[Vector2] = []  # outward normal of edge i (pts[i] → pts[i+1])
	var el: Array[float] = []
	for i in n:
		var d := pts[(i + 1) % n] - pts[i]
		el.append(d.length())
		var nn := Vector2(-d.y, d.x).normalized()
		en.append(-nn if inward else nn)
	# A vertex is a crease when the edges either side turn sharply there.
	var crease: Array[bool] = []
	var any := false
	for i in n:
		var turn := absf(en[(i + n - 1) % n].angle_to(en[i]))
		crease.append(turn > SMOOTH_TURN)
		any = any or crease[i]
	var start := 0
	if any:
		while not crease[start]:
			start += 1
	var u := 0.0
	var i := start
	var done := 0
	while done < n:
		# One face: edges from a crease to the next crease.
		var run: Array[int] = []
		var j := i
		while true:
			run.append(j)
			j = (j + 1) % n
			if crease[j] or j == start or run.size() >= n:
				break
		var L := 0.0
		for e in run:
			L += el[e]
		var acc := 0.0
		for e in run:
			var a := pts[e]
			var b := pts[(e + 1) % n]
			var na := en[e]
			var nb := en[e]
			if not crease[e]:
				na = (en[(e + n - 1) % n] + en[e]).normalized()
			if not crease[(e + 1) % n]:
				nb = (en[e] + en[(e + 1) % n]).normalized()
			var w := el[e]
			var t0 := acc / maxf(L, 0.001)
			var t1 := (acc + w) / maxf(L, 0.001)
			var A := Vector3(a.x, y1, a.y)
			var B := Vector3(b.x, y1, b.y)
			var C := Vector3(b.x, y0, b.y)
			var D := Vector3(a.x, y0, a.y)
			if inward:
				_quad_n(B, A, D, C, Vector3(nb.x, 0, nb.y), Vector3(na.x, 0, na.y),
					Vector2(u + w, vy1), Vector2(u, vy1), Vector2(u, vy0), Vector2(u + w, vy0), col, kind, style, seed)
			else:
				_quad_n(A, B, C, D, Vector3(na.x, 0, na.y), Vector3(nb.x, 0, nb.y),
					Vector2(u, vy1), Vector2(u + w, vy1), Vector2(u + w, vy0), Vector2(u, vy0), col, kind, style, seed)
			var wy := floorf(L * 4.0) + (floorf(seed * 256.0) + 0.5) / 256.0
			var m := uv2s.size()
			var ta := minf(t0, 0.999)
			var tb := minf(t1, 0.999)
			if inward:
				uv2s[m - 4] = Vector2(style + tb, wy)
				uv2s[m - 3] = Vector2(style + ta, wy)
				uv2s[m - 2] = Vector2(style + ta, wy)
				uv2s[m - 1] = Vector2(style + tb, wy)
			else:
				uv2s[m - 4] = Vector2(style + ta, wy)
				uv2s[m - 3] = Vector2(style + tb, wy)
				uv2s[m - 2] = Vector2(style + tb, wy)
				uv2s[m - 1] = Vector2(style + ta, wy)
			acc += w
			u += w
		done += run.size()
		i = j


## A quad whose left edge (a, d) and right edge (b, c) carry their own normals.
func _quad_n(a: Vector3, b: Vector3, c: Vector3, d: Vector3, na: Vector3, nb: Vector3, ua: Vector2, ub: Vector2,
		uc: Vector2, ud: Vector2, col: Color, kind: float, style: float, seed: float) -> void:
	if _xf_on:
		a = xf * a
		b = xf * b
		c = xf * c
		d = xf * d
		na = xf.basis * na
		nb = xf.basis * nb
	var i := verts.size()
	verts.append_array([a, b, c, d])
	normals.append_array([na, nb, nb, na])
	var cc := Color(col.r, col.g, col.b, kind / 8.0)
	colors.append_array([cc, cc, cc, cc])
	uvs.append_array([ua, ub, uc, ud])
	var s2 := Vector2(style, seed)
	uv2s.append_array([s2, s2, s2, s2])
	indices.append_array([i, i + 1, i + 2, i, i + 2, i + 3])


## Flat cap over (up) or under (down) a footprint, triangulated (L plans are
## concave). Roofs pack the bounding half-extents like roof_top().
func cap_poly(pts: PackedVector2Array, y: float, col: Color, kind: float, style: float, seed: float, up := true,
		roof := false) -> void:
	var tri := Geometry2D.triangulate_polygon(pts)
	if tri.is_empty():
		return
	var lo := pts[0]
	var hi := pts[0]
	for p in pts:
		lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
		hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
	var c := (lo + hi) * 0.5
	var s2 := Vector2(style, seed)
	if roof:
		var hx := minf(floorf((hi.x - lo.x) * 2.0), 4095.0)
		var hz := minf(floorf((hi.y - lo.y) * 2.0), 4095.0)
		s2 = Vector2(-(1.0 + hx + hz * 4096.0), seed + (METAL_ROOF if style == 3.0 else 0.0))
		kind = KIND_ROOF
	var nrm := Vector3.UP if up else Vector3.DOWN
	var nw := xf.basis * nrm if _xf_on else nrm
	var cc := Color(col.r, col.g, col.b, kind / 8.0)
	var base := verts.size()
	for p in pts:
		var v := Vector3(p.x, y, p.y)
		verts.append(xf * v if _xf_on else v)
		normals.append(nw)
		colors.append(cc)
		uvs.append(p - c if roof else p)
		uv2s.append(s2)
	for k in range(0, tri.size(), 3):
		var ia := tri[k]
		var ib := tri[k + 1]
		var ic := tri[k + 2]
		var pa := Vector3(pts[ia].x, y, pts[ia].y)
		var pb := Vector3(pts[ib].x, y, pts[ib].y)
		var pc := Vector3(pts[ic].x, y, pts[ic].y)
		# Godot's front faces wind clockwise: pick the order that faces nrm.
		if (pb - pa).cross(pc - pa).dot(nrm) > 0.0:
			indices.append_array([base + ia, base + ic, base + ib])
		else:
			indices.append_array([base + ia, base + ib, base + ic])


## Horizontal ring between two footprints with the same vertex count.
func ring_poly(outer: PackedVector2Array, inner: PackedVector2Array, y: float, col: Color, up := true) -> void:
	var n := outer.size()
	var nrm := Vector3.UP if up else Vector3.DOWN
	for i in n:
		var j := (i + 1) % n
		var a := Vector3(outer[i].x, y, outer[i].y)
		var b := Vector3(outer[j].x, y, outer[j].y)
		var c := Vector3(inner[j].x, y, inner[j].y)
		var d := Vector3(inner[i].x, y, inner[i].y)
		_tri(a, b, c, nrm, col)
		_tri(a, c, d, nrm, col)


## Collision for shaped buildings: one convex prism per convex piece of each
## tier's footprint (walls, the cornice/roof slab, the plinth), exactly the
## drawn faces – no stair-steps for the rope to catch on. Points are in the
## building's frame (CityWorld applies its rotation).
static func collision_hulls(b: Dictionary) -> Array[PackedVector3Array]:
	var out: Array[PackedVector3Array] = []
	if not shaped(b):
		if _has_pitched_roof(b):
			var tier: Array = b["tiers"][0]
			var eave := float(tier[5]) + cornice_h(b) * 0.5
			out.append(BuildingMesher.new()._pitched_roof(b, tier, eave, cornice_out(b), Color.WHITE, Color.WHITE, false, true))
		return out
	var o := cornice_out(b)
	var ch := cornice_h(b)
	var tiers: Array = b["tiers"]
	for i in tiers.size():
		var t: Array = tiers[i]
		var y1: float = t[5]
		_hulls_of(footprint(b, t), t[4], y1 - ch * 0.5, out)
		_hulls_of(footprint(b, t, o), y1 - ch * 0.5, y1 + ch * 0.5, out)
		if _has_plinth(b, i):
			_hulls_of(footprint(b, t, PLINTH_OUT), base_of(b), base_of(b) + PLINTH_H, out)
	return out


static func _hulls_of(fp: PackedVector2Array, y0: float, y1: float, out: Array[PackedVector3Array]) -> void:
	var parts: Array = [fp]
	if not _convex(fp):
		parts = Geometry2D.decompose_polygon_in_convex(fp)
	for part: PackedVector2Array in parts:
		var pts := PackedVector3Array()
		for v in part:
			pts.append(Vector3(v.x, y0, v.y))
			pts.append(Vector3(v.x, y1, v.y))
		out.append(pts)


static func _convex(p: PackedVector2Array) -> bool:
	var n := p.size()
	var sgn := 0.0
	for i in n:
		var a := p[(i + 1) % n] - p[i]
		var b := p[(i + 2) % n] - p[(i + 1) % n]
		var c := a.cross(b)
		if absf(c) < 1e-6:
			continue
		if sgn == 0.0:
			sgn = signf(c)
		elif signf(c) != sgn:
			return false
	return true


## (Old) collision for a shaped tier: vertical slices along x, each the footprint's
## z-extent there (exact on straight runs, within ~0.4 m on curves and
## chamfers). Notched plans give two intervals in a slice.
static func shape_boxes(pts: PackedVector2Array, y0: float, y1: float) -> Array[AABB]:
	var out: Array[AABB] = []
	var xs: Array[float] = []
	for p in pts:
		xs.append(p.x)
	xs.sort()
	var cuts: Array[float] = [xs[0]]
	for x in xs:
		if x - cuts[-1] > 0.05:
			cuts.append(x)
	var edges: Array[float] = []
	for k in cuts.size() - 1:
		var a: float = cuts[k]
		var b: float = cuts[k + 1]
		var za := _span_at(pts, a + 0.01)
		var zb := _span_at(pts, b - 0.01)
		var flat := za.size() == zb.size()
		if flat:
			for q in za.size():
				flat = flat and absf(za[q] - zb[q]) < 0.05
		var steps := 1 if flat else maxi(1, ceili((b - a) / 1.6))
		for s in steps:
			edges.append(lerpf(a, b, s / float(steps)))
	edges.append(cuts[-1])
	for k in edges.size() - 1:
		var a := edges[k]
		var b := edges[k + 1]
		var zs := _span_at(pts, (a + b) * 0.5)
		for q in range(0, zs.size() - 1, 2):
			out.append(AABB(Vector3(a, y0, zs[q]), Vector3(b - a, y1 - y0, zs[q + 1] - zs[q])))
	return out


## Sorted z where the vertical line x crosses the footprint's edges.
static func _span_at(pts: PackedVector2Array, x: float) -> Array[float]:
	var zs: Array[float] = []
	var n := pts.size()
	for i in n:
		var a := pts[i]
		var b := pts[(i + 1) % n]
		if (a.x <= x and b.x > x) or (b.x <= x and a.x > x):
			zs.append(lerpf(a.y, b.y, (x - a.x) / (b.x - a.x)))
	zs.sort()
	return zs
