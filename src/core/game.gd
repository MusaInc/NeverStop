class_name Game
extends Node3D
## Composition root and state machine:
##   MENU (attract chase behind the title) -> PLAYING -> PAUSED / BUSTED
##   (capture cinematic + results) -> PLAYING (retry) / MENU / GARAGE.
##
## Command-line user args (after `--`), for tools, tests and captures:
##   --play                 skip the menu, start a run
##   --car=<id>             player car         --start=<spot id>
##   --bot                  autopilot drives the player car
##   --style=casual|drifter|rammer|nos|erratic|looper|slow   autopilot driving style (bench / AI tests)
##   --heat=<n>             start at heat n    --seed=<n>
##   --shot=<png> --shot-at=<s,s,...>   timed screenshots then quit
##   --quit-after=<s>       quit after s seconds (benchmarks)
##   --time=<h> --weather=<w> --quality=0|1|2 --perf --touch --menu=<screen>
##   --look=clean|crisp|cinematic   post look for this run (captures, not saved)
##   --save=<path>          scratch save file (never the player's)
##   --at=<x,z>             spawn on the lane nearest this point (captures)
##   --mode=chase|sky|tournament|lcs   game mode (LCS uses a separate online scene)
##   --clean                no HUD or touch controls (clean captures)
##   --cam=cinema           title showcase camera during play (captures)
##   --fullres              native 3D resolution, no dynamic scaling (captures)

enum State { MENU, PLAYING, PAUSED, BUSTED, GARAGE }

signal state_changed(s: int)

var state := State.MENU
var args := {}
var rng := RandomNumberGenerator.new()
var world: CityWorld
var skyport: SkyportIsland
var layout: CityLayout
var net: RoadNet
var atmosphere: Atmosphere
var player: Car
var player_visual: CarVisual
var input: DriveInput
var camera: ChaseCamera
var bot: AIDriver
var bot_field: RoadNet.Field
var director: PursuitDirector
var civilians: CivilianTraffic
var score: ScoreKeeper
var contracts: Contracts
var hud: Hud
var touch: TouchDrive
var ui: CanvasLayer
var audio: AudioDirector
var fx: VehicleFx
var props: Destructibles
var traffic_bodies: TrafficBodies
var wrecks: Wrecks
var jumps: Jumps
var speed_fx: SpeedFx
var repairs: RepairPickups
## Gold cash drops on the inner streets (RepairPickups, kind "cash").
var cash_drops: RepairPickups
var drop_cash := 0
const DROP_CASH := 120
const DROP_POINTS := 600.0
var kit: BattleKit
## Pursuit: getaway checkpoints (streak multiplier, heat shake-off).
var getaway: Getaway
var menus: Node            # Menus (title, garage, records, settings, pause, results)
var car_id := "kestrel"
var last_result := {}
var _bust_t := -1.0
var _bot_t := 0.0
## Test / bench player styles for the autopilot (--style=...): casual,
## drifter, rammer, nos, erratic, looper, slow; "" = the default evader.
var _style_t := 0.0
var _loop_pts: Array = []
var _loop_i := 0
var _shots: Array = []
var _shot_path := ""
var _time := 0.0
var _quit_after := -1.0
var _resumed_frame := -1
var daily := {}
## "chase" (the pursuit), "sky" (Sky Arena, the floating platform battle) or
## "tournament" (Sky Tournament: 24 cars, three rounds above the clouds).
var mode := "chase"
var arena: Arena
var _held := false			 # battle countdown running
var _arenas := {}              # mode -> built Arena (kept, detached when unused)
const MODE_NAMES := {"lcs": "Last Car Standing", "chase": "Pursuit", "sky": "Sky Arena", "tournament": "Sky Tournament"}
var tourney: Tournament
var tourney_hud: TourneyHud
## Off in headless runs (no window, spurious focus events); tests turn it on.
var autopause := DisplayServer.get_name() != "headless"


func _ready() -> void:
	if OS.get_cmdline_user_args().has("--mode=lcs"):
		get_tree().change_scene_to_file.call_deferred("res://scenes/last_car_standing.tscn")
		return
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	if OS.has_feature("web"):
		# The web test build takes the same options from the URL (?seed=3&debug=1).
		var q = JavaScriptBridge.eval("window.location.search", true)
		if q is String:
			for part in (q as String).trim_prefix("?").split("&", false):
				var kv2 := part.split("=", true, 1)
				args[kv2[0]] = kv2[1] if kv2.size() > 1 else "1"
	if args.has("save"):
		SaveData.use_file(args["save"])
	if args.has("mode") and MODE_NAMES.has(str(args["mode"])):
		mode = str(args["mode"])
	if args.has("quality"):
		Settings.quality = int(args["quality"])
	if args.has("perf"):
		Settings.show_perf = true
	if args.has("look"):
		Settings.look = str(args["look"])
	Settings.apply()
	if args.has("seed"):
		rng.seed = int(args["seed"])
	else:
		rng.randomize()
	if args.has("shot"):
		_shot_path = args["shot"]
		for t in str(args.get("shot-at", "3")).split(","):
			_shots.append(float(t))
	if args.has("quit-after"):
		_quit_after = float(args["quit-after"])
	Prof.enabled = args.has("bench")
	if args.has("selftest"):
		# Packaged-build smoke test: a short autopilot chase at heat 1 (level 10).
		args["play"] = "1"
		args["bot"] = "1"
		args["heat"] = "1"
		args["save"] = "user://selftest_save.json"
		SaveData.use_file(args["save"])

	# Start-up takes seconds (the city is built here), so a real renderer gets
	# a loading screen that picks up where the boot splash leaves off. Headless
	# runs (tests, benchmarks) build in one go as before.
	var loader: LoadingScreen = null
	if DisplayServer.get_name() != "headless":
		set_process(false)
		set_physics_process(false)
		loader = LoadingScreen.new()
		add_child(loader)
		await loader.step(0.04, "Laying the roads")
	atmosphere = Atmosphere.new()
	atmosphere.name = "Atmosphere"
	add_child(atmosphere)
	var t0 := Time.get_ticks_msec()
	# WorldState's map, whole: the island city, Westbank, the Skyport island
	# (airport, marina, high-rise) and the strait's landforms. CityWorld lays
	# out the city itself (the same seed and generator as WorldState).
	SkyportIsland.enabled = true
	Landforms.enabled = true
	world = CityWorld.new()
	world.name = "World"
	add_child(world)
	if not world.is_built:
		await world.built
	layout = world.layout
	if loader:
		await loader.step(0.22, "Raising the city")
	skyport = SkyportIsland.new()
	skyport.name = "Skyport"
	add_child(skyport)
	await skyport.build(layout, world)
	var forms := Landforms.new()
	forms.name = "Landforms"
	add_child(forms)
	await forms.build(layout)
	skyport.viewer = func() -> Vector3:
		return player.global_position if is_instance_valid(player) else layout.spawn
	Car.water_check = layout.is_water
	atmosphere.configure(args, world)
	if loader:
		await loader.step(0.62, "Mapping every lane")
	net = RoadNet.new().build(layout)
	print("World + road graph: %d ms (%d lanes, %d nodes)" % [Time.get_ticks_msec() - t0, net.lanes.size(), net.node_count()])

	camera = ChaseCamera.new()
	camera.name = "ChaseCamera"
	add_child(camera)
	camera.reduce_motion = Settings.reduce_motion
	camera.distance_setting = Settings.camera_distance
	world.set_viewer(camera)
	if loader:
		await loader.step(0.8, "Briefing the police")
	input = DriveInput.new()
	input.name = "DriveInput"
	add_child(input)
	director = PursuitDirector.new()
	director.name = "Pursuit"
	add_child(director)
	civilians = CivilianTraffic.new()
	civilians.name = "Civilians"
	add_child(civilians)
	score = ScoreKeeper.new()
	score.name = "Score"
	add_child(score)
	contracts = Contracts.new()
	contracts.name = "Contracts"
	add_child(contracts)
	ui = CanvasLayer.new()
	add_child(ui)
	var sfx := SpeedFx.new()
	ui.add_child(sfx)
	hud = Hud.new()
	ui.add_child(hud)
	tourney_hud = TourneyHud.new()
	tourney_hud.game = self
	ui.add_child(tourney_hud)
	touch = TouchDrive.new()
	ui.add_child(touch)
	touch.input = input
	touch.pause_pressed.connect(pause)
	hud.touch_mode = DisplayServer.is_touchscreen_available() or args.has("touch")
	touch.visible = hud.touch_mode
	car_id = args.get("car", SaveData.data["car"])
	if not SaveData.owns(car_id) and not args.has("car"):
		car_id = "kestrel"
	spawn_player(car_id)
	director.setup(self, net, player, camera)
	civilians.setup(net, player, camera, director)
	score.player = player
	score.director = director
	score.civilians = civilians
	hud.bind(self, player, director, score)
	hud.contracts = contracts
	contracts.completed.connect(func(c):
		hud.contract_done(c)
		if audio:
			audio.event_chime(int(c["score"]) * 2)
		Settings.haptic(40, 0.5))
	sfx.player = player
	speed_fx = sfx
	hud.minimap.camera = camera
	hud.minimap.bake.call_deferred(layout)
	director.unit_wrecked.connect(func(u, _b):
		score.on_police_wrecked(u)
		_on_unit_wrecked(u))
	director.roadblock_escaped.connect(score.on_roadblock_escaped)
	director.busted.connect(_on_busted)
	director.spiked.connect(func(): camera.shake(0.4))
	civilians.reset_around(player.global_position)
	jumps = Jumps.new()
	jumps.name = "Jumps"
	add_child(jumps)
	jumps.build(net)
	print("Jumps: %d ramps" % jumps.spots.size())
	civilians.jumps = jumps
	props = Destructibles.new()
	props.name = "Destructibles"
	add_child(props)
	props.setup(world)
	print("Destructibles: %d breakable items" % props.count())
	# Every car-shaped thing is solid and pushable (see Wrecks).
	traffic_bodies = TrafficBodies.new()
	traffic_bodies.name = "TrafficBodies"
	add_child(traffic_bodies)
	traffic_bodies.setup(self)
	wrecks = Wrecks.new()
	wrecks.name = "Wrecks"
	add_child(wrecks)
	wrecks.setup(self, traffic_bodies)
	fx = VehicleFx.new()
	fx.name = "Fx"
	add_child(fx)
	audio = AudioDirector.new()
	audio.name = "Audio"
	add_child(audio)
	audio.attach(self, player, director)
	score.event.connect(func(_l, pts, _c): if pts > 0: audio.event_chime(pts))
	repairs = RepairPickups.new()
	repairs.name = "Repairs"
	add_child(repairs)
	repairs.setup(net, player)
	repairs.collected.connect(_on_repaired)
	cash_drops = RepairPickups.new()
	cash_drops.kind = "cash"
	cash_drops.name = "CashDrops"
	add_child(cash_drops)
	cash_drops.setup(net, player)
	cash_drops.collected.connect(_on_cash_drop)
	getaway = Getaway.new()
	getaway.name = "Getaway"
	add_child(getaway)
	getaway.setup(net, player, director)
	getaway.reached.connect(_on_gate_reached)
	getaway.missed.connect(_on_gate_missed)
	getaway.appeared.connect(func(_at):
		if hud and state == State.PLAYING:
			hud.notice("GETAWAY GATE  ·  MAKE IT IN %d s" % int(getaway.limit)))
	score.getaway = getaway
	director.getaway = getaway
	kit = BattleKit.new()
	kit.name = "BattleKit"
	add_child(kit)
	kit.fx = fx
	kit.audio = audio
	kit.setup(player)
	input.kit = kit
	touch.kit = kit
	hud.kit = kit
	hud.repairs = repairs
	hud.cash_drops = cash_drops
	hud.getaway = getaway
	kit.hit.connect(func(kind, c):
		if arena and arena.running and c is Car:
			(c as Car).last_hit_by = player
			(c as Car).set_meta("hit_t", arena.time)
		if score and state == State.PLAYING:
			var who := "" if is_battle() else " A COP"
			score.award(("MINED" if kind == "mines" else "SPIKED") + who, 300.0 if kind == "mines" else 150.0))
	props.broke.connect(func(kind, at, by):
		if by == player or player.global_position.distance_to(at) < 60.0:
			audio.play_at("prop_hit", at, 2.0 if by == player else -2.0)
		if by == player:
			contracts.smashed += 1
			if kind.begins_with("tree"):
				# A thump, not a crash: speed lost (Destructibles.SLOW), no damage.
				camera.shake(0.28)
				camera.punch(-2.5)
				audio.play_at("crash_heavy_%d" % (randi() % 3), at, -9.0)
				Settings.haptic(35, 0.6)
				if score and state == State.PLAYING and not is_battle():
					score.award("TIMBER", 120.0)
			else:
				camera.shake(0.08 if kind in ["bin", "bollard", "sign_post"] else 0.18))
	if loader:
		await loader.step(0.94, "Fuelling up")
		set_process(true)
		set_physics_process(true)
		# Compile what first appears mid-chase while the cover is still up.
		var warm := ShaderPrewarm.new()
		warm.cam = camera.cam
		add_child(warm)
		await warm.done
		loader.finish()
		# Dynamic resolution: holds the frame rate on slower or hot devices.
		var gov := FrameGovernor.new()
		gov.name = "FrameGovernor"
		add_child(gov)
	var menus_script: Script = load("res://src/ui/menus.gd") if ResourceLoader.exists("res://src/ui/menus.gd") else null
	if menus_script:
		menus = menus_script.new()
		ui.add_child(menus)
		menus.setup(self)
		if loader:
			menus.hold_intro(0.55)
	if not (args.has("gametest") or args.has("lineup") or args.has("bench") or args.has("selftest")):
		daily = Progression.daily_claim(SaveData, Time.get_date_string_from_system())
	if args.has("census"):
		var ce: Node = load("res://tools/render_census.gd").new()
		ce.game = self
		ce.at = float(args["census"])
		add_child(ce)
	if args.has("uicap"):
		# UI before/after captures (tools/ui_shots.sh): the normal menu boot,
		# driven by tools/ui_capture.gd in real time.
		var uc: Node = load("res://tools/ui_capture.gd").new()
		uc.game = self
		uc.out_dir = str(args["uicap"])
		if args.has("uicap-only"):
			uc.only = str(args["uicap-only"]).split(",")
		add_child(uc)
	if args.has("lineup"):
		start_run()
		var lu: Node = load("res://tools/lineup.gd").new()
		lu.game = self
		lu.ids = str(args["lineup"]).split(",")
		lu.out_dir = str(args.get("lineup-out", "/tmp"))
		add_child(lu)
		return
	if args.has("gametest"):
		var gt: Node = load("res://tests/game_tests.gd").new()
		gt.game = self
		add_child(gt)
		return
	if args.has("play") or (args.has("shot") and not args.has("menu")) or menus == null:
		start_run()
	else:
		enter_menu()


## A lane point near the chosen start spot with a long straight ahead,
## facing along it (so the first five seconds are a clean launch).
func spawn_point() -> Transform3D:
	if is_tournament():
		return Transform3D(Basis(), _tourney_site() + Vector3.UP * Tournament.ALT)
	if is_battle():
		return _battle_arena().slots()[0]
	var spot_id: String = args.get("start", SaveData.data.get("start", "downtown"))
	var spot: Dictionary = Progression.STARTS.get(spot_id, Progression.STARTS["downtown"])
	var c: Vector3 = spot["at"]
	if args.has("at"):  # --at=x,z[,yaw°]: exact spot for captures/tests
		var xs := str(args["at"]).split(",")
		var q := Vector3(float(xs[0]), 0.0, float(xs[1]))
		var hd := Vector3.ZERO
		if xs.size() > 2:
			var yaw := deg_to_rad(float(xs[2]))
			hd = Vector3(sin(yaw), 0.0, -cos(yaw))
		var n0 := net.nearest(q, hd, 60.0, -1, true)
		if not n0.is_empty():
			var d0 := net.lane_dir(n0["lane"], n0["s"])
			return Transform3D(Basis.looking_at(d0, Vector3.UP), net.lane_point(n0["lane"], n0["s"]) + Vector3.UP * 0.3)
	var best := Transform3D(Basis(), Vector3(560, 25, -170))
	var best_score := -INF
	for attempt in 60:
		var q := c + Vector3(rng.randf_range(-160, 160), 0, rng.randf_range(-160, 160))
		var n := net.nearest(q, Vector3.ZERO, 40.0, -1, true)
		if n.is_empty():
			continue
		var li: int = n["lane"]
		var s: float = n["s"]
		if net.lane_len[li] - s < 90.0:
			continue
		var d := net.lane_dir(li, s)
		var straight := net.lane_dir(li, s + 60.0).dot(d) + net.lane_dir(li, s + 30.0).dot(d)
		var sc := straight - (net.nearest(q).get("dist", 0.0) as float) * 0.01 + rng.randf() * 0.2
		if sc > best_score:
			best_score = sc
			best = Transform3D(Basis.looking_at(d, Vector3.UP), net.lane_point(li, s) + Vector3.UP * 0.3)
	return best


func spawn_player(id: String) -> void:
	if player:
		player.queue_free()
		player = null
	car_id = id
	player = Car.new()
	player.name = "Player"
	player.setup(SaveData.car_spec(id), "player")
	add_child(player)
	player_visual = CarVisual.new()
	player.add_child(player_visual)
	player_visual.setup(player)
	player_visual.enable_headlights(Settings.quality == Settings.Quality.HIGH)
	player.visual = player_visual
	player.place(spawn_point())
	input.car = player
	camera.set_target(player, true)
	player.impact.connect(_on_player_impact)
	player.part_lost.connect(_on_part_lost)
	player.damaged.connect(_on_player_damaged)
	player.splashed.connect(_on_player_splash)
	player.landed.connect(func(a, v):
		if score:
			score.on_landed(a, v)
		camera.shake(clampf(v / 25.0, 0.05, 0.5)))
	world.build_all_near(player.global_position, 420.0)
	# Dent data for your car and every police body, built off-thread now so
	# the first crash of the run never stalls on it.
	CarVisual.dent_pinned.clear()
	CarVisual.pin_dent_cache(String(player.spec["body"]))
	# A different mode than last run: drop what the old one cached (the
	# tournament's rival bodies, bakes and dent data) – it isn't coming back.
	var mode_changed := _cache_mode != "" and _cache_mode != mode
	_cache_mode = mode
	# (Police bodies only where there are police: in the tournament and the
	# battles they were ~36 MB of dent data nobody used, and pushed the
	# rivals' bodies past the cache's limit.)
	if not (is_battle() or is_tournament()):
		for pk in CarCatalog.POLICE:
			CarVisual.pin_dent_cache(String(CarCatalog.POLICE[pk]["body"]))
	if mode_changed:
		var keep: Array = [String(player.spec["body"])]
		for k in CarVisual.dent_pinned:
			keep.append(String(k))
		CarVisual.trim_caches(keep)
		VehicleTex.trim_unused(keep)
	if audio:
		audio.set_player(player)
	if kit:
		kit.setup(player)
	if repairs:
		repairs.player = player
	if cash_drops:
		cash_drops.player = player
	if getaway:
		getaway.player = player
	if director:
		director.player = player
		civilians.player = player
		score.player = player
		hud.player = player
		hud.minimap.player = player
		touch.car = player
		if speed_fx:
			speed_fx.player = player


func start_run() -> void:
	_ram_cd.clear()   # (keyed by instance id: it only ever grew)
	if props:
		props.paused = is_battle() or is_tournament()
	get_tree().paused = false
	Engine.time_scale = 1.0
	if state == State.BUSTED or state == State.MENU or state == State.GARAGE:
		# Fresh car at a fresh start spot.
		spawn_player(car_id)
	state = State.PLAYING
	_bust_t = -1.0
	camera.chase()
	camera.frame_shift = 0.0
	camera.set_target(player, true)
	input.enabled = true
	bot = null
	if args.has("bot"):
		bot = AIDriver.new(player)
		bot.skill = 0.9
		bot.use_handbrake = false
		input.enabled = false
	if is_tournament():
		_end_battle()
		_begin_tournament()
	elif is_battle():
		_end_tournament()
		_begin_battle()
	else:
		_end_battle()
		_end_tournament()
		civilians.enabled = true
		if wrecks:
			wrecks.clear()
		civilians.reset_around(player.global_position)
		if args.has("nociv"):
			civilians.enabled = false
			for c in civilians.cars:
				civilians._park(c)
		director.start(int(args.get("heat", "1")))
		director.no_bust = args.has("nobust")
		if args.has("nopolice"):
			director.active = false
	score.begin()
	if is_battle() or is_tournament():
		contracts.stop()
		repairs.clear()
		cash_drops.clear()
		getaway.clear()
	else:
		getaway.begin(int(args["seed"]) + 13 if args.has("seed") else -1)
		getaway.near = args.has("gate-near")
		if args.has("nogetaway"):
			getaway.clear()
		contracts.begin(score, int(args["seed"]) if args.has("seed") else -1)
		repairs.begin(int(args["seed"]) if args.has("seed") else -1)
		cash_drops.begin(int(args["seed"]) + 7 if args.has("seed") else -1)
	drop_cash = 0
	kit.reset()
	hud.start_coach(not is_battle() and not is_tournament() and not SaveData.data.get("tutorial_done", false) and bot == null and not args.has("notutorial"))
	_scenario(args.get("scenario", ""))
	if args.has("view"):
		# Captures: --view=x,y,z puts the lens at a fixed point looking at the car.
		var vs := str(args["view"]).split(",")
		var vp := Vector3(float(vs[0]), float(vs[1]), float(vs[2]))
		camera.fixed(vp)
		camera.global_position = vp
	elif str(args.get("cam", "")) == "cinema":
		# Captures (store hero shots): the title's long-lens showcase, centred.
		camera.frame_shift = 0.0
		camera.cinema()
	hud.visible = not args.has("clean")
	hud.end_presentation()
	if not is_battle() and mode == "chase":
		var where := str(Progression.STARTS.get(str(args.get("start", SaveData.data.get("start", "downtown"))), Progression.STARTS["downtown"])["name"])   # (VD-18: the spot actually used)
		hud.intro_card("PURSUIT", "%s  /  %s" % [where.to_upper(), str(CarCatalog.CARS.get(car_id, {}).get("name", "")).to_upper()])
	touch.visible = hud.touch_mode and not args.has("clean")
	if audio:
		audio.menu_mode = false
	touch.release_all()
	if menus:
		menus.show_screen("")
	state_changed.emit(state)


## Online Last Car Standing is a prototype (no matchmaking/hosting service):
## hidden from the public build, reachable with --online or --mode=lcs.
const ONLINE_PUBLIC := false


func online_enabled() -> bool:
	return ONLINE_PUBLIC or args.has("online") or str(args.get("mode", "")) == "lcs"


## Title screen: start a run, or switch to the separate online LCS scene.
func start_mode(m: String) -> void:
	if m == "lcs":
		if not online_enabled():
			return
		get_tree().change_scene_to_file("res://scenes/last_car_standing.tscn")
		return
	if not MODE_NAMES.has(m):
		return
	mode = m
	start_run()


var _cache_mode := ""   # the mode the vehicle caches were last filled for


func is_battle() -> bool:
	return mode == "sky"


func is_tournament() -> bool:
	return mode == "tournament"


## The arena for the current mode, built on first use (a few ms) and kept.
func _battle_arena() -> Arena:
	if not _arenas.has(mode):
		var t0 := Time.get_ticks_msec()
		var a := Arena.new().build(layout, Arena.Kind.SKY)
		a.knocked_out.connect(_on_knocked_out)
		a.finished.connect(_on_battle_won)
		a.crashed_down.connect(_on_crashed_down)
		a.alert.connect(_on_arena_alert)
		_arenas[mode] = a
		print("Arena %s: %d ms" % [mode, Time.get_ticks_msec() - t0])
	var ar: Arena = _arenas[mode]
	if ar.get_parent() == null:
		add_child(ar)
	return ar


## Ten cars: the player and one of each of the other nine garage cars, a
## few of them with Workshop battle kit bolted on.
func _begin_battle() -> void:
	if arena:
		arena.cleanup()
	arena = _battle_arena()
	for a: Arena in _arenas.values():
		if a != arena and a.get_parent():
			remove_child(a)
	director.clear()
	director.active = false
	director.heat = 1
	civilians.enabled = false
	for c in civilians.cars:
		civilians._park(c)
	repairs.clear()
	cash_drops.clear()
	getaway.clear()
	var r := RandomNumberGenerator.new()
	r.seed = int(args["seed"]) if args.has("seed") else randi()
	var ids: Array = CarCatalog.ORDER.filter(func(i): return i != car_id)
	var rivals: Array = []
	for id: String in ids.slice(0, Arena.N_CARS - 1):
		var mods := {}
		if r.randf() < 0.4:
			mods["ram"] = r.randi_range(1, 2)
		if r.randf() < 0.3:
			mods["plating"] = r.randi_range(1, 3)
		var c := Car.new()
		c.name = "Rival_" + id
		c.setup(CarCatalog.spec(id, {}, mods), "rival")
		c.immortal = true
		add_child(c)
		var v := CarVisual.new()
		c.add_child(v)
		v.setup(c)
		c.visual = v
		rivals.append(c)
	# --bot: the player's car fights like a rival (captures, tests).
	var auto := args.has("bot")
	if auto:
		bot = null
		input.enabled = false
	arena.begin(player, rivals, int(args["seed"]) if args.has("seed") else -1, auto)
	arena.time_skip = float(args.get("arena-time", "0"))
	if not arena.powerups.picked.is_connected(_on_powerup):
		arena.powerups.picked.connect(_on_powerup)
		arena.powerups.slam_hit.connect(_on_slam_hit)
		arena.powerups.blocked.connect(func(v):
			if v == player and fx:
				fx.impact(player.global_position + Vector3.UP, Vector3.UP, 8.0, ArenaPowerups.COLS["shield"]))
	world.build_all_near(arena.centre, 420.0)
	camera.set_target(player, true)
	hud.arena = arena


func _end_battle() -> void:
	if arena:
		arena.cleanup()
		if arena.get_parent():
			remove_child(arena)
	arena = null
	civilians.enabled = true
	if hud:
		hud.arena = null


func _on_knocked_out(c: Car, by: Car, place: int) -> void:
	if state != State.PLAYING:
		return
	# Sparks where it went over the edge, and a warning siren-ish thud.
	if fx and is_instance_valid(c):
		var edge: Vector3 = c.get_meta("edge_at", c.global_position)
		fx.impact(edge, Vector3.UP, 14.0, c.spec.get("paint", Color(0.8, 0.8, 0.8)))
	if audio and is_instance_valid(c):
		audio.play_at("crash_heavy_%d" % (randi() % 3), c.global_position, -6.0)
	if c == player:
		_battle_over(false, place)
		return
	var who := str(c.spec.get("name", "A RIVAL")).to_upper()
	if by == player:
		score.award("KNOCKOUT", 1000.0)
		hud.flash(UiStyle.AMBER, 0.3)
		camera.shake(0.35)
		_time_fx(0.3, 600.0, 0.4)
		Settings.haptic(120, 1.0)
		if audio:
			audio.event_chime(1000)
	else:
		hud.notice("%s IS OUT  ·  %d LEFT" % [who, arena.alive.size()])


## The arena coming apart / sudden death.
func _on_arena_alert(text: String, warn: bool) -> void:
	if state != State.PLAYING:
		return
	if warn:
		hud._warning(text)
		Settings.haptic(40, 0.4)
	else:
		hud.notice(text)
		camera.shake(0.45)
		Settings.haptic(110, 0.9)
		if audio:
			audio.play("crash_heavy_%d" % (randi() % 3), 0.0, 0.6)


func _on_powerup(c: Car, kind: String) -> void:
	if state != State.PLAYING or c != player:
		return
	var what: String = {"slam": "SLAM READY  ·  NEXT HIT ×2", "shield": "SHIELD UP", "boost": "BOOST!"}[kind]
	hud.notice(what)
	hud.flash(ArenaPowerups.COLS[kind], 0.25)
	if audio:
		audio.play("repair", -2.0, 1.4)
	Settings.haptic(50, 0.6)


func _on_slam_hit(by: Car, victim: Car) -> void:
	if fx and is_instance_valid(victim):
		fx.impact(victim.global_position + Vector3.UP, Vector3.UP, 26.0, ArenaPowerups.COLS["slam"])
	if by == player and state == State.PLAYING:
		score.award("POWER SLAM", 400.0)
		camera.shake(0.6)
		_time_fx(0.15, 220.0, 0.6)
	elif victim == player:
		camera.shake(0.5)


## A knocked-out car hits the street (or a lower roof) far below.
func _on_crashed_down(c: Car, at: Vector3) -> void:
	if fx:
		fx.explosion(at)
	if audio:
		audio.play_at("crash_heavy_%d" % (randi() % 3), at, 0.0)
	if is_instance_valid(c) and c.global_position.distance_to(camera.global_position) < 120.0:
		camera.shake(0.2)


func _on_battle_won(winner: Car) -> void:
	if state == State.PLAYING and winner == player:
		_battle_over(true, 1)


## Battle over (won, or the player went over the edge): slow motion, the
## camera watches, then the results.
func _battle_over(won: bool, place: int) -> void:
	state = State.BUSTED
	_bust_t = 0.0
	input.enabled = false
	bot = null
	score.running = false
	arena.stop()
	hud.flash(UiStyle.WHITE if won else UiStyle.RED, 0.6)
	hud.stamp("CHAMPION" if won else "KNOCKED OUT", UiStyle.WHITE if won else UiStyle.RED)
	if audio:
		audio.ui_stamp()
	Settings.haptic(120, 1.0)
	Engine.time_scale = 0.35
	if won:
		player.throttle = 0.0
		Arena._hold(player)
		camera.orbit(camera.view_yaw() + PI)
	else:
		# Stay up top and watch the car drop away.
		camera.fixed(camera.global_position + Vector3.UP * 2.0)
	touch.visible = false
	var ko := arena.knockouts(player)
	var bonus := 2500 if won else maxi(0, (Arena.N_CARS - place) * 150)
	if won:
		score.award("LAST CAR STANDING", 2500.0, false)
	last_result = score.summary()
	last_result["battle"] = mode
	last_result["won"] = won
	last_result["place"] = place
	last_result["knockouts"] = ko
	last_result["car"] = car_id
	last_result["currency"] = int(score.score / 40.0) + bonus
	SaveData.add_cash(int(last_result["currency"]))
	var bs: Dictionary = SaveData.data.get("battles", {})
	var rec: Dictionary = bs.get(mode, {"played": 0, "wins": 0, "best_place": 99, "best_ko": 0})
	rec["played"] = int(rec["played"]) + 1
	rec["wins"] = int(rec["wins"]) + (1 if won else 0)
	var records: Array = []
	if place < int(rec["best_place"]):
		rec["best_place"] = place
		records.append("best_place")
	if ko > int(rec["best_ko"]):
		rec["best_ko"] = ko
		records.append("best_ko")
	bs[mode] = rec
	SaveData.data["battles"] = bs
	last_result["records"] = records if int(rec["played"]) > 1 else []
	var xp_before := int(SaveData.data.get("xp", 0))
	last_result["xp_before"] = xp_before
	last_result["ranks"] = Progression.add_xp(SaveData, int(last_result["score"]))
	last_result["challenges"] = []
	SaveData.save()
	state_changed.emit(state)


# ------------------------------------------------------------------ Sky Tournament

## Over the city centre, well above the cloud deck.
func _tourney_site() -> Vector3:
	return Vector3(CityLayout.CBD_CENTER.x, 0.0, CityLayout.CBD_CENTER.y)


func _begin_tournament() -> void:
	_end_tournament()
	director.clear()
	director.active = false
	director.heat = 1
	civilians.enabled = false
	for c in civilians.cars:
		civilians._park(c)
	repairs.clear()
	cash_drops.clear()
	getaway.clear()
	if wrecks:
		wrecks.clear()
	var auto := args.has("bot")
	bot = null
	input.enabled = false
	tourney = Tournament.new()
	tourney.cam = camera
	tourney.atmosphere = atmosphere
	add_child(tourney)
	tourney.player_qualified.connect(_on_tourney_qualified)
	tourney.player_eliminated.connect(_on_tourney_eliminated)
	tourney.crowned.connect(_on_tourney_crowned)
	tourney.knockout.connect(_on_tourney_ko)
	tourney.finished.connect(_on_tourney_finished)
	if args.has("tlog"):
		tourney.logged.connect(func(e: Dictionary):
			if e["type"] in ["fall"] and not args.has("tlog-all"):
				return
			var d := e.duplicate()
			d.erase("field")
			print("TLOG %s" % JSON.stringify(d)))
	var sd := int(args["seed"]) if args.has("seed") else randi() % 1000000
	tourney.fast = args.has("quick")
	tourney.begin(player, car_id, sd, _tourney_site(), auto)
	if args.has("round"):
		# Tests / captures: --round=1|2 jumps ahead (the field cut at random).
		tourney.debug_skip_to(int(args["round"]))
	tourney_hud.bind(tourney)
	hud.minimap.visible = false
	camera.set_target(player, true)


func _end_tournament() -> void:
	if tourney == null:
		return
	tourney.cleanup()
	tourney.queue_free()
	tourney = null
	tourney_hud.bind(null)
	if hud and hud.minimap:
		hud.minimap.visible = true
	camera.chase()
	civilians.enabled = true


func _on_tourney_qualified(round_i: int, pos: int) -> void:
	if state != State.PLAYING:
		return
	tourney_hud.stamp("QUALIFIED!", TourneyKit.LIME)
	score.award("QUALIFIED #%d" % pos, 800.0 + 400.0 * round_i + maxf(0.0, 16.0 - pos) * 40.0, false)
	hud.flash(TourneyKit.LIME, 0.3)
	Settings.haptic(90, 0.9)
	if audio:
		audio.event_chime(1000)


func _on_tourney_eliminated(_round_i: int, place: int) -> void:
	if state != State.PLAYING:
		return
	tourney_hud.stamp("ELIMINATED", UiStyle.RED)
	hud.flash(UiStyle.RED, 0.5)
	camera.shake(0.4)
	Settings.haptic(140, 1.0)
	if audio:
		audio.ui_stamp()
	print("TOURNEY eliminated: place %d" % place)


func _on_tourney_crowned(_c: Car, is_player: bool) -> void:
	if state != State.PLAYING:
		return
	tourney_hud.stamp("CHAMPION!" if is_player else "CROWNED", TourneyKit.LEMON if is_player else UiStyle.WHITE)
	if is_player:
		score.award("SKY CHAMPION", 5000.0, false)
		Settings.haptic(160, 1.0)
	if audio:
		audio.ui_stamp()


func _on_tourney_ko(_victim: Car, by: Car) -> void:
	if by == player and state == State.PLAYING:
		score.award("KNOCKOUT", 600.0)
		hud.flash(UiStyle.RED, 0.25)
		camera.shake(0.3)
		_time_fx(0.3, 500.0, 0.4)
		Settings.haptic(110, 1.0)


func _on_tourney_finished(res: Dictionary) -> void:
	if state != State.PLAYING:
		return
	state = State.BUSTED
	input.enabled = false
	score.running = false
	touch.visible = false
	last_result = score.summary()
	last_result["tournament"] = res
	last_result["won"] = res["won"]
	last_result["place"] = res["place"]
	last_result["knockouts"] = res["knockouts"]
	last_result["car"] = car_id
	last_result["currency"] = int(score.score / 40.0) + int(res["cash"])
	SaveData.add_cash(int(last_result["currency"]))
	last_result["records"] = res["records"]
	last_result["xp_before"] = int(SaveData.data.get("xp", 0))
	last_result["ranks"] = Progression.add_xp(SaveData, int(last_result["score"]))
	last_result["challenges"] = []
	SaveData.save()
	print("TOURNEY over: place %d, rounds %d, champion %s, falls %d, ko %d, cash %d" % [res["place"], res["rounds"],
		res["champion"], res["falls"], res["knockouts"], last_result["currency"]])
	hud.visible = false
	tourney_hud.visible = false
	state_changed.emit(state)
	if menus:
		menus.show_results(last_result)


## Garage: switch the car used for the next chase (and the attract drive).
func select_car(id: String) -> void:
	car_id = id
	if state == State.MENU:
		if _garage_open:
			# The showroom draws its own car; the attract car behind it is
			# swapped once, on the way out (each click used to respawn it).
			_car_pending = true
			return
		_respawn_attract(id)


## The Garage covers the whole screen with its own 3D studio: while it's
## open the city chase behind it neither simulates nor renders.
var _garage_open := false
var _car_pending := false
func garage_open(on: bool) -> void:
	if on == _garage_open:
		return
	_garage_open = on
	if state == State.MENU:
		get_tree().paused = on
	get_viewport().disable_3d = on
	if not on and _car_pending:
		_car_pending = false
		if state == State.MENU and player and player.spec.get("id", "") != car_id:
			_respawn_attract(car_id)


func _respawn_attract(id: String) -> void:
	var xf := player.global_transform
	var v := player.linear_velocity
	spawn_player(id)
	player.place(xf, v)
	bot = AIDriver.new(player)
	bot.skill = 0.88
	bot.use_handbrake = false


func ui_click() -> void:
	if has_node("Audio"):
		get_node("Audio").ui_click()


## Test / capture set-ups (--scenario=...):
##   ramp   at speed, 70 m before a kicker ramp, lined up with it
##   swarm  heat 3 (level 30): the extreme pursuit (benchmarks)
func _scenario(name: String) -> void:
	match name:
		"ramp":
			if jumps.spots.is_empty():
				return
			var xf: Transform3D = jumps.spots[int(args.get("ramp", "0")) % jumps.spots.size()]
			var fwd := -xf.basis.z
			var at := xf.origin - fwd * 70.0
			at.y = layout.ground_y(at.x, at.z) + 0.4
			player.place(Transform3D(xf.basis, at), fwd * 32.0)
			camera.set_target(player, true)
			if bot:
				var line := PackedVector3Array()
				for k in 64:
					var q := at + fwd * (k * 3.0)
					q.y = layout.ground_y(q.x, q.z)
					line.append(q)
				bot.set_path(line)
				_bot_t = 6.0
			world.build_all_near(at, 300.0)
			civilians.reset_around(at)
		"swarm":
			director.start(3)
		"carbench":
			# N plain cars on lanes round the player, full throttle, no AI.
			var n := int(args.get("n", "10"))
			for i in n:
				var q := player.global_position + Vector3(rng.randf_range(-150, 150), 0, rng.randf_range(-150, 150))
				var nr := net.nearest(q, Vector3.ZERO, 60.0, -1, true)
				if nr.is_empty():
					continue
				var c := Car.new()
				c.setup(CarCatalog.police_spec("patrol"), "police")
				add_child(c)
				if args.has("vis"):
					var v := CarVisual.new()
					c.add_child(v)
					v.setup(c)
					v.set_siren(true)
				var d := net.lane_dir(nr["lane"], nr["s"])
				c.place(Transform3D(Basis.looking_at(d, Vector3.UP), (nr["pos"] as Vector3) + Vector3.UP * 0.4), d * 10.0)
				c.throttle = 0.6


func enter_menu() -> void:
	state = State.MENU
	_end_battle()
	_end_tournament()
	mode = "chase"
	civilians.enabled = true
	director.clear()
	score.running = false
	contracts.stop()
	hud.visible = false
	touch.visible = false
	if audio:
		audio.menu_mode = true
	repairs.clear()
	cash_drops.clear()
	getaway.clear()
	kit.reset()
	# Attract mode: the autopilot drives with a couple of cops in tow, framed
	# on the right third of the screen, clear of the title's panels.
	camera.frame_shift = 2.4
	camera.cinema()
	camera.set_target(player, true)
	bot = AIDriver.new(player)
	bot.skill = 0.88
	bot.use_handbrake = false
	input.enabled = false
	director.start(2)
	if menus:
		menus.show_screen("title")
	state_changed.emit(state)


func pause() -> void:
	if state != State.PLAYING:
		return
	state = State.PAUSED
	get_tree().paused = true
	touch.release_all()
	if menus:
		menus.show_screen("pause")
	state_changed.emit(state)
	if OS.has_feature("web"):
		_web_t = 0.0
		_publish_web(0.0)


func resume() -> void:
	if state != State.PAUSED:
		return
	_resumed_frame = Engine.get_process_frames()
	state = State.PLAYING
	get_tree().paused = false
	if menus:
		menus.show_screen("")
	state_changed.emit(state)


func quit_to_menu() -> void:
	get_tree().paused = false
	Engine.time_scale = 1.0
	_end_battle()
	_end_tournament()
	mode = "chase"
	spawn_player(car_id)
	if wrecks:
		wrecks.clear()
	civilians.reset_around(player.global_position)
	enter_menu()


func _on_busted() -> void:
	if state != State.PLAYING:
		return
	state = State.BUSTED
	_bust_t = 0.0
	input.enabled = false
	bot = null
	player.throttle = 0.0
	player.brake = 1.0
	score.running = false
	hud.flash(UiStyle.RED, 0.6)
	hud.stamp("BUSTED", UiStyle.RED)
	if audio:
		audio.ui_stamp()
	Settings.haptic(120, 1.0)
	# The capture cinematic: slow motion, the camera swings round the scene.
	Engine.time_scale = 0.35
	camera.orbit(camera.view_yaw() + PI)
	touch.visible = false
	contracts.stop()
	getaway.clear()
	last_result = score.summary()
	last_result["car"] = car_id
	last_result["contracts"] = contracts.done_count
	last_result["contract_cash"] = contracts.cash
	last_result["smashed"] = contracts.smashed
	last_result["drop_cash"] = drop_cash
	last_result["currency"] = int(last_result["currency"]) + contracts.cash + drop_cash
	var xp_before := int(SaveData.data.get("xp", 0))
	last_result["records"] = SaveData.submit_run(last_result, car_id)
	SaveData.data["total_contracts"] = int(SaveData.data.get("total_contracts", 0)) + contracts.done_count
	last_result["xp_before"] = xp_before
	last_result["ranks"] = Progression.add_xp(SaveData, int(last_result["score"]))
	last_result["challenges"] = Progression.check(last_result, car_id, SaveData)
	state_changed.emit(state)


func _on_player_impact(strength: float, at: Vector3, n: Vector3, other: Object) -> void:
	var rammed := other is Car and _ram(strength, at, n, other as Car)
	if score:
		score.on_player_impact(strength, other, rammed)
	if strength > 14.0 and hud:
		hud.flash(UiStyle.RED, clampf(strength / 60.0, 0.1, 0.4))
	camera.shake(clampf(strength / 30.0, 0.1, 0.8))
	if player_visual:
		player_visual.dent(at, -n, clampf(strength / 60.0, 0.03, 0.25))
	if fx and strength > 4.0:
		fx.impact(at, n, strength, player.spec["paint"])
	Settings.haptic(int(clampf(strength * 4.0, 20.0, 160.0)), clampf(strength / 25.0, 0.3, 1.0))


## Ramming: when the player drives INTO another car (closing fast, us the
## faster one), the hit lands like a hammer – the victim is shoved and spun
## with a pop, we keep most of our speed, the game freezes for a beat
## (hit-stop), the lens punches in, a heavy layered crunch, the victim's
## paint and glass fly, and it scores (SLAM / SMASH) without breaking the
## chain. Returns true when it counted as our ram.
const RAM_MIN := 6.0           # closing speed (m/s) for a ram
var _ram_cd := {}              # victim instance id -> _time of last ram
var _stick_demo := false
var _tfx_start := 0            # hit-stop / slow-mo, in real msec
var _tfx_end := 0
var _tfx_min := 1.0
var _tfx_hold := 1.0           # share of the effect held at _tfx_min before easing back


func _ram(strength: float, at: Vector3, n: Vector3, oc: Car) -> bool:
	if state != State.PLAYING or oc.role == "player":
		return false
	var pv := player.vel_before()
	var to := oc.global_position - player.global_position
	to.y = 0.0
	if to.length() < 0.1:
		return false
	to = to.normalized()
	var closing := pv.dot(to) - oc.vel_before().dot(to)
	if closing < RAM_MIN or pv.length() < oc.vel_before().length() * 0.8:
		return false
	var id := oc.get_instance_id()
	if _time - float(_ram_cd.get(id, -10.0)) < 0.6:
		return true
	_ram_cd[id] = _time
	var k := clampf((closing - RAM_MIN) / 22.0, 0.0, 1.0)
	var weight := clampf(player.mass / maxf(oc.mass, 1.0), 0.6, 1.8) * float(player.spec.get("ram", 1.0))
	var cop := oc.role == "police"
	# Battles: sudden death, a SLAM charge, the victim's SHIELD.
	var amp := arena.shove_mult(player, oc) if arena and arena.running else 1.0
	# Shove, pop and spin the victim (more for a T-bone than a rear-end).
	var side := absf(to.dot(oc.global_basis.x))
	var push := to * closing * (0.28 + 0.22 * k) * weight * amp
	oc.linear_velocity += push + Vector3.UP * (1.2 + 3.2 * k) * clampf(weight, 0.7, 1.4) * minf(amp, 1.6)
	var spin_dir := signf(pv.cross(to).y + 0.001)
	oc.angular_velocity += Vector3(randf_range(-0.6, 0.6) * k, spin_dir * (1.0 + 2.6 * side) * (0.5 + k) * weight * minf(amp, 1.6), randf_range(-1.2, 1.2) * k)
	# We barrel on: give back part of the speed the hit took.
	var lost := pv.length() - player.linear_velocity.length()
	if lost > 0.0:
		player.linear_velocity += pv.normalized() * lost * (0.35 + 0.25 * k) * clampf(weight, 0.6, 1.3)
	player.angular_velocity *= 0.6
	# Big hits rip a panel off the victim on the side we hit.
	if k > 0.35:
		var local := oc.global_transform.affine_inverse() * at
		var sz: Vector3 = oc.spec["size"]
		var hit_side := ("right" if local.x > 0.0 else "left") if absf(local.x) / sz.x > absf(local.z) / sz.z \
			else ("front" if local.z < 0.0 else "rear")
		for pn in Car.SIDE_PARTS[hit_side]:
			if oc.parts.get(pn, 0.0) > 0.0:
				oc._wear_part(pn, 0.5 + k, at, -n)
				break
	# Feel.
	var heavy := k > 0.25
	camera.shake(0.25 + 0.45 * k)
	camera.punch(-(3.0 + 7.0 * k))
	if heavy:
		_time_fx(0.06, 45.0 + 70.0 * k, 1.0)
	if fx:
		fx.impact(at, n, strength + 8.0 + 14.0 * k, oc.spec["paint"])
	if audio:
		# A low, heavy layer under the normal crash: weight.
		audio.play("crash_heavy_%d" % (randi() % 3), -3.0 + 4.0 * k, randf_range(0.66, 0.78))
		if heavy:
			audio.play("glass", -8.0 + 4.0 * k, randf_range(0.95, 1.15))
	Settings.haptic(int(60 + 120 * k), 0.6 + 0.4 * k)
	if score and score.running:
		# Balance (2026-12 audit): a heavy truck rams far more often than a
		# car, so a ram scores less the more weight you bring to it
		# (×0.64 at the 1.8 cap) – bullying still pays, it no longer pays 2–3×.
		var fair := 1.0 / pow(maxf(weight, 1.0), 0.75)
		if cop:
			score.award("SLAM" if k < 0.6 else "BIG SLAM", (150.0 + 450.0 * k) * fair)
		elif oc.role == "civilian":
			score.award("SMASH", (40.0 + 120.0 * k) * fair)
		elif oc.role == "rival":
			score.award("SLAM" if k < 0.6 else "BIG SLAM", (120.0 + 380.0 * k) * fair)
	if arena and arena.running:
		oc.last_hit_by = player
		oc.set_meta("hit_t", arena.time)
	if tourney:
		oc.last_hit_by = player
		oc.set_meta("hit_t", tourney.clock)
	return true


## A cop wrecked by contact with us: TAKEDOWN – a short slow-motion beat.
func _on_unit_wrecked(u: PoliceUnit) -> void:
	if state != State.PLAYING or u.car == null:
		return
	if director.time - u.hit_player_t > 1.5:
		return
	score.award("TAKEDOWN", 500.0)
	if hud:
		hud.flash(UiStyle.AMBER, 0.25)
	camera.shake(0.4)
	camera.punch(-9.0)
	_time_fx(0.3, 650.0, 0.35)
	Settings.haptic(140, 1.0)


## Hit-stop / slow-motion: drop the time scale to `scale` for `ms` of real
## time (held for `hold` of it, then easing back). Off with Reduce motion and
## in headless runs (tests measure simulated time).
func _time_fx(scale: float, ms: float, hold: float) -> void:
	if Settings.reduce_motion or DisplayServer.get_name() == "headless":
		return
	var now := Time.get_ticks_msec()
	if now < _tfx_end and scale >= _tfx_min:
		return  # a deeper effect is already running
	_tfx_start = now
	_tfx_end = now + int(ms)
	_tfx_min = scale
	_tfx_hold = hold
	Engine.time_scale = scale


func _update_time_fx() -> void:
	if _tfx_end == 0:
		return
	var now := Time.get_ticks_msec()
	if state != State.PLAYING:
		_tfx_end = 0  # busted / menu own the time scale now
		return
	if now >= _tfx_end:
		Engine.time_scale = 1.0
		_tfx_end = 0
		_tfx_min = 1.0
		return
	var t := float(now - _tfx_start) / float(maxi(_tfx_end - _tfx_start, 1))
	var e := 0.0 if t < _tfx_hold else smoothstep(0.0, 1.0, (t - _tfx_hold) / maxf(1.0 - _tfx_hold, 0.001))
	Engine.time_scale = lerpf(_tfx_min, 1.0, e)


const PART_NAMES := {"bumper_f": "FRONT BUMPER", "bumper_r": "REAR BUMPER", "hood": "BONNET", "boot": "BOOT LID",
	"door_l": "LEFT DOOR", "door_r": "RIGHT DOOR", "plate_f": "BONNET PLATE", "plate_r": "REAR PLATE",
	"plate_l": "LEFT PLATE", "plate_rt": "RIGHT PLATE"}


func _on_part_lost(part: String, _at: Vector3, _n: Vector3) -> void:
	if state != State.PLAYING:
		return
	if hud:
		hud.part_gone(PART_NAMES.get(part, part.to_upper()))
	if audio:
		audio.play("panel_off", -1.0, randf_range(0.9, 1.1))
	camera.shake(0.25)


## Localised damage on your car (WorldState's damage model): heard, felt
## and named once – glass that gives way, a lamp, a blown tyre, a boiling
## engine. Scrapes and cracks that don't break anything stay quiet here.
func _on_player_damaged(kind: String, what: Variant, at: Vector3) -> void:
	if state != State.PLAYING:
		return
	match kind:
		"glass":
			var g: Array = what
			if float(g[1]) >= 1.0:
				if audio:
					audio.play_at("glass", at, -4.0)
				Settings.haptic(30, 0.45)
		"lamp":
			if audio:
				audio.play_at("glass", at, -14.0)
		"tyre":
			if audio:
				audio.play("tyre_pop", -2.0)
			if hud:
				hud.notice("TYRE BLOWN")
			camera.shake(0.3)
			Settings.haptic(70, 0.85)
		"overheat":
			if hud:
				hud.notice("ENGINE OVERHEATING")
			Settings.haptic(40, 0.4)
		"rollover":
			if hud:
				hud.notice("ROLLOVER!")
			camera.shake(0.5)
			Settings.haptic(90, 1.0)


func _on_repaired(_at: Vector3) -> void:
	if state != State.PLAYING:
		return
	score.award("REPAIRED", 250.0, false)
	if audio:
		audio.play("repair", 0.0)
	if hud:
		hud.flash(UiStyle.GREEN, 0.35)
	Settings.haptic(60, 0.6)


func _on_cash_drop(_at: Vector3) -> void:
	if state != State.PLAYING:
		return
	drop_cash += DROP_CASH
	score.award("CASH DROP +$%d" % DROP_CASH, DROP_POINTS, true)
	if audio:
		audio.play("repair", 0.0)
	if hud:
		hud.flash(RepairPickups.GOLD, 0.3)
	Settings.haptic(50, 0.5)


## A getaway gate made in time: streak up, the multiplier with it.
func _on_gate_reached(n: int, streak: int, at: Vector3, heat_drop: bool) -> void:
	if state != State.PLAYING:
		return
	score.checkpoints = n
	score.best_streak = maxi(score.best_streak, streak)
	score.award("GETAWAY GATE  ×%.2f" % getaway.multiplier(), 500.0 + 250.0 * mini(streak, 8))
	if heat_drop:
		hud.notice("HEAT SHAKEN  ·  THEY'VE LOST YOU")
		if audio:
			audio.event_chime(3000)
	hud.flash(Getaway.COL, 0.3)
	camera.punch(-4.0)
	if fx:
		fx.impact(at + Vector3.UP, Vector3.UP, 10.0, Getaway.COL)
	if audio:
		audio.play("repair", 0.0, 1.25)
	Settings.haptic(70, 0.7)


func _on_gate_missed(lost: int) -> void:
	if state != State.PLAYING:
		return
	hud.notice("GATE MISSED" + ("  ·  STREAK x%d LOST" % lost if lost > 0 else ""))


func _physics_process(dt: float) -> void:
	Prof.begin("game")
	_time += dt
	RenderingServer.global_shader_parameter_set(&"player_pos", player.global_position)
	if bot:
		_drive_bot(dt)
	if fx:
		var list: Array = [player]
		for u in director.units:
			if u.car:
				list.append(u.car)
		list.append_array(civilians.active_cars())
		if wrecks:
			list.append_array(wrecks.cars())
		if arena:
			list.append_array(arena.alive)
		if tourney:
			for rc: Tournament.Racer in tourney.racers:
				if rc.car != player and not rc.parked and rc.state != "out":
					list.append(rc.car)
		fx.cars = list
		props.cars = list
	if args.has("trace") and Engine.get_physics_frames() % 30 == 0:
		var hits := []
		for i in 4:
			hits.append(player.wheel_contact(i))
		if not args.has("quiet"): print("TRACE t=%.1f pos=%s v=%.0f km/h on=%d thr=%.2f brk=%.2f steer=%.2f hits=%s ground=%.2f" % [_time,
			player.global_position.snapped(Vector3.ONE * 0.01), player.speed * 3.6, player.wheels_on_ground,
			player.throttle, player.brake, player.steer, hits, layout.ground_y(player.global_position.x, player.global_position.z)])
		if Engine.get_physics_frames() % 120 == 0:
			var states := {}
			for u in director.units:
				states[u.state + ("*" if u.car else "")] = states.get(u.state + ("*" if u.car else ""), 0) + 1
			if arena:
				print("ARENA t=%.1f left=%d ko=%d running=%s pos=%s on=%s" % [arena.time, arena.alive.size(), arena.knockouts(player),
					arena.running, player.global_position.snapped(Vector3.ONE), arena.on_surface(player.global_position)])
			print("PURSUIT t=%.0f heat=%d alive=%d cars=%d bust=%.2f score=%d chain=%.1f near=%d wrecked=%d rb=%d civ=%d hp=%.2f %s" % [
				director.time, director.heat, director.alive_count(), director.physical_count(), director.bust, score.score,
				score.chain, score.near_misses, director.stats["wrecked"], director.roadblocks.size(), civilians.active_cars().size(),
				player.health, states])
	if state == State.PLAYING and arena:
		if arena.countdown > 0.0:
			input.enabled = false
			_held = true
		elif _held:
			# GO: hand the car over, camera back behind it.
			_held = false
			input.enabled = not args.has("bot")
			if not args.has("view"):
				camera.chase()
				camera.set_target(player, false)
	if tourney:
		# The tournament hands the wheel over (and back) and recovers the car.
		input.enabled = state == State.PLAYING and tourney.player_driving()
	elif state == State.PLAYING and arena:
		# Battles: no lanes to snap to, just back on the wheels where it is.
		if player.upside_time > 2.0 or Input.is_action_just_pressed("recover"):
			if arena.on_surface(player.global_position, 0.0):
				arena.right_car(player)
	elif state == State.PLAYING or state == State.MENU:
		if player.upside_time > 6.0 or (Input.is_action_just_pressed("recover") and state == State.PLAYING):
			recover_player()
		elif player.stuck_time > 3.5 and not player.disabled and director.bust < 0.05:
			recover_player()
		elif player.water_t > 1.4:
			# Into the river / the sea: back onto the nearest dry road.
			recover_player()
			if hud and state == State.PLAYING:
				hud.notice("FISHED OUT OF THE WATER")
	if state == State.PLAYING and Input.is_action_just_pressed("pause") and Engine.get_process_frames() - _resumed_frame > 1:
		pause()
	if state == State.MENU and bot and player.disabled:
		quit_to_menu()
	if _bust_t >= 0.0:
		_bust_t += dt / maxf(Engine.time_scale, 0.01)
		if _bust_t > 3.2 and Engine.time_scale < 1.0:
			Engine.time_scale = 1.0
			hud.visible = false
			if menus:
				menus.show_results(last_result)
	Prof.end("game")


## The end cinematic (BUSTED / battle result) can be skipped with a tap, a
## click or accept once it has had a second to land: the stamp and the slow
## motion read, but nobody waits through it on their twentieth retry.
func _unhandled_input(event: InputEvent) -> void:
	if _bust_t < 0.9 or Engine.time_scale >= 1.0:
		return
	var tap: bool = (event is InputEventScreenTouch and event.pressed) \
		or (event is InputEventMouseButton and event.pressed) \
		or event.is_action_pressed("ui_accept")
	if tap:
		_bust_t = 3.2
		get_viewport().set_input_as_handled()


## Phone call, home swipe, notification centre, another window: pause the
## chase instead of letting the police bust a car nobody is driving.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_APPLICATION_FOCUS_OUT \
			or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		if state == State.PLAYING and bot == null and autopause:
			pause()
	# iOS can kill a backgrounded app without warning: flush the profile.
	if what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_WM_CLOSE_REQUEST:
		SaveData.save()


func _on_player_splash(at: Vector3, sp: float) -> void:
	if fx:
		fx.splash(Vector3(at.x, Car.WATER_Y, at.z), sp)
	if audio:
		audio.play("crash_heavy_%d" % (randi() % 3), -6.0, 0.55)
	camera.shake(0.3)
	Settings.haptic(80, 0.7)


## Puts the car back on the nearest lane facing along it (context recovery).
## Never onto a lane over water (a dry road the car can actually drive).
func recover_player() -> void:
	var near := net.nearest(player.global_position, -player.global_basis.z, 60.0, -1, true)
	if not near.is_empty() and layout.is_water(near["pos"]) and (near["pos"] as Vector3).y < Car.WATER_Y + 1.0:
		near = {}
	if near.is_empty():
		near = net.nearest(player.global_position, Vector3.ZERO, 300.0)
	if near.is_empty():
		return
	var d := net.lane_dir(near["lane"], near["s"])
	player.place(Transform3D(Basis.looking_at(d, Vector3.UP), (near["pos"] as Vector3) + Vector3.UP * 0.4), d * 8.0)
	camera.set_target(player, true)


var _kitdemo_t := 0.0


func _drive_bot(dt: float) -> void:
	_bot_t -= dt
	if args.has("kitdemo") and kit:
		# Captures only: NOS in bursts, the dropper and hydraulics in turn.
		_kitdemo_t += dt
		player.nitro = fmod(_kitdemo_t, 4.0) < 2.2
		if fmod(_kitdemo_t, 3.0) < dt:
			if kit.has_drop() and kit.charges == 0:
				kit.charges = kit.max_charges
			if not kit.drop():
				kit.jump()
	var style := str(args.get("style", ""))
	_style_t -= dt
	var u_turn := style == "erratic" and _style_t <= 0.0 and state == State.PLAYING
	if u_turn:
		_style_t = rng.randf_range(7.0, 12.0)
	if style == "looper" and _loop_pts.is_empty():
		var o := player.global_position
		for k in 4:
			var a := TAU * k / 4.0
			_loop_pts.append(o + Vector3(cos(a), 0.0, sin(a)) * 170.0)
	if style == "looper" and (_loop_pts[_loop_i] as Vector3).distance_to(player.global_position) < 70.0:
		_loop_i = (_loop_i + 1) % _loop_pts.size()
		_bot_t = 0.0
	if u_turn or _bot_t <= 0.0 or (bot.remaining() < 15 and _bot_t < 5.0):
		_bot_t = 1.5
		# (Erratic: now and then turn round and go back the way it came.)
		var near := net.nearest(player.global_position, player.global_basis.z if u_turn else -player.global_basis.z, 40.0)
		if not near.is_empty():
			# Evade like a player would: of a few onward routes, take the one
			# that ends furthest from the police and stays straightest.
			var cops: Array = []
			for u in director.units:
				if u.alive():
					cops.append(u.world_pos())
			var best := PackedVector3Array()
			var best_s := -INF
			for k in 5:
				var path := net.wander(near["lane"], near["s"], 320.0, rng, 0.8 if style == "erratic" else 0.45)
				if path.size() < 4:
					continue
				var end := path[-1]
				var sc := 0.0
				for c in cops:
					sc += minf((c as Vector3).distance_to(end), 400.0) * 0.01
					sc -= 4.0 if (c as Vector3).distance_to(path[mini(12, path.size() - 1)]) < 25.0 else 0.0
				var turn := 0.0
				for i in range(2, path.size() - 2, 4):
					turn += absf((path[i] - path[i - 2]).normalized().angle_to(path[i + 2] - path[i]))
				sc -= turn * 0.6
				if style == "looper":
					# Round the same few blocks, whatever the police do.
					sc = -end.distance_to(_loop_pts[_loop_i])
				elif style == "drifter":
					sc += turn * 1.2   # (likes corners)
				if sc > best_s:
					best_s = sc
					best = path
			if not best.is_empty():
				bot.set_path(best)
	bot.skill = 0.95 if state == State.PLAYING else 0.88
	bot.direct_target = Vector3.INF
	bot.ram = false
	bot.speed_cap = 999.0
	bot.push_cars = style != "casual"
	match style:
		"casual":
			bot.skill = 0.86
			bot.speed_cap = 21.0
		"slow":
			bot.speed_cap = 6.0
		"drifter":
			bot.use_handbrake = true   # (a handbrake dab on a tight turn starts a held drift)
		"rammer":
			# Goes for any police car close in front of it.
			var fwd := -player.global_basis.z
			var best_d := 38.0
			for u in director.units:
				if u.car and u.alive():
					var to: Vector3 = u.car.global_position - player.global_position
					var dd := to.length()
					if dd < best_d and to.normalized().dot(fwd) > 0.35:
						best_d = dd
						bot.direct_target = u.car.global_position
						bot.direct_vel = u.car.linear_velocity
						bot.ram = true
	bot.update(dt, get_world_3d().direct_space_state)
	if OS.has_environment("NS_BOTTRACE") and Engine.get_physics_frames() % 60 == 0:
		print("BOTTRACE t %.0f spd %.1f tgt %.1f safe %.1f whisk %s rem %d stuck %.1f rev %.1f thr %.2f brk %.2f hb %s police<15 %d bust %.2f" % [_time, player.speed, bot.target_speed, bot._safe_v, bot._whisk, bot.remaining(), player.stuck_time, bot._reverse_t, player.throttle, player.brake, player.handbrake, director.nearby_police(player.global_position, 15.0), director._shadow_bust])
	if style == "nos" and state == State.PLAYING:
		player.nitro = absf(player.steer) < 0.25 and player.speed > 12.0 and player.nitro_amount > 0.12


var _selftest_start := Vector3.INF
var _bench: Array = []          # [process ms, physics ms, physical cars, units]
var _bench_wall := 0
var _web_t := 0.0


## Web test hook: publishes the game state as window.__ns (debug builds or
## ?debug=1 only) so tools/web/web_test.mjs can drive the real build.
func _publish_web(dt: float) -> void:
	_web_t -= dt
	if _web_t > 0.0:
		return
	_web_t = 0.25
	var st := {
		"state": ["menu", "playing", "paused", "busted", "garage"][state],
		"screen": menus.current if menus else "",
		"speed": player.speed * 3.6, "steer": player.steer, "brake": player.brake, "throttle": player.throttle, "handbrake": player.handbrake,
		"heat": director.heat, "police": director.alive_count(), "cars": director.physical_count(),
		"score": score.score, "time": score.time, "bust": director.bust, "touch": touch.visible,
		"fps": Engine.get_frames_per_second(), "mode": mode,
	}
	if arena:
		st["arena_left"] = arena.alive.size()
		st["arena_ko"] = arena.knockouts(player)
	if menus and menus.has_method("button_centres"):
		st["buttons"] = menus.button_centres()
	st["touch_buttons"] = touch.button_centres()
	JavaScriptBridge.eval("window.__ns = %s;" % JSON.stringify(st), true)


func _process(_dt: float) -> void:
	_update_time_fx()
	if args.has("stick") and state == State.PLAYING and touch.visible and _time > 1.0 and not _stick_demo:
		# Captures: hold the smart stick at an offset (--stick=dx,dy in px).
		_stick_demo = true
		var o := str(args["stick"]).split(",")
		var h := touch.stick_home()
		var to_win := get_viewport().get_final_transform()
		var ev := InputEventScreenTouch.new()
		ev.index = 7
		ev.position = to_win * h
		ev.pressed = true
		Input.parse_input_event(ev)
		var dr := InputEventScreenDrag.new()
		dr.index = 7
		dr.position = to_win * (h + Vector2(float(o[0]), float(o[1] if o.size() > 1 else "0")))
		Input.parse_input_event(dr)
	if OS.has_feature("web") and (OS.is_debug_build() or args.has("debug")):
		_publish_web(_dt)
	if args.has("memlog"):
		_memlog()
	if args.has("selftest"):
		if _selftest_start == Vector3.INF and _time > 0.5:
			_selftest_start = player.global_position
		if _time > 12.0:
			var moved := player.global_position.distance_to(_selftest_start)
			var ok := moved > 40.0 and director.alive_count() > 0 and civilians.active_cars().size() > 0
			print("SELFTEST moved %.0f m, %d police, %d civilians, score %d: %s" % [moved, director.alive_count(),
				civilians.active_cars().size(), score.score, "OK" if ok else "FAIL"])
			get_tree().quit(0 if ok else 1)
			return
	if args.has("bench"):
		# Wall-clock cost of each whole frame (headless --fixed-fps runs flat
		# out, so this is the CPU time of script + physics + audio + UI).
		var now := Time.get_ticks_usec()
		var top := Prof.top_since_last()
		if _bench_wall > 0 and _time > 3.0 and (now - _bench_wall) > 60000:
			print("SPIKE %.1fs %.0f ms: %s" % [_time, (now - _bench_wall) / 1000.0, top if top != "" else "(unprofiled)"])
		if _bench_wall > 0 and _time > 3.0:
			_bench.append([(now - _bench_wall) / 1000.0, Prof.frame_ms(), director.physical_count(), director.alive_count(),
				Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
				Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME), _time])
		_bench_wall = now
	if _quit_after > 0.0 and _time >= _quit_after:
		if args.has("bench"):
			_bench_report()
		get_tree().quit()
	if not _shots.is_empty() and _time >= float(_shots[0]):
		var t: float = _shots.pop_front()
		_capture(t)


## --memlog=N: memory and object counts every N seconds of wall time (soak
## tests, mode-transition leaks). One line, grep "MEMLOG".
var _memlog_next := 0.0
func _memlog() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if now < _memlog_next:
		return
	_memlog_next = now + maxf(float(args.get("memlog", "10")), 0.5)
	print("MEMLOG t %.0f s  game %.0f s  mode %s  static %.1f MB  video %.1f MB  tex %.1f MB  objects %d  nodes %d  resources %d  orphans %d" % [now, _time, mode,
		Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0, Performance.get_monitor(Performance.OBJECT_COUNT),
		Performance.get_monitor(Performance.OBJECT_NODE_COUNT), Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT),
		Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)])
	if args.has("memdetail"):
		# Where the vehicle memory sits: per-car working copies (deformed
		# bodies), the shared per-model caches, kit rest data, texture bakes.
		var cvs := get_tree().root.find_children("*", "CarVisual", true, false)
		var deformed := 0
		var own_v := 0
		for cv: CarVisual in cvs:
			if cv._deformed:
				deformed += 1
				for arr: Array in cv._arrays:
					own_v += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		var cache_v := 0
		for k in CarVisual._dent_cache:
			for arr: Array in CarVisual._dent_cache[k]["arrays"]:
				cache_v += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		print("MEMDETAIL cars %d deformed %d own_verts %dk dent_cache %d bodies %dk verts  mesh_cache %d  kit_rest %d  tex_bakes %d  tex %d  mats %d" % [
			cvs.size(), deformed, own_v / 1000, CarVisual._dent_cache.size(), cache_v / 1000, CarVisual._mesh_cache.size(),
			KitDamage._rest.size(), VehicleTex._bakes.size(), VehicleTex._tex.size(), VehicleTex._mats.size()])


## CPU cost of the simulation (this machine): averages, 95th percentile and
## worst frame of script/physics time, with the pursuit size it handled.
func _bench_report() -> void:
	if _bench.is_empty():
		return
	for col in [0, 1]:
		var v: Array = _bench.map(func(r): return r[col])
		v.sort()
		var avg: float = v.reduce(func(a, b): return a + b, 0.0) / v.size()
		print("BENCH %s ms: avg %.2f  p50 %.2f  p95 %.2f  p99 %.2f  p99.9 %.2f  max %.2f" % [["frame (wall)", "scripts (profiled)"][col], avg,
			v[v.size() / 2], v[int(v.size() * 0.95)], v[int(v.size() * 0.99)], v[mini(int(v.size() * 0.999), v.size() - 1)], v[-1]])
		if col == 0:
			# Frame pacing against the device budgets (on this CPU: a ceiling,
			# not a phone number) and the 1 % / 0.1 % lows.
			var n16 := v.filter(func(x): return x > 16.67).size()
			var n33 := v.filter(func(x): return x > 33.33).size()
			var lo1: Array = v.slice(int(v.size() * 0.99))
			var lo01: Array = v.slice(int(v.size() * 0.999))
			print("BENCH pacing: %.1f%% frames > 16.67 ms, %.2f%% > 33.33 ms, 1%% low %.1f fps, 0.1%% low %.1f fps" % [100.0 * n16 / v.size(), 100.0 * n33 / v.size(),
				1000.0 / (lo1.reduce(func(a, b): return a + b, 0.0) / maxf(lo1.size(), 1)), 1000.0 / (lo01.reduce(func(a, b): return a + b, 0.0) / maxf(lo01.size(), 1))])
	var walls: Array = _bench.map(func(r): return r[0])
	walls.sort()
	var med: float = walls[walls.size() / 2]
	var spikes := _bench.filter(func(r): return r[0] > maxf(med * 2.5, 33.4)).size()
	var big := _bench.filter(func(r): return r[0] > 100.0).size()
	var dc: Array = _bench.map(func(r): return r[4])
	var prm: Array = _bench.map(func(r): return r[5])
	var dcs: float = dc.reduce(func(a, b): return a + b, 0.0) / dc.size()
	var prs: float = prm.reduce(func(a, b): return a + b, 0.0) / prm.size()
	print("BENCH spikes: %d frames > max(2.5x median, 33 ms), %d > 100 ms (median %.1f ms)" % [spikes, big, med])
	print("BENCH render: draw calls avg %.0f max %.0f, primitives avg %.0fk max %.0fk, video mem %.0f MB, texture mem %.0f MB, static mem %.0f MB" % [dcs, dc.max(), prs / 1000.0, prm.max() / 1000.0,
		Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0, Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0])
	# Worst windows (2 s) of wall time, to find where the hitches cluster.
	var worst := []
	for r in _bench:
		if r[0] > maxf(med * 2.5, 33.4):
			worst.append("%.1fs:%.0fms" % [r[6], r[0]])
	print("BENCH spike times: %s" % [" ".join(worst.slice(0, 30))])
	var cars: Array = _bench.map(func(r): return r[2])
	var units: Array = _bench.map(func(r): return r[3])
	print("BENCH physics3d: active %d  pairs %d  islands %d" % [Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS),
		Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS), Performance.get_monitor(Performance.PHYSICS_3D_ISLAND_COUNT)])
	print("BENCH pursuit: physical cars max %d, units max %d, heat %d, frames %d, wrecked %d" % [cars.max(), units.max(),
		director.heat, _bench.size(), director.stats["wrecked"]])
	var pr: Dictionary = director.pressure
	var n := maxf(float(pr["samples"]), 1.0)
	print("BENCH pressure: windshield %.0f%% of the time, police ahead %.1f / behind %.1f / side %.1f (avg within 150 m), first close contact from ahead %d, from behind %d" % [
		100.0 * pr["windshield"] / n, pr["ahead"] / n, pr["behind"] / n, pr["side"] / n, pr["close_ahead"], pr["close_behind"]])
	if director.get("ambush") != null:
		print("BENCH ambush: %s  not staged: %s" % [director.ambush.stats, director.ambush.fails])
	var cb: Dictionary = director.combat
	var ct := maxf(float(cb["time"]), 1.0)
	print("BENCH police: first bust %.0f s  would-bust %d  contacts %d (%.1f/min)  touches %d (fast %d)  spins %d  pits %d  police self-wrecks %d  wrecked by player %d  within 25 m %.0f%%  nearest avg %.0f m  hit by %s  states %s" % [
		float(cb.get("first_bust_t", -1.0)), int(cb.get("would_bust", 0)), cb["contacts"], float(cb["contacts"]) / ct * 60.0, int(cb.get("touches", 0)), int(cb.get("fast_touches", 0)),
		cb["spins"], cb["pits"], cb["self_wrecks"], cb["player_wrecks"], 100.0 * float(cb["near_t"]) / ct,
		float(cb["nearest_sum"]) / maxf(float(cb["nearest_n"]), 1.0), cb.get("hit_by", {}), cb.get("states", {})])
	if director.get("intel") != null:
		print("BENCH intel: %s  tactics %s" % [director.intel.report(), director.tactic_stats])
	# The run itself (pursuit audit: every car, every district, long chases).
	var sm: Dictionary = score.summary()
	print("BENCH run: car %s start %s  time %.0f s  score %d  heat %d  health %.2f  panels off %d  rolls %d  wrecked %d  near misses %d  top %d km/h  dist %.1f km  bust peak %.2f  touches %d (fast %d)" % [
		car_id, str(args.get("start", SaveData.data.get("start", "downtown"))), float(sm.get("time", 0.0)), int(sm.get("score", 0)), director.heat,
		player.health, player.parts_lost(), player.rolls, director.stats["wrecked"], int(sm.get("near_misses", 0)),
		int(float(sm.get("top_speed", 0.0)) * 3.6), float(sm.get("distance", 0.0)) / 1000.0, float(director.combat.get("bust_peak", 0.0)),
		int(director.combat.get("touches", 0)), int(director.combat.get("fast_touches", 0))])
	Prof.report(Engine.get_physics_frames())


func _capture(t: float) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := _shot_path.get_basename() + "_%d.png" % int(round(t * 10.0))
	img.save_png(path)
	print("SCREENSHOT %s  speed %.0f km/h  pos %s" % [path, player.speed * 3.6, player.global_position.snapped(Vector3.ONE)])
	if _shots.is_empty():
		get_tree().quit()
