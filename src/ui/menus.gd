class_name Menus
extends Control
## Every menu screen, built in code with one theme:
##   title     NEVER STOP over the live attract chase: PLAY / GARAGE / RECORDS / SETTINGS
##   garage    rotating car preview (its own little studio world), stats,
##             buy / select, upgrades, paint, wheels
##   records   personal bests, lifetime totals, challenges, recent runs
##   settings  graphics, controls, camera, audio, accessibility
##   pause     resume / restart / settings / quit
##   results   BUSTED: the run in numbers, records, challenges, cash; RETRY first
## Works with touch (mouse emulation), mouse, keyboard and gamepad (focus).

var game: Node
var screens := {}
var current := ""
var _theme: Theme
var _results_rows: Array = []
var _count_t := 0.0
var _garage: GarageView
var _garage_sel := 0
var _garage_box: VBoxContainer
var _garage_info: Control
var _garage_dots: Dots
var _garage_cta: HBoxContainer
var _garage_tab := "performance"
var _garage_dir := 0   # which way the car list just moved (the showroom slides)
var _cash_labels: Array = []
var _cash_shown := -1
var _back_to := "title"
var _toast: Label
var _toast_t := 0.0
var _back_to_about := "title"
var _mode_sel := "chase"         # title: the mode PLAY starts
var _mode_cards: Array = []
var _play_btn: PlayButton
var _car_switch_t := 0.0
var _car_switch_pending := false
var _mode_detail: ModeDetail
var _daily_shown := false
var _curtain: Wipe               # slanted wipe between menu and chase
var _curtain_busy := false
var _intro_hold_until := 0     # msec: title blocks wait for the loading screen's fade


## Start-up: hold the title's entrance until the loading screen has faded.
func hold_intro(sec: float) -> void:
	_intro_hold_until = Time.get_ticks_msec() + int(sec * 1000.0)


func setup(p_game: Node) -> void:
	game = p_game
	_garage_tab = str(game.args.get("garage-tab", _garage_tab))  # (captures)
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_IGNORE
	_theme = _make_theme()
	theme = _theme
	for n in ["title", "garage", "maps", "records", "settings", "pause", "results", "help", "about", "profile"]:
		var c := Control.new()
		c.name = n
		c.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		c.mouse_filter = MOUSE_FILTER_IGNORE
		c.visible = false
		add_child(c)
		screens[n] = c
	_toast = Label.new()
	_toast.add_theme_font_size_override("font_size", 18)
	_toast.add_theme_font_override("font", UiStyle.font("caps"))
	var tsb := UiStyle.row_style(Color(UiStyle.GRAPHITE, 0.94), UiStyle.RED)
	tsb.skew = Vector2(UiStyle.SLANT * 0.6, 0)
	tsb.content_margin_left = 22
	tsb.content_margin_right = 22
	_toast.add_theme_stylebox_override("normal", tsb)
	_toast.set_anchors_and_offsets_preset(PRESET_CENTER_BOTTOM)
	_toast.position.y -= 90
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.modulate.a = 0.0
	add_child(_toast)
	_curtain = Wipe.new()
	_curtain.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_curtain.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(_curtain)
	_build_title()
	get_viewport().gui_focus_changed.connect(_on_focus)
	var start: String = game.args.get("menu", "")
	if start != "" and screens.has(start):
		show_screen.call_deferred(start)


## Visible buttons' centres as fractions of the viewport, by label (web tests).
func button_centres() -> Dictionary:
	var out := {}
	var vp := get_viewport_rect().size
	for b in find_children("*", "Button", true, false):
		var bt := b as Button
		if bt.is_visible_in_tree() and bt.text != "":
			var c := bt.get_global_rect().get_center()
			out[bt.text] = [c.x / vp.x, c.y / vp.y]
	return out


## Controller / keyboard: B or Esc goes back (or resumes from pause);
## LB / RB or Q / E switch car in the garage.
func _unhandled_input(ev: InputEvent) -> void:
	if not ev.is_pressed() or ev.is_echo():
		return
	if current == "garage" and _garage_box:
		var d := 0
		if ev is InputEventJoypadButton:
			var jb := (ev as InputEventJoypadButton).button_index
			d = -1 if jb == JOY_BUTTON_LEFT_SHOULDER else (1 if jb == JOY_BUTTON_RIGHT_SHOULDER else 0)
		elif ev is InputEventKey:
			var kc := (ev as InputEventKey).physical_keycode
			d = -1 if kc == KEY_Q else (1 if kc == KEY_E else 0)
		if d != 0:
			_garage_pick(d)
			get_viewport().set_input_as_handled()
			return
	if ev.is_action("ui_cancel") or (ev is InputEventJoypadButton and (ev as InputEventJoypadButton).button_index == JOY_BUTTON_B):
		match current:
			"pause":
				game.resume()
			"settings":
				Settings.save()
				show_screen(_back_to)
			"garage", "maps", "records", "help", "about":
				show_screen(_back_to)
			_:
				return
		get_viewport().set_input_as_handled()


func toast(t: String) -> void:
	_toast.text = t
	_toast_t = 2.2


func _process(dt: float) -> void:
	if _car_switch_pending:
		_car_switch_t -= dt
		if _car_switch_t <= 0.0:
			_apply_car_switch()
	_toast_t -= dt
	_toast.modulate.a = clampf(_toast_t * 2.0, 0.0, 1.0)
	_toast.position.x = (get_viewport_rect().size.x - _toast.size.x) * 0.5
	if current == "results":
		_count_t += dt
		for r in _results_rows:
			var k := clampf((_count_t - float(r[3])) / 0.6, 0.0, 1.0)
			var txt: String = r[1].call(k)
			if r[0] is Label:
				if (r[0] as Label).text != txt and k > 0.0 and k < 1.0 and _count_t - _tick_at > 0.11:
					_tick_at = _count_t
					Settings.haptic(4, 0.12)
				(r[0] as Label).text = txt
			elif is_instance_valid(r[0]):
				r[0].set("text", txt)
		if not _final_landed and _count_t > 1.85:
			_land_final()
	# Only when the balance changes (and drop labels of rebuilt screens:
	# the list used to grow with every screen built).
	var cash := SaveData.cash()
	if cash != _cash_shown:
		_cash_shown = cash
		_cash_labels = _cash_labels.filter(func(l): return is_instance_valid(l))
		for l in _cash_labels:
			(l as Label).text = "$" + UiStyle.thousands(cash)


func show_screen(name: String) -> void:
	_apply_car_switch()
	for k in screens:
		(screens[k] as Control).visible = false
	if _garage and name != "garage":
		_garage.queue_free()
		_garage = null
	if game and game.has_method("garage_open"):
		game.garage_open(name == "garage")
	current = name
	if name == "":
		return
	var c: Control = screens[name]
	for ch in c.get_children():
		ch.queue_free()
	match name:
		"title": _build_title()
		"garage": _build_garage()
		"maps": _build_maps()
		"records": _build_records()
		"settings": _build_settings()
		"pause": _build_pause()
		"help": _build_help()
		"about": _build_about()
		"profile": _build_profile()
	c.visible = true
	_focus_first.call_deferred(c)


## Keyboard / controller moving between buttons: a tiny tick (not on touch,
## where the press itself clicks).
var _focus_ms := 0
func _on_focus(n: Control) -> void:
	if current == "" or not is_ancestor_of(n) or DisplayServer.is_touchscreen_available():
		return
	var now := Time.get_ticks_msec()
	if now - _focus_ms > 60 and game.audio and Input.get_last_mouse_velocity().length() < 1.0:
		game.audio.ui_tick()
	_focus_ms = now


func _focus_first(c: Control) -> void:
	var main := c.find_child("PLAY", true, false)
	if main is Button and (main as Button).is_visible_in_tree():
		(main as Button).grab_focus()
		return
	for b in c.find_children("*", "Button", true, false):
		if (b as Button).visible and not (b as Button).disabled:
			(b as Button).grab_focus()
			return


# ---------------------------------------------------------------- theme
func _make_theme() -> Theme:
	return UiStyle.make_theme()


## Primary = the red call to action (one per screen); otherwise the graphite
## secondary. Labels are set in capitals (motorsport type).
func _btn(text: String, cb: Callable, primary := false, size := 22) -> Button:
	var b := Button.new()
	b.text = text.to_upper()
	b.focus_mode = Control.FOCUS_ALL
	UiStyle.style_button(b, "primary" if primary else "secondary", size)
	b.custom_minimum_size = Vector2(240, 54)
	b.pressed.connect(func():
		if game.has_method("ui_click"):
			game.ui_click()
		Settings.haptic(8, 0.25)
		cb.call())
	return b


func _label(text: String, size := 18, col := UiStyle.WHITE, weight := "bold") -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_font_override("font", UiStyle.font(weight))
	l.add_theme_color_override("font_color", col)
	return l


## Margins are kept clear of the notch / home indicator (see _insets).
func _margin(c: Control, l: int, t: int, r: int, b: int) -> MarginContainer:
	var m := MarginContainer.new()
	m.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	var ins := _insets(l, t, r, b)
	m.add_theme_constant_override("margin_left", int(ins.x))
	m.add_theme_constant_override("margin_top", int(ins.y))
	m.add_theme_constant_override("margin_right", int(ins.z))
	m.add_theme_constant_override("margin_bottom", int(ins.w))
	m.mouse_filter = MOUSE_FILTER_IGNORE
	c.add_child(m)
	return m


func _cash_label(size := 22) -> Label:
	var l := _label("$" + UiStyle.thousands(SaveData.cash()), size, UiStyle.WHITE, "black")
	_cash_labels = _cash_labels.filter(func(x): return is_instance_valid(x))
	_cash_labels.append(l)
	return l


## Menu screens over the live city: dim it so text always reads.
func _backdrop(c: Control, a := 0.6) -> void:
	var r := ColorRect.new()
	r.color = Color(UiStyle.BLACK, a)
	r.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	r.mouse_filter = MOUSE_FILTER_IGNORE
	c.add_child(r)


func _shade(c: Control, from_left := true, a := 0.75) -> void:
	var g := TextureRect.new()
	var grad := Gradient.new()
	grad.set_color(0, Color(UiStyle.BLACK, a))
	grad.set_color(1, Color(UiStyle.BLACK, 0.0))
	grad.add_point(0.45, Color(UiStyle.BLACK, a * 0.75))
	var gt := GradientTexture2D.new()
	gt.gradient = grad
	gt.fill_from = Vector2(0, 0) if from_left else Vector2(0, 1)
	gt.fill_to = Vector2(0.75, 0) if from_left else Vector2(0, 0.2)
	g.texture = gt
	g.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	g.stretch_mode = TextureRect.STRETCH_SCALE
	g.mouse_filter = MOUSE_FILTER_IGNORE
	c.add_child(g)


# ---------------------------------------------------------------- title
func _build_title() -> void:
	# Over the live cinematic of the selected car (the camera frames it on the
	# right). 2026-12-12 overhaul: restraint over decoration.
	#   top       rank (left) · cash + settings (right), one slim line
	#   left      the NS mark (smaller), the three modes as preview cards,
	#             what the chosen one asks and pays, PLAY
	#   bottom    plain icon + label navigation (left) · car switcher (right)
	var c: Control = screens["title"]
	# A tall canvas (iPad, 4:3): everything a size up, so the column fills
	# the height instead of floating in it.
	var vp := get_viewport_rect().size
	var big := clampf((vp.y / vp.x - 0.5) / (0.75 - 0.5), 0.0, 1.0)
	ModeCard.W_SEL = lerpf(304.0, 380.0, big)
	ModeCard.W_OFF = lerpf(128.0, 160.0, big)
	ModeCard.H = lerpf(150.0, 196.0, big)
	_shade(c, true, 0.82)
	_shade_edge(c, true, 0.45)
	_shade_edge(c, false, 0.7)
	var m := _margin(c, 48, 22, 48, 18)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	col.mouse_filter = MOUSE_FILTER_IGNORE
	m.add_child(col)
	var blocks: Array[Control] = []

	# --- top line
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 10)
	top.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(top)
	blocks.append(top)
	var rank := TitleRank.new()
	top.add_child(rank)
	var tsp := Control.new()
	tsp.size_flags_horizontal = SIZE_EXPAND_FILL
	tsp.mouse_filter = MOUSE_FILTER_IGNORE
	top.add_child(tsp)
	top.add_child(_cash_chip())
	var gear := NavButton.make(self, "settings", "", func(): _back_to = "title"; show_screen("settings"))
	gear.name = "Settings"
	gear.tooltip_text = "Settings"
	gear.size_flags_vertical = SIZE_SHRINK_CENTER
	top.add_child(gear)

	var sp1 := Control.new()
	sp1.size_flags_vertical = SIZE_EXPAND_FILL
	sp1.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(sp1)

	# --- the mark (the supplied artwork, its light sweeping across now and then)
	var logo := LogoArt.make("logo", lerpf(196.0, 250.0, big))
	col.add_child(logo)
	blocks.append(logo)
	var name_l := _label("N E V E R   S T O P", 11, Color(UiStyle.SILVER, 0.7), "wide")
	col.add_child(name_l)
	blocks.append(name_l)
	var g1 := Control.new()
	g1.custom_minimum_size.y = 20
	g1.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(g1)

	# --- the modes
	var cards := HBoxContainer.new()
	cards.add_theme_constant_override("separation", 10)
	cards.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(cards)
	blocks.append(cards)
	_mode_cards.clear()
	for mid in ["chase", "sky", "tournament"]:
		var card := ModeCard.make(self, mid, _mode_stat(mid))
		card.name = "mode_" + mid
		card.selected = mid == _mode_sel
		card.pressed.connect(func():
			if game.has_method("ui_click"):
				game.ui_click()
			_select_mode(mid))
		cards.add_child(card)
		_mode_cards.append(card)
	var g2 := Control.new()
	g2.custom_minimum_size.y = 12
	g2.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(g2)
	_mode_detail = ModeDetail.new()
	_mode_detail.custom_minimum_size = Vector2(lerpf(560.0, 700.0, big), 44)
	_mode_detail.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(_mode_detail)
	blocks.append(_mode_detail)
	_mode_detail.show_mode(_mode_sel)
	var g3 := Control.new()
	g3.custom_minimum_size.y = 12
	g3.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(g3)

	# --- PLAY (what it starts is written on it)
	var go := VBoxContainer.new()
	go.add_theme_constant_override("separation", 8)
	go.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(go)
	blocks.append(go)
	_play_btn = PlayButton.new()
	_play_btn.name = "PLAY"
	_play_btn.pressed.connect(func():
		if game.has_method("ui_click"):
			game.ui_click()
		_apply_car_switch()
		_transition(func(): game.start_mode(_mode_sel)))
	_play_btn.custom_minimum_size = Vector2(lerpf(420.0, 520.0, big), lerpf(62.0, 72.0, big))
	go.add_child(_play_btn)
	_update_play_sub()

	# Last Car Standing (online prototype: direct-address ENet, no public
	# matchmaking or hosting yet) stays out of the public build until it is a
	# real service. Development builds reach it with --online (NS-01).
	if game.online_enabled():
		var online := _btn("LAST CAR STANDING  ·  ONLINE", func(): _transition(func(): game.start_mode("lcs")), false, 15)
		online.name = "LAST CAR STANDING"
		online.custom_minimum_size = Vector2(400, 40)
		online.size_flags_horizontal = SIZE_SHRINK_BEGIN
		go.add_child(online)

	var sp2 := Control.new()
	sp2.size_flags_vertical = SIZE_EXPAND_FILL
	sp2.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(sp2)

	# --- navigation + the car switcher
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 4)
	foot.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_child(foot)
	blocks.append(foot)
	for d in [["Garage", "garage", "garage", ""], ["Upgrades", "garage", "upgrades", "performance"], ["Maps", "maps", "maps", ""],
			["Records", "records", "records", ""], ["How to play", "help", "help", ""]]:
		var target: String = d[1]
		var tab: String = d[3]
		var label: String = {"Records": "Career"}.get(d[0], d[0])
		var b := NavButton.make(self, d[2], label, func():
			_back_to = "title"
			if tab != "":
				_garage_tab = tab
			elif target == "garage":
				_garage_tab = "performance"
			show_screen(target))
		b.name = d[0]
		b.size_flags_vertical = SIZE_SHRINK_END
		foot.add_child(b)
	var fsp := Control.new()
	fsp.size_flags_horizontal = SIZE_EXPAND_FILL
	fsp.mouse_filter = MOUSE_FILTER_IGNORE
	foot.add_child(fsp)
	var sw := CarSwitch.make(self)
	sw.size_flags_vertical = SIZE_SHRINK_END
	foot.add_child(sw)

	# Daily streak bonus: a banner once per launch, not a permanent chip.
	if game.daily.get("claimed", false) and not _daily_shown:
		_daily_shown = true
		var dl := "DAILY BONUS  ·  DAY %d STREAK  ·  +$%s" % [int(game.daily["day"]), UiStyle.thousands(int(game.daily["reward"]))]
		_banner.call_deferred(c, dl)

	_intro(blocks)
	var hold := maxf(0.0, (_intro_hold_until - Time.get_ticks_msec()) / 1000.0)
	logo.play_intro(hold + 0.1)


## Cash on the title: a quiet glass chip, the figure in the display face.
func _cash_chip() -> Control:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.42)
	sb.border_color = Color(1, 1, 1, 0.1)
	sb.set_border_width_all(1)
	sb.border_width_left = 3
	sb.border_color = Color(1, 1, 1, 0.1)
	sb.skew = Vector2(0.12, 0)
	sb.anti_aliasing = true
	sb.content_margin_left = 16
	sb.content_margin_right = 16
	sb.content_margin_top = 5
	sb.content_margin_bottom = 5
	p.add_theme_stylebox_override("panel", sb)
	p.size_flags_vertical = SIZE_SHRINK_CENTER
	p.mouse_filter = MOUSE_FILTER_IGNORE
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	h.mouse_filter = MOUSE_FILTER_IGNORE
	p.add_child(h)
	var cl := _label("CASH", 10, UiStyle.DIM, "caps")
	cl.size_flags_vertical = SIZE_SHRINK_CENTER
	h.add_child(cl)
	var l := _cash_label(18)
	h.add_child(l)
	return p


## The title's car switcher: step through the cars you own without leaving
## the menu. The plate changes at once; the car behind it is swapped once
## you stop tapping (a respawn per tap would hitch).
func title_car_step(d: int) -> void:
	var owned: Array = CarCatalog.ORDER.filter(func(id): return id in SaveData.data["owned"])
	if owned.size() < 2:
		toast("Buy more cars in the Garage.")
		return
	var i := owned.find(game.car_id)
	var id: String = owned[posmod(i + d, owned.size())]
	SaveData.data["car"] = id
	game.car_id = id
	_car_switch_t = 0.0 if DisplayServer.get_name() == "headless" else 0.32
	_car_switch_pending = true
	Settings.haptic(10, 0.3)
	if game.audio and game.audio.has_method("ui_whoosh"):
		game.audio.ui_whoosh()
	for sw in find_children("*", "CarSwitch", true, false):
		(sw as CarSwitch).show_car(id, d)
	_update_play_sub()
	if _car_switch_t <= 0.0:
		_apply_car_switch()


func _apply_car_switch() -> void:
	if not _car_switch_pending:
		return
	_car_switch_pending = false
	SaveData.save()
	game.select_car(game.car_id)


## Rank: a slanted red plate with the number, the name and a segmented bar.
func _rank_plate() -> Control:
	var xp := int(SaveData.data.get("xp", 0))
	var ri := Progression.rank_index(xp)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	h.mouse_filter = MOUSE_FILTER_IGNORE
	var badge := RankBadge.new()
	badge.rank = ri + 1
	h.add_child(badge)
	var pv := VBoxContainer.new()
	pv.add_theme_constant_override("separation", 1)
	pv.alignment = BoxContainer.ALIGNMENT_CENTER
	h.add_child(pv)
	pv.add_child(_label(Progression.rank_name(xp).to_upper(), 16, UiStyle.WHITE, "black"))
	var bar := RankBar.make(Progression.rank_progress(xp))
	bar.custom_minimum_size = Vector2(160, 8)
	pv.add_child(bar)
	if ri < Progression.RANKS.size() - 1:
		var to_next := int(Progression.RANKS[ri + 1][1]) - xp
		pv.add_child(_label("%s XP TO %s" % [UiStyle.thousands(to_next), str(Progression.RANKS[ri + 1][0]).to_upper()], 11, UiStyle.DIM, "caps"))
	return h


func _cash_plate(size := 22) -> Control:
	var p := PanelContainer.new()
	var sb := UiStyle.row_style(Color(UiStyle.GRAPHITE, 0.7), UiStyle.RED)
	sb.skew = Vector2(UiStyle.SLANT * 0.6, 0)
	sb.content_margin_left = 16
	sb.content_margin_right = 18
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	p.add_theme_stylebox_override("panel", sb)
	p.size_flags_vertical = SIZE_SHRINK_CENTER
	p.mouse_filter = MOUSE_FILTER_IGNORE
	var l := _cash_label(size)
	l.add_theme_color_override("font_color", UiStyle.WHITE)
	p.add_child(l)
	return p


## Safe-area-aware margins (left, top, right, bottom) in canvas units: at least
## the given ones, and clear of a notch / home indicator by a comfortable gap.
func _insets(l: float, t: float, r: float, b: float) -> Vector4:
	var out := Vector4(l, t, r, b)
	if OS.has_feature("mobile"):
		var vp := get_viewport_rect().size
		var sa := DisplayServer.get_display_safe_area()
		var ss := DisplayServer.screen_get_size()
		if ss.x > 0 and ss.y > 0 and sa.size.x > 0:
			var k := vp / Vector2(ss)
			var p := Vector2(sa.position) * k
			var e := (Vector2(ss) - Vector2(sa.end)) * k
			out = Vector4(maxf(l, p.x + 20.0), maxf(t, p.y + 10.0), maxf(r, e.x + 20.0), maxf(b, e.y + 8.0))
	return out


## A soft black band along the top (top = true) or bottom edge.
func _shade_edge(c: Control, top: bool, a: float) -> void:
	var g := TextureRect.new()
	var grad := Gradient.new()
	grad.set_color(0, Color(UiStyle.BLACK, a))
	grad.set_color(1, Color(UiStyle.BLACK, 0.0))
	var gt := GradientTexture2D.new()
	gt.gradient = grad
	gt.fill_from = Vector2(0, 0) if top else Vector2(0, 1)
	gt.fill_to = Vector2(0, 0.24) if top else Vector2(0, 0.62)
	g.texture = gt
	g.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	g.stretch_mode = TextureRect.STRETCH_SCALE
	g.mouse_filter = MOUSE_FILTER_IGNORE
	c.add_child(g)


func _mode_stat(mid: String) -> String:
	var d: Dictionary = SaveData.data
	if mid == "chase":
		var best := int(d.get("best_score", 0))
		return "Best %s" % UiStyle.thousands(best) if best > 0 else "Survive the heat"
	if mid == "tournament":
		var tp: Dictionary = d.get("tourney", {})
		if int(tp.get("played", 0)) == 0:
			return "24 cars · 3 rounds"
		return "%d crown%s · LVL %d" % [int(tp.get("wins", 0)), "" if int(tp.get("wins", 0)) == 1 else "s",
			TourneyRoster.level_for(int(tp.get("xp", 0)))]
	var r: Dictionary = d.get("battles", {}).get(mid, {})
	if r.is_empty() or int(r.get("played", 0)) == 0:
		return "Last car standing"
	return "%d won of %d" % [int(r["wins"]), int(r["played"])]


func _select_mode(mid: String) -> void:
	_mode_sel = mid
	for card in _mode_cards:
		if is_instance_valid(card):
			card.selected = card.mode == mid
			card.queue_redraw()
	if _mode_detail and is_instance_valid(_mode_detail):
		_mode_detail.show_mode(mid)
	_update_play_sub()
	Settings.haptic(15, 0.3)


func _update_play_sub() -> void:
	if _play_btn == null or not is_instance_valid(_play_btn):
		return
	var car := str(CarCatalog.CARS[game.car_id]["name"])
	var bits := [str(game.MODE_NAMES[_mode_sel]), car]
	if _mode_sel == "chase":
		bits.append(str(Progression.STARTS.get(SaveData.data["start"], Progression.STARTS["downtown"])["name"]))
	_play_btn.sub = "  ·  ".join(bits).to_upper()
	_play_btn.accent = MODE_ACCENT.get(_mode_sel, UiStyle.RED)


## A slanted black wipe with a red leading edge crosses the screen, `cb` runs
## while it covers everything (hides the camera's jump to the start), and it
## carries on off the other side. Immediate headless (tests) and with Reduce
## motion (a plain quick fade then).
func _transition(cb: Callable) -> void:
	if DisplayServer.get_name() == "headless" or _curtain == null:
		cb.call()
		return
	if _curtain_busy:
		return
	_curtain_busy = true
	_curtain.mouse_filter = MOUSE_FILTER_STOP
	_curtain.fade_only = Settings.reduce_motion
	Settings.haptic(20, 0.45)
	if game.audio and game.audio.has_method("ui_whoosh"):
		game.audio.ui_whoosh()
	var tw := create_tween()
	tw.tween_property(_curtain, "phase", 1.0, 0.26).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	tw.tween_callback(cb)
	tw.tween_interval(0.08)
	tw.tween_property(_curtain, "phase", 2.0, 0.38).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.tween_callback(func():
		_curtain.phase = 0.0
		_curtain_busy = false
		_curtain.mouse_filter = MOUSE_FILTER_IGNORE)


## Staggered entrance of a screen's blocks: each slides in from the left.
func _intro(blocks: Array[Control]) -> void:
	var hold := maxf(0.0, (_intro_hold_until - Time.get_ticks_msec()) / 1000.0)
	for i in blocks.size():
		UiStyle.enter(blocks[i], hold + 0.05 + i * 0.07, Vector2(-36, 0))


func _banner(c: Control, text: String) -> void:
	if not is_instance_valid(c):
		return
	var p := PanelContainer.new()
	var sb := UiStyle.row_style(Color(UiStyle.RED, 0.95))
	sb.skew = Vector2(UiStyle.SLANT * 0.6, 0)
	sb.content_margin_left = 24
	sb.content_margin_right = 24
	p.add_theme_stylebox_override("panel", sb)
	var l := _label(text, 15, UiStyle.WHITE, "caps")
	p.add_child(l)
	p.mouse_filter = MOUSE_FILTER_IGNORE
	c.add_child(p)
	await get_tree().process_frame
	if not is_instance_valid(p):
		return
	var vp := get_viewport_rect().size
	p.position = Vector2((vp.x - p.size.x) * 0.5, -p.size.y - 10.0)
	var y := _insets(48, 26, 48, 24).y + 4.0
	var tw := p.create_tween()
	tw.tween_interval(0.7)
	tw.tween_property(p, "position:y", y, 0.4).set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
	tw.tween_interval(3.6)
	tw.tween_property(p, "modulate:a", 0.0, 0.5)
	tw.tween_callback(p.queue_free)
	if game.audio:
		game.audio.event_chime(int(game.daily.get("reward", 500)))
	Settings.haptic(30, 0.5)


# ---------------------------------------------------------------- maps
## Where to play: the city districts a pursuit can start in (bought with
## cash) and the two battle arenas. Picking one selects it for PLAY.
func _build_maps() -> void:
	var c: Control = screens["maps"]
	_backdrop(c)
	_shade(c, true, 0.94)
	_shade_edge(c, false, 0.6)
	var m := _margin(c, 46, 22, 46, 20)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	m.add_child(v)
	var head := _header(v, "Maps", "Where the next run happens")
	head.add_child(_cash_plate(20))
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 34)
	cols.size_flags_vertical = SIZE_EXPAND_FILL
	v.add_child(cols)
	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 8)
	left.custom_minimum_size.x = 520
	cols.add_child(left)
	left.add_child(_section("Pursuit  ·  the city"))
	for sid in Progression.STARTS:
		var sp: Dictionary = Progression.STARTS[sid]
		var have: bool = sid in SaveData.data["starts"]
		var cur: bool = SaveData.data["start"] == sid and _mode_sel == "chase"
		var key: String = sid
		var b := MapRow.make(str(sp["name"]), _district_blurb(sid), "" if have else "$" + UiStyle.thousands(int(sp["price"])), cur, not have)
		b.name = "map_" + sid
		b.pressed.connect(func():
			if game.has_method("ui_click"):
				game.ui_click()
			if not (key in SaveData.data["starts"]):
				if not SaveData.spend(int(Progression.STARTS[key]["price"])):
					toast("Not enough cash yet – keep running.")
					return
				SaveData.data["starts"].append(key)
				_confirm()
			SaveData.data["start"] = key
			SaveData.save()
			_mode_sel = "chase"
			toast("Pursuits start in %s." % Progression.STARTS[key]["name"])
			show_screen("maps"))
		left.add_child(b)
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 8)
	right.size_flags_horizontal = SIZE_EXPAND_FILL
	cols.add_child(right)
	right.add_child(_section("Battle arenas"))
	for mid in ["sky", "tournament"]:
		var key2: String = mid
		var b2 := MapRow.make(str(game.MODE_NAMES[mid]), {"sky": "A floating ring above the bay. Ten cars, one survivor.",
			"tournament": "24 cars above the clouds. Race, survive, take the crown."}[mid], _mode_stat(mid), _mode_sel == mid, false)
		b2.name = "map_" + mid
		var art_path := "res://assets/ui/modes/%s.jpg" % mid
		if ResourceLoader.exists(art_path):
			b2.art = load(art_path)
			b2.custom_minimum_size.y = 84
		b2.pressed.connect(func():
			if game.has_method("ui_click"):
				game.ui_click()
			_mode_sel = key2
			show_screen("maps"))
		right.add_child(b2)
	var prof_b := _btn("Driver profile", func(): _back_to = "maps"; show_screen("profile"), false, 15)
	prof_b.name = "Profile"
	prof_b.custom_minimum_size = Vector2(220, 44)
	prof_b.size_flags_horizontal = SIZE_SHRINK_BEGIN
	right.add_child(prof_b)
	var gap := Control.new()
	gap.size_flags_vertical = SIZE_EXPAND_FILL
	right.add_child(gap)
	var play := _btn("PLAY", func(): _transition(func(): game.start_mode(_mode_sel)), true, 28)
	play.name = "PLAY"
	play.custom_minimum_size = Vector2(320, 60)
	play.size_flags_horizontal = SIZE_SHRINK_END
	right.add_child(play)
	_intro([head, cols] as Array[Control])


func _district_blurb(sid: String) -> String:
	return {"downtown": "Towers, wide avenues and the City Loop rail overhead.",
		"docks": "Cranes, container stacks and long straights.",
		"oldtown": "Narrow streets and tight corners.",
		"coast": "Fast sweeping road along the sea.",
		"westbank": "Over the river: suburbs and the industrial edge."}.get(sid, "")


## Screen header: Back, a red slash, the title in the display italic, an
## optional kicker line; returns the row so callers can add to the right.
func _header(v: VBoxContainer, title: String, kicker := "", back_cb := Callable(), back_text := "Back") -> HBoxContainer:
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 16)
	v.add_child(head)
	var back := _btn("‹  " + back_text, back_cb if back_cb.is_valid() else func(): show_screen(_back_to), false, 15)
	back.name = "Back" if back_text == "Back" else back_text
	back.custom_minimum_size = Vector2(112, 44)
	back.size_flags_vertical = SIZE_SHRINK_CENTER
	head.add_child(back)
	var tb := TitleBlock.new()
	tb.title = title
	tb.kicker = kicker
	tb.size_flags_horizontal = SIZE_EXPAND_FILL
	tb.custom_minimum_size.y = 52
	head.add_child(tb)
	return head


## Section label: tracked red capitals over a thin tapering rule.
func _section(text: String) -> Control:
	var s := SectionLabel.new()
	s.text = text.to_upper()
	s.custom_minimum_size = Vector2(200, 24)
	return s


class SectionLabel:
	extends Control
	var text := ""
	func _init() -> void:
		mouse_filter = MOUSE_FILTER_IGNORE
	func _draw() -> void:
		# The logo's "— NEVER STOP —" line: a red rule, wide tracked italic caps.
		UiStyle.rule(self, Vector2(0, 10), 18.0, UiStyle.RED, 2.0)
		UiStyle.text(self, Vector2(26, 16), text, 12, UiStyle.SILVER, "wide")
		var w := UiStyle.text_width(text, 12, "wide")
		draw_rect(Rect2(36 + w, 11, maxf(size.x - w - 40, 0.0), 1), Color(1, 1, 1, 0.08))


class TitleBlock:
	extends Control
	var title := ""
	var kicker := ""
	func _init() -> void:
		mouse_filter = MOUSE_FILTER_IGNORE
	func _draw() -> void:
		var y := 38.0 if kicker != "" else 40.0
		UiStyle.slash(self, Vector2(0, y - 28), 7.0, 30.0)
		UiStyle.text(self, Vector2(28, y), title.to_upper(), 34, UiStyle.WHITE, "display")
		if kicker != "":
			UiStyle.text(self, Vector2(30 + UiStyle.text_width(title.to_upper(), 34, "display") + 14, y - 4), kicker.to_upper(), 12, UiStyle.DIM, "caps")


## A district / arena: name, one line, the price or record, selected state.
class MapRow:
	extends Button
	var title := ""
	var blurb := ""
	var tag := ""
	var selected := false
	var locked := false
	var art: Texture2D        # optional: a slanted thumbnail of the mode at the left
	static func make(t: String, b: String, p_tag: String, sel: bool, lock: bool) -> MapRow:
		var r := MapRow.new()
		r.title = t
		r.blurb = b
		r.tag = p_tag
		r.selected = sel
		r.locked = lock
		r.focus_mode = Control.FOCUS_ALL
		r.custom_minimum_size = Vector2(440, 62)
		r.flat = true
		return r
	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		var bg := Color(UiStyle.GRAPHITE_HI, 0.86) if not selected else Color(UiStyle.STEEL, 0.95)
		if is_hovered():
			bg = bg.lightened(0.06)
		UiStyle.slant(self, r, bg, 0.12)
		if selected:
			UiStyle.slant(self, Rect2(0, 0, 9, size.y), UiStyle.RED, 0.12)
		if has_focus():
			UiStyle.slant_outline(self, r, Color(UiStyle.WHITE, 0.85), 2.0, 0.12)
		var tx := 26.0
		if art:
			# A slanted frame of the mode, cover-cropped, dimmed unless chosen.
			var th := size.y - 8.0
			var tw := th * 1.78
			var lean := th * 0.12
			var o := Vector2(14, 4)
			var pts := PackedVector2Array([o + Vector2(lean, 0), o + Vector2(tw, 0), o + Vector2(tw - lean, th), o + Vector2(0, th)])
			var ts := art.get_size()
			var vis := Vector2(tw, th) / (ts * maxf(tw / ts.x, th / ts.y))
			var uvs := PackedVector2Array()
			for q in pts:
				var lq := (q - o) / Vector2(tw, th)
				uvs.append(Vector2((1.0 - vis.x) * 0.5 + lq.x * vis.x, (1.0 - vis.y) * 0.5 + lq.y * vis.y))
			var lum := 1.0 if selected or is_hovered() else 0.7
			draw_colored_polygon(pts, Color(lum, lum, lum), uvs, art)
			tx = o.x + tw + 14.0
		var dy := (size.y - 62.0) * 0.5
		UiStyle.text(self, Vector2(tx, 28 + dy), title.to_upper(), 20, UiStyle.WHITE if not locked else UiStyle.TITANIUM, "display")
		UiStyle.text(self, Vector2(tx, 50 + dy), blurb, 14, UiStyle.DIM, "semibold", HORIZONTAL_ALIGNMENT_LEFT, size.x - tx - 16.0)
		if tag != "":
			var tw := UiStyle.text_width(tag, 15, "caps")
			UiStyle.text(self, Vector2(size.x - tw - 22, 28), tag, 15, UiStyle.RED_HOT if locked else UiStyle.SILVER, "caps")
		if locked:
			Glyph.draw(self, "lock", Vector2(size.x - 34, 46), 14.0, UiStyle.TITANIUM)
		elif selected:
			UiStyle.text(self, Vector2(size.x - 82, 50), "SELECTED", 11, UiStyle.RED_HOT, "caps")


class RankBar:
	extends Control
	var k := 0.0
	static func make(p: float) -> RankBar:
		var b := RankBar.new()
		b.k = p
		b.custom_minimum_size = Vector2(200, 8)
		b.mouse_filter = MOUSE_FILTER_IGNORE
		return b
	func _draw() -> void:
		# Ten slanted segments: silver when earned, red on the one in progress.
		var n := 10
		var gap := 3.0
		var h := minf(7.0, size.y)
		var y := (size.y - h) * 0.5
		var w := (size.x - gap * (n - 1)) / n
		for i in n:
			var f := clampf(k * n - i, 0.0, 1.0)
			var r := Rect2(i * (w + gap), y, w, h)
			UiStyle.slant(self, r, Color(1, 1, 1, 0.12), 0.5)
			if f > 0.0:
				UiStyle.slant(self, Rect2(r.position, Vector2(w * f, h)), UiStyle.SILVER if f >= 1.0 else UiStyle.RED, 0.5)


## Rank number on a slanted red plate.
class RankBadge:
	extends Control
	var rank := 1
	func _init() -> void:
		custom_minimum_size = Vector2(50, 42)
		mouse_filter = MOUSE_FILTER_IGNORE
	func _draw() -> void:
		UiStyle.slant(self, Rect2(Vector2.ZERO, size), UiStyle.RED, 0.28)
		UiStyle.slant(self, Rect2(0, 0, size.x, 2), Color(1, 0.6, 0.6, 0.5), 0.0)
		var t := str(rank)
		var w := UiStyle.text_width(t, 24, "display")
		UiStyle.text(self, Vector2((size.x - w) * 0.5, size.y * 0.5 + 9), t, 24, UiStyle.WHITE, "display")


## The supplied logo as an image (never redrawn): a red-edged wipe reveals it
## on the intro, then a metallic light sweep crosses it every few seconds.
class LogoArt:
	extends TextureRect
	var _mat: ShaderMaterial
	var _t := -1.0
	var _next := 2.5
	static func make(which: String, width: float) -> LogoArt:
		var l := LogoArt.new()
		l.texture = UiStyle.brand(which)
		l.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		l.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		var ts := l.texture.get_size() if l.texture else Vector2(1136, 412)
		l.custom_minimum_size = Vector2(width, width * ts.y / ts.x)
		l.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l._mat = ShaderMaterial.new()
		l._mat.shader = load("res://src/ui/logo_sweep.gdshader")
		l.material = l._mat
		return l
	func play_intro(delay: float) -> void:
		if Settings.reduce_motion or DisplayServer.get_name() == "headless":
			return
		_mat.set_shader_parameter("reveal", 0.0)
		var tw := create_tween()
		tw.tween_interval(delay)
		tw.tween_method(func(k): _mat.set_shader_parameter("reveal", k), 0.0, 1.0, 0.7).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		_next = delay + 0.55
	func _process(dt: float) -> void:
		if Settings.reduce_motion:
			return
		_next -= dt
		if _next <= 0.0 and _t < 0.0:
			_t = 0.0
		if _t >= 0.0:
			_t += dt / 1.3
			_mat.set_shader_parameter("sweep", smoothstep(0.0, 1.0, _t))
			if _t >= 1.0:
				_t = -1.0
				_next = 6.5
				_mat.set_shader_parameter("sweep", -1.0)


## The menu's wipe: phase 0 → 1 a slanted black panel with a red leading edge
## covers the screen left to right; 1 → 2 it carries on and uncovers.
class Wipe:
	extends Control
	var phase := 0.0:
		set(v):
			phase = v
			queue_redraw()
	var fade_only := false
	func _draw() -> void:
		if phase <= 0.0 or phase >= 2.0:
			return
		var s := size
		if fade_only:
			var a := phase if phase <= 1.0 else 2.0 - phase
			draw_rect(Rect2(Vector2.ZERO, s), Color(UiStyle.BLACK, a))
			return
		var lean := s.y * 0.35
		var span := s.x + lean * 2.0
		var lead := -lean + span * minf(phase, 1.0)        # leading edge (x at the top)
		var tail := -lean + span * maxf(phase - 1.0, 0.0)  # trailing edge
		var poly := PackedVector2Array([Vector2(tail, 0), Vector2(lead + lean, 0), Vector2(lead, s.y), Vector2(tail - lean, s.y)])
		draw_colored_polygon(poly, UiStyle.BLACK)
		if phase < 1.0:
			draw_colored_polygon(PackedVector2Array([Vector2(lead + lean, 0), Vector2(lead + lean + 10, 0), Vector2(lead + 10, s.y), Vector2(lead, s.y)]), UiStyle.RED)
		else:
			draw_colored_polygon(PackedVector2Array([Vector2(tail - 6, 0), Vector2(tail, 0), Vector2(tail - lean, s.y), Vector2(tail - lean - 6, s.y)]), UiStyle.RED)
		# The NS mark rides the middle while the screen is covered.
		var mark := UiStyle.brand("mark")
		if mark and phase > 0.75 and phase < 1.35:
			var a2 := 1.0 - absf(phase - 1.05) / 0.3
			var mw := minf(s.x * 0.22, 300.0)
			var mh := mw * mark.get_size().y / mark.get_size().x
			draw_texture_rect(mark, Rect2((s - Vector2(mw, mh)) * 0.5, Vector2(mw, mh)), false, Color(1, 1, 1, clampf(a2, 0.0, 1.0)))


## Small line icons drawn in code (no image assets).
class Glyph:
	static func draw(ci: CanvasItem, kind: String, c: Vector2, s: float, col: Color, t := 0.0) -> void:
		var w := maxf(2.0, s * 0.09)
		match kind:
			"chase":
				# Light bar: two domes on a base, the lit one pulsing red.
				var on := fmod(t * 2.0, 2.0) < 1.0
				ci.draw_rect(Rect2(c.x - s * 0.5, c.y + s * 0.08, s, s * 0.16), col)
				ci.draw_circle(Vector2(c.x - s * 0.24, c.y + s * 0.06), s * 0.2, Color(UiStyle.RED, 1.0 if on else 0.4))
				ci.draw_circle(Vector2(c.x + s * 0.24, c.y + s * 0.06), s * 0.2, Color(UiStyle.BLUE, 0.4 if on else 1.0))
			"sky":
				var r := s * 0.48
				var pts := PackedVector2Array()
				for i in 25:
					var a := TAU * i / 24.0
					pts.append(c + Vector2(cos(a) * r, sin(a) * r * 0.3))
				ci.draw_polyline(pts, col, w)
				ci.draw_line(Vector2(c.x - r * 0.4, c.y + r * 0.35), Vector2(c.x - r * 0.4, c.y + r * 0.62), UiStyle.RED, w)
				ci.draw_line(Vector2(c.x + r * 0.4, c.y + r * 0.35), Vector2(c.x + r * 0.4, c.y + r * 0.62), UiStyle.RED, w)
				ci.draw_rect(Rect2(c.x - s * 0.1, c.y - s * 0.2, s * 0.2, s * 0.1), col)
			"tournament":
				# A crown: three points over a band, the middle jewel red.
				var by := c.y + s * 0.3
				var crown := PackedVector2Array([Vector2(c.x - s * 0.46, by), Vector2(c.x - s * 0.5, c.y - s * 0.3),
					Vector2(c.x - s * 0.2, c.y), Vector2(c.x, c.y - s * 0.44), Vector2(c.x + s * 0.2, c.y),
					Vector2(c.x + s * 0.5, c.y - s * 0.3), Vector2(c.x + s * 0.46, by), Vector2(c.x - s * 0.46, by)])
				ci.draw_polyline(crown, col, w)
				ci.draw_circle(Vector2(c.x, c.y - s * 0.44), s * 0.08, UiStyle.RED)
				ci.draw_line(Vector2(c.x - s * 0.44, by + s * 0.14), Vector2(c.x + s * 0.44, by + s * 0.14), col, w)
			"garage":
				var y := c.y + s * 0.12
				var body := PackedVector2Array([Vector2(c.x - s * 0.5, y), Vector2(c.x - s * 0.5, y - s * 0.18),
					Vector2(c.x - s * 0.2, y - s * 0.22), Vector2(c.x - s * 0.08, y - s * 0.42), Vector2(c.x + s * 0.24, y - s * 0.42),
					Vector2(c.x + s * 0.36, y - s * 0.22), Vector2(c.x + s * 0.5, y - s * 0.16), Vector2(c.x + s * 0.5, y),
					Vector2(c.x - s * 0.5, y)])
				ci.draw_polyline(body, col, w)
				ci.draw_circle(Vector2(c.x - s * 0.26, y + s * 0.04), s * 0.12, col)
				ci.draw_circle(Vector2(c.x + s * 0.26, y + s * 0.04), s * 0.12, col)
			"upgrades":
				# Chevrons stacked upward.
				for i in 3:
					var yy := c.y + s * (0.3 - i * 0.28)
					ci.draw_polyline(PackedVector2Array([Vector2(c.x - s * 0.4, yy + s * 0.16), Vector2(c.x, yy - s * 0.12),
						Vector2(c.x + s * 0.4, yy + s * 0.16)]), col if i < 2 else UiStyle.RED, w * 1.2)
			"maps":
				# A road bending away with a pin.
				ci.draw_polyline(PackedVector2Array([Vector2(c.x - s * 0.5, c.y + s * 0.45), Vector2(c.x - s * 0.1, c.y + s * 0.05),
					Vector2(c.x + s * 0.2, c.y - s * 0.05), Vector2(c.x + s * 0.45, c.y - s * 0.4)]), col, w)
				ci.draw_circle(Vector2(c.x + s * 0.12, c.y - s * 0.28), s * 0.15, UiStyle.RED)
			"records":
				var cup := PackedVector2Array([Vector2(c.x - s * 0.3, c.y - s * 0.42), Vector2(c.x + s * 0.3, c.y - s * 0.42),
					Vector2(c.x + s * 0.24, c.y - s * 0.04), Vector2(c.x, c.y + s * 0.1), Vector2(c.x - s * 0.24, c.y - s * 0.04)])
				ci.draw_colored_polygon(cup, col)
				ci.draw_rect(Rect2(c.x - s * 0.05, c.y + s * 0.08, s * 0.1, s * 0.22), col)
				ci.draw_rect(Rect2(c.x - s * 0.24, c.y + s * 0.3, s * 0.48, s * 0.12), col)
			"help":
				ci.draw_arc(c, s * 0.46, 0, TAU, 28, col, w)
				var f := UiStyle.font("bold")
				var fs := int(s * 0.7)
				var ts := f.get_string_size("?", HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
				ci.draw_string(f, Vector2(c.x - ts.x * 0.5, c.y + fs * 0.34), "?", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)
			"lock":
				ci.draw_rect(Rect2(c.x - s * 0.45, c.y - s * 0.1, s * 0.9, s * 0.62), col)
				ci.draw_arc(Vector2(c.x, c.y - s * 0.1), s * 0.3, PI, TAU, 12, col, w)
			"settings":
				var teeth := 8
				var pts := PackedVector2Array()
				for i in teeth * 4 + 1:
					var a := TAU * i / (teeth * 4.0)
					var r := s * (0.48 if (i % 4) in [1, 2] else 0.36)
					pts.append(c + Vector2(cos(a), sin(a)) * r)
				ci.draw_polyline(pts, col, w)
				ci.draw_arc(c, s * 0.14, 0, TAU, 16, col, w)


## A slanted button with a line icon (icon only when text is empty).
class GlyphButton:
	extends Button
	var glyph := ""
	static func make(menus: Control, kind: String, label: String, cb: Callable) -> GlyphButton:
		var b := GlyphButton.new()
		b.glyph = kind
		b.text = label.to_upper()
		b.focus_mode = Control.FOCUS_ALL
		b.add_theme_font_override("font", UiStyle.font("caps"))
		b.add_theme_font_size_override("font_size", 15)
		b.custom_minimum_size = Vector2(52, 48) if label == "" else Vector2(0, 48)
		var st := UiStyle.button_styles("secondary")
		for k in st:
			var sb: StyleBoxFlat = st[k].duplicate()
			sb.content_margin_left = 50 if label != "" else 14
			sb.content_margin_right = 22 if label != "" else 14
			sb.bg_color = Color(sb.bg_color, minf(sb.bg_color.a, 0.72)) if k == "normal" else sb.bg_color
			b.add_theme_stylebox_override(k, sb)
		b.pressed.connect(func():
			var g = menus.get("game")
			if g and g.has_method("ui_click"):
				g.ui_click()
			cb.call())
		return b
	func _draw() -> void:
		var s := 20.0
		var at := Vector2(30.0, size.y * 0.5) if text != "" else size * 0.5
		Glyph.draw(self, glyph, at, s, UiStyle.WHITE if (is_hovered() or has_focus()) else UiStyle.SILVER)


## Each mode's own colour on the title (cards, PLAY's cap): Pursuit the
## brand red, Sky Arena an open-sky cyan, Sky Tournament trophy gold.
const MODE_ACCENT := {"chase": Color("#EC0A10"), "sky": Color("#4FD2FF"), "tournament": Color("#FFC23D")}


## Press feedback shared by the title's controls: a quick dip in scale on
## touch-down, back with a little overshoot on release.
static func press_feedback(b: BaseButton) -> void:
	b.button_down.connect(func():
		b.pivot_offset = b.size * 0.5
		if Settings.reduce_motion:
			return
		var tw := b.create_tween()
		tw.tween_property(b, "scale", Vector2(0.965, 0.965), 0.07).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT))
	b.button_up.connect(func():
		var tw := b.create_tween()
		tw.tween_property(b, "scale", Vector2.ONE, 0.22).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT))


## Rank on the title: a small red plate with the number, the rank's name,
## a hairline of progress and what the next one takes.
class TitleRank:
	extends Control
	var rank := 1
	var title := ""
	var k := 0.0
	var next := ""
	func _init() -> void:
		mouse_filter = MOUSE_FILTER_IGNORE
		custom_minimum_size = Vector2(250, 40)
		var xp := int(SaveData.data.get("xp", 0))
		var ri := Progression.rank_index(xp)
		rank = ri + 1
		title = Progression.rank_name(xp).to_upper()
		k = Progression.rank_progress(xp)
		if ri < Progression.RANKS.size() - 1:
			next = "%s XP TO %s" % [UiStyle.thousands(int(Progression.RANKS[ri + 1][1]) - xp), str(Progression.RANKS[ri + 1][0]).to_upper()]
		else:
			next = "TOP RANK"
	func _draw() -> void:
		var bh := 34.0
		var by := (size.y - bh) * 0.5
		UiStyle.slant(self, Rect2(0, by, 40, bh), UiStyle.RED, 0.12)
		var t := str(rank)
		var w := UiStyle.text_width(t, 19, "display")
		UiStyle.text(self, Vector2((40 - w) * 0.5, by + bh * 0.5 + 7), t, 19, UiStyle.WHITE, "display")
		var x := 52.0
		UiStyle.text(self, Vector2(x, by + 13), title, 14, UiStyle.WHITE, "display")
		var lw := 150.0
		draw_rect(Rect2(x, by + 19, lw, 2), Color(1, 1, 1, 0.16))
		draw_rect(Rect2(x, by + 19, lw * k, 2), UiStyle.SILVER)
		draw_rect(Rect2(x + lw * k - 2, by + 18, 3, 4), UiStyle.RED)
		UiStyle.text(self, Vector2(x, by + 33), next, 10, UiStyle.DIM, "caps")


## Footer / top-bar navigation: an icon and a word, no box. Hover or focus
## brightens it and draws a short red underline; icon-only when label is "".
class NavButton:
	extends Button
	var glyph := ""
	var _hot := 0.0
	static func make(menus: Control, kind: String, label: String, cb: Callable) -> NavButton:
		var b := NavButton.new()
		b.glyph = kind
		b.text = label.to_upper()
		b.flat = true
		b.focus_mode = Control.FOCUS_ALL
		b.add_theme_font_override("font", UiStyle.font("caps"))
		b.add_theme_font_size_override("font_size", 13)
		for c in ["font_color", "font_hover_color", "font_focus_color", "font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(c, Color(0, 0, 0, 0))
		var empty := StyleBoxEmpty.new()
		for s in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
			b.add_theme_stylebox_override(s, empty)
		var w := 44.0 if label == "" else UiStyle.text_width(b.text, 13, "caps") + 52.0
		b.custom_minimum_size = Vector2(w, 44)
		b.pressed.connect(func():
			var g = menus.get("game")
			if g and g.has_method("ui_click"):
				g.ui_click()
			Settings.haptic(8, 0.25)
			cb.call())
		for sig in ["mouse_entered", "mouse_exited", "focus_entered", "focus_exited"]:
			b.connect(sig, b.set_process.bind(true))
		Menus.press_feedback(b)
		return b
	func _process(dt: float) -> void:
		var want := 1.0 if (is_hovered() or has_focus()) else 0.0
		_hot = move_toward(_hot, want, dt * 8.0)
		queue_redraw()
		if _hot == want:
			set_process(false)
	func _draw() -> void:
		var col := UiStyle.SILVER.lerp(UiStyle.WHITE, _hot)
		col.a = lerpf(0.82, 1.0, _hot)
		if text == "":
			if _hot > 0.0:
				draw_circle(size * 0.5, 20.0, Color(1, 1, 1, 0.08 * _hot))
			Glyph.draw(self, glyph, size * 0.5, 19.0, col)
			if has_focus():
				draw_arc(size * 0.5, 21.0, 0, TAU, 32, Color(UiStyle.WHITE, 0.9), 2.0, true)
			return
		Glyph.draw(self, glyph, Vector2(18, size.y * 0.5 - 1), 16.0, col)
		var f := UiStyle.font("caps")
		f.draw_string(get_canvas_item(), Vector2(36, size.y * 0.5 + 5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)
		if _hot > 0.0:
			var tw := UiStyle.text_width(text, 13, "caps")
			draw_rect(Rect2(36, size.y * 0.5 + 11, tw * _hot, 2), UiStyle.RED if not has_focus() else UiStyle.WHITE)


## A game mode on the title: a card cut from a real frame of that mode
## (assets/ui/modes/<mode>.jpg, drifting slowly), in its own colour, with its
## own motion on top (Pursuit: a light bar strobing; Sky Arena: cloud
## drifting past; Sky Tournament: confetti). The chosen card opens wide and
## says what the mode is; the others narrow and dim back.
class ModeCard:
	extends Button
	const NAMES := {"chase": "Pursuit", "sky": "Sky Arena", "tournament": "Sky Tournament"}
	const TAGS := {"chase": "Solo  ·  Endless pursuit", "sky": "10 cars  ·  Last one on the deck",
		"tournament": "24 drivers  ·  3 rounds  ·  1 crown"}
	const LEAN := 0.07
	## Card size: larger on a tall (iPad) canvas, set by _build_title.
	static var W_SEL := 304.0
	static var W_OFF := 128.0
	static var H := 150.0
	var mode := "chase"
	var stat := ""
	var selected := false
	var art: Texture2D
	var accent := Color.WHITE
	var _sel_k := 0.0
	var _t := 0.0
	var _seed := 0.0
	static func make(_menus: Control, m: String, p_stat: String) -> ModeCard:
		var b := ModeCard.new()
		b.mode = m
		b.stat = p_stat
		b.text = ""
		b.flat = true
		b.focus_mode = Control.FOCUS_ALL
		b.custom_minimum_size = Vector2(W_OFF, H)
		b.tooltip_text = NAMES[m]
		b.accent = Menus.MODE_ACCENT[m]
		var path := "res://assets/ui/modes/%s.jpg" % m
		if ResourceLoader.exists(path):
			b.art = load(path)
		b._seed = float(m.hash() % 1000) * 0.01
		Menus.press_feedback(b)
		return b
	func _process(dt: float) -> void:
		_t += dt
		var want := 1.0 if selected else 0.0
		var k := move_toward(_sel_k, want, dt * (99.0 if Settings.reduce_motion else 4.0))
		_sel_k = k
		var e := k * k * (3.0 - 2.0 * k)
		custom_minimum_size.x = lerpf(W_OFF, W_SEL, e)
		if is_visible_in_tree():
			queue_redraw()
	func _poly(r: Rect2) -> PackedVector2Array:
		var lean := r.size.y * LEAN
		return PackedVector2Array([Vector2(r.position.x + lean, r.position.y), Vector2(r.end.x, r.position.y),
			Vector2(r.end.x - lean, r.end.y), Vector2(r.position.x, r.end.y)])
	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		var pts := _poly(r)
		var e := _sel_k * _sel_k * (3.0 - 2.0 * _sel_k)
		var still := Settings.reduce_motion
		var hot := is_hovered() or has_focus()
		# --- the frame, cover-cropped, drifting slowly
		if art:
			var ts := art.get_size()
			var cover := maxf(W_SEL / ts.x, size.y / ts.y) * 1.06
			var vis := size / (ts * cover)
			var pan := 0.0 if still else _t * 0.018 + _seed
			var ox := (1.0 - vis.x) * (0.5 + 0.42 * sin(pan))
			var oy := (1.0 - vis.y) * (0.5 + 0.3 * cos(pan * 0.7))
			var uvs := PackedVector2Array()
			for p in pts:
				uvs.append(Vector2(ox + p.x / size.x * vis.x, oy + p.y / size.y * vis.y))
			var lum := lerpf(0.6, 1.0, e) + (0.1 if hot else 0.0)
			draw_colored_polygon(pts, Color(lum, lum, lum), uvs, art)
		else:
			draw_colored_polygon(pts, Color(UiStyle.STEEL, 0.95))
		# --- each mode's own motion (quiet on the narrow cards)
		var amt := 0.3 + 0.7 * e
		match mode:
			"chase":
				var ph := fmod(_t * 2.6, 2.0) if not still else 0.0
				var on_red := ph < 1.0
				var a := (0.55 + 0.45 * sin(_t * 26.0)) * amt
				var half := size.x * 0.5
				var x0 := 0.0 if on_red else half
				var col := UiStyle.RED_HOT if on_red else UiStyle.BLUE
				for k in 4:
					draw_colored_polygon(_clip_top(x0, half, size.y * (0.1 + k * 0.05)), Color(col, a * 0.07))
			"sky":
				for k in 3:
					var sp := 14.0 + k * 9.0
					var x := fmod((0.0 if still else _t) * sp + k * 97.0 + _seed * 40.0, size.x + 160.0) - 80.0
					var y := size.y * (0.5 + 0.1 * k)
					var rw := 70.0 + k * 22.0
					for q in 3:
						draw_circle(Vector2(x + q * rw * 0.3, y + absf(q - 1) * 6.0), rw * (0.28 - absf(q - 1) * 0.07),
							Color(1, 1, 1, 0.05 * amt))
			"tournament":
				var cols := [accent, UiStyle.WHITE, Color("#FF5FA2"), Color("#38C8FF")]
				for k in 12:
					var fx := fposmod(sin(k * 12.9898 + _seed) * 43758.5453, 1.0)
					var fall := fposmod((0.0 if still else _t) * (0.12 + 0.05 * fposmod(k * 0.37, 1.0)) + fx * 3.1, 1.0)
					var p := Vector2(fx * size.x + 8.0 * sin(_t * 2.0 + k), fall * size.y * 0.7)
					draw_set_transform(p, _t * 3.0 + k, Vector2.ONE)
					draw_rect(Rect2(-3, -1.5, 6, 3), Color(cols[k % cols.size()], 0.5 * amt))
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		# --- a dark foot for the type
		var lean := size.y * LEAN
		var foot := PackedVector2Array([Vector2(lean * 0.4, size.y * 0.38), Vector2(size.x - lean * 0.4, size.y * 0.38),
			Vector2(size.x - lean, size.y), Vector2(0, size.y)])
		draw_polygon(foot, PackedColorArray([Color(0, 0, 0, 0), Color(0, 0, 0, 0), Color(0, 0, 0, 0.9), Color(0, 0, 0, 0.9)]))
		# --- the mode's colour: a hairline along the top, a bar along the
		# bottom that fills as the card is chosen
		draw_colored_polygon(PackedVector2Array([Vector2(lean, 0), Vector2(size.x, 0), Vector2(size.x - lean * 0.02, 2), Vector2(lean * 0.98, 2)]),
			Color(accent, 0.35 + 0.5 * e))
		if e > 0.0:
			draw_colored_polygon(PackedVector2Array([Vector2(0, size.y - 3), Vector2((size.x - lean) * e, size.y - 3),
				Vector2((size.x - lean) * e - lean * 0.02, size.y), Vector2(0, size.y)]), accent)
			UiStyle.slant_outline(self, r, Color(UiStyle.WHITE, 0.22 * e), 1.0, LEAN)
		if has_focus():
			UiStyle.slant_outline(self, r.grow(3.0), Color(UiStyle.WHITE, 0.9), 2.0, LEAN)
		# --- type: icon, name (two lines on a narrow card), and on the chosen
		# card the mode's line in its colour, then your record
		var name := str(NAMES[mode]).to_upper()
		var fs := int(lerpf(13.0, 18.0, e))
		var lines := [name]
		if UiStyle.text_width(name, fs, "display") > size.x - 26.0 and name.contains(" "):
			lines = [name.get_slice(" ", 0), name.substr(name.find(" ") + 1)]
		var y := size.y - 14.0 - lerpf(0.0, 16.0, e)
		for i in lines.size():
			var ln: String = lines[lines.size() - 1 - i]
			UiStyle.text(self, Vector2(14, y - i * (fs + 2)), ln, fs, UiStyle.WHITE.lerp(UiStyle.SILVER, 1.0 - e), "display")
		# Top: the icon, and on the chosen card the mode's line beside it on a
		# dark tab (reads over any frame).
		var a := clampf((e - 0.4) / 0.6, 0.0, 1.0)
		if a > 0.0:
			var tag := str(TAGS[mode]).to_upper()
			var tw := UiStyle.text_width(tag, 10, "caps")
			UiStyle.slant(self, Rect2(lean * 0.5 + 6, 10, tw + 46, 22), Color(0, 0, 0, 0.62 * a), 0.3)
			UiStyle.text(self, Vector2(lean + 36, 25), tag, 10, Color(UiStyle.WHITE, a), "caps")
		Glyph.draw(self, mode, Vector2(lean + 20, 21), 16.0, accent if e > 0.3 else UiStyle.SILVER, _t)
		if e > 0.02:
			UiStyle.text(self, Vector2(14, size.y - 12), stat.to_upper(), 10, Color(UiStyle.DIM, UiStyle.DIM.a * a), "caps")
	## The top band of the card from x0 to x0+w, `h` deep (inside the slant).
	func _clip_top(x0: float, w: float, h: float) -> PackedVector2Array:
		var lean := size.y * LEAN
		var l := maxf(x0, lean * (1.0 - h / size.y))
		var rr := minf(x0 + w, size.x - lean * h / size.y)
		return PackedVector2Array([Vector2(maxf(x0, lean), 0), Vector2(minf(x0 + w, size.x), 0), Vector2(rr, h), Vector2(l, h)])


## Under the cards: what the chosen mode asks of you, and what it pays as a
## row of small chips; slides in fresh each time the choice changes.
class ModeDetail:
	extends Control
	const INFO := {
		"chase": ["Outrun the police for as long as you can. The heat keeps climbing.", ["Cash per point", "Contracts", "XP"]],
		"sky": ["Shove nine rivals off a shrinking deck above the clouds.", ["Win bonus $2,500", "Cash per KO", "XP"]],
		"tournament": ["Race, survive, then win the final. 24 drivers, one crown.", ["Up to $2,400", "Tourney levels", "XP"]],
	}
	var mode := ""
	var _t := 1.0
	func show_mode(m: String) -> void:
		if m == mode:
			return
		mode = m
		_t = 1.0 if Settings.reduce_motion else 0.0
		queue_redraw()
	func _process(dt: float) -> void:
		if _t < 1.0:
			_t = minf(1.0, _t + dt * 3.4)
			queue_redraw()
	func _draw() -> void:
		if not INFO.has(mode):
			return
		var e := 1.0 - pow(1.0 - _t, 3.0)
		var dx := -18.0 * (1.0 - e)
		var acc: Color = Menus.MODE_ACCENT[mode]
		draw_rect(Rect2(dx, 2, 2, 15), Color(acc, e))
		UiStyle.text(self, Vector2(12 + dx, 15), str(INFO[mode][0]), 14, Color(UiStyle.WHITE, e), "semibold", HORIZONTAL_ALIGNMENT_LEFT, size.x - 14.0)
		var x := 12.0 + dx * 1.4
		var f := UiStyle.font("caps")
		for chip: String in INFO[mode][1]:
			var t := chip.to_upper()
			var w := UiStyle.text_width(t, 10, "caps") + 16.0
			var r := Rect2(x, 26, w, 17)
			draw_rect(r, Color(1, 1, 1, 0.06 * e))
			draw_rect(r, Color(1, 1, 1, 0.16 * e), false, 1.0)
			f.draw_string(get_canvas_item(), Vector2(x + 8, 38), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(UiStyle.SILVER, e))
			x += w + 6.0


## PLAY: the logo's brushed silver with the chosen mode's colour as the cap,
## what it starts written small on the plate, a highlight gliding along the
## top edge now and then. Pressed: darker and dipped (press_feedback).
class PlayButton:
	extends Button
	var sub := ""
	var accent := UiStyle.RED
	var _t := 0.0
	func _init() -> void:
		text = "PLAY"
		flat = true
		focus_mode = Control.FOCUS_ALL
		custom_minimum_size = Vector2(420, 62)
		size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		add_theme_font_size_override("font_size", 30)
		for c in ["font_color", "font_hover_color", "font_focus_color", "font_pressed_color", "font_hover_pressed_color"]:
			add_theme_color_override(c, Color(0, 0, 0, 0))
		var empty := StyleBoxEmpty.new()
		for s in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
			add_theme_stylebox_override(s, empty)
		Menus.press_feedback(self)
	func _process(dt: float) -> void:
		_t += dt
		queue_redraw()
	func _draw() -> void:
		var h := size.y
		var w := size.x
		var lean := 0.22
		var d := h * lean
		var cap_w := 16.0
		var gap := 5.0
		var p_end := w - gap - cap_w
		var plate := Rect2(0, 0, p_end, h)
		var hot := is_hovered() or has_focus()
		var k := -0.14 if is_pressed() else (0.05 if hot else 0.0)
		UiStyle.slant(self, Rect2(Vector2(2, 4), plate.size), Color(0, 0, 0, 0.4), lean)
		UiStyle.metal(self, plate, lean, k)
		draw_line(Vector2(d, 1.0), Vector2(p_end, 1.0), Color(1, 1, 1, 0.85), 1.0, true)
		UiStyle.slash(self, Vector2(p_end - d + gap, 0), cap_w, h, accent.lightened(0.15) if hot else accent, lean)
		# A highlight sweeps the top edge every few seconds.
		if not Settings.reduce_motion:
			var x := fmod(_t * 0.4, 2.2) - 0.2
			if x > 0.0 and x < 1.0:
				draw_rect(Rect2(d + (p_end - d) * x, 1, (p_end - d) * 0.16, 2), Color(1, 1, 1, 0.7 * sin(x * PI)))
		var f := UiStyle.font("display")
		var ty := h * 0.5 + 11.0
		f.draw_string(get_canvas_item(), Vector2(d + 18, ty), "PLAY", HORIZONTAL_ALIGNMENT_LEFT, -1, 30, UiStyle.METAL_INK)
		# The triangle "go" mark after the word.
		var pw := f.get_string_size("PLAY", HORIZONTAL_ALIGNMENT_LEFT, -1, 30).x
		var gx := d + 30 + pw
		draw_colored_polygon(PackedVector2Array([Vector2(gx, h * 0.5 - 7), Vector2(gx + 11, h * 0.5), Vector2(gx, h * 0.5 + 7)]), UiStyle.METAL_INK)
		var sf := UiStyle.font("caps")
		var sw := sf.get_string_size(sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
		sf.draw_string(get_canvas_item(), Vector2(p_end - d * 0.5 - 14 - sw, ty - 4), sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(UiStyle.METAL_INK, 0.62))
		if has_focus():
			UiStyle.slant_outline(self, Rect2(-4, -4, w + 8, h + 8), UiStyle.WHITE, 2.0, lean)


## Bottom right of the title: the car you'll drive, with arrows to step
## through the ones you own; tap the name for the Garage.
class CarSwitch:
	extends HBoxContainer
	var menus: Control
	var plate: Button
	var _id := ""
	var _old := ""
	var _k := 1.0
	var _dir := 1
	static func make(m: Control) -> CarSwitch:
		var s := CarSwitch.new()
		s.menus = m
		s.name = "CarSwitch"
		s.add_theme_constant_override("separation", 2)
		s.alignment = BoxContainer.ALIGNMENT_END
		var prev := s._arrow(-1)
		prev.name = "CarPrev"
		s.add_child(prev)
		s.plate = Button.new()
		s.plate.name = "CarPlate"
		s.plate.flat = true
		s.plate.focus_mode = Control.FOCUS_ALL
		s.plate.custom_minimum_size = Vector2(210, 56)
		var empty := StyleBoxEmpty.new()
		for st in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
			s.plate.add_theme_stylebox_override(st, empty)
		s.plate.pressed.connect(func():
			var g = m.get("game")
			if g and g.has_method("ui_click"):
				g.ui_click()
			m.set("_back_to", "title")
			m.set("_garage_tab", "performance")
			m.call("show_screen", "garage"))
		s.plate.draw.connect(s._draw_plate)
		Menus.press_feedback(s.plate)
		s.add_child(s.plate)
		var nxt := s._arrow(1)
		nxt.name = "CarNext"
		s.add_child(nxt)
		s._id = str(m.get("game").car_id)
		return s
	func _arrow(d: int) -> Button:
		var b := Button.new()
		b.flat = true
		b.focus_mode = Control.FOCUS_ALL
		b.custom_minimum_size = Vector2(40, 56)
		b.tooltip_text = "Previous car" if d < 0 else "Next car"
		var empty := StyleBoxEmpty.new()
		for st in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
			b.add_theme_stylebox_override(st, empty)
		b.pressed.connect(func(): menus.call("title_car_step", d))
		b.draw.connect(func():
			var hot := b.is_hovered() or b.has_focus()
			var owned: Array = SaveData.data["owned"]
			var col := Color(UiStyle.WHITE if hot else UiStyle.SILVER, 1.0 if owned.size() > 1 else 0.3)
			var c := b.size * 0.5 + Vector2(0, 6)
			if hot:
				b.draw_circle(c, 17.0, Color(1, 1, 1, 0.08))
			var s := 6.0 * d
			b.draw_polyline(PackedVector2Array([c + Vector2(-s * 0.6, -9), c + Vector2(s * 0.6, 0), c + Vector2(-s * 0.6, 9)]), col, 2.4, true)
			if b.has_focus():
				b.draw_arc(c, 18.0, 0, TAU, 28, UiStyle.WHITE, 2.0, true))
		for sig in ["mouse_entered", "mouse_exited", "focus_entered", "focus_exited"]:
			b.connect(sig, b.queue_redraw)
		Menus.press_feedback(b)
		return b
	func show_car(id: String, d: int) -> void:
		_old = _id
		_id = id
		_dir = d
		_k = 1.0 if Settings.reduce_motion else 0.0
		set_process(true)
	func _process(dt: float) -> void:
		if _k >= 1.0:
			set_process(false)
			return
		_k = minf(1.0, _k + dt * 4.5)
		plate.queue_redraw()
	func _draw_plate() -> void:
		var e := 1.0 - pow(1.0 - _k, 3.0)
		var hot := plate.is_hovered() or plate.has_focus()
		if _k < 1.0 and _old != "":
			_name(_old, -_dir * 40.0 * e, 1.0 - e, hot)
		_name(_id, _dir * 40.0 * (1.0 - e), e if _old != "" else 1.0, hot)
		var owned: Array = CarCatalog.ORDER.filter(func(id): return id in SaveData.data["owned"])
		var n := owned.size()
		var i := owned.find(_id)
		var sz := plate.size
		# Owned-car pips along the bottom, the current one red.
		var pw := 10.0
		var x0 := sz.x - n * (pw + 3.0)
		for j in n:
			plate.draw_rect(Rect2(x0 + j * (pw + 3.0), sz.y - 3, pw, 2), UiStyle.RED if j == i else Color(1, 1, 1, 0.25))
		if plate.has_focus():
			plate.draw_rect(Rect2(Vector2(-4, -2), sz + Vector2(8, 4)), Color(UiStyle.WHITE, 0.9), false, 2.0)
	func _name(id: String, dx: float, a: float, hot: bool) -> void:
		if not CarCatalog.CARS.has(id) or a <= 0.0:
			return
		var info: Dictionary = CarCatalog.CARS[id]
		var nm := str(info["name"]).to_upper()
		var cls := str(info.get("class", "")).to_upper()
		var sz := plate.size
		var w := UiStyle.text_width(nm, 26, "display")
		UiStyle.text(plate, Vector2(sz.x - w + dx, sz.y - 12), nm, 26, Color(UiStyle.WHITE, a), "display")
		var cl := cls + "  ·  GARAGE ›" if hot else cls
		var cw := UiStyle.text_width(cl, 10, "caps")
		UiStyle.text(plate, Vector2(sz.x - cw + dx * 0.6, sz.y - 40), cl, 10, Color(UiStyle.DIM if not hot else UiStyle.SILVER, a), "caps")


# ---------------------------------------------------------------- pause
## A black slanted sheet from the left: the run so far, contracts, actions.
func _build_pause() -> void:
	var c: Control = screens["pause"]
	var bg := ColorRect.new()
	bg.color = Color(UiStyle.BLACK, 0.45)
	bg.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	c.add_child(bg)
	var sheet := Sheet.new()
	sheet.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	sheet.width_k = 0.5
	c.add_child(sheet)
	var m := _margin(c, 56, 30, 56, 26)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 60)
	m.add_child(row)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	v.custom_minimum_size.x = 380
	row.add_child(v)
	var tb := TitleBlock.new()
	tb.title = "Paused"
	tb.custom_minimum_size = Vector2(300, 52)
	v.add_child(tb)
	# The run so far, one line.
	var sc = game.get("score")
	var dr = game.get("director")
	if sc:
		var stats := HBoxContainer.new()
		stats.add_theme_constant_override("separation", 26)
		v.add_child(stats)
		stats.add_child(_stat_block("Time", UiStyle.time_str(float(sc.time))))
		stats.add_child(_stat_block("Score", UiStyle.thousands(int(sc.score))))
		if dr and game.mode == "chase":
			stats.add_child(_stat_block("Heat", str(int(dr.heat))))
	var gap0 := Control.new()
	gap0.custom_minimum_size.y = 8
	v.add_child(gap0)
	var resume := _btn("Resume", func(): game.resume(), true, 24)
	resume.name = "Resume"
	resume.custom_minimum_size = Vector2(340, 58)
	resume.size_flags_horizontal = SIZE_SHRINK_BEGIN
	v.add_child(resume)
	for d in [["Restart", func(): _transition(func(): game.state = game.State.BUSTED; game.start_run())],
			["Settings", func(): _back_to = "pause"; show_screen("settings")],
			["Quit to menu", func(): _transition(func(): game.quit_to_menu())]]:
		var b := _btn(d[0], d[1], false, 16)
		b.name = d[0]
		b.custom_minimum_size = Vector2(300, 48)
		b.size_flags_horizontal = SIZE_SHRINK_BEGIN
		v.add_child(b)
	# This run's contracts (the HUD shows only the nearest one while driving).
	var ct: Contracts = game.get("contracts")
	if ct and ct.running and not ct.active.is_empty():
		var cv := VBoxContainer.new()
		cv.add_theme_constant_override("separation", 6)
		cv.custom_minimum_size.x = 380
		cv.size_flags_vertical = SIZE_SHRINK_CENTER
		row.add_child(cv)
		cv.add_child(_section("Contracts"))
		for cd in ct.active:
			var p := PanelContainer.new()
			p.add_theme_stylebox_override("panel", UiStyle.row_style(Color(UiStyle.GRAPHITE, 0.8)))
			cv.add_child(p)
			var rv := VBoxContainer.new()
			rv.add_theme_constant_override("separation", 4)
			p.add_child(rv)
			var rh := HBoxContainer.new()
			rv.add_child(rh)
			var nm := _label(str(cd["label"]), 16, UiStyle.WHITE, "bold")
			nm.size_flags_horizontal = SIZE_EXPAND_FILL
			rh.add_child(nm)
			rh.add_child(_label("$%s" % UiStyle.thousands(int(cd["cash"])), 15, UiStyle.SILVER, "black"))
			var bar := RankBar.make(float(cd["progress"]))
			bar.custom_minimum_size = Vector2(320, 6)
			rv.add_child(bar)
	_intro([v] as Array[Control])


func _stat_block(name: String, value: String) -> Control:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", -4)
	v.add_child(_label(name.to_upper(), 11, UiStyle.DIM, "caps"))
	v.add_child(_label(value, 26, UiStyle.WHITE, "display"))
	return v


## A black panel leaning in from the left edge (pause, results).
class Sheet:
	extends Control
	var width_k := 0.5
	func _init() -> void:
		mouse_filter = MOUSE_FILTER_IGNORE
	func _draw() -> void:
		var w := size.x * width_k
		var lean := size.y * 0.18
		draw_colored_polygon(PackedVector2Array([Vector2(0, 0), Vector2(w + lean, 0), Vector2(w, size.y), Vector2(0, size.y)]), Color(UiStyle.BLACK, 0.86))
		draw_colored_polygon(PackedVector2Array([Vector2(w + lean, 0), Vector2(w + lean + 3, 0), Vector2(w + 3, size.y), Vector2(w, size.y)]), Color(UiStyle.RED, 0.9))


# ---------------------------------------------------------------- results
func show_results(r: Dictionary) -> void:
	show_screen("")
	current = "results"
	var c: Control = screens["results"]
	for ch in c.get_children():
		ch.queue_free()
	c.visible = true
	var sheet := Sheet.new()
	sheet.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	sheet.width_k = 0.66
	c.add_child(sheet)
	_shade_edge(c, false, 0.5)
	var m := _margin(c, 56, 26, 48, 22)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 56)
	m.add_child(h)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	v.custom_minimum_size.x = 480
	h.add_child(v)
	var tourn: Dictionary = r.get("tournament", {})
	var battle := r.has("battle") or not tourn.is_empty()
	_results_rows.clear()
	_count_t = 0.0
	_tick_at = -1.0
	_final_landed = false
	var rows: Array
	var head := Headline.new()
	head.custom_minimum_size = Vector2(480, 92)
	v.add_child(head)
	if not tourn.is_empty():
		var tw: bool = tourn["won"]
		var tp := int(tourn["place"])
		head.text = "Champion" if tw else ("Finalist" if int(tourn["rounds"]) >= 2 else "Eliminated")
		head.col = TourneyKit.LEMON if tw else (UiStyle.WHITE if int(tourn["rounds"]) >= 2 else UiStyle.RED)
		head.sub = "SKY TOURNAMENT  ·  " + ("YOU TOOK THE CROWN" if tw else "OUT IN %s  ·  CROWN: %s" % [str(tourn["round_name"]), str(tourn["champion"]).to_upper()])
		var lv0 := int(tourn["level_before"])
		var lv1 := int(tourn["level"])
		rows = [
			["Finished", func(_k): return "%d%s of %d" % [tp, _ordinal(tp), TourneyRoster.SIZE]],
			["Rounds cleared", func(k): return "%d / 3" % int(round(int(tourn["reached"]) * k))],
			["Knockouts", func(k): return str(int(tourn["knockouts"] * k))],
			["Falls", func(k): return str(int(tourn["falls"] * k))],
			["Tournament XP", func(k): return "+%s" % UiStyle.thousands(int(tourn["tourney_xp"] * k))],
			["Driver level", func(_k): return ("%d  ›  %d" % [lv0, lv1]) if lv1 > lv0 else str(lv1)],
		]
	elif battle:
		var won: bool = r["won"]
		head.text = "Champion" if won else "Knocked out"
		head.col = UiStyle.WHITE if won else UiStyle.RED
		head.sub = str(game.MODE_NAMES.get(r["battle"], "")).to_upper() + ("  ·  LAST CAR STANDING" if won else "  ·  OVER THE EDGE")
		var place := int(r["place"])
		rows = [
			["Finished", func(_k): return "%d%s of %d" % [place, _ordinal(place), Arena.N_CARS]],
			["Knockouts", func(k): return str(int(r["knockouts"] * k))],
			["Lasted", func(k): return UiStyle.time_str(float(r["time"]) * k)],
			["Top speed", func(k): return "%d km/h" % int(r["top_speed"] * 3.6 * k)],
			["Air time", func(k): return "%.1f s" % (float(r["air_time"]) * k)],
		]
	else:
		head.text = "Busted"
		head.col = UiStyle.RED
		head.sub = "SURVIVED %s  ·  HEAT %d" % [UiStyle.time_str(float(r["time"])), maxi(1, int(r["max_heat"]))]
		rows = [
			["Survived", func(k): return UiStyle.time_str(float(r["time"]) * k)],
			["Police vehicles wrecked", func(k): return str(int(r["police_wrecked"] * k))],
			["Near misses", func(k): return str(int(r["near_misses"] * k))],
			["Roadblocks escaped", func(k): return str(int(r["roadblocks"] * k))],
			["Distance travelled", func(k): return "%.1f km" % (r["distance"] / 1000.0 * k)],
			["Top speed", func(k): return "%d km/h" % int(r["top_speed"] * 3.6 * k)],
			["Highest heat", func(k): return str(maxi(1, int(round(r["max_heat"] * k))))],
			["Contracts finished", func(k): return str(int(r.get("contracts", 0) * k))],
			["Getaway gates  ·  best streak", func(k): return "%d  ·  x%d" % [int(r.get("checkpoints", 0) * k), int(r.get("best_streak", 0) * k)]],
		]
	var i := 0
	for row in rows:
		var hb := HBoxContainer.new()
		hb.custom_minimum_size = Vector2(460, 26)
		var name_l := _label(str(row[0]).to_upper(), 13, UiStyle.DIM, "caps")
		name_l.size_flags_horizontal = SIZE_EXPAND_FILL
		hb.add_child(name_l)
		var val := _label("", 20, UiStyle.WHITE, "display")
		hb.add_child(val)
		v.add_child(hb)
		UiStyle.enter(hb, 0.15 + i * 0.07, Vector2(-30, 0), 0.3)
		_results_rows.append([val, row[1], 0, 0.25 + i * 0.12])
		i += 1
	var sep := Control.new()
	sep.custom_minimum_size.y = 8
	v.add_child(sep)
	var fs := ScorePlate.new()
	fs.custom_minimum_size = Vector2(460, 64)
	v.add_child(fs)
	_final_plate = fs
	_results_rows.append([fs, func(k): return UiStyle.thousands(int(r["score"] * k)), 0, 1.2])
	# Right column: cash, records, rank, challenges, then the actions.
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 8)
	right.custom_minimum_size.x = 320
	h.add_child(right)
	var top := Control.new()
	top.custom_minimum_size.y = 12
	right.add_child(top)
	right.add_child(_label("EARNED", 12, UiStyle.DIM, "caps"))
	var earned := _label("+$%s" % UiStyle.thousands(int(r["currency"])), 36, UiStyle.WHITE, "display")
	right.add_child(earned)
	UiStyle.enter(earned, 1.0, Vector2(0, 14), 0.35)
	var bank := HBoxContainer.new()
	bank.add_theme_constant_override("separation", 8)
	bank.add_child(_label("BANK", 12, UiStyle.DIM, "caps"))
	bank.add_child(_cash_label(15))
	right.add_child(bank)
	if int(tourn.get("level", 0)) > int(tourn.get("level_before", 0)):
		var lt := Tag.make("DRIVER LEVEL %d" % int(tourn["level"]), TourneyKit.LEMON)
		right.add_child(lt)
		UiStyle.enter(lt, 1.4, Vector2(40, 0), 0.3)
	var names := {"best_round": "FURTHEST YET", "best_place": "BEST FINISH", "best_ko": "MOST KNOCKOUTS", "best_score": "NEW BEST SCORE", "best_time": "LONGEST CHASE", "best_heat": "HIGHEST HEAT",
		"best_wrecked": "MOST COPS WRECKED", "best_near_misses": "MOST NEAR MISSES", "best_distance": "FURTHEST DRIVE"}
	var j := 0
	for rec in r.get("records", []):
		if battle or SaveData.data["runs"] > 1 or rec == "best_score":
			var tag := Tag.make(str(names.get(rec, rec)), UiStyle.RED)
			right.add_child(tag)
			UiStyle.enter(tag, 1.5 + j * 0.12, Vector2(40, 0), 0.3)
			j += 1
	if int(r.get("contract_cash", 0)) > 0:
		right.add_child(_label("INCL. CONTRACTS  +$%s" % UiStyle.thousands(int(r["contract_cash"])), 12, UiStyle.DIM, "caps"))
	var xp := int(SaveData.data.get("xp", 0))
	for rk in r.get("ranks", []):
		var t2 := Tag.make("RANK UP: %s  +$%s" % [str(rk[0]).to_upper(), UiStyle.thousands(int(rk[1]))], UiStyle.SILVER)
		right.add_child(t2)
		UiStyle.enter(t2, 1.7 + j * 0.12, Vector2(40, 0), 0.3)
		j += 1
	var rr := HBoxContainer.new()
	rr.add_theme_constant_override("separation", 10)
	rr.add_child(_label(Progression.rank_name(xp).to_upper(), 13, UiStyle.SILVER, "caps"))
	var bar := RankBar.make(Progression.rank_progress(xp))
	bar.custom_minimum_size = Vector2(160, 18)
	rr.add_child(bar)
	right.add_child(rr)
	for ch in r.get("challenges", []):
		right.add_child(_label("✓ %s  +$%s" % [str(ch["name"]).to_upper(), UiStyle.thousands(int(ch["reward"]))], 13, UiStyle.SILVER, "caps"))
	var gap := Control.new()
	gap.size_flags_vertical = SIZE_EXPAND_FILL
	right.add_child(gap)
	var retry := _btn("Rematch" if battle else "Retry", func(): _transition(func(): game.start_run()), true, 26)
	retry.name = "Retry"
	retry.custom_minimum_size = Vector2(300, 60)
	retry.size_flags_horizontal = SIZE_SHRINK_BEGIN
	right.add_child(retry)
	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 8)
	right.add_child(row2)
	for d in [["Garage", func(): _back_to = "title"; game.quit_to_menu(); show_screen("garage")],
			["Career", func(): _back_to = "title"; game.quit_to_menu(); show_screen("records")],
			["Menu", func(): _transition(func(): game.quit_to_menu())]]:
		var b := _btn(d[0], d[1], false, 14)
		b.name = "Results" + d[0]
		b.custom_minimum_size = Vector2(102, 46)
		row2.add_child(b)
	_focus_first.call_deferred(right)
	_intro([head] as Array[Control])


var _final_plate: Control
var _tick_at := -1.0
var _final_landed := false


## The final score has finished counting: it lands with a flash and a thump.
func _land_final() -> void:
	_final_landed = true
	if _final_plate and is_instance_valid(_final_plate):
		_final_plate.set("flash", 1.0)
	Settings.haptic(45, 0.8)
	if game.audio:
		game.audio.ui_stamp()


## BUSTED / CHAMPION: huge italic, a red rule that draws itself, a sub line.
class Headline:
	extends Control
	var text := ""
	var sub := ""
	var col := UiStyle.RED
	var _t := 0.0
	func _init() -> void:
		mouse_filter = MOUSE_FILTER_IGNORE
	func _process(dt: float) -> void:
		if _t < 2.0:
			_t += dt
			queue_redraw()
	func _draw() -> void:
		var k := 1.0 if Settings.reduce_motion else clampf(_t / 0.45, 0.0, 1.0)
		var e := 1.0 - pow(1.0 - k, 3.0)
		var t := text.to_upper()
		var s := 68
		# Slams in from slightly bigger and to the right.
		var off := (1.0 - e) * 40.0
		UiStyle.text(self, Vector2(off, 62), t, s, Color(col, e), "display")
		var w := UiStyle.text_width(t, s, "display")
		var rk := clampf((_t - 0.25) / 0.5, 0.0, 1.0) if not Settings.reduce_motion else 1.0
		UiStyle.rule(self, Vector2(0, 72), (w + 60.0) * rk, UiStyle.RED, 3.0)
		if sub != "":
			UiStyle.text(self, Vector2(2, 90), sub, 12, Color(UiStyle.SILVER, rk), "caps")


## FINAL SCORE: the label, the figure counting up, a light sweep when it lands.
class ScorePlate:
	extends Control
	var text := ""
	var flash := 0.0
	func _init() -> void:
		mouse_filter = MOUSE_FILTER_IGNORE
	func _process(dt: float) -> void:
		flash = maxf(0.0, flash - dt * 1.2)
		queue_redraw()
	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		UiStyle.slant(self, r, Color(UiStyle.GRAPHITE_HI, 0.9), 0.2)
		UiStyle.slant(self, Rect2(0, 0, 10, size.y), UiStyle.RED, 0.2)
		UiStyle.text(self, Vector2(28, 26), "FINAL SCORE", 13, UiStyle.DIM, "caps")
		var w := UiStyle.text_width(text, 40, "display")
		UiStyle.text(self, Vector2(size.x - w - 26, 50), text, 40, UiStyle.WHITE.lerp(UiStyle.RED_HOT, flash * 0.6), "display")
		if flash > 0.0:
			var x := (1.0 - flash) * (size.x + 120.0) - 60.0
			UiStyle.slant(self, Rect2(x, 0, 50, size.y), Color(1, 1, 1, 0.22 * flash), 0.4)


## A slanted tag: NEW BEST SCORE, RANK UP.
class Tag:
	extends Control
	var text := ""
	var col := UiStyle.RED
	static func make(t: String, c: Color) -> Tag:
		var g := Tag.new()
		g.text = t
		g.col = c
		g.custom_minimum_size = Vector2(UiStyle.text_width(t, 13, "caps") + 40, 26)
		g.size_flags_horizontal = SIZE_SHRINK_BEGIN
		g.mouse_filter = MOUSE_FILTER_IGNORE
		return g
	func _draw() -> void:
		UiStyle.slant(self, Rect2(Vector2.ZERO, size), col, 0.3)
		UiStyle.text(self, Vector2(16, 18), text, 13, UiStyle.BLACK if col == UiStyle.SILVER else UiStyle.WHITE, "caps")


static func _ordinal(n: int) -> String:
	if n % 100 in [11, 12, 13]:
		return "th"
	return ["th", "st", "nd", "rd", "th", "th", "th", "th", "th", "th"][n % 10]


# ---------------------------------------------------------------- about
func _build_about() -> void:
	var c: Control = screens["about"]
	_backdrop(c)
	_shade(c, true, 0.95)
	var m := _margin(c, 46, 22, 46, 20)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	m.add_child(v)
	var head := _header(v, "About", "", func(): _back_to = _back_to_about; show_screen("settings"))
	var body := HBoxContainer.new()
	body.add_theme_constant_override("separation", 40)
	v.add_child(body)
	var logo := LogoArt.make("logo", 300.0)
	logo.size_flags_vertical = SIZE_SHRINK_BEGIN
	body.add_child(logo)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	col.size_flags_horizontal = SIZE_EXPAND_FILL
	body.add_child(col)
	col.add_child(_label("NEVER STOP  %s" % ProjectSettings.get_setting("application/config/version", ""), 22, UiStyle.WHITE, "display"))
	col.add_child(_label("A MUSA STUDIOS GAME", 12, UiStyle.DIM, "caps"))
	for line in ["Design, code, city, cars, sound and music: Musa Studios (made in-house, largely procedurally).",
			"Engine: Godot Engine (MIT licence) · Physics: Jolt Physics (MIT licence).",
			"Typefaces: Saira by Omnibus-Type, Outfit by the Outfit Project Authors and Oswald by the Oswald Project Authors, SIL Open Font Licence 1.1.",
			"Surface detail textures: Poly Haven (CC0).",
			"Privacy: NEVER STOP collects nothing. No accounts, no ads, no tracking; your progress stays on this device."]:
		var l := _label(line, 15, UiStyle.SILVER, "semibold")
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size.x = 560
		col.add_child(l)
	var lic := ScrollContainer.new()
	lic.custom_minimum_size = Vector2(560, 150)
	lic.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(lic)
	var lt := _label(Engine.get_license_text(), 11, UiStyle.DIM, "medium")
	lt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lt.custom_minimum_size.x = 540
	lic.add_child(lt)
	_intro([head, body] as Array[Control])


# ---------------------------------------------------------------- driver profile
## Sky Tournament identity: name, badge, colour; level and stats.
func _build_profile() -> void:
	var c: Control = screens["profile"]
	_backdrop(c)
	_shade(c, true, 0.95)
	var m := _margin(c, 46, 22, 46, 20)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	m.add_child(v)
	var prof := TourneyRoster.player_profile(SaveData)
	var head := _header(v, "Driver Profile", "Sky Tournament")
	var body := HBoxContainer.new()
	body.add_theme_constant_override("separation", 40)
	body.size_flags_vertical = SIZE_EXPAND_FILL
	v.add_child(body)
	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 10)
	left.custom_minimum_size.x = 430
	body.add_child(left)
	var card := DriverCard.new()
	card.prof = prof
	card.custom_minimum_size = Vector2(430, 112)
	left.add_child(card)
	left.add_child(_section("Name"))
	var nrow := HBoxContainer.new()
	nrow.add_theme_constant_override("separation", 8)
	left.add_child(nrow)
	var le := LineEdit.new()
	le.text = str(prof["name"])
	le.max_length = 16
	le.custom_minimum_size = Vector2(250, 46)
	le.add_theme_font_override("font", UiStyle.font("semibold"))
	le.add_theme_font_size_override("font_size", 20)
	le.name = "NameEdit"
	var commit := func(_t := ""):
		var cn := TourneyRoster.clean_name(le.text)
		if cn == "":
			toast("3 to 16 letters, numbers, _ or -")
			le.text = str(prof["name"])
			return
		prof["name"] = cn
		le.text = cn
		SaveData.save()
		card.queue_redraw()
	le.text_submitted.connect(commit)
	le.focus_exited.connect(commit)
	nrow.add_child(le)
	var rnd := _btn("Random", func():
		var r := RandomNumberGenerator.new()
		r.randomize()
		le.text = TourneyRoster.make_name(r, {})
		commit.call(), false, 14)
	rnd.custom_minimum_size = Vector2(110, 46)
	nrow.add_child(rnd)
	left.add_child(_section("Badge"))
	var bg := GridContainer.new()
	bg.columns = 6
	bg.add_theme_constant_override("h_separation", 6)
	bg.add_theme_constant_override("v_separation", 6)
	left.add_child(bg)
	for b in TourneyRoster.BADGES:
		var bb := SwatchButton.new()
		bb.badge = b
		bb.col = TourneyRoster.COLOURS[int(prof.get("colour", 0)) % TourneyRoster.COLOURS.size()]
		bb.on = str(prof.get("badge", "")) == b
		bb.custom_minimum_size = Vector2(56, 44)
		bb.pressed.connect(func():
			game.ui_click()
			prof["badge"] = b
			SaveData.save()
			for o in bg.get_children():
				o.on = o.badge == b
				o.queue_redraw()
			card.queue_redraw())
		bg.add_child(bb)
	left.add_child(_section("Colour"))
	var cg := HBoxContainer.new()
	cg.add_theme_constant_override("separation", 6)
	left.add_child(cg)
	for i in TourneyRoster.COLOURS.size():
		var cb := SwatchButton.new()
		cb.col = TourneyRoster.COLOURS[i]
		cb.on = int(prof.get("colour", 0)) == i
		cb.custom_minimum_size = Vector2(44, 40)
		cb.pressed.connect(func():
			game.ui_click()
			prof["colour"] = i
			SaveData.save()
			for o in cg.get_children():
				o.on = o.col == TourneyRoster.COLOURS[i]
				o.queue_redraw()
			for o in bg.get_children():
				o.col = TourneyRoster.COLOURS[i]
				o.queue_redraw()
			card.queue_redraw())
		cg.add_child(cb)
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 4)
	right.size_flags_horizontal = SIZE_EXPAND_FILL
	body.add_child(right)
	right.add_child(_section("Stats"))
	var played := int(prof.get("played", 0))
	var bp := int(prof.get("best_place", 0))
	for pair in [["Tournaments", str(played)], ["Crowns", str(int(prof.get("wins", 0)))],
			["Finals reached", str(int(prof.get("finals", 0)))],
			["Rounds qualified", str(int(prof.get("qualified", 0)))],
			["Best finish", ("%d%s" % [bp, _ordinal(bp)]) if bp > 0 else "–"],
			["Knockouts", str(int(prof.get("knockouts", 0)))], ["Falls", str(int(prof.get("falls", 0)))],
			["Win rate", ("%d%%" % int(round(100.0 * int(prof.get("wins", 0)) / played))) if played > 0 else "–"]]:
		right.add_child(_row(pair[0], pair[1]))
	_intro([head, body] as Array[Control])


## The player's name plate: badge, name, level and progress to the next.
class DriverCard:
	extends Control
	var prof: Dictionary
	func _draw() -> void:
		var col: Color = TourneyRoster.COLOURS[int(prof.get("colour", 0)) % TourneyRoster.COLOURS.size()]
		var r := Rect2(Vector2.ZERO, size)
		UiStyle.slant(self, r, Color(UiStyle.BLACK, 0.8), 0.12)
		UiStyle.slant(self, Rect2(r.position, Vector2(7, r.size.y)), col, 0.12)
		var cc := Vector2(62, size.y * 0.5)
		draw_circle(cc, 38.0, col)
		draw_circle(cc, 32.0, Color(0.04, 0.04, 0.08))
		TourneyHud.draw_badge(self, cc, 20.0, str(prof.get("badge", "bolt")), col.lightened(0.3))
		UiStyle.text(self, Vector2(118, 44), str(prof.get("name", "")), 30, UiStyle.WHITE, "display")
		var xp := int(prof.get("xp", 0))
		var lv := TourneyRoster.level_for(xp)
		var pg := TourneyRoster.level_progress(xp)
		UiStyle.text(self, Vector2(118, 70), "LEVEL %d" % lv, 14, col.lightened(0.25), "caps")
		var bw := size.x - 140.0
		draw_rect(Rect2(118, 82, bw, 6), Color(1, 1, 1, 0.12))
		draw_rect(Rect2(118, 82, bw * float(pg.x) / maxf(pg.y, 1), 6), col)
		UiStyle.text(self, Vector2(118, 102), "%s / %s XP" % [UiStyle.thousands(pg.x), UiStyle.thousands(pg.y)], 11, UiStyle.DIM, "caps")


## A colour swatch (or, with a badge, a badge glyph on that colour).
class SwatchButton:
	extends Button
	var col := Color.WHITE
	var badge := ""
	var on := false
	func _init() -> void:
		flat = true
		focus_mode = Control.FOCUS_ALL
	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		UiStyle.slant(self, r, Color(UiStyle.STEEL, 0.9) if on else Color(UiStyle.GRAPHITE, 0.8), 0.2)
		if badge == "":
			UiStyle.slant(self, r.grow(-5), col, 0.2)
		else:
			TourneyHud.draw_badge(self, size * 0.5, 13.0, badge, col if on else UiStyle.SILVER)
		if on or has_focus():
			UiStyle.slant_outline(self, r, UiStyle.WHITE if on else Color(1, 1, 1, 0.5), 2.0, 0.2)


# ---------------------------------------------------------------- how to play
func _build_help() -> void:
	var c: Control = screens["help"]
	_backdrop(c)
	_shade(c, true, 0.95)
	var m := _margin(c, 46, 22, 46, 20)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	m.add_child(v)
	var head := _header(v, "How to play")
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 44)
	v.add_child(cols)
	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 3)
	left.custom_minimum_size.x = 500
	cols.add_child(left)
	left.add_child(_section("Controls"))
	var stick := Settings.right_mode == "stick"
	var gas := ("hold right side" if stick else "GAS pedal (right)") if Settings.accelerate != "auto" else "automatic"
	var k := 0
	for row in [["", "Touch", "Keys", "Pad"], ["Accelerate", gas, "W / ↑", "RT"],
			["Steer", "slide left thumb", "A D / ← →", "stick"],
			["Brake / reverse", "right: drag down" if stick else "BRAKE pedal", "S / ↓", "LT"],
			["Drift", "right: drag sideways" if stick else "DRIFT", "Space", "A"],
			["Nitro", "right: drag up" if stick else "NOS", "Shift", "X"], ["Jump (kit)", "JUMP", "E", "B"],
			["Drop (kit)", "SPIKES / MINE", "Q", "LB"], ["Recover", "automatic", "R", "Y"],
			["Pause", "II", "Esc", "Start"]]:
		var p := PanelContainer.new()
		p.add_theme_stylebox_override("panel", UiStyle.row_style(Color(1, 1, 1, 0.035 if k % 2 == 1 else 0.0)))
		var hb := HBoxContainer.new()
		p.add_child(hb)
		for i in 4:
			var head_row: bool = row[0] == ""
			var l := _label(str(row[i]).to_upper() if head_row or i == 0 else str(row[i]), 12 if head_row or i == 0 else 15,
				UiStyle.DIM if head_row or i == 0 else UiStyle.WHITE, "caps" if head_row or i == 0 else "semibold")
			l.custom_minimum_size.x = [130, 170, 100, 70][i]
			hb.add_child(l)
		left.add_child(p)
		k += 1
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 6)
	right.size_flags_horizontal = SIZE_EXPAND_FILL
	cols.add_child(right)
	right.add_child(_section("The chase"))
	for line in ["The police will catch you. Survive as long as you can.",
			"Heat rises every minute: interceptors, PIT rammers, heavies, roadblocks, spikes, a helicopter.",
			"You're only busted when you're boxed in and stopped. Keep moving.",
			"Panels dent and fall off and the car gets slower. Drive through a green beacon to fix everything.",
			"Near misses, drifts, air, flat-out runs and wrecked cops build your CHAIN multiplier.",
			"Race the clock to each red GETAWAY gate: every one you make adds ×0.25 to all your points (up to ×2.5), and every fourth shakes the heat down a level.",
			"Contracts pay extra cash. Every point is career XP: rank up for cash bonuses.",
			"Battles: last car on the arena wins. Grab crates: SLAM (next hit ×2), SHIELD, BOOST. The Sky Arena's edge falls away as the fight goes on.",
			"Sky Tournament: 24 drivers, three rounds above the clouds. Race the obstacle course (16 qualify), survive the arena (8 qualify), then win the final. Fall off the course and you're back at the last checkpoint.",
			"Spend cash in the GARAGE on cars, upgrades and paint, and in the WORKSHOP on battle kit."]:
		var hb2 := HBoxContainer.new()
		hb2.add_theme_constant_override("separation", 10)
		var bullet := _label("/", 15, UiStyle.RED, "display")
		bullet.size_flags_vertical = SIZE_SHRINK_BEGIN
		hb2.add_child(bullet)
		var l2 := _label(line, 15, UiStyle.SILVER, "semibold")
		l2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l2.custom_minimum_size.x = 420
		l2.size_flags_horizontal = SIZE_EXPAND_FILL
		hb2.add_child(l2)
		right.add_child(hb2)
	_intro([head, cols] as Array[Control])


# ---------------------------------------------------------------- records (career)
func _build_records() -> void:
	var c: Control = screens["records"]
	_backdrop(c)
	_shade(c, true, 0.95)
	var m := _margin(c, 46, 22, 46, 20)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	m.add_child(v)
	var d: Dictionary = SaveData.data
	var head := _header(v, "Career", "Rank, records, challenges")
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 40)
	cols.size_flags_vertical = SIZE_EXPAND_FILL
	v.add_child(cols)
	var bests := VBoxContainer.new()
	bests.add_theme_constant_override("separation", 2)
	bests.custom_minimum_size.x = 340
	cols.add_child(bests)
	var xp := int(d.get("xp", 0))
	var rank_row := HBoxContainer.new()
	rank_row.add_theme_constant_override("separation", 12)
	bests.add_child(rank_row)
	rank_row.add_child(_rank_plate())
	var g0 := Control.new()
	g0.custom_minimum_size.y = 8
	bests.add_child(g0)
	bests.add_child(_section("Personal bests"))
	for pair in [["Score", UiStyle.thousands(int(d["best_score"]))], ["Longest chase", UiStyle.time_str(float(d["best_time"]))],
			["Highest heat", str(int(d["best_heat"]))], ["Cops wrecked", str(int(d["best_wrecked"]))],
			["Near misses", str(int(d["best_near_misses"]))], ["Distance", "%.1f km" % (float(d["best_distance"]) / 1000.0)]]:
		bests.add_child(_row(pair[0], pair[1]))
	var mid := VBoxContainer.new()
	mid.add_theme_constant_override("separation", 2)
	mid.custom_minimum_size.x = 300
	cols.add_child(mid)
	mid.add_child(_section("Lifetime"))
	for pair in [["Career XP", UiStyle.thousands(xp)],
			["Contracts", str(int(d.get("total_contracts", 0)))], ["Chases", str(int(d["runs"]))], ["Time on the run", UiStyle.time_str(float(d["total_time"]))],
			["Distance", "%.1f km" % (float(d["total_distance"]) / 1000.0)], ["Cops wrecked", str(int(d["total_wrecked"]))],
			["Roadblocks escaped", str(int(d["total_roadblocks"]))], ["Cash earned", "$" + UiStyle.thousands(int(d["cash_earned"]))]]:
		mid.add_child(_row(pair[0], pair[1]))
	var bs: Dictionary = d.get("battles", {})
	if not bs.is_empty():
		var g1 := Control.new()
		g1.custom_minimum_size.y = 6
		mid.add_child(g1)
		mid.add_child(_section("Battles"))
		for mk in ["sky"]:
			if not bs.has(mk):
				continue
			var r: Dictionary = bs[mk]
			var bp := int(r["best_place"])
			mid.add_child(_row(str(game.MODE_NAMES[mk]), "%d/%d won · best %d%s · %d KO" % [int(r["wins"]), int(r["played"]),
				bp, _ordinal(bp), int(r["best_ko"])]))
	var tp: Dictionary = d.get("tourney", {})
	if int(tp.get("played", 0)) > 0:
		var g2 := Control.new()
		g2.custom_minimum_size.y = 6
		mid.add_child(g2)
		mid.add_child(_section("Sky Tournament"))
		mid.add_child(_row("Driver level", str(TourneyRoster.level_for(int(tp.get("xp", 0))))))
		mid.add_child(_row("Crowns · finals · played", "%d · %d · %d" % [int(tp.get("wins", 0)), int(tp.get("finals", 0)), int(tp.get("played", 0))]))
		var pb := _btn("Driver profile", func(): _back_to = "records"; show_screen("profile"), false, 14)
		pb.custom_minimum_size = Vector2(200, 40)
		pb.size_flags_horizontal = SIZE_SHRINK_BEGIN
		mid.add_child(pb)
	var ch := VBoxContainer.new()
	ch.add_theme_constant_override("separation", 4)
	ch.size_flags_horizontal = SIZE_EXPAND_FILL
	cols.add_child(ch)
	var done := 0
	for cc in Progression.CHALLENGES:
		if SaveData.challenge_done(cc["id"]):
			done += 1
	ch.add_child(_section("Challenges  %d / %d" % [done, Progression.CHALLENGES.size()]))
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	ch.add_child(scroll)
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 3)
	list.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(list)
	for cc in Progression.CHALLENGES:
		var ok := SaveData.challenge_done(cc["id"])
		var p := PanelContainer.new()
		p.add_theme_stylebox_override("panel", UiStyle.row_style(Color(1, 1, 1, 0.05 if ok else 0.025), UiStyle.RED if ok else Color(1, 1, 1, 0.1)))
		list.add_child(p)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 10)
		p.add_child(hb)
		var tv := VBoxContainer.new()
		tv.add_theme_constant_override("separation", -2)
		tv.size_flags_horizontal = SIZE_EXPAND_FILL
		hb.add_child(tv)
		tv.add_child(_label(str(cc["name"]).to_upper(), 13, UiStyle.WHITE if ok else UiStyle.SILVER, "caps"))
		var dl := _label(str(cc["desc"]), 13, UiStyle.DIM, "semibold")
		dl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		tv.add_child(dl)
		hb.add_child(_label("✓" if ok else "$" + UiStyle.thousands(int(cc["reward"])), 15, UiStyle.RED_HOT if ok else UiStyle.SILVER, "display"))
	_intro([head, cols] as Array[Control])


func _row(a: String, b: String) -> Control:
	var p := PanelContainer.new()
	var sb := UiStyle.row_style(Color(0, 0, 0, 0))
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	sb.content_margin_left = 2
	sb.border_color = Color(1, 1, 1, 0.06)
	sb.border_width_bottom = 1
	p.add_theme_stylebox_override("panel", sb)
	var hb := HBoxContainer.new()
	p.add_child(hb)
	var l := _label(a.to_upper(), 12, UiStyle.DIM, "caps")
	l.size_flags_horizontal = SIZE_EXPAND_FILL
	hb.add_child(l)
	hb.add_child(_label(b, 17, UiStyle.WHITE, "display"))
	return p


# ---------------------------------------------------------------- settings
func _build_settings() -> void:
	var c: Control = screens["settings"]
	_backdrop(c)
	_shade(c, true, 0.95)
	var m := _margin(c, 46, 22, 46, 20)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	m.add_child(v)
	var head := _header(v, "Settings", "", func(): Settings.save(); show_screen(_back_to), "Done")
	head.get_child(0).name = "Done"
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0, 300)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(scroll)
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 48)
	cols.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(cols)
	var a := _settings_col(cols)
	var b := _settings_col(cols)
	a.add_child(_section("Display"))
	var ga := _settings_grid(a)
	_choice(ga, "Graphics", ["Low", "Medium", "High"], Settings.quality, func(i): Settings.quality = i; Settings.apply(); toast("Applies fully on the next chase"))
	_choice(ga, "Time of day", ["Cycle", "Day", "Dusk", "Night"], ["cycle", "day", "sunset", "night"].find(Settings.time_of_day),
		func(i): Settings.time_of_day = ["cycle", "day", "sunset", "night"][i]; Settings.apply())
	_choice(ga, "Image", ["Crisp", "Natural"], 0 if Settings.look == "crisp" else 1,
		func(i): Settings.look = "crisp" if i == 0 else "clean"; Settings.apply())
	_choice(ga, "Camera", ["Near", "Normal", "Far"], Settings.camera_distance, func(i): Settings.camera_distance = i; game.camera.distance_setting = i)
	a.add_child(_section("Controls"))
	var gc := _settings_grid(a)
	_choice(gc, "Steering", ["Slide", "Buttons", "Tilt"], ["zones", "buttons", "tilt"].find(Settings.steer_mode),
		func(i): Settings.steer_mode = ["zones", "buttons", "tilt"][i]; game.touch.steer_mode = Settings.steer_mode)
	var rh := 2 if Settings.accelerate == "auto" else (0 if Settings.right_mode == "stick" else 1)
	_choice(gc, "Right hand", ["Stick", "Pedals", "Auto gas"], rh,
		func(i): Settings.right_mode = "pedals" if i == 1 else "stick"; Settings.accelerate = "auto" if i == 2 else "pedal"; game.touch.release_all())
	_slider(gc, "Steering feel", 0.5, 1.6, Settings.steer_sensitivity, func(x): Settings.steer_sensitivity = x)
	b.add_child(_section("Sound"))
	var gs := _settings_grid(b)
	_slider(gs, "Music", 0.0, 1.0, Settings.music_volume, func(x): Settings.music_volume = x; Settings.apply())
	_slider(gs, "Effects", 0.0, 1.0, Settings.sfx_volume, func(x): Settings.sfx_volume = x; Settings.apply())
	b.add_child(_section("Comfort & access"))
	var gx := _settings_grid(b)
	_toggle(gx, "Vibration", Settings.haptics, func(on): Settings.haptics = on)
	_toggle(gx, "Reduce motion", Settings.reduce_motion, func(on): Settings.reduce_motion = on; game.camera.reduce_motion = on)
	_toggle(gx, "High-contrast HUD", Settings.high_contrast_hud, func(on): Settings.high_contrast_hud = on)
	_toggle(gx, "Show frame rate", Settings.show_perf, func(on): Settings.show_perf = on; game.hud.perf = on)
	b.add_child(_section("Profile"))
	var gp := _settings_grid(b)
	gp.add_child(_setting_name("Tutorial"))
	var tut := _btn("Replay next chase", func():
		SaveData.data["tutorial_done"] = false
		SaveData.save()
		toast("The tutorial runs on your next chase."), false, 13)
	tut.custom_minimum_size = Vector2(200, 42)
	tut.size_flags_horizontal = SIZE_SHRINK_BEGIN
	gp.add_child(tut)
	gp.add_child(_setting_name("Progress"))
	var reset := _btn("Reset everything", func(): pass, false, 13)
	reset.name = "Reset"
	reset.custom_minimum_size = Vector2(200, 42)
	reset.size_flags_horizontal = SIZE_SHRINK_BEGIN
	# Two taps: the first arms it, the second (within 4 s) wipes the profile.
	reset.pressed.connect(func():
		if reset.get_meta("armed", 0.0) > Time.get_ticks_msec() / 1000.0:
			SaveData.reset_profile()
			game.select_car("kestrel")
			reset.text = "RESET EVERYTHING"
			reset.set_meta("armed", 0.0)
			toast("Progress reset.")
		else:
			reset.text = "TAP AGAIN TO ERASE ALL"
			reset.set_meta("armed", Time.get_ticks_msec() / 1000.0 + 4.0))
	gp.add_child(reset)
	gp.add_child(_setting_name("About"))
	var ab := _btn("Credits & licences", func(): _back_to_about = _back_to; show_screen("about"), false, 13)
	ab.custom_minimum_size = Vector2(200, 42)
	ab.size_flags_horizontal = SIZE_SHRINK_BEGIN
	gp.add_child(ab)
	_intro([head, scroll] as Array[Control])


func _settings_col(parent: Control) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	v.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(v)
	return v


func _settings_grid(parent: Control) -> GridContainer:
	var g := GridContainer.new()
	g.columns = 2
	g.add_theme_constant_override("h_separation", 18)
	g.add_theme_constant_override("v_separation", 8)
	parent.add_child(g)
	var gap := Control.new()
	gap.custom_minimum_size.y = 4
	parent.add_child(gap)
	return g


func _setting_name(name: String) -> Label:
	var l := _label(name.to_upper(), 13, UiStyle.SILVER, "caps")
	l.custom_minimum_size.x = 150
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


func _choice(grid: GridContainer, name: String, opts: Array, idx: int, cb: Callable) -> void:
	grid.add_child(_setting_name(name))
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 3)
	grid.add_child(hb)
	var buttons: Array = []
	for i in opts.size():
		var b := Button.new()
		b.text = str(opts[i]).to_upper()
		b.toggle_mode = true
		b.button_pressed = i == idx
		b.focus_mode = Control.FOCUS_ALL
		UiStyle.style_button(b, "tab", 13)
		b.custom_minimum_size = Vector2(76, 42)
		buttons.append(b)
		hb.add_child(b)
		var k := i
		b.pressed.connect(func():
			for o in buttons:
				o.button_pressed = o == b
			if game.has_method("ui_click"):
				game.ui_click()
			Settings.haptic(8, 0.2)
			cb.call(k))


func _slider(grid: GridContainer, name: String, lo: float, hi: float, val: float, cb: Callable) -> void:
	grid.add_child(_setting_name(name))
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = 0.05
	s.value = val
	s.custom_minimum_size = Vector2(236, 42)
	s.value_changed.connect(cb)
	grid.add_child(s)


func _toggle(grid: GridContainer, name: String, val: bool, cb: Callable) -> void:
	grid.add_child(_setting_name(name))
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 3)
	grid.add_child(hb)
	var on := Button.new()
	var off := Button.new()
	for pair in [[on, "ON", val], [off, "OFF", not val]]:
		var b: Button = pair[0]
		b.text = pair[1]
		b.toggle_mode = true
		b.button_pressed = pair[2]
		b.focus_mode = Control.FOCUS_ALL
		UiStyle.style_button(b, "tab", 13)
		b.custom_minimum_size = Vector2(76, 42)
		hb.add_child(b)
	on.pressed.connect(func(): on.button_pressed = true; off.button_pressed = false; Settings.haptic(8, 0.2); cb.call(true))
	off.pressed.connect(func(): off.button_pressed = true; on.button_pressed = false; cb.call(false))


# ---------------------------------------------------------------- garage
## The showroom: the car on a turntable in a black studio fills the right;
## the left column is the car (name, specs against the one you drive) and
## one tab of things to buy for it; switcher and main action under the car.
func _build_garage() -> void:
	var c: Control = screens["garage"]
	_garage = GarageView.new()
	_garage.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_garage.mouse_filter = MOUSE_FILTER_PASS
	c.add_child(_garage)
	_shade(c, true, 0.82)
	_garage_sel = maxi(0, CarCatalog.ORDER.find(game.car_id))
	var m := _margin(c, 40, 20, 40, 18)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 10)
	root.mouse_filter = MOUSE_FILTER_IGNORE
	m.add_child(root)
	var head := _header(root, "Garage")
	_garage_count = _label("", 14, UiStyle.DIM, "caps")
	_garage_count.size_flags_vertical = SIZE_SHRINK_CENTER
	head.add_child(_garage_count)
	head.add_child(_cash_plate(20))
	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 16)
	body.mouse_filter = MOUSE_FILTER_IGNORE
	root.add_child(body)
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", UiStyle.panel_style(0.82))
	card.custom_minimum_size.x = 440
	card.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_child(card)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	card.add_child(scroll)
	_garage_box = VBoxContainer.new()
	_garage_box.size_flags_horizontal = SIZE_EXPAND_FILL
	_garage_box.add_theme_constant_override("separation", 8)
	scroll.add_child(_garage_box)
	var right := VBoxContainer.new()
	right.size_flags_horizontal = SIZE_EXPAND_FILL
	right.mouse_filter = MOUSE_FILTER_IGNORE
	body.add_child(right)
	var gap := Control.new()
	gap.size_flags_vertical = SIZE_EXPAND_FILL
	gap.mouse_filter = MOUSE_FILTER_IGNORE
	right.add_child(gap)
	_garage.focus = gap  # (the car is framed into this space)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 10)
	right.add_child(bar)
	var prev := _btn("‹", func(): _garage_pick(-1), false, 26)
	prev.name = "Prev"
	prev.custom_minimum_size = Vector2(56, 54)
	bar.add_child(prev)
	_garage_dots = Dots.new()
	_garage_dots.custom_minimum_size = Vector2(170, 54)
	bar.add_child(_garage_dots)
	var nxt := _btn("›", func(): _garage_pick(1), false, 26)
	nxt.name = "Next"
	nxt.custom_minimum_size = Vector2(56, 54)
	bar.add_child(nxt)
	var bsp := Control.new()
	bsp.size_flags_horizontal = SIZE_EXPAND_FILL
	bsp.mouse_filter = MOUSE_FILTER_IGNORE
	bar.add_child(bsp)
	_garage_cta = HBoxContainer.new()
	_garage_cta.add_theme_constant_override("separation", 10)
	_garage_cta.alignment = BoxContainer.ALIGNMENT_END
	bar.add_child(_garage_cta)
	_garage_refresh()
	_garage.set_shot(_garage_tab)
	_intro([head, card, bar] as Array[Control])


var _garage_count: Label


## A purchase went through: a cold two-note chime and a firm tap.
func _confirm() -> void:
	Settings.haptic(45, 0.8)
	if game.audio:
		game.audio.ui_confirm()


func _garage_pick(d: int) -> void:
	_garage_sel = posmod(_garage_sel + d, CarCatalog.ORDER.size())
	Settings.haptic(10, 0.3)
	if game.audio and game.audio.has_method("ui_whoosh"):
		game.audio.ui_whoosh()
	_garage_dir = signi(d)
	_garage_refresh()
	_garage_dir = 0


## A new car: the showroom's lights slam up (GarageView.celebrate) and a
## stamp lands over it.
func _unlocked(car_name: String) -> void:
	if _garage:
		_garage.celebrate()
	if game.audio:
		game.audio.event_chime(2000)
		if game.audio.has_method("ui_stamp"):
			game.audio.ui_stamp()
	Settings.haptic(80, 1.0)
	var c: Control = screens["garage"]
	var st := UnlockStamp.new()
	st.car_name = car_name.to_upper()
	st.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	st.mouse_filter = MOUSE_FILTER_IGNORE
	st.focus = _garage.focus if _garage else null
	c.add_child(st)


## "UNLOCKED" slams in over the car (big, then settles), the name under it
## on a red slash; gone after ~2.4 s.
class UnlockStamp:
	extends Control
	var car_name := ""
	var focus: Control
	var t := 0.0
	func _process(dt: float) -> void:
		t += dt
		queue_redraw()
		if t > 2.6:
			queue_free()
	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		if focus and is_instance_valid(focus):
			r = Rect2(focus.get_global_rect().position - get_global_rect().position, focus.size)
		var c := r.get_center() + Vector2(0, -r.size.y * 0.18)
		var a := clampf(t / 0.12, 0.0, 1.0) * clampf((2.6 - t) / 0.4, 0.0, 1.0)
		var k := 1.0 + 1.4 * exp(-t * 14.0)   # lands from big
		draw_set_transform(c, -0.06, Vector2(k, k))
		var big := "UNLOCKED"
		var fs := 64
		var w := UiStyle.text_width(big, fs, "display")
		UiStyle.slant(self, Rect2(-w * 0.5 - 30, -50, w + 60, 70), Color(UiStyle.BLACK, 0.72 * a), 0.3)
		UiStyle.text(self, Vector2(-w * 0.5, 8), big, fs, Color(UiStyle.WHITE, a), "display")
		var nw := UiStyle.text_width(car_name, 20, "caps")
		UiStyle.slant(self, Rect2(-nw * 0.5 - 18, 22, nw + 36, 30), Color(UiStyle.RED, a), 0.4)
		UiStyle.text(self, Vector2(-nw * 0.5, 44), car_name, 20, Color(UiStyle.WHITE, a), "caps")
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _caps(text: String, col := UiStyle.DIM) -> Label:
	return _label(text.to_upper(), 12, col, "caps")


func _garage_refresh() -> void:
	for ch in _garage_box.get_children():
		ch.queue_free()
	for ch in _garage_cta.get_children():
		ch.queue_free()
	var id: String = CarCatalog.ORDER[_garage_sel]
	var info: Dictionary = CarCatalog.CARS[id]
	var owned := SaveData.owns(id)
	var spec := SaveData.car_spec(id)
	if _garage:
		_garage.show_car(spec, id, _garage_dir)
		_garage.set_locked(not owned)
	_garage_dots.count = CarCatalog.ORDER.size()
	_garage_dots.index = _garage_sel
	_garage_dots.owned = CarCatalog.ORDER.map(func(k): return SaveData.owns(k))
	_garage_dots.queue_redraw()
	if _garage_count:
		_garage_count.text = "%02d / %02d" % [_garage_sel + 1, CarCatalog.ORDER.size()]
	# --- the main action, under the car
	if not owned:
		var price := int(info["price"])
		var short := SaveData.cash() < price
		if short:
			_garage_cta.add_child(_label("$%s TO GO" % UiStyle.thousands(price - SaveData.cash()), 13, UiStyle.DIM, "caps"))
		var buy := _btn("Buy  $" + UiStyle.thousands(price), func():
			if SaveData.spend(price):
				SaveData.data["owned"].append(id)
				SaveData.data["car"] = id
				SaveData.save()
				game.select_car(id)
				_confirm()
				_garage_refresh()
				_unlocked(str(info["name"]))
			else:
				toast("Not enough cash yet – keep running."), true, 22)
		buy.name = "Buy"
		buy.custom_minimum_size = Vector2(280, 56)
		buy.disabled = short
		_garage_cta.add_child(buy)
	elif game.car_id != id:
		var drive := _btn("Drive this", func():
			SaveData.data["car"] = id
			SaveData.save()
			game.select_car(id)
			toast("%s selected." % info["name"])
			_garage_refresh(), true, 22)
		drive.name = "Drive"
		drive.custom_minimum_size = Vector2(280, 56)
		_garage_cta.add_child(drive)
	else:
		_garage_cta.add_child(Tag.make("✓  YOUR CAR", UiStyle.SILVER))
	# --- identity
	var drive_s: String = {"fwd": "FWD", "rwd": "RWD", "awd": "AWD"}[spec["drive"]]
	var idrow := HBoxContainer.new()
	idrow.add_theme_constant_override("separation", 10)
	_garage_box.add_child(idrow)
	idrow.add_child(_caps("%s  /  %s  /  %d KM/H" % [info["class"], drive_s, int(spec["top_speed"] * 3.6)], UiStyle.RED_HOT))
	if not owned:
		idrow.add_child(Tag.make("LOCKED", Color(UiStyle.STEEL, 1.0)))
	_garage_box.add_child(_label(str(info["name"]).to_upper(), 38, UiStyle.WHITE, "display"))
	var blurb := _label(info["blurb"], 14, UiStyle.DIM, "semibold")
	blurb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	blurb.custom_minimum_size.x = 390
	_garage_box.add_child(blurb)
	if info.has("perk"):
		var parts := str(info["perk"]).split("·", true, 1)
		var pp := PanelContainer.new()
		pp.add_theme_stylebox_override("panel", UiStyle.row_style(Color(UiStyle.RED, 0.1), UiStyle.RED))
		var pl := _label(parts[0].strip_edges().to_upper() + ("  –  " + parts[1].strip_edges() if parts.size() > 1 else ""), 12, UiStyle.SILVER, "caps")
		pl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		pl.custom_minimum_size.x = 360
		pp.add_child(pl)
		_garage_box.add_child(pp)
	# --- specs, against the car you drive now
	var st := CarCatalog.stats(spec)
	var ref: Dictionary = {}
	if game.car_id != id:
		ref = CarCatalog.stats(SaveData.car_spec(game.car_id))
	var specs := VBoxContainer.new()
	specs.add_theme_constant_override("separation", 0)
	_garage_box.add_child(specs)
	for pair in [["Top speed", "speed"], ["Acceleration", "accel"], ["Handling", "handling"], ["Toughness", "durability"]]:
		specs.add_child(StatBar.make(pair[0], float(st[pair[1]]), float(ref.get(pair[1], -1.0))))
	if not ref.is_empty():
		specs.add_child(_label("  ▮ RED TICK = %s (YOUR CAR)" % str(CarCatalog.CARS[game.car_id]["name"]).to_upper(), 10, UiStyle.DIM, "caps"))
	# --- tabs
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 3)
	_garage_box.add_child(tabs)
	for pair in [["performance", "Performance"], ["workshop", "Workshop"], ["style", "Style"], ["start", "Start"]]:
		var key: String = pair[0]
		var tb := Button.new()
		tb.text = str(pair[1]).to_upper()
		tb.name = "Tab" + pair[1]
		tb.toggle_mode = true
		tb.button_pressed = _garage_tab == key
		tb.focus_mode = Control.FOCUS_ALL
		UiStyle.style_button(tb, "tab", 12)
		tb.custom_minimum_size = Vector2(96, 40)
		tb.pressed.connect(func():
			if game.has_method("ui_click"):
				game.ui_click()
			_garage_tab = key
			_garage_refresh()
			if _garage:
				_garage.set_shot(key))
		tabs.add_child(tb)
	match _garage_tab:
		"workshop":
			_garage_workshop(id, owned)
		"style":
			_garage_style(id, spec)
		"start":
			_garage_start()
		_:
			_garage_performance(id, spec, owned)


func _buy_row(accent := false) -> HBoxContainer:
	var row := PanelContainer.new()
	row.add_theme_stylebox_override("panel", UiStyle.row_style(Color(1, 1, 1, 0.045), UiStyle.RED if accent else Color(1, 1, 1, 0.08)))
	_garage_box.add_child(row)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	row.add_child(h)
	return h


## Upgrades: each row is the stat it improves, the bar shows the next level
## as a ghost, and one button buys it.
func _garage_performance(id: String, spec: Dictionary, owned: bool) -> void:
	var ups := SaveData.upgrades(id)
	var caps := CarCatalog.upgrade_caps(id)
	var now := CarCatalog.stats(spec)
	var rows := {"engine": ["Engine", "accel", "Acceleration & top speed"], "grip": ["Tyres", "handling", "Grip & cornering"],
		"armour": ["Armour", "durability", "Takes more hits"], "nitro": ["Nitro", "nitro", "Bigger, longer boost"]}
	if not owned:
		_garage_box.add_child(_caps("Buy this car to upgrade it"))
	for k in CarCatalog.UPGRADE_KEYS:
		var r: Array = rows[k]
		var cap: int = caps[k]
		var lvl := mini(int(ups.get(k, 0)), cap)
		var maxed := lvl >= cap
		var price := 0 if maxed else CarCatalog.upgrade_price(id, k, lvl)
		var nxt_ups := ups.duplicate()
		nxt_ups[k] = lvl + 1
		var nxt_spec := CarCatalog.spec(id, nxt_ups)
		var cur_v := _stat_of(spec, now, r[1])
		var nxt_v := _stat_of(nxt_spec, CarCatalog.stats(nxt_spec), r[1]) if not maxed else cur_v
		var h := _buy_row(lvl > 0)
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 3)
		col.size_flags_horizontal = SIZE_EXPAND_FILL
		h.add_child(col)
		var top := HBoxContainer.new()
		top.add_theme_constant_override("separation", 10)
		col.add_child(top)
		top.add_child(_label(str(r[0]).to_upper(), 16, UiStyle.WHITE, "display"))
		top.add_child(Pips.make(lvl, cap))
		col.add_child(UpgradeBar.make(cur_v, nxt_v))
		col.add_child(_label(r[2], 12, UiStyle.DIM, "semibold"))
		var key: String = k
		var b := _btn("Max" if maxed else "$" + UiStyle.thousands(price), func():
			if SaveData.spend(price):
				var cs := SaveData.car_state(id)
				cs["upgrades"][key] = lvl + 1
				SaveData.save()
				if game.car_id == id:
					game.select_car(id)
				toast("%s level %d" % [rows[key][0], lvl + 1])
				_confirm()
				_garage_refresh()
			else:
				toast("Not enough cash."), not maxed and owned and SaveData.cash() >= price, 14)
		b.name = "Up" + r[0]
		b.custom_minimum_size = Vector2(100, 44)
		b.size_flags_vertical = SIZE_SHRINK_CENTER
		b.disabled = maxed or not owned or SaveData.cash() < price
		h.add_child(b)


## Workshop: Arena-style battle conversion. Each mod is bought tier by tier
## and shows on the car straight away; the rear dropper takes caltrops OR
## mines (both can be owned, one is fitted).
func _garage_workshop(id: String, owned: bool) -> void:
	var mods := SaveData.mods(id)
	var intro := _label("Battle conversion. Everything bolts on, shows on the car, and can be knocked off again.", 13, UiStyle.DIM, "semibold")
	intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	intro.custom_minimum_size.x = 380
	_garage_box.add_child(intro)
	if not owned:
		_garage_box.add_child(_caps("Buy this car to convert it"))
	for k in CarCatalog.MOD_KEYS:
		var m: Dictionary = CarCatalog.MODS[k]
		var tiers: Array = m["tiers"]
		var lvl := mini(int(mods.get(k, 0)), tiers.size())
		var maxed := lvl >= tiers.size()
		var price := 0 if maxed else CarCatalog.mod_price(id, k, lvl)
		var is_rear: bool = bool(m.get("rear", false))
		var fitted: bool = str(mods.get("rear", "")) == k
		var h := _buy_row(lvl > 0 and (not is_rear or fitted))
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 2)
		col.size_flags_horizontal = SIZE_EXPAND_FILL
		h.add_child(col)
		var top := HBoxContainer.new()
		top.add_theme_constant_override("separation", 10)
		col.add_child(top)
		top.add_child(_label(str(m["name"]).to_upper(), 16, UiStyle.WHITE, "display"))
		top.add_child(Pips.make(lvl, tiers.size()))
		var now_t := (str(tiers[lvl - 1]) + "  ✓") if lvl > 0 else "Not fitted"
		col.add_child(_label((now_t if maxed else (now_t + "   ›  " + str(tiers[lvl]))).to_upper(), 11, UiStyle.RED_HOT if lvl > 0 else UiStyle.DIM, "caps"))
		var dl := _label(str(m["desc"][mini(lvl, tiers.size() - 1)]), 12, UiStyle.DIM, "semibold")
		dl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		dl.custom_minimum_size.x = 230
		col.add_child(dl)
		var btns := VBoxContainer.new()
		btns.add_theme_constant_override("separation", 4)
		btns.size_flags_vertical = SIZE_SHRINK_CENTER
		h.add_child(btns)
		var key: String = k
		var b := _btn("Max" if maxed else ("$" + UiStyle.thousands(price)), func():
			if SaveData.spend(price):
				var mm := SaveData.mods(id)
				mm[key] = lvl + 1
				if CarCatalog.MODS[key].get("rear", false) and str(mm.get("rear", "")) == "":
					mm["rear"] = key
				SaveData.save()
				if game.car_id == id:
					game.select_car(id)
				toast("%s fitted: %s" % [CarCatalog.MODS[key]["name"], CarCatalog.MODS[key]["tiers"][lvl]])
				_confirm()
				_garage_refresh()
			else:
				toast("Not enough cash."), not maxed and owned and SaveData.cash() >= price, 14)
		b.name = "Mod_" + k
		b.custom_minimum_size = Vector2(100, 42)
		b.disabled = maxed or not owned or SaveData.cash() < price
		btns.add_child(b)
		if is_rear and lvl > 0 and not fitted:
			var fb := _btn("Fit", func():
				SaveData.mods(id)["rear"] = key
				SaveData.save()
				if game.car_id == id:
					game.select_car(id)
				toast("%s fitted." % CarCatalog.MODS[key]["name"])
				_garage_refresh(), false, 12)
			fb.custom_minimum_size = Vector2(100, 34)
			btns.add_child(fb)


func _stat_of(spec: Dictionary, st: Dictionary, key: String) -> float:
	if key == "nitro":
		return clampf((float(spec.get("nitro", 0.0)) * float(spec.get("nitro_time", 4.0))) / 8.0, 0.0, 1.0)
	return float(st[key])


func _garage_style(id: String, spec: Dictionary) -> void:
	var owned := SaveData.owns(id)
	_garage_box.add_child(_section("Paint"))
	var paints := HFlowContainer.new()
	paints.add_theme_constant_override("h_separation", 6)
	paints.add_theme_constant_override("v_separation", 6)
	_garage_box.add_child(paints)
	var cs := SaveData.car_state(id)
	for pi in CarCatalog.PAINTS.size():
		var p: Array = CarCatalog.PAINTS[pi]
		var cur := int(cs.get("paint", -1)) == pi
		var have: bool = pi in SaveData.data["paints"] or int(p[2]) == 0
		var sw := Swatch.new()
		sw.col = p[1]
		sw.selected = cur
		sw.locked = not have
		sw.custom_minimum_size = Vector2(46, 44)
		sw.tooltip_text = "%s%s" % [p[0], "" if have else "  $" + str(p[2])]
		var idx := pi
		sw.pressed.connect(func():
			if not owned:
				toast("Buy this car first.")
				return
			var price: int = CarCatalog.PAINTS[idx][2]
			var ok: bool = idx in SaveData.data["paints"] or price == 0
			if not ok:
				if not SaveData.spend(price):
					toast("%s costs $%s." % [CarCatalog.PAINTS[idx][0], UiStyle.thousands(price)])
					return
				SaveData.data["paints"].append(idx)
			SaveData.car_state(id)["paint"] = idx
			SaveData.save()
			if game.car_id == id:
				game.select_car(id)
			toast(CarCatalog.PAINTS[idx][0])
			Settings.haptic(15, 0.4)
			_garage_refresh())
		paints.add_child(sw)
	_garage_box.add_child(_section("Wheels"))
	var wheels := HFlowContainer.new()
	wheels.add_theme_constant_override("h_separation", 4)
	wheels.add_theme_constant_override("v_separation", 4)
	_garage_box.add_child(wheels)
	for w in CarCatalog.WHEELS:
		var wid: String = w[0]
		var price: int = w[2]
		var have: bool = wid in SaveData.data["wheels"] or price == 0
		var cur: bool = spec["wheel"] == wid
		var b := Button.new()
		b.text = (str(w[1]) + ("" if have else "  $%d" % price)).to_upper()
		b.toggle_mode = true
		b.button_pressed = cur
		b.focus_mode = Control.FOCUS_ALL
		UiStyle.style_button(b, "tab", 12)
		b.custom_minimum_size = Vector2(84, 40)
		b.pressed.connect(func():
			if not owned:
				toast("Buy this car first.")
				_garage_refresh()
				return
			if not (wid in SaveData.data["wheels"] or price == 0):
				if not SaveData.spend(price):
					toast("Not enough cash.")
					_garage_refresh()
					return
				SaveData.data["wheels"].append(wid)
			SaveData.car_state(id)["wheel"] = wid
			SaveData.save()
			if game.car_id == id:
				game.select_car(id)
			Settings.haptic(15, 0.4)
			_garage_refresh())
		wheels.add_child(b)


func _garage_start() -> void:
	_garage_box.add_child(_caps("Where the next chase starts"))
	for sid in Progression.STARTS:
		var sp: Dictionary = Progression.STARTS[sid]
		var have: bool = sid in SaveData.data["starts"]
		var cur: bool = SaveData.data["start"] == sid
		var key: String = sid
		var b := MapRow.make(str(sp["name"]), _district_blurb(sid), "" if have else "$" + UiStyle.thousands(int(sp["price"])), cur, not have)
		b.custom_minimum_size = Vector2(390, 58)
		b.pressed.connect(func():
			if not (key in SaveData.data["starts"]):
				if not SaveData.spend(int(Progression.STARTS[key]["price"])):
					toast("Not enough cash.")
					return
				SaveData.data["starts"].append(key)
			SaveData.data["start"] = key
			SaveData.save()
			toast("Next chase starts in %s." % Progression.STARTS[key]["name"])
			_garage_refresh())
		_garage_box.add_child(b)


## Car switcher: a slanted segment per car; silver = owned, the current one long and red.
class Dots:
	extends Control
	var count := 10
	var index := 0
	var owned: Array = []
	func _draw() -> void:
		var gap := size.x / maxf(count, 1)
		for i in count:
			var c := Vector2(gap * (i + 0.5), size.y * 0.5)
			var mine: bool = i < owned.size() and owned[i]
			if i == index:
				UiStyle.slant(self, Rect2(c.x - 9, c.y - 4, 18, 8), UiStyle.RED, 0.5)
			else:
				UiStyle.slant(self, Rect2(c.x - 4, c.y - 3, 8, 6), Color(UiStyle.SILVER, 0.7) if mine else Color(1, 1, 1, 0.18), 0.5)


class Pips:
	extends Control
	var lvl := 0
	var cap := 3
	static func make(l: int, c: int) -> Pips:
		var p := Pips.new()
		p.lvl = l
		p.cap = c
		p.custom_minimum_size = Vector2(c * 14 + 4, 20)
		return p
	func _draw() -> void:
		for i in cap:
			UiStyle.slant(self, Rect2(i * 14, 7, 11, 7), UiStyle.RED if i < lvl else Color(1, 1, 1, 0.16), 0.5)


class UpgradeBar:
	extends Control
	var cur := 0.0
	var nxt := 0.0
	var shown := 0.0
	static func make(c: float, n: float) -> UpgradeBar:
		var b := UpgradeBar.new()
		b.cur = c
		b.nxt = n
		b.custom_minimum_size = Vector2(220, 10)
		return b
	func _process(dt: float) -> void:
		shown = lerpf(shown, cur, 1.0 - exp(-8.0 * dt))
		queue_redraw()
	func _draw() -> void:
		var w := size.x
		draw_rect(Rect2(0, 3, w, 4), Color(1, 1, 1, 0.1))
		if nxt > cur + 0.001:
			draw_rect(Rect2(0, 3, w * nxt, 4), Color(UiStyle.RED, 0.4 + 0.25 * sin(Time.get_ticks_msec() * 0.005)))
		draw_rect(Rect2(0, 3, maxf(w * shown, 4.0), 4), UiStyle.SILVER)


class Swatch:
	extends Button
	var col := Color.WHITE
	var selected := false
	var locked := false
	func _ready() -> void:
		flat = true
		focus_mode = Control.FOCUS_ALL
	func _draw() -> void:
		var r := Rect2(Vector2(3, 5), size - Vector2(6, 10))
		if selected:
			UiStyle.slant_outline(self, r.grow(3.0), UiStyle.WHITE, 2.0, 0.25)
		# Paint chip: the colour with a soft sheen along the top.
		UiStyle.slant(self, r, col, 0.25)
		UiStyle.slant(self, Rect2(r.position, Vector2(r.size.x, r.size.y * 0.35)), Color(1, 1, 1, 0.14), 0.25)
		if has_focus() and not selected:
			UiStyle.slant_outline(self, r.grow(3.0), Color(UiStyle.WHITE, 0.6), 1.5, 0.25)
		if locked:
			UiStyle.slant(self, r, Color(0, 0, 0, 0.5), 0.25)
			Glyph.draw(self, "lock", size * 0.5 + Vector2(0, 1), 12.0, Color(1, 1, 1, 0.85))


## A spec bar: segmented silver to the value, a red tick at the car you drive.
class StatBar:
	extends Control
	var label := ""
	var value := 0.0
	var ref := -1.0
	var shown := 0.0
	static func make(l: String, v: float, r := -1.0) -> StatBar:
		var s := StatBar.new()
		s.label = l.to_upper()
		s.value = v
		s.ref = r
		s.custom_minimum_size = Vector2(400, 22)
		return s
	func _process(dt: float) -> void:
		if absf(shown - value) > 0.002:
			shown = lerpf(shown, value, 1.0 - exp(-7.0 * dt))
			queue_redraw()
	func _draw() -> void:
		UiStyle.text(self, Vector2(0, 15), label, 11, UiStyle.DIM, "caps")
		var x0 := 120.0
		var w := size.x - x0 - 70.0
		# The rating out of 100, and how it compares with the car you drive.
		var v := int(round(value * 100.0))
		UiStyle.text(self, Vector2(x0 + w + 8.0, 17), "%d" % v, 15, UiStyle.WHITE, "display")
		if ref >= 0.0:
			var dv := v - int(round(ref * 100.0))
			if dv != 0:
				UiStyle.text(self, Vector2(x0 + w + 38.0, 16), ("+%d" if dv > 0 else "-%d") % absi(dv), 11,
					UiStyle.WHITE if dv > 0 else UiStyle.RED_HOT, "caps")
		var n := 20
		var sw := w / n
		for i in n:
			var f := clampf(shown * n - i, 0.0, 1.0)
			var r := Rect2(x0 + i * sw, 7, sw - 2.0, 8)
			UiStyle.slant(self, r, Color(1, 1, 1, 0.08), 0.4)
			if f > 0.0:
				UiStyle.slant(self, Rect2(r.position, Vector2(r.size.x * f, r.size.y)), UiStyle.SILVER, 0.4)
		if ref >= 0.0:
			var rx := x0 + w * ref
			draw_rect(Rect2(rx - 1.0, 3, 3, 16), UiStyle.RED)
