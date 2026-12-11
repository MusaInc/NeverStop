extends Node
## Render census (perf work): at game time `at`, walks every visible
## GeometryInstance3D, estimates whether it is drawn from the chase camera
## (frustum + visibility range) and tallies triangles / instances by source,
## for the colour pass and the shadow pass separately.
##   godot ... -- --play --census=12 [--bot --heat=N ...]
var game: Node
var at := 10.0
var _done := false


func _process(_dt: float) -> void:
	if _done or game == null or game._time < at:
		return
	_done = true
	var cam: Camera3D = game.camera.cam
	var planes := cam.get_frustum()
	var cp := cam.global_position
	var groups := {}
	var tot := {"tri": 0, "inst": 0, "shadow_tri": 0}
	_walk(get_tree().root, cam, planes, cp, groups, tot)
	var keys := groups.keys()
	keys.sort_custom(func(a, b): return groups[a]["tri"] > groups[b]["tri"])
	print("CENSUS t=%.1f camera %s: in view %d instances, %.0fk tris; shadow casters in range %.0fk tris" % [game._time, cp.snapped(Vector3.ONE), tot["inst"], tot["tri"] / 1000.0, tot["shadow_tri"] / 1000.0])
	for k in keys.slice(0, 25):
		var g: Dictionary = groups[k]
		print("CENSUS %-58s inst %5d  tris %8.1fk  shadow %8.1fk  max/inst %6.1fk" % [k, g["inst"], g["tri"] / 1000.0, g["shadow"] / 1000.0, g["max"] / 1000.0])
	await _attribution()
	get_tree().quit()


## What the renderer really draws (LODs, culling and shadow splits
## included): pause, then switch each suspect off in turn and read the
## frame's primitive / draw-call counters.
func _measure(label: String) -> Vector2:
	for i in 3:
		await RenderingServer.frame_post_draw
	var p := 0.0
	var d := 0.0
	for i in 4:
		await RenderingServer.frame_post_draw
		p += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		d += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	var r := Vector2(p / 4.0, d / 4.0)
	print("ATTRIB %-34s primitives %7.0fk  draw calls %5.0f" % [label, r.x / 1000.0, r.y])
	return r


func _nodes_of(cls: String) -> Array:
	var out: Array = []
	for n in get_tree().root.find_children("*", "", true, false):
		var sc: Script = n.get_script()
		if sc and sc.get_global_name() == cls:
			out.append(n)
	return out


func _attribution() -> void:
	get_tree().paused = true
	var base := await _measure("everything")
	var sun: DirectionalLight3D = null
	for n in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		if (n as DirectionalLight3D).shadow_enabled:
			sun = n
	if sun:
		sun.shadow_enabled = false
		var r := await _measure("sun shadows off")
		print("ATTRIB   -> sun shadow pass ≈ %.0fk primitives, %.0f draws" % [(base.x - r.x) / 1000.0, base.y - r.y])
		sun.shadow_enabled = true
	var cvs := _nodes_of("CarVisual")
	var keep := {}
	for cv in cvs:
		for c in (cv as Node).find_children("*", "GeometryInstance3D", true, false):
			keep[c] = (c as GeometryInstance3D).cast_shadow
			(c as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var r2 := await _measure("car shadows off")
	print("ATTRIB   -> vehicle shadows ≈ %.0fk primitives, %.0f draws (%d CarVisuals)" % [(base.x - r2.x) / 1000.0, base.y - r2.y, cvs.size()])
	for c in keep:
		(c as GeometryInstance3D).cast_shadow = keep[c]
	for cv in cvs:
		(cv as Node3D).visible = false
	var r3 := await _measure("car visuals hidden")
	print("ATTRIB   -> vehicles total ≈ %.0fk primitives, %.0f draws" % [(base.x - r3.x) / 1000.0, base.y - r3.y])
	for cv in cvs:
		(cv as Node3D).visible = true
	var dented := 0
	for cv in cvs:
		var b := (cv as Node).get_node_or_null("Body") as MeshInstance3D
		if b and b.mesh and b.mesh.resource_path == "":
			dented += 1
	print("ATTRIB   (%d of %d bodies are runtime mesh copies – no import LODs)" % [dented, cvs.size()])
	for group in [["CityWorld", "Walkers"], ["CityWorld", "Traffic_"], ["Traffic", "Cars_"], ["CityWorld", "Props_"], ["CityWorld", "Detail"], ["Hinterland", ""], ["Landforms", ""], ["VehicleFx", ""], ["CityWorld", "Furniture"], ["CityWorld", "Shopfronts"], ["CityWorld", "Foliage"], ["CityWorld", "Trees"]]:
		var hidden: Array = []
		for n in get_tree().root.find_children("*", "GeometryInstance3D", true, false):
			var gi := n as GeometryInstance3D
			if not gi.visible:
				continue
			var k := _key(gi)
			if k.begins_with(group[0] + "/" + group[1]):
				gi.visible = false
				hidden.append(gi)
		var r4 := await _measure("hide %s/%s*" % group)
		print("ATTRIB   -> %s/%s* ≈ %.0fk primitives, %.0f draws (%d nodes)" % [group[0], group[1], (base.x - r4.x) / 1000.0, base.y - r4.y, hidden.size()])
		for gi in hidden:
			gi.visible = true


static func _tris(m: Mesh) -> int:
	if m == null:
		return 0
	var n := 0
	for i in m.get_surface_count():
		var arr := m.surface_get_arrays(i) if m is ArrayMesh or m is PrimitiveMesh else []
		if arr.is_empty():
			continue
		var idx = arr[Mesh.ARRAY_INDEX]
		if idx != null and idx.size() > 0:
			n += idx.size() / 3
		else:
			var v = arr[Mesh.ARRAY_VERTEX]
			n += (v.size() / 3) if v != null else 0
	return n


static var _tri_cache := {}
static func _tris_cached(m: Mesh) -> int:
	if m == null:
		return 0
	var id := m.get_instance_id()
	if not _tri_cache.has(id):
		_tri_cache[id] = _tris(m)
	return _tri_cache[id]


func _in_frustum(aabb: AABB, planes: Array) -> bool:
	for p: Plane in planes:
		var v := aabb.position
		var e := aabb.end
		# The AABB corner furthest along the plane normal (planes face outward).
		var n := p.normal
		var q := Vector3(v.x if n.x > 0.0 else e.x, v.y if n.y > 0.0 else e.y, v.z if n.z > 0.0 else e.z)
		if p.distance_to(q) > 0.0:
			return false
	return true


func _walk(n: Node, cam: Camera3D, planes: Array, cp: Vector3, groups: Dictionary, tot: Dictionary) -> void:
	if n is Node3D and not (n as Node3D).visible:
		return
	if n is GeometryInstance3D:
		var gi := n as GeometryInstance3D
		var tris := 0
		var count := 1
		if gi is MeshInstance3D:
			tris = _tris_cached((gi as MeshInstance3D).mesh)
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh:
			var mm := (gi as MultiMeshInstance3D).multimesh
			count = mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
			tris = _tris_cached(mm.mesh) * count
		if tris > 0:
			var aabb := gi.get_aabb()
			var g_aabb := gi.global_transform * aabb
			var d := g_aabb.get_center().distance_to(cp)
			var in_range := gi.visibility_range_end <= 0.0 or d < gi.visibility_range_end + gi.visibility_range_end_margin
			in_range = in_range and (gi.visibility_range_begin <= 0.0 or d >= gi.visibility_range_begin)
			var key := _key(gi)
			if not groups.has(key):
				groups[key] = {"inst": 0, "tri": 0, "shadow": 0, "max": 0}
			var g: Dictionary = groups[key]
			if in_range and _in_frustum(g_aabb, planes):
				g["inst"] += count
				g["tri"] += tris
				g["max"] = maxi(g["max"], tris / maxi(count, 1))
				tot["inst"] += count
				tot["tri"] += tris
			# Shadow pass: any caster within the shadow distance (rough: 220 m).
			if in_range and gi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF and d < 220.0:
				g["shadow"] += tris
				tot["shadow_tri"] += tris
	for c in n.get_children():
		_walk(c, cam, planes, cp, groups, tot)


func _key(gi: Node) -> String:
	# Script class of the nearest scripted ancestor + node name stem.
	var p := gi
	var owner_name := ""
	while p != null:
		var sc: Script = p.get_script()
		if sc and sc.get_global_name() != "":
			owner_name = sc.get_global_name()
			break
		p = p.get_parent()
	var stem := String(gi.name).rstrip("0123456789_@")
	return "%s/%s" % [owner_name, stem]
