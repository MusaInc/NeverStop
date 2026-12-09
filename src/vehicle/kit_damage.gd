class_name KitDamage
extends RefCounted
## Workshop kit damage (owner 2026-12-09: "vehicle attachments need to be
## wrapped to the vehicle when the vehicle is damaged, all accessories need
## to react to damage").
##
##  bend()  every kit piece's vertices take the body's dent – the same
##          falloff, inward push, crease and 0.28 m limit as the body
##          (CarVisual._dent_compute) – so a crushed nose crushes the ram bar
##          and plating with it: the kit stays on the metal it's bolted to.
##  react() per frame: bolts give as the side a piece guards wears. Plates,
##          ram bars and droppers sag away from the car and drop at one
##          corner, rattle with the car's motion and jolt on every hit; soot
##          and scratches build on the steel; spiked hubs on a battered side
##          run out of true. A plate worn through still comes off (Car
##          `part_lost` -> CarVisual._detach_plate) from wherever it hangs.

const MAX_OFF := 0.28
const OVERLAY := preload("res://src/vehicle/kit_wear.gdshader")
static var _overlay: ShaderMaterial


## One point of the body (body space) after a dent: the body's own rule.
static func dent_point(r0: Vector3, cur: Vector3, c: Vector3, d: Vector3, amount: float, radius: float,
		aabb: AABB, size: Vector3, surf_scale := 1.0) -> Vector3:
	var r2 := radius * radius
	var dd := r0.distance_squared_to(c)
	if dd >= r2:
		return cur
	var f := 1.0 - dd / r2
	var body_center := Vector3(0.0, aabb.position.y + aabb.size.y * 0.45, aabb.get_center().z)
	var inward := body_center - r0
	if inward.length_squared() > 0.0001:
		inward = inward.normalized()
	var push := d
	if push.dot(inward) < 0.15:
		push = push.lerp(inward, 0.65).normalized()
	var ny := (r0.y - aabb.position.y) / maxf(aabb.size.y, 0.01)
	var pillar_k := 0.58 if (ny > 0.68 and d.y > -0.45) else 1.0
	var disp := amount * f * f * surf_scale * pillar_k
	var crease := sin(r0.x * 29.0 + r0.z * 23.0 + r0.y * 37.0) * amount * f * (1.0 - f) * 0.22
	var np := cur + push * (disp + crease)
	var off := np - r0
	var ol := off.length()
	if ol > MAX_OFF:
		np = r0 + off * (MAX_OFF / ol)
	# Inside the car's width – or the piece's own, for kit standing proud of it.
	var hx := maxf(size.x * 0.5, absf(r0.x))
	np.x = clampf(np.x, -hx, hx)
	np.y = maxf(np.y, minf(aabb.position.y - 0.02, r0.y))
	return np


# ------------------------------------------------------------------ bending
## Kit meshes are dense (fitted, bevelled steel): bending them in GDScript
## on the main thread cost 10–90 ms a hit. So, like the body's dents, the
## vertex work runs on a worker: a hit only queues it here, poll() swaps the
## finished arrays in a frame or two later. The read-only rest data (rest
## vertices, 0.5 m cells, vertex -> triangles) is built once per kit mesh,
## off-thread, when a car is fitted, and shared by every car carrying it.
static var _rest := {}            # Mesh -> {arrays, rest, cells, idx, vtris}
static var _rest_tasks := {}      # Mesh -> [task id, out Dictionary]


static func warm(mesh: Mesh) -> void:
	if mesh == null or _rest.has(mesh) or _rest_tasks.has(mesh):
		return
	var raw: Array = []
	for s in mesh.get_surface_count():
		raw.append(mesh.surface_get_arrays(s))
	var out := {}
	_rest_tasks[mesh] = [WorkerThreadPool.add_task(_build_rest.bind(raw, out), false, "kit rest"), out]


static func _build_rest(raw: Array, out: Dictionary) -> void:
	var data := {"arrays": [], "rest": [], "cells": [], "idx": [], "vtris": []}
	for arr: Array in raw:
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx = arr[Mesh.ARRAY_INDEX]
		if idx == null or (idx as PackedInt32Array).is_empty():
			idx = PackedInt32Array(range(v.size()))
		data["arrays"].append(arr)
		data["rest"].append(v)
		data["cells"].append(CarVisual._cells_for(v))
		data["idx"].append(idx)
		data["vtris"].append(CarVisual._vtris_for(v.size(), idx))
	out["data"] = data


static func _rest_of(mesh: Mesh) -> Dictionary:
	if _rest.has(mesh):
		return _rest[mesh]
	if not _rest_tasks.has(mesh):
		warm(mesh)
		return {}
	var tk: Array = _rest_tasks[mesh]
	if not WorkerThreadPool.is_task_completed(int(tk[0])):
		return {}
	WorkerThreadPool.wait_for_task_completion(int(tk[0]))
	_rest_tasks.erase(mesh)
	_rest[mesh] = (tk[1] as Dictionary)["data"]
	return _rest[mesh]


## A body dent reaches a kit piece: queue it (no vertex work here).
static func bend(vis: CarVisual, mi: MeshInstance3D, c: Vector3, d: Vector3, amount: float, radius: float) -> void:
	if not mi.has_meta("rest_xform"):
		return
	var box: AABB = mi.get_meta("rest_box")
	if not box.grow(radius).has_point(c):
		return
	vis._kit_pending.append([mi.get_instance_id(), c, d, amount, radius])
	if vis._kit_task == -1:
		_start(vis)


static func _start(vis: CarVisual) -> void:
	if vis._kit_pending.is_empty() or vis.body == null or vis.body.mesh == null:
		return
	var pieces := {}
	var keep: Array = []
	for e: Array in vis._kit_pending:
		var mi := instance_from_id(int(e[0])) as MeshInstance3D
		if mi == null or not is_instance_valid(mi) or not mi.has_meta("src_mesh"):
			continue
		var rest := _rest_of(mi.get_meta("src_mesh"))
		if rest.is_empty():
			keep.append(e)   # (rest data still building: next frame)
			continue
		if not pieces.has(e[0]):
			pieces[e[0]] = {"rest": rest, "cur": mi.get_meta("cur", []), "rx": mi.get_meta("rest_xform"), "dents": []}
		(pieces[e[0]]["dents"] as Array).append([e[1], e[2], e[3], e[4]])
	vis._kit_pending = keep
	if pieces.is_empty():
		return
	var job := {"pieces": pieces, "aabb": vis.body.mesh.get_aabb(), "size": vis.car.spec["size"], "gen": vis._dent_gen}
	vis._kit_job = job
	vis._kit_task = WorkerThreadPool.add_task(_compute.bind(job), false, "kit bend")


## Worker: new [vertices, normals] per surface for each piece hit.
static func _compute(job: Dictionary) -> void:
	var aabb: AABB = job["aabb"]
	var size: Vector3 = job["size"]
	for pid in job["pieces"]:
		var pc: Dictionary = job["pieces"][pid]
		var rest: Dictionary = pc["rest"]
		var cur: Array = pc["cur"]
		var rx: Transform3D = pc["rx"]
		var inv := rx.affine_inverse()
		var ident := rx.is_equal_approx(Transform3D.IDENTITY)
		var out: Array = []
		for s in (rest["rest"] as Array).size():
			var rv: PackedVector3Array = rest["rest"][s]
			var src: Array = rest["arrays"][s]
			# (Packed arrays are shared by reference: copy before writing.)
			var v: PackedVector3Array = ((cur[s][0] if s < cur.size() else rv) as PackedVector3Array).duplicate()
			var n0 = cur[s][1] if s < cur.size() else src[Mesh.ARRAY_NORMAL]
			var cells: Dictionary = rest["cells"][s]
			var moved := {}
			for dent: Array in pc["dents"]:
				var c: Vector3 = dent[0]
				var radius: float = dent[3]
				var r2 := radius * radius
				var cl := c if ident else inv * c
				var reach := radius + 0.36
				var lo := Vector3i(((cl - Vector3.ONE * reach) / CarVisual.DENT_CELL).floor())
				var hi := Vector3i(((cl + Vector3.ONE * reach) / CarVisual.DENT_CELL).floor())
				for cx in range(lo.x, hi.x + 1):
					for cy in range(lo.y, hi.y + 1):
						for cz in range(lo.z, hi.z + 1):
							var ids = cells.get(Vector3i(cx, cy, cz))
							if ids == null:
								continue
							for i: int in (ids as PackedInt32Array):
								var r0 := rv[i] if ident else rx * rv[i]
								if r0.distance_squared_to(c) >= r2:
									continue
								var np := dent_point(r0, v[i] if ident else rx * v[i], c, dent[1], dent[2], radius, aabb, size)
								v[i] = np if ident else inv * np
								moved[i] = true
			var n = n0
			if not moved.is_empty() and n0 != null:
				n = CarVisual._recompute_normals(v, rest["idx"][s], n0, moved, rest["vtris"][s])
			out.append([v, n])
		pc["out"] = out


## Main thread, per frame while a bend is queued or running.
static func poll(vis: CarVisual) -> void:
	if vis._kit_task != -1:
		if not WorkerThreadPool.is_task_completed(vis._kit_task):
			return
		WorkerThreadPool.wait_for_task_completion(vis._kit_task)
		vis._kit_task = -1
		var job := vis._kit_job
		vis._kit_job = {}
		if int(job.get("gen", -1)) == vis._dent_gen:
			Prof.begin("kit_bend_apply")
			for pid in job["pieces"]:
				var mi := instance_from_id(int(pid)) as MeshInstance3D
				var pc: Dictionary = job["pieces"][pid]
				if mi == null or not is_instance_valid(mi) or mi.is_queued_for_deletion() or not pc.has("out"):
					continue
				_apply(mi, pc["rest"], pc["out"])
			Prof.end("kit_bend_apply")
	if not vis._kit_pending.is_empty():
		_start(vis)


static func _apply(mi: MeshInstance3D, rest: Dictionary, out: Array) -> void:
	mi.set_meta("cur", out)
	var mats: Array = []
	for s in mi.mesh.get_surface_count():
		mats.append(mi.get_surface_override_material(s))
	var am := ArrayMesh.new()
	for s in out.size():
		var arr: Array = (rest["arrays"][s] as Array).duplicate()
		arr[Mesh.ARRAY_VERTEX] = out[s][0]
		if out[s][1] != null:
			arr[Mesh.ARRAY_NORMAL] = out[s][1]
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mi.mesh = am
	for s in mini(mats.size(), am.get_surface_count()):
		mi.set_surface_override_material(s, mats[s])


## Before the car goes (or resets): no worker may still be writing.
static func finish(vis: CarVisual) -> void:
	if vis._kit_task != -1:
		WorkerThreadPool.wait_for_task_completion(vis._kit_task)
		vis._kit_task = -1
	vis._kit_job = {}
	vis._kit_pending.clear()


# ------------------------------------------------------------------ bolts
## How each piece hangs once its bolts give: it swings away from the car
## about its top edge (sag) and drops at the end whose bolt let go (twist,
## about its outward axis through the bolt that held). Signs are worked out
## from the geometry, so one rule fits plates, bars, cages and droppers.
static func register_all(vis: CarVisual) -> void:
	if vis._mods == null:
		return
	var aabb := vis.body.mesh.get_aabb() if vis.body and vis.body.mesh else AABB()
	var ctr := Vector3(0.0, aabb.position.y + aabb.size.y * 0.45, aabb.get_center().z)
	var sd := hash(String(vis.car.spec.get("body", ""))) if vis.car else 0
	for ch in vis._mods.get_children():
		var mi := ch as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var box := mi.transform * mi.mesh.get_aabb()
		mi.set_meta("rest_xform", mi.transform)
		mi.set_meta("rest_box", box)
		mi.set_meta("src_mesh", mi.mesh)
		warm(mi.mesh)
		var name := String(mi.name)
		var bc := box.get_center()
		var o := Vector3(bc.x - ctr.x, 0.0, bc.z - ctr.z)
		# The dominant outward direction (front / rear / side).
		if absf(o.x) / maxf(aabb.size.x, 0.01) > absf(o.z) / maxf(aabb.size.z, 0.01):
			o = Vector3(signf(o.x), 0.0, 0.0)
		else:
			o = Vector3(0.0, 0.0, signf(o.z) if o.z != 0.0 else -1.0)
		var along := Vector3.UP.cross(o).normalized()
		var half := absf(box.size.dot(along)) * 0.5
		var end := 1.0 if (sd + name.hash()) % 2 == 0 else -1.0
		var bolt := bc + along * half * end
		bolt.y = box.end.y
		var depth := absf(box.size.dot(o))
		var k: Array = [16.0, 10.0]                   # sag, twist at full slack (deg)
		match name:
			"ram", "dropper", "dropper_box":
				k = [5.0, 8.0]
			"cage":
				k = [3.0, 3.0]
		var pivot: Vector3
		var sag_sign: float
		var tw_sign: float
		if depth > box.size.y * 1.2 and name.begins_with("plate"):
			# Lying flat (a bonnet or boot-lid plate): it hinges on its inner
			# edge and the outer edge lifts, as a panel whose front bolts
			# sheared flaps up in the wind (swinging it "down" sank it into
			# the bonnet).
			pivot = bc - o * depth * 0.5
			pivot.y = box.end.y
			var outer := bc + o * depth * 0.5
			sag_sign = 1.0 if _rot(outer, pivot, along, 0.1).y > outer.y else -1.0
			bolt = bc - o * depth * 0.5 + along * half * end
			bolt.y = box.end.y
			var lift_end := bc + o * depth * 0.5 - along * half * end
			tw_sign = 1.0 if _rot(lift_end, bolt, o, 0.1).y > lift_end.y else -1.0
			k = [12.0, 6.0]
		else:
			# Standing (a nose, tail or side plate, a bar): it swings out from
			# its top edge and drops at the end whose bolt let go.
			pivot = Vector3(bc.x, box.end.y, bc.z)
			var bottom := Vector3(bc.x, box.position.y, bc.z)
			var free_end := bc + along * half * -end
			free_end.y = box.end.y
			sag_sign = 1.0 if _rot(bottom, pivot, along, 0.1).dot(o) > bottom.dot(o) else -1.0
			tw_sign = 1.0 if _rot(free_end, bolt, o, 0.1).y < free_end.y else -1.0
		mi.set_meta("hang", {"axis": along, "pivot": pivot, "sag": sag_sign * deg_to_rad(k[0]),
			"tw_axis": o, "tw_pivot": bolt, "tw": tw_sign * deg_to_rad(k[1]),
			"phase": float(abs(name.hash()) % 1000) * 0.01, "a": 0.0, "w": 0.0, "slack": 0.0})


static func _rot(p: Vector3, pivot: Vector3, axis: Vector3, ang: float) -> Vector3:
	return pivot + (p - pivot).rotated(axis, ang)


## How loose a piece is (0 tight .. 1 hanging) and how worn it looks.
static func _wear_of(vis: CarVisual, name: String) -> Vector2:
	var car := vis.car
	var dmg: Dictionary = car.dmg
	var worn := 0.0
	var loose := 0.0
	if name.begins_with("plate"):
		worn = 1.0 - float(car.parts.get(name, 1.0))
		loose = smoothstep(0.3, 0.92, worn)
	else:
		match name:
			"ram":
				worn = float(dmg["front"])
				if vis._lost.has("bumper_f"):
					worn = maxf(worn, 0.9)
			"dropper", "dropper_box":
				worn = float(dmg["rear"])
				if vis._lost.has("bumper_r") or vis._lost.has("boot"):
					worn = maxf(worn, 0.9)
			"cage":
				worn = maxf(maxf(dmg["left"], dmg["right"]), maxf(dmg["front"], dmg["rear"])) * 0.6
		loose = smoothstep(0.35, 0.95, worn)
	return Vector2(loose, clampf(worn * 1.15, 0.0, 1.0))


static func overlay() -> ShaderMaterial:
	if _overlay == null:
		_overlay = ShaderMaterial.new()
		_overlay.shader = OVERLAY
	return _overlay


## Per frame (only for cars carrying kit).
static func react(vis: CarVisual, dt: float) -> void:
	var car := vis.car
	if car == null or vis._mods == null:
		return
	var hit_t: float = vis.get_meta("kit_hit_t", -10.0)
	var kick := 0.0
	if car.last_impact_time != hit_t:
		vis.set_meta("kit_hit_t", car.last_impact_time)
		kick = clampf(car.last_impact_strength / 12.0, 0.0, 2.0)
	var pr: Vector2 = vis.get_meta("kit_pr", Vector2.ZERO)
	var now := Vector2(car.body_pitch, car.body_roll)
	vis.set_meta("kit_pr", now)
	var shake := clampf(((now - pr).length() / maxf(dt, 0.001)) * 0.6, 0.0, 3.0)
	var road := clampf(car.speed / 30.0, 0.0, 1.2)
	for ch in vis._mods.get_children():
		var mi := ch as MeshInstance3D
		if mi == null or not mi.has_meta("hang"):
			continue
		var h: Dictionary = mi.get_meta("hang")
		var wl := _wear_of(vis, String(mi.name))
		var slack: float = move_toward(float(h["slack"]), wl.x, dt * 2.5)
		h["slack"] = slack
		_wear_look(mi, wl.y)
		if slack < 0.005 and absf(float(h["a"])) < 0.0005:
			continue
		# Rattle: a damped spring on the hang angle, shaken by the body's
		# pitch/roll changes, the road and every hit. Looser = livelier.
		var a: float = h["a"]
		var w: float = h["w"]
		var ph: float = h["phase"]
		var noise := sin(vis._t * 31.0 + ph * 7.0) * 0.6 + sin(vis._t * 47.0 + ph * 3.0) * 0.4
		var drive := (shake + road * noise * 2.5) * slack
		w += (-260.0 * a - 9.0 * w + drive * 6.0) * dt
		if kick > 0.0:
			w += kick * (0.4 + slack) * 3.0 * (1.0 if ph > 5.0 else -1.0)
		a = clampf(a + w * dt, -0.12, 0.12)
		h["a"] = a
		h["w"] = w
		var rx: Transform3D = mi.get_meta("rest_xform")
		var sag: float = float(h["sag"]) * slack + a * signf(float(h["sag"]))
		var tw: float = float(h["tw"]) * slack * slack + a * 0.4 * signf(float(h["tw"]))
		var t := _about(h["pivot"], h["axis"], sag)
		t = _about(h["tw_pivot"], h["tw_axis"], tw) * t
		mi.transform = t * rx
	# Spiked hubs: a battered side bends them out of true (they wobble as
	# the wheel turns) and scorches them.
	for i in vis._spins.size():
		var sp := vis._spins[i].get_node_or_null("Spikes") as MeshInstance3D
		if sp == null:
			continue
		var side_dmg := float(car.dmg["left" if i % 2 == 0 else "right"])
		var bent := smoothstep(0.4, 0.95, side_dmg)
		sp.rotation.z = bent * 0.13
		sp.rotation.x = bent * 0.07
		_wear_look(sp, side_dmg)


static func _about(pivot: Vector3, axis: Vector3, ang: float) -> Transform3D:
	if absf(ang) < 1e-5:
		return Transform3D.IDENTITY
	var b := Basis(axis, ang)
	return Transform3D(b, pivot - b * pivot)


static func _wear_look(mi: GeometryInstance3D, w: float) -> void:
	var prev: float = mi.get_meta("wear_vis", 0.0)
	if absf(prev - w) < 0.03:
		return
	mi.set_meta("wear_vis", w)
	if w < 0.05:
		mi.material_overlay = null
		return
	if mi.material_overlay == null:
		mi.material_overlay = overlay()
	mi.set_instance_shader_parameter("wear", w)
