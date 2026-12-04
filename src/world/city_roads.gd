class_name CityRoads
extends RefCounted
## The island's road network: not a grid.
##
##   * The island outline is organic (noisy rounded coast; the west side is the
##     straight quay along the strait, where the bridge lands, with a wide
##     promenade for the waterfront viaduct and the bridge anchorage).
##   * A coastal ring road runs inside the esplanade.
##   * Boulevards: hand-placed control points smoothed into curves – the Grand
##     Diagonal from the bridge up to the cathedral, the Central Spine, Valley
##     Road along the railway, Heights Road, the Old Town Crescent and the
##     Inner Ring round the business district. Roundabouts where they cross.
##   * Every region between them is carved into blocks by recursive street
##     cuts, each district with its own character: a slightly skewed grid in
##     the CBD, a differently angled one in midtown, long quay-aligned blocks
##     in the docks, winding lanes and small irregular blocks in the Old Town.
##     Cuts end at the streets they meet (T-junctions) and never cross a
##     reserved footprint (landmarks, set pieces).
##
## Output (all 2-D, x/z metres):
##   coast       PackedVector2Array  island outline (sea wall), counter-clockwise
##   roads       Array of {pts, w, kind: "ring"|"major"|"minor", name, id}
##   roundabouts Array of {c: Vector2, r: float (centre-line radius), w: float}
##   blocks      Array of {poly, district, kind: "block"|"plaza"|"green"}
##   field       baked road field (see bake_field)

const ESPLANADE := 18.0
const WEST_PROMENADE := 40.0   # the strait quay: viaduct, bridge anchorage, jetty
const RING_W := 22.0
const MAJOR_W := 26.0
const ROUNDABOUT_R := 24.0
const SAMPLE := 6.0           # m between smoothed curve points
const MIN_LOT := 22.0

## Per-district street character: base angle (deg), angle jitter (deg),
## target block area (m²), street width, bend (0 = straight cuts).
const STYLE := {
	"cbd": {"angle": 8.0, "jitter": 2.0, "area": 7000.0, "w": 16.0, "bend": 0.0},
	"midtown": {"angle": -14.0, "jitter": 5.0, "area": 7600.0, "w": 16.0, "bend": 0.03},
	"waterfront": {"angle": 0.0, "jitter": 4.0, "area": 6400.0, "w": 16.0, "bend": 0.02},
	"docks": {"angle": 0.0, "jitter": 0.0, "area": 9500.0, "w": 18.0, "bend": 0.0},
	"georgian": {"angle": 28.0, "jitter": 18.0, "area": 4600.0, "w": 13.0, "bend": 0.07},
	"suburb": {"angle": 12.0, "jitter": 14.0, "area": 5200.0, "w": 13.0, "bend": 0.06},
}

var seed := 1207
var district_of: Callable    # (x, z) -> String
var bounds := Rect2(30.0, -656.0, 1000.0, 1271.0)
var reserved: Array = []     # PackedVector2Array footprints cuts must not cross
var coast := PackedVector2Array()
var roads: Array = []
var roundabouts: Array = []
var blocks: Array = []
var by_name := {}            # name -> road dict
## Another land (the mainland): its own boulevards (name -> control points)
## instead of the island's, and no inner ring when inner_radius is 0.
var custom_majors := {}
var inner_radius := 245.0
## Set by mirror_x(): the straight quay is then the east edge.
var mirrored := false
## Coast landforms: "island" (the city) or "westbank" (the mainland: rounder,
## deeper bays and capes, so it doesn't read as a rectangle).
var landform := "island"


func generate(p_seed: int, p_district: Callable, p_bounds: Rect2, p_reserved: Array = []) -> CityRoads:
	seed = p_seed
	district_of = p_district
	bounds = p_bounds
	reserved = p_reserved
	_coast()
	var inner := _ring()
	var majors := _majors()
	_roundabouts(majors)
	# Regions: the land inside the ring road minus every boulevard and roundabout.
	var regions: Array = [inner]
	for m in majors:
		if m.get("loop", false):
			# A closed boulevard: keep what's inside it as well as outside.
			var lp: PackedVector2Array = m["pts"].slice(0, m["pts"].size() - 1)
			var outer: PackedVector2Array = Geometry2D.offset_polygon(lp, m["w"] * 0.5)[0]
			var hole: PackedVector2Array = Geometry2D.offset_polygon(lp, -m["w"] * 0.5)[0]
			var next: Array = _clip_all(regions, outer)
			for r in regions:
				for q in Geometry2D.intersect_polygons(r, hole):
					if not Geometry2D.is_polygon_clockwise(q):
						next.append(q)
			regions = next
		else:
			regions = _clip_all(regions, _buffer(m["pts"], m["w"] * 0.5))
	for rb in roundabouts:
		regions = _clip_all(regions, _circle(rb["c"], float(rb["r"]) + float(rb["w"]) * 0.5, 28))
	for rb in roundabouts:
		blocks.append({"poly": _circle(rb["c"], float(rb["r"]) - float(rb["w"]) * 0.5, 20), "district": _dist(rb["c"]),
			"kind": "green"})
	for r in regions:
		_split(r, 0)
	for i in roads.size():
		roads[i]["id"] = i
		if roads[i].has("name"):
			by_name[roads[i]["name"]] = roads[i]
	district_of = Callable()  # Generation is done. Release the layout callback.
	return self


# ------------------------------------------------------------------ coast
func _coast() -> void:
	# A rounded, noisy outline inside `bounds`; the west edge stays straight
	# (the strait quay). The path runs north edge west→east, round the NE
	# corner, down the east edge, round the SE corner, south edge east→west.
	var b := bounds
	var wb := landform == "westbank"
	var R := 150.0 if not wb else minf(b.size.x, b.size.y) * 0.44
	var amp := 8.0 if not wb else 16.0
	var noise := func(s: float) -> float:
		return (_vn(s / 160.0 + 3.0) - 0.5) * 2.0 * 0.7 + (_vn(s / 55.0 + 11.0) - 0.5) * 2.0 * 0.3
	var path: Array = [Vector2(b.position.x, b.position.y)]
	_arc(path, Vector2(b.end.x - R, b.position.y + R), R, -PI * 0.5, 0.0)
	_arc(path, Vector2(b.end.x - R, b.end.y - R), R, 0.0, PI * 0.5)
	path.append(Vector2(b.position.x, b.end.y))
	var s := 0.0
	var pts := PackedVector2Array()
	for i in path.size() - 1:
		var a: Vector2 = path[i]
		var c: Vector2 = path[i + 1]
		var L := a.distance_to(c)
		var k := maxi(1, ceili(L / 12.0))
		var t := (c - a).normalized()
		var out := Vector2(t.y, -t.x)
		for j in k:
			var p := a.lerp(c, float(j) / k)
			var taper := smoothstep(b.position.x, b.position.x + 160.0, p.x)
			# Broad landforms, with small erosion detail instead of a noisy rectangle.
			# Normalised coordinates also fit the smaller mirrored Westbank.
			var u := (p.x - b.position.x) / b.size.x
			var v := (p.y - b.position.y) / b.size.y
			var north_bay := -64.0 * exp(-pow((u - 0.48) / 0.19, 2.0)) * pow(1.0 - v, 6.0)
			var east_bay := -72.0 * exp(-pow((v - 0.66) / 0.16, 2.0)) * pow(u, 8.0)
			var headland := 38.0 * exp(-pow((v - 0.26) / 0.19, 2.0)) * pow(u, 8.0)
			var shore := north_bay + east_bay + headland
			if wb:
				# Westbank: a deep bay on the far coast, a cove and a cape on
				# the north, a long inlet in the south and a southern point.
				shore = -175.0 * exp(-pow((v - 0.36) / 0.12, 2.0)) * pow(u, 5.0) \
					+ 70.0 * exp(-pow((v - 0.72) / 0.1, 2.0)) * pow(u, 5.0) \
					- 95.0 * exp(-pow((u - 0.34) / 0.1, 2.0)) * pow(1.0 - v, 7.0) \
					+ 45.0 * exp(-pow((u - 0.72) / 0.08, 2.0)) * pow(1.0 - v, 7.0) \
					- 120.0 * exp(-pow((u - 0.58) / 0.07, 2.0)) * pow(v, 7.0) \
					+ 40.0 * exp(-pow((u - 0.25) / 0.08, 2.0)) * pow(v, 7.0)
			pts.append(p + out * (shore + float(noise.call(s + L * j / k)) * amp) * taper)
		s += L
	pts.append(path[-1])
	coast = pts
	if Geometry2D.is_polygon_clockwise(coast):
		coast.reverse()


func _arc(path: Array, c: Vector2, r: float, a0: float, a1: float) -> void:
	for i in 9:
		var a := lerpf(a0, a1, i / 8.0)
		path.append(c + Vector2(cos(a), sin(a)) * r)


## The coast with the west quay moved in by the extra promenade width (what
## the ring road follows).
func _ring_coast() -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in coast:
		if mirrored:
			out.append(Vector2(p.x - (WEST_PROMENADE - ESPLANADE), p.y) if p.x > bounds.end.x - 0.5 else p)
		else:
			out.append(Vector2(p.x + WEST_PROMENADE - ESPLANADE, p.y) if p.x < bounds.position.x + 0.5 else p)
	return out


## The ring road round the coast; returns the land inside it.
func _ring() -> PackedVector2Array:
	var rc := _ring_coast()
	var line: PackedVector2Array = Geometry2D.offset_polygon(rc, -(ESPLANADE + RING_W * 0.5))[0]
	line = _ccw(line)
	line.append(line[0])
	roads.append({"pts": line, "w": RING_W, "kind": "ring", "name": "ring", "loop": true})
	return Geometry2D.offset_polygon(rc, -(ESPLANADE + RING_W))[0]


# ------------------------------------------------------------ boulevards
func _majors() -> Array:
	var b := bounds
	var E := b.end.x + 60.0
	var N := b.position.y - 60.0
	var S := b.end.y + 60.0
	var W := b.position.x - 40.0
	var defs := {
		# Grand Diagonal: bridge landing → CBD → past the cathedral to the Heights.
		"diagonal": [Vector2(W, -17), Vector2(200, -22), Vector2(390, -100), Vector2(560, -215), Vector2(710, -300),
			Vector2(850, -300), Vector2(E, -330)],
		# Central Spine, north coast to south coast, a long S.
		"spine": [Vector2(470, N), Vector2(500, -440), Vector2(540, -230), Vector2(595, 10), Vector2(650, 230),
			Vector2(625, 440), Vector2(590, S)],
		# Valley Road along the railway valley, docks to the east coast.
		"valley": [Vector2(W, 372), Vector2(250, 366), Vector2(470, 385), Vector2(700, 360), Vector2(880, 330),
			Vector2(E, 300)],
		# Heights Road: from the spine up and round to the east coast.
		"heights": [Vector2(595, 10), Vector2(720, -40), Vector2(860, -60), Vector2(E, -20)],
		# Old Town Crescent: a long curve through the north.
		"crescent": [Vector2(W, -470), Vector2(200, -500), Vector2(330, -560), Vector2(470, N)],
	}
	if not custom_majors.is_empty():
		defs = custom_majors
	var out: Array = []
	for name in defs:
		var pts := _smooth(PackedVector2Array(defs[name]))
		roads.append({"pts": pts, "w": MAJOR_W, "kind": "major", "name": name})
		out.append({"pts": pts, "w": MAJOR_W})
	if inner_radius <= 0.0:
		return out
	# Inner Ring round the business district: a closed, slightly irregular loop.
	var c := Vector2(560.0, -160.0)
	var cp := PackedVector2Array()
	for i in 10:
		var a := TAU * i / 10.0
		var r := 245.0 + (_vn(i * 0.9 + 4.0) - 0.5) * 50.0
		cp.append(c + Vector2(cos(a) * r * 1.05, sin(a) * r * 0.92))
	var loop := _smooth_closed(cp)
	roads.append({"pts": loop, "w": MAJOR_W - 4.0, "kind": "major", "name": "inner", "loop": true})
	out.append({"pts": loop, "w": MAJOR_W - 4.0, "loop": true})
	return out


## Reflects the whole plan in the vertical line x = axis_sum / 2 (so the
## straight quay, generated in the west, faces east), keeping polygons
## counter-clockwise. Call before bake_field().
func mirror_x(axis_sum: float) -> void:
	mirrored = true
	coast = _mirror_poly(coast, axis_sum)
	for r in roads:
		var pts := PackedVector2Array()
		for q in r["pts"]:
			pts.append(Vector2(axis_sum - q.x, q.y))
		r["pts"] = pts
	for rb in roundabouts:
		rb["c"] = Vector2(axis_sum - rb["c"].x, rb["c"].y)
	for b in blocks:
		b["poly"] = _mirror_poly(b["poly"], axis_sum)
	bounds = Rect2(axis_sum - bounds.end.x, bounds.position.y, bounds.size.x, bounds.size.y)


static func _mirror_poly(p: PackedVector2Array, axis_sum: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	for q in p:
		out.append(Vector2(axis_sum - q.x, q.y))
	out.reverse()
	return out


func _roundabouts(majors: Array) -> void:
	var land := Geometry2D.offset_polygon(coast, -110.0)[0]
	for i in majors.size():
		for j in range(i + 1, majors.size()):
			for p in _crossings(majors[i]["pts"], majors[j]["pts"]):
				var near := false
				for rb in roundabouts:
					if (rb["c"] as Vector2).distance_to(p) < 130.0:
						near = true
				if not near and Geometry2D.is_point_in_polygon(p, land):
					roundabouts.append({"c": p, "r": ROUNDABOUT_R, "w": MAJOR_W - 6.0})
	for rb in roundabouts:
		var ring := _circle(rb["c"], rb["r"], 28)
		ring.append(ring[0])
		roads.append({"pts": ring, "w": rb["w"], "kind": "major", "loop": true, "ring": true})


# ---------------------------------------------------------------- blocks
func _split(poly: PackedVector2Array, depth: int) -> void:
	var area := _area(poly)
	if area < 40.0:
		return
	var c := _centroid(poly)
	var dist := _dist(c)
	var st: Dictionary = STYLE.get(dist, STYLE["midtown"])
	var brng := RandomNumberGenerator.new()
	brng.seed = hash(Vector3i(int(c.x * 4.0), int(c.y * 4.0), depth)) ^ seed
	var target: float = st["area"] * brng.randf_range(0.75, 1.3)
	var w: float = st["w"]
	var theta := deg_to_rad(float(st["angle"]) + brng.randf_range(-1.0, 1.0) * float(st["jitter"]))
	var d := Vector2(cos(theta), sin(theta))
	var n := Vector2(-d.y, d.x)
	var ext_d := _extent(poly, d)
	var ext_n := _extent(poly, n)
	var Ld := ext_d.y - ext_d.x
	var Ln := ext_n.y - ext_n.x
	if area < target or depth > 9 or minf(Ld, Ln) < 2.0 * MIN_LOT + w and maxf(Ld, Ln) < 2.6 * MIN_LOT + w:
		_emit(poly, dist, area)
		return
	# Cut across the longer axis (a street parallel to the shorter one); try a
	# few positions (and then the other axis) to keep clear of reserved spots.
	var tries: Array = []
	for f in [brng.randf_range(0.38, 0.62), 0.3, 0.7, 0.45, 0.55]:
		tries.append([Ld >= Ln, f])
	for f in [0.5, 0.35, 0.65]:
		tries.append([Ld < Ln, f])
	for tr in tries:
		var along := d if tr[0] else n
		var across := n if tr[0] else d
		var ext_a := ext_d if tr[0] else ext_n
		var ext_c := ext_n if tr[0] else ext_d
		var pos := lerpf(ext_a.x, ext_a.y, tr[1])
		var line := PackedVector2Array()
		var span := ext_c.y - ext_c.x
		var k := 6 if float(st["bend"]) > 0.0 else 1
		for i in k + 1:
			var t := lerpf(ext_c.x - 30.0, ext_c.y + 30.0, float(i) / k)
			var bend := 0.0
			if k > 1:
				bend = (_vn(t / 60.0 + c.x * 0.01 + depth * 7.0) - 0.5) * 2.0 * float(st["bend"]) * span
			line.append(along * (pos + bend) + across * t)
		if k > 1:
			line = _smooth(line)
		var cut := _buffer(line, w * 0.5)
		if _hits_reserved(cut):
			continue
		var pieces := _clip_all([poly], cut)
		if pieces.size() < 2:
			continue
		var small := false
		for p in pieces:
			if _area(p) < 500.0:
				small = true
		if small and tr != tries[0]:
			continue
		for seg in Geometry2D.intersect_polyline_with_polygon(line, poly):
			roads.append({"pts": seg, "w": w, "kind": "minor"})
		for p in pieces:
			_split(p, depth + 1)
		return
	_emit(poly, dist, area)


func _hits_reserved(poly: PackedVector2Array) -> bool:
	for r in reserved:
		if not Geometry2D.intersect_polygons(poly, r).is_empty():
			return true
	return false


func _emit(poly: PackedVector2Array, dist: String, area: float) -> void:
	# Slivers and scraps become small plazas (paved), not building plots.
	var thin := area / maxf(_perimeter(poly), 1.0)
	var kind := "block"
	if area < 900.0 or thin < 6.0:
		kind = "plaza"
	blocks.append({"poly": _ccw(poly), "district": dist, "kind": kind})


# ----------------------------------------------------------- road field
## The road field: per texel of a `cell`-metre grid over the island, the
## nearest road's signed offset from its centre line (+ = right of travel;
## stored unsigned once well off the road, so ridges between roads never
## read as asphalt), its half width (negative for boulevards/ring), the
## distance along it (mod 64 m) and the distance to the kerb of the nearest
## *other* road (< 0 inside a junction). Off the network: (100, 0, 0, 100).
## Rasterized from the segment grid during layout generation.
var field := PackedFloat32Array()
var field_rect := Rect2()
var field_cell := 1.5
var field_w := 0
var field_h := 0
var _segs: Array = []   # [a, b, half, road id, along at a, avenue]
var _seg_grid := {}     # Vector2i (32 m cells) -> segment indices
const FIELD_CACHE_VERSION := 1
const SEG_CELL := 32.0
const BAND := 9.0       # m past the kerb the field reaches


func bake_field(cell := 1.5, cache_suffix := "") -> void:
	field_cell = cell
	# Over the whole coast (headlands and the far side of the ring road reach
	# past `bounds`: outside the field the edge texels smeared over them).
	field_rect = Rect2(bounds.position - Vector2(10, 10), bounds.size + Vector2(20, 20))
	if not coast.is_empty():
		var cb := Rect2(coast[0], Vector2.ZERO)
		for q in coast:
			cb = cb.expand(q)
		field_rect = field_rect.merge(cb.grow(12.0))
	field_w = ceili(field_rect.size.x / cell)
	field_h = ceili(field_rect.size.y / cell)
	_segs.clear()
	_seg_grid.clear()
	_ring_c.clear()
	# Streets and boulevards end at the coast road's outer kerb: past it is
	# the esplanade (and the strait promenade under the bridge ramp), which is
	# pavement – carried on to the sea wall (boulevards) or past a sharp turn
	# of the coast road (streets at Westbank's inlets), their field drew
	# kerb-stone stripes and blobs across it.
	var land_in := PackedVector2Array()
	# (Cut at the coast road's centre line: its own carriageway covers the
	# joint – cut at its outer kerb, a boulevard meeting it at a shallow angle
	# by Westbank's inlets stuck its square end's corners out past it.)
	var rc_off := Geometry2D.offset_polygon(_ring_coast(), -(ESPLANADE + RING_W * 0.5))
	if not rc_off.is_empty() and by_name.has("ring"):
		land_in = rc_off[0]
	for r in roads:
		var pts := _simplify(r["pts"], 0.25)
		var hw: float = float(r["w"]) * 0.5
		if String(r.get("name", "")).ends_with("Approach") and pts.size() >= 2:
			# A bridge approach's junction box reaches over the coast road's
			# far lanes to just short of its far kerb (field only): ending at
			# the centre line, the box's edge wandered across the far edge line
			# and cut it into squiggles (2026-11-18 bridge-end renders).
			pts = pts.duplicate()
			pts[0] -= (pts[1] - pts[0]).normalized() * (RING_W * 0.5 - 3.0)
		# (A roundabout's ring: its half width carries +0.25 m as a flag – real
		# half widths are whole half-metres – so the ground paints it one-way.)
		if r.get("ring", false):
			hw += 0.25
			_ring_c[int(r["id"])] = _centroid(pts)
		var spans: Array = [pts]
		if r["kind"] != "ring" and not r.get("loop", false) and not String(r.get("name", "")).ends_with("Approach") \
				and not land_in.is_empty():
			spans = Geometry2D.intersect_polyline_with_polygon(pts, land_in)
		var open_road: bool = not r.get("loop", false)
		for span: PackedVector2Array in spans:
			var along := _param_of(pts, span[0])
			for i in span.size() - 1:
				var a := span[i]
				var b := span[i + 1]
				# Boulevards stop at a roundabout's ring (see _outside_rings):
				# carried on through, their carriageway covered the whole ring
				# and the ground painted it as one big junction.
				for piece: Array in _outside_rings(a, b, r):
					var sq: int = int(piece[2]) if piece.size() > 2 else 0
					# A road's own ends are square too (a round cap bulged hw
					# past the end: a disc of junction into a ring, onto the
					# esplanade, or past a short end extension).
					# (And every joint within hw of an end: a short last segment
					# left the one before it a round cap that bulged past the end.)
					if open_road and (piece[0] as Vector2).distance_to(span[0]) < hw:
						sq |= 2
					if open_road and (piece[1] as Vector2).distance_to(span[-1]) < hw:
						sq |= 1
					_add_seg([piece[0], piece[1], hw, int(r["id"]), along + a.distance_to(piece[0]), r["kind"] != "minor", sq])
				along += a.distance_to(b)
	_extend_ends()
	var cache_dir := OS.get_cache_dir()
	var cache_path := ""
	var signature := PackedByteArray()
	if not cache_dir.is_empty():
		cache_dir = cache_dir.path_join("worldstate-roads")
		if DirAccess.make_dir_recursive_absolute(cache_dir) == OK:
			# One replaceable entry per island. Hash the actual geometry so
			# changed spurs, seeds or field resolution cannot reuse stale paint.
			var island_key := "westbank" if landform == "westbank" else "island"
			cache_path = cache_dir.path_join(island_key + cache_suffix + ".bin")
			var radii := {}
			for id: int in _ring_c:
				radii[id] = _ring_r(id)
			signature = _digest(var_to_bytes([FIELD_CACHE_VERSION, field_rect, cell, field_w, field_h, SEG_CELL, BAND,
				_segs, _ring_c, radii]))
			if _read_field(cache_path, signature):
				return
	# Every texel starts off-network. Rasterize only the occupied spatial
	# buckets, on the thread that owns the road data.
	field = PackedFloat32Array()
	field.resize(field_w * field_h * 4)
	for k in range(0, field.size(), 4):
		field[k] = 100.0
		field[k + 3] = 100.0
	var kerbs := {}
	for key: Vector2i in _seg_grid:
		var lo := (Vector2(key) * SEG_CELL - field_rect.position) / cell - Vector2(0.5, 0.5)
		var hi := ((Vector2(key) + Vector2.ONE) * SEG_CELL - field_rect.position) / cell - Vector2(0.5, 0.5)
		var segments: PackedInt32Array = _seg_grid[key]
		for j in range(maxi(0, ceili(lo.y)), mini(field_h, ceili(hi.y))):
			var z := field_rect.position.y + (j + 0.5) * cell
			for i in range(maxi(0, ceili(lo.x)), mini(field_w, ceili(hi.x))):
				var v := _sample(Vector2(field_rect.position.x + (i + 0.5) * cell, z), segments, kerbs)
				var k := (j * field_w + i) * 4
				field[k] = v.x
				field[k + 1] = v.y
				field[k + 2] = v.z
				field[k + 3] = v.w
	if not cache_path.is_empty():
		_cache_field(cache_path, signature)


static func _digest(bytes: PackedByteArray) -> PackedByteArray:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish()


func _read_field(path: String, signature: PackedByteArray) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	var size := field_w * field_h * 16
	if f == null or f.get_length() != size + 64 or f.get_buffer(32) != signature:
		return false
	var checksum := f.get_buffer(32)
	var bytes := f.get_buffer(size)
	if bytes.size() != size or _digest(bytes) != checksum:
		return false
	field = bytes.to_float32_array()
	return true


func _cache_field(path: String, signature: PackedByteArray) -> void:
	var tmp := "%s.%d.%d.tmp" % [path, OS.get_process_id(), get_instance_id()]
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	var bytes := field.to_byte_array()
	var ok := f.store_buffer(signature) and f.store_buffer(_digest(bytes)) and f.store_buffer(bytes)
	f.close()
	if not ok or DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(tmp)


## The parts of segment a–b outside every roundabout's ring (roads that
## aren't rings, the Inner Ring included; the field only – traffic keeps its
## own lanes). An arm stops where its corners reach the ring's outer kerb
## (radius √(Ro² − hw²) on its centre line), so its square end closes the
## mouth with no wedge of unmarked tarmac and only a sliver over the ring.
func _outside_rings(a: Vector2, b: Vector2, r: Dictionary) -> Array:
	var parts: Array = [[a, b]]
	if r.get("ring", false):
		return parts
	var hw_r := float(r["w"]) * 0.5
	for rb in roundabouts:
		var c: Vector2 = rb["c"]
		var Ro := float(rb["r"]) + float(rb["w"]) * 0.5
		var R: float = sqrt(maxf(Ro * Ro - hw_r * hw_r, 1.0))
		var next: Array = []
		for pc: Array in parts:
			var p0: Vector2 = pc[0]
			var p1: Vector2 = pc[1]
			var d := p1 - p0
			var L := d.length()
			if L < 0.01:
				continue
			var u := d / L
			var t0 := (c - p0).dot(u)
			var h2 := R * R - (p0 + u * t0 - c).length_squared()
			if h2 <= 0.0:
				next.append(pc)
				continue
			var hh := sqrt(h2)
			var e0 := clampf(t0 - hh, 0.0, L)
			var e1 := clampf(t0 + hh, 0.0, L)
			# (Square ends where cut: a round cap reached hw past the cut – a
			# disc of junction over the ring's entry.)
			if e0 > 0.05:
				next.append([p0, p0 + u * e0])
			if e1 < L - 0.05:
				next.append([p0 + u * e1, p1])
		parts = next
	# (Square ends on the cut: a round cap reached hw past it – a disc of
	# junction over the ring's entry.)
	for pc: Array in parts:
		var sq := 0
		for rb in roundabouts:
			var Ro := float(rb["r"]) + float(rb["w"]) * 0.5
			# (Every joint within a cap's reach of the ring: an interior vertex's
			# round cap there bulged hw over the ring as well.)
			var R := sqrt(maxf(Ro * Ro - hw_r * hw_r, 1.0)) + hw_r + 0.3
			if (pc[1] as Vector2).distance_to(rb["c"]) < R:
				sq |= 1
			if (pc[0] as Vector2).distance_to(rb["c"]) < R:
				sq |= 2
		pc.append(sq)
	return parts


var _ring_c := {}       # ring road id -> roundabout centre (for the arms' give-way paint)


func _ring_r(rid: int) -> float:
	var pts: PackedVector2Array = roads[rid]["pts"]
	return pts[0].distance_to(_ring_c[rid])


## Metres along pts to the point nearest q.
static func _param_of(pts: PackedVector2Array, q: Vector2) -> float:
	var best := INF
	var t_best := 0.0
	var acc := 0.0
	for i in pts.size() - 1:
		var c := Geometry2D.get_closest_point_to_segment(q, pts[i], pts[i + 1])
		var d := c.distance_to(q)
		if d < best:
			best = d
			t_best = acc + pts[i].distance_to(c)
		acc += pts[i].distance_to(pts[i + 1])
	return t_best


func _add_seg(s: Array) -> void:
	var idx := _segs.size()
	_segs.append(s)
	var a: Vector2 = s[0]
	var b: Vector2 = s[1]
	var reach := float(s[2]) + BAND
	var lo := a.min(b) - Vector2(reach, reach)
	var hi := a.max(b) + Vector2(reach, reach)
	for gx in range(floori(lo.x / SEG_CELL), floori(hi.x / SEG_CELL) + 1):
		for gz in range(floori(lo.y / SEG_CELL), floori(hi.y / SEG_CELL) + 1):
			var k := Vector2i(gx, gz)
			if not _seg_grid.has(k):
				_seg_grid[k] = PackedInt32Array()
			_seg_grid[k].append(idx)


## Street ends stop at the kerb of the road they meet; carried on square
## across that road's carriageway, the junction box is a rectangle (not a
## round cap, which bent the crossings into half-circles). Returns
## [end point, direction, length] per open road end, for traffic too.
var road_ends: Array = []   # [road index, end (0 start / 1 end), point, outward dir, extension m]


func _extend_ends() -> void:
	road_ends.clear()
	var base := _segs.size()
	for ri in roads.size():
		var r: Dictionary = roads[ri]
		if r.get("loop", false):
			continue
		var pts: PackedVector2Array = r["pts"]
		if pts.size() < 2:
			continue
		var hw: float = float(r["w"]) * 0.5
		for e in 2:
			var p := pts[0] if e == 0 else pts[-1]
			var q := pts[1] if e == 0 else pts[-2]
			var d := (p - q).normalized()
			# Walk out until off every other road's carriageway (max 40 m).
			var ext := 0.0
			var x := 0.5
			while x <= 40.0:
				if not _on_other(p + d * x, int(r["id"]), base):
					break
				ext = x
				x += 0.5
			# Pulled back until both far corners are on the road too (meeting
			# a curve or at an angle, a corner would poke onto the plot beyond).
			var sd := Vector2(-d.y, d.x) * hw
			while ext > 0.5 and not (_on_other(p + d * ext + sd, int(r["id"]), base)
					and _on_other(p + d * ext - sd, int(r["id"]), base)):
				ext -= 0.5
			# Into a roundabout: only until its corners reach the ring's outer
			# kerb (carried on across the ring, its box covered the other arms'
			# mouths and their give-way lines).
			for rb in roundabouts:
				var Ro := float(rb["r"]) + float(rb["w"]) * 0.5
				var dc := p.distance_to(rb["c"])
				if dc < Ro + hw:
					ext = clampf(dc - sqrt(maxf(Ro * Ro - hw * hw, 1.0)), 0.0, ext)
			road_ends.append([ri, e, p, d, ext])
			if ext > 0.5:
				var along := -ext if e == 0 else length_of(pts)
				var a := p + d * ext if e == 0 else p
				var b := p if e == 0 else p + d * ext
				# (Square at its far end too: open past the far kerb.)
				_add_seg([a, b, hw, int(r["id"]), along, r["kind"] != "minor", 2 if e == 0 else 1])


func _on_other(p: Vector2, rid: int, n: int) -> bool:
	for idx in _seg_grid.get(Vector2i(floori(p.x / SEG_CELL), floori(p.y / SEG_CELL)), PackedInt32Array()):
		if idx >= n:
			continue
		var s: Array = _segs[idx]
		if int(s[3]) == rid:
			continue
		var a: Vector2 = s[0]
		var b: Vector2 = s[1]
		if Geometry2D.get_closest_point_to_segment(p, a, b).distance_to(p) < float(s[2]):
			return true
	return false


## (offset, ±half width, along mod 64, other road's kerb distance) at p.
func _sample(p: Vector2, segments: PackedInt32Array, kerbs: Dictionary) -> Vector4:
	kerbs.clear()
	var best := INF
	var best_s: Array = []
	var best_off := 0.0
	var best_t := 0.0
	for idx in segments:
		var s: Array = _segs[idx]
		var a: Vector2 = s[0]
		var b: Vector2 = s[1]
		var ab := b - a
		var L2 := ab.length_squared()
		var t_raw := (p - a).dot(ab) / L2 if L2 > 1e-6 else 0.0
		# s[6]: square ends (1: at b, 2: at a) – nothing past them.
		if s.size() > 6 and ((int(s[6]) & 1) != 0 and t_raw > 1.0 or (int(s[6]) & 2) != 0 and t_raw < 0.0):
			continue
		var t := clampf(t_raw, 0.0, 1.0)
		var q := a + ab * t
		var dist := p.distance_to(q)
		var kd := dist - float(s[2])
		var rid: int = s[3]
		if kd < float(kerbs.get(rid, INF)):
			kerbs[rid] = kd
		if kd < best:
			best = kd
			best_s = s
			var side := ab.x * (p.y - a.y) - ab.y * (p.x - a.x)
			best_off = dist * (1.0 if side >= 0.0 else -1.0)
			best_t = float(s[4]) + sqrt(L2) * t
	if best_s.is_empty():
		return Vector4(100.0, 0.0, 0.0, 100.0)
	var other := 100.0
	var other_id := -1
	for rid in kerbs:
		if rid != int(best_s[3]) and kerbs[rid] < other:
			other = kerbs[rid]
			other_id = rid
	var hw: float = best_s[2]
	var off := best_off if absf(best_off) < hw + 3.0 else absf(best_off)
	# An arm meeting a roundabout: z carries which side of it enters the ring
	# (keep right: the right of travel towards the ring) – +64 when the entry
	# lanes are on the + side of its centre line, +128 when on the − side.
	var z := fposmod(best_t, 64.0)
	if _ring_c.has(int(best_s[3])):
		# On a roundabout's ring: +64 when the + side of its centre line is
		# the inside (the island), +128 when the − side is.
		var inside := p.distance_to(_ring_c[int(best_s[3])]) < _ring_r(int(best_s[3]))
		z += 64.0 if (best_off >= 0.0) == inside else 128.0
	elif other_id >= 0 and _ring_c.has(other_id) and not _ring_c.has(int(best_s[3])) and other < 14.0:
		var a: Vector2 = best_s[0]
		var b: Vector2 = best_s[1]
		var towards := (b - a).dot((_ring_c[other_id] as Vector2) - p) > 0.0
		z += 64.0 if towards else 128.0
	return Vector4(off, -hw if best_s[5] else hw, z, other)


## CPU lookup (nearest texel): Vector4 as stored.
func field_at(p: Vector2) -> Vector4:
	var i := clampi(int((p.x - field_rect.position.x) / field_cell), 0, field_w - 1)
	var j := clampi(int((p.y - field_rect.position.y) / field_cell), 0, field_h - 1)
	var k := (j * field_w + i) * 4
	return Vector4(field[k], field[k + 1], field[k + 2], field[k + 3])


## True on a carriageway (between the kerbs of some road).
func on_road(p: Vector2) -> bool:
	if field.is_empty():
		return false
	var f := field_at(p)
	return absf(f.x) < absf(f.y)


## Exact carriageway clearance for street furniture placement.
func furniture_road_clear(p: Vector2, margin: float) -> bool:
	var cell := Vector2i(floori(p.x / SEG_CELL), floori(p.y / SEG_CELL))
	for idx in _seg_grid.get(cell, PackedInt32Array()):
		var seg: Array = _segs[idx]
		var a: Vector2 = seg[0]
		var b: Vector2 = seg[1]
		var length := a.distance_to(b)
		if length < 0.001:
			continue
		var axis := (b - a) / length
		var along := (p - a).dot(axis)
		var side := absf((p - a).cross(axis))
		var hw := float(seg[2])
		var caps := int(seg[6]) if seg.size() > 6 else 0
		var clearance: float
		if (along < 0.0 and (caps & 2) != 0) or (along > length and (caps & 1) != 0):
			var beyond := maxf(-along, along - length)
			clearance = Vector2(beyond, maxf(side - hw, 0.0)).length()
		else:
			clearance = p.distance_to(a + axis * clampf(along, 0.0, length)) - hw
		if clearance < margin:
			return false
	return true


func field_texture() -> ImageTexture:
	var img := Image.create_from_data(field_w, field_h, false, Image.FORMAT_RGBAF, field.to_byte_array())
	img.convert(Image.FORMAT_RGBAH)
	return ImageTexture.create_from_image(img)


# ------------------------------------------------------------ queries
## Local heading of travel on the nearest aligned carriageway.
func travel_axis(p: Vector2, heading: Vector2) -> Vector2:
	var cell := Vector2i(floori(p.x / SEG_CELL), floori(p.y / SEG_CELL))
	var axis := heading
	var best := INF
	for index in _seg_grid.get(cell, []):
		var seg: Array = _segs[index]
		var a: Vector2 = seg[0]
		var b: Vector2 = seg[1]
		var dir := (b - a).normalized()
		var alignment := dir.dot(heading)
		if absf(alignment) < 0.68:
			continue
		var distance := Geometry2D.get_closest_point_to_segment(p, a, b).distance_squared_to(p)
		var allowed := float(seg[2]) + 4.0
		if distance > allowed * allowed:
			continue
		var score := distance + (1.0 - absf(alignment)) * 28.0
		if score < best:
			best = score
			axis = dir if alignment > 0.0 else -dir
	return axis


## Points every `step` m along a named road (from `from_t` to `to_t` metres).
func along(name: String, step: float, from_t := 0.0, to_t := INF) -> Array:
	var r: Dictionary = by_name.get(name, {})
	if r.is_empty():
		return []
	var pts: PackedVector2Array = r["pts"]
	var out: Array = []
	var acc := 0.0
	var next := from_t
	for i in pts.size() - 1:
		var L := pts[i].distance_to(pts[i + 1])
		while next <= acc + L and next <= to_t:
			out.append(pts[i].lerp(pts[i + 1], (next - acc) / maxf(L, 0.001)))
			next += step
		acc += L
	return out


static func length_of(pts: PackedVector2Array) -> float:
	var s := 0.0
	for i in pts.size() - 1:
		s += pts[i].distance_to(pts[i + 1])
	return s


# --------------------------------------------------------------- helpers
func _dist(p: Vector2) -> String:
	return district_of.call(p.x, p.y) if district_of.is_valid() else "midtown"


static func _vn(x: float) -> float:
	var i := floorf(x)
	var f := x - i
	f = f * f * (3.0 - 2.0 * f)
	return lerpf(absf(fmod(sin(i * 127.1) * 43758.5453, 1.0)), absf(fmod(sin((i + 1.0) * 127.1) * 43758.5453, 1.0)), f)


static func _ccw(p: PackedVector2Array) -> PackedVector2Array:
	if Geometry2D.is_polygon_clockwise(p):
		var q := p.duplicate()
		q.reverse()
		return q
	return p


## Catmull-Rom through the control points, resampled every SAMPLE metres.
static func _smooth(cp: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	if cp.size() < 3:
		return cp
	for i in cp.size() - 1:
		_cr(out, cp[maxi(i - 1, 0)], cp[i], cp[i + 1], cp[mini(i + 2, cp.size() - 1)])
	out.append(cp[-1])
	return out


static func _smooth_closed(cp: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	var n := cp.size()
	for i in n:
		_cr(out, cp[(i - 1 + n) % n], cp[i], cp[(i + 1) % n], cp[(i + 2) % n])
	out.append(out[0])
	return out


static func _cr(out: PackedVector2Array, p0: Vector2, p1: Vector2, p2: Vector2, p3: Vector2) -> void:
	var k := maxi(1, ceili(p1.distance_to(p2) / SAMPLE))
	for j in k:
		var t := float(j) / k
		var t2 := t * t
		var t3 := t2 * t
		out.append(0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
			+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3))


## Ramer–Douglas–Peucker.
static func _simplify(pts: PackedVector2Array, tol: float) -> PackedVector2Array:
	if pts.size() < 3:
		return pts
	var keep := PackedByteArray()
	keep.resize(pts.size())
	keep.fill(0)
	keep[0] = 1
	keep[pts.size() - 1] = 1
	var stack: Array = [[0, pts.size() - 1]]
	while not stack.is_empty():
		var se: Array = stack.pop_back()
		var a: int = se[0]
		var b: int = se[1]
		var dmax := 0.0
		var im := -1
		for i in range(a + 1, b):
			var q := Geometry2D.get_closest_point_to_segment(pts[i], pts[a], pts[b])
			var dd := q.distance_to(pts[i])
			if dd > dmax:
				dmax = dd
				im = i
		if dmax > tol and im > 0:
			keep[im] = 1
			stack.append([a, im])
			stack.append([im, b])
	var out := PackedVector2Array()
	for i in pts.size():
		if keep[i] == 1:
			out.append(pts[i])
	return out


static func _buffer(line: PackedVector2Array, half: float) -> PackedVector2Array:
	var r := Geometry2D.offset_polyline(line, half, Geometry2D.JOIN_ROUND, Geometry2D.END_SQUARE)
	return r[0] if r.size() > 0 else PackedVector2Array()


## Every polygon in `polys` minus `hole`, dropping hole outlines.
static func _clip_all(polys: Array, hole: PackedVector2Array) -> Array:
	var out: Array = []
	for p in polys:
		for q in Geometry2D.clip_polygons(p, hole):
			if not Geometry2D.is_polygon_clockwise(q):
				out.append(q)
	return out


static func _circle(c: Vector2, r: float, n: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in n:
		var a := TAU * i / n
		out.append(c + Vector2(cos(a), sin(a)) * r)
	return out


static func _crossings(a: PackedVector2Array, b: PackedVector2Array) -> Array:
	var out: Array = []
	for i in a.size() - 1:
		for j in b.size() - 1:
			var p: Variant = Geometry2D.segment_intersects_segment(a[i], a[i + 1], b[j], b[j + 1])
			if p != null:
				out.append(p)
	return out


static func _area(p: PackedVector2Array) -> float:
	var s := 0.0
	for i in p.size():
		var a := p[i]
		var b := p[(i + 1) % p.size()]
		s += a.x * b.y - b.x * a.y
	return absf(s) * 0.5


static func _perimeter(p: PackedVector2Array) -> float:
	var s := 0.0
	for i in p.size():
		s += p[i].distance_to(p[(i + 1) % p.size()])
	return s


static func _centroid(p: PackedVector2Array) -> Vector2:
	var c := Vector2.ZERO
	for v in p:
		c += v
	return c / maxf(p.size(), 1)


static func _extent(p: PackedVector2Array, axis: Vector2) -> Vector2:
	var lo := INF
	var hi := -INF
	for v in p:
		var t := v.dot(axis)
		lo = minf(lo, t)
		hi = maxf(hi, t)
	return Vector2(lo, hi)

static var parallel_field_bake := true   # (NEVER STOP LCS: kept for its loader; the field bake is single-threaded now)
