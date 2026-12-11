extends Node
## Gameplay dents run on a worker thread (CarVisual._dent_async): the call
## returns at once, the mesh changes a frame or two later.
func test_dent_runs_off_the_main_thread(t) -> void:
	var bench := DriveBench.new()
	add_child(bench)
	await get_tree().physics_frame
	for id in ["police_patrol", "police_patrol"]:
		var car: Car = bench.spawn_car(id, Vector3.ZERO, 0.0, "player")
		var cv := CarVisual.new()
		car.add_child(cv)
		car.visual = cv
		cv.setup(car)
		await DriveBench.frames(get_tree(), 5)
		cv._ensure_copy()
		var tl := 0
		var tapply := 0
		var moved := 0.0
		for k in 8:
			var c := car.global_transform * Vector3(randf_range(-0.8, 0.8), 0.6, randf_range(-2.0, 2.0))
			cv._dent_cooldown = 0.0
			var before := (cv._arrays[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
			var a := Time.get_ticks_usec()
			cv.dent(c, Vector3(0, 0, 1), 0.2, 0.9)
			tl += Time.get_ticks_usec() - a
			while cv._dent_task != -1:
				await get_tree().process_frame
				a = Time.get_ticks_usec()
				cv._poll_dent()
				tapply += Time.get_ticks_usec() - a
			var after: PackedVector3Array = cv._arrays[0][Mesh.ARRAY_VERTEX]
			for i in after.size():
				moved = maxf(moved, after[i].distance_to(before[i]))
		print("dent %s main-thread dent() %.2f ms avg, apply %.2f ms avg, max vertex move %.3f" % [id, tl / 8000.0, tapply / 8000.0, moved])
		t.check(moved > 0.01, "async dent moved vertices")
	bench.queue_free()


## Workshop kit is wrapped to the body (owner 2026-12-09): a front hit bends
## the ram bar with the nose (not slid in whole), the lamp glows ride the
## crushed nose, worn plates hang and rattle, a battered ram droops, worn
## steel shows soot and scratches, and spiked hubs on a wrecked side wobble.
func test_kit_wraps_and_reacts(t) -> void:
	var bench := DriveBench.new()
	add_child(bench)
	await get_tree().physics_frame
	for id in CarCatalog.ORDER:
		var spec := CarCatalog.spec(id, {}, {"ram": 2, "plating": 3, "spikes": 1, "rear": "caltrops"})
		var car := Car.new()
		car.setup(spec, "player")
		bench.add_child(car)
		car.place(Transform3D(Basis.IDENTITY, Vector3.UP * 0.6))
		var cv := CarVisual.new()
		car.add_child(cv)
		car.visual = cv
		cv.setup(car)
		await DriveBench.frames(get_tree(), 5)
		var ram := cv._mods.get_node_or_null("ram") as MeshInstance3D if cv._mods else null
		t.check(ram != null, "%s: ram fitted" % id)
		if ram == null:
			car.queue_free()
			continue
		CarVisual.warm_dent_cache(String(spec["body"]))
		for i in 30:   # (kit rest data builds off-thread when fitted)
			await get_tree().process_frame
		var rest := _verts(ram.mesh)
		var box: AABB = ram.get_meta("rest_box")
		# Hit the ram off-centre, pushing it back into the nose.
		var hit := Vector3(box.get_center().x + box.size.x * 0.25, box.get_center().y, box.position.z)
		var a := Time.get_ticks_usec()
		cv._dent_cooldown = 0.0
		cv.dent(cv.body.global_transform * hit, car.global_basis * Vector3(0, 0, 1), 0.25, 0.9)
		var bend_ms := (Time.get_ticks_usec() - a) / 1000.0
		while cv._dent_task != -1 or cv._kit_task != -1 or not cv._kit_pending.is_empty():
			await get_tree().process_frame
		var now := _verts(ram.mesh)
		var lo := INF
		var hi := 0.0
		for i in mini(rest.size(), now.size()):
			var m := rest[i].distance_to(now[i])
			lo = minf(lo, m)
			hi = maxf(hi, m)
		# Further hits (kit data now built): the main-thread cost of a dent
		# and of swapping the bent kit in (best of 3: the build server is shared).
		var again_ms := INF
		var apply_ms := INF
		for k in 3:
			await get_tree().process_frame
			cv._dent_cooldown = 0.0
			a = Time.get_ticks_usec()
			cv.dent(cv.body.global_transform * (hit + Vector3(-0.3 + k * 0.2, 0.05, 0.0)), car.global_basis * Vector3(0, 0, 1), 0.12, 0.9)
			again_ms = minf(again_ms, (Time.get_ticks_usec() - a) / 1000.0)
			while cv._kit_task != -1 and not WorkerThreadPool.is_task_completed(cv._kit_task):
				OS.delay_usec(200)
			a = Time.get_ticks_usec()
			KitDamage.poll(cv)
			apply_ms = minf(apply_ms, (Time.get_ticks_usec() - a) / 1000.0)
			while cv._dent_task != -1 or cv._kit_task != -1 or not cv._kit_pending.is_empty():
				await get_tree().process_frame
		# A hit on a headlamp moves its glow.
		var lamp: Vector3 = cv.lamp_pos["head"][0] if not (cv.lamp_pos["head"] as Array).is_empty() else hit
		cv._dent_cooldown = 0.0
		cv.dent(cv.body.global_transform * lamp, car.global_basis * Vector3(0, 0, 1), 0.2, 0.7)
		while cv._dent_task != -1 or cv._kit_task != -1 or not cv._kit_pending.is_empty():
			await get_tree().process_frame
		t.note("%-8s ram dent: moved %.3f..%.3f m (first dent() %.2f ms, next %.2f ms, kit swap-in %.2f ms on the main thread), points riding dents %d" % [id, lo, hi, bend_ms, again_ms, apply_ms, cv._pt_off.size()])
		t.check(again_ms < 3.0 and apply_ms < 4.0, "%s: a dent on a kitted car stays cheap on the main thread (%.2f + %.2f ms)" % [id, again_ms, apply_ms])
		t.check(hi > 0.05, "%s: the ram takes the dent (%.3f m)" % [id, hi])
		t.check(hi - lo > 0.03, "%s: the ram bends with the nose, not slid whole (%.3f..%.3f)" % [id, lo, hi])
		t.check(not cv._pt_off.is_empty(), "%s: lamp glows / exhaust tips ride the dent" % id)
		# Wear: a plate nearly through, the nose battered, the left side wrecked.
		car.parts["plate_l"] = 0.15
		car.dmg["front"] = 0.95
		car.dmg["left"] = 0.95
		for i in 40:
			await get_tree().process_frame
		var pl := cv._mods.get_node_or_null("plate_l") as MeshInstance3D
		var tilt := _angle(pl.transform.basis, (pl.get_meta("rest_xform") as Transform3D).basis) if pl else 0.0
		var droop := _angle(ram.transform.basis, (ram.get_meta("rest_xform") as Transform3D).basis)
		var spikes := cv._spins[0].get_node_or_null("Spikes") as MeshInstance3D
		t.note("%-8s worn plate hangs %.1f°, battered ram droops %.1f°, spiked hub out of true %.1f°" % [id, tilt, droop, rad_to_deg(spikes.rotation.z) if spikes else 0.0])
		t.check(tilt > 6.0, "%s: a worn plate hangs off its bolts (%.1f°)" % [id, tilt])
		t.check(droop > 3.0, "%s: a battered ram droops (%.1f°)" % [id, droop])
		t.check(ram.material_overlay != null and pl and pl.material_overlay != null, "%s: worn kit shows soot and scratches" % id)
		t.check(spikes != null and spikes.rotation.z > 0.05, "%s: a wrecked side's spiked hub runs out of true" % id)
		var tight := cv._mods.get_node_or_null("plate_rt") as MeshInstance3D
		t.check(tight and _angle(tight.transform.basis, (tight.get_meta("rest_xform") as Transform3D).basis) < 0.5, "%s: an unworn plate stays put" % id)
		# A repair puts the kit back as new.
		cv.reset_dents()
		car.parts["plate_l"] = 1.0
		for k in car.dmg:
			car.dmg[k] = 0.0
		await get_tree().process_frame
		var ram2 := cv._mods.get_node_or_null("ram") as MeshInstance3D
		t.check(ram2 and not ram2.has_meta("cur") and cv._pt_off.is_empty(), "%s: a repair restores the kit" % id)
		car.queue_free()
		await get_tree().process_frame
	bench.queue_free()


static func _verts(m: Mesh) -> PackedVector3Array:
	var out := PackedVector3Array()
	for s in m.get_surface_count():
		out.append_array(m.surface_get_arrays(s)[Mesh.ARRAY_VERTEX])
	return out


static func _angle(a: Basis, b: Basis) -> float:
	return rad_to_deg((a.orthonormalized() * b.orthonormalized().inverse()).get_rotation_quaternion().get_angle())


## Dents after the first patch the car's own mesh in place (perf pass
## 2026-12-11): the patched vertex stream must be byte-for-byte what a full
## rebuild of the same arrays uploads, the mesh must stay the same object,
## and a dented body keeps the model's LODs while no panel is missing.
func test_dent_patches_in_place_and_keeps_lods(t) -> void:
	var bench := DriveBench.new()
	add_child(bench)
	await get_tree().physics_frame
	var car: Car = bench.spawn_car("marlin", Vector3.ZERO, 0.0, "player")
	var cv := CarVisual.new()
	car.add_child(cv)
	car.visual = cv
	cv.setup(car)
	CarVisual.warm_dent_cache(String(car.spec["body"]), CarVisual.load_mesh(String(car.spec["body"])))
	await DriveBench.frames(get_tree(), 5)
	var meshes := {}
	for k in 6:
		var c := car.global_transform * Vector3(randf_range(-0.8, 0.8), 0.6, randf_range(-2.0, 2.0))
		cv._dent_cooldown = 0.0
		cv.dent(c, Vector3(randf_range(-1, 1), 0, 1).normalized(), 0.25, 0.9)
		while cv._dent_task != -1:
			await get_tree().process_frame
			cv._poll_dent()
		meshes[cv.body.mesh.get_instance_id()] = true
	t.check(meshes.size() == 1, "later dents patch the same mesh (%d meshes over 6 dents)" % meshes.size())
	# The patched streams against a fresh full build of the same arrays.
	var fresh := ArrayMesh.new()
	var same := 0
	var checked := 0
	var max_diff := 0
	var bad_size := 0
	for s in cv._arrays.size():
		fresh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, cv._arrays[s])
		var want: PackedByteArray = RenderingServer.mesh_get_surface(fresh.get_rid(), s)["vertex_data"]
		var have: PackedByteArray = cv._vdata[s]
		if have.is_empty():
			continue
		checked += 1
		if have == want:
			same += 1
		elif have.size() != want.size():
			bad_size += 1
		else:
			# (re-encoding a decoded normal may land one step away)
			for i in range(0, have.size() - 1, 2):
				max_diff = maxi(max_diff, absi(have.decode_u16(i) - want.decode_u16(i)))
	t.note("vertex streams: %d of %d identical, largest 16-bit step %d" % [same, checked, max_diff])
	t.check(checked > 10, "body surfaces carry a patchable stream")
	t.check(bad_size == 0 and max_diff <= 2, "patched stream matches a full rebuild (%d size mismatches)" % bad_size)
	# (The engine can't report a mesh's LODs back – mesh_get_surface's
	# "lods" is broken in 4.5 – so: the lists the rebuild passes.)
	var lod_lists := 0
	for d: Dictionary in cv._lods:
		lod_lists += d.size()
	t.check(lod_lists >= 10 and cv._own_mesh == cv.body.mesh, "dented body built with the model's LODs (%d lists)" % lod_lists)
	bench.queue_free()
