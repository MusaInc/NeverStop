class_name LoadingScreen
extends CanvasLayer
## Start-up cover: the boot splash image (assets/ui/splash.png – the supplied
## logo artwork – drawn exactly as the OS / Godot splash draws it, so the
## hand-over is seamless). Then the intro: a metallic light sweeps across the
## brushed silver, a red progress rule fills under the wet road while the city
## is built, a tip in tracked capitals; finally a push through the logo into
## the title.
## The city build is a few long blocking steps, so `step()` sets the target and
## waits two frames for it to be drawn before the next one starts.

const TIPS := [
	"Drive through a green beacon to fix every dent and panel.",
	"Police come from ahead. Watch the corners, not your mirror.",
	"Near misses and drifts keep your chain alive.",
	"Roadblocks always leave a gap. Find it.",
	"Rams count when you're the faster car.",
	"Busted means boxed in and stopped. Keep moving.",
	"Caltrops and mines are fitted in the Workshop.",
	"Contracts pay cash on top of your score.",
]

const BG := Color(0, 0, 0)  # the splash art fades to pure black at its edges
var _view: _View
var _art: TextureRect
var _sweep: ShaderMaterial
var _sweep_t := -0.6
var _k := 0.0
var _target := 0.0
var _status := ""
var _tip := ""
var _fade := -1.0


func _init() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS
	var bg := ColorRect.new()
	bg.color = BG
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	_art = TextureRect.new()
	var p := "res://assets/ui/splash.png"
	_art.texture = load(p) if ResourceLoader.exists(p) else null
	_art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_art.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sweep = ShaderMaterial.new()
	_sweep.shader = load("res://src/ui/logo_sweep.gdshader")
	_sweep.set_shader_parameter("width", 0.06)
	_sweep.set_shader_parameter("strength", 0.7)
	_art.material = _sweep
	add_child(_art)
	_view = _View.new()
	_view.owner_screen = self
	_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_view.mouse_filter = Control.MOUSE_FILTER_STOP   # nothing underneath is tappable yet
	add_child(_view)
	_tip = TIPS[randi() % TIPS.size()]


## Set progress (0..1) and the status line; returns once it has been drawn.
func step(k: float, status: String) -> void:
	_target = clampf(k, 0.0, 1.0)
	_status = status
	_k = maxf(_k, lerpf(_k, _target, 0.6))
	_view.queue_redraw()
	await get_tree().process_frame
	await get_tree().process_frame


## Fill the line, hold a few frames (the first frames of the 3-D view compile
## shaders behind the cover), then fade out and free.
func finish() -> void:
	_target = 1.0
	_status = ""
	for i in 4:
		await get_tree().process_frame
	_fade = 0.0
	_view.mouse_filter = Control.MOUSE_FILTER_IGNORE   # the title is live under the fade


func _process(dt: float) -> void:
	_k = move_toward(_k, _target, dt * 1.6)
	# The light sweep: once shortly after start, then every few seconds.
	if not Settings.reduce_motion:
		_sweep_t += dt / 1.4
		if _sweep_t > 2.6:
			_sweep_t = 0.0
		# (The logo spans the middle third of the splash; map the band onto it.)
		_sweep.set_shader_parameter("sweep", (0.3 + 0.4 * smoothstep(0.0, 1.0, _sweep_t)) if _sweep_t >= 0.0 and _sweep_t <= 1.0 else -1.0)
	if _fade >= 0.0:
		# Zoom through the logo while fading, so it reads as a move into the
		# game rather than two logos cross-fading.
		_fade += dt / 0.4
		var e := smoothstep(0.0, 1.0, _fade)
		for n in [_view, _art]:
			n.pivot_offset = n.size * Vector2(0.5, 0.45)
			n.scale = Vector2.ONE * (1.0 + 0.22 * e * e)
		_view.modulate.a = 1.0 - e
		_art.modulate.a = 1.0 - e
		(get_child(0) as ColorRect).modulate.a = 1.0 - e
		if _fade >= 1.0:
			queue_free()
	_view.queue_redraw()


class _View:
	extends Control
	var owner_screen: LoadingScreen
	var _tex: Texture2D

	func _draw() -> void:
		var s := size
		var ts := Vector2(1920, 1080)
		var k := minf(s.x / ts.x, s.y / ts.y)
		var r := Rect2((s - ts * k) * 0.5, ts * k)
		var sc := r.size.y / 1080.0
		var w := 560.0 * sc
		var y := r.position.y + r.size.y * 0.885
		var x := r.position.x + (r.size.x - w) * 0.5
		var h := maxf(2.0, 3.0 * sc)
		var k2 := owner_screen._k
		draw_rect(Rect2(x, y, w, h), Color(1, 1, 1, 0.08))
		draw_rect(Rect2(x, y, w * k2, h), UiStyle.RED)
		draw_rect(Rect2(x + w * k2 - 2.0 * sc, y - 2.0 * sc, 4.0 * sc, h + 4.0 * sc), Color(1.0, 0.5, 0.5, 0.9 * float(k2 < 1.0)))
		var fs := int(maxf(11.0, 20.0 * sc))
		if owner_screen._status != "":
			var t := owner_screen._status.to_upper()
			var tw := UiStyle.text_width(t, fs, "caps")
			UiStyle.text(self, Vector2(x + (w - tw) * 0.5, y + h + fs * 1.6), t, fs, Color(1, 1, 1, 0.45), "caps")
		var ts2 := int(maxf(13.0, 26.0 * sc))
		var tip := owner_screen._tip.to_upper()
		var tipw := UiStyle.text_width(tip, ts2, "caps")
		UiStyle.text(self, Vector2(r.position.x + (r.size.x - tipw) * 0.5, r.end.y - r.size.y * 0.035), tip, ts2, Color(UiStyle.SILVER, 0.7), "caps")
