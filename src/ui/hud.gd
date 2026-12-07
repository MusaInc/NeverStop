class_name Hud
extends Control
## In-run HUD (next-gen redesign 2026-12-04). Only what you need while
## driving, in the corners, inside the device's safe area, with one visual
## motif – the police lightbar (siren red / siren blue):
##   top-left   survival time over a lightbar heat meter, units as one figure,
##              the ONE contract closest to done (the rest wait in Pause)
##   top-centre score and chain multiplier, short call-outs, dispatch line
##   top-right  minimap (police dots, roadblocks, helicopter)
##   bottom-centre arc speedometer (speed, gear), body bar, nitro, repairs
##   centre     bust meter (only while it's filling), warnings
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
var _safe := Rect2()
var perf := false
var _perf_t := 0.0
var _perf_text := ""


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
	var size := 24
	var w := UiStyle.text_width(t, size, "black")
	# Above the horizon (skyline), under the dispatch line: at 0.44 it sat on
	# the road just ahead of the car, over the traffic you must read.
	var y := vp.y * 0.27
	UiStyle.pill(self, Rect2(vp.x * 0.5 - w * 0.5 - 26, y - 34, w + 52, 48), Color(UiStyle.INK, 0.7 * a))
	draw_rect(Rect2(vp.x * 0.5 - w * 0.5 - 26, y + 12, (w + 52) * float(_coach_i + 1) / _coach.size(), 3), Color(UiStyle.AMBER, a))
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y), t, size, Color(UiStyle.WHITE, a), "black")
	if step[2] == "steer":
		var l := "◀ " + ("✓" if _coach_steer_l else "·") + "      " + ("✓" if _coach_steer_r else "·") + " ▶"
		var lw := UiStyle.text_width(l, 18, "black")
		UiStyle.text(self, Vector2(vp.x * 0.5 - lw * 0.5, y + 40), l, 18, Color(UiStyle.AMBER, a), "black")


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
	var y := s.position.y + 98.0
	var f: float = best["flash"]
	var label := str(best["label"])
	var lw := UiStyle.text_width(label, 13, "bold")
	var cash := "$%d" % int(best["cash"])
	var w := maxf(lw + UiStyle.text_width(cash, 12, "black") + 30.0, 150.0)
	UiStyle.pill(self, Rect2(x - 8, y, w, 30), Color(UiStyle.AMBER, 0.32 * f) if f > 0.0 else Color(UiStyle.INK, 0.85 if Settings.high_contrast_hud else 0.38))
	UiStyle.text(self, Vector2(x + 2, y + 19), label, 13, UiStyle.WHITE, "bold")
	UiStyle.text(self, Vector2(x + w - 8 - UiStyle.text_width(cash, 12, "black") - 6, y + 19), cash, 12, UiStyle.AMBER, "black")
	var k: float = best["progress"]
	draw_rect(Rect2(x + 2, y + 25, w - 20, 2), Color(1, 1, 1, 0.12))
	draw_rect(Rect2(x + 2, y + 25, (w - 20) * k, 2), UiStyle.AMBER)
	if contracts.active.size() > 1:
		UiStyle.text(self, Vector2(x + 2, y + 46), "+%d MORE IN PAUSE" % (contracts.active.size() - 1), 10, Color(UiStyle.WHITE, 0.4), "bold")


func flash(c: Color, amount := 0.35) -> void:
	_flash = maxf(_flash, amount)
	_flash_col = c


func _event(label: String, pts: int, chain: float) -> void:
	_events.push_front([label, pts, chain, 0.0])
	while _events.size() > 4:
		_events.pop_back()


func _warning(t: String) -> void:
	_warn = t
	_warn_t = 2.6


func _process(dt: float) -> void:
	_safe = _safe_rect()
	if minimap:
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
			if repairs and repairs.active and player:
				var near := repairs.nearest(player.global_position)
				for rp in repairs.positions():
					ms.append([rp, "repair_pin" if rp == near else "repair"])
			if cash_drops and cash_drops.active:
				for cp in cash_drops.positions():
					ms.append([cp, "cash"])
			minimap.markers = ms
	for e in _events:
		e[3] += dt
	_events = _events.filter(func(e): return e[3] < 2.2)
	_radio_t -= dt
	_warn_t -= dt
	_flash = maxf(0.0, _flash - dt * 1.6)
	_done_pop_t -= dt
	if game and game.state == 1:  # PLAYING
		_coach_update(dt)
	_heat_pulse = maxf(0.0, _heat_pulse - dt * 0.8)
	if score:
		_shown_score = lerpf(_shown_score, score.score, 1.0 - exp(-10.0 * dt))
	if perf:
		_perf_t -= dt
		if _perf_t <= 0.0:
			_perf_t = 0.5
			_perf_text = "%d fps  %.1f ms  draws %d  cops %d/%d  " % [Engine.get_frames_per_second(),
				Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
				Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
				director.physical_count() if director else 0, director.alive_count() if director else 0]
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
	# Screen flash (damage, spike strip, bust).
	if _flash > 0.0:
		draw_rect(Rect2(Vector2.ZERO, vp), Color(_flash_col, _flash * 0.35))
	if Settings.high_contrast_hud:
		# Solid backing behind every readout (bright skies, glare, low vision).
		var hx := s.position.x + (62.0 if touch_mode else 0.0)
		UiStyle.pill(self, Rect2(hx - 10, s.position.y - 4, 230, 104), Color(0, 0, 0, 0.72))
		UiStyle.pill(self, Rect2(vp.x * 0.5 - 110, s.position.y - 2, 220, 46), Color(0, 0, 0, 0.72))
		UiStyle.pill(self, Rect2(vp.x * 0.5 - 84, s.end.y - 124, 168, 128), Color(0, 0, 0, 0.72))
	_draw_time_heat(s)
	_draw_score(s, vp)
	_draw_speed(s, vp)
	_draw_bust(vp)
	_draw_threats(vp)
	_draw_drift(vp)
	_draw_contracts(s)
	_draw_coach(vp)
	if arena:
		_draw_countdown(vp)
	if _done_pop_t > 0.0:
		var a3 := clampf(_done_pop_t * 2.0, 0.0, 1.0)
		var w3 := UiStyle.text_width(_done_pop, 22, "black")
		var y3 := vp.y * 0.42
		UiStyle.pill(self, Rect2(vp.x * 0.5 - w3 * 0.5 - 20, y3 - 28, w3 + 40, 40), Color(UiStyle.AMBER, 0.9 * a3))
		UiStyle.text(self, Vector2(vp.x * 0.5 - w3 * 0.5, y3), _done_pop, 22, Color(UiStyle.INK, a3), "black")
	if _warn_t > 0.0:
		var a := clampf(_warn_t * 2.0, 0.0, 1.0)
		var w := UiStyle.text_width(_warn, 26, "black")
		var y := vp.y * 0.3
		var wr := Rect2(vp.x * 0.5 - w * 0.5 - 24, y - 30, w + 48, 42)
		UiStyle.pill(self, wr, Color(0.06, 0.02, 0.03, 0.66 * a))
		# Lightbar edge: red and blue halves under the warning.
		draw_rect(Rect2(wr.position.x + 14, wr.end.y - 3, (wr.size.x - 28) * 0.5, 2), Color(UiStyle.RED, a))
		draw_rect(Rect2(wr.position.x + 14 + (wr.size.x - 28) * 0.5, wr.end.y - 3, (wr.size.x - 28) * 0.5, 2), Color(UiStyle.BLUE, a))
		UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y), _warn, 26, Color(UiStyle.WHITE, a), "black")
	if _radio_t > 0.0 and _radio != "":
		var a2 := clampf(_radio_t, 0.0, 1.0)
		var w2 := UiStyle.text_width(_radio, 13, "semibold")
		var tw := UiStyle.text_width("DISPATCH", 10, "black")
		var rx := vp.x * 0.5 - (w2 + tw + 10.0) * 0.5
		var ry2 := s.end.y - 150.0
		UiStyle.text(self, Vector2(rx, ry2), "DISPATCH", 10, Color(UiStyle.BLUE.lightened(0.3), 0.95 * a2), "black")
		UiStyle.text(self, Vector2(rx + tw + 10.0, ry2), _radio, 13, Color(0.82, 0.88, 1.0, 0.85 * a2), "semibold")
	if perf:
		UiStyle.text(self, Vector2(s.position.x, s.end.y - 4), _perf_text, 13, UiStyle.DIM, "semibold")


func _draw_time_heat(s: Rect2) -> void:
	var x := s.position.x + (62.0 if touch_mode else 0.0)
	var y := s.position.y
	var t: float = score.time if score else 0.0
	UiStyle.text(self, Vector2(x, y + 38), UiStyle.time_str(t), 40, UiStyle.WHITE, "black")
	if arena:
		_draw_battle(x, y + 52)
		return
	# Heat: the police lightbar. Six cells, lit red/blue alternately as heat
	# climbs, flashing in turn like a real bar; past six the figure climbs.
	var h: int = director.heat if director else 1
	var by := y + 50.0
	var cw := 17.0
	var ph := fmod(Time.get_ticks_msec() * 0.0045, 2.0)
	for i in 6:
		var on := i < h
		var col := (UiStyle.RED if i % 2 == 0 else UiStyle.BLUE) if on else Color(1, 1, 1, 0.13)
		if on and director and director.active:
			# The lit cells strobe in two groups, a hint of a real lightbar.
			var grp := (i % 2 == 0) == (ph < 1.0)
			col = col.lightened(0.28) if grp else col.darkened(0.18)
		var pulse := _heat_pulse * (1.0 if i == mini(h, 6) - 1 else 0.0)
		var r := Rect2(x + i * (cw + 3.0), by - pulse * 2.0, cw, 6.0 + pulse * 4.0)
		draw_rect(r, col)
	var lx := x + 6.0 * (cw + 3.0) + 6.0
	UiStyle.text(self, Vector2(lx, by + 7.5), ("HEAT %d" % h) if h <= 6 else ("HEAT %d" % h), 12, UiStyle.RED if h > 6 else UiStyle.DIM, "black")
	if director and director.active:
		var n := director.alive_count()
		# Units: one figure and a beacon dot, not a sentence.
		draw_circle(Vector2(x + 4, by + 23), 3.5, UiStyle.BLUE.lerp(UiStyle.RED, 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.009)))
		UiStyle.text(self, Vector2(x + 14, by + 28), "%d UNIT%s" % [n, "" if n == 1 else "S"], 12, Color(0.78, 0.86, 1.0, 0.85), "bold")


func _draw_countdown(vp: Vector2) -> void:
	var c := arena.countdown
	var go := arena.time < 0.8 and c <= 0.0 and arena.running
	if c <= 0.0 and not go:
		return
	var txt := "GO!" if go else str(ceili(c))
	var f := (1.0 - fmod(c, 1.0)) if not go else arena.time / 0.8
	var size := int(120 + 40 * (1.0 - f))
	var a := clampf(1.6 - f * 1.2, 0.0, 1.0) if go else clampf(2.0 - f * 1.4, 0.0, 1.0)
	var w := UiStyle.text_width(txt, size, "black")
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


func _draw_score(s: Rect2, vp: Vector2) -> void:
	if score == null:
		return
	var cx := vp.x * 0.5
	var txt := UiStyle.thousands(int(_shown_score))
	var w := UiStyle.text_width(txt, 32, "black")
	UiStyle.text(self, Vector2(cx - w * 0.5, s.position.y + 32), txt, 32, UiStyle.WHITE, "black")
	if score.chain > 1.01:
		var ct := "×%.1f" % score.chain
		var cw := UiStyle.text_width(ct, 18, "black")
		var r := Rect2(cx + w * 0.5 + 10, s.position.y + 10, cw + 16, 26)
		UiStyle.pill(self, r, Color(UiStyle.AMBER, 0.95))
		UiStyle.text(self, r.position + Vector2(8, 20), ct, 18, UiStyle.INK, "black")
		# Chain timer.
		var k := clampf(score.chain_t / ScoreKeeper.CHAIN_WINDOW, 0.0, 1.0)
		draw_rect(Rect2(r.position.x, r.end.y + 3, r.size.x * k, 3), UiStyle.AMBER)
	# Event call-outs.
	var y := s.position.y + 58
	for e in _events.slice(0, 2):
		var age: float = e[3]
		var a := clampf(1.0 - (age - 1.6) / 0.6, 0.0, 1.0)
		var pop := 1.0 + maxf(0.0, 0.25 - age) * 1.6
		var size := int(18 * pop) if e == _events[0] else 14
		var label: String = e[0]
		var line := label if int(e[1]) <= 0 else "%s  +%s" % [label, UiStyle.thousands(int(e[1]))]
		var lw := UiStyle.text_width(line, size, "black")
		var col := UiStyle.AMBER if int(e[1]) > 0 else UiStyle.RED
		UiStyle.text(self, Vector2(cx - lw * 0.5, y + size), line, size, Color(col, a * (1.0 if e == _events[0] else 0.7)), "black")
		y += size + 5


func _draw_speed(s: Rect2, vp: Vector2) -> void:
	var cx := vp.x * 0.5
	var by := s.end.y
	var kmh := int(round(player.speed * 3.6))
	var t := str(kmh)
	# Arc speedometer: a 240° sweep round the figure, filled to the car's
	# top speed, warming to amber near the top and red past it (nitro).
	var gc := Vector2(cx, by - 58)
	var gr := 50.0
	var top_kmh := maxf(float(player.spec.get("top_speed", 50.0)) * 3.6, 60.0)
	var k := clampf(float(kmh) / top_kmh, 0.0, 1.1)
	var a0 := deg_to_rad(150.0)
	var sweep := deg_to_rad(240.0)
	draw_arc(gc, gr, a0, a0 + sweep, 48, Color(1, 1, 1, 0.12), 4.0, true)
	if k > 0.005:
		var gcol := UiStyle.WHITE.lerp(UiStyle.AMBER, smoothstep(0.75, 0.95, k)).lerp(UiStyle.RED, smoothstep(1.0, 1.08, k))
		draw_arc(gc, gr, a0, a0 + sweep * minf(k, 1.0), 48, gcol, 4.0, true)
	for i in 9:   # ticks every eighth of the sweep
		var ang := a0 + sweep * i / 8.0
		var d := Vector2(cos(ang), sin(ang))
		draw_line(gc + d * (gr + 5.0), gc + d * (gr + (9.0 if i % 2 == 0 else 7.0)), Color(1, 1, 1, 0.28), 1.5, true)
	var w := UiStyle.text_width(t, 40, "black")
	UiStyle.text(self, Vector2(cx - w * 0.5, gc.y + 12), t, 40, UiStyle.WHITE, "black")
	var unit := "KM/H"
	var uw := UiStyle.text_width(unit, 10, "bold")
	UiStyle.text(self, Vector2(cx - uw * 0.5, gc.y + 28), unit, 10, UiStyle.DIM, "bold")
	var gt := "R" if player.forward_speed < -0.5 else str(player.gear)
	var gw := UiStyle.text_width(gt, 14, "black")
	UiStyle.text(self, Vector2(cx - gw * 0.5, gc.y - 22), gt, 14, Color(UiStyle.AMBER, 0.9), "black")
	# Damage: a bar that drains (the engine never dies, the bodywork does),
	# a top-down diagram of the panels, and the way to the nearest repair.
	var bw := 150.0
	var bx := cx - bw * 0.5
	var bar_y := by - 6
	draw_rect(Rect2(bx, bar_y, bw, 3), Color(1, 1, 1, 0.14))
	var hcol := UiStyle.WHITE.lerp(UiStyle.AMBER, clampf((0.8 - player.health) * 2.5, 0.0, 1.0)).lerp(UiStyle.RED, clampf((0.45 - player.health) * 3.0, 0.0, 1.0))
	draw_rect(Rect2(bx, bar_y, bw * player.health, 3), hcol)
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
		UiStyle.text(self, Vector2(bx, bar_y - 6), lbl, 10, Color(hcol, 0.8), "bold")
	_draw_car_diagram(Vector2(cx - 112, by - 74))
	if repairs and repairs.active and (player.health < 0.9 or lost > 0 or player.puncture > 0.0 or player.mech_damage() > 0.08):
		var rp := repairs.nearest(player.global_position)
		if rp != Vector3.INF:
			var dist := player.global_position.distance_to(rp)
			var rt := "REPAIR  %d m" % int(dist)
			var rw := UiStyle.text_width(rt, 13, "black")
			var ry := gc.y - 76
			var a := 0.65 + 0.35 * sin(Time.get_ticks_msec() * 0.006) if player.health < 0.5 else 0.85
			UiStyle.text(self, Vector2(cx - rw * 0.5 + 10, ry), rt, 13, Color(UiStyle.GREEN, a), "black")
			# Arrow toward it, relative to where the camera looks.
			if minimap and minimap.camera:
				var to := rp - player.global_position
				var yaw: float = minimap.camera.view_yaw()
				var f := Vector2(-sin(yaw), -cos(yaw))
				var r := Vector2(-f.y, f.x)
				var d2 := Vector2(to.x, to.z)
				var ang := atan2(d2.dot(r), d2.dot(f))
				var ac := Vector2(cx - rw * 0.5 - 4, ry - 5)
				var pts := PackedVector2Array([Vector2(0, -7), Vector2(5, 5), Vector2(0, 2), Vector2(-5, 5)])
				for i in pts.size():
					pts[i] = ac + pts[i].rotated(ang)
				draw_colored_polygon(pts, Color(UiStyle.GREEN, a))
	if kit and not touch_mode:
		_draw_kit_keys(s)
	if float(player.spec.get("nitro", 0.0)) > 0.0:
		# Nitro: an inner arc on the gauge, siren blue.
		draw_arc(gc, gr - 8.0, a0, a0 + sweep, 40, Color(UiStyle.BLUE, 0.18), 3.0, true)
		draw_arc(gc, gr - 8.0, a0, a0 + sweep * player.nitro_amount, 40, UiStyle.BLUE, 3.0, true)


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
		return UiStyle.WHITE.lerp(UiStyle.AMBER, clampf((0.75 - v) * 2.5, 0.0, 1.0)).lerp(UiStyle.RED, clampf((0.4 - v) * 3.0, 0.0, 1.0))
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
		UiStyle.pill(self, r, Color(0, 0, 0, 0.5))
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
	var ctr := vp * 0.5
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
			var e := Vector2(vp.x * 0.42, vp.y * 0.38)
			var at := ctr + dir * e
			var tip := at + dir * 18.0
			var side := Vector2(-dir.y, dir.x) * 13.0
			draw_colored_polygon(PackedVector2Array([tip, at + side, at - side]), col)
			draw_polyline(PackedVector2Array([tip, at + side, at - side, tip]), Color(0, 0, 0, 0.6), 1.5, true)


## Drift gauge (no sound needed): an arc under the car whose length is the
## slide angle and whose side is the slide's direction, with the drift time;
## the 360 is a ring that fills as the car comes round.
var _drift_vis := 0.0
var _drift_side_vis := 1.0
func _draw_drift(vp: Vector2) -> void:
	if player == null or arena:
		return
	var dt := get_process_delta_time()
	var on := player.drift_amt > 0.3 or player.spin_active
	_drift_vis = move_toward(_drift_vis, 1.0 if on else 0.0, dt * (6.0 if on else 3.0))
	if _drift_vis <= 0.01:
		return
	var a := _drift_vis
	# Round the speedometer (below the car, never over it).
	var c := Vector2(vp.x * 0.5, _safe.end.y - 58.0)
	if player.spin_active:
		var r := 66.0
		draw_arc(c, r, 0, TAU, 48, Color(0, 0, 0, 0.4 * a), 8.0, true)
		var sgn := -1.0 if player.spin_side < 0.0 else 1.0
		draw_arc(c, r, -PI / 2, -PI / 2 + sgn * TAU * player.spin_progress, 48, Color(UiStyle.AMBER, a), 6.0, true)
		var t := "360"
		var w := UiStyle.text_width(t, 22, "black")
		UiStyle.text(self, c + Vector2(-w * 0.5, -r - 12), t, 22, Color(UiStyle.AMBER, a), "black")
		return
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
	var c := vp * Vector2(0.5, 0.56)
	var b := director.bust
	var r := 46.0
	draw_arc(c, r, 0, TAU, 48, Color(0, 0, 0, 0.45), 9.0, true)
	draw_arc(c, r, -PI / 2, -PI / 2 + TAU * b, 48, UiStyle.RED.lerp(UiStyle.WHITE, 0.5 * sin(Time.get_ticks_msec() * 0.02) + 0.5), 7.0, true)
	var t := "BUSTED" if b > 0.98 else "GET OUT!"
	var w := UiStyle.text_width(t, 22, "black")
	UiStyle.text(self, c + Vector2(-w * 0.5, 8), t, 22, UiStyle.WHITE, "black")
