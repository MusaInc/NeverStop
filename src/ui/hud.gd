class_name Hud
extends Control
## In-run HUD (NEVER STOP identity, 2026-12). Motorsport instruments in the
## corners, inside the safe area; black plates, silver figures, one red.
## Police information keeps police blue. Nothing sits over the road ahead.
##   top-left   survival time; PURSUIT plate: heat level, a segmented
##              intensity bar, units; the ONE contract nearest done
##   top-centre score, chain multiplier and its timer, best-score pace,
##              short call-outs
##   top-right  minimap (police dots, roadblocks, helicopter)
##   bottom-centre speedometer: segmented arc, big italic figure, gear plate,
##              NOS arc inside, body bar + panel diagram, repair pointer
##   edges      intensity: a red/blue pulse at the screen edges as pressure
##              rises (heat, units close, bust meter); a red edge on damage
##   centre     bust meter (only while it fills), warnings
## Readable with the sound off: every warning is on screen.
## Drawn immediate-mode (one control, no node soup).

var game: Node
var player: Car
var director: PursuitDirector
var score: ScoreKeeper
var minimap: Minimap
var contracts: Contracts
var kit: BattleKit
var repairs: RepairPickups
var cash_drops: RepairPickups
var getaway: Getaway
var arena: Arena                 # set during a battle (Sky Arena / Rooftop Rumble)
var touch_mode := false
## First-run coach: one prompt at a time until the player has done it.
var _coach: Array = []           # [text_touch, text_keys, kind, need]
var _coach_i := -1
var _coach_t := 0.0
var _coach_hold := 0.0
var _coach_steer_l := false
var _coach_steer_r := false
var _done_pop := ""
var _done_pop_t := 0.0
var _events: Array = []          # [text, points, chain, age]
var _radio := ""
var _radio_t := 0.0
var _warn := ""
var _warn_t := 0.0
var _flash := 0.0
var _flash_col := UiStyle.RED
var _heat_pulse := 0.0
var _shown_score := 0.0
var _best := 0
var _beat_best_t := -1.0         # >0 while NEW BEST flashes
var _intensity := 0.0            # 0..1 smoothed pursuit pressure (edge pulse)
var _hit_edge := 0.0             # red edge after a hit
var _card := ["", ""]            # run intro card: title, sub
var _card_t := -1.0
var _stamp := ""                 # BUSTED / CHAMPION: slams in over the end of a run
var _stamp_col := UiStyle.RED
var _stamp_t := -1.0
var _safe := Rect2()
var perf := false
var _perf_t := 0.0
var _perf_text := ""
## Developer counters (draws, police) only in debug builds or with --perf.
var _perf_dev := OS.is_debug_build() or "--perf" in OS.get_cmdline_user_args()


func _ready() -> void:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_IGNORE
	minimap = Minimap.new()
	minimap.size = Vector2(168, 168)
	add_child(minimap)
	perf = Settings.show_perf


func bind(p_game: Node, p_player: Car, p_director: PursuitDirector, p_score: ScoreKeeper) -> void:
	game = p_game
	player = p_player
	director = p_director
	score = p_score
	minimap.player = player
	_best = int(SaveData.data.get("best_score", 0))
	score.event.connect(func(label, pts, chain): _event(label, pts, chain))
	score.chain_broken.connect(func(): _event("CHAIN BROKEN", 0, 1.0))
	director.radio.connect(func(t): _radio = t; _radio_t = 5.5)
	director.heat_changed.connect(func(h):
		_heat_pulse = 1.0
		if h > 1:
			_warning("HEAT %d" % h))
	director.roadblock_spawned.connect(func(_p): _warning("ROADBLOCK AHEAD"))
	director.ambush_launched.connect(_on_ambush)
	director.spiked.connect(func(): _warning("TYRES SPIKED"); flash(UiStyle.RED))


## A forward interception launched: one short banner naming what's coming
## and from where (the chevrons then track it, see _draw_threats).
func _on_ambush(kind: String, pos: Vector3, _at: Vector3) -> void:
	if player == null:
		return
	var d := pos - player.global_position
	d.y = 0.0
	var f := -player.global_basis.z
	f.y = 0.0
	var side := ""
	if d.length() > 1.0 and f.length() > 0.1:
		var a := f.normalized().signed_angle_to(d.normalized(), Vector3.UP)  # + = left
		side = "AHEAD" if absf(a) < 0.45 else ("LEFT" if a > 0.0 else "RIGHT")
	var t: String = {"cutoff": "CUT-OFF", "pullout": "UNIT PULLING OUT", "tbone": "INTERCEPTOR", "oncoming": "HEAD-ON"}.get(kind, "INTERCEPTOR")
	_warning("%s %s" % [t, side] if side != "" and side != "AHEAD" else "%s AHEAD" % t)


## A panel came off the player's car.
func part_gone(name: String) -> void:
	_event(name + " GONE", 0, 1.0)


## The run's title card: slides in left of centre, holds, slides out (2.6 s).
func intro_card(title: String, sub: String) -> void:
	_card = [title, sub]
	_card_t = 0.0


func end_presentation() -> void:
	_stamp_t = -1.0
	_card_t = -1.0
	_beat_best_t = -1.0
	_best = int(SaveData.data.get("best_score", 0))


## End of a run: a word slams onto the screen (the cinematic plays behind it).
func stamp(text: String, col := UiStyle.RED) -> void:
	_stamp = text
	_stamp_col = col
	_stamp_t = 0.0


func notice(text: String) -> void:
	_event(text, 0, 1.0)


func contract_done(c: Dictionary) -> void:
	_done_pop = "CONTRACT COMPLETE  +$%d" % int(c["cash"])
	_done_pop_t = 2.0


func start_coach(on: bool) -> void:
	_coach.clear()
	_coach_i = -1
	if not on:
		return
	if Settings.accelerate != "auto":
		_coach.append(["Hold your right thumb down to drive" if Settings.right_mode == "stick" else "Hold GAS to drive", "Hold W / ↑ (or RT) to drive", "gas", 1.0])
	_coach.append(["Slide your left thumb to steer", "Steer with A / D (or ← →)", "steer", 0.0])
	_coach.append(["Drag the right thumb DOWN to brake · keep it there to reverse" if Settings.right_mode == "stick" else "BRAKE to slow down · hold it when stopped to reverse", "S / ↓ to brake · hold it when stopped to reverse", "brake", 0.35])
	_coach.append(["Drag the right thumb SIDEWAYS through a corner to drift" if Settings.right_mode == "stick" else "Hold DRIFT through a corner to slide", "Hold SPACE through a corner to drift", "drift", 0.5])
	_coach.append(["They will catch you. Survive as long as you can.", "They will catch you. Survive as long as you can.", "wait", 4.0])
	_coach.append(["Contracts (left) pay extra cash. Go!", "Contracts (left) pay extra cash. Go!", "wait", 4.0])
	_coach_i = 0
	_coach_t = 0.0
	_coach_hold = 0.0
	_coach_steer_l = false
	_coach_steer_r = false


func _coach_update(dt: float) -> void:
	if _coach_i < 0 or _coach_i >= _coach.size() or player == null:
		return
	_coach_t += dt
	var step: Array = _coach[_coach_i]
	var ok := false
	match step[2]:
		"gas":
			_coach_hold = _coach_hold + dt if player.throttle > 0.5 else 0.0
			ok = _coach_hold >= float(step[3])
		"steer":
			if player.steer > 0.35:
				_coach_steer_r = true
			if player.steer < -0.35:
				_coach_steer_l = true
			ok = _coach_steer_l and _coach_steer_r
		"brake":
			_coach_hold = _coach_hold + dt if player.brake > 0.5 else 0.0
			ok = _coach_hold >= float(step[3])
		"drift":
			_coach_hold = _coach_hold + dt if player.handbrake else 0.0
			ok = _coach_hold >= float(step[3])
		"wait":
			ok = _coach_t >= float(step[3])
	# Never nag: every prompt gives up after a while.
	if ok or _coach_t > 25.0:
		_coach_i += 1
		_coach_t = 0.0
		_coach_hold = 0.0
		if _coach_i >= _coach.size():
			_coach_i = -1
			SaveData.data["tutorial_done"] = true
			SaveData.save()


func _draw_coach(vp: Vector2) -> void:
	if _coach_i < 0 or _coach_i >= _coach.size():
		return
	var step: Array = _coach[_coach_i]
	var t: String = step[0] if touch_mode else step[1]
	var a := clampf(_coach_t * 3.0, 0.0, 1.0)
	var size := 22
	var w := UiStyle.text_width(t, size, "bold")
	# Above the horizon (skyline), under the dispatch line: at 0.44 it sat on
	# the road just ahead of the car, over the traffic you must read.
	var y := vp.y * 0.27
	var r := Rect2(vp.x * 0.5 - w * 0.5 - 30, y - 32, w + 60, 46)
	UiStyle.slant(self, r, Color(UiStyle.BLACK, 0.78 * a), 0.2)
	UiStyle.slant(self, Rect2(r.position.x - 2, r.position.y, 8, r.size.y), Color(UiStyle.RED, a), 0.2)
	draw_rect(Rect2(r.position.x + 14, r.end.y - 3, (r.size.x - 28) * float(_coach_i + 1) / _coach.size(), 2), Color(UiStyle.RED_HOT, a))
	var step_t := "%d / %d" % [_coach_i + 1, _coach.size()]
	UiStyle.text(self, Vector2(r.position.x + 14, r.position.y - 6), "TUTORIAL  " + step_t, 10, Color(UiStyle.DIM, a), "caps")
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y), t, size, Color(UiStyle.WHITE, a), "bold")
	if step[2] == "steer":
		var l := "◀ " + ("✓" if _coach_steer_l else "·") + "      " + ("✓" if _coach_steer_r else "·") + " ▶"
		var lw := UiStyle.text_width(l, 18, "black")
		UiStyle.text(self, Vector2(vp.x * 0.5 - lw * 0.5, y + 40), l, 18, Color(UiStyle.RED_HOT, a), "display")


func _draw_contracts(s: Rect2) -> void:
	if contracts == null or not contracts.running or contracts.active.is_empty():
		return
	# One contract at a time: the one nearest to done (or the one that just
	# moved). The full list lives in the pause menu – three cards down the
	# left edge were the busiest part of the screen.
	var best: Dictionary = contracts.active[0]
	for c in contracts.active:
		if float(c["flash"]) > float(best["flash"]) or (float(best["flash"]) <= 0.0 and float(c["progress"]) > float(best["progress"])):
			best = c
	var x := s.position.x + (62.0 if touch_mode else 0.0)
	var y := s.position.y + 104.0
	var f: float = best["flash"]
	var label := str(best["label"])
	var lw := UiStyle.text_width(label, 13, "bold")
	var cash := "$%s" % UiStyle.thousands(int(best["cash"]))
	var cw2 := UiStyle.text_width(cash, 13, "display")
	var w := maxf(lw + cw2 + 40.0, 170.0)
	var bg := Color(UiStyle.RED, 0.5 * f) if f > 0.0 else Color(UiStyle.BLACK, 0.85 if Settings.high_contrast_hud else 0.5)
	UiStyle.slant(self, Rect2(x, y, w, 30), bg, 0.2)
	UiStyle.slant(self, Rect2(x, y, 4, 30), UiStyle.RED, 0.2)
	UiStyle.text(self, Vector2(x + 12, y + 19), label, 13, UiStyle.WHITE, "bold")
	UiStyle.text(self, Vector2(x + w - cw2 - 12, y + 19), cash, 13, UiStyle.SILVER, "display")
	var k: float = best["progress"]
	draw_rect(Rect2(x + 10, y + 25, w - 24, 2), Color(1, 1, 1, 0.12))
	draw_rect(Rect2(x + 10, y + 25, (w - 24) * k, 2), UiStyle.RED_HOT)
	if contracts.active.size() > 1:
		UiStyle.text(self, Vector2(x + 4, y + 46), "+%d MORE IN PAUSE" % (contracts.active.size() - 1), 10, Color(UiStyle.WHITE, 0.4), "caps")


func flash(c: Color, amount := 0.35) -> void:
	_flash = maxf(_flash, amount)
	_flash_col = c
	if c == UiStyle.RED:
		_hit_edge = maxf(_hit_edge, amount * 1.6)


func _event(label: String, pts: int, chain: float) -> void:
	_events.push_front([label, pts, chain, 0.0])
	while _events.size() > 4:
		_events.pop_back()


func _warning(t: String) -> void:
	_warn = t
	_warn_t = 2.6


var _safe_vp := Vector2.ZERO
var _safe_age := 0


func _process(dt: float) -> void:
	# Hidden (menus, garage, results): timers still run, but the marker
	# list and the pressure scan aren't built for nobody.
	var shown := is_visible_in_tree()
	# The safe area only changes with the window (rotation, Split View): ask
	# the OS when the size changes, and twice a second as a backstop.
	var vps := get_viewport_rect().size
	_safe_age += 1
	if vps != _safe_vp or _safe_age > 30:
		_safe_vp = vps
		_safe_age = 0
		_safe = _safe_rect()
	if minimap and shown:
		minimap.position = Vector2(_safe.end.x - minimap.size.x - 6.0, _safe.position.y + 6.0)
		if director:
			var ms: Array = []
			for m in director.unit_markers():
				var kind: String = m[1]
				if m[2] == "wrecked":
					kind = "wreck"
				elif m[2] == "ambush_go":
					kind = "ambush"
				elif not m[3]:
					kind = "enroute"  # no car yet: a hollow ring, not a dot
				ms.append([m[0], kind])
			for rb in director.roadblocks:
				if not rb["passed"]:
					ms.append([rb["pos"], "roadblock"])
			if director.heli:
				ms.append([director.heli.global_position, "heli"])
			if arena:
				for c in arena.alive:
					if c != player and is_instance_valid(c):
						ms.append([c.global_position, "rival"])
				if arena.powerups:
					for cp in arena.powerups.live:
						ms.append([cp["pos"], "crate_" + str(cp["kind"])])
			if repairs and repairs.active and player:
				var near := repairs.nearest(player.global_position)
				for rp in repairs.positions():
					ms.append([rp, "repair_pin" if rp == near else "repair"])
			if cash_drops and cash_drops.active:
				for cp in cash_drops.positions():
					ms.append([cp, "cash"])
			if getaway and getaway.has_target() and not arena:
				ms.append([getaway.target, "gate"])
			minimap.markers = ms
	for e in _events:
		e[3] += dt
	_events = _events.filter(func(e): return e[3] < 2.2)
	_radio_t -= dt
	if _card_t < 0.0:
		_warn_t -= dt   # (a warning waits until the run's title card has gone)
	_flash = maxf(0.0, _flash - dt * 1.6)
	_done_pop_t -= dt
	if game and game.state == 1:  # PLAYING
		_coach_update(dt)
	_heat_pulse = maxf(0.0, _heat_pulse - dt * 0.8)
	if score:
		_shown_score = lerpf(_shown_score, score.score, 1.0 - exp(-10.0 * dt))
		if _best > 0 and _beat_best_t < 0.0 and score.score > _best and score.running:
			_beat_best_t = 2.5
			Settings.haptic(40, 0.6)
		if _beat_best_t > 0.0:
			_beat_best_t = maxf(0.0001, _beat_best_t - dt) if _beat_best_t > 0.0001 else 0.0001
	# Pursuit pressure: heat, units near, the bust meter.
	var want := 0.0
	if shown and director and director.active and player:
		want = clampf((director.heat - 2) / 6.0, 0.0, 0.45) + director.bust * 0.8
		var near := 0
		var ppos := player.global_position
		for u in director.units:
			if u.car and u.state != "wrecked" and is_instance_valid(u.car) and ppos.distance_squared_to(u.car.global_position) < 1225.0:
				near += 1
		want += minf(near, 3) * 0.12
	_intensity = lerpf(_intensity, clampf(want, 0.0, 1.0), 1.0 - exp(-2.5 * dt))
	_hit_edge = maxf(0.0, _hit_edge - dt * 1.4)
	if _card_t >= 0.0:
		_card_t += dt
		if _card_t > 2.8:
			_card_t = -1.0
	if _stamp_t >= 0.0:
		_stamp_t += dt / maxf(Engine.time_scale, 0.05)
	if perf:
		_perf_t -= dt
		if _perf_t <= 0.0:
			_perf_t = 0.5
			if not _perf_dev:
				# Players (Settings > Show frame rate) see the frame rate only.
				_perf_text = "%d FPS  " % Engine.get_frames_per_second()
			else:
				_perf_text = "%d fps  %.1f ms  draws %d  cops %d/%d  " % [Engine.get_frames_per_second(),
					Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
					Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
					director.physical_count() if director else 0, director.alive_count() if director else 0]
				var gov := get_node_or_null("/root/Main/FrameGovernor") as FrameGovernor
				if gov == null:
					var found := get_tree().root.find_children("FrameGovernor", "FrameGovernor", true, false)
					gov = found[0] if found.size() > 0 else null
				if gov:
					_perf_text += "3D %d%%  AA %s%s  " % [roundi(gov.scale * 100.0), ["off", "2x", "4x", "8x"][gov.msaa],
						("  30 lock (%s)" % gov.lock_reason) if gov.pacing_locked else ""]
	queue_redraw()


func _safe_rect() -> Rect2:
	var vp := get_viewport_rect().size
	var r := Rect2(Vector2(16, 12), vp - Vector2(32, 24))
	if OS.has_feature("mobile"):
		var sa := DisplayServer.get_display_safe_area()
		var ss := DisplayServer.screen_get_size()
		if ss.x > 0 and ss.y > 0:
			var k := vp / Vector2(ss)
			var p := Vector2(sa.position) * k
			var e := Vector2(sa.end) * k
			r = Rect2(p + Vector2(10, 8), (e - p) - Vector2(20, 16))
	return r


func _draw() -> void:
	if player == null:
		return
	var vp := get_viewport_rect().size
	var s := _safe
	if _stamp_t >= 0.0:
		_draw_stamp(vp)
		return
	# Screen flash (damage, spike strip, bust).
	if _flash > 0.0:
		draw_rect(Rect2(Vector2.ZERO, vp), Color(_flash_col, _flash * 0.22))
	if game and game.get("tourney"):
		# Sky Tournament: TourneyHud has the rest; the speedo when we're driving.
		if game.tourney.player_driving():
			_draw_speed(s, vp)
		if _warn_t > 0.0:
			_draw_warning(vp)
		return
	_draw_intensity(vp)
	if Settings.high_contrast_hud:
		# Solid backing behind every readout (bright skies, glare, low vision).
		var hx := s.position.x + (62.0 if touch_mode else 0.0)
		UiStyle.slant(self, Rect2(hx - 12, s.position.y - 4, 250, 108), Color(0, 0, 0, 0.78), 0.1)
		UiStyle.slant(self, Rect2(vp.x * 0.5 - 120, s.position.y - 2, 240, 58), Color(0, 0, 0, 0.78), 0.1)
		UiStyle.slant(self, Rect2(vp.x * 0.5 - 120, s.end.y - 132, 240, 136), Color(0, 0, 0, 0.78), 0.1)
	_draw_time_heat(s)
	_draw_score(s, vp)
	_draw_speed(s, vp)
	_draw_bust(vp)
	_draw_threats(vp)
	_draw_drift(vp)
	_draw_contracts(s)
	_draw_getaway(vp)
	_draw_coach(vp)
	if arena:
		_draw_countdown(vp)
	if _done_pop_t > 0.0:
		var a3 := clampf(_done_pop_t * 2.0, 0.0, 1.0)
		var e3 := 1.0 - pow(clampf((2.0 - _done_pop_t) / 0.25, 0.0, 1.0) - 1.0, 2.0)
		var w3 := UiStyle.text_width(_done_pop, 20, "display")
		var y3 := vp.y * 0.36
		var r3 := Rect2(vp.x * 0.5 - w3 * 0.5 - 28, y3 - 28, (w3 + 56) * e3, 40)
		UiStyle.slant(self, r3, Color(UiStyle.RED, 0.94 * a3), 0.3)
		if e3 > 0.95:
			UiStyle.text(self, Vector2(vp.x * 0.5 - w3 * 0.5, y3), _done_pop, 20, Color(UiStyle.WHITE, a3), "display")
	if _warn_t > 0.0 and _card_t < 0.0:
		_draw_warning(vp)
	if _radio_t > 0.0 and _radio != "":
		var a2 := clampf(_radio_t, 0.0, 1.0)
		var w2 := UiStyle.text_width(_radio, 13, "semibold")
		var tw := UiStyle.text_width("DISPATCH", 10, "caps")
		var rx := vp.x * 0.5 - (w2 + tw + 14.0) * 0.5
		# Stacked above the repair line, which sits clear of the speedometer
		# (both used to crowd its arc over the car); a dark plate so it reads
		# over a bright car or road.
		var ry2 := s.end.y - 58.0 - 52.0 - 34.0 - 26.0
		UiStyle.slant(self, Rect2(rx - 16, ry2 - 15, w2 + tw + 36.0, 21), Color(0, 0, 0, 0.42 * a2), 0.3)
		UiStyle.slant(self, Rect2(rx - 8, ry2 - 12, 4, 15), Color(UiStyle.BLUE, a2), 0.3)
		UiStyle.text(self, Vector2(rx, ry2), "DISPATCH", 10, Color(UiStyle.BLUE.lightened(0.35), 0.95 * a2), "caps")
		UiStyle.text(self, Vector2(rx + tw + 14.0, ry2), _radio, 13, Color(0.84, 0.88, 0.95, 0.85 * a2), "semibold")
	if _card_t >= 0.0:
		_draw_card(vp)
	if perf:
		UiStyle.text(self, Vector2(s.position.x, s.end.y - 4), _perf_text, 13, UiStyle.DIM, "semibold")


func _draw_card(vp: Vector2) -> void:
	var t := _card_t
	var inn := 1.0 - pow(1.0 - clampf(t / 0.35, 0.0, 1.0), 3.0)
	var out := clampf((t - 2.3) / 0.4, 0.0, 1.0)
	var a := inn * (1.0 - out)
	var x := vp.x * 0.5 - 220.0 + (1.0 - inn) * -60.0 + out * 80.0
	var y := vp.y * 0.36
	var tw := UiStyle.text_width(_card[0], 46, "display")
	UiStyle.slant(self, Rect2(x - 26, y - 48, tw + 90, 62), Color(UiStyle.BLACK, 0.72 * a), 0.3)
	UiStyle.slant(self, Rect2(x - 34, y - 48, 10, 62), Color(UiStyle.RED, a), 0.3)
	UiStyle.text(self, Vector2(x, y), _card[0], 46, Color(UiStyle.WHITE, a), "display")
	UiStyle.rule(self, Vector2(x - 10, y + 16), (tw + 80) * clampf((t - 0.2) / 0.4, 0.0, 1.0), Color(UiStyle.RED, a), 2.0)
	UiStyle.text(self, Vector2(x + 2, y + 38), _card[1], 13, Color(UiStyle.SILVER, a), "caps")


func _draw_stamp(vp: Vector2) -> void:
	var t := _stamp_t
	# Slams in from 1.6x with a white flash, settles with a slight overshoot.
	var k := clampf(t / 0.18, 0.0, 1.0)
	var sc := lerpf(1.7, 1.0, 1.0 - pow(1.0 - k, 3.0)) + sin(clampf((t - 0.18) / 0.25, 0.0, 1.0) * PI) * 0.04
	var a := clampf(t / 0.08, 0.0, 1.0)
	var size := int(92 * sc)
	var w := UiStyle.text_width(_stamp, size, "display")
	var c := vp * Vector2(0.5, 0.42)
	# A black band across the screen behind the word.
	var bh := 118.0 * minf(1.0, t / 0.12)
	UiStyle.slant(self, Rect2(-40, c.y - bh * 0.5 - 30, vp.x + 80, bh), Color(UiStyle.BLACK, 0.62 * a), 0.06)
	UiStyle.text(self, Vector2(c.x - w * 0.5 + 5, c.y + size * 0.32 + 5), _stamp, size, Color(0, 0, 0, 0.5 * a), "display")
	UiStyle.text(self, Vector2(c.x - w * 0.5, c.y + size * 0.32), _stamp, size, Color(_stamp_col, a), "display")
	UiStyle.rule(self, Vector2(c.x - (w + 160.0) * 0.5, c.y + size * 0.32 + 14), (w + 160.0) * clampf((t - 0.15) / 0.4, 0.0, 1.0), UiStyle.RED, 3.0)
	if t < 0.25:
		draw_rect(Rect2(Vector2.ZERO, vp), Color(1, 1, 1, 0.3 * (1.0 - t / 0.25)))


## Warnings: a black slanted plate, a red bar leading in, big italic caps.
func _draw_warning(vp: Vector2) -> void:
	var a := clampf(_warn_t * 2.0, 0.0, 1.0)
	var age := 2.6 - _warn_t
	var e := 1.0 - pow(1.0 - clampf(age / 0.22, 0.0, 1.0), 3.0)
	var sz := 24
	var w := UiStyle.text_width(_warn, sz, "display")
	var y := vp.y * 0.29
	var full := w + 64.0
	var x0 := vp.x * 0.5 - full * 0.5
	var r := Rect2(x0 + (1.0 - e) * 30.0, y - 30, full, 42)
	UiStyle.slant(self, r, Color(UiStyle.BLACK, 0.8 * a), 0.3)
	UiStyle.slant(self, Rect2(r.position.x - 4, r.position.y, 12, r.size.y), Color(UiStyle.RED, a), 0.3)
	# Police warnings blink a blue edge too (police information).
	if fmod(age * 3.0, 1.0) < 0.5:
		UiStyle.slant(self, Rect2(r.end.x - 10, r.position.y, 6, r.size.y), Color(UiStyle.BLUE, 0.85 * a), 0.3)
	UiStyle.text(self, Vector2(r.position.x + 32, y), _warn, sz, Color(UiStyle.WHITE, a * e), "display")


## Intensity: soft colour at the screen edges – the siren colours pulsing as
## the pursuit closes in, a red edge for a moment after a hit. Thin, at the
## very edge, never over the road.
func _draw_intensity(vp: Vector2) -> void:
	if Settings.reduce_motion and _hit_edge <= 0.0:
		return
	var t := Time.get_ticks_msec() / 1000.0
	var k := _intensity
	if k > 0.04:
		var ph := 0.5 + 0.5 * sin(t * (5.0 + 5.0 * k))
		var a := 0.22 * k
		var cl := Color(UiStyle.RED, a * ph)
		var cr := Color(UiStyle.BLUE, a * (1.0 - ph))
		_edge(Rect2(0, 0, vp.x * 0.09, vp.y), cl, true)
		_edge(Rect2(vp.x * 0.91, 0, vp.x * 0.09, vp.y), cr, false)
	if _hit_edge > 0.0:
		var c := Color(UiStyle.RED, minf(_hit_edge, 1.0) * 0.35)
		_edge(Rect2(0, 0, vp.x * 0.12, vp.y), c, true)
		_edge(Rect2(vp.x * 0.88, 0, vp.x * 0.12, vp.y), c, false)


func _edge(r: Rect2, c: Color, left: bool) -> void:
	var z := Color(c, 0.0)
	var cols := PackedColorArray([c, z, z, c]) if left else PackedColorArray([z, c, c, z])
	draw_polygon(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]), cols)


func _draw_time_heat(s: Rect2) -> void:
	var x := s.position.x + (62.0 if touch_mode else 0.0)
	var y := s.position.y
	var t: float = score.time if score else 0.0
	UiStyle.text(self, Vector2(x, y + 34), UiStyle.time_str(t), 36, UiStyle.WHITE, "display")
	if arena:
		_draw_battle(x, y + 52)
		return
	# Pursuit: HEAT n in a plate, then a segmented bar – six slanted cells
	# that fill red, the newest strobing like a lightbar; past six the figure climbs.
	var h: int = director.heat if director else 1
	var by := y + 48.0
	var plate := Rect2(x, by, 62, 20)
	var hot := h >= 4
	UiStyle.slant(self, plate, UiStyle.RED if hot else Color(UiStyle.BLACK, 0.7), 0.3)
	UiStyle.text(self, plate.position + Vector2(9, 15), "HEAT %d" % h, 13, UiStyle.WHITE, "caps")
	var cw := 15.0
	var ph := fmod(Time.get_ticks_msec() * 0.0045, 2.0)
	for i in 6:
		var on := i < h
		var col := UiStyle.RED if on else Color(1, 1, 1, 0.14)
		if on and director and director.active and i == mini(h, 6) - 1 and ph < 1.0:
			col = UiStyle.RED_HOT.lightened(0.25)
		var pulse := _heat_pulse * (1.0 if i == mini(h, 6) - 1 else 0.0)
		UiStyle.slant(self, Rect2(x + 70 + i * (cw + 3.0), by + 4 - pulse * 2.0, cw, 12.0 + pulse * 4.0), col, 0.4)
	if director and director.active:
		var n := director.alive_count()
		# Units: one figure and a beacon (police blue: police information).
		var bc := UiStyle.BLUE.lerp(UiStyle.RED, 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.009))
		draw_circle(Vector2(x + 4, by + 34), 4.0, bc)
		UiStyle.text(self, Vector2(x + 14, by + 39), "%d UNIT%s" % [n, "" if n == 1 else "S"], 12, Color(0.8, 0.86, 1.0, 0.9), "caps")


func _draw_countdown(vp: Vector2) -> void:
	var c := arena.countdown
	var go := arena.time < 0.8 and c <= 0.0 and arena.running
	if c <= 0.0 and not go:
		return
	var txt := "GO!" if go else str(ceili(c))
	var f := (1.0 - fmod(c, 1.0)) if not go else arena.time / 0.8
	var size := int(120 + 40 * (1.0 - f))
	var a := clampf(1.6 - f * 1.2, 0.0, 1.0) if go else clampf(2.0 - f * 1.4, 0.0, 1.0)
	var w := UiStyle.text_width(txt, size, "display")
	var y := vp.y * 0.45 + size * 0.35
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5 + 4, y + 4), txt, size, Color(0, 0, 0, 0.5 * a), "black")
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y), txt, size, Color(UiStyle.AMBER if go else UiStyle.WHITE, a), "black")
	if not go:
		var sub := str(game.MODE_NAMES.get(game.mode, "")).to_upper() + "  ·  LAST CAR STANDING WINS"
		var sw := UiStyle.text_width(sub, 22, "black")
		UiStyle.text(self, Vector2(vp.x * 0.5 - sw * 0.5, vp.y * 0.45 + 110), sub, 22, Color(UiStyle.WHITE, 0.9), "black")


## Battle: cars still up there (a pip each, the player's gold), and our knockouts.
func _draw_battle(x: float, y: float) -> void:
	var n := arena.alive.size()
	UiStyle.text(self, Vector2(x, y + 14), "CARS LEFT", 12, UiStyle.DIM, "bold")
	UiStyle.text(self, Vector2(x + 76, y + 16), "%d" % n, 20, UiStyle.WHITE, "black")
	for i in Arena.N_CARS:
		var on := i < n
		var col := Color(1, 1, 1, 0.14)
		if on:
			col = UiStyle.GOLD if i == 0 and player in arena.alive else UiStyle.AMBER.lerp(UiStyle.RED, 0.5)
		draw_rect(Rect2(x + i * 13, y + 24, 9, 9), col)
	var ko := arena.knockouts(player)
	UiStyle.text(self, Vector2(x, y + 52), "KNOCKOUTS  %d" % ko, 13, Color(UiStyle.AMBER, 0.9), "black")
	var yy := y + 62.0
	if arena.sudden_death:
		var blink := fmod(Time.get_ticks_msec() / 1000.0 * 2.0, 1.0) < 0.7
		var sd := "SUDDEN DEATH"
		var sw := UiStyle.text_width(sd, 12, "caps")
		UiStyle.slant(self, Rect2(x, yy, sw + 22, 20), Color(UiStyle.RED, 0.9 if blink else 0.55), 0.3)
		UiStyle.text(self, Vector2(x + 11, yy + 15), sd, 12, UiStyle.WHITE, "caps")
		yy += 26.0
	# Power-ups held: a coloured plate each, with the time left.
	if arena.powerups:
		for st in arena.powerups.status(player):
			var k: String = st[0]
			var col: Color = ArenaPowerups.COLS[k]
			var nm: String = ArenaPowerups.NAMES[k] + ("  READY" if k == "slam" else "")
			var w := maxf(UiStyle.text_width(nm, 13, "caps") + 26.0, 120.0)
			UiStyle.slant(self, Rect2(x, yy, w, 24), Color(UiStyle.BLACK, 0.7), 0.3)
			UiStyle.slant(self, Rect2(x, yy, 5, 24), col, 0.3)
			UiStyle.text(self, Vector2(x + 13, yy + 17), nm, 13, col.lightened(0.3), "caps")
			var f := clampf(float(st[1]) / float(st[2]), 0.0, 1.0)
			draw_rect(Rect2(x + 10, yy + 21, (w - 16) * f, 2), col)
			yy += 29.0


func _draw_score(s: Rect2, vp: Vector2) -> void:
	if score == null:
		return
	var cx := vp.x * 0.5
	var txt := UiStyle.thousands(int(_shown_score))
	var w := UiStyle.text_width(txt, 30, "display")
	UiStyle.text(self, Vector2(cx - w * 0.5, s.position.y + 30), txt, 30, UiStyle.WHITE, "display")
	# Pace against your best: a thin rule under the score fills toward it.
	if _best > 0 and not arena:
		var k2 := clampf(score.score / float(_best), 0.0, 1.0)
		var rw := maxf(w, 90.0)
		draw_rect(Rect2(cx - rw * 0.5, s.position.y + 36, rw, 2), Color(1, 1, 1, 0.12))
		draw_rect(Rect2(cx - rw * 0.5, s.position.y + 36, rw * k2, 2), UiStyle.SILVER if k2 < 1.0 else UiStyle.RED)
	if _beat_best_t > 0.0001:
		var a := clampf(_beat_best_t, 0.0, 1.0)
		var nb := "NEW BEST"
		var nw := UiStyle.text_width(nb, 12, "caps")
		UiStyle.slant(self, Rect2(cx - nw * 0.5 - 12, s.position.y + 42, nw + 24, 18), Color(UiStyle.RED, a), 0.3)
		UiStyle.text(self, Vector2(cx - nw * 0.5, s.position.y + 56), nb, 12, Color(UiStyle.WHITE, a), "caps")
	if score.chain > 1.01:
		var ct := "×%.1f" % score.chain
		var cw := UiStyle.text_width(ct, 18, "display")
		var r := Rect2(cx + w * 0.5 + 12, s.position.y + 8, cw + 22, 26)
		UiStyle.slant(self, r, UiStyle.RED, 0.3)
		UiStyle.text(self, r.position + Vector2(11, 20), ct, 18, UiStyle.WHITE, "display")
		# Chain timer.
		var k := clampf(score.chain_t / ScoreKeeper.CHAIN_WINDOW, 0.0, 1.0)
		draw_rect(Rect2(r.position.x, r.end.y + 3, r.size.x * k, 2), UiStyle.RED_HOT)
	# Event call-outs.
	var y := s.position.y + 64 + (18.0 if _beat_best_t > 0.0001 else 0.0)
	for e in _events.slice(0, 2):
		var age: float = e[3]
		var a := clampf(1.0 - (age - 1.6) / 0.6, 0.0, 1.0)
		var pop := 1.0 + maxf(0.0, 0.2 - age) * 2.0
		var size := int(18 * pop) if e == _events[0] else 13
		var label: String = e[0]
		var pts := int(e[1])
		var lw := UiStyle.text_width(label, size, "display")
		var pw := UiStyle.text_width("+" + UiStyle.thousands(pts), size, "display") if pts > 0 else 0.0
		var x0 := cx - (lw + (pw + 10.0 if pts > 0 else 0.0)) * 0.5
		var lc := UiStyle.WHITE if pts > 0 else UiStyle.RED_HOT
		var k3 := a * (1.0 if e == _events[0] else 0.65)
		UiStyle.text(self, Vector2(x0, y + size), label, size, Color(lc, k3), "display")
		if pts > 0:
			UiStyle.text(self, Vector2(x0 + lw + 10.0, y + size), "+" + UiStyle.thousands(pts), size, Color(UiStyle.RED_HOT, k3), "display")
		y += size + 6


func _draw_speed(s: Rect2, vp: Vector2) -> void:
	var cx := vp.x * 0.5
	var by := s.end.y
	var kmh := int(round(player.speed * 3.6))
	var t := str(kmh)
	# Speedometer: 30 slanted segments on a 220° arc, filled to the car's top
	# speed – silver, the last stretch red (and red past it: nitro).
	var gc := Vector2(cx, by - 58)
	var gr := 52.0
	var top_kmh := maxf(float(player.spec.get("top_speed", 50.0)) * 3.6, 60.0)
	var k := clampf(float(kmh) / top_kmh, 0.0, 1.12)
	var a0 := deg_to_rad(160.0)
	var sweep := deg_to_rad(220.0)
	# A faint dark disc behind the cluster so it reads over a bright road.
	draw_circle(gc + Vector2(0, 4), gr + 14.0, Color(0, 0, 0, 0.22))
	var n := 30
	for i in n:
		var f0 := float(i) / n
		var f1 := float(i + 1) / n - 0.012
		var lit := f0 < k
		var col := Color(1, 1, 1, 0.2)
		if lit:
			col = UiStyle.SILVER if f0 < 0.8 else UiStyle.RED
		if lit and k > 1.0:
			col = UiStyle.RED_HOT
		var r_in := gr - (7.0 if f0 >= 0.8 else 5.0)
		var p0 := Vector2.from_angle(a0 + sweep * f0)
		var p1 := Vector2.from_angle(a0 + sweep * f1)
		draw_colored_polygon(PackedVector2Array([gc + p0 * gr, gc + p1 * gr, gc + p1 * r_in, gc + p0 * r_in]), col)
	var w := UiStyle.text_width(t, 42, "display")
	UiStyle.text(self, Vector2(cx - w * 0.5, gc.y + 14), t, 42, UiStyle.WHITE, "display")
	var unit := "KM/H"
	var uw := UiStyle.text_width(unit, 10, "caps")
	UiStyle.text(self, Vector2(cx - uw * 0.5, gc.y + 30), unit, 10, UiStyle.DIM, "caps")
	# Gear: a small plate above the figure (red when reversing).
	var gt := "R" if player.forward_speed < -0.5 else str(player.gear)
	var gr_r := Rect2(cx - 12, gc.y - 38, 24, 18)
	UiStyle.slant(self, gr_r, UiStyle.RED if gt == "R" else Color(UiStyle.BLACK, 0.7), 0.3)
	var gw := UiStyle.text_width(gt, 14, "display")
	UiStyle.text(self, Vector2(cx - gw * 0.5, gc.y - 24), gt, 14, UiStyle.WHITE, "display")
	if float(player.spec.get("nitro", 0.0)) > 0.0:
		# NOS: an inner arc, icy white-blue; bright while boosting.
		var boosting: bool = player.nitro and player.nitro_amount > 0.0
		draw_arc(gc, gr - 12.0, a0, a0 + sweep, 40, Color(UiStyle.NOS, 0.14), 3.0, true)
		draw_arc(gc, gr - 12.0, a0, a0 + sweep * player.nitro_amount, 40, Color(UiStyle.NOS, 1.0 if boosting else 0.75), 3.0 if not boosting else 4.5, true)
		var nl := "NOS"
		UiStyle.text(self, gc + Vector2(-gr - 30, 36), nl, 10, Color(UiStyle.NOS, 0.85), "caps")
	# Damage: a segmented body bar, a top-down panel diagram, the way to a repair.
	var bw := 150.0
	var bx := cx - bw * 0.5
	var bar_y := by - 7
	var hcol := UiStyle.SILVER.lerp(UiStyle.WARN, clampf((0.8 - player.health) * 2.5, 0.0, 1.0)).lerp(UiStyle.RED, clampf((0.45 - player.health) * 3.0, 0.0, 1.0))
	var segs := 15
	var sw := bw / segs
	for i in segs:
		var f := clampf(player.health * segs - i, 0.0, 1.0)
		var r := Rect2(bx + i * sw, bar_y, sw - 2.0, 4)
		UiStyle.slant(self, r, Color(1, 1, 1, 0.12), 0.5)
		if f > 0.0:
			UiStyle.slant(self, Rect2(r.position, Vector2(r.size.x * f, 4)), hcol, 0.5)
	var lost := player.parts_lost()
	var lbl := "BODY" if player.health > 0.45 else "HEAVY DAMAGE"
	if lost > 0:
		lbl = "%s · %d PANEL%s OFF" % [lbl, lost, "" if lost == 1 else "S"]
	if player.puncture > 0.0:
		lbl = "TYRES SHREDDED"
	elif Array(player.tyre).max() >= 1.0:
		lbl = "TYRE BLOWN"
	elif player.overheated:
		lbl = "OVERHEATING"
	if player.health < 0.995 or lost > 0 or player.puncture > 0.0 or player.mech_damage() > 0.08:
		var blink := player.health < 0.3 and fmod(Time.get_ticks_msec() / 1000.0 * 3.0, 1.0) < 0.5
		UiStyle.text(self, Vector2(bx, bar_y - 6), lbl, 10, Color(hcol, 0.45 if blink else 0.9), "caps")
	_draw_car_diagram(Vector2(cx - gr - 66, by - 74))
	if repairs and repairs.active and (player.health < 0.9 or lost > 0 or player.puncture > 0.0 or player.mech_damage() > 0.08):
		var rp := repairs.nearest(player.global_position)
		if rp != Vector3.INF:
			var dist := player.global_position.distance_to(rp)
			var rt := "REPAIR  %d M" % int(dist)
			var rw := UiStyle.text_width(rt, 12, "caps")
			var ry := gc.y - gr - 34.0   # clear of the arc's halo (gr + 14)
			var a := 0.65 + 0.35 * sin(Time.get_ticks_msec() * 0.006) if player.health < 0.5 else 0.9
			UiStyle.slant(self, Rect2(cx - rw * 0.5 - 20, ry - 14, rw + 46, 19), Color(0, 0, 0, 0.38), 0.3)
			UiStyle.text(self, Vector2(cx - rw * 0.5 + 10, ry), rt, 12, Color(UiStyle.GREEN, a), "caps")
			# Arrow toward it, relative to where the camera looks.
			if minimap and minimap.camera:
				var to := rp - player.global_position
				var yaw: float = minimap.camera.view_yaw()
				var f := Vector2(-sin(yaw), -cos(yaw))
				var rr := Vector2(-f.y, f.x)
				var d2 := Vector2(to.x, to.z)
				var ang := atan2(d2.dot(rr), d2.dot(f))
				var ac := Vector2(cx - rw * 0.5 - 4, ry - 5)
				var pts := PackedVector2Array([Vector2(0, -7), Vector2(5, 5), Vector2(0, 2), Vector2(-5, 5)])
				for i in pts.size():
					pts[i] = ac + pts[i].rotated(ang)
				draw_colored_polygon(pts, Color(UiStyle.GREEN, a))
	if kit and not touch_mode:
		_draw_kit_keys(s)


## Top-down outline of the car, one block per panel: white when fine,
## amber/red as it wears, an empty outline once it has come off. Armour
## plates show as a frame round the car.
func _draw_car_diagram(at: Vector2) -> void:
	var w := 24.0
	var h := 44.0
	var p := player.parts
	var cols := func(k: String) -> Color:
		var v: float = p.get(k, 1.0)
		if v <= 0.0:
			return Color(1, 1, 1, 0.0)
		return UiStyle.WHITE.lerp(UiStyle.WARN, clampf((0.75 - v) * 2.5, 0.0, 1.0)).lerp(UiStyle.RED, clampf((0.4 - v) * 3.0, 0.0, 1.0))
	var blocks := {
		"bumper_f": Rect2(3, 0, w - 6, 5), "hood": Rect2(3, 6, w - 6, 9),
		"door_l": Rect2(0, 16, 5, 14), "door_r": Rect2(w - 5, 16, 5, 14),
		"boot": Rect2(3, 31, w - 6, 7), "bumper_r": Rect2(3, 39, w - 6, 5),
	}
	draw_rect(Rect2(at + Vector2(6, 16), Vector2(w - 12, 14)), Color(1, 1, 1, 0.12))
	for k in blocks:
		var r: Rect2 = blocks[k]
		r.position += at
		var c: Color = cols.call(k)
		if c.a > 0.0:
			draw_rect(r, Color(c, 0.85))
		else:
			draw_rect(r, Color(UiStyle.RED, 0.7), false, 1.0)
	if p.has("plate_l"):
		for k in ["plate_l", "plate_rt", "plate_f", "plate_r"]:
			var v: float = p[k]
			var r2: Rect2 = {"plate_l": Rect2(-4, 14, 2, 18), "plate_rt": Rect2(w + 2, 14, 2, 18),
				"plate_f": Rect2(2, -4, w - 4, 2), "plate_r": Rect2(2, h + 2, w - 4, 2)}[k]
			r2.position += at
			draw_rect(r2, Color(0.6, 0.65, 0.7, 0.9) if v > 0.0 else Color(1, 1, 1, 0.12))


## Keyboard / pad: what the Workshop gear is bound to and whether it's ready.
func _draw_kit_keys(s: Rect2) -> void:
	var x := s.end.x - 8
	var y := s.end.y - 8
	var lines: Array = []
	if kit.has_jump():
		var ready := kit.jump_ready()
		lines.append(["E · JUMP", ready >= 1.0, ready])
	if kit.has_drop():
		lines.append(["Q · %s ×%d" % ["CALTROPS" if kit.rear == "caltrops" else "MINES", kit.charges], kit.charges > 0, kit.recharge_k()])
	for l in lines:
		var t: String = l[0]
		var w := UiStyle.text_width(t, 14, "black")
		var r := Rect2(x - w - 24, y - 30, w + 24, 30)
		UiStyle.slant(self, r, Color(0, 0, 0, 0.55), 0.25)
		if not l[1]:
			draw_rect(Rect2(r.position.x + 10, r.end.y - 5, (r.size.x - 20) * clampf(l[2], 0.0, 1.0), 2), UiStyle.AMBER)
		UiStyle.text(self, r.position + Vector2(12, 21), t, 14, UiStyle.WHITE if l[1] else UiStyle.DIM, "black")
		y -= 36


## Interceptors on their way in: a flashing bracket round the car when it's
## on screen, a chevron on the screen edge pointing at it when it isn't (so a
## T-bone from a side street is never a surprise, sound on or off).
func _draw_threats(vp: Vector2) -> void:
	if director == null or director.ambush == null or game == null or game.camera == null:
		return
	var cam: Camera3D = game.camera.cam
	if cam == null:
		return
	var blink := fmod(Time.get_ticks_msec() / 1000.0 * 4.0, 1.0) < 0.5
	var col := UiStyle.RED if blink else UiStyle.BLUE
	var ctr := _safe.get_center() if _safe.has_area() else vp * 0.5   # (VD-17: inside the safe area)
	var half := _safe.size if _safe.has_area() else vp
	for th in director.ambush.threats():
		var p: Vector3 = th["pos"] + Vector3.UP * 1.0
		var behind := cam.is_position_behind(p)
		var sp := cam.unproject_position(p)
		var on := not behind and Rect2(Vector2(40, 40), vp - Vector2(80, 80)).has_point(sp)
		if on:
			var dist := cam.global_position.distance_to(p)
			var h := clampf(900.0 / maxf(dist, 1.0), 14.0, 70.0)
			var r := Rect2(sp - Vector2(h, h * 0.7), Vector2(h * 2.0, h * 1.4))
			var L := h * 0.5
			for c in [[r.position, Vector2(1, 0), Vector2(0, 1)], [Vector2(r.end.x, r.position.y), Vector2(-1, 0), Vector2(0, 1)],
					[Vector2(r.position.x, r.end.y), Vector2(1, 0), Vector2(0, -1)], [r.end, Vector2(-1, 0), Vector2(0, -1)]]:
				draw_line(c[0], c[0] + c[1] * L, col, 3.0, true)
				draw_line(c[0], c[0] + c[2] * L, col, 3.0, true)
		else:
			var dir := (sp - ctr)
			if behind:
				dir = -dir
			if dir.length() < 1.0:
				dir = Vector2(0, -1)
			dir = dir.normalized()
			# Onto an ellipse inside the safe area.
			var e := Vector2(half.x * 0.42, half.y * 0.38)
			var at := ctr + dir * e
			var tip := at + dir * 18.0
			var side := Vector2(-dir.y, dir.x) * 13.0
			draw_colored_polygon(PackedVector2Array([tip, at + side, at - side]), col)
			draw_polyline(PackedVector2Array([tip, at + side, at - side, tip]), Color(0, 0, 0, 0.6), 1.5, true)


## Getaway gate: a plate under the minimap (distance, clock, streak and
## its multiplier) and a marker on the gate itself, or an arrow at the
## screen's edge pointing the way when it's out of view.
func _draw_getaway(vp: Vector2) -> void:
	if getaway == null or arena or not getaway.active or player == null:
		return
	var x1 := (minimap.position.x + minimap.size.x) if minimap else _safe.end.x
	var y := (minimap.position.y + minimap.size.y + 10.0) if minimap else _safe.position.y + 180.0
	var w := 214.0
	var x := x1 - w
	var pop := clampf(1.0 - getaway.pulse() / 0.6, 0.0, 1.0)
	var bg := Color(Getaway.COL, 0.55 * pop) if pop > 0.0 else Color(UiStyle.BLACK, 0.85 if Settings.high_contrast_hud else 0.55)
	UiStyle.slant(self, Rect2(x, y, w, 46), bg, 0.2)
	UiStyle.slant(self, Rect2(x1 - 4, y, 4, 46), Getaway.COL, 0.2)
	var m := getaway.multiplier()
	var mt := "×%.2f" % m
	var mw := UiStyle.text_width(mt, 18, "display")
	UiStyle.text(self, Vector2(x + 12, y + 17), "GETAWAY  STREAK %d" % getaway.streak, 11, UiStyle.DIM, "caps")
	UiStyle.text(self, Vector2(x1 - mw - 12, y + 19), mt, 18, UiStyle.WHITE if m <= 1.0 else Getaway.COL.lightened(0.3), "display")
	if getaway.has_target():
		var pp := player.global_position
		var d := Vector2(getaway.target.x - pp.x, getaway.target.z - pp.z).length()
		var tl := maxf(getaway.time_left, 0.0)
		var low := tl < 8.0
		var tcol := UiStyle.RED_HOT if low and fmod(Time.get_ticks_msec() / 1000.0 * 3.0, 1.0) < 0.5 else UiStyle.WHITE
		UiStyle.text(self, Vector2(x + 12, y + 37), "%d m" % int(d), 15, UiStyle.WHITE, "display")
		var tt := "%d.%d s" % [int(tl), int(fmod(tl, 1.0) * 10.0)]
		var tw := UiStyle.text_width(tt, 15, "display")
		UiStyle.text(self, Vector2(x1 - tw - 12, y + 37), tt, 15, tcol, "display")
		var k := clampf(tl / maxf(getaway.limit, 0.1), 0.0, 1.0)
		draw_rect(Rect2(x + 10, y + 41, w - 24, 2), Color(1, 1, 1, 0.12))
		draw_rect(Rect2(x + 10, y + 41, (w - 24) * k, 2), UiStyle.RED_HOT if low else Getaway.COL)
		_draw_gate_pointer(vp, d)
	else:
		UiStyle.text(self, Vector2(x + 12, y + 37), "NEXT GATE…", 13, UiStyle.DIM, "caps")


func _draw_gate_pointer(vp: Vector2, d: float) -> void:
	if game == null or game.camera == null or game.camera.cam == null:
		return
	var cam: Camera3D = game.camera.cam
	var p: Vector3 = getaway.target + Vector3.UP * 4.0
	var behind := cam.is_position_behind(p)
	var sp := cam.unproject_position(p)
	var ctr := _safe.get_center() if _safe.has_area() else vp * 0.5   # (VD-17: inside the safe area)
	var half := _safe.size if _safe.has_area() else vp
	var col := Getaway.COL.lightened(0.15)
	if not behind and Rect2(Vector2(50, 50), vp - Vector2(100, 100)).has_point(sp):
		var r := clampf(1400.0 / maxf(d, 1.0), 9.0, 18.0)
		var dia := PackedVector2Array([sp + Vector2(0, -r), sp + Vector2(r, 0), sp + Vector2(0, r), sp + Vector2(-r, 0)])
		draw_colored_polygon(dia, Color(col, 0.85))
		draw_polyline(dia + PackedVector2Array([dia[0]]), Color(1, 1, 1, 0.9), 2.0, true)
		var t := "%d m" % int(d)
		var w := UiStyle.text_width(t, 13, "display")
		UiStyle.text(self, sp + Vector2(-w * 0.5, r + 16), t, 13, UiStyle.WHITE, "display")
		return
	var dir := sp - ctr
	if behind:
		dir = -dir
	if dir.length() < 1.0:
		dir = Vector2(0, 1)
	dir = dir.normalized()
	var at := ctr + dir * Vector2(half.x * 0.36, half.y * 0.32)
	var tip := at + dir * 22.0
	var side := Vector2(-dir.y, dir.x) * 14.0
	var tri := PackedVector2Array([tip, at + side, at + dir * 6.0, at - side])
	draw_colored_polygon(tri, col)
	draw_polyline(tri + PackedVector2Array([tri[0]]), Color(1, 1, 1, 0.8), 1.5, true)


## Drift gauge (no sound needed): an arc under the car whose length is the
## slide angle and whose side is the slide's direction, with the drift time.
var _drift_vis := 0.0
var _drift_side_vis := 1.0
func _draw_drift(vp: Vector2) -> void:
	if player == null or arena:
		return
	var dt := get_process_delta_time()
	var on := player.drift_amt > 0.3
	_drift_vis = move_toward(_drift_vis, 1.0 if on else 0.0, dt * (6.0 if on else 3.0))
	if _drift_vis <= 0.01:
		return
	var a := _drift_vis
	# Round the speedometer (below the car, never over it).
	var c := Vector2(vp.x * 0.5, _safe.end.y - 58.0)
	if player.drift_side != 0.0:
		_drift_side_vis = player.drift_side
	var ang := clampf(absf(player.drift_angle) / deg_to_rad(55.0), 0.0, 1.0)
	var r2 := 66.0
	# Track, then the angle swept out from the top toward the slide's side.
	draw_arc(c, r2, -PI / 2 - 1.0, -PI / 2 + 1.0, 32, Color(0, 0, 0, 0.35 * a), 7.0, true)
	var sweep := ang * 1.0 * _drift_side_vis
	draw_arc(c, r2, -PI / 2, -PI / 2 + sweep, 32, Color(UiStyle.AMBER, 0.95 * a), 5.0, true)
	var tip := c + Vector2(cos(-PI / 2 + sweep), sin(-PI / 2 + sweep)) * r2
	draw_circle(tip, 6.0, Color(UiStyle.WHITE, a))
	var run: float = score.drift_run() if score and score.has_method("drift_run") else 0.0
	var label := "DRIFT %.1fs" % run if run > 0.2 else "DRIFT"
	var lw := UiStyle.text_width(label, 14, "black")
	UiStyle.text(self, c + Vector2(-lw * 0.5, -r2 - 12), label, 14, Color(UiStyle.AMBER.lightened(0.3), a), "black")


func _draw_bust(vp: Vector2) -> void:
	if director == null or director.bust <= 0.01:
		return
	var c := vp * Vector2(0.5, 0.5)
	var b := director.bust
	var r := 44.0
	# 24 segments round the ring fill red as the box closes; it strobes.
	var n := 24
	var strobe := 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.02)
	for i in n:
		var f0 := float(i) / n
		var a0 := -PI / 2 + TAU * f0
		var a1 := a0 + TAU / n * 0.72
		var on := f0 < b
		var col := UiStyle.RED.lerp(UiStyle.WHITE, 0.4 * strobe) if on else Color(0, 0, 0, 0.5)
		var p0 := Vector2.from_angle(a0)
		var p1 := Vector2.from_angle(a1)
		draw_colored_polygon(PackedVector2Array([c + p0 * r, c + p1 * r, c + p1 * (r - 9.0), c + p0 * (r - 9.0)]), col)
	var t := "BUSTED" if b > 0.98 else "GET OUT"
	var w := UiStyle.text_width(t, 20, "display")
	UiStyle.slant(self, Rect2(c.x - w * 0.5 - 14, c.y + r + 8, w + 28, 28), Color(UiStyle.RED, 0.92), 0.3)
	UiStyle.text(self, Vector2(c.x - w * 0.5, c.y + r + 29), t, 20, UiStyle.WHITE, "display")
