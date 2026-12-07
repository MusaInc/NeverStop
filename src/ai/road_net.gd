class_name RoadNet
extends RefCounted
## The shared road graph every AI driver uses.
##
## Built from CitySwing's lane network (Traffic.build_network: lanes each way,
## curved connectors through every junction and roundabout, the bridge
## roadway) for the island and the mainland, merged into one set of lanes and
## stitched where the bridge roadway meets Westbank's streets.
##
## Graph: nodes are junction points on lanes (lane starts/ends, every exit
## and every join), edges run along lanes and through connectors. Routing is
## a *flow field*: one reverse Dijkstra from a target fills `dist` for every
## node, and any number of units read their next hop from it – the cached,
## shared pathfinding the pursuit needs for dozens of units.

const STEP := Traffic.STEP
const CELL := 24.0

var lanes: Array = []                    # PackedVector3Array per lane (3 m spacing)
var lane_len := PackedFloat32Array()
var lane_loop := PackedByteArray()
var lane_speed := PackedFloat32Array()   # free-flow m/s for civilians
var lane_conn := PackedByteArray()       # 1 = junction connector
var lane_nodes: Array = []               # per lane: PackedInt32Array node ids, sorted by s
var node_lane := PackedInt32Array()
var node_s := PackedFloat32Array()
var node_pos := PackedVector3Array()
var out_edges: Array = []                # per node: PackedInt32Array [to, ...]
var out_cost: Array = []                 # per node: PackedFloat32Array
var in_edges: Array = []
var in_cost: Array = []
var _grid := {}                          # Vector2i -> PackedInt32Array of (lane << 12 | index)
var lane_next_choices: Array = []        # per lane: [[s, lane_to, s_to], ...] turn options (exits + end)


func build(layout: CityLayout) -> RoadNet:
	var lands: Array = [layout]
	if layout.mainland:
		lands.append(layout.mainland)
	var offs: Array = []
	var nets: Array = []
	for lay in lands:
		var tr := Traffic.new()
		tr.layout = lay
		tr.build_network()
		offs.append(lanes.size())
		nets.append(tr)
		for li in tr.lane_count():
			lanes.append(tr._lane_pts[li])
			lane_len.append(tr.l_len[li])
			lane_loop.append(tr.l_loop[li])
			lane_speed.append(tr.l_v[li])
			lane_conn.append(1 if tr.l_next[li] >= 0 else 0)
			lane_next_choices.append([])
	# Turn options, in merged ids.
	for ni in nets.size():
		var tr: Traffic = nets[ni]
		var o: int = offs[ni]
		for li in tr.lane_count():
			var ch: Array = lane_next_choices[li + o]
			for ex in tr.l_exits[li]:
				ch.append([float(ex[0]), int(ex[1]) + o, 0.0])
			for c in tr.l_ends[li]:
				if int(c) >= 0:
					ch.append([float(tr.l_len[li]), int(c) + o, 0.0])
			if tr.l_next[li] >= 0:
				ch.append([float(tr.l_len[li]), tr.l_next[li] + o, float(tr.l_snext[li])])
	_add_skyport(layout)
	_index()
	_stitch()
	_stitch_skyport()
	for tr in nets:
		tr.free()
	_build_graph()
	return self


var _sky_base := -1
var _sky: Array = []


## Skyport Island's lanes (SkyportIsland.lanes), when a game builds it.
func _add_skyport(layout: CityLayout) -> void:
	if not SkyportIsland.enabled:
		return
	_sky = SkyportIsland.lanes(layout, STEP)
	_sky_base = lanes.size()
	for l: Dictionary in _sky:
		var lp: PackedVector3Array = l["pts"]
		var L := 0.0
		for i in range(1, lp.size()):
			L += lp[i].distance_to(lp[i - 1])
		lanes.append(lp)
		lane_len.append(L)
		lane_loop.append(0)
		lane_speed.append(float(l["speed"]))
		lane_conn.append(0)
		var ch: Array = []
		for j in l["next"]:
			ch.append([L, _sky_base + int(j), 0.0])
		lane_next_choices.append(ch)


## Joins the bridge to the city's lanes at the cliff-top avenue: the lane
## arriving from the island carries on into the nearest city lane heading
## on; city lanes passing the bridge end can turn onto it.
func _stitch_skyport() -> void:
	if _sky_base < 0:
		return
	for k in _sky.size():
		var l: Dictionary = _sky[k]
		var li := _sky_base + k
		if l["city_end"]:
			var e: Vector3 = (lanes[li] as PackedVector3Array)[-1]
			var de := lane_dir(li, lane_len[li] - 1.5)
			var best := _nearest_city(e, de, 45.0)
			if not best.is_empty():
				(lane_next_choices[li] as Array).append([lane_len[li], int(best[0]), minf(float(best[1]) + 3.0, lane_len[int(best[0])])])
		if l["city_start"]:
			var s0: Vector3 = (lanes[li] as PackedVector3Array)[0]
			var ds := lane_dir(li, 1.5)
			var best2 := _nearest_city(s0, ds, 45.0)
			if not best2.is_empty():
				var cl := int(best2[0])
				(lane_next_choices[cl] as Array).append([maxf(float(best2[1]) - 3.0, 0.0), li, 0.0])


## [lane, s] of the nearest city lane point within max_d heading roughly dir.
func _nearest_city(p: Vector3, dir: Vector3, max_d: float) -> Array:
	var best: Array = []
	var bd := max_d
	for lj in _sky_base:
		if lane_conn[lj] == 1:
			continue
		var lq: PackedVector3Array = lanes[lj]
		for k in lq.size():
			var dd := Vector2(lq[k].x - p.x, lq[k].z - p.z).length()
			if dd < bd and lane_dir(lj, k * STEP).dot(dir) > 0.3:
				bd = dd
				best = [lj, k * STEP]
	return best


func _index() -> void:
	_grid.clear()
	for li in lanes.size():
		var lp: PackedVector3Array = lanes[li]
		for i in lp.size():
			var k := Vector2i(floori(lp[i].x / CELL), floori(lp[i].z / CELL))
			var cell: PackedInt32Array = _grid.get(k, PackedInt32Array())
			cell.append((li << 12) | i)
			_grid[k] = cell  # (packed arrays are values: write back)


## Lane ends with nowhere to go (the bridge roadway's far end, Westbank's
## streets that meet it) join the nearest lane heading on within 30 m.
func _stitch() -> void:
	for li in lanes.size():
		if lane_loop[li] == 1:
			continue
		var lp: PackedVector3Array = lanes[li]
		var e := lp[-1]
		# Only where the bridge roadway meets Westbank.
		if absf(e.x - CityLayout.APPROACH_END) > 80.0 or absf(e.z - CityLayout.BRIDGE_Z) > 80.0:
			continue
		var de := lane_dir(li, lane_len[li] - 1.5)
		# Nearest lane point on the *other* land heading the same way.
		var m := -1
		var ms := 0.0
		var md := 30.0
		for lj in lanes.size():
			if _same_land(li, lj) or lane_conn[lj] == 1:
				continue
			var lq: PackedVector3Array = lanes[lj]
			for k in lq.size():
				var dd := lq[k].distance_to(e)
				if dd < md and lane_dir(lj, k * STEP).dot(de) > 0.3 and (lq[k] - e).dot(de) > -2.0:
					md = dd
					m = lj
					ms = k * STEP
		if m < 0:
			continue
		var s: float = minf(ms + 3.0, lane_len[m])
		(lane_next_choices[li] as Array).append([lane_len[li], m, s])


func _same_land(a: int, b: int) -> bool:
	return (lanes[a][0] as Vector3).x > -100.0 == ((lanes[b][0] as Vector3).x > -100.0)


func _build_graph() -> void:
	# Node positions on each lane: start, end, every turn-off and every join.
	var marks: Array = []
	for li in lanes.size():
		marks.append({0.0: true, snappedf(lane_len[li], 0.01): true})
	for li in lanes.size():
		for c in lane_next_choices[li]:
			marks[li][snappedf(float(c[0]), 0.01)] = true
			marks[int(c[1])][snappedf(float(c[2]), 0.01)] = true
	lane_nodes.clear()
	for li in lanes.size():
		var ss: Array = marks[li].keys()
		ss.sort()
		var ids := PackedInt32Array()
		for s in ss:
			var sf := clampf(float(s), 0.0, lane_len[li])
			ids.append(node_lane.size())
			node_lane.append(li)
			node_s.append(sf)
			node_pos.append(lane_point(li, sf))
			out_edges.append(PackedInt32Array())
			out_cost.append(PackedFloat32Array())
			in_edges.append(PackedInt32Array())
			in_cost.append(PackedFloat32Array())
		lane_nodes.append(ids)
	for li in lanes.size():
		var ids: PackedInt32Array = lane_nodes[li]
		for k in ids.size() - 1:
			_edge(ids[k], ids[k + 1], node_s[ids[k + 1]] - node_s[ids[k]])
		if lane_loop[li] == 1 and ids.size() > 1:
			_edge(ids[-1], ids[0], 0.01)
		for c in lane_next_choices[li]:
			var a := node_at(li, float(c[0]))
			var b := node_at(int(c[1]), float(c[2]))
			if a >= 0 and b >= 0 and a != b:
				_edge(a, b, 0.5)


func _edge(a: int, b: int, cost: float) -> void:
	# (packed arrays are values: modify and write back)
	var oe: PackedInt32Array = out_edges[a]
	oe.append(b)
	out_edges[a] = oe
	var oc: PackedFloat32Array = out_cost[a]
	oc.append(maxf(cost, 0.01))
	out_cost[a] = oc
	var ie: PackedInt32Array = in_edges[b]
	ie.append(a)
	in_edges[b] = ie
	var ic: PackedFloat32Array = in_cost[b]
	ic.append(maxf(cost, 0.01))
	in_cost[b] = ic


func node_at(lane: int, s: float) -> int:
	var ids: PackedInt32Array = lane_nodes[lane]
	var best := -1
	var bd := 0.6
	for id in ids:
		var d := absf(node_s[id] - s)
		if d < bd:
			bd = d
			best = id
	return best


func node_count() -> int:
	return node_lane.size()


func lane_point(lane: int, s: float) -> Vector3:
	var lp: PackedVector3Array = lanes[lane]
	var n := lp.size()
	var f := s / STEP
	if lane_loop[lane] == 1:
		f = fposmod(f, float(n - 1))
	else:
		f = clampf(f, 0.0, n - 1.001)
	var i := int(f)
	return lp[i].lerp(lp[mini(i + 1, n - 1)], f - i)


func lane_dir(lane: int, s: float) -> Vector3:
	# (Clamped inside the lane: sampled past an end, both points were the end
	# point and this returned a fixed -Z – route prediction then took the
	# next junction's road for a U-turn.)
	var l := lane_len[lane]
	if lane_loop[lane] == 0:
		s = clampf(s, minf(1.5, l * 0.5), maxf(l - 1.5, l * 0.5))
	var d := lane_point(lane, s + 1.5) - lane_point(lane, s - 1.5)
	d.y = 0.0
	return d.normalized() if d.length_squared() > 1e-6 else Vector3.FORWARD


## Nearest lane point to p: {lane, s, dist, pos}. With a heading, lanes going
## the other way cost extra (so a car picks its own side of the road).
func nearest(p: Vector3, heading := Vector3.ZERO, max_d := 40.0, exclude := -1, skip_conn := false) -> Dictionary:
	Prof.begin("nearest")
	var best := {}
	var bscore := INF
	var r := int(ceil(max_d / CELL))
	var k0 := Vector2i(floori(p.x / CELL), floori(p.z / CELL))
	for dx in range(-r, r + 1):
		for dz in range(-r, r + 1):
			var key := k0 + Vector2i(dx, dz)
			if not _grid.has(key):
				continue
			var cell: PackedInt32Array = _grid[key]
			for code: int in cell:
				var li: int = code >> 12
				if li == exclude or (skip_conn and lane_conn[li] == 1):
					continue
				var i: int = code & 4095
				var q: Vector3 = (lanes[li] as PackedVector3Array)[i]
				var d := Vector2(q.x - p.x, q.z - p.z).length() + maxf(0.0, absf(q.y - p.y) - 5.0) * 2.0
				if d > max_d or d >= bscore:
					continue
				var score := d
				if heading != Vector3.ZERO:
					var dd := lane_dir(li, i * STEP)
					score += (1.0 - dd.dot(heading)) * 6.0
				if score < bscore:
					bscore = score
					best = {"lane": li, "s": i * STEP, "dist": d, "pos": q}
	Prof.end("nearest")
	return best
	Prof.end("nearest")


## Lane points near p on its own level: every lane within `max_d` (x/z)
## whose point lies within `max_dy` of p.y, nearest first, one per lane:
## [{lane, s, dist, dy, pos}, ...]. A bridge deck above or a street below
## the player never wins over the road they are standing beside.
func nearest_level(p: Vector3, max_d := 60.0, max_dy := 3.5, limit := 6) -> Array:
	var best := {}   # lane -> entry
	var r := int(ceil(max_d / CELL))
	var k0 := Vector2i(floori(p.x / CELL), floori(p.z / CELL))
	for dx in range(-r, r + 1):
		for dz in range(-r, r + 1):
			var key := k0 + Vector2i(dx, dz)
			if not _grid.has(key):
				continue
			for code: int in (_grid[key] as PackedInt32Array):
				var li: int = code >> 12
				if lane_conn[li] == 1:
					continue
				var i: int = code & 4095
				var q: Vector3 = (lanes[li] as PackedVector3Array)[i]
				var dy := absf(q.y - p.y)
				if dy > max_dy:
					continue
				var d := Vector2(q.x - p.x, q.z - p.z).length()
				if d > max_d:
					continue
				var score := d + dy * 1.5
				if not best.has(li) or score < float(best[li]["score"]):
					best[li] = {"lane": li, "s": i * STEP, "dist": d, "dy": dy, "pos": q, "score": score}
	var out: Array = best.values()
	out.sort_custom(func(a, b): return float(a["score"]) < float(b["score"]))
	return out.slice(0, limit)


## Next graph node at or after s on a lane.
func node_after(lane: int, s: float) -> int:
	var ids: PackedInt32Array = lane_nodes[lane]
	for id in ids:
		if node_s[id] >= s - 0.01:
			return id
	if lane_loop[lane] == 1 and ids.size() > 0:
		return ids[0]
	return ids[-1] if ids.size() > 0 else -1


# ------------------------------------------------------------- flow fields
class Field:
	var dist: PackedFloat32Array
	var target: Vector3
	var lane := -1
	var s := 0.0
	var time := 0.0


## Reverse Dijkstra from the lane node nearest `target`: dist[n] = road metres
## from node n to the target.
func flow_field(target: Vector3, heading := Vector3.ZERO) -> Field:
	Prof.begin("flow_field")
	var f := Field.new()
	f.target = target
	var n := node_count()
	f.dist = PackedFloat32Array()
	f.dist.resize(n)
	f.dist.fill(INF)
	var near := nearest(target, heading, 80.0)
	if near.is_empty():
		near = nearest(target, Vector3.ZERO, 400.0)
	if near.is_empty():
		Prof.end("flow_field")
		return f
	# Seed: the nodes either side of the target on its lane.
	var lane: int = near["lane"]
	f.lane = lane
	f.s = near["s"]
	var ids: PackedInt32Array = lane_nodes[lane]
	var heap_d := PackedFloat32Array()
	var heap_n := PackedInt32Array()
	for id in ids:
		var dd := node_s[id] - float(near["s"])
		if dd <= 0.0 or lane_loop[lane] == 1:
			var c := absf(dd)
			f.dist[id] = c
			_push(heap_d, heap_n, c, id)
	while heap_n.size() > 0:
		var top := _pop(heap_d, heap_n)
		var d: float = top[0]
		var u: int = top[1]
		if d > f.dist[u]:
			continue
		var ie: PackedInt32Array = in_edges[u]
		var ic: PackedFloat32Array = in_cost[u]
		for k in ie.size():
			var v := ie[k]
			var nd := d + ic[k]
			if nd < f.dist[v]:
				f.dist[v] = nd
				_push(heap_d, heap_n, nd, v)
	Prof.end("flow_field")
	return f
	Prof.end("flow_field")


## A flow field computed a slice at a time (so it never costs a frame
## spike): start(), then step(budget_usec) every frame until it returns true.
class FieldJob:
	var net
	var field: Field
	var hd := PackedFloat32Array()
	var hn := PackedInt32Array()
	var done := true

	func _init(p_net) -> void:
		net = p_net

	## Perf pass 2026-12: the search itself runs on a worker thread (it
	## only reads the finished road graph and its own arrays) – it was
	## ~1.1 ms of every pursuit frame, time-sliced on the main thread.
	## Without thread support it falls back to the time-sliced step().
	var _task := -1
	var _threaded := OS.has_feature("threads")

	func start(target: Vector3, heading := Vector3.ZERO) -> void:
		if _task != -1:
			WorkerThreadPool.wait_for_task_completion(_task)
			_task = -1
		field = net.flow_field_seed(target, heading, hd, hn)
		done = false
		if _threaded:
			# (field / hd / hn belong to the worker until step() sees it done)
			_task = WorkerThreadPool.add_task(_search.bind(net, 1 << 40), false, "flow field")

	## Blocks until a running search ends (before the graph goes away).
	func finish() -> void:
		if _task != -1:
			WorkerThreadPool.wait_for_task_completion(_task)
			_task = -1

	func step(budget_usec: int) -> bool:
		if done:
			return true
		if _task != -1:
			if not WorkerThreadPool.is_task_completed(_task):
				return false
			WorkerThreadPool.wait_for_task_completion(_task)
			_task = -1
			done = true
			return true
		# (done is only ever set here, on the caller's thread: callers pick
		# the field up on the step() that returns true)
		done = _search(net, budget_usec)
		return done

	func _search(p_net, budget_usec: int) -> bool:
		var t0 := Time.get_ticks_usec()
		var dist := field.dist
		var k := 0
		while hn.size() > 0:
			var top := RoadNet._pop(hd, hn)
			var d: float = top[0]
			var u: int = top[1]
			if d > dist[u]:
				continue
			var ie: PackedInt32Array = p_net.in_edges[u]
			var ic: PackedFloat32Array = p_net.in_cost[u]
			for e in ie.size():
				var v := ie[e]
				var nd := d + ic[e]
				if nd < dist[v]:
					dist[v] = nd
					RoadNet._push(hd, hn, nd, v)
			k += 1
			if (k & 31) == 0 and Time.get_ticks_usec() - t0 > budget_usec:
				field.dist = dist
				return false
		field.dist = dist
		return true


## Seeds a field (all INF but the target's lane) and its heap.
func flow_field_seed(target: Vector3, heading: Vector3, hd: PackedFloat32Array, hn: PackedInt32Array) -> Field:
	var f := Field.new()
	f.target = target
	f.dist = PackedFloat32Array()
	f.dist.resize(node_count())
	f.dist.fill(INF)
	hd.clear()
	hn.clear()
	var near := nearest(target, heading, 80.0)
	if near.is_empty():
		near = nearest(target, Vector3.ZERO, 400.0)
	if near.is_empty():
		return f
	var lane: int = near["lane"]
	f.lane = lane
	f.s = near["s"]
	var reachable := false
	for id in lane_nodes[lane]:
		var dd := node_s[id] - float(near["s"])
		if dd <= 0.0 or lane_loop[lane] == 1:
			f.dist[id] = absf(dd)
			_push(hd, hn, absf(dd), id)
			reachable = reachable or not (in_edges[id] as PackedInt32Array).is_empty()
	if not reachable:
		# The target sits in a lane's first metres, before any road joins it
		# (its first node is a stub): seed the next node as well, or nothing
		# reaches the field and no police can be sent (2026-12 fix).
		for id in lane_nodes[lane]:
			var dd2 := node_s[id] - float(near["s"])
			if dd2 > 0.0:
				f.dist[id] = dd2
				_push(hd, hn, dd2, id)
				break
	return f


## Road distance from a lane position to the field's target (INF if none).
func field_distance(f: Field, lane: int, s: float) -> float:
	var id := node_after(lane, s)
	if id < 0:
		return INF
	return f.dist[id] + maxf(0.0, node_s[id] - s)


## Points to drive along toward the field's target, starting at (lane, s):
## ~`ahead` metres of road, following the downhill of the field at each
## junction.
func route(f: Field, lane: int, s: float, ahead: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	var cur_lane := lane
	var cur_s := s
	var travelled := 0.0
	var guard := 0
	while travelled < ahead and guard < 200:
		guard += 1
		# On the target's lane, short of it: drive the last bit and stop.
		if cur_lane == f.lane and cur_s <= f.s:
			var ts := cur_s
			while ts < f.s and travelled < ahead:
				out.append(lane_point(cur_lane, ts))
				ts += STEP
				travelled += STEP
			out.append(f.target)
			break
		var id := node_after(cur_lane, cur_s)
		if id < 0:
			break
		var end_s := node_s[id]
		if lane_loop[cur_lane] == 1 and end_s < cur_s:
			end_s += lane_len[cur_lane]
		var ss := cur_s
		while ss < end_s and travelled < ahead:
			out.append(lane_point(cur_lane, ss))
			ss += STEP
			travelled += STEP
		if travelled >= ahead:
			break
		# Best successor by field distance.
		var best := -1
		var bd := INF
		var oe: PackedInt32Array = out_edges[id]
		var oc: PackedFloat32Array = out_cost[id]
		for k in oe.size():
			var v := oe[k]
			var d := f.dist[v] + oc[k]
			if d < bd:
				bd = d
				best = v
		if best < 0 or bd == INF:
			break
		if f.dist[id] < 2.0:
			out.append(f.target)
			break
		cur_s = _advance_s(id, best)
		cur_lane = node_lane[best]
	if out.is_empty():
		out.append(lane_point(lane, s))
	return out


## A random onward route (civilians, patrols): follow the lane, take a turn
## at junctions with probability p_turn.
func wander(lane: int, s: float, ahead: float, rng: RandomNumberGenerator, p_turn := 0.35) -> PackedVector3Array:
	var out := PackedVector3Array()
	var cur_lane := lane
	var cur_s := s
	var travelled := 0.0
	var guard := 0
	while travelled < ahead and guard < 32:
		guard += 1
		var id := node_after(cur_lane, cur_s)
		if id < 0:
			break
		var end_s := node_s[id]
		if lane_loop[cur_lane] == 1 and end_s < cur_s:
			end_s += lane_len[cur_lane]
		var ss := cur_s
		while ss < end_s and travelled < ahead:
			out.append(lane_point(cur_lane, ss))
			ss += STEP
			travelled += STEP
		var oe: PackedInt32Array = out_edges[id]
		if oe.is_empty():
			break
		var pick := oe[0]
		# Prefer staying on the lane unless turning.
		for v in oe:
			if node_lane[v] == cur_lane:
				pick = v
		if oe.size() > 1 and rng.randf() < p_turn:
			pick = oe[rng.randi() % oe.size()]
		cur_s = _advance_s(id, pick)
		cur_lane = node_lane[pick]
	return out


## Where driving resumes after taking edge a -> b: along the same lane we
## carry on from a (so the road up to b is driven, not skipped); onto
## another lane (a connector, a join) we start at b.
func _advance_s(a: int, b: int) -> float:
	if node_lane[a] == node_lane[b] and node_s[b] > node_s[a]:
		return node_s[a] + 0.05   # (past a, so node_after finds b)
	return node_s[b]              # (node_after finds b itself: its turn options apply)


static func _push(hd: PackedFloat32Array, hn: PackedInt32Array, d: float, n: int) -> void:
	hd.append(d)
	hn.append(n)
	var i := hd.size() - 1
	while i > 0:
		var p := (i - 1) >> 1
		if hd[p] <= hd[i]:
			break
		var td := hd[p]
		hd[p] = hd[i]
		hd[i] = td
		var tn := hn[p]
		hn[p] = hn[i]
		hn[i] = tn
		i = p


static func _pop(hd: PackedFloat32Array, hn: PackedInt32Array) -> Array:
	var top := [hd[0], hn[0]]
	var last := hd.size() - 1
	hd[0] = hd[last]
	hn[0] = hn[last]
	hd.resize(last)
	hn.resize(last)
	var i := 0
	var n := last
	while true:
		var l := 2 * i + 1
		var r := l + 1
		var m := i
		if l < n and hd[l] < hd[m]:
			m = l
		if r < n and hd[r] < hd[m]:
			m = r
		if m == i:
			break
		var td := hd[m]
		hd[m] = hd[i]
		hd[i] = td
		var tn := hn[m]
		hn[m] = hn[i]
		hn[i] = tn
		i = m
	return top
