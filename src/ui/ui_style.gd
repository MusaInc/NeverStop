class_name UiStyle
extends RefCounted
## NEVER STOP design system (2026-12 identity, built round the NS logo in
## assets/brand): deep black and graphite, brushed silver / titanium, one
## electric red. Motorsport type (Saira, SIL OFL: wide italic for display
## and numbers, condensed for labels), forward-leaning slanted shapes and
## thin red rules taken from the logo's lock-up. Police blue is kept for
## police information only.
##
## Everything UI goes through here: colour tokens, fonts, the theme, button
## and panel styles, draw helpers (slants, rules, tracked caps), motion.

# --- colour tokens -----------------------------------------------------------
const BLACK := Color("#050607")
const GRAPHITE := Color("#0D0F12")
const GRAPHITE_HI := Color("#171A1E")
const STEEL := Color("#2A2E34")
const TITANIUM := Color("#8E959E")
const SILVER := Color("#D5D9DE")
const WHITE := Color("#F3F4F6")
const RED := Color("#E5121C")        # electric red: the one accent
const RED_HOT := Color("#FF333B")    # glows, pressed, warnings at full strength
const RED_DEEP := Color("#6E0A0F")
const BLUE := Color("#2F7BFF")       # police (information, never decoration)
const GREEN := Color("#3BE07F")      # repair stations
const NOS := Color("#A8E6FF")        # nitrous: icy white-blue (paler than police blue)
const WARN := Color("#FFB23D")       # caution (overheating, low tyres)
const DIM := Color(0.86, 0.88, 0.91, 0.56)
const FAINT := Color(0.86, 0.88, 0.91, 0.22)
const INK := BLACK
const PANEL := Color(0.05, 0.056, 0.066, 0.86)
## Legacy names (older code): AMBER was the call-to-action colour.
const AMBER := RED
const GOLD := SILVER
const TEAL := BLUE
const WEB := WHITE
const EMBER := RED

## The house slant: shapes lean forward by this much (x per y).
const SLANT := 0.26
## Spacing scale (px at the 1280-wide reference canvas).
const S1 := 4
const S2 := 8
const S3 := 12
const S4 := 18
const S5 := 28
const S6 := 44

# --- typography --------------------------------------------------------------
const _WGHT := 0x77676874   # 'wght'
const _WDTH := 0x77647468   # 'wdth'
static var _fonts := {}


## Fonts by role:
##   display   wide italic, heavy – titles, big numbers (the logo's stance)
##   black     = display (legacy name)
##   bold      condensed bold – UI text, buttons
##   semibold  condensed semibold – body, secondary
##   medium    condensed medium – small print
##   caps      condensed bold, tracked out – labels in capitals
##   wide      italic, semibold, extra wide – the logo's "NEVER STOP" line
static func font(weight := "bold") -> Font:
	if _fonts.has(weight):
		return _fonts[weight]
	var f: Font = null
	match weight:
		"display", "black":
			f = _vf("res://assets/fonts/saira/Saira-Italic-VF.ttf", 800, 112, 0)
		"wide":
			f = _vf("res://assets/fonts/saira/Saira-Italic-VF.ttf", 600, 125, 3)
		"bold":
			f = _file("res://assets/fonts/saira/SairaCondensed-Bold.ttf")
		"semibold":
			f = _file("res://assets/fonts/saira/SairaCondensed-SemiBold.ttf")
		"medium":
			f = _file("res://assets/fonts/saira/SairaCondensed-Medium.ttf")
		"caps":
			var base := _file("res://assets/fonts/saira/SairaCondensed-Bold.ttf")
			if base:
				var fv := FontVariation.new()
				fv.base_font = base
				fv.spacing_glyph = 2
				f = fv
		"heavy":
			f = _file("res://assets/fonts/saira/SairaCondensed-ExtraBold.ttf")
	if f == null:
		f = ThemeDB.fallback_font
	_fonts[weight] = f
	return f


static func _file(path: String) -> Font:
	return load(path) if ResourceLoader.exists(path) else null


static func _vf(path: String, wght: int, wdth: int, spacing: int) -> Font:
	var base := _file(path)
	if base == null:
		return null
	var fv := FontVariation.new()
	fv.base_font = base
	fv.variation_opentype = {_WGHT: wght, _WDTH: wdth}
	fv.spacing_glyph = spacing
	return fv


# --- brand assets --------------------------------------------------------------
static var _tex := {}


## "logo" (NS + NEVER STOP), "mark" (NS), "wordmark" (NEVER STOP + rules).
static func brand(name: String) -> Texture2D:
	if not _tex.has(name):
		var p := "res://assets/brand/ns_%s.png" % name
		_tex[name] = load(p) if ResourceLoader.exists(p) else null
	return _tex[name]


# --- theme -------------------------------------------------------------------
## The one Theme every menu uses (Button = secondary style; primary / ghost /
## tab are overrides via style_button()).
static func make_theme() -> Theme:
	var t := Theme.new()
	t.default_font = font("bold")
	t.default_font_size = 20
	var st := button_styles("secondary")
	for k in st:
		t.set_stylebox(k, "Button", st[k])
	t.set_color("font_color", "Button", SILVER)
	t.set_color("font_hover_color", "Button", WHITE)
	t.set_color("font_pressed_color", "Button", WHITE)
	t.set_color("font_hover_pressed_color", "Button", WHITE)
	t.set_color("font_disabled_color", "Button", Color(1, 1, 1, 0.28))
	t.set_color("font_focus_color", "Button", WHITE)
	t.set_color("font_color", "Label", WHITE)
	t.set_color("font_shadow_color", "Label", Color(0, 0, 0, 0.45))
	t.set_constant("shadow_offset_y", "Label", 1)
	t.set_constant("shadow_offset_x", "Label", 0)
	t.set_stylebox("panel", "PanelContainer", panel_style())
	var grab := StyleBoxFlat.new()
	grab.bg_color = WHITE
	grab.skew = Vector2(SLANT, 0)
	grab.content_margin_left = 7
	grab.content_margin_right = 7
	var track := StyleBoxFlat.new()
	track.bg_color = Color(1, 1, 1, 0.12)
	track.content_margin_top = 2
	track.content_margin_bottom = 2
	var fill := StyleBoxFlat.new()
	fill.bg_color = RED
	fill.content_margin_top = 2
	fill.content_margin_bottom = 2
	t.set_stylebox("slider", "HSlider", track)
	t.set_stylebox("grabber_area", "HSlider", fill)
	t.set_stylebox("grabber_area_highlight", "HSlider", fill)
	var gi := _grabber_icon()
	t.set_icon("grabber", "HSlider", gi)
	t.set_icon("grabber_highlight", "HSlider", gi)
	var sbar := StyleBoxFlat.new()
	sbar.bg_color = Color(1, 1, 1, 0.22)
	t.set_stylebox("grabber", "VScrollBar", sbar)
	t.set_stylebox("grabber_highlight", "VScrollBar", sbar)
	t.set_stylebox("grabber_pressed", "VScrollBar", sbar)
	t.set_stylebox("scroll", "VScrollBar", StyleBoxEmpty.new())
	t.set_constant("separation", "VScrollBar", 4)
	t.set_color("font_color", "TooltipLabel", WHITE)
	var tip := StyleBoxFlat.new()
	tip.bg_color = Color(GRAPHITE, 0.96)
	tip.border_color = RED
	tip.border_width_left = 2
	tip.content_margin_left = 10
	tip.content_margin_right = 10
	tip.content_margin_top = 6
	tip.content_margin_bottom = 6
	t.set_stylebox("panel", "TooltipPanel", tip)
	return t


static func _grabber_icon() -> Texture2D:
	# A slanted silver tab (the slider handle).
	var img := Image.create(16, 26, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for y in 26:
		var off := int(round((25 - y) * 0.26))
		for x in range(off + 2, off + 10):
			if x < 16:
				img.set_pixel(x, y, WHITE)
	return ImageTexture.create_from_image(img)


## Button looks: "primary" (red, the one thing to do on a screen),
## "secondary" (graphite with a red edge on focus), "ghost" (text only, a
## red underline when hovered/focused), "tab" (segmented choice; pressed =
## selected). Returns {state: StyleBox}.
static func button_styles(kind: String) -> Dictionary:
	var base := StyleBoxFlat.new()
	base.skew = Vector2(SLANT * 0.6, 0)
	base.anti_aliasing = true
	base.content_margin_left = 26
	base.content_margin_right = 26
	base.content_margin_top = 10
	base.content_margin_bottom = 10
	var out := {}
	match kind:
		"primary":
			base.bg_color = RED
			base.border_color = Color(1, 0.55, 0.55, 0.55)
			base.border_width_top = 1
			base.shadow_color = Color(RED, 0.32)
			base.shadow_size = 10
			var hov := base.duplicate()
			hov.bg_color = RED_HOT
			var prs := base.duplicate()
			prs.bg_color = RED.darkened(0.25)
			prs.shadow_size = 4
			var foc := base.duplicate()
			foc.draw_center = false
			foc.shadow_size = 0
			foc.border_color = WHITE
			foc.set_border_width_all(2)
			var dis := base.duplicate()
			dis.bg_color = Color(RED_DEEP, 0.55)
			dis.shadow_size = 0
			dis.border_width_top = 0
			out = {"normal": base, "hover": hov, "pressed": prs, "hover_pressed": prs, "focus": foc, "disabled": dis}
		"ghost":
			base.bg_color = Color(0, 0, 0, 0)
			base.content_margin_left = 10
			base.content_margin_right = 10
			var hov := base.duplicate()
			hov.border_color = RED
			hov.border_width_bottom = 2
			var foc := hov.duplicate()
			foc.border_color = WHITE
			out = {"normal": base, "hover": hov, "pressed": hov, "hover_pressed": hov, "focus": foc, "disabled": base}
		"tab":
			base.bg_color = Color(1, 1, 1, 0.05)
			base.content_margin_left = 16
			base.content_margin_right = 16
			base.content_margin_top = 7
			base.content_margin_bottom = 7
			var hov := base.duplicate()
			hov.bg_color = Color(1, 1, 1, 0.1)
			var on := base.duplicate()
			on.bg_color = Color(WHITE, 0.94)
			on.border_color = RED
			on.border_width_bottom = 3
			var foc := base.duplicate()
			foc.draw_center = false
			foc.border_color = Color(WHITE, 0.9)
			foc.set_border_width_all(2)
			out = {"normal": base, "hover": hov, "pressed": on, "hover_pressed": on, "focus": foc, "disabled": base}
		_:  # secondary
			base.bg_color = Color(GRAPHITE_HI, 0.88)
			base.border_color = Color(1, 1, 1, 0.07)
			base.border_width_top = 1
			var hov := base.duplicate()
			hov.bg_color = Color(STEEL, 0.95)
			hov.border_color = RED
			hov.border_width_left = 3
			hov.border_width_top = 0
			var prs := hov.duplicate()
			prs.bg_color = Color(RED, 0.85)
			var foc := base.duplicate()
			foc.draw_center = false
			foc.border_color = Color(WHITE, 0.9)
			foc.set_border_width_all(2)
			var dis := base.duplicate()
			dis.bg_color = Color(GRAPHITE, 0.6)
			dis.border_width_top = 0
			out = {"normal": base, "hover": hov, "pressed": prs, "hover_pressed": prs, "focus": foc, "disabled": dis}
	return out


static func style_button(b: Button, kind: String, size := 20) -> void:
	var st := button_styles(kind)
	for k in st:
		b.add_theme_stylebox_override(k, st[k])
	b.add_theme_font_size_override("font_size", size)
	match kind:
		"primary":
			b.add_theme_font_override("font", font("display"))
			for c in ["font_color", "font_hover_color", "font_focus_color", "font_pressed_color", "font_hover_pressed_color"]:
				b.add_theme_color_override(c, WHITE)
			b.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.4))
		"tab":
			b.add_theme_font_override("font", font("caps"))
			b.add_theme_color_override("font_color", DIM)
			b.add_theme_color_override("font_hover_color", WHITE)
			b.add_theme_color_override("font_focus_color", WHITE)
			b.add_theme_color_override("font_pressed_color", BLACK)
			b.add_theme_color_override("font_hover_pressed_color", BLACK)
		"ghost":
			b.add_theme_font_override("font", font("caps"))
			b.add_theme_color_override("font_color", SILVER)
			b.add_theme_color_override("font_hover_color", WHITE)
			b.add_theme_color_override("font_focus_color", WHITE)
		_:
			b.add_theme_font_override("font", font("caps"))


## Graphite panel (lists, cards): flat, a hairline top edge, square corners.
static func panel_style(alpha := 0.86, accent := false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(GRAPHITE, alpha)
	sb.border_color = RED if accent else Color(1, 1, 1, 0.06)
	if accent:
		sb.border_width_left = 3
	else:
		sb.border_width_top = 1
	sb.content_margin_left = 18
	sb.content_margin_right = 18
	sb.content_margin_top = 14
	sb.content_margin_bottom = 14
	return sb


## A slim row / chip background.
static func row_style(col := Color(1, 1, 1, 0.04), accent := Color(0, 0, 0, 0)) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	if accent.a > 0.0:
		sb.border_color = accent
		sb.border_width_left = 3
	sb.content_margin_left = 14
	sb.content_margin_right = 12
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb


## Legacy: rounded frosted card (kept for callers outside the menus).
static func glass(_radius := 18, alpha := 0.62) -> StyleBoxFlat:
	return panel_style(alpha)


# --- draw helpers (immediate-mode HUD / custom controls) -----------------------
## A forward-leaning parallelogram (the house shape).
static func slant(ci: CanvasItem, r: Rect2, col: Color, lean := SLANT) -> void:
	var d := r.size.y * lean
	ci.draw_colored_polygon(PackedVector2Array([
		Vector2(r.position.x + d, r.position.y), Vector2(r.end.x, r.position.y),
		Vector2(r.end.x - d, r.end.y), Vector2(r.position.x, r.end.y)]), col)


static func slant_outline(ci: CanvasItem, r: Rect2, col: Color, w := 1.5, lean := SLANT) -> void:
	var d := r.size.y * lean
	var pts := PackedVector2Array([
		Vector2(r.position.x + d, r.position.y), Vector2(r.end.x, r.position.y),
		Vector2(r.end.x - d, r.end.y), Vector2(r.position.x, r.end.y), Vector2(r.position.x + d, r.position.y)])
	ci.draw_polyline(pts, col, w, true)


## The logo's red rule: solid in the middle, tapering to nothing at the ends.
static func rule(ci: CanvasItem, from: Vector2, width: float, col := RED, h := 2.0) -> void:
	var steps := 10
	for i in steps:
		var k0 := float(i) / steps
		var k1 := float(i + 1) / steps
		var a := minf(smoothstep(0.0, 0.18, k0), smoothstep(1.0, 0.82, k1))
		ci.draw_rect(Rect2(from.x + width * k0, from.y, width * (k1 - k0) + 0.5, h), Color(col, col.a * a))


## Legacy rounded pill → now a flat slanted plate.
static func pill(ci: CanvasItem, rect: Rect2, col := PANEL) -> void:
	slant(ci, rect, col, 0.16)


## Text with a soft shadow for readability over the 3-D scene.
static func text(ci: CanvasItem, pos: Vector2, s: String, size: int, col := WHITE, weight := "bold",
		align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	var f := font(weight)
	ci.draw_string(f, pos + Vector2(0, 2), s, align, width, size, Color(0, 0, 0, 0.5 * col.a))
	ci.draw_string(f, pos, s, align, width, size, col)


## Tracked capitals (labels): "PURSUIT LEVEL".
static func caps(ci: CanvasItem, pos: Vector2, s: String, size: int, col := DIM) -> void:
	text(ci, pos, s.to_upper(), size, col, "caps")


static func text_width(s: String, size: int, weight := "bold") -> float:
	return font(weight).get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


# --- motion --------------------------------------------------------------------
## Entrance: fade in while sliding from `from` px – staggered by `delay`.
## Waits a frame for container layout, then tweens from the offset (a later
## re-layout just puts it where it belongs). Reduce motion: shows at once.
static func enter(n: CanvasItem, delay := 0.0, from := Vector2(-28, 0), dur := 0.38) -> void:
	if n == null or Settings.reduce_motion or DisplayServer.get_name() == "headless":
		return
	n.modulate.a = 0.0
	if not n.is_inside_tree():
		await n.tree_entered
	await n.get_tree().process_frame
	if not is_instance_valid(n):
		return
	var tw := n.create_tween()
	if n is Control and from != Vector2.ZERO:
		var c := n as Control
		var target := c.position
		c.position = target + from
		tw.tween_interval(delay)
		tw.tween_property(c, "modulate:a", 1.0, dur).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		tw.parallel().tween_property(c, "position", target, dur * 1.15).set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
	else:
		tw.tween_interval(delay)
		tw.tween_property(n, "modulate:a", 1.0, dur)


# --- formatting ----------------------------------------------------------------
static func time_str(t: float) -> String:
	var m := int(t) / 60
	var sec := int(t) % 60
	return "%02d:%02d" % [m, sec]


static func thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out
