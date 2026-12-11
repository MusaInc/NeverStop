class_name Wrecks
extends Node
## Every car you hit is a real car (ported from WorldState's Wrecks,
## 2026-12-07; "some cars are like rocks, some I drive straight through").
##
## Before this, what a car felt like depended on where it came from:
##   * parked cars were boxes in the street's static body (infinitely heavy),
##   * the city's GPU traffic and Skyport's MultiMesh traffic had no body at
##     all (you drove through them),
##   * CivilianTraffic cars were kinematic until hit (a wall for the frame of
##     the hit, and a gentle nudge never woke them).
## Now, just before a driven car (you, or a police car near you) reaches one
## (footprints overlapping within LOOKAHEAD s of relative motion), it is
## made physical first: traffic / parked cars are swapped for a Car of the
## same model, paint, place and speed; a civilian wakes as a dynamic body.
## Physics then shares the momentum by mass and Car's own damage model does
## the rest. A swapped car nothing touched goes straight back (a near miss
## must not leave a dead car in the lane); a hit one rolls to a stop, stays
## a while, and clears once you're away.

const MAX := 10
const LOOKAHEAD := 0.24       # s of relative motion checked ahead
const CLEAR_AFTER := 45.0     # s, at most
const CLEAR_AWAY := 110.0     # m: a settled wreck clears once you're this far
const UNTOUCHED_BACK := 1.6   # s: a swapped car nothing touched goes back
const DRIVERS_R := 70.0       # m: police this close to you are checked too
const MAX_DRIVERS := 6        # (you + the nearest police)

var game: Game
var tb: TrafficBodies
var wrecks: Array = []        # {car, t, traffic, source, hit, spawn_y, parked, island}
var _parked := {}             # Vector3i(key.x, key.y, world_idx) -> [[Transform3D, kind]]
## (_prune_parked drops chunks that unloaded; unloaded ones near you are cached too.)
var _prune_t := 0.0
var _near_t := 0.0
var _police_drivers: Array = []   # you + the nearest police, listed every 0.1 s
var _traffic_pos: Array = []    # listed every 0.1 s: [[Traffic, id, position, speed]]
## Largest half-length of anything swapped (a bus is ~10.4 m long).
const MAX_HALF := 5.4
var _rng := RandomNumberGenerator.new()
## Swaps made (tests / trace): {"traffic", "island", "parked", "civilian"}.
var stats := {"traffic": 0, "island": 0, "parked": 0, "civilian": 0, "restored": 0}


func setup(g: Game, p_tb: TrafficBodies) -> void:
	game = g
	tb = p_tb
	process_physics_priority = -4   # after TrafficBodies has placed its boxes
	_rng.randomize()


func _p_key(w: CityWorld, key: Vector2i) -> Vector3i:
	return Vector3i(key.x, key.y, 0 if w == game.world else 1)


func _worlds() -> Array:
	var out: Array = []
	if game.world:
		out.append(game.world)
		if game.world.mainland:
			out.append(game.world.mainland)
	return out


func _prune_parked() -> void:
	for k in _parked.keys():
		var vk: Vector3i = k
		var w: CityWorld = game.world if vk.z == 0 else game.world.mainland
		if w == null or not w._loaded.has(Vector2i(vk.x, vk.y)):
			_parked.erase(k)


## The physical wrecks (fx, props and police avoidance lists).
func cars() -> Array:
	var out: Array = []
	for w in wrecks:
		if is_instance_valid(w["car"]):
			out.append(w["car"])
	return out


## Everything back as it was (a restart / new run).
func clear() -> void:
	for w in wrecks:
		_restore(w)
	wrecks.clear()
	_parked.clear()


func _drivers() -> Array:
	var me := game.player
	var out: Array = []
	if me and is_instance_valid(me) and not me.freeze and me.visible:
		out.append(me)
	if game.director == null or me == null:
		return out
	var cand: Array = []
	for u in game.director.units:
		if u.car and u.alive() and not u.car.freeze and u.car.visible:
			var d := u.car.global_position.distance_squared_to(me.global_position)
			if d < DRIVERS_R * DRIVERS_R:
				cand.append([d, u.car])
	cand.sort_custom(func(a, b): return float(a[0]) < float(b[0]))
	for x in cand.slice(0, MAX_DRIVERS - out.size()):
		out.append(x[1])
	return out


func _physics_process(dt: float) -> void:
	if game == null or game.world == null or game.player == null:
		return
	# Sky Arena / Sky Tournament: everyone is hundreds of metres above the
	# streets; there's no traffic within reach to swap for a wreck.
	if game.is_battle() or game.is_tournament():
		return
	Prof.begin("wrecks")
	# Traffic near you, re-listed every 0.1 s with room to spare (a driver
	# within DRIVERS_R, a car within 28 m of it, 0.1 s of travel).
	_near_t -= dt
	if _near_t <= 0.0:
		_near_t = 0.1
		_police_drivers = _drivers()
		_traffic_pos.clear()
		for w0: CityWorld in _worlds():
			var tr: Traffic = w0.traffic
			if tr == null:
				continue
			for id: int in _traffic_near(tr, game.player.global_position, DRIVERS_R + 40.0):
				var tp := tr.car_position(id)
				if tp.distance_squared_to(game.player.global_position) < (DRIVERS_R + 40.0) * (DRIVERS_R + 40.0):
					_traffic_pos.append([tr, id, tp, tr.car_speed(id)])
	for o in _police_drivers:
		# (Untyped: a pooled police car may have been freed since the listing.)
		if not is_instance_valid(o):
			continue
		var me := o as Car
		if me.freeze:
			continue
		if me.linear_velocity.length() > 0.15 or me.throttle > 0.05:
			_look_ahead(me)
	var keep: Array = []
	var here := game.player.global_position
	var obs: Array = []
	for w in wrecks:
		var c: Car = w["car"]
		if not is_instance_valid(c):
			_free(w)
			continue
		w["t"] += dt
		if not w["hit"]:
			for b in c.get_colliding_bodies():
				if b is Car or b is RigidBody3D or b is AnimatableBody3D:
					w["hit"] = true
		# A near miss (swapped, never touched): straight back into traffic.
		if not w["hit"] and w["t"] > UNTOUCHED_BACK:
			stats["restored"] += 1
			_restore(w)
			continue
		# Spawn sanity: thrown by an overlap, or fallen through the world.
		if (w["t"] < 2.0 and c.linear_velocity.length() > 45.0) or c.global_position.y < float(w["spawn_y"]) - 8.0:
			_restore(w)
			continue
		# Nobody's driving it: it rolls on, then brakes to a stop.
		c.throttle = 0.0
		c.handbrake = false
		c.brake = 0.0 if w["t"] < 1.2 else 0.7
		var far := c.global_position.distance_to(here) > CLEAR_AWAY
		if (w["t"] > CLEAR_AFTER and far) or w["t"] > CLEAR_AFTER * 3.0 or (far and w["t"] > 8.0 and c.speed < 0.5):
			c.queue_free()
			_free(w)
			continue
		obs.append(c.global_position)
		keep.append(w)
	wrecks = keep
	for world: CityWorld in _worlds():
		if world.traffic:
			world.traffic.obstacles = obs
	_prune_t += dt
	if _prune_t >= 4.0:
		_prune_t = 0.0
		_prune_parked()
	Prof.end("wrecks")


## Undo a swap: the physical car goes, the traffic slot / parked car comes back.
func _restore(w: Dictionary) -> void:
	var c: Car = w["car"]
	if is_instance_valid(c):
		c.queue_free()
	_free(w)
	var pk: Array = w.get("parked", [])
	if not pk.is_empty():
		var cw: CityWorld = pk[0]
		if is_instance_valid(cw):
			cw.unbreak_item((pk[2] as Transform3D).origin)
			cw.refresh_parked(pk[1])
			var ck := _p_key(cw, pk[1])
			if _parked.has(ck):
				(_parked[ck] as Array).append([pk[2], pk[3], pk[4]] if pk.size() > 4 else [pk[2], pk[3]])
	var ic = w.get("island")
	if ic is Dictionary:
		(ic as Dictionary)["wait"] = 0.0


func _free(w: Dictionary) -> void:
	var tr: Traffic = w.get("source")
	if tr and is_instance_valid(tr) and int(w["traffic"]) >= 0:
		tr.release(int(w["traffic"]))
	var ic = w.get("island")
	if ic is Dictionary and float((ic as Dictionary).get("wait", 0.0)) > 12.0:
		(ic as Dictionary)["wait"] = 4.0


func _hits_swept(me: Car, mp: Vector3, rel_v: Vector3, mh: Vector2, xf: Transform3D, oh: Vector2) -> bool:
	return _hits(me, mp, mh, xf, oh) \
		or _hits(me, mp + rel_v * (LOOKAHEAD * 0.5), mh, xf, oh) \
		or _hits(me, mp + rel_v * LOOKAHEAD, mh, xf, oh)


func _look_ahead(me: Car) -> void:
	var size: Vector3 = me.spec["size"]
	var mh := Vector2(size.x * 0.5 + 0.55, size.z * 0.5 + 0.55)
	var mp := me.global_position
	var mv := me.linear_velocity
	# Broad phase (perf 2026-12-07: 1.2 ms/frame before): only things a car's
	# length plus LOOKAHEAD of relative travel away get the full test.
	var reach0 := mh.length() + MAX_HALF + 0.5
	# City traffic: positions from this tick's cache (TrafficBodies' list is a
	# few times a second; a car that joined it late used to be swapped mid-overlap).
	for e: Array in _traffic_pos:
		var tr: Traffic = e[0]
		var id: int = e[1]
		var tp: Vector3 = e[2]
		# (Positions are from the last 0.1 s listing: allow for that much travel.)
		var reach := reach0 + (mv.length() + float(e[3])) * LOOKAHEAD + float(e[3]) * 0.1
		if absf(tp.y - mp.y) > 2.5 or tp.distance_squared_to(mp) > reach * reach or tr.knocked.has(id):
			continue
		var xf := TrafficBodies.traffic_xf(tr, id)
		var ov := -xf.basis.z * float(e[3])
		var k := int(tr.c_kind[id])
		if _hits_swept(me, mp, mv - ov, mh, xf, _half(game.world, k)):
			if tb:
				tb.drop(id, tr)
			tr.knock(id)
			stats["traffic"] += 1
			_spawn(k, xf, ov, tr.c_col[id], id, [], tr)
	var isl: IslandTraffic = tb._island(0.0) if tb else null
	if isl:
		for ic: Dictionary in isl.cars:
			if float(ic.get("wait", 0.0)) > 0.0:
				continue
			var xf: Transform3D = isl.car_xf(ic)
			var reach_i := reach0 + (mv.length() + float(ic.get("v", 0.0))) * LOOKAHEAD
			if absf(xf.origin.y - mp.y) > 2.5 or xf.origin.distance_squared_to(mp) > reach_i * reach_i:
				continue
			var ov := -xf.basis.z * float(ic.get("v", 0.0))
			var k := int(ic.get("kind", 0))
			if _hits_swept(me, mp, mv - ov, mh, xf, _half(game.world, k)):
				if tb:
					tb.drop_island(ic)
				ic["wait"] = CLEAR_AFTER
				stats["island"] += 1
				_spawn(k, xf, ov, ic.get("col", Color(0.7, 0.7, 0.7)), -1, [], null, ic)
	# Civilians (kinematic while they drive): wake before contact, so the
	# hit shares momentum instead of meeting an infinitely heavy wall.
	if game.civilians:
		for c: Dictionary in game.civilians.cars:
			if not c["active"] or c["wrecked"]:
				continue
			var cc: Car = c["car"]
			if cc == me:
				continue
			var cpos := cc.global_position
			var reach_c := reach0 + (mv - cc.linear_velocity).length() * LOOKAHEAD
			if absf(cpos.y - mp.y) > 2.5 or cpos.distance_squared_to(mp) > reach_c * reach_c:
				continue
			var xf := cc.global_transform
			var s2: Vector3 = cc.spec["size"]
			if _hits_swept(me, mp, mv - cc.linear_velocity, mh, xf, Vector2(s2.x * 0.5, s2.z * 0.5)):
				stats["civilian"] += 1
				game.civilians.wake_soft(c)
	# Parked cars in the chunks your reach touches.
	var reach_p := reach0 + mv.length() * LOOKAHEAD
	for w: CityWorld in _worlds():
		var x0 := floori((mp.x - reach_p) / CityWorld.CHUNK)
		var x1 := floori((mp.x + reach_p) / CityWorld.CHUNK)
		var z0 := floori((mp.z - reach_p) / CityWorld.CHUNK)
		var z1 := floori((mp.z + reach_p) / CityWorld.CHUNK)
		for cx in range(x0, x1 + 1):
			for cz in range(z0, z1 + 1):
				# (Collision for parked cars exists before a chunk is drawn:
				# they must be swapped whether or not it is loaded.)
				var key := Vector2i(cx, cz)
				var ck := _p_key(w, key)
				if not _parked.has(ck):
					_parked[ck] = w.parked_cars(key)
				var list: Array = _parked[ck]
				for i in range(list.size() - 1, -1, -1):
					var pc: Array = list[i]
					var xf: Transform3D = pc[0]
					if absf(xf.origin.y - mp.y) > 2.5 or xf.origin.distance_squared_to(mp) > reach_p * reach_p:
						continue
					if _hits_swept(me, mp, mv, mh, xf, _half(w, int(pc[1]))):
						list.remove_at(i)
						w.break_item(xf.origin)
						# Its static box goes now, not at the end of the frame:
						# the real car spawns where it stood.
						var entry = w._shape_by_key.get(CityWorld.item_key(xf.origin))
						if entry is Array and (entry as Array).size() == 2 and is_instance_valid(entry[0]):
							(entry[0] as StaticBody3D).shape_owner_set_disabled(int(entry[1]), true)
						w.refresh_parked(key)
						var col: Color = pc[2] if pc.size() > 2 else CityWorld.kind_colour(int(pc[1]),
							CityWorld.CAR_COLORS[_rng.randi() % CityWorld.CAR_COLORS.size()])
						stats["parked"] += 1
						_spawn(int(pc[1]), xf, Vector3.ZERO, col, -1, [w, key, xf, int(pc[1]), col])


func _traffic_near(tr: Traffic, p: Vector3, r: float) -> Array:
	if not tr.l_cars.is_empty():
		return Array(tr.cars_near(p, r))
	var out: Array = []
	for id in tr.car_count():
		if not tr.is_dormant(id) and tr.car_position(id).distance_to(p) < r:
			out.append(id)
	return out


## Half extents (x, z) of a traffic/parked car kind from its drawn model.
func _half(w: CityWorld, k: int) -> Vector2:
	var m: Mesh = w.car_meshes[k] if k >= 0 and k < w.car_meshes.size() else null
	var a := m.get_aabb() if m else AABB(Vector3(-1, 0, -2.3), Vector3(2, 1.45, 4.6))
	return Vector2(a.size.x * 0.5, a.size.z * 0.5)


## Do my footprint (centre `at`, my yaw) and theirs overlap? 2-D separating axes.
static func _hits(me: Car, at: Vector3, mh: Vector2, xf: Transform3D, oh: Vector2) -> bool:
	var a0 := Vector2(me.global_basis.x.x, me.global_basis.x.z).normalized()
	var a1 := Vector2(me.global_basis.z.x, me.global_basis.z.z).normalized()
	var b0 := Vector2(xf.basis.x.x, xf.basis.x.z).normalized()
	var b1 := Vector2(xf.basis.z.x, xf.basis.z.z).normalized()
	var d := Vector2(xf.origin.x - at.x, xf.origin.z - at.z)
	if absf(d.dot(a0)) > mh.x + oh.x * absf(b0.dot(a0)) + oh.y * absf(b1.dot(a0)):
		return false
	if absf(d.dot(a1)) > mh.y + oh.x * absf(b0.dot(a1)) + oh.y * absf(b1.dot(a1)):
		return false
	if absf(d.dot(b0)) > oh.x + mh.x * absf(a0.dot(b0)) + mh.y * absf(a1.dot(b0)):
		return false
	if absf(d.dot(b1)) > oh.y + mh.x * absf(a0.dot(b1)) + mh.y * absf(a1.dot(b1)):
		return false
	return true


func _spawn(k: int, xf: Transform3D, vel: Vector3, col: Color, traffic_id: int, parked := [], source: Traffic = null, island = null) -> void:
	while wrecks.size() >= MAX:
		var old: Dictionary = wrecks.pop_front()
		if is_instance_valid(old["car"]):
			(old["car"] as Car).queue_free()
		_free(old)
	var body: String = CityWorld.CAR_KINDS[k][2] if k >= 0 and k < CityWorld.CAR_KINDS.size() else "civ_sedan"
	var base := body if CarCatalog.CIVILIANS.has(body) else "civ_sedan"
	var spec := CarCatalog.civ_spec(base, _rng)
	spec["id"] = body
	spec["body"] = body
	CarCatalog._fit_body(spec)
	spec["paint"] = col
	var c := Car.new()
	c.name = "Wreck"
	c.setup(spec, "civilian")
	c.reverse_enabled = false
	game.add_child(c)
	c.place(Transform3D(xf.basis.orthonormalized(), xf.origin + Vector3.UP * 0.05), vel)
	c.disabled = true
	var vis := CarVisual.new()
	c.add_child(vis)
	vis.setup(c)
	c.visual = vis
	wrecks.append({"car": c, "t": 0.0, "traffic": traffic_id, "source": source, "hit": false, "spawn_y": xf.origin.y, "parked": parked, "island": island})
