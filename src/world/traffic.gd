class_name Traffic
extends Node3D
## Moving traffic on a lane graph built from the road network.
##
##   * Lanes: every road each way (two lanes each way on boulevards and the
##     ring), resampled every STEP m on the road surface. Boulevards stop at
##     the ring road's kerb and at roundabouts (one-way rings of two lanes),
##     so nothing drives out to sea or across a roundabout's island.
##   * Connectors: short curved lanes through every junction – from a
##     street's end into each lane it meets, and from a through lane into
##     each street leaving it. Dead ends turn round.
##   * Cars: constant speed per lane (so nobody overtakes inside a lane),
##     a smooth stop at a street's end until the road it joins has a gap,
##     queues behind a stopped car, pulling away again in turn. Turning off
##     mid-lane only into a gap.
##
## Motion is evaluated on the GPU (traffic.gdshader, on_path): each car is
## (lane, s0, t0, v, stop) and only changes at events (a junction, a stop, a
## restart), so the CPU does almost nothing per frame: run due events, and a
## few times a second pick which cars are drawn (near / far LOD, roughly in
## view).

const STEP := 3.0          # m between lane samples (traffic.gdshader STEP)
const TEX_W := 1024        # lane texture width (traffic.gdshader TEX_W)
const EASE := 12.0         # m: half the stopping / pulling-away distance (traffic_path.gdshader EASE)
const MIN_EASE := 3.5      # m: the hardest braking (when a car ahead stops short)
const GAP := 7.6           # m centre to centre in a queue
const LOOK := 16.0         # m before a street's end where a car picks its way on
const TURN_P := 0.28       # chance of turning off at a side street
const JOIN_R := 24.0       # m: how far a lane end looks for lanes to join
const NO_STOP := 1.0e9
const PATH_SHADER := preload("res://src/world/shaders/traffic_path.gdshader")
const PATH_BEAM_SHADER := preload("res://src/world/shaders/traffic_path_beam.gdshader")
const PATH_AO_SHADER := preload("res://src/world/shaders/traffic_path_ao.gdshader")
const LANE_V := {"ring": 13.0, "major": 12.0, "minor": 9.0, "roundabout": 8.0}
const SPACING := 132.0     # quality over quantity: cleaner spacing, fewer queues, smoother flow
const FOLLOW_STAGGER := 0.38  # s: snappier human launch at green lights (was 0.7)

const SIGNAL_CYCLE := 26.0
const SIGNAL_GREEN := 0.43
const STOP_MARGIN := 11.0     # room for the crossing and the front overhang
const SIGNAL_LOOK := 24.0     # brake earlier when the junction has a crossing
static var signal_time := 0.0
static var shared_now := 0.0
static var _clock_frame := -1

enum { EV_NONE, EV_EXIT, EV_DECIDE, EV_END, EV_JOIN, EV_LOOP, EV_FOLLOW, EV_SIGNAL }

var layout: CityLayout
var density := 1.0
var is_primary_clock := true
var near_range := 260.0
var mid_range := 360.0
var far_range := 520.0

# Lanes (parallel arrays). Connector lanes have l_next >= 0.
var l_base := PackedInt32Array()      # texel index of the first point
var l_n := PackedInt32Array()         # points (loops repeat the first at the end)
var l_len := PackedFloat32Array()
var l_loop := PackedByteArray()
var l_v := PackedFloat32Array()
var l_next := PackedInt32Array()      # connectors: the lane they join
var l_snext := PackedFloat32Array()   # ... and where on it
var l_piece := PackedInt32Array()     # road piece (lanes of one piece don't connect)
var l_exits: Array = []               # [[s, connector], ...] by s
var l_ends: Array = []                # connectors from an open lane's end
var l_feeds: Array = []               # connectors that join this lane
var l_adj := PackedInt32Array()       # parallel same-direction lane on the same piece (-1 if none)
var through_signals := {}            # lane -> ordered [junction distance, phase]
var signal_poles: Array = []
var pedestrian_crossings: Array = []
var pedestrian_obstacles := PackedVector3Array()
var signal_phases := {}              # pole position -> shared phase
var _next_signal := {}               # car -> index into its lane's through signals
var l_signals := {}                  # approaching lane -> phase offset
var l_cars: Array = []                # car ids on the lane, rear to front (by s)
var pts := PackedVector3Array()       # every lane's points, texel order

# Cars (parallel arrays).
var c_lane := PackedInt32Array()
var c_s0 := PackedFloat32Array()
var c_t0 := PackedFloat32Array()
var c_v := PackedFloat32Array()
var c_stop := PackedFloat32Array()
var c_ease := PackedFloat32Array()   # m the car takes to stop (EASE, less when it must brake hard)
var c_ev := PackedFloat32Array()
var c_ek := PackedInt32Array()
var c_xi := PackedInt32Array()        # next exit index on the lane
var c_book := PackedInt32Array()      # connector booked at the lane's end
var c_wait := PackedFloat32Array()    # when it started waiting at a street's end
var c_kind := PackedInt32Array()
var c_col: Array[Color] = []
var c_slot := PackedInt32Array()      # instance index in its group, -1 = not drawn
var c_grp := PackedInt32Array()

var now := 0.0
var _rng := RandomNumberGenerator.new()
var _tex: ImageTexture
var _groups: Array = []      # per kind: [near MultiMesh, far MultiMesh]
var _buffers: Array[PackedFloat32Array] = []
var _drawn: Array = []       # per group index (kind * 3 + band): car ids
var _cull_t := 0.0
var _last_cam_fw := Vector3.FORWARD
var _l_rect: Array[Rect2] = []
var _dormant := {}           # offscreen cars hibernated by time-of-day modulation
var _atmo: Atmosphere
var _atmo_checked := false


func setup(p_layout: CityLayout, meshes: Array, far_meshes: Array, p_density: float, mid_meshes: Array = []) -> void:
	layout = p_layout
	density = p_density
	var parent := get_parent()
	if parent != null and bool(parent.get("secondary")):
		is_primary_clock = false
	now = shared_now
	_rng.seed = layout.seed ^ 0x7aff1c
	build_network()
	_spawn_cars(meshes)
	_make_groups(meshes, far_meshes, mid_meshes if not mid_meshes.is_empty() else meshes)


# ------------------------------------------------------------- the network
func build_network() -> void:
	var R := layout.roads
	var ring_kerb := PackedVector2Array()
	if R.by_name.has("ring"):
		var rp: PackedVector2Array = R.by_name["ring"]["pts"]
		var poly := rp.slice(0, rp.size() - 1)
		var inner := Geometry2D.offset_polygon(poly, -float(R.by_name["ring"]["w"]) * 0.5)
		if not inner.is_empty():
			ring_kerb = inner[0]
	var discs: Array = []
	for rb in R.roundabouts:
		discs.append(CityRoads._circle(rb["c"], float(rb["r"]) + float(rb["w"]) * 0.5 + 0.5, 32))
	var piece := 0
	for r in R.roads:
		var line: PackedVector2Array = r["pts"]
		if line.size() < 2:
			continue
		var is_rb: bool = r.get("loop", false) and not r.has("name")
		if is_rb:
			continue  # roundabouts below
		var kind: String = r["kind"]
		var loop: bool = r.get("loop", false)
		var pieces: Array = [line]
		if kind != "ring" and not ring_kerb.is_empty() and not loop:
			pieces = Geometry2D.intersect_polyline_with_polygon(line, ring_kerb)
		# (Side streets too: one ending at a roundabout started its outbound
		# lane inside the ring, where no exit could reach it.)
		if kind != "ring":
			var cut := false
			for d in discs:
				var next: Array = []
				for pc in pieces:
					var parts := Geometry2D.clip_polyline_with_polygon(_rotate_loop(pc, d) if loop and not cut else pc, d)
					if parts.size() != 1 or (parts[0] as PackedVector2Array).size() != (pc as PackedVector2Array).size():
						cut = true
					next.append_array(parts)
				pieces = next
			if cut:
				loop = false
		var offs := [3.2] if kind == "minor" else [3.2, 7.0]
		if float(r["w"]) < 14.0:
			offs = [2.6]
		for pc: PackedVector2Array in pieces:
			if not layout.is_mainland and r.get("name", "") == "diagonal" and pc[0].x < 150.0:
				continue  # replaced by the continuous bridge lane below
			if CityRoads.length_of(pc) < 12.0:
				continue
			var base_line := pc
			if loop and base_line[0].distance_to(base_line[-1]) < 0.1:
				base_line = base_line.slice(0, base_line.size() - 1)
			for o in offs:
				for sgn: float in [1.0, -1.0]:
					var ln := CityLayout._offset_line(base_line, o * sgn)
					# (A road meeting a roundabout at a slant: its lane on the
					# inside of the bend still poked into the ring after the
					# centre line was trimmed – trim each lane too.)
					if not loop:
						for d in discs:
							var keep := PackedVector2Array()
							for part: PackedVector2Array in Geometry2D.clip_polyline_with_polygon(ln, d):
								if CityRoads.length_of(part) > CityRoads.length_of(keep):
									keep = part
							if keep.size() >= 2:
								ln = keep
					if sgn < 0.0:
						ln.reverse()
					_add_lane(ln, loop, LANE_V.get(kind, 10.0), piece)
			piece += 1
	# Continuous roadway: Westbank, suspension span, island ramp, Grand Diagonal junction.
	if not layout.is_mainland and not layout.bridge_ramp.is_empty():
		var axis := PackedVector2Array()
		for i in range(layout.bridge_ramp.size() - 1, -1, -1):
			var p: Vector3 = layout.bridge_ramp[i]
			axis.append(Vector2(p.x, p.z))
		var x := 50.0
		while x > CityLayout.APPROACH_END + 4.0:
			axis.append(Vector2(x, CityLayout.BRIDGE_Z))
			x -= 6.0
		axis.append(Vector2(CityLayout.APPROACH_END + 4.0, CityLayout.BRIDGE_Z))
		# (The middle of the deck's painted lanes – BuildingMesher's bridge:
		# double yellow ±0.25, dividers ±3.8, edge lines ±7.5, walkways from
		# ±8: at the streets' 3.2 / 7.0 cars drove on the divider and the
		# outer ones brushed the walkway kerb.)
		for o: float in [2.0, 5.6]:
			for sgn: float in [1.0, -1.0]:
				var ln := CityLayout._offset_line(axis, o * sgn)
				if sgn < 0.0:
					ln.reverse()
				_add_lane(ln, false, 14.0, piece, [], func(xp: float, _z: float) -> float:
					return CityInfrastructure.bridge_height(layout, xp))
		piece += 1
	# Roundabouts: two lanes, one way (anticlockwise seen from above, north up).
	for rb in R.roundabouts:
		for dr: float in [-3.2, 3.2]:
			var c: Vector2 = rb["c"]
			var rr := float(rb["r"]) + dr
			var ring := PackedVector2Array()
			var n := maxi(16, int(TAU * rr / 4.0))
			for i in n:
				var a := -TAU * i / n   # (x east, z south: decreasing angle = anticlockwise on the map)
				ring.append(c + Vector2(cos(a), sin(a)) * rr)
			_add_lane(ring, true, LANE_V["roundabout"], piece)
		piece += 1
	_connect()
	_bake_texture()


## A loop's points rotated to start inside `disc`, so clipping it doesn't
## split the piece that crosses the seam.
static func _rotate_loop(pc: PackedVector2Array, disc: PackedVector2Array) -> PackedVector2Array:
	var open := pc.slice(0, pc.size() - 1) if pc[0].distance_to(pc[-1]) < 0.1 else pc
	for i in open.size():
		if Geometry2D.is_point_in_polygon(open[i], disc):
			var out := open.slice(i)
			out.append_array(open.slice(0, i + 1))
			return out
	return pc


func _add_lane(line2: PackedVector2Array, loop: bool, v: float, piece: int, conn_y := [], height := Callable()) -> int:
	# Resample every STEP m on the road surface.
	var src := line2.duplicate()
	if loop:
		src.append(src[0])
	var total := CityRoads.length_of(src)
	var n := maxi(2, int(round(total / STEP)) + 1)
	var res := PackedVector3Array()
	var seg := 0
	var acc := 0.0
	for k in n:
		var target := total * k / (n - 1)
		while seg < src.size() - 2 and acc + src[seg].distance_to(src[seg + 1]) < target:
			acc += src[seg].distance_to(src[seg + 1])
			seg += 1
		var sl := maxf(src[seg].distance_to(src[seg + 1]), 1e-4)
		var q := src[seg].lerp(src[seg + 1], clampf((target - acc) / sl, 0.0, 1.0))
		var ry: float = height.call(q.x, q.y) if height.is_valid() else layout.terrain.road_y(q.x, q.y)
		res.append(Vector3(q.x, ry + 0.02, q.y))
	if loop:
		res[n - 1] = res[0]
	var id := l_base.size()
	l_base.append(-1)
	l_n.append(n)
	# (Exact spacing: the shader maps s / STEP to a point index.)
	l_len.append(STEP * (n - 1))
	l_loop.append(1 if loop else 0)
	l_v.append(v)
	l_next.append(-1)
	l_snext.append(0.0)
	l_piece.append(piece)
	l_exits.append([])
	l_ends.append([])
	l_feeds.append([])
	l_adj.append(-1)
	l_cars.append([])
	_lane_pts.append(res)
	var lr := Rect2(Vector2(res[0].x, res[0].z), Vector2.ZERO)
	for pt in res:
		lr = lr.expand(Vector2(pt.x, pt.z))
	_l_rect.append(lr)
	return id


var _lane_pts: Array = []    # per lane: PackedVector3Array (before baking)


func lane_point(lane: int, s: float) -> Vector3:
	var lp: PackedVector3Array = _lane_pts[lane]
	var n := lp.size()
	var f := s / STEP
	if l_loop[lane]:
		f = fposmod(f, float(n - 1))
	else:
		f = clampf(f, 0.0, n - 1.001)
	var i := int(f)
	return lp[i].lerp(lp[i + 1], f - i)


func lane_dir(lane: int, s: float) -> Vector3:
	var a := lane_point(lane, s - 1.5)
	var b := lane_point(lane, s + 1.5)
	var d := b - a
	d.y = 0.0
	return d.normalized() if d.length_squared() > 1e-6 else Vector3.FORWARD


## Lane segments by 32 m cell (for junction lookups while building).
var _seg_grid := {}


## Nearest point of each lane passing within JOIN_R of p: lane -> [distance, s].
func _near(p: Vector3) -> Dictionary:
	var out := {}
	var p2 := Vector2(p.x, p.z)
	var elevated := p.y - layout.terrain.road_y(p.x, p.z) > 3.0
	var k := Vector2i(floori(p.x / 32.0), floori(p.z / 32.0))
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			for code in _seg_grid.get(k + Vector2i(dx, dz), PackedInt64Array()):
				var li := int(code >> 13)
				var i := int(code & 8191)
				var lp: PackedVector3Array = _lane_pts[li]
				var a := Vector2(lp[i].x, lp[i].z)
				var b := Vector2(lp[i + 1].x, lp[i + 1].z)
				var q := Geometry2D.get_closest_point_to_segment(p2, a, b)
				var d := q.distance_to(p2)
				if elevated != (lp[i].y - layout.terrain.road_y(lp[i].x, lp[i].z) > 3.0):
					continue  # one is up on the bridge deck, the other on the ground
				if d < JOIN_R and d < float(out.get(li, [INF])[0]):
					out[li] = [d, (i + q.distance_to(a) / maxf(a.distance_to(b), 1e-4)) * STEP]
	return out


static func signal_offset(pole: Transform3D) -> float:
	var p := pole.origin
	var cell := Vector2i(roundi(p.x / 30.0), roundi(p.z / 30.0))
	var heading := pole.basis.z
	var axis := 0.5 if absf(heading.x) > absf(heading.z) else 0.0
	return fposmod(float(absi(hash(cell)) % 1000) / 1000.0 + axis, 1.0)


static func signal_allows_entry(time: float, offset: float) -> bool:
	return fposmod(time / SIGNAL_CYCLE + offset, 1.0) < SIGNAL_GREEN


## Match an existing signal only to lanes ending beside it in the direction
## it faces, never to passing traffic on the cross street or elevated decks.
func _match_signals(base_count: int) -> void:
	l_signals.clear()
	signal_poles.clear()
	signal_phases.clear()
	through_signals.clear()
	pedestrian_crossings.clear()
	var sites := {}
	var best := {}
	for prop in layout.props:
		if prop[0] != "traffic_light":
			continue
		var pole: Transform3D = prop[1]
		for li: int in _near(pole.origin):
			if li >= base_count or l_loop[li] or l_ends[li].is_empty():
				continue
			var end: Vector3 = _lane_pts[li][-1]
			var delta := pole.origin - end
			var forward := lane_dir(li, l_len[li] - 1.5)
			var along := delta.dot(forward)
			var side := delta.dot(Vector3(-forward.z, 0.0, forward.x))
			if forward.dot(pole.basis.z) < 0.85 or along < -6.0 or along > 3.0 or side < 0.5 or side > 10.0:
				continue
			var score := absf(along + 2.0) + side * 0.15
			if score < float(best.get(li, INF)):
				best[li] = score
				l_signals[li] = signal_offset(pole)
				sites[li] = pole
	_add_through_signals(sites)
	_add_pedestrian_crossings()


## Install a controlled junction only when continuous lanes and a curbside
## signal position can be found on both directions of the crossing road.
func _add_through_signals(sites: Dictionary) -> void:
	var finished := {}
	for approach: int in sites:
		var side_pole: Transform3D = sites[approach]
		if not layout.signal_centres.has(side_pole.origin) or finished.has(side_pole.origin):
			continue
		var side_centre: Vector3 = layout.signal_centres[side_pole.origin]
		var side_dir := side_pole.basis.z
		var nearby := _near(side_centre)
		var cross_dir := Vector3(-side_dir.z, 0.0, side_dir.x)
		var best := [INF, INF]
		var axes := [Vector3.ZERO, Vector3.ZERO]
		var source_piece := [-1, -1]
		var groups := [[], []]
		for li: int in nearby:
			var hit: Array = nearby[li]
			var at := float(hit[1])
			if l_loop[li] or at < SIGNAL_LOOK or at > l_len[li] - 21.0 or hit[0] > 19.0:
				continue
			var direction := lane_dir(li, at)
			var alignment := direction.dot(cross_dir)
			if absf(alignment) < 0.83:
				continue
			var axis := 0 if alignment > 0.0 else 1
			groups[axis].append([li, at])
			if float(hit[0]) < best[axis]:
				best[axis] = hit[0]
				axes[axis] = direction
				source_piece[axis] = l_piece[li]
		if source_piece[0] != source_piece[1]:
			continue
		for axis in 2:
			groups[axis] = groups[axis].filter(func(row): return l_piece[row[0]] == source_piece[axis])
		if groups[0].is_empty() or groups[1].is_empty():
			continue
		var poles: Array[Transform3D] = []
		for axis in 2:
			var dir: Vector3 = axes[axis]
			var right := Vector3(-dir.z, 0.0, dir.x)
			var edge := -INF
			var at := Vector3.ZERO
			for row in groups[axis]:
				var lane := int(row[0])
				for existing in through_signals.get(lane, []):
					if absf(float(existing[0]) - float(row[1])) <= 35.0:
						at = Vector3.INF
						break
				if at == Vector3.INF:
					edge = -INF
					break
				var point := lane_point(lane, float(row[1]) - 8.0)
				var side := point.dot(right)
				if side > edge:
					edge = side
					at = point
			if edge == -INF:
				break
			# Move out from the outside lane to the first place off asphalt.
			var found := false
			for inset: float in [3.0, 4.5, 6.0, 7.5]:
				var p := at + right * inset
				var q := Vector2(p.x, p.z)
				var field := layout.roads.field_at(q)
				var block := layout.block_at(p.x, p.z)
				if block < 0 or absf(field.x) < absf(field.y) + 0.5 or field.w < 0.5:
					continue
				if SkyportIsland.enabled and SkyportIsland.under_bridge(p.x, p.z):
					continue
				p.y = layout.ground_y(p.x, p.z)
				poles.append(Transform3D(Basis(Vector3.UP, atan2(dir.x, dir.z)), p))
				found = true
				break
			if not found:
				break
		if poles.size() != 2:
			continue
		var phase := signal_offset(side_pole)
		var through_phase := fposmod(phase + 0.5, 1.0)
		for key: int in sites:
			var pole: Transform3D = sites[key]
			var centre: Vector3 = layout.signal_centres.get(pole.origin, pole.origin)
			if centre.distance_to(side_centre) < 22.0 and absf(pole.basis.z.dot(side_dir)) > 0.85:
				l_signals[key] = phase
				signal_phases[pole.origin] = phase
				finished[pole.origin] = true
		for axis in 2:
			var pole: Transform3D = poles[axis]
			signal_poles.append(["traffic_light", pole])
			signal_phases[pole.origin] = through_phase
			for row in groups[axis]:
				var li := int(row[0])
				if not through_signals.has(li):
					through_signals[li] = []
				through_signals[li].append([row[1], through_phase])
	for li in through_signals:
		through_signals[li].sort_custom(func(a, b): return a[0] < b[0])


## The ground shader places a zebra 1–4 m from the junction edge. Find that
## band in the same road field, then use its width to reach both pavements.
func _add_pedestrian_crossings() -> void:
	for prop in layout.props:
		if prop[0] != "traffic_light":
			continue
		var xf: Transform3D = prop[1]
		var pole := xf.origin
		if not signal_phases.has(pole) or not layout.signal_centres.has(pole):
			continue
		var end: Vector3 = layout.signal_centres[pole]
		var delta := pole - end
		var heading := xf.basis.z
		var across := Vector3(-heading.z, 0.0, heading.x)
		var centre := Vector3.ZERO
		var half_width := 0.0
		var error := INF
		for metres in range(2, 9):
			var point := end - heading * float(metres)
			var field := layout.roads.field_at(Vector2(point.x, point.z))
			var width := absf(field.y)
			if field.w < 1.0 or field.w > 4.0 or absf(field.x) > 1.5 or width < 3.0 or width > 9.0:
				continue
			if absf(width + 1.0 - delta.dot(across)) > 2.5:
				continue
			var score := absf(field.w - 2.5)
			if score < error:
				error = score
				centre = point
				half_width = width
		if half_width <= 0.0:
			continue
		centre.y = layout.ground_y(centre.x, centre.z)
		var a := centre - across * (half_width + 1.7)
		var b := centre + across * (half_width + 1.7)
		var nearby := _near(centre)
		var lanes := {}
		for li: int in nearby:
			if nearby[li][0] <= half_width + 4.0:
				lanes[li] = nearby[li][1]
				# Incoming turns are not in the pre-connector spatial index.
				for conn in l_feeds[li]:
					lanes[conn] = l_len[conn]
		pedestrian_crossings.append({"a": a, "b": b, "away": -heading, "phase": signal_phases[pole], "lanes": lanes})


static func pedestrian_phase_open(time: float, phase: float) -> bool:
	# Give the last vehicle that entered on green time to clear the zebra.
	var cycle := fposmod(time / SIGNAL_CYCLE + phase, 1.0)
	return cycle >= 0.57 and cycle < 0.89


func pedestrian_crossing_clear(crossing: Dictionary, player: Vector3) -> bool:
	if not pedestrian_phase_open(signal_time, float(crossing["phase"])):
		return false
	var a: Vector3 = crossing["a"]
	var b: Vector3 = crossing["b"]
	var start := Vector2(a.x, a.z)
	var end := Vector2(b.x, b.z)
	var me := Vector2(player.x, player.z)
	if absf(player.y - a.y) < 3.0 and Geometry2D.get_closest_point_to_segment(me, start, end).distance_to(me) < 3.2:
		return false
	var lanes: Dictionary = crossing["lanes"]
	for li: int in lanes:
		var at := float(lanes[li])
		for id: int in l_cars[li]:
			if knocked.has(id):
				continue
			var s := car_s(id, now)
			if not l_loop[li] and absf(s - at) > 32.0:
				continue
			var pos := car_position(id)
			var here := Vector2(pos.x, pos.z)
			if Geometry2D.get_closest_point_to_segment(here, start, end).distance_to(here) < 3.1:
				return false
			var speed := car_speed(id)
			if speed < 0.5:
				continue
			var d := lane_dir(li, s)
			var ahead := here + Vector2(d.x, d.z) * (4.0 + speed * 1.6)
			if Geometry2D.segment_intersects_segment(here, ahead, start, end) != null:
				return false
	return true


func _connect() -> void:
	var base_count := l_base.size()
	_seg_grid.clear()
	for li in base_count:
		var lp: PackedVector3Array = _lane_pts[li]
		for i in lp.size() - 1:
			var m := (lp[i] + lp[i + 1]) * 0.5
			var k := Vector2i(floori(m.x / 32.0), floori(m.z / 32.0))
			if not _seg_grid.has(k):
				_seg_grid[k] = PackedInt64Array()
			_seg_grid[k].append((li << 13) | i)
	for li in base_count:
		if l_loop[li]:
			continue
		var lp: PackedVector3Array = _lane_pts[li]
		# The end: into every lane it meets (not back the way it came).
		var E := lp[-1]
		var dE := lane_dir(li, l_len[li] - 1.5)
		var nb := _near(E)
		for m in nb:
			if l_piece[m] == l_piece[li]:
				continue
			var nr: Array = nb[m]
			var s_join := float(nr[1]) + maxf(6.0, float(nr[0]) * 0.6)
			if not l_loop[m] and s_join > l_len[m] - 14.0:
				continue
			var P := lane_point(m, s_join)
			var dM := lane_dir(m, s_join)
			if dM.dot(dE) < -0.3 or (P - E).dot(dE) < 0.5:
				continue
			var c := _connector(E, dE, P, dM, li, m, s_join)
			if c >= 0:
				l_ends[li].append(c)
		# The start: an exit from every lane passing by.
		var S := lp[0]
		var dS := lane_dir(li, 1.5)
		nb = _near(S)
		for m in nb:
			if l_piece[m] == l_piece[li]:
				continue
			var nr: Array = nb[m]
			var s_exit := float(nr[1]) - maxf(6.0, float(nr[0]) * 0.6)
			if l_loop[m]:
				s_exit = fposmod(s_exit, l_len[m])
			elif s_exit < 4.0 or s_exit > l_len[m] - LOOK - 2.0:
				continue  # (near its end: the end's connectors cover it)
			var P := lane_point(m, s_exit)
			var dM := lane_dir(m, s_exit)
			if dM.dot(dS) < -0.3 or (S - P).dot(dM) < 0.5:
				continue
			var c := _connector(P, dM, S + dS * 4.0, dS, m, li, 4.0)
			if c >= 0:
				l_exits[m].append([s_exit, c])
	# Dead ends: turn round into the nearest lane of the same piece going back.
	for li in base_count:
		if l_loop[li] or not (l_ends[li] as Array).is_empty():
			continue
		var E: Vector3 = (_lane_pts[li] as PackedVector3Array)[-1]
		var dE := lane_dir(li, l_len[li] - 1.5)
		var best := -1
		var bd := 30.0
		for m in base_count:
			if m == li or l_piece[m] != l_piece[li] or l_loop[m]:
				continue
			var d := E.distance_to((_lane_pts[m] as PackedVector3Array)[0])
			if d < bd and lane_dir(m, 1.5).dot(dE) < -0.5:
				bd = d
				best = m
		if best >= 0:
			var P := lane_point(best, 3.0)
			var c := _connector(E, dE, P, lane_dir(best, 3.0), li, best, 3.0, 6.0)
			if c < 0:
				# (A U-turn may clip a corner: allow it.)
				c = _connector(E, dE, P, lane_dir(best, 3.0), li, best, 3.0, 6.0, false)
			l_ends[li].append(c)
	for li in base_count:
		(l_exits[li] as Array).sort_custom(func(a, b): return a[0] < b[0])
	# Pair parallel same-direction lanes on multi-lane roads for obstacle bypass / lane changes.
	for li in base_count:
		if l_adj[li] >= 0 or l_piece[li] < 0:
			continue
		var d_a := lane_dir(li, l_len[li] * 0.5)
		var p_a := lane_point(li, l_len[li] * 0.5)
		for lj in range(li + 1, base_count):
			if l_piece[lj] != l_piece[li] or l_adj[lj] >= 0 or l_loop[li] != l_loop[lj]:
				continue
			if absf(l_len[li] - l_len[lj]) > 14.0:
				continue
			if d_a.dot(lane_dir(lj, l_len[lj] * 0.5)) > 0.92 and p_a.distance_to(lane_point(lj, l_len[lj] * 0.5)) < 6.5:
				l_adj[li] = lj
				l_adj[lj] = li
				break
	_match_signals(base_count)
	_seg_grid.clear()


## A curved connector lane from (A, dA) to (B, dB) joining lane `to` at s_to.
func _connector(A: Vector3, dA: Vector3, B: Vector3, dB: Vector3, from: int, to: int, s_to: float, handle := -1.0,
		check := true) -> int:
	var d := A.distance_to(B)
	var h := handle if handle > 0.0 else d * 0.45
	var c1 := A + dA * h
	var c2 := B - dB * h
	var line := PackedVector2Array()
	var n := maxi(4, int(d / 1.5))
	for i in n + 1:
		var t := float(i) / n
		var u := 1.0 - t
		var p := A * u * u * u + c1 * 3.0 * u * u * t + c2 * 3.0 * u * t * t + B * t * t * t
		line.append(Vector2(p.x, p.z))
	# Never across a block (a lane end that happens to be near a parallel street).
	for i in range(1, line.size() - 1 if check else 1):
		var bi := layout.block_at(line[i].x, line[i].y)
		if bi >= 0 and layout.blocks[bi]["kind"] in ["block", "plaza", "green", "park"]:
			return -1
	# Heights: ease between the two ends (a connector up on the bridge deck
	# stays on the deck instead of dropping to the terrain under it). The
	# island ramp lands on its roundabout only ~0.3–1 m above the ground
	# beside it, so anything off the terrain by more than a kerb counts;
	# and a connector never dips below the street it crosses.
	var on_level := absf(A.y - layout.terrain.road_y(A.x, A.z)) > 0.3 or absf(B.y - layout.terrain.road_y(B.x, B.z)) > 0.3
	var hf := Callable()
	if on_level:
		var a2 := Vector2(A.x, A.z)
		var span := maxf(a2.distance_to(Vector2(B.x, B.z)), 0.01)
		var terrain := layout.terrain
		hf = func(x: float, z: float) -> float:
			return maxf(lerpf(A.y, B.y, clampf(a2.distance_to(Vector2(x, z)) / span, 0.0, 1.0)) - 0.02, terrain.road_y(x, z))
	var id := _add_lane(line, false, minf(l_v[from], l_v[to]) * 0.8, -1, [], hf)
	l_next[id] = to
	l_snext[id] = s_to
	l_feeds[to].append(id)
	return id


func _bake_texture() -> void:
	pts = PackedVector3Array()
	for li in l_base.size():
		pts.append(Vector3(l_n[li], float(l_loop[li]), 0.0))  # header
		l_base[li] = pts.size()
		pts.append_array(_lane_pts[li])
	var rows := maxi(1, ceili(float(pts.size()) / TEX_W))
	var data := PackedFloat32Array()
	data.resize(TEX_W * rows * 4)
	for i in pts.size():
		data[i * 4] = pts[i].x
		data[i * 4 + 1] = pts[i].y
		data[i * 4 + 2] = pts[i].z
	var img := Image.create_from_data(TEX_W, rows, false, Image.FORMAT_RGBAF, data.to_byte_array())
	_tex = ImageTexture.create_from_image(img)


func lane_count() -> int:
	return l_base.size()


func total_lane_length() -> float:
	var t := 0.0
	for li in l_base.size():
		if l_next[li] < 0:
			t += l_len[li]
	return t


# ------------------------------------------------------------------- cars
func _spawn_cars(meshes: Array) -> void:
	if density <= 0.0:
		return
	var kinds: Array = []
	for k in meshes.size():
		if meshes[k] != null:
			kinds.append(k)
	if kinds.is_empty():
		return
	for li in l_base.size():
		if l_next[li] >= 0:
			continue
		var L: float = l_len[li]
		var n := int(L / SPACING * density + _rng.randf())
		if not l_loop[li]:
			n = mini(n, int((L - LOOK) / 16.0))
		var ss: Array = []
		for i in n:
			ss.append((float(i) + _rng.randf_range(0.1, 0.7)) * (L - (0.0 if l_loop[li] else LOOK)) / maxf(n, 1))
		for s in ss:
			var id := c_lane.size()
			c_lane.append(li)
			c_s0.append(s)
			c_t0.append(now)
			c_v.append(l_v[li])
			c_stop.append(NO_STOP)
			c_ease.append(EASE)
			c_ev.append(0.0)
			c_ek.append(EV_NONE)
			c_xi.append(0)
			c_book.append(-1)
			c_wait.append(-1.0)
			var k: int = kinds[0]
			# (District character: CityWorld.kind_weight, by which side of
			# the strait the lane starts.)
			var west := lane_point(li, 0.0).x < CityLayout.RIVER_EDGE
			var tot := 0.0
			for kk in kinds:
				tot += CityWorld.kind_weight(kk, west)
			var r := _rng.randf() * tot
			var acc := 0.0
			for kk in kinds:
				acc += CityWorld.kind_weight(kk, west)
				if r <= acc:
					k = kk
					break
			c_kind.append(k)
			var col: Color = CityWorld.CAR_COLORS[_rng.randi() % CityWorld.CAR_COLORS.size()]
			c_col.append(CityWorld.kind_colour(k, col))
			c_slot.append(-1)
			c_grp.append(-1)
			(l_cars[li] as Array).append(id)
			var ex: Array = l_exits[li]
			var xi := 0
			while xi < ex.size() and float(ex[xi][0]) <= s:
				xi += 1
			c_xi[id] = xi
			_reset_signal(id, s)
	for id in c_lane.size():
		_schedule(id)


func car_count() -> int:
	return c_lane.size()


## Distance along the lane at time t (the shader's path_s).
func car_s(id: int, t: float) -> float:
	var s := _s_lin(id, t)
	var stop := c_stop[id]
	var e := c_ease[id]
	var u := s - (stop - e)
	if u > 0.0:
		s = stop - e + u - u * u / (4.0 * e) if u < 2.0 * e else stop
	return s


func _s_lin(id: int, t: float) -> float:
	var dt := maxf(t - c_t0[id], 0.0)
	var v := c_v[id]
	if v >= 0.0:
		return c_s0[id] + v * dt
	var x := -v * dt
	return c_s0[id] + (x * x / (4.0 * EASE) if x <= 2.0 * EASE else x - EASE)


## When the un-eased distance reaches s.
func _t_lin(id: int, s: float) -> float:
	var d := s - c_s0[id]
	if d <= 0.0:
		return c_t0[id]
	var v := c_v[id]
	if v > 0.0:
		return c_t0[id] + d / v
	if v == 0.0:
		return INF
	var x := sqrt(4.0 * EASE * d) if d <= EASE else d + EASE
	return c_t0[id] + x / -v


func car_position(id: int) -> Vector3:
	return lane_point(c_lane[id], car_s(id, now))


func _at_rest(id: int) -> bool:
	return c_stop[id] < NO_STOP and _s_lin(id, now) >= c_stop[id] + c_ease[id] - 0.01


## Speed along the lane now.
func car_speed(id: int) -> float:
	return (car_s(id, now + 0.02) - car_s(id, now - 0.02)) / 0.04 if now > 0.02 else maxf(c_v[id], 0.0)


## Carry on from where the car is, at its current speed, up to the lane's
## speed (pulling away smoothly when slower), towards `stop`. (A stop can't
## be nearer than the car's braking distance.)
func _rebase(id: int, _from_rest := false, stop := NO_STOP) -> void:
	var s := car_s(id, now)
	var v := l_v[c_lane[id]]
	var vc := clampf(car_speed(id), 0.0, v)
	if vc >= v - 0.05:
		c_s0[id] = s
		c_t0[id] = now
		c_v[id] = v
	else:
		# On the pulling-away curve at the point where its speed is vc.
		var x := 2.0 * EASE * vc / v
		c_s0[id] = s - x * x / (4.0 * EASE)
		c_t0[id] = now - x / v
		c_v[id] = -v
	if stop < NO_STOP:
		# Braking starts `ease` before the stop (in un-eased distance): the
		# full EASE when there's room, harder when there isn't.
		var lin_now := _s_lin(id, now)
		c_stop[id] = maxf(stop, lin_now + MIN_EASE)
		c_ease[id] = clampf(c_stop[id] - lin_now, MIN_EASE, EASE)
	else:
		c_stop[id] = NO_STOP
		c_ease[id] = EASE
	_dirty(id)


func _leader(id: int) -> int:
	var cs: Array = l_cars[c_lane[id]]
	var i := cs.find(id)
	return cs[i + 1] if i >= 0 and i + 1 < cs.size() else -1


func _follower(id: int) -> int:
	var cs: Array = l_cars[c_lane[id]]
	var i := cs.find(id)
	return cs[i - 1] if i > 0 else -1


func _reset_signal(id: int, s: float) -> void:
	var index := 0
	var stops: Array = through_signals.get(c_lane[id], [])
	while index < stops.size() and float(stops[index][0]) - STOP_MARGIN < s + MIN_EASE:
		index += 1
	if stops.is_empty():
		_next_signal.erase(id)
	else:
		_next_signal[id] = index


## Next event from the car's current motion.
func _schedule(id: int) -> void:
	var li := c_lane[id]
	var s := car_s(id, now)
	if l_next[li] >= 0:
		c_ek[id] = EV_JOIN
		c_ev[id] = _t_lin(id, l_len[li])
		return
	var ex: Array = l_exits[li]
	var xi := c_xi[id]
	if _next_signal.has(id):
		var stops: Array = through_signals[li]
		var index := int(_next_signal[id])
		if index < stops.size():
			var decision := float(stops[index][0]) - SIGNAL_LOOK
			if xi >= ex.size() or decision <= float(ex[xi][0]):
				c_ek[id] = EV_SIGNAL
				c_ev[id] = maxf(now, _t_lin(id, decision))
				return
	if xi < ex.size():
		c_ek[id] = EV_EXIT
		c_ev[id] = _t_lin(id, float(ex[xi][0]))
		return
	if l_loop[li]:
		c_ek[id] = EV_LOOP
		c_ev[id] = _t_lin(id, l_len[li])
		return
	if c_book[id] >= 0:
		c_ek[id] = EV_END
		c_ev[id] = _t_lin(id, l_len[li])
		return
	c_ek[id] = EV_DECIDE
	var decision_at := l_len[li] - (SIGNAL_LOOK if l_signals.has(li) else LOOK)
	c_ev[id] = maxf(now, _t_lin(id, decision_at)) if s < decision_at else now


func is_dormant(id: int) -> bool:
	return _dormant.has(id)


## Active (non-knocked, non-dormant) car ids on lanes within `r` metres of `p`.
func cars_near(p: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	var query := Rect2(p.x - r, p.z - r, r * 2.0, r * 2.0)
	for li in _l_rect.size():
		var list: Array = l_cars[li]
		if list.is_empty() or not _l_rect[li].intersects(query):
			continue
		for id in list:
			if not knocked.has(id) and not _dormant.has(id):
				out.append(int(id))
	return out


func _tod_share() -> float:
	if not is_inside_tree():
		return 1.0
	if not _atmo_checked or (_atmo != null and not is_instance_valid(_atmo)):
		_atmo_checked = true
		_atmo = get_tree().get_first_node_in_group("atmosphere") as Atmosphere
	if _atmo == null:
		return 1.0
	var h := _atmo.hour
	if h >= 1.0 and h <= 5.0:
		return 0.45
	if h > 5.0 and h < 7.5:
		return lerpf(0.45, 1.0, (h - 5.0) / 2.5)
	if (h >= 7.5 and h <= 9.5) or (h >= 17.0 and h <= 19.5):
		return 1.0
	if h > 9.5 and h < 11.0:
		return lerpf(1.0, 0.86, (h - 9.5) / 1.5)
	if h > 19.5 and h < 24.0:
		return lerpf(1.0, 0.52, (h - 19.5) / 4.5)
	if h < 1.0:
		return lerpf(0.52, 0.45, h)
	return 0.86


static func _car_priority(id: int) -> float:
	return float(absi((id + 1) * 2654435761) % 10000) / 10000.0


func _is_braking(id: int) -> bool:
	return c_stop[id] < NO_STOP and _s_lin(id, now) >= c_stop[id] - c_ease[id]


func _lane_slot_clear(li: int, s: float) -> bool:
	var L := l_len[li]
	for other in l_cars[li]:
		var ds := car_s(int(other), now) - s
		if l_loop[li]:
			ds = wrapf(ds, -L * 0.5, L * 0.5)
		if absf(ds) < GAP * 1.6:
			return false
	return true


func _process(dt: float) -> void:
	var frame := Engine.get_process_frames()
	if is_primary_clock:
		if _clock_frame != frame:
			_clock_frame = frame
			shared_now += dt
		now = shared_now
		RenderingServer.global_shader_parameter_set(&"traffic_time", now)
	else:
		if _clock_frame != frame:
			_clock_frame = frame
			shared_now += dt
			RenderingServer.global_shader_parameter_set(&"traffic_time", shared_now)
		now = shared_now
	for id in c_lane.size():
		if not _dormant.has(id) and c_ev[id] <= now:
			_event(id)
	_cull_t -= dt
	var cam: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam != null and cam.global_position.y < -100.0:
		return
	var rot_changed := cam != null and (-cam.global_basis.z).dot(_last_cam_fw) < 0.988
	if _cull_t <= 0.0 or rot_changed:
		_cull_t = 0.14
		if cam != null:
			_last_cam_fw = -cam.global_basis.z
		_cull()


func _event(id: int) -> void:
	var li := c_lane[id]
	match c_ek[id]:
		EV_JOIN:
			var to := l_next[li]
			_move_to(id, to, l_snext[li], false)
		EV_LOOP:
			c_s0[id] -= l_len[li]
			c_xi[id] = 0
			_reset_signal(id, car_s(id, now))
			_dirty(id)
			_schedule(id)
		EV_EXIT:
			var ex: Array = l_exits[li][c_xi[id]]
			c_xi[id] += 1
			var s := car_s(id, now)
			var to_lane := l_next[int(ex[1])]
			if c_stop[id] >= NO_STOP and absf(s - float(ex[0])) < 1.5 and _rng.randf() < TURN_P \
					and _stopped_count(to_lane) < 4 and _free(ex[1], now):
				_move_to(id, ex[1], 0.0, false)
			else:
				_schedule(id)
		EV_DECIDE:
			_decide(id)
		EV_SIGNAL:
			_through_signal(id)
		EV_END:
			if car_s(id, now) < l_len[li] - 0.6:
				c_ev[id] = now + 0.1  # (still easing in)
				return
			_move_to(id, c_book[id], 0.0, _at_rest(id))
		EV_FOLLOW:
			_follow(id)
		_:
			c_ev[id] = INF


## Travel time if this car releases the brake now, using the lane's same
## acceleration curve. Checking a green window must not alter a waiting car.
func _through_travel_time(id: int, at: float) -> float:
	if c_stop[id] >= NO_STOP:
		return maxf(_t_lin(id, at) - now, 0.0)
	var v := l_v[c_lane[id]]
	var distance := maxf(at - car_s(id, now), 0.0)
	var x := 2.0 * EASE * clampf(car_speed(id) / v, 0.0, 1.0)
	var target := distance + x * x / (4.0 * EASE)
	return (sqrt(4.0 * EASE * target) - x if target <= EASE else target + EASE - x) / v


func _through_signal(id: int) -> void:
	var stop: Array = through_signals[c_lane[id]][_next_signal[id]]
	var leader := _leader(id)
	if leader >= 0 and c_stop[leader] < NO_STOP:
		_queue_behind(id, leader)
		return
	var junction := float(stop[0])
	var phase := float(stop[1])
	if signal_allows_entry(signal_time, phase) and signal_allows_entry(signal_time + _through_travel_time(id, junction), phase):
		if c_stop[id] < NO_STOP:
			_rebase(id)
		_next_signal[id] += 1
		var following := _follower(id)
		if following >= 0 and c_ek[following] == EV_FOLLOW:
			c_ev[following] = minf(c_ev[following], now + FOLLOW_STAGGER)
		_schedule(id)
		return
	var line := junction - STOP_MARGIN
	if c_stop[id] >= NO_STOP or (_at_rest(id) and car_s(id, now) < line - 1.5):
		_rebase(id, false, line)
		var following := _follower(id)
		if following >= 0:
			_queue_behind(following, id)
	c_ev[id] = now + 0.3


## At a street's end: pick a way on with a gap, else stop at the line and
## look again shortly.
func _decide(id: int) -> void:
	var li := c_lane[id]
	var phase := float(l_signals.get(li, -1.0))
	var stop_at := l_len[li] - STOP_MARGIN if phase >= 0.0 else l_len[li]
	var lead := _leader(id)
	if lead >= 0:
		if c_stop[lead] < NO_STOP:
			# Not first in the queue: wait behind.
			_queue_behind(id, lead)
			return
		# The car ahead is turning off: brake for the line meanwhile.
		if c_stop[id] >= NO_STOP:
			_rebase(id, false, stop_at)
			var f0 := _follower(id)
			if f0 >= 0:
				_queue_behind(f0, id)
		c_ek[id] = EV_DECIDE
		c_ev[id] = now + 0.2
		return
	var ends: Array = (l_ends[li] as Array).duplicate()
	if ends.is_empty():
		c_ev[id] = INF
		return
	_shuffle(ends)
	var waited := c_wait[id] >= 0.0 and now - c_wait[id] > 9.0
	var pick := -1
	# When it would reach the line going on now, and how fast.
	var saved := [c_s0[id], c_t0[id], c_v[id], c_stop[id], c_ease[id]]
	if c_stop[id] < NO_STOP:
		_rebase(id)
	var t_line := maxf(now, _t_lin(id, l_len[li]))
	var v_in := clampf((car_s(id, t_line) - car_s(id, t_line - 0.05)) / 0.05, 0.0, l_v[li])
	var green := phase < 0.0 or signal_allows_entry(signal_time + t_line - now, phase)
	if green:
		for c in ends:
			if _free(c, t_line, v_in):
				pick = c
				break
	if pick < 0 or saved[3] >= NO_STOP:
		c_s0[id] = saved[0]
		c_t0[id] = saved[1]
		c_v[id] = saved[2]
		c_stop[id] = saved[3]
		c_ease[id] = saved[4]
		_dirty(id)
	if pick < 0 and waited and green:
		# Waited long enough: take any gap that's merely tight.
		for c in ends:
			if _free(c, t_line, v_in, true):
				pick = c
				break
	if pick < 0:
		# Stop at the line (or keep waiting there).
		if c_stop[id] >= NO_STOP:
			_rebase(id, false, stop_at)
			c_wait[id] = now
			var f := _follower(id)
			if f >= 0:
				_queue_behind(f, id)
		elif _at_rest(id) and car_s(id, now) < stop_at - 1.5:
			# Parked short of the line (it was queued behind a car that has
			# since turned off): creep up to the line instead of sitting there.
			_rebase(id, true, stop_at)
			var f2 := _follower(id)
			if f2 >= 0:
				c_ek[f2] = EV_FOLLOW
				c_ev[f2] = now + FOLLOW_STAGGER
		if c_wait[id] < 0.0:
			c_wait[id] = now
		c_ek[id] = EV_DECIDE
		c_ev[id] = now + 0.32
		return
	c_book[id] = pick
	c_wait[id] = -1.0
	_reserve(pick, t_line)
	if saved[3] < NO_STOP:
		var f := _follower(id)
		if f >= 0:
			c_ek[f] = EV_FOLLOW
			c_ev[f] = now + FOLLOW_STAGGER
	_schedule(id)


func _shuffle(a: Array) -> void:
	for i in range(a.size() - 1, 0, -1):
		var j := _rng.randi_range(0, i)
		var t = a[i]
		a[i] = a[j]
		a[j] = t


## Close up behind a stopped (or stopping) leader.
func _queue_behind(id: int, lead: int) -> void:
	if c_stop[lead] >= NO_STOP:
		_schedule(id)
		return
	var target := c_stop[lead] - GAP
	if c_stop[id] > target + 0.01 or c_stop[id] >= NO_STOP:
		_rebase(id, _at_rest(id), target)
		var f := _follower(id)
		if f >= 0:
			_queue_behind(f, id)
	c_ek[id] = EV_FOLLOW
	c_ev[id] = INF


## The car ahead moved off: once at rest, pull away (keeping behind it).
func _follow(id: int) -> void:
	if knocked.has(id) or _held.has(id):
		return   # Remain stopped while the lane is still obstructed.
	var lead := _leader(id)
	var lead_slow := lead >= 0 and (c_stop[lead] < NO_STOP or c_v[lead] < 0.0)
	if c_stop[id] < NO_STOP and not _at_rest(id) and lead_slow:
		# Still braking behind a car that's only pulling away: stop, then go.
		c_ek[id] = EV_FOLLOW
		c_ev[id] = _t_lin(id, c_stop[id] + c_ease[id])
		return
	var stop := NO_STOP
	if lead >= 0 and c_stop[lead] < NO_STOP:
		stop = c_stop[lead] - GAP
		# Multi-lane obstacle bypass: if stuck behind a knocked/held car on a multi-lane
		# road and the adjacent parallel lane is clear, merge into it instead of deadlocking.
		var li_cur := c_lane[id]
		var adj := l_adj[li_cur] if li_cur < l_adj.size() else -1
		if adj >= 0 and (knocked.has(lead) or _held.has(lead)):
			var s_cur := car_s(id, now)
			if s_cur > 10.0 and s_cur < l_len[adj] - LOOK - 8.0 and _lane_slot_clear(adj, s_cur):
				_move_to(id, adj, s_cur, _at_rest(id))
				return
		if stop <= car_s(id, now) + 2.0:
			c_ek[id] = EV_FOLLOW
			c_ev[id] = now + 1.8 if (adj >= 0 and (knocked.has(lead) or _held.has(lead))) else INF
			return
	_rebase(id, false, stop)
	var f := _follower(id)
	if f >= 0 and c_stop[f] < NO_STOP:
		c_ek[f] = EV_FOLLOW
		c_ev[f] = now + FOLLOW_STAGGER
	_schedule(id)


## Onto lane `to` at s (from a connector, or into one).
func _move_to(id: int, to: int, s: float, from_rest: bool) -> void:
	var old := c_lane[id]
	var f := _follower(id)
	(l_cars[old] as Array).erase(id)
	var vc := 0.0 if from_rest else car_speed(id)
	c_lane[id] = to
	c_s0[id] = s
	c_t0[id] = now
	c_v[id] = l_v[to]
	c_stop[id] = NO_STOP
	c_ease[id] = EASE
	if vc < l_v[to] - 0.05:
		# Pull away from the speed it had.
		var x := 2.0 * EASE * vc / l_v[to]
		c_s0[id] = s - x * x / (4.0 * EASE)
		c_t0[id] = now - x / l_v[to]
		c_v[id] = -l_v[to]
	c_book[id] = -1
	c_wait[id] = -1.0
	# Into the lane's car order by s.
	var cs: Array = l_cars[to]
	var at := cs.size()
	for i in cs.size():
		if car_s(cs[i], now) > s:
			at = i
			break
	cs.insert(at, id)
	var ex: Array = l_exits[to]
	var xi := 0
	while xi < ex.size() and float(ex[xi][0]) <= s + 0.5:
		xi += 1
	c_xi[id] = xi
	_reset_signal(id, s)
	# Behind a queue already there.
	var lead := _leader(id)
	if lead >= 0 and c_stop[lead] < NO_STOP:
		_queue_behind(id, lead)
	else:
		_schedule(id)
	if f >= 0 and c_ek[f] == EV_FOLLOW:
		c_ev[f] = minf(c_ev[f], now + FOLLOW_STAGGER)
	_dirty(id)


func _stopped_count(li: int) -> int:
	if li < 0 or li >= l_cars.size():
		return 0
	var n := 0
	for cid in l_cars[li]:
		if c_stop[int(cid)] < NO_STOP:
			n += 1
	return n


## No car on (or about to join) the connector's target near where it joins,
## and the connector itself clear.
func _free(conn: int, t: float, v_in := -1.0, tight := false) -> bool:
	if not (l_cars[conn] as Array).is_empty():
		var last: int = (l_cars[conn] as Array)[0]
		if car_s(last, now) < 10.0:
			return false
	var to := l_next[conn]
	var s_to := l_snext[conn]
	var vc := l_v[conn]
	var lc := l_len[conn]
	var arrive := t + lc / maxf(vc, 1.0)
	if v_in >= 0.0 and v_in < vc:
		# From (near) rest: slower through the connector, slower onto the lane.
		var a := vc * vc / (2.0 * EASE)
		var v_end := minf(vc, sqrt(v_in * v_in + 2.0 * a * lc))
		arrive = t + (v_end - v_in) / a + maxf(lc - (v_end * v_end - v_in * v_in) / (2.0 * a), 0.0) / vc
		vc = v_end
	# A car behind on the lane closes the distance while this one gets up to speed.
	var lost := EASE * pow(1.0 - clampf(vc / l_v[to], 0.0, 1.0), 2.0) * 1.3
	var L := l_len[to]
	for k in l_cars[to]:
		var ds := car_s(k, arrive) - s_to
		if l_loop[to]:
			ds = wrapf(ds, -L * 0.5, L * 0.5)
		# Do not block the box: if a stopped car sits just past s_to, hold at the stop line.
		if not tight and c_stop[k] < NO_STOP and ds >= -4.0 and ds < GAP * 1.9:
			return false
		if (ds > -8.5 and ds < 8.5) if tight else (ds > -16.0 - lost and ds < 12.0):
			return false
	# Cars on other connectors into this lane, and cars that have booked one:
	# keep clash checking active even when tight (smaller margin) to prevent junction overlaps.
	var vt := l_v[to]
	var c_back := 10.0 if tight else (20.0 + lost)
	var c_fwd := 9.0 if tight else 16.0
	var clash := func(s_k: float, t_k: float) -> bool:
		var ds := s_k + (arrive - t_k) * vt * (0.8 if arrive > t_k else 1.0) - s_to
		if l_loop[to]:
			ds = wrapf(ds, -L * 0.5, L * 0.5)
		return ds > -c_back and ds < c_fwd
	for c2 in l_feeds[to]:
		if c2 == conn:
			continue
		for k in l_cars[c2]:
			if clash.call(l_snext[c2], _t_lin(k, l_len[c2])):
				return false
	var res: Array = _res.get(to, [])
	for i in range(res.size() - 1, -1, -1):
		var r: Array = res[i]
		if float(r[1]) < now - 3.0:
			res.remove_at(i)
		elif clash.call(float(r[0]), float(r[1])):
			return false
	return true


var _res := {}   # lane -> [[s, arrival time], ...] booked joins


func _reserve(conn: int, t: float) -> void:
	var to := l_next[conn]
	if not _res.has(to):
		_res[to] = []
	_res[to].append([l_snext[conn], t + l_len[conn] / maxf(l_v[conn], 1.0)])


# --------------------------------------------------------------- drawing
## Per kind three LODs: near (full), mid (_lod1), far (boxes); group index
## = kind * 3 + band.
func _make_groups(meshes: Array, far_meshes: Array, mid_meshes: Array) -> void:
	for k in meshes.size():
		var pair: Array = []
		for band in 3:
			var far := band == 2
			var src: Mesh = [meshes[k], mid_meshes[k], far_meshes[k]][band]
			if src == null:
				pair.append(null)
				continue
			var m: Mesh = src.duplicate()
			for i in m.get_surface_count():
				var old := m.surface_get_material(i) as ShaderMaterial
				if old:
					var sm := ShaderMaterial.new()
					var finish_v = old.get_shader_parameter("finish")
					var is_sealed := bool(old.get_shader_parameter("sealed")) if old.get_shader_parameter("sealed") != null else false
					# (sealed shells: opaque glass with the traced cabin in PATH_SHADER)
					var is_glass := not far and finish_v != null and int(finish_v) == 2 and not is_sealed
					sm.shader = PATH_BEAM_SHADER if old.shader == CityWorld.BEAM_SHADER else \
						(PATH_AO_SHADER if old.shader == CityWorld.AO_SHADER else \
						(preload("res://src/world/shaders/traffic_path_glass.gdshader") if is_glass else PATH_SHADER))
					# ("finish" was missing: moving cars lost their clear-coat
					# paint, glass reflections and chrome – plain plastic.)
					for p in ["tint", "use_instance_color", "emission", "roughness", "finish", "sealed", "body_min", "body_max"]:
						sm.set_shader_parameter(p, old.get_shader_parameter(p))
					if not far and old.get_shader_parameter("has_bake"):
						sm.set_shader_parameter("bake_tex", old.get_shader_parameter("bake_tex"))
						sm.set_shader_parameter("has_bake", true)
					if sm.shader == PATH_SHADER:
						var tint_v = old.get_shader_parameter("tint")
						var em_v := float(old.get_shader_parameter("emission"))
						var is_tail := false
						var is_turn := false
						if tint_v is Color:
							var tc := tint_v as Color
							is_tail = em_v > 0.5 and tc.r > 0.45 and tc.g < 0.12 and tc.b < 0.12
							is_turn = em_v > 0.4 and tc.r > 0.85 and tc.g > 0.35 and tc.b < 0.15
						sm.set_shader_parameter("is_tail_lamp", is_tail)
						sm.set_shader_parameter("is_turn_lamp", is_turn)
						sm.set_shader_parameter("is_far_lod", far)
					sm.set_shader_parameter("lane_tex", _tex)
					m.surface_set_material(i, sm)
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.use_custom_data = true
			mm.mesh = m
			mm.instance_count = 0
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "Cars_%s%s" % [CityWorld.CAR_KINDS[k][0], ["", "_mid", "_far"][band]]
			mmi.multimesh = mm
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mmi)
			pair.append(mm)
		_groups.append(pair)
		for band in 3:
			_drawn.append([])
			_buffers.append(PackedFloat32Array())


## Which cars are drawn (and at which LOD): in range and roughly in view.
func _cull() -> void:
	if _groups.is_empty():
		return
	var cam: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	var cp := cam.global_position if cam else Vector3.ZERO
	var fw := -cam.global_basis.z if cam else Vector3.FORWARD
	var cos_lim := -1.0
	if cam:
		var vs := get_viewport().get_visible_rect().size
		var aspect := vs.x / maxf(vs.y, 1.0)
		var half := atan(tan(deg_to_rad(cam.fov) * 0.5) * sqrt(1.0 + aspect * aspect))
		cos_lim = cos(minf(half + deg_to_rad(28.0), PI * 0.5 - 0.01))
	var lists: Array = []
	for g in _groups.size() * 3:
		lists.append([])
	var nr2 := near_range * near_range
	var mr2 := mid_range * mid_range
	var fr2 := far_range * far_range
	var tod_share := _tod_share()
	for id in c_lane.size():
		var prio := _car_priority(id)
		var p := car_position(id)
		var d := p - cp
		var d2 := d.length_squared()
		if _dormant.has(id):
			# Wake back up out of sight when time-of-day traffic rises and lane is clear.
			# (2026-11-27) …and only out of view or far off: past 90 m in plain
			# sight a car used to materialise on the open road.
			var seen := d.dot(fw) > sqrt(d2) * cos_lim and d2 < fr2 * 0.72
			if prio <= tod_share and d2 > nr2 and not seen and not knocked.has(id):
				var li := c_lane[id]
				var s_w := clampf(c_s0[id], 0.0, maxf(l_len[li] - 2.0, 0.0))
				if l_next[li] < 0 and _lane_slot_clear(li, s_w):
					_dormant.erase(id)
					c_s0[id] = s_w
					c_t0[id] = now
					c_v[id] = l_v[li]
					c_stop[id] = NO_STOP
					c_ease[id] = EASE
					c_book[id] = -1
					c_wait[id] = -1.0
					var cs: Array = l_cars[li]
					var at := cs.size()
					for ci in cs.size():
						if car_s(int(cs[ci]), now) > s_w:
							at = ci
							break
					cs.insert(at, id)
					_reset_signal(id, s_w)
					_schedule(id)
			c_grp[id] = -1
			c_slot[id] = -1
			continue
		var g := -1
		if d2 < fr2:
			var dist := sqrt(d2)
			if (dist < 35.0 or d.dot(fw) > dist * cos_lim) and not knocked.has(id):
				# LOD with hysteresis (±8 m round each switch) so a car holding
				# station near 90 m / 240 m doesn't flick between models.
				var was := c_grp[id] % 3 if c_grp[id] >= 0 else -1
				var nl := near_range + (8.0 if was == 0 else -8.0 if was > 0 else 0.0)
				var ml := mid_range + (8.0 if was <= 1 and was >= 0 else -8.0 if was == 2 else 0.0)
				g = c_kind[id] * 3 + (0 if dist < nl else (1 if dist < ml else 2))
		elif prio > tod_share and not knocked.has(id) and not _held.has(id) and l_next[c_lane[id]] < 0 and _follower(id) < 0:
			# Quiet-hours thinning: hibernate offscreen cars safely out of l_cars so nothing queues behind them.
			var li2 := c_lane[id]
			(l_cars[li2] as Array).erase(id)
			c_s0[id] = car_s(id, now)
			c_t0[id] = now
			c_ev[id] = INF
			_dormant[id] = true
		if g >= 0:
			c_grp[id] = g
			c_slot[id] = (lists[g] as Array).size()
			lists[g].append(id)
		else:
			c_grp[id] = -1
			c_slot[id] = -1
	var box := AABB(cp - Vector3(far_range, far_range, far_range), Vector3.ONE * far_range * 2.0)
	for g in lists.size():
		var mm: MultiMesh = _groups[g / 3][g % 3]
		if mm == null:
			continue
		var ids: Array = lists[g]
		if ids.size() > mm.instance_count:
			var capacity := maxi(8, mm.instance_count)
			while capacity < ids.size():
				capacity *= 2
			mm.instance_count = capacity
			_buffers[g].resize(capacity * 20)
		mm.visible_instance_count = ids.size()
		if not ids.is_empty():
			var buf := _buffers[g]
			var j := 0
			for id in ids:
				_write(buf, j, id)
				j += 20
			mm.buffer = buf
			mm.custom_aabb = box
		_drawn[g] = ids


## All car IDs currently rendered in the near band (band 0) for NearTrafficPool.
func near_drawn_ids() -> Array:
	var out: Array = []
	for k in _groups.size():
		var g := k * 3
		if g < _drawn.size() and not (_drawn[g] as Array).is_empty():
			out.append_array(_drawn[g] as Array)
	return out


## Turn indicator direction (-1 left, 0 off, +1 right) when booked onto a curved connector.
func _turn_signal(id: int) -> float:
	var conn := c_book[id]
	if conn < 0:
		var li := c_lane[id]
		if l_next[li] >= 0:
			conn = li
	if conn < 0 or l_len[conn] < 3.0:
		return 0.0
	var d0 := lane_dir(conn, 0.5)
	var d1 := lane_dir(conn, l_len[conn] - 0.5)
	var cross_y := d0.x * d1.z - d0.z * d1.x
	if absf(cross_y) < 0.25:
		return 0.0
	return 1.0 if cross_y > 0.0 else -1.0


## Keep the basis invertible for the rendering backend even though the shader
## uses these rows as motion data. Powers of two preserve the packed precision.
func _write(buf: PackedFloat32Array, j: int, id: int) -> void:
	buf[j] = 1.0; buf[j + 1] = float(l_base[c_lane[id]]) / 65536.0; buf[j + 2] = c_s0[id] / 1024.0; buf[j + 3] = c_v[id]
	buf[j + 4] = 0.0; buf[j + 5] = 1.0; buf[j + 6] = c_t0[id] / 1024.0; buf[j + 7] = c_stop[id]
	buf[j + 8] = 0.0; buf[j + 9] = 0.0; buf[j + 10] = 1.0; buf[j + 11] = c_ease[id]
	var col: Color = c_col[id].srgb_to_linear()
	buf[j + 12] = col.r; buf[j + 13] = col.g; buf[j + 14] = col.b; buf[j + 15] = 1.0
	var brake_f := 1.0 if _is_braking(id) else 0.0
	var lod_f := float(c_grp[id] % 3) * 0.5 if c_grp[id] >= 0 else 0.0
	var turn_f := _turn_signal(id)
	buf[j + 16] = brake_f; buf[j + 17] = lod_f; buf[j + 18] = turn_f; buf[j + 19] = 0.0


func _motion(id: int) -> Transform3D:
	return Transform3D(Vector3.RIGHT, Vector3(float(l_base[c_lane[id]]) / 65536.0, 1.0, 0.0),
		Vector3(c_s0[id] / 1024.0, c_t0[id] / 1024.0, 1.0), Vector3(c_v[id], c_stop[id], c_ease[id]))


## A drawn car's motion changed: update its instance now.
func _dirty(id: int) -> void:
	var g := c_grp[id]
	if g < 0 or c_slot[id] < 0:
		return
	var mm: MultiMesh = _groups[g / 3][g % 3]
	if mm == null or c_slot[id] >= mm.instance_count:
		return
	mm.set_instance_transform(c_slot[id], _motion(id))
	mm.set_instance_custom_data(c_slot[id], Color(1.0 if _is_braking(id) else 0.0, float(g % 3) * 0.5, _turn_signal(id), 0.0))


# ------------------------------------------------------------ yielding
## Cars braking for something that isn't traffic (the player's car):
## car id -> true. Cars behind them queue as usual.
var _held := {}
## Cars replaced by a real, physical car after you hit them (Wrecks): id ->
## true. Not drawn, no body; the slot holds its lane (cars behind queue)
## until release(). `obstacles`: where wrecks lie – cars brake for them too.
var knocked := {}
var obstacles: Array = []


func knock(id: int) -> void:
	if id < 0 or id >= c_lane.size() or knocked.has(id):
		return
	knocked[id] = true
	_rebase(id, _at_rest(id), car_s(id, now) + 0.5)
	c_ek[id] = EV_FOLLOW
	c_ev[id] = INF
	var f := _follower(id)
	if f >= 0:
		_queue_behind(f, id)


func release(id: int) -> void:
	if knocked.erase(id) and id < c_lane.size():
		_follow(id)


## Called a few times a second with the player's vehicle (or INF): cars
## among `ids` with it in their lane ahead stop short of it and queue; once
## it's gone they pull away (as behind a car that moved off).
func yield_to(p0: Vector3, ids: Array) -> void:
	var still := {}
	var pts: Array = ([p0] if p0.x < INF else []) + obstacles
	pts.append_array(Array(pedestrian_obstacles))
	for p: Vector3 in pts:
		for id: int in ids:
			if id < 0 or id >= c_lane.size():
				continue
			var s := car_s(id, now)
			var pos := lane_point(c_lane[id], s)
			var dir := lane_dir(c_lane[id], s)
			dir.y = 0.0
			if dir.length_squared() < 0.0001:
				continue
			dir = dir.normalized()
			var to := Vector3(p.x - pos.x, 0.0, p.z - pos.z)
			var ahead := to.dot(dir)
			if ahead < 1.0 or ahead > 26.0 or (to - dir * ahead).length() > 2.4 or absf(p.y - pos.y) > 3.0:
				continue
			if knocked.has(id) or still.has(id):
				continue
			still[id] = true
			var stop := s + ahead - 6.5
			if not _held.has(id) or (not _at_rest(id) and c_stop[id] > stop + 0.5):
				if c_stop[id] > stop + 0.5:
					_rebase(id, _at_rest(id), stop)
				c_ek[id] = EV_FOLLOW
				c_ev[id] = INF
				var f := _follower(id)
				if f >= 0:
					_queue_behind(f, id)
	for id in _held.keys():
		if not still.has(id):
			_held.erase(id)
			if id < c_lane.size():
				_follow(id)
	for id in still:
		_held[id] = true
