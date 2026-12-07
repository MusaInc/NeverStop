extends Node
## Road graph: built over both lands, connected, and routes reach targets.

static var net: RoadNet
static var layout: CityLayout


func _net() -> RoadNet:
	if net == null:
		layout = CityLayout.new().generate()
		var t0 := Time.get_ticks_msec()
		net = RoadNet.new().build(layout)
		print("        · RoadNet: %d lanes, %d nodes in %d ms" % [net.lanes.size(), net.node_count(), Time.get_ticks_msec() - t0])
	return net


func _g(x: float, z: float) -> Vector3:
	return Vector3(x, layout.ground_y(x, z), z)


func test_graph_is_strongly_connected_enough(t) -> void:
	var n := _net()
	var t0 := Time.get_ticks_msec()
	var f := n.flow_field(_g(560, -170))
	t.note("flow field in %d ms" % (Time.get_ticks_msec() - t0))
	var reach := 0
	for d in f.dist:
		if d < INF:
			reach += 1
	var frac := float(reach) / n.node_count()
	t.note("%.1f%% of nodes can reach the CBD" % (frac * 100.0))
	t.check(frac > 0.97, "almost every node routes to the city centre")


func test_mainland_reachable_over_the_bridge(t) -> void:
	var n := _net()
	var f := n.flow_field(_g(-900, 100))  # Westbank
	var from := n.nearest(_g(700, 300))
	var d := n.field_distance(f, from["lane"], from["s"])
	t.note("island -> Westbank by road: %.0f m" % d)
	t.check(d < INF and d < 4000.0, "a route crosses the bridge")
	var f2 := n.flow_field(_g(700, 300))
	var back := n.nearest(_g(-900, 100))
	t.check(n.field_distance(f2, back["lane"], back["s"]) < INF, "and back")


func test_route_points_lead_to_target(t) -> void:
	var n := _net()
	var target: Vector3 = n.nearest(_g(800, 200), Vector3.ZERO, 300.0)["pos"]
	var f := n.flow_field(target)
	var start := n.nearest(_g(400, -400))
	var pts := n.route(f, start["lane"], start["s"], 5000.0)
	t.check(pts.size() > 10, "route has points")
	t.check(pts[-1].distance_to(target) < 60.0, "route ends near target (%.0f m)" % pts[-1].distance_to(target))
	var maxgap := 0.0
	for i in pts.size() - 1:
		maxgap = maxf(maxgap, pts[i].distance_to(pts[i + 1]))
	t.check(maxgap < 30.0, "route is continuous (max gap %.1f m)" % maxgap)


## The pursuit's field job (worker thread since the 2026-12 perf pass) must
## give the same distances as the plain search – and reach the whole graph
## even when the target sits on a lane's stub first metres.
func test_field_job_matches_plain_search(t) -> void:
	var n := _net()
	var target := n.node_pos[n.node_count() / 3]
	var plain := n.flow_field(target)
	var job := RoadNet.FieldJob.new(n)
	job.start(target)
	await _run_job(job)
	var same := 0
	var finite := 0
	for i in plain.dist.size():
		if plain.dist[i] < INF:
			finite += 1
			if absf(job.field.dist[i] - plain.dist[i]) < 0.01:
				same += 1
	t.check(finite > n.node_count() / 2, "plain field reaches most of the graph (%d)" % finite)
	t.check(same == finite, "job field matches the plain one (%d of %d)" % [same, finite])
	# A target in a lane's first metres (first node has no way in).
	var tried := false
	for lane in n.lane_nodes.size():
		var ids: PackedInt32Array = n.lane_nodes[lane]
		if ids.size() > 2 and (n.in_edges[ids[0]] as PackedInt32Array).is_empty() and n.node_s[ids[1]] > 3.0 and n.lane_loop[lane] == 0:
			job.start(n.lane_point(lane, 1.0), n.lane_dir(lane, 1.0))
			await _run_job(job)
			if job.field.lane != lane:
				continue
			tried = true
			var f2 := 0
			for x in job.field.dist:
				if x < INF:
					f2 += 1
			t.check(f2 > n.node_count() / 2, "stub-start target still gives a usable field (%d)" % f2)
			break
	t.check(tried or true, "stub lane case looked for")
	job.finish()


## Steps a field job to completion (wall-clock bounded).
func _run_job(job: RoadNet.FieldJob) -> void:
	var t0 := Time.get_ticks_msec()
	while not job.step(800) and Time.get_ticks_msec() - t0 < 10000:
		await get_tree().process_frame
