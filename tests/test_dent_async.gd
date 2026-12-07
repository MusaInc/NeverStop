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
