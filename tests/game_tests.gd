extends Node
## Whole-game tests, run inside the real main scene (autoloads, world,
## pursuit, UI):  godot --headless --fixed-fps 60 res://scenes/main.tscn -- --gametest [--save=...]
## Prints ok/FAIL lines like tests/run_tests.gd and quits with the failure count.

var game: Node
var failures := 0
var passes := 0
var _cur := ""
var _cur_failed := false


func check(cond: bool, msg: String) -> void:
	if not cond:
		_cur_failed = true
		print("        ✗ ", msg)


func note(msg: String) -> void:
	print("        · ", msg)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	SaveData.use_file("user://gametest_save.json")
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://gametest_save.json"))
	SaveData.load_data()
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	var only := str(game.args.get("gametest", "1"))
	for m in get_method_list():
		var n: String = m["name"]
		if not n.begins_with("test_"):
			continue
		if only != "1" and not only in n:
			continue
		_cur = n
		_cur_failed = false
		await call(n)
		if _cur_failed:
			failures += 1
			print("  FAIL  game.", n)
		else:
			passes += 1
			print("  ok    game.", n)
	print("\n%d passed, %d failed  (game tests, %.1fs)" % [passes, failures, (Time.get_ticks_msec() - t0) / 1000.0])
	get_tree().quit(failures)


func _start(heat := 1, bot := true) -> void:
	get_tree().paused = false
	if bot:
		game.args["bot"] = "1"
	else:
		game.args.erase("bot")
	game.args["heat"] = str(heat)
	game.state = game.State.MENU
	game.start_run()
	await _frames(5)


## Every lane is drivable: a ray down at each lane point (3 m apart) finds
## road surface at the lane's height. Catches gaps and steps in the deck
## (the bridge's west anchorage used to sit 2 m below the roadway).
func test_0_roads_are_continuous() -> void:
	var net: RoadNet = game.net
	var space: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collision_mask = Car.RAY_MASK
	var bad: Array = []
	var total := 0
	for li in net.lanes.size():
		var pts: PackedVector3Array = net.lanes[li]
		for p in pts:
			total += 1
			q.from = p + Vector3.UP * 2.5
			q.to = p + Vector3.DOWN * 4.0
			var h := space.intersect_ray(q)
			var dy: float = (h["position"] as Vector3).y - p.y if not h.is_empty() else -99.0
			if game.jumps and dy > 0.0:
				dy -= maxf(0.0, game.jumps.height_at(p) - p.y)
			if dy < -0.45 or dy > 0.6:
				bad.append([p, dy])
				if OS.has_environment("ROAD_DEBUG"):
					note("lane %d p %s dy %.2f hit %s" % [li, str(p), dy, str(h.get("collider"))])
	# Cluster for the report.
	var clusters: Array = []
	for b in bad:
		var hit := false
		for c in clusters:
			if (c[0] as Vector3).distance_to(b[0]) < 25.0:
				c[1] += 1
				c[2] = minf(c[2], b[1])
				hit = true
				break
		if not hit:
			clusters.append([b[0], 1, b[1]])
	for c in clusters.slice(0, 30):
		note("gap at %s: %d points, worst %.2f m" % [str((c[0] as Vector3).round()), c[1], c[2]])
	note("%d / %d lane points without road under them (%d places)" % [bad.size(), total, clusters.size()])
	# WorldState's hill streets: the lane polyline is sampled every few metres
	# and rides up to ~0.9 m over the road in the dips between samples (the
	# road itself is continuous; cars drive the collision, not the line).
	# A hole is no road within 1 m below the lane.
	var holes := bad.filter(func(b): return b[1] < -1.0).size()
	var floating := bad.filter(func(b): return b[1] < 0.0 and b[1] >= -1.0).size()
	check(holes == 0, "no holes or drops in the roadway (%d)" % holes)
	check(floating <= total / 200, "lane line within 1 m of the road (%d floating, max %d)" % [floating, total / 200])
	check(bad.size() - holes - floating <= total / 2000, "almost no steps up out of the lane surface")


func test_1_menu_then_play() -> void:
	game.enter_menu()
	await _frames(10)
	check(game.state == game.State.MENU, "starts in the menu")
	check(game.menus.current == "title", "title screen shown")
	await _start(1)
	check(game.state == game.State.PLAYING, "PLAY starts a run")
	check(game.score.running and game.score.score < 50.0, "score reset")


func test_2_police_arrive_fairly() -> void:
	await _start(3)
	game.director.audit.clear()
	await _frames(60 * 40)
	var spawns := 0
	var bad := 0
	var promotes := 0
	var close := 0.0
	var spawn_ahead := 0
	var promote_ahead := 0
	for a in game.director.audit:
		if a[0] == "spawn" and float(a[3]) > 0.0:
			spawn_ahead += 1
		elif a[0] == "promote" and float(a[3]) > 0.0:
			promote_ahead += 1
		if a[0] == "spawn":
			spawns += 1
			if a[2] or a[1] < PursuitDirector.SPAWN_MIN * 0.75:
				bad += 1
		else:
			promotes += 1
			if a[2] or a[1] < 45.0:
				bad += 1
			close = maxf(close, a[1])
	note("%d dispatched (%d ahead), %d became cars (%d ahead), %d unfair" % [spawns, spawn_ahead, promotes, promote_ahead, bad])
	# Police come at the player from where they're heading, not up from behind.
	check(spawn_ahead >= spawns * 0.8, "most units start ahead of the player (%d / %d)" % [spawn_ahead, spawns])
	check(spawns >= 4, "units are dispatched at heat 3")
	check(promotes >= 1, "some reach the player as cars")
	check(bad == 0, "nobody appears in view or right next to the player")


## Forward interception (2026-12): units are staged out of view on roads
## feeding the player's likely routes, launched with a warning, and more of
## the close encounters come through the windshield than from behind. A
## U-turn stands down the staged ones it made pointless.
func test_2e_forward_interception() -> void:
	await _start(2)
	var d: PursuitDirector = game.director
	d.no_bust = true
	d.audit.clear()
	var launches := [0]
	var cb := func(_k, _p, _a): launches[0] += 1
	d.ambush_launched.connect(cb)
	await _frames(60 * 80)
	var st: Dictionary = d.ambush.stats
	var stages := 0
	var bad := 0
	for a in d.audit:
		if a[0] != "stage":
			continue
		stages += 1
		if a[2] or float(a[1]) < AmbushPlanner.STAGE_MIN * 0.95:
			bad += 1
	var pr: Dictionary = d.pressure
	note("ambush %s, not staged %s" % [st, d.ambush.fails])
	note("pressure %s" % pr)
	check(int(st["launched"]) >= 4, "interceptions launched over 80 s at heat 2 (%d)" % st["launched"])
	check(launches[0] == int(st["launched"]), "every launch is announced to the HUD (%d / %d)" % [launches[0], st["launched"]])
	check(stages > 0 and bad == 0, "staged out of view and away from the player (%d staged, %d bad)" % [stages, bad])
	check(int(st["warn_short"]) == 0, "no contact sooner than %.1f s after its warning (%d)" % [AmbushPlanner.WARN_MIN, st["warn_short"]])
	check(int(pr["close_ahead"]) >= int(pr["close_behind"]), "more close encounters from ahead than behind (%d vs %d)" % [pr["close_ahead"], pr["close_behind"]])
	# (Average presence varies run to run with where the chase goes – 1 in 5
	# runs came out a few % behind; the close encounters above are the point.)
	check(float(pr["ahead"]) >= float(pr["behind"]) * 0.9, "police ahead about as often as behind or more (%d vs %d samples)" % [pr["ahead"], pr["behind"]])
	# Abrupt U-turn: everything staged for the way they were going stands down.
	var p: Car = game.player
	var back := -p.global_basis.z
	p.place(Transform3D(Basis.looking_at(-back, Vector3.UP), p.global_position + Vector3.UP * 0.3), -back * 20.0)
	await _frames(60 * 2)
	var stale := 0
	for a in d.ambush.active:
		if a["phase"] == "staged":
			var to: Vector3 = (a["junction_pos"] as Vector3) - p.global_position
			if to.dot(d._player_heading()) < -20.0:
				stale += 1
	check(stale == 0, "after a U-turn no unit waits at a junction behind the player (%d)" % stale)
	d.ambush_launched.disconnect(cb)
	d.no_bust = false


## Police pressure, measured (bench for the AI pass): the autopilot evades
## at heat 2 for 90 s with busts off. Prints the combat numbers.
func test_2g_police_pressure() -> void:
	await _start(2)
	var d: PursuitDirector = game.director
	d.no_bust = true
	for k in d.combat:
		d.combat[k] = {} if d.combat[k] is Dictionary else (0 if d.combat[k] is int else 0.0)
	await _frames(60 * 90)
	var c: Dictionary = d.combat
	var t := maxf(float(c["time"]), 1.0)
	note("combat 90 s heat 2: contacts %d (%.1f/min), spins %d, pits %d, self-wrecks %d, player wrecks %d, police within 25 m %.0f%% of the time, nearest avg %.0f m, bust peak %.2f" % [
		c["contacts"], float(c["contacts"]) / t * 60.0, c["spins"], c["pits"], c["self_wrecks"], c["player_wrecks"],
		float(c["near_t"]) / t * 100.0, float(c["nearest_sum"]) / maxf(float(c["nearest_n"]), 1.0), c["bust_peak"]])
	note("wrecked because: %s; PIT aligns %d, strikes %d; states %s; hard hits by %s; touches %d (%d above 54 km/h, %.1f s in contact)" % [c.get("why", {}), c.get("aligns", 0), c.get("strikes", 0), c.get("states", {}), c.get("hit_by", {}), c.get("touches", 0), c.get("fast_touches", 0), c.get("touch_t", 0.0)])
	check(float(c["time"]) > 80.0, "the chase ran")
	d.no_bust = false


## Aim: one attacker starting 35 m behind a player driving fast (the
## autopilot, no civilians, no other police). How long until it lands a hit,
## and how many it lands in 25 s. Before the aim pass police aimed at the
## player's position and braked to ~7 m/s whenever they drew alongside (the
## arc speed limit), so a car at speed was rarely touched.
func test_2i_police_aim() -> void:
	var firsts: Array = []
	var hits := 0
	var spins := 0
	var fast := 0
	var hard := 0
	var trials := 8
	var v_sum := 0.0
	var v_n := 0
	for trial in trials:
		note("trial %d starting" % trial)
		game.args["nociv"] = "1"
		await _start(4)
		game.args.erase("nociv")
		var d: PursuitDirector = game.director
		d.no_bust = true
		await _frames(60 * (3 + trial % 4))
		d.clear()
		d.active = true
		var pl: Car = game.player
		# The attacker: on the road 35 m behind, at the player's speed.
		var u := PoliceUnit.new()
		u.id = 9000 + trial
		u.kind = "interceptor"
		u.role = "aggressor"
		u.skill = 0.9
		u.flank = 1.0
		var back := pl.global_position - d._player_heading() * 35.0
		var nr: Dictionary = game.net.nearest(back, d._player_heading(), 40.0)
		u.pos = game.net.lane_point(nr["lane"], nr["s"]) if not nr.is_empty() else back
		u.heading = d._player_heading()
		u.state = "respond"
		u.spawn_time = d.time
		d.units.append(u)
		d.place_physical(u, maxf(pl.speed, 15.0))
		note("trial %d: player %.0f km/h, attacker %.0f m behind" % [trial, pl.speed * 3.6, u.car.global_position.distance_to(pl.global_position)])
		var first := -1.0
		var touching := false
		var spun := false
		for f in 60 * 25:
			d._spawn_t = 1e9
			await get_tree().physics_frame
			if u.car == null or not u.alive():
				break
			v_sum += pl.speed
			v_n += 1
			var t := u.car.get_colliding_bodies().has(pl)
			if t and not touching:
				hits += 1
				if (u.car.linear_velocity - pl.linear_velocity).length() > 4.0:
					hard += 1
				if pl.speed > 15.0:
					fast += 1
				if first < 0.0:
					first = f / 60.0
			touching = t
			if pl.spin_out_t > 0.0 and not spun:
				spins += 1
			spun = pl.spin_out_t > 0.0
		firsts.append(first)
		d.no_bust = false
	var landed := firsts.filter(func(x): return x >= 0.0)
	var avg := 0.0
	for x in landed:
		avg += float(x)
	avg /= maxf(landed.size(), 1)
	note("aim: first hit %s s (avg %.1f s, %d/%d trials), %d hits (%d above 54 km/h, %d closing > 4 m/s), %d spin-outs in %d x 25 s; player avg %.0f km/h" % [
		str(firsts.map(func(x): return snappedf(x, 0.1))), avg, landed.size(), trials, hits, fast, hard, spins, trials, v_sum / maxf(v_n, 1) * 3.6])
	check(landed.size() >= 1, "the attacker lands a hit at least once")


func test_3_single_touch_is_not_a_bust() -> void:
	await _start(2)
	await _frames(60 * 8)
	check(game.director.bust < 0.5 or game.player.speed < 3.5, "bust meter only fills when stopped")


func test_4_stopping_among_police_gets_busted() -> void:
	await _start(4, false)
	game.input.enabled = false
	# Park the player and bring the nearest police in.
	var busted := [false]
	game.director.busted.connect(func(): busted[0] = true, CONNECT_ONE_SHOT)
	for i in 60 * 70:
		game.player.throttle = 0.0
		game.player.brake = 1.0
		await get_tree().physics_frame
		if busted[0]:
			break
	note("bust after %.0f s of standing still (%d units)" % [game.director.time - PursuitDirector.HEAT_AT[3], game.director.alive_count()])
	check(busted[0], "a stopped car surrounded by police is busted")
	await _frames(60 * 4)
	check(game.state == game.State.BUSTED, "busted state")
	check(game.menus.current == "results", "results screen shown")
	check(not game.hud.visible, "HUD hidden behind the results")
	check(SaveData.data["runs"] >= 1, "run recorded in the profile")
	game.input.enabled = true


func test_5_retry_is_instant_and_clean() -> void:
	# (The streamed world is left out: chunks load round wherever each retry
	# spawns, so its count follows the route, not leaks.)
	var n0 := Performance.get_monitor(Performance.OBJECT_NODE_COUNT) - _world_nodes()
	var pool0 := _pooled_nodes()
	var census0 := _node_census()
	for i in 3:
		await _start(1)
		await _frames(60 * 6)
		game.director.busted.emit()
		await _frames(60 * 5)
	var t_restart := Time.get_ticks_msec()
	await _start(1)
	note("restart took %d ms wall (headless)" % (Time.get_ticks_msec() - t_restart))
	# Nothing of the last chase carries over: attacks, the tail slot, the
	# player's drift / spin, half-done dents.
	check(game.director.ambush.active.is_empty(), "no ambush carried into the new run")
	check(game.director._tail.is_empty(), "tail attacker slots reset")
	check(not game.player.drift_mode and game.player.spin_out_t <= 0.0, "player starts with no drift / spin state")
	var pv := game.player.visual as CarVisual
	check(pv == null or (pv._dent_task == -1 and pv._dent_pending.is_empty() and pv._detach_jobs.is_empty()), "no dent work pending on the fresh car")
	await _frames(30)
	# (The police pool keeps its cars between runs by design: counted apart,
	# as in the long-session test.)
	var n1 := Performance.get_monitor(Performance.OBJECT_NODE_COUNT) - _world_nodes() - (_pooled_nodes() - pool0)
	note("nodes outside the streamed world: %d before, %d after 3 retries (pool %d -> %d nodes)" % [n0, n1, pool0, _pooled_nodes()])
	check(game.state == game.State.PLAYING, "retry runs again")
	check(n1 < n0 + 400, "no runaway node growth across retries")
	if n1 >= n0 + 200:
		_note_growth(census0, _node_census())


func test_6_pause_and_resume() -> void:
	await _start(1)
	game.pause()
	await get_tree().process_frame
	check(get_tree().paused and game.state == game.State.PAUSED, "paused")
	var p0: Vector3 = game.player.global_position
	await get_tree().create_timer(0.5, true).timeout
	check(game.player.global_position.distance_to(p0) < 0.01, "nothing moves while paused")
	game.resume()
	await _frames(10)
	check(not get_tree().paused and game.state == game.State.PLAYING, "resumed")


func test_7_civilians_drive_and_crash() -> void:
	await _start(1)
	await _frames(60 * 3)
	var cars: Array = game.civilians.active_cars()
	check(cars.size() > 8, "civilian traffic around the player (%d)" % cars.size())
	var c: Dictionary = {}
	for e in game.civilians.cars:
		if e["active"]:
			c = e
			break
	var p0: Vector3 = (c["car"] as Car).global_position
	await _frames(60)
	check((c["car"] as Car).global_position.distance_to(p0) > 1.0 or c["v"] < 1.0, "a civilian moves along its lane (or queues)")
	game.civilians._wake(c, null)
	await _frames(5)
	check(not (c["car"] as Car).freeze and c["wrecked"], "a hit civilian becomes a physical wreck")


func test_8_street_furniture_breaks() -> void:
	await _start(1)
	var item: Array = []
	for cell in game.props._grid.values():
		for it in cell:
			if it[0] == "streetlight" and (it[1] as Transform3D).origin.distance_to(game.player.global_position) < 300.0:
				var p: Vector3 = (it[1] as Transform3D).origin
				if game.world.broken.has(it[3]) or (it[4] as CityWorld).broken.has(it[3]):
					continue
				# Nothing parked or wrecked in the way (earlier tests leave cars around).
				var clear := true
				for c in game.civilians.active_cars():
					if (c as Car).global_position.distance_to(p + Vector3(0, 0, 3)) < 8.0:
						clear = false
				# (police cars and wrecks too)
				for u in game.director.units:
					if u.car and is_instance_valid(u.car) and u.car.global_position.distance_to(p + Vector3(0, 0, 3)) < 8.0:
						clear = false
				if not clear:
					continue
				item = it
				break
		if not item.is_empty():
			break
	check(not item.is_empty(), "a streetlight nearby")
	if item.is_empty():
		return
	var at: Vector3 = (item[1] as Transform3D).origin
	game.player.place(Transform3D(Basis(), at + Vector3(0, 0.5, 6.0)), Vector3(0, 0, -15.0))
	await _frames(40)
	note("streetlight at %s, car now at %s (%.0f km/h), health %.2f" % [str(at.round()), str(game.player.global_position.round()),
		game.player.speed * 3.6, game.player.health])
	check(game.world.broken.has(item[3]) or (item[4] as CityWorld).broken.has(item[3]), "driving through a streetlight knocks it down")


func _press(text: String) -> bool:
	for b in game.menus.find_children("*", "Button", true, false):
		var bt := b as Button
		if bt.is_visible_in_tree() and (str(bt.name) == text or bt.text == text) and not bt.disabled:
			# On screen (a button pushed below the edge can't be tapped).
			var r := bt.get_global_rect()
			var vp := game.get_viewport().get_visible_rect()
			if not vp.encloses(r):
				note("'%s' is off screen at %s" % [text, r])
				return false
			bt.pressed.emit()
			return true
	return false


func test_9_garage_select_changes_car() -> void:
	game.quit_to_menu()
	await _frames(5)
	SaveData.data["cash"] = 100000
	SaveData.data["owned"] = ["kestrel"]
	SaveData.data["car"] = "kestrel"
	game.select_car("kestrel")
	await _frames(3)
	game.menus.show_screen("garage")
	await _frames(5)
	# Through the real buttons: NEXT to the Marlin, buy it, drive it.
	check(_press("Next"), "NEXT is on screen and tappable")
	await _frames(3)
	check(_press("Buy"), "BUY is offered for a car you don't own")
	await _frames(3)
	check(SaveData.owns("marlin"), "bought the Marlin")
	check(game.car_id == "marlin", "buying selects it (%s)" % game.car_id)
	check(game.get_tree().paused and game.get_viewport().disable_3d, "the city behind the showroom is paused and not rendered")
	check(_press("Prev"), "PREV is on screen and tappable")
	await _frames(3)
	check(_press("Drive"), "DRIVE THIS for an owned car")
	await _frames(3)
	check(game.car_id == "kestrel" and SaveData.data["car"] == "kestrel", "switched back to the Kestrel")
	_press("Next")
	await _frames(3)
	check(_press("Drive"), "and to the Marlin again")
	await _frames(3)
	check(_press("Back"), "BACK to the title")
	await _frames(3)
	check(not game.get_tree().paused and not game.get_viewport().disable_3d, "leaving the garage resumes the city")
	check(game.player.spec["id"] == "marlin", "the attract car is the chosen one after the garage (%s)" % game.player.spec["id"])
	check(_press("PLAY"), "PLAY")
	await _frames(10)
	check(game.state == game.State.PLAYING and game.player.spec["id"] == "marlin", "the chase uses the chosen car (%s)" % game.player.spec["id"])
	# Busted -> CHANGE CAR -> garage works from the results screen too.
	game.state = game.State.BUSTED
	game.quit_to_menu()
	game.menus.show_screen("garage")
	await _frames(3)
	check(game.menus.current == "garage" and _press("Next"), "garage reachable again after a chase")
	SaveData.data["car"] = "kestrel"
	game.select_car("kestrel")
	game.menus.show_screen("")


func test_9b_backgrounding_pauses_and_back_resumes() -> void:
	await _start(1, false)
	await _frames(20)
	game.autopause = true
	game._notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	await _frames(2)
	check(game.state == game.State.PAUSED and get_tree().paused, "going to the background pauses the chase")
	# B / Esc on the pause screen resumes, and doesn't instantly re-pause.
	var ev := InputEventAction.new()
	ev.action = "ui_cancel"
	ev.pressed = true
	Input.parse_input_event(ev)
	await _frames(4)
	check(game.state == game.State.PLAYING and not get_tree().paused, "Back resumes")
	game.autopause = false
	# Back from a menu screen returns to the title.
	game.quit_to_menu()
	game.menus._back_to = "title"
	game.menus.show_screen("records")
	await _frames(2)
	Input.parse_input_event(ev)
	await _frames(3)
	check(game.menus.current == "title", "Back leaves Records (%s)" % game.menus.current)


func test_z_long_session_stays_stable() -> void:
	await _start(1)
	await _frames(120)
	var ms0 := await _wall_ms_per_frame(240)
	var n0 := Performance.get_monitor(Performance.OBJECT_NODE_COUNT) - _pooled_nodes()
	var mem0 := Performance.get_monitor(Performance.MEMORY_STATIC)
	var peak_units := 0
	# Five simulated minutes with the escalation running (recoveries on).
	for i in 60 * 300:
		await get_tree().physics_frame
		if i % 600 == 0:
			peak_units = maxi(peak_units, game.director.alive_count())
		if game.state == game.State.BUSTED:
			await _start(int(game.director.heat))
	var heat_end := int(game.director.heat)
	var n_busy := Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	# A leak survives a restart; live police/chunks at heat 8-9 don't. Compare
	# a fresh run with the fresh run we started from (same start, settled).
	await _start(1)
	await _frames(120)
	var ms1 := await _wall_ms_per_frame(240)
	note("fresh-run frame cost (wall, headless): %.2f ms at the start, %.2f ms after 5 min + restart" % [ms0, ms1])
	check(ms1 < ms0 * 1.5 + 2.0, "no frame-time creep after a long session")
	var pooled := _pooled_nodes()
	var n1 := Performance.get_monitor(Performance.OBJECT_NODE_COUNT) - pooled
	var mem1 := Performance.get_monitor(Performance.MEMORY_STATIC)
	note("5 min: heat %d, peak units %d, nodes %d -> %d busy -> %d after restart, static memory %.0f -> %.0f MB" % [heat_end, peak_units, n0, n_busy, n1, mem0 / 1e6, mem1 / 1e6])
	note("police pool after restart: %d cars, %d nodes (reused, not leaked)" % [_pooled_cars(), pooled])
	check(n1 < n0 + 600, "node count bounded (pooled police cars excluded)")
	check(_pooled_cars() <= 40, "police pool bounded (%d cars)" % _pooled_cars())
	check(mem1 < mem0 * 1.5 + 50e6, "memory bounded")


## Police sanity over a long chase: nobody falls through the world, sits
## inside a building, lingers off-road or stuck, and the minimap shows only
## units that really exist where they really are.
func test_2b_police_stay_sane() -> void:
	await _start(2)   # (level 20: the ×10 scale's second heat)
	var d: PursuitDirector = game.director
	var space: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collision_mask = Car.RAY_MASK
	var counts := {"fell": 0, "inside": 0, "offroad": 0, "stuck": 0, "hidden": 0, "marker": 0, "samples": 0, "ghost": 0, "wet": 0}
	var stuck_t := {}
	var off_t := {}
	var box := PhysicsShapeQueryParameters3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(0.6, 0.6, 0.6)
	box.shape = bs
	box.collision_mask = 1
	for i in 60 * 90:
		await get_tree().physics_frame
		if game.state == game.State.BUSTED:
			await _start(5)
		if i % 30 != 0:
			continue
		var pp: Vector3 = game.player.global_position
		for u: PoliceUnit in d.units:
			if not u.car:
				# Virtual units: their marker should be on a road, and never
				# right by the player (a dot with no car you can see).
				var nv: Dictionary = game.net.nearest(u.pos, Vector3.ZERO, 30.0)
				if nv.is_empty():
					counts["marker"] += 1
				if u.alive() and u.pos.distance_to(pp) < 110.0:
					counts["ghost"] += 1
					note("ghost unit %d %s %.0f m from the player" % [u.id, u.state, u.pos.distance_to(pp)])
				continue
			if u.car.water_t > 3.0:
				counts["wet"] += 1
			var c: Car = u.car
			counts["samples"] += 1
			if not c.visible or c.freeze or c.global_position.y < -100.0:
				counts["hidden"] += 1
				note("unit %d (%s) has a pooled car but is in the chase" % [u.id, u.state])
				continue
			var p := c.global_position
			q.from = p + Vector3.UP * 1.0
			q.to = p + Vector3.DOWN * 30.0
			q.exclude = [c.get_rid()]
			if space.intersect_ray(q).is_empty():
				counts["fell"] += 1
				note("unit %d %s at %s: no ground under it (v %s, ground_y %.1f, tier %d, hp %.2f)" % [u.id, u.state, p.snapped(Vector3.ONE), c.linear_velocity.snapped(Vector3.ONE), game.layout.ground_y(p.x, p.z), u.tier, c.health])
			box.transform = Transform3D(Basis(), p + Vector3.UP * 0.9)
			box.exclude = [c.get_rid()]
			var ins := space.intersect_shape(box, 1)
			off_t["in%d" % u.id] = off_t.get("in%d" % u.id, 0.0) + 0.5 if not ins.is_empty() else 0.0
			if off_t["in%d" % u.id] == 2.0:
				counts["inside"] += 1
				var col: Object = ins[0]["collider"]
				note("unit %d %s at %s: inside %s (%s)" % [u.id, u.state, p.snapped(Vector3.ONE), col.name if col is Node else col, (col as Node).get_parent().name if col is Node and (col as Node).get_parent() else ""])
			if u.state == "wrecked" or u.state == "roadblock" or u.state == "ambush_wait":
				continue  # (parked on purpose: a roadblock, an interceptor waiting)
			var nr: Dictionary = game.net.nearest(p, Vector3.ZERO, 40.0)
			var off := (nr.is_empty() or float(nr["dist"]) > 18.0) and p.distance_to(pp) > 40.0
			off_t[u.id] = off_t.get(u.id, 0.0) + 0.5 if off else 0.0
			if off_t[u.id] == 5.0:
				counts["offroad"] += 1
				var dv0: AIDriver = u.driver
				note("unit %d %s off-road for 5 s at %s (v %.0f km/h, tier %d, path %d, direct %s, hp %.2f, dist player %.0f)" % [u.id, u.state, p.snapped(Vector3.ONE), c.speed * 3.6, u.tier,
					dv0.path.size() if dv0 else -1, str(dv0.direct_target != Vector3.INF) if dv0 else "-", c.health, p.distance_to(pp)])
			var slow := c.speed < 1.5 and p.distance_to(pp) > 15.0
			stuck_t[u.id] = stuck_t.get(u.id, 0.0) + 0.5 if slow else 0.0
			if stuck_t[u.id] == 8.0:
				counts["stuck"] += 1
				var dv: AIDriver = u.driver
				note("unit %d %s stuck 8 s at %s (hp %.2f, stuck %.1f) thr %.2f brk %.2f str %.2f path %d rem %d direct %s tspd %.1f cap %.1f whisk %s dmg %s" % [u.id, u.state, p.snapped(Vector3.ONE), c.health, c.stuck_time,
					c.throttle, c.brake, c.steer, dv.path.size(), dv.remaining(), dv.direct_target != Vector3.INF, dv.target_speed, dv.speed_cap, dv._whisk, c.dmg])
	note("police sanity: %s" % counts)
	check(counts["fell"] == 0, "no police car falls through the world")
	check(counts["inside"] == 0, "no police car inside a building")
	check(counts["hidden"] == 0, "every unit in the chase has a live car")
	check(counts["stuck"] <= 2, "police don't sit stuck")
	check(counts["offroad"] <= 2, "police don't wander off-road")
	check(counts["marker"] == 0, "minimap markers are on roads")
	check(counts["ghost"] <= 3, "no invisible police near the player (map dot without a car)")
	check(counts["wet"] == 0, "no police car drives about under the water")


## Water: a car that goes into the river / sea doesn't drive about on the
## bottom – it stalls, splashes and the player is fished back onto a road.
## Ramming: driving into a police car shoves it, keeps our speed, scores.
func test_2d_water_and_ramming() -> void:
	await _start(3, false)
	var pl: Car = game.player
	var wp := Vector3.INF
	for w in game.layout.water:
		var r: Rect2 = w
		var c := r.get_center()
		if r.size.x > 40.0 and r.size.y > 40.0 and game.layout.is_water(Vector3(c.x, 0, c.y)):
			wp = Vector3(c.x, 1.0, c.y)
			break
	check(wp != Vector3.INF, "found open water")
	var splashed := [false]
	pl.splashed.connect(func(_a, _s): splashed[0] = true)
	pl.place(Transform3D(Basis(), wp), Vector3(0, 0, -15))
	var was_wet := false
	var back := false
	for i in 60 * 5:
		await get_tree().physics_frame
		was_wet = was_wet or pl.in_water
		if was_wet and not pl.in_water and pl.global_position.y > Car.WATER_Y + 0.5:
			back = true
			break
	await _frames(30)
	var nr: Dictionary = game.net.nearest(pl.global_position, Vector3.ZERO, 20.0)
	note("water: splashed %s, wet %s, back %s at %s" % [splashed[0], was_wet, back, pl.global_position.snapped(Vector3.ONE)])
	check(splashed[0] and was_wet, "driving into the water splashes")
	check(back and not nr.is_empty() and not pl.in_water, "the player is put back on a dry road")
	# Ramming.
	await _start(3, false)
	pl = game.player
	var cop: Car = null
	for i in 60 * 25:
		await get_tree().physics_frame
		for u in game.director.units:
			if u.car and u.alive():
				cop = u.car
				break
		if cop:
			break
	check(cop != null, "a police car to ram")
	if cop == null:
		return
	var labels: Array = []
	game.score.event.connect(func(l, _p, _c): labels.append(l))
	var xf: Transform3D = pl.global_transform
	var fwd := -xf.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var cp := xf.origin + fwd * 16.0
	cop.place(Transform3D(Basis.looking_at(fwd.cross(Vector3.UP), Vector3.UP), cp + Vector3.UP * 0.3))
	pl.place(Transform3D(Basis.looking_at(fwd, Vector3.UP), xf.origin + Vector3.UP * 0.3), fwd * 26.0)
	var hit := false
	var cop_v := 0.0
	var pl_v := 0.0
	for i in 60 * 2:
		pl.throttle = 1.0
		await get_tree().physics_frame
		if not hit and pl.global_position.distance_to(cop.global_position) < 4.5:
			hit = true
		if hit and i % 6 == 0:
			cop_v = maxf(cop_v, cop.linear_velocity.length())
		if labels.has("SLAM") or labels.has("BIG SLAM"):
			await _frames(10)
			cop_v = maxf(cop_v, cop.linear_velocity.length())
			pl_v = pl.linear_velocity.length()
			break
	note("ram: labels %s, cop thrown at %.1f m/s, player kept %.1f m/s, cop panels %s" % [labels, cop_v, pl_v, cop.parts_lost()])
	check(labels.has("SLAM") or labels.has("BIG SLAM"), "ramming a police car scores a SLAM")
	check(cop_v > 9.0, "the rammed car is thrown")
	check(pl_v > 9.0, "the rammer keeps going")


## Every car you hit is a real car (2026-12-07: "some cars are like rocks,
## some I drive straight through"). Civilians, the city's GPU traffic and
## parked cars, rammed at 20 m/s from behind: the rammer neither stops dead
## (a wall) nor passes through, and the car hit is shoved.
func test_2f_every_car_is_solid() -> void:
	game.args["nopolice"] = "1"
	await _start(1, false)
	game.args.erase("nopolice")
	await _frames(60 * 2)
	var pl: Car = game.player
	var results := {}
	# 1. A civilian (kinematic while it drives).
	var tried := []
	for attempt in 3:
		var civ := _civ_to_ram(tried)
		if civ.is_empty():
			break
		tried.append(civ["car"])
		# Start on its own lane 16 m behind it (the road it came along).
		var path: PackedVector3Array = civ["path"]
		var back := CivilianTraffic._at(path, float(civ["i"]) - 16.0 / RoadNet.STEP)
		var tc: Car = civ["car"]
		results["civilian"] = await _ram_xf(pl, func(): return tc.global_transform, back)
		if results["civilian"]["hit"]:
			break
		note("civilian ram %d never reached it (start blocked): trying another" % attempt)
	# 2. City GPU traffic (TrafficBodies box, swapped by Wrecks).
	var tr: Traffic = game.world.traffic
	if tr:
		var best := -1
		var bd := INF
		for id in tr.car_count():
			if tr.knocked.has(id) or tr.is_dormant(id):
				continue
			var d := tr.car_position(id).distance_to(pl.global_position)
			var sx := tr.car_s(id, tr.now)
			var straight := tr.lane_dir(tr.c_lane[id], sx).dot(tr.lane_dir(tr.c_lane[id], maxf(sx - 16.0, 0.0))) > 0.98 and sx > 16.0
			if d < bd and d > 30.0 and straight:
				bd = d
				best = id
		if best >= 0:
			var xf := TrafficBodies.traffic_xf(tr, best)
			pl.place(Transform3D(Basis.looking_at(-xf.basis.z, Vector3.UP), xf.origin - (-xf.basis.z) * 40.0 + Vector3.UP * 0.4), Vector3.ZERO)
			await _frames(30)
			var n0: int = game.wrecks.stats["traffic"]
			var s0 := tr.car_s(best, tr.now)
			results["traffic"] = await _ram_xf(pl, func(): return TrafficBodies.traffic_xf(tr, best), tr.lane_point(tr.c_lane[best], maxf(s0 - 16.0, 0.0)))
			results["traffic"]["swapped"] = game.wrecks.stats["traffic"] > n0
	# 3. A parked car (was a box in the street's static body).
	var w: CityWorld = game.world
	var c0 := Vector2i(floori(pl.global_position.x / CityWorld.CHUNK), floori(pl.global_position.z / CityWorld.CHUNK))
	var pc: Array = []
	for dx in [-1, 0, 1]:
		for dz in [-1, 0, 1]:
			var key := c0 + Vector2i(dx, dz)
			if not pc.is_empty() or not w._loaded.has(key):
				continue
			for cand: Array in w.parked_cars(key):
				# Level ground 16 m behind it and at it (not across a kerb
				# step or under a deck).
				var cx: Transform3D = cand[0]
				var b := cx.origin - (-cx.basis.z) * 16.0
				if _ground_y(b) - cx.origin.y < 0.3 and absf(_ground_y(b) - cx.origin.y) < 0.3 and absf(_ground_y(cx.origin + (-cx.basis.z) * -6.0) - cx.origin.y) < 0.3:
					pc = cand
					break
	if not pc.is_empty():
		var pxf: Transform3D = pc[0]
		var n1: int = game.wrecks.stats["parked"]
		results["parked"] = await _ram_xf(pl, func(): return pxf, pxf.origin - (-pxf.basis.z) * 16.0)
		results["parked"]["swapped"] = game.wrecks.stats["parked"] > n1
	for k in results:
		var r: Dictionary = results[k]
		note("%s: before %.1f m/s, after %.1f m/s, it moved %.1f m, passed through %s%s" % [k, r["v0"], r["v1"], r["moved"], r["through"],
			(", swapped %s" % r["swapped"]) if r.has("swapped") else ""])
		check(r["hit"], "%s: the ram reached it" % k)
		check(not r["through"], "%s: not driven through" % k)
		check(r["v1"] > r["v0"] * 0.2, "%s: not a wall (kept %.1f of %.1f m/s)" % [k, r["v1"], r["v0"]])
		check(r["moved"] > 1.0, "%s: the car hit is shoved (%.1f m)" % [k, r["moved"]])
		if r.has("swapped"):
			check(r["swapped"], "%s: swapped for a real car before contact" % k)
	check(results.size() >= 2, "found cars to ram (%s)" % [results.keys()])


## A civilian with a straight run behind it and nobody queued in it.
func _civ_to_ram(tried: Array) -> Dictionary:
	var civ: Dictionary = {}
	for c in game.civilians.cars:
		if c["car"] in tried or not c["active"] or c["wrecked"] or float((c["car"] as Car).spec["mass"]) > 2600.0 or float(c["i"]) < 8.0:
			continue
		# A straight run behind it with nobody queued in it.
		var cp: PackedVector3Array = c["path"]
		var ci := float(c["i"])
		var d0 := CivilianTraffic._at(cp, ci) - CivilianTraffic._at(cp, ci - 2.0)
		var d1 := CivilianTraffic._at(cp, ci - 4.0) - CivilianTraffic._at(cp, ci - 6.0)
		if d0.normalized().dot(d1.normalized()) < 0.98:
			continue
		var bp := CivilianTraffic._at(cp, ci - 16.0 / RoadNet.STEP)
		var clear := true
		for o in game.civilians.active_cars():
			if o != c["car"] and (o as Car).global_position.distance_to(bp) < 14.0:
				clear = false
		if clear:
			civ = c
			break
	return civ


## Rollover (2026-12-08): a heavy car T-boning the player's side at speed
## rolls it over; it then rights itself where it lies (no lane teleport).
func test_2h_side_hit_rolls_and_rights() -> void:
	game.args["nopolice"] = "1"
	await _start(1, false)
	game.args.erase("nopolice")
	await _frames(60)
	var pl: Car = game.player
	var at := pl.global_position
	var road := -pl.global_basis.z
	road.y = 0.0
	road = road.normalized()
	# Player stopped across the road; a heavy unit comes down the road into its side.
	var across := Vector3(-road.z, 0.0, road.x)
	pl.place(Transform3D(Basis.looking_at(across, Vector3.UP), Vector3(at.x, _ground_y(at) + 0.4, at.z)), Vector3.ZERO)
	await _frames(20)
	var spec := CarCatalog.police_spec("heavy")
	var r := Car.new()
	r.name = "RollRammer"
	r.setup(spec, "civilian")
	game.add_child(r)
	var start := at - road * 18.0
	r.place(Transform3D(Basis.looking_at(road, Vector3.UP), Vector3(start.x, _ground_y(start) + 0.3, start.z)), road * 24.0)
	var min_up := 1.0
	var rolled_at := Vector3.INF
	var self_righted := false
	var jump := 0.0
	var last := pl.global_position
	for i in 60 * 4:
		await get_tree().physics_frame
		self_righted = self_righted or pl.righting_t > 0.0
		jump = maxf(jump, pl.global_position.distance_to(last))
		last = pl.global_position
		if r.global_position.distance_to(pl.global_position) > 3.0 and i < 30:
			r.linear_velocity = road * 24.0   # (keep coming until contact)
		min_up = minf(min_up, pl.global_basis.y.y)
		if pl.rolls > 0 and rolled_at == Vector3.INF:
			rolled_at = pl.global_position
	note("rolls %d, lowest up.y %.2f" % [pl.rolls, min_up])
	check(pl.rolls > 0, "a hard side hit from a heavy car starts a roll")
	check(min_up < 0.65, "it tipped hard – onto two wheels or right over (up.y %.2f)" % min_up)
	var upright_t := -1.0
	for i in 60 * 8:
		await get_tree().physics_frame
		self_righted = self_righted or pl.righting_t > 0.0
		jump = maxf(jump, pl.global_position.distance_to(last))
		last = pl.global_position
		if pl.global_basis.y.y > 0.9 and pl.linear_velocity.length() < 2.0 and pl.righting_t <= 0.0:
			upright_t = i / 60.0
			break
	note("upright again after %.1f s, %.1f m from where it rolled" % [upright_t, pl.global_position.distance_to(rolled_at) if rolled_at != Vector3.INF else -1.0])
	check(upright_t >= 0.0, "it rights itself")
	check(self_righted or min_up > 0.3, "it turned itself upright (or landed on its wheels)")
	check(jump < 3.0, "righted where it lay, never teleported (largest jump in a frame %.1f m)" % jump)
	r.queue_free()


func _ground_y(p: Vector3) -> float:
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 4.0, p + Vector3.DOWN * 6.0, Car.RAY_MASK)
	var h: Dictionary = (game as Node3D).get_world_3d().direct_space_state.intersect_ray(q)
	return (h["position"] as Vector3).y if h else -1000.0


## Drive at 26 m/s from `start` into whatever stands at xf_fn().
## The thing hit is tracked as the nearest car to the aim point after contact.
func _ram_xf(pl: Car, xf_fn: Callable, start: Vector3) -> Dictionary:
	var xf: Transform3D = xf_fn.call()
	var fwd := xf.origin - start
	fwd.y = 0.0
	fwd = fwd.normalized()
	start.y += 0.4
	pl.place(Transform3D(Basis.looking_at(fwd, Vector3.UP), start), fwd * 26.0)
	var r := {"v0": 20.0, "v1": 0.0, "moved": 0.0, "through": false, "hit": false}
	var aim := xf.origin
	var hit_t := -1
	for i in 60 * 6:
		pl.throttle = 1.0 if hit_t < 0 else 0.0
		pl.steer = 0.0
		await get_tree().physics_frame
		var cur: Transform3D = xf_fn.call()
		var along := (pl.global_position - cur.origin).dot(fwd)
		if hit_t < 0:
			aim = cur.origin
			r["v0"] = pl.linear_velocity.length()
			if pl.get_colliding_bodies().any(func(b): return b is Car or b is AnimatableBody3D or b is StaticBody3D and pl.global_position.distance_to(cur.origin) < 6.0) \
					or pl.global_position.distance_to(cur.origin) < 3.2:
				hit_t = i
				r["hit"] = true
		elif i == hit_t + 12:
			r["v1"] = pl.linear_velocity.length()
		# Through: the rammer ended up well past where the car it hit stood
		# while that car stayed put (the car hit is locked at contact).
		if hit_t >= 0 and not r.has("target"):
			r["target"] = _nearest_car(aim, pl)
		if hit_t >= 0 and along > 3.0 and is_instance_valid(r["target"]) and r["target"] != pl \
				and (r["target"] as Car).global_position.distance_to(aim) < 1.0:
			r["through"] = true
		if hit_t >= 0 and i > hit_t + 60:
			break
	var hitc: Car = r.get("target") if r.has("target") and is_instance_valid(r["target"]) else _nearest_car(aim, pl)
	r["moved"] = hitc.global_position.distance_to(aim) if hitc and hitc != pl else 0.0
	r.erase("target")
	return r


func _nearest_car(p: Vector3, skip: Car = null) -> Car:
	var best: Car = null
	var bd := 8.0
	var all: Array = game.civilians.active_cars() + game.wrecks.cars()
	for c in all:
		var cc := c as Car
		if cc == skip or not is_instance_valid(cc):
			continue
		var d := cc.global_position.distance_to(p)
		if d < bd:
			bd = d
			best = cc
	if best == null:
		return game.player if skip == null else skip
	return best


## Repair stations: always 3-6 live, spread out, far from the player when
## they appear; driving through one fixes the car and another appears.
## Mines from the Workshop dropper wreck police cars.
func test_2c_repairs_and_battle_kit() -> void:
	await _start(3)
	var rp: RepairPickups = game.repairs
	var lo := 99
	var hi := 0
	var min_gap := INF
	for i in 60 * 40:
		await get_tree().physics_frame
		if i % 60 == 0:
			var n := rp.live.size()
			lo = mini(lo, n)
			hi = maxi(hi, n)
			var ps := rp.positions()
			for a in ps.size():
				for b in range(a + 1, ps.size()):
					min_gap = minf(min_gap, (ps[a] as Vector3).distance_to(ps[b]))
	note("repairs live %d..%d over 40 s, closest pair %.0f m" % [lo, hi, min_gap])
	check(lo >= RepairPickups.MIN_LIVE and hi <= RepairPickups.MAX_LIVE, "between 3 and 6 repair stations at all times")
	check(min_gap > 100.0, "spread across the map")
	# Batter the car, then drive into the nearest station.
	var p: Car = game.player
	p.health = 0.3
	p.dmg["front"] = 0.8
	p._wear_part("bumper_f", 2.0, p.global_position, Vector3.FORWARD)
	p._wear_part("door_l", 2.0, p.global_position, Vector3.LEFT)
	check(p.parts["bumper_f"] <= 0.0 and p.parts["door_l"] <= 0.0, "panels knocked off")
	var target := rp.nearest(p.global_position)
	var before := rp.collected_count
	game.bot = null
	p.place(Transform3D(Basis(), target + Vector3.UP * 0.5))
	await _frames(10)
	check(rp.collected_count == before + 1, "drove through a repair station")
	check(p.health == 1.0 and p.parts_lost() == 0 and p.dmg["front"] == 0.0, "the car is good as new")
	check(rp.live.size() >= RepairPickups.MIN_LIVE, "a replacement appears (%d live)" % rp.live.size())
	var far := true
	for q in rp.positions():
		if (q as Vector3).distance_to(target) < 30.0:
			far = false
	check(far, "the used one is gone")
	# Battle kit: a mine under a police car wrecks it.
	var cop: Car = null
	for i in 60 * 20:
		await get_tree().physics_frame
		for u in game.director.units:
			if u.car and u.alive():
				cop = u.car
				break
		if cop:
			break
	check(cop != null, "a police car to test on")
	if cop:
		var w0: int = game.director.stats["wrecked"]
		game.kit._explode(cop.global_position, cop)
		await _frames(5)
		note("mine: police health %.2f, wrecked %d -> %d" % [cop.health, w0, game.director.stats["wrecked"]])
		check(game.director.stats["wrecked"] > w0, "a mine wrecks the police car")
	game.args.erase("bot")


## Getaway gates: one appears a few seconds in, 320–650 m away on a road,
## with a clock; making it raises the streak and its score multiplier,
## every fourth shakes the heat down a level, and running out of time
## loses the streak (the chase goes on, a new gate comes).
func test_2j_getaway_gates() -> void:
	game.args["seed"] = "5"
	await _start(3, true)
	var g: Getaway = game.getaway
	var p: Car = game.player
	check(g.active and not g.has_target(), "getaway running, first gate after the intro")
	await _frames(int(60 * (Getaway.FIRST_AFTER + 1.0)))
	check(g.has_target(), "a gate appears")
	if not g.has_target():
		game.args.erase("seed")
		return
	var d := Vector2(g.target.x - p.global_position.x, g.target.z - p.global_position.z).length()
	note("first gate %.0f m away, %.0f s on the clock" % [d, g.limit])
	check(d > Getaway.DIST.x - 60.0 and d < Getaway.DIST.y + 60.0, "gate at a sensible distance (%.0f m)" % d)
	check(g.limit > 15.0 and g.limit < 60.0, "clock fits the distance (%.0f s)" % g.limit)
	# Award scaling: x1 before any gate.
	var s0: float = game.score.score
	game.score.chain = 1.0
	game.score.award("TEST", 1000.0, false)
	check(absf(game.score.score - s0 - 1000.0) < 1.0, "no multiplier before a gate")
	var heat0: int = game.director.heat
	for i in 4:
		game.bot = null
		if i == 3:
			heat0 = game.director.heat   # (the heat climbs on its own meanwhile)
		p.place(Transform3D(Basis(), g.target + Vector3.UP * 0.6))
		await _frames(6)
		check(g.streak == i + 1, "gate %d made (streak %d)" % [i + 1, g.streak])
		await _frames(int(60 * (Getaway.NEXT_AFTER + 1.0)))
		check(g.has_target(), "the next gate appears")
		if not g.has_target():
			break
	note("multiplier %.2f, heat %d -> %d, drops %d" % [g.multiplier(), heat0, game.director.heat, g.heat_drops])
	check(absf(g.multiplier() - 2.0) < 0.01, "four gates: x2.0")
	check(g.heat_drops == 1, "the fourth gate shakes the heat")
	check(game.director.heat < heat0 or heat0 == 1, "heat went down (%d -> %d)" % [heat0, game.director.heat])
	s0 = game.score.score
	game.score.chain = 1.0
	game.score.award("TEST", 1000.0, false)
	check(absf(game.score.score - s0 - 2000.0) < 1.5, "skill points doubled at x2.0 (%.0f)" % (game.score.score - s0))
	check(game.score.checkpoints == 4 and game.score.best_streak == 4, "score keeps the count for the results")
	# Let the clock run out.
	g.time_left = 0.05
	await _frames(10)
	check(g.streak == 0 and g.misses == 1 and not g.has_target(), "missed: streak lost")
	check(absf(g.multiplier() - 1.0) < 0.01, "multiplier back to x1")
	await _frames(int(60 * (Getaway.AFTER_MISS + 1.0)))
	check(g.has_target(), "a new gate after a miss")
	game.args.erase("seed")
	game.args.erase("bot")


## Battle arena (Sky Arena): the arena is built where it should be, every
## start slot is on the disc, ten cars fight, cars that go over get knocked
## out (with credit), and leaving puts the city back (police, civilians, no
## rivals).
func test_9c_battle_arenas() -> void:
	var space: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collision_mask = Car.RAY_MASK
	for m in ["sky"]:
		game.mode = m
		await _start(1, true)
		var ar: Arena = game.arena
		check(ar != null and ar.running, "%s: arena running" % m)
		if ar == null:
			continue
		check(ar.cars.size() == Arena.N_CARS, "%s: %d cars" % [m, ar.cars.size()])
		check(game.director.alive_count() == 0 and game.civilians.active_cars().is_empty(), "%s: no police or traffic" % m)
		check(ar.decks.size() == 1 and ar.floor_y > game.layout.ground_y(ar.centre.x, ar.centre.z) + 50.0, "sky: disc floats over the city")
		for xf: Transform3D in ar.slots():
			check(ar.on_surface(xf.origin, 1.5), "%s: start slot %s on the deck" % [m, xf.origin.snapped(Vector3.ONE)])
		# Countdown: everyone stays put.
		var starts: Array = ar.cars.map(func(c): return (c as Car).global_position)
		await _frames(150)
		var moved := 0.0
		for i in ar.cars.size():
			var mv := (ar.cars[i] as Car).global_position.distance_to(starts[i])
			if mv > 1.0:
				note("%s: %s moved %.1f m from %s" % [m, (ar.cars[i] as Car).name, mv, (starts[i] as Vector3).snapped(Vector3.ONE)])
			moved = maxf(moved, mv)
		check(moved < 1.0, "%s: cars held during the countdown (moved %.1f m)" % [m, moved])
		# The fight.
		var frames := 0
		# (The others fight on after the player is out: keep watching them.)
		while frames < 60 * 70 and ar.alive.size() > 3:
			await _frames(30)
			frames += 30
			for c: Car in ar.alive:
				if is_instance_valid(c) and c.global_position.y < ar.floor_y - Arena.KO_DROP - 3.0:
					check(false, "%s: %s fell without being knocked out" % [m, c.name])
		# (Knockouts credited to whoever pushed: fallen cars are freed, so
		# count the credits, not the cars.)
		var credited := 0
		for v in ar.kos.values():
			credited += int(v)
		note("%s: %d out in %.0f s (%d with a pusher), player %s" % [m, ar.out_order.size(), ar.time, credited,
			"out" if game.state == game.State.BUSTED else "in"])
		check(ar.out_order.size() >= 3, "%s: cars get knocked off (%d)" % [m, ar.out_order.size()])
		if game.state == game.State.BUSTED:
			check(game.last_result.has("battle") and int(game.last_result["place"]) >= 2, "%s: result has a place" % m)
		game.quit_to_menu()
		await _frames(5)
		check(game.arena == null and game.mode == "chase", "%s: back to the chase" % m)
		var left := game.get_children().filter(func(n): return str(n.name).begins_with("Rival_") and not n.is_queued_for_deletion())
		check(left.is_empty(), "%s: rivals cleaned up (%d left)" % [m, left.size()])
	# And the next chase is a normal one.
	await _start(1, true)
	await _frames(240)
	check(game.civilians.active_cars().size() > 0, "civilians back after a battle")
	check(game.director.active, "police back after a battle")


## Battle hazards and power-ups: the Sky disc's edge is warned and then
## falls (collision, KO line and look shrink with it), crates appear and work
## (SLAM doubles the next hit and is used up, SHIELD softens hits), and a
## rematch puts the arena back as built.
func test_9f_battle_hazards() -> void:
	game.args["seed"] = "9"
	game.mode = "sky"
	await _start(1, true)
	var ar: Arena = game.arena
	check(ar != null and ar.sky_r == Arena.SKY_R, "sky: full size at the start")
	await _frames(int(60 * (Arena.COUNTDOWN + 0.2)))
	ar.time = Arena.COLLAPSE_AT[0] - Arena.WARN_T - 0.1
	await _frames(12)
	check(ar.doom_r() == Arena.COLLAPSE_R[0], "sky: the falling band is warned (%.1f)" % ar.doom_r())
	ar.time = Arena.COLLAPSE_AT[0] - 0.05
	await _frames(12)
	note("sky: radius %.1f, cars left %d" % [ar.sky_r, ar.alive.size()])
	check(ar.sky_r == Arena.COLLAPSE_R[0] and ar.sudden_death, "sky: the edge fell, sudden death")
	var out_pt := ar.centre + Vector3(Arena.COLLAPSE_R[0] + 2.0, 0.0, 0.0)
	check(not ar.on_surface(out_pt), "sky: the fallen band is no floor any more")
	var sp: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(out_pt + Vector3.UP * 3.0, out_pt - Vector3.UP * 6.0, Car.RAY_MASK)
	check(sp.intersect_ray(q).is_empty(), "sky: no collision left where it fell")
	# Crates.
	var pu: ArenaPowerups = ar.powerups
	var waited := 0
	var spawned0 := pu.spawned
	while pu.live.is_empty() and pu.spawned == spawned0 and waited < 60 * 25:
		await _frames(30)
		waited += 30
	check(not pu.live.is_empty() or pu.spawned > spawned0, "crates appear")
	if not pu.live.is_empty():
		var cr: Dictionary = pu.live[0]
		var kind := str(cr["kind"])
		game.player.place(Transform3D(Basis(), (cr["pos"] as Vector3) + Vector3.UP * 0.6))
		await _frames(6)
		check(pu.left(game.player, kind) > 0.0, "player picked up a %s crate" % kind)
	var rival: Car = null
	for c in ar.alive:
		if c != game.player:
			rival = c
			break
	if rival:
		pu._give(game.player, "slam")
		check(absf(ar.shove_mult(game.player, rival) - ArenaPowerups.SLAM_MULT * Arena.SUDDEN_PUSH) < 0.01, "SLAM: the next hit is ×2.2 (on top of sudden death)")
		check(pu.left(game.player, "slam") == 0.0, "SLAM is used up")
		pu._give(rival, "shield")
		check(ar.shove_mult(game.player, rival) < 0.5, "SHIELD softens the hit")
	game.quit_to_menu()
	await _frames(5)
	game.mode = "sky"
	await _start(1, true)
	ar = game.arena
	check(ar.sky_r == Arena.SKY_R and ar.on_surface(out_pt) and not ar.sudden_death, "sky: rematch restores the disc")
	check(ar.powerups.live.is_empty(), "no crates left over")
	game.quit_to_menu()
	await _frames(5)
	game.args.erase("seed")
	game.args.erase("bot")


## Sky Tournament: 24 drivers dealt; the race course is the same for the
## same seed; every grid slot is on the deck; cars are held until GO; a
## fall puts the car back at its checkpoint; the survival arenas start
## every car on its own solid floor (no stacking) and nothing moves before
## GO; the field gets cut down; leaving puts the sky and the city back.
func test_9g_sky_tournament() -> void:
	game.args["seed"] = "11"
	game.args["quick"] = "1"
	game.mode = "tournament"
	await _start(1, true)
	var t: Tournament = game.tourney
	check(t != null, "tournament started")
	if t == null:
		return
	check(t.racers.size() == TourneyRoster.SIZE, "24 drivers (%d)" % t.racers.size())
	var names := {}
	for rc: Tournament.Racer in t.racers:
		names[rc.label().to_lower()] = true
	check(names.size() == TourneyRoster.SIZE, "every name is different")
	check(game.director.alive_count() == 0 and game.civilians.active_cars().is_empty(), "no police or traffic")
	# Same seed, same course.
	var a := TourneyRace.new().build(1234)
	var b := TourneyRace.new().build(1234)
	check(a.segs.map(func(sg): return sg.kind) == b.segs.map(func(sg): return sg.kind) and absf(a.total - b.total) < 0.01,
		"same seed, same course (%s)" % str(a.segs.map(func(sg): return sg.kind)))
	a.free()
	b.free()
	# Tyre Run (kind "strike"): one tyre a lane, spread down the deck, so there's always
	# a lane whose ball is well out of the way (and the same balls per seed).
	var sz: TourneyRace.StrikeSeg = null
	var sz_course: TourneyRace = null
	for sd in range(1, 80):
		var cr := TourneyRace.new().build(sd)
		for sg in cr.segs:
			if sg.kind == "strike":
				sz = sg
		if sz:
			sz_course = cr
			break
		cr.free()
	check(sz != null, "some seed draws Tyre Run")
	if sz:
		var worst := INF
		for k in 60:
			var tt := k * 0.37
			var zs: Array = sz.balls.map(func(bl): return sz.ball_at(bl, tt).x)
			zs.sort()
			var gap := 0.0
			for i in range(1, zs.size()):
				gap = maxf(gap, float(zs[i]) - float(zs[i - 1]))
			worst = minf(worst, gap)
		check(sz.balls.size() == 4 and worst > 10.0, "Tyre Run tyres stay spread out (smallest widest gap %.1f m)" % worst)
		sz_course.free()
	var race := t.venue as TourneyRace
	check(race != null, "round 1 is the race")
	var space: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	for rc: Tournament.Racer in t.racers:
		var p := rc.car.global_position
		var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP, p - Vector3.UP * 3.0, Car.RAY_MASK)
		check(not space.intersect_ray(q).is_empty(), "%s starts on the deck" % rc.label())
	var starts: Array = t.racers.map(func(rc): return rc.car.global_position)
	while t.phase != Tournament.Phase.RUNNING:
		await _frames(10)
	var moved := 0.0
	for i in t.racers.size():
		moved = maxf(moved, (t.racers[i] as Tournament.Racer).car.global_position.distance_to(starts[i]))
	check(moved < 1.5, "cars held until GO (moved %.1f m)" % moved)
	await _frames(60 * 12)
	var best := 0.0
	for rc: Tournament.Racer in t.racers:
		best = maxf(best, rc.best_s)
	check(best > 60.0, "the field gets going (leader %.0f m)" % best)
	# A fall: back at the checkpoint, on the deck.
	var me := t.me
	var cp := me.cp
	me.car.place(Transform3D(Basis(), me.car.global_position + Vector3.DOWN * 40.0))
	await _frames(4)
	var mp := me.car.global_position
	var q2 := PhysicsRayQueryParameters3D.create(mp + Vector3.UP, mp - Vector3.UP * 3.0, Car.RAY_MASK)
	check(me.falls >= 1 and not space.intersect_ray(q2).is_empty(), "a fall respawns on the deck (checkpoint %d)" % cp)
	game.quit_to_menu()
	await _frames(5)
	check(game.tourney == null and game.mode == "chase", "back to the chase")
	var left := 0
	for n in game.get_children():
		if str(n.name).begins_with("Racer") and not n.is_queued_for_deletion():
			left += 1
	check(left == 0, "rivals cleaned up (%d left)" % left)
	# The survival rounds: own floor each, still until GO, the field cut.
	for r in [1, 2]:
		game.args["round"] = str(r)
		game.mode = "tournament"
		await _start(1, true)
		t = game.tourney
		var sv := t.venue as TourneySurvival
		check(sv != null and t.entrants().size() == (16 if r == 1 else 8), "round %d: %s with %d cars" % [r + 1, sv.title if sv else "?", t.entrants().size()])
		var ps: Array = t.entrants().map(func(rc): return rc.car.global_position)
		var close := INF
		for i in ps.size():
			for j in range(i + 1, ps.size()):
				close = minf(close, (ps[i] as Vector3).distance_to(ps[j]))
		check(close > 4.0, "round %d: no two cars stacked (closest %.1f m)" % [r + 1, close])
		await _frames(60)
		check(sv.t == 0.0, "round %d: the arena waits for GO" % [r + 1])
		while t.phase != Tournament.Phase.RUNNING:
			await _frames(10)
		await _frames(60 * 8)
		note("round %d %s: %d left after 8 s" % [r + 1, sv.title, t.live().size()])
		check(t.live().size() > t.keep(), "round %d: not over in 8 s (%d left)" % [r + 1, t.live().size()])
		game.quit_to_menu()
		await _frames(5)
	game.args.erase("round")
	game.args.erase("quick")
	game.args.erase("seed")
	game.args.erase("bot")


## Harbour Point: the Harbour Wheel's pier is reached from the esplanade
## along its walkway (nothing on the way stops a car), and Westbank's coast
## has sea walls (its quay and shore edges were once left bare).
func test_9e_skyport_and_westbank() -> void:
	await _start(1, false)
	game.director.active = false
	var net: RoadNet = game.net
	check(net._sky_base > 0 and net._sky_base < net.lanes.size(), "Skyport Island's lanes are in the road graph")
	# Joined both ways: some city lane turns onto the island, some island
	# lane carries on into the city (police can follow you over the bridge).
	var into := false
	var out := false
	for li in net._sky_base:
		for ch: Array in net.lane_next_choices[li]:
			if int(ch[1]) >= net._sky_base:
				into = true
	for li in range(net._sky_base, net.lanes.size()):
		for ch: Array in net.lane_next_choices[li]:
			if int(ch[1]) < net._sky_base:
				out = true
	check(into and out, "the island's lanes join the city's both ways (in %s, out %s)" % [into, out])
	# Solid road under the island's lanes.
	var space: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collision_mask = 1 | (1 << 3)
	var hits := 0
	var tried := 0
	for li in range(net._sky_base, net.lanes.size(), 7):
		var pts: PackedVector3Array = net.lanes[li]
		var p := pts[pts.size() / 2]
		q.from = p + Vector3.UP * 3.0
		q.to = p - Vector3.UP * 3.0
		tried += 1
		if not space.intersect_ray(q).is_empty():
			hits += 1
	note("skyport: %d lanes, ground under %d / %d sampled" % [net.lanes.size() - net._sky_base, hits, tried])
	check(tried > 0 and hits >= tried * 0.9, "the island's roads are solid")
	# Westbank: sea walls round its coast as well as the island's.
	var ml: CityLayout = game.layout.mainland
	check(ml != null and BuildingMesher.coast_edges(ml.coast, true).size() > ml.coast.size() / 2, "Westbank's coast has sea walls")
	game.director.active = true


## The title: every control is on screen (inside the safe area), a mode card
## picks what PLAY starts, and the attract camera frames the car off-centre.
func test_9d_title_screen() -> void:
	get_tree().paused = false
	game.args.erase("bot")
	game.state = game.State.BUSTED
	game.quit_to_menu()
	await _frames(5)
	check(game.menus.current == "title", "quit lands on the title")
	check(game.camera.frame_shift > 0.0, "attract camera frames the car to the side")
	for n in ["PLAY", "mode_chase", "mode_sky", "mode_tournament", "Garage", "Records", "How to play", "Settings", "CarPrev", "CarNext", "CarPlate"]:
		var b := game.menus.find_child(n, true, false) as Button
		var vp := game.get_viewport().get_visible_rect()
		check(b != null and b.is_visible_in_tree() and vp.encloses(b.get_global_rect()), "title: '%s' on screen" % n)
	# The car switcher steps through owned cars and swaps the attract car.
	var owned_before: Array = SaveData.data["owned"].duplicate()
	var car_before: String = game.car_id
	if not "brute" in SaveData.data["owned"]:
		SaveData.data["owned"].append("brute")
	check(_press("CarNext"), "next-car arrow")
	await _frames(3)
	check(game.car_id != car_before and game.car_id in SaveData.data["owned"], "the switcher picks another owned car (%s)" % game.car_id)
	check(str(game.player.spec.get("id", "")) == game.car_id, "and the car behind the menu is that car")
	check(_press("CarPrev"), "previous-car arrow")
	await _frames(3)
	check(game.car_id == car_before, "and back again")
	SaveData.data["owned"] = owned_before
	check(_press("mode_sky"), "Sky Arena card is tappable")
	await _frames(2)
	check(game.state == game.State.MENU, "a card only selects, it doesn't start")
	check(_press("PLAY"), "PLAY")
	await _frames(10)
	check(game.state == game.State.PLAYING and game.mode == "sky", "PLAY starts the selected mode (%s)" % game.mode)
	check(game.camera.frame_shift == 0.0, "the chase camera is centred again")
	game.quit_to_menu()
	await _frames(5)
	check(_press("mode_chase"), "Pursuit card")
	check(_press("PLAY"), "PLAY again")
	await _frames(10)
	check(game.state == game.State.PLAYING and game.mode == "chase" and game.director.active, "and back to a pursuit")
	game.state = game.State.BUSTED
	game.quit_to_menu()
	await _frames(3)


## Trees line every pavement; at speed they're knocked down, not walls: the
## car loses some speed but no health, and the tree is gone for good.
func test_8b_trees_are_knocked_down() -> void:
	await _start(1, false)
	game.director.active = false
	var space: PhysicsDirectSpaceState3D = game.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collision_mask = 1 | (1 << 7)   # buildings / structures + solid props
	var item: Array = []
	var from := Vector3.ZERO
	var dir := Vector3.FORWARD
	var g_q := PhysicsRayQueryParameters3D.new()
	g_q.collision_mask = Car.RAY_MASK
	for cell in game.props._grid.values():
		for it in cell:
			if not str(it[0]).begins_with("tree") or game.world.broken.has(it[3]) or (it[4] as CityWorld).broken.has(it[3]):
				continue
			var p: Vector3 = (it[1] as Transform3D).origin
			for back: Vector3 in [Vector3(0, 0, 1), Vector3(0, 0, -1), Vector3(1, 0, 0), Vector3(-1, 0, 0)]:
				# A clear 14 m run-up (no wall, shelter or planter between)...
				var start := p + back * 14.0
				q.from = start + Vector3.UP * 1.0
				q.to = p + Vector3.UP * 1.0
				if not space.intersect_ray(q).is_empty():
					continue
				# ...on level ground the whole way in (WorldState's city is
				# terraced on its hills: a run-up can cross a step down).
				var level := true
				var start_g := Vector3.INF
				for k in range(1, 8):
					var m := p + back * (14.0 * k / 7.0)
					g_q.from = m + Vector3.UP * 3.0
					g_q.to = m - Vector3.UP * 3.0
					var gm := space.intersect_ray(g_q)
					if gm.is_empty() or absf((gm["position"] as Vector3).y - p.y) > 0.6:
						level = false
						break
					start_g = gm["position"]
				if not level:
					continue
				var busy := false
				for c in game.civilians.active_cars():
					if (c as Car).global_position.distance_to(p + back * 7.0) < 12.0:
						busy = true
				if busy:
					continue
				item = it
				from = start_g + Vector3.UP * 0.5
				dir = -back
				break
			if not item.is_empty():
				break
		if not item.is_empty():
			break
	check(not item.is_empty(), "a street tree with a clear run-up")
	if item.is_empty():
		game.director.active = true
		return
	game.player.place(Transform3D(Basis.looking_at(dir, Vector3.UP), from), dir * 20.0)
	var h0: float = game.player.health
	await _frames(90)
	var kmh: float = game.player.speed * 3.6
	note("%s at %s: car %.0f km/h after, health %.2f -> %.2f" % [item[0], str((item[1] as Transform3D).origin.round()), kmh, h0, game.player.health])
	check(game.world.broken.has(item[3]) or (item[4] as CityWorld).broken.has(item[3]), "driving into a tree knocks it down")
	check((game.player.global_position - (item[1] as Transform3D).origin).dot(dir) > 2.0, "the car drives on past it")
	check(game.player.health >= h0 - 0.01, "no damage from a tree")
	game.director.active = true


## PursuitDirector keeps released police cars hidden in a pool (no allocation
## mid-chase); they stay through a restart by design. Count them separately.
func _pooled_cars() -> int:
	var n := 0
	for k in game.director.pool:
		n += (game.director.pool[k] as Array).size()
	return n


## Node count per subtree two levels under the game (growth diagnostics).
func _node_census() -> Dictionary:
	var out := {}
	for a in game.get_children():
		out[str(a.name)] = 1 + a.find_children("*", "", true, false).size()
		for b in a.get_children():
			out[str(a.name) + "/" + str(b.name).get_slice("@", 0)] = out.get(str(a.name) + "/" + str(b.name).get_slice("@", 0), 0) + 1 + b.find_children("*", "", true, false).size()
	return out


func _note_growth(before: Dictionary, after: Dictionary) -> void:
	var rows := []
	for k in after:
		var d: int = int(after[k]) - int(before.get(k, 0))
		if absi(d) >= 20:
			rows.append([d, k])
	rows.sort_custom(func(x, y): return absi(x[0]) > absi(y[0]))
	for r in rows.slice(0, 12):
		note("growth %+d  %s" % [r[0], r[1]])


func _world_nodes() -> int:
	var w := game.get_node_or_null("World")
	return 1 + w.find_children("*", "", true, false).size() if w else 0


func _pooled_nodes() -> int:
	var n := 0
	for k in game.director.pool:
		for car: Node in game.director.pool[k]:
			if is_instance_valid(car):
				n += 1 + car.find_children("*", "", true, false).size()
	return n


## Average wall-clock cost of the next n frames (headless, CPU only).
func _wall_ms_per_frame(n: int) -> float:
	var t0 := Time.get_ticks_usec()
	await _frames(n)
	return (Time.get_ticks_usec() - t0) / 1000.0 / n


## Police read the player (2026-12 police intelligence pass): a player who
## keeps driving the same loop meets containment posted on its exits, out of
## view; one who keeps turning round meets reserves held behind them. Busts
## off; the autopilot drives each style for 100 s at heat 4.
func test_2k_police_adapt_to_style() -> void:
	for style in ["looper", "erratic"]:
		game.args["style"] = style
		await _start(4)
		var d: PursuitDirector = game.director
		d.no_bust = true
		d.audit.clear()
		var peak := {"circle": 0.0, "reverse": 0.0}
		var posts_seen := 0
		# The looper is driven round a real loop of road by the test (the
		# autopilot is swamped long before it completes laps at heat 4).
		var loop: Array = []
		if style == "looper":
			game.args.erase("bot")
			var o: Vector3 = game.player.global_position
			for k in 24:
				var a := TAU * k / 24.0
				var nr: Dictionary = game.net.nearest(o + Vector3(cos(a), 0.0, sin(a)) * 160.0, Vector3.ZERO, 60.0)
				if not nr.is_empty():
					loop.append(nr["pos"])
		# The erratic player is driven up and down one lane by the test, turning
		# round every 6 s (the autopilot is usually boxed in at heat 4 and
		# never gets the 4 m/s a reversal needs, so the check was luck).
		var shuttle := PackedVector3Array()
		var sh_i := 0
		var sh_dir := 1
		if style == "erratic":
			game.args.erase("bot")
			var nr: Dictionary = game.net.nearest(game.player.global_position, Vector3.ZERO, 60.0)
			if not nr.is_empty():
				shuttle = game.net.lanes[int(nr["lane"])]
				sh_i = clampi(int(float(nr["s"]) / 3.0), 0, shuttle.size() - 1)
		for i in 50:
			if shuttle.size() > 8:
				for j in 4:
					if (i * 4 + j) % 12 == 11:
						sh_dir = -sh_dir
					var nxt := sh_i + sh_dir * 3   # 9 m per 0.5 s = 18 m/s
					if nxt < 0 or nxt >= shuttle.size():
						sh_dir = -sh_dir
						nxt = clampi(sh_i + sh_dir * 3, 0, shuttle.size() - 1)
					var dir := shuttle[nxt] - shuttle[sh_i]
					dir.y = 0.0
					dir = dir.normalized() if dir.length() > 0.1 else Vector3.FORWARD
					sh_i = nxt
					game.player.place(Transform3D(Basis.looking_at(dir, Vector3.UP), shuttle[sh_i] + Vector3.UP * 0.4), dir * 18.0)
					await _frames(30)
			elif loop.size() > 4:
				# A lap every ~12 s at 20 m/s (five 0.5 s steps per frame block of 120).
				for j in 4:
					var k := (i * 4 + j) % loop.size()
					var at: Vector3 = loop[k]
					var nx: Vector3 = loop[(k + 1) % loop.size()]
					var dir := (nx - at)
					dir.y = 0.0
					dir = dir.normalized() if dir.length() > 0.1 else Vector3.FORWARD
					game.player.place(Transform3D(Basis.looking_at(dir, Vector3.UP), at + Vector3.UP * 0.4), dir * 20.0)
					await _frames(30)
			else:
				await _frames(120)
			peak["circle"] = maxf(peak["circle"], d.intel.circle)
			peak["reverse"] = maxf(peak["reverse"], d.intel.reverse())
			for u in d.units:
				if u.alive() and u.role == "contain" and u.car == null:
					posts_seen += 1
		note("%s: intel %s, tactics %s, peak %s" % [style, d.intel.report(), d.tactic_stats, peak])
		if style == "looper":
			check(peak["circle"] > 0.5, "looping is noticed (circle peak %.2f)" % peak["circle"])
			check(int(d.tactic_stats.get("contain:loop", 0)) > 0 and posts_seen > 0, "containment posted on the loop (%s)" % d.tactic_stats)
		else:
			check(peak["reverse"] > 0.3, "turning round is noticed (reverse peak %.2f)" % peak["reverse"])
			check(int(d.tactic_stats.get("reserve:behind", 0)) > 0, "reserves held behind the player (%s)" % d.tactic_stats)
		# Fairness: nothing became a car in view or close by.
		var bad := 0
		for a in d.audit:
			if a[0] in ["spawn", "promote"] and (a[2] or float(a[1]) < 45.0):
				bad += 1
		check(bad == 0, "%s: no unit spawned or became a car in view / within 45 m (%d)" % [style, bad])
		d.no_bust = false
	game.args.erase("style")
