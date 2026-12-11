class_name TourneyHud
extends Control
## Sky Tournament overlay: the lobby, round cards, countdown, the qualified
## counter, race position, the elimination feed, name tags over the cars,
## spectating controls, round results and the champion.

var t: Tournament
var game: Node
var _btn_prev: Button
var _btn_next: Button
var _btn_leave: Button
var _btn_skip: Button
var _confetti: Array = []        # [pos, vel, colour, spin, age]
var _stamp_t := -1.0
var _stamp := ""
var _stamp_col := Color.WHITE
var _last_phase := -1

## Badges are drawn (no font glyphs: iOS has no fallback for most of them).
static func draw_badge(ci: CanvasItem, c: Vector2, r: float, badge: String, col: Color) -> void:
	var s := r
	match badge:
		"bolt":
			ci.draw_colored_polygon(PackedVector2Array([c + Vector2(0.15, -1) * s, c + Vector2(-0.5, 0.1) * s, c + Vector2(-0.05, 0.1) * s,
				c + Vector2(-0.2, 1) * s, c + Vector2(0.5, -0.15) * s, c + Vector2(0.05, -0.15) * s]), col)
		"crown":
			ci.draw_colored_polygon(PackedVector2Array([c + Vector2(-0.8, 0.55) * s, c + Vector2(-0.85, -0.5) * s, c + Vector2(-0.4, 0.0) * s,
				c + Vector2(0.0, -0.7) * s, c + Vector2(0.4, 0.0) * s, c + Vector2(0.85, -0.5) * s, c + Vector2(0.8, 0.55) * s]), col)
		"star", "spark":
			var pts := PackedVector2Array()
			var n := 5 if badge == "star" else 4
			for i in n * 2:
				var a := -PI * 0.5 + PI * i / n
				var rr := (0.95 if i % 2 == 0 else (0.42 if badge == "star" else 0.25)) * s
				pts.append(c + Vector2(cos(a), sin(a)) * rr)
			ci.draw_colored_polygon(pts, col)
		"flame":
			var pts2 := PackedVector2Array()
			for i in 20:
				var a2 := TAU * i / 20.0
				var rr2 := 0.55 * s
				var p2 := Vector2(sin(a2) * rr2, -cos(a2) * rr2 * 1.0)
				if cos(a2) > 0.0:
					p2.y -= cos(a2) * cos(a2) * 0.55 * s
					p2.x *= 1.0 - cos(a2) * 0.6
				pts2.append(c + p2 + Vector2(0, 0.25 * s))
			ci.draw_colored_polygon(pts2, col)
		"skull":
			ci.draw_circle(c + Vector2(0, -0.12) * s, 0.62 * s, col)
			ci.draw_rect(Rect2(c + Vector2(-0.35, 0.2) * s, Vector2(0.7, 0.55) * s), col)
			var bg := Color(0.04, 0.04, 0.08)
			ci.draw_circle(c + Vector2(-0.24, -0.1) * s, 0.17 * s, bg)
			ci.draw_circle(c + Vector2(0.24, -0.1) * s, 0.17 * s, bg)
		"wing":
			for k in 3:
				var o := Vector2(0, (k - 1) * 0.42) * s
				ci.draw_colored_polygon(PackedVector2Array([c + o + Vector2(-0.8, -0.15) * s, c + o + Vector2(0.8, -0.3) * s,
					c + o + Vector2(0.55, 0.05) * s, c + o + Vector2(-0.8, 0.1) * s]), col)
		"heart":
			ci.draw_circle(c + Vector2(-0.3, -0.2) * s, 0.36 * s, col)
			ci.draw_circle(c + Vector2(0.3, -0.2) * s, 0.36 * s, col)
			ci.draw_colored_polygon(PackedVector2Array([c + Vector2(-0.64, -0.08) * s, c + Vector2(0.64, -0.08) * s, c + Vector2(0, 0.75) * s]), col)
		"diamond":
			ci.draw_colored_polygon(PackedVector2Array([c + Vector2(0, -0.9) * s, c + Vector2(0.65, 0) * s, c + Vector2(0, 0.9) * s, c + Vector2(-0.65, 0) * s]), col)
		"moon":
			ci.draw_circle(c, 0.7 * s, col)
			ci.draw_circle(c + Vector2(0.32, -0.22) * s, 0.58 * s, Color(0.04, 0.04, 0.08))
		"eye":
			var pts3 := PackedVector2Array()
			for i in 24:
				var a3 := TAU * i / 24.0
				pts3.append(c + Vector2(cos(a3) * 0.85, sin(a3) * 0.48) * s)
			ci.draw_colored_polygon(pts3, col)
			ci.draw_circle(c, 0.3 * s, Color(0.04, 0.04, 0.08))
			ci.draw_circle(c, 0.13 * s, col)
		"paw":
			ci.draw_circle(c + Vector2(0, 0.28) * s, 0.38 * s, col)
			for t in [Vector2(-0.52, -0.2), Vector2(-0.18, -0.5), Vector2(0.18, -0.5), Vector2(0.52, -0.2)]:
				ci.draw_circle(c + t * s, 0.17 * s, col)
		_:
			ci.draw_circle(c, 0.6 * s, col)


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_btn_prev = _button("‹", "ghost", func(): if t: t.spectate(-1))
	_btn_next = _button("›", "ghost", func(): if t: t.spectate(1))
	_btn_leave = _button("RESULTS", "primary", func(): if t: t.forfeit())
	_btn_skip = _button("READY", "primary", func():
		if t and t.phase == Tournament.Phase.LOBBY:
			t.phase_t = Tournament.LOBBY_T)
	visible = false


func _button(txt: String, kind: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	UiStyle.style_button(b, kind, 18)
	b.pressed.connect(func():
		if game and game.has_method("ui_click"):
			game.ui_click()
		cb.call())
	b.visible = false
	add_child(b)
	return b


func bind(p_t: Tournament) -> void:
	t = p_t
	visible = t != null and not (game and game.args.has("clean"))
	_confetti.clear()
	_last_phase = -1


func stamp(text: String, col: Color) -> void:
	_stamp = text
	_stamp_col = col
	_stamp_t = 0.0


func _safe() -> Rect2:
	var vp := get_viewport_rect().size
	var r := Rect2(Vector2(16, 12), vp - Vector2(32, 24))
	if OS.has_feature("mobile"):
		var sa := DisplayServer.get_display_safe_area()
		var ss := DisplayServer.screen_get_size()
		if ss.x > 0 and ss.y > 0:
			var k := vp / Vector2(ss)
			r = Rect2(Vector2(sa.position) * k + Vector2(10, 8), Vector2(sa.size) * k - Vector2(20, 16))
	return r


func _process(dt: float) -> void:
	if t == null or t.racers.is_empty() or t.phase == Tournament.Phase.DONE or not is_instance_valid(t.me.car) \
			or (game and game.args.has("clean")):
		visible = false
		return
	visible = true
	if _stamp_t >= 0.0:
		_stamp_t += dt / maxf(Engine.time_scale, 0.05)
		if _stamp_t > 2.6:
			_stamp_t = -1.0
	if t.phase != _last_phase:
		_last_phase = t.phase
		if t.phase == Tournament.Phase.CHAMPION:
			_burst(70)
	if t.phase == Tournament.Phase.CHAMPION and randf() < dt * 6.0:
		_burst(6)
	var vp := get_viewport_rect().size
	for c in _confetti:
		c[1].y += 260.0 * dt
		c[1].x *= 1.0 - dt * 0.6
		c[0] += c[1] * dt
		c[4] += dt
	_confetti = _confetti.filter(func(c): return c[4] < 4.0 and c[0].y < vp.y + 20.0)
	# Buttons.
	var s := _safe()
	var spect := t.phase in [Tournament.Phase.RUNNING, Tournament.Phase.ROUND_OVER] and t.me and t.me.state != "in"
	_btn_prev.visible = spect
	_btn_next.visible = spect
	_btn_leave.visible = spect and t.me.state == "out"
	_btn_skip.visible = t.phase == Tournament.Phase.LOBBY and t.phase_t > 1.5
	var by := s.end.y - 58.0
	_btn_prev.position = Vector2(vp.x * 0.5 - 220.0, by)
	_btn_prev.size = Vector2(64, 48)
	_btn_next.position = Vector2(vp.x * 0.5 + 156.0, by)
	_btn_next.size = Vector2(64, 48)
	_btn_leave.position = Vector2(s.end.x - 190.0, by)
	_btn_leave.size = Vector2(190, 48)
	_btn_skip.position = Vector2(s.end.x - 200.0, s.end.y - 60.0)
	_btn_skip.size = Vector2(200, 52)
	queue_redraw()


func _burst(n: int) -> void:
	var vp := get_viewport_rect().size
	var cols := [TourneyKit.PINK, TourneyKit.CYAN, TourneyKit.LEMON, TourneyKit.LIME, TourneyKit.GRAPE, Color.WHITE, UiStyle.RED]
	for i in n:
		_confetti.append([Vector2(randf() * vp.x, -10.0 - randf() * 80.0), Vector2(randf_range(-80, 80), randf_range(40, 220)),
			cols[randi() % cols.size()], randf() * TAU, 0.0])


func _draw() -> void:
	if t == null or t.racers.is_empty():
		return
	var vp := get_viewport_rect().size
	var s := _safe()
	match t.phase:
		Tournament.Phase.LOBBY:
			_draw_lobby(vp, s)
		Tournament.Phase.INTRO:
			_draw_round_card(vp, s)
		Tournament.Phase.COUNTDOWN:
			_draw_tags(vp)
			_draw_top(vp, s)
			_draw_countdown(vp)
		Tournament.Phase.RUNNING:
			_draw_tags(vp)
			_draw_top(vp, s)
			_draw_feed(s)
			_draw_spectate(vp, s)
			if t.clock < 0.9:
				_draw_go(vp)
		Tournament.Phase.ROUND_OVER:
			_draw_round_over(vp, s)
		Tournament.Phase.CHAMPION:
			_draw_champion(vp, s)
	for c in _confetti:
		var a := clampf(4.0 - c[4], 0.0, 1.0)
		var w := 4.0 + 3.0 * absf(sin(c[3] + c[4] * 6.0))
		draw_rect(Rect2(c[0], Vector2(w, 9.0)), Color(c[2], a))
	if _stamp_t >= 0.0:
		_draw_stamp(vp)


# ------------------------------------------------------------------ lobby

func _draw_lobby(vp: Vector2, s: Rect2) -> void:
	draw_rect(Rect2(Vector2.ZERO, vp), Color(0.02, 0.02, 0.05, 0.55))
	var x0 := s.position.x + 24.0
	var y0 := s.position.y + 46.0
	UiStyle.slash(self, Vector2(x0, y0 - 30), 7, 32)
	UiStyle.text(self, Vector2(x0 + 22, y0), "SKY TOURNAMENT", 36, UiStyle.WHITE, "display")
	var sky: String = Tournament.SKIES[t.sky]["label"]
	var joined := clampi(int(t.phase_t / 0.16) + 1, 1, t.racers.size())
	var sub := "MATCHMAKING  %d / %d" % [joined, t.racers.size()] if joined < t.racers.size() else "LOBBY FULL  ·  %s RUN  ·  3 ROUNDS" % sky
	UiStyle.text(self, Vector2(x0 + 24, y0 + 24), sub, 14, UiStyle.SILVER if joined >= t.racers.size() else UiStyle.DIM, "caps")
	# Our card, big.
	var me := t.me
	var pr := Rect2(x0, y0 + 44, 250, 96)
	UiStyle.slant(self, pr, Color(UiStyle.BLACK, 0.8), 0.12)
	UiStyle.slant(self, Rect2(pr.position, Vector2(6, pr.size.y)), me.colour(), 0.12)
	_badge(Vector2(pr.position.x + 40, pr.position.y + 40), 22.0, me)
	UiStyle.text(self, pr.position + Vector2(72, 36), me.label(), 22, UiStyle.WHITE, "heavy")
	UiStyle.text(self, pr.position + Vector2(72, 58), "LEVEL %d" % int(me.info["level"]), 13, me.colour().lightened(0.2), "caps")
	var prof: Dictionary = SaveData.data.get("tourney", {})
	UiStyle.text(self, pr.position + Vector2(72, 80), "%d CROWNS  ·  %d PLAYED" % [int(prof.get("wins", 0)), int(prof.get("played", 0))], 12, UiStyle.DIM, "caps")
	# The field joining: a grid of name plates.
	var cols := 4
	var gx := x0 + 280.0
	var cw := minf((s.end.x - gx) / cols - 8.0, 190.0)
	for i in joined:
		var rc: Tournament.Racer = t.racers[i]
		var col := i % cols
		var row := i / cols
		var r := Rect2(gx + col * (cw + 8.0), y0 - 30.0 + row * 38.0, cw, 32)
		var age := t.phase_t - i * 0.16
		var a := clampf(age / 0.25, 0.0, 1.0)
		r.position.x += (1.0 - a) * 30.0
		UiStyle.slant(self, r, Color(UiStyle.BLACK, 0.72 * a), 0.18)
		UiStyle.slant(self, Rect2(r.position, Vector2(4, r.size.y)), Color(rc.colour(), a), 0.18)
		_badge(r.position + Vector2(20, 16), 10.0, rc, a)
		UiStyle.text(self, r.position + Vector2(36, 21), rc.label(), 14, Color(UiStyle.WHITE if rc != me else rc.colour().lightened(0.4), a), "semibold")
		UiStyle.text(self, r.position + Vector2(cw - 30, 21), "%d" % int(rc.info["level"]), 12, Color(UiStyle.DIM, a * 0.9), "caps")
	if joined >= t.racers.size():
		var left := maxf(0.0, Tournament.LOBBY_T - t.phase_t)
		UiStyle.text(self, Vector2(x0, s.end.y - 20), "STARTING IN %d" % ceili(left), 18, UiStyle.WHITE, "black")


func _badge(c: Vector2, r: float, rc: Tournament.Racer, a := 1.0) -> void:
	draw_circle(c, r, Color(rc.colour(), a))
	draw_circle(c, r * 0.82, Color(0.04, 0.04, 0.08, a))
	draw_badge(self, c, r * 0.58, str(rc.info.get("badge", "bolt")), Color(rc.colour().lightened(0.3), a))


# ------------------------------------------------------------------ cards

func _draw_round_card(vp: Vector2, _s: Rect2) -> void:
	var f := t.phase_t
	var a := clampf(f / 0.4, 0.0, 1.0) * (1.0 - clampf((f - Tournament.INTRO_T + 0.5) / 0.5, 0.0, 1.0))
	var ri := t.round_info()
	var y := vp.y * 0.72
	var x := vp.x * 0.08 + (1.0 - clampf(f / 0.5, 0.0, 1.0)) * -60.0
	var name: String = ri["name"]
	var title := t.venue_title().to_upper()
	var tw := maxf(UiStyle.text_width(title, 52, "display"), UiStyle.text_width(name, 18, "caps")) + 80.0
	UiStyle.slant(self, Rect2(x - 26, y - 92, tw + 40, 150), Color(UiStyle.BLACK, 0.7 * a), 0.2)
	UiStyle.slant(self, Rect2(x - 36, y - 92, 10, 150), Color(UiStyle.RED, a), 0.2)
	UiStyle.text(self, Vector2(x, y - 58), name + "  ·  " + str(t.entrants().size()) + " DRIVERS", 16, Color(UiStyle.SILVER, a), "caps")
	UiStyle.text(self, Vector2(x, y - 6), title, 52, Color(UiStyle.WHITE, a), "display")
	UiStyle.rule(self, Vector2(x - 6, y + 8), (tw - 30) * clampf((f - 0.3) / 0.5, 0.0, 1.0), Color(UiStyle.RED, a), 2.0)
	UiStyle.text(self, Vector2(x, y + 34), t.venue_rule(), 15, Color(UiStyle.WHITE, 0.85 * a), "semibold")
	# Qualify chips.
	var k := t.keep()
	var chip := ("%d QUALIFY" % k) if k > 1 else "WINNER TAKES THE CROWN"
	var cw := UiStyle.text_width(chip, 13, "caps") + 26.0
	UiStyle.slant(self, Rect2(vp.x - vp.x * 0.08 - cw, y - 92, cw, 26), Color(UiStyle.RED, a), 0.3)
	UiStyle.text(self, Vector2(vp.x - vp.x * 0.08 - cw + 13, y - 74), chip, 13, Color(UiStyle.WHITE, a), "caps")


func _draw_countdown(vp: Vector2) -> void:
	var left := Tournament.COUNTDOWN_T - t.phase_t
	var txt := str(ceili(left))
	var f := 1.0 - fmod(left, 1.0)
	var size := int(130 + 40 * (1.0 - f))
	var a := clampf(2.0 - f * 1.4, 0.0, 1.0)
	# (VD-15: measured with the font it is drawn in – it sat off centre –
	# and the rule line kept clear of the digit's largest size, on a plate:
	# it ran into the "3" over the bright track.)
	var w := UiStyle.text_width(txt, size, "black")
	var y := vp.y * 0.45 + size * 0.35
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5 + 4, y + 4), txt, size, Color(0, 0, 0, 0.5 * a), "black")
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y), txt, size, Color(UiStyle.WHITE, a), "black")
	var sub := t.venue_rule().to_upper()
	var sw := UiStyle.text_width(sub, 18, "black")
	var sy := vp.y * 0.45 + 170 * 0.35 + 46
	draw_rect(Rect2(vp.x * 0.5 - sw * 0.5 - 16, sy - 19, sw + 32, 27), Color(0, 0, 0, 0.42))
	UiStyle.text(self, Vector2(vp.x * 0.5 - sw * 0.5, sy), sub, 18, Color(UiStyle.WHITE, 0.92), "black")


func _draw_go(vp: Vector2) -> void:
	var f := t.clock / 0.9
	var size := int(150 + 60 * f)
	var a := clampf(1.6 - f * 1.6, 0.0, 1.0)
	var w := UiStyle.text_width("GO!", size, "display")
	var y := vp.y * 0.45 + size * 0.35
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5 + 4, y + 4), "GO!", size, Color(0, 0, 0, 0.5 * a), "black")
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y), "GO!", size, Color(TourneyKit.LEMON, a), "black")


# ------------------------------------------------------------------ live

func _draw_top(vp: Vector2, s: Rect2) -> void:
	var touch_off: float = 62.0 if game and game.get("hud") and game.hud.touch_mode else 0.0
	var x := s.position.x + touch_off
	var y := s.position.y
	var ri := t.round_info()
	UiStyle.text(self, Vector2(x, y + 16), str(ri["name"]) + "  ·  " + t.venue_title().to_upper(), 13, UiStyle.SILVER, "caps")
	if t.is_race():
		var pos := t.race_pos(t.me)
		if t.me.state == "in":
			UiStyle.text(self, Vector2(x, y + 58), "%d" % pos, 46, UiStyle.WHITE, "display")
			var pw := UiStyle.text_width("%d" % pos, 46, "display")
			UiStyle.text(self, Vector2(x + pw + 4, y + 40), _ord(pos), 18, UiStyle.DIM, "black")
			UiStyle.text(self, Vector2(x + pw + 4, y + 58), "/ %d" % t.entrants().size(), 14, UiStyle.DIM, "caps")
		var tm := t.clock
		UiStyle.text(self, Vector2(x, y + 82), UiStyle.time_str(tm), 16, UiStyle.DIM, "semibold")
	else:
		var n := t.live().size()
		UiStyle.text(self, Vector2(x, y + 58), "%d" % n, 46, UiStyle.WHITE, "display")
		var nw := UiStyle.text_width("%d" % n, 46, "display")
		UiStyle.text(self, Vector2(x + nw + 6, y + 40), "LEFT", 16, UiStyle.DIM, "black")
		UiStyle.text(self, Vector2(x + nw + 6, y + 58), "KO %d" % t.me.kos, 14, Color(UiStyle.RED_HOT, 0.9), "caps")
		var sv := t.venue as TourneySurvival
		if sv and sv.sudden:
			var blink := fmod(Time.get_ticks_msec() / 1000.0 * 2.0, 1.0) < 0.7
			var sd := "SUDDEN DEATH"
			var sw := UiStyle.text_width(sd, 12, "caps")
			UiStyle.slant(self, Rect2(x, y + 70, sw + 22, 20), Color(UiStyle.RED, 0.9 if blink else 0.55), 0.3)
			UiStyle.text(self, Vector2(x + 11, y + 85), sd, 12, UiStyle.WHITE, "caps")
	# Top centre: the qualifying counter (pips).
	var k := t.keep()
	var cx := vp.x * 0.5
	if t.is_race():
		var q := t.finish_order.size()
		var label := "QUALIFIED  %d / %d" % [q, k]
		var lw := UiStyle.text_width(label, 16, "black")
		UiStyle.slant(self, Rect2(cx - lw * 0.5 - 22, y - 2, lw + 44, 30), Color(UiStyle.BLACK, 0.66), 0.3)
		UiStyle.text(self, Vector2(cx - lw * 0.5, y + 20), label, 16, UiStyle.WHITE, "black")
		var pw2 := 10.0
		var x0 := cx - k * (pw2 + 3.0) * 0.5
		for i in k:
			var on := i < q
			var col := TourneyKit.LIME if on else Color(1, 1, 1, 0.16)
			if on and t.finish_order[i] == t.me:
				col = TourneyKit.LEMON
			UiStyle.slant(self, Rect2(x0 + i * (pw2 + 3.0), y + 34, pw2, 8), col, 0.4)
	elif k > 1:
		var label2 := "LAST %d QUALIFY" % k
		var lw2 := UiStyle.text_width(label2, 16, "black")
		UiStyle.slant(self, Rect2(cx - lw2 * 0.5 - 22, y - 2, lw2 + 44, 30), Color(UiStyle.BLACK, 0.66), 0.3)
		UiStyle.text(self, Vector2(cx - lw2 * 0.5, y + 20), label2, 16, UiStyle.WHITE, "black")
	else:
		var label3 := "LAST CAR STANDING"
		var lw3 := UiStyle.text_width(label3, 16, "black")
		UiStyle.slant(self, Rect2(cx - lw3 * 0.5 - 22, y - 2, lw3 + 44, 30), Color(UiStyle.RED, 0.85), 0.3)
		UiStyle.text(self, Vector2(cx - lw3 * 0.5, y + 20), label3, 16, UiStyle.WHITE, "black")


static func _ord(n: int) -> String:
	if n % 100 in [11, 12, 13]:
		return "TH"
	match n % 10:
		1: return "ST"
		2: return "ND"
		3: return "RD"
	return "TH"


func _draw_feed(s: Rect2) -> void:
	var y := s.position.y + 150.0
	var x := s.end.x
	for f in t.feed:
		var a := clampf(5.0 - float(f[2]), 0.0, 1.0) * clampf(float(f[2]) / 0.2, 0.0, 1.0)
		var txt: String = f[0]
		var w := UiStyle.text_width(txt, 13, "caps") + 26.0
		UiStyle.slant(self, Rect2(x - w, y, w, 24), Color(UiStyle.BLACK, 0.66 * a), 0.3)
		UiStyle.slant(self, Rect2(x - w - 6, y, 5, 24), Color(f[1], a), 0.3)
		UiStyle.text(self, Vector2(x - w + 12, y + 17), txt, 13, Color(UiStyle.WHITE, a), "caps")
		y += 28.0


## Names over the nearest cars (never more than eight).
func _draw_tags(vp: Vector2) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var cp := cam.global_position
	var list: Array = []
	for rc: Tournament.Racer in t.racers:
		if rc.parked or rc.state == "out" or not is_instance_valid(rc.car) or not rc.car.visible:
			continue
		if rc == t.me and rc.state == "in" and t.focus_car() == rc.car:
			continue
		var p := rc.car.global_position + Vector3.UP * 2.1
		var d := p.distance_to(cp)
		if d > 70.0 or cam.is_position_behind(p):
			continue
		list.append([d, rc, p])
	list.sort_custom(func(a, b): return a[0] < b[0])
	var placed: Array[Rect2] = []
	for e in list.slice(0, 8):
		var rc: Tournament.Racer = e[1]
		var sp := cam.unproject_position(e[2])
		if sp.x < -40 or sp.x > vp.x + 40 or sp.y < -20 or sp.y > vp.y:
			continue
		var a := clampf((70.0 - float(e[0])) / 20.0, 0.0, 1.0)
		var nm := rc.label()
		var size := 13 if float(e[0]) < 30.0 else 11
		var w := UiStyle.text_width(nm, size, "semibold")
		# (VD-15: nearer tags first; a farther one that would overlap moves
		# up a step at a time into clear space, or isn't drawn.)
		var box := Rect2(sp.x - w * 0.5 - 16, sp.y - 16, w + 26, 20)
		var clear := false
		for step in 4:
			if not placed.any(func(r: Rect2) -> bool: return r.grow(1.0).intersects(box)):
				clear = true
				break
			box.position.y -= 22.0
			sp.y -= 22.0
		if not clear:
			continue
		placed.append(box)
		var is_focus := t.focus_car() == rc.car
		UiStyle.slant(self, Rect2(sp.x - w * 0.5 - 16, sp.y - 16, w + 26, 20), Color(0, 0, 0, 0.55 * a), 0.25)
		draw_circle(Vector2(sp.x - w * 0.5 - 7, sp.y - 6), 4.0, Color(rc.colour(), a))
		UiStyle.text(self, Vector2(sp.x - w * 0.5 + 1, sp.y), nm, size, Color(TourneyKit.LEMON if is_focus else UiStyle.WHITE, a), "semibold")


func _draw_spectate(vp: Vector2, s: Rect2) -> void:
	if t.me.state == "in":
		return
	var fc := t.spectating
	var y := s.end.y - 58.0
	var head := "QUALIFIED  ·  WAITING FOR THE ROUND" if t.me.state == "done" else "ELIMINATED  ·  SPECTATING"
	var hw := UiStyle.text_width(head, 13, "caps")
	UiStyle.text(self, Vector2(vp.x * 0.5 - hw * 0.5, y - 12), head, 13, TourneyKit.LIME if t.me.state == "done" else UiStyle.RED_HOT, "caps")
	if fc == null:
		return
	var r := Rect2(vp.x * 0.5 - 148, y, 296, 48)
	UiStyle.slant(self, r, Color(UiStyle.BLACK, 0.74), 0.2)
	_badge(r.position + Vector2(30, 24), 14.0, fc)
	UiStyle.text(self, r.position + Vector2(54, 24), fc.label(), 18, UiStyle.WHITE, "heavy")
	var persona: String = TourneyRoster.PERSONAS.get(str(fc.info.get("persona", "")), {}).get("label", "")
	UiStyle.text(self, r.position + Vector2(54, 41), ("LVL %d  ·  %s" % [int(fc.info["level"]), persona.to_upper()]), 11, UiStyle.DIM, "caps")


# ------------------------------------------------------------------ results

func _draw_round_over(vp: Vector2, s: Rect2) -> void:
	var f := t.phase_t
	var a := clampf(f / 0.4, 0.0, 1.0)
	draw_rect(Rect2(Vector2.ZERO, vp), Color(0.02, 0.02, 0.05, 0.5 * a))
	var x0 := s.position.x + 30.0
	var y0 := s.position.y + 50.0
	var title := "ROUND OVER" if t.me.state != "out" else "ELIMINATED"
	UiStyle.slash(self, Vector2(x0, y0 - 30), 7, 32, UiStyle.RED)
	UiStyle.text(self, Vector2(x0 + 22, y0), title, 36, Color(UiStyle.WHITE, a), "display")
	var sub := "%s  ·  %s" % [str(t.round_info()["name"]), t.venue_title().to_upper()]
	UiStyle.text(self, Vector2(x0 + 24, y0 + 24), sub, 13, Color(UiStyle.SILVER, a), "caps")
	# Qualified (green) then out this round (red), in order.
	var cols := 4
	var cw := minf((s.size.x - 60.0) / cols - 8.0, 200.0)
	var list: Array = t.finish_order.duplicate() + t.out_order.duplicate()
	for i in list.size():
		var rc: Tournament.Racer = list[i]
		var q := i < t.finish_order.size()
		var r := Rect2(x0 + (i % cols) * (cw + 8.0), y0 + 50.0 + (i / cols) * 34.0, cw, 28)
		var ai := clampf((f - 0.3 - i * 0.04) / 0.2, 0.0, 1.0)
		UiStyle.slant(self, r, Color(UiStyle.BLACK, 0.74 * ai), 0.18)
		UiStyle.slant(self, Rect2(r.position, Vector2(5, r.size.y)), Color(TourneyKit.LIME if q else UiStyle.RED, ai), 0.18)
		var nm := rc.label()
		UiStyle.text(self, r.position + Vector2(14, 19), ("%d  " % (i + 1) if q else "×  ") + nm, 14,
			Color(TourneyKit.LEMON if rc == t.me else UiStyle.WHITE, ai * (1.0 if q else 0.6)), "semibold")


func _draw_champion(vp: Vector2, _s: Rect2) -> void:
	var ch := t.champion
	if ch == null:
		return
	var f := t.phase_t
	var a := clampf(f / 0.5, 0.0, 1.0)
	var mine := ch == t.me
	var head := "YOU WON THE CROWN!" if mine else "CHAMPION"
	var y := vp.y * 0.74
	var hw := UiStyle.text_width(head, 22, "black")
	UiStyle.text(self, Vector2(vp.x * 0.5 - hw * 0.5, y - 62), head, 22, Color(TourneyKit.LEMON, a), "black")
	var nm := ch.label().to_upper()
	var size := 64
	var w := UiStyle.text_width(nm, size, "display")
	UiStyle.slant(self, Rect2(vp.x * 0.5 - w * 0.5 - 40, y - 50, w + 80, 80), Color(UiStyle.BLACK, 0.7 * a), 0.2)
	UiStyle.slant(self, Rect2(vp.x * 0.5 - w * 0.5 - 50, y - 50, 10, 80), Color(ch.colour(), a), 0.2)
	UiStyle.text(self, Vector2(vp.x * 0.5 - w * 0.5, y + 12), nm, size, Color(UiStyle.WHITE, a), "display")
	var sub := "LEVEL %d  ·  %d KNOCKOUTS" % [int(ch.info["level"]), ch.kos]
	var sw := UiStyle.text_width(sub, 14, "caps")
	UiStyle.text(self, Vector2(vp.x * 0.5 - sw * 0.5, y + 48), sub, 14, Color(UiStyle.SILVER, a), "caps")


func _draw_stamp(vp: Vector2) -> void:
	var tt := _stamp_t
	var k := clampf(tt / 0.18, 0.0, 1.0)
	var sc := lerpf(1.7, 1.0, 1.0 - pow(1.0 - k, 3.0))
	var a := clampf(tt / 0.08, 0.0, 1.0) * clampf((2.6 - tt) / 0.4, 0.0, 1.0)
	var size := int(80 * sc)
	var w := UiStyle.text_width(_stamp, size, "display")
	var c := vp * Vector2(0.5, 0.4)
	var bh := 104.0 * minf(1.0, tt / 0.12)
	UiStyle.slant(self, Rect2(-40, c.y - bh * 0.5 - 26, vp.x + 80, bh), Color(UiStyle.BLACK, 0.6 * a), 0.06)
	UiStyle.text(self, Vector2(c.x - w * 0.5 + 5, c.y + size * 0.32 + 5), _stamp, size, Color(0, 0, 0, 0.5 * a), "display")
	UiStyle.text(self, Vector2(c.x - w * 0.5, c.y + size * 0.32), _stamp, size, Color(_stamp_col, a), "display")
