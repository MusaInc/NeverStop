class_name GarageView
extends SubViewportContainer
## The garage's car preview: its own small 3-D world (a dark studio floor,
## key/rim/fill lights, a slow turntable) so it never touches the city.
## Drag (or swipe) to turn the car all the way round, pinch or scroll to
## zoom, double-tap to reset. Changing car slides the old one off and the new
## one on; each garage tab has its own camera angle (set_shot); buying a car
## gets a lights-up celebration (celebrate).

var vp: SubViewport
var stage: Node3D
var car: Car
var visual: CarVisual
var cam: Camera3D
var _spin := 0.6
var _drag := false
var _yaw := 0.6
## The part of the screen the car must fit in (the garage's free area right
## of the stats card, above the switcher). Whole view when unset.
var focus: Control
var _centre := Vector3(0, 0.7, 0)  # middle of the car's visual bounds
var _radius := 3.0                  # bounding sphere: fits at every turntable yaw
var _disc: Array[Node3D] = []       # turntable floor + rim (sized to the car)
const ELEV := 0.166                 # camera ~9.5° above the car's middle
var _swoop := 0.0                   # 1 → 0 as a new car arrives: the lens glides in
var _t := 0.0
var car_id := ""
var _leaving: Array[Node3D] = []     # old cars sliding off
var _key: SpotLight3D
var _sweep: SpotLight3D              # a narrow light that runs across each new car
var _sweep_t := 9.0
var _ring_mat: StandardMaterial3D
var _wave: MeshInstance3D            # unlock: a red ring racing out across the floor
var _wave_mat: StandardMaterial3D
var _wave_t := 9.0
var _sparks: CPUParticles3D
var _shadow: MeshInstance3D
var _lit := 1.0                      # 0 = locked car (cold, dim), 1 = yours
var _lit_target := 1.0
var _flash := 0.0
var _hop := 0.0
## Camera: zoom (pinch / wheel), tilt (vertical drag), shots per garage tab.
var _zoom := 1.0
var _zoom_target := 1.0
var _tilt := 0.0
var _shot_yaw := NAN                 # car turns to face this, then holds
var _shot_elev := 0.0
var _shot_zoom := 1.0
var _hold := 0.0                     # seconds before the turntable resumes
var _touches := {}
var _pinch0 := 0.0
var _zoom0 := 1.0
var _drag_v := 0.0                   # yaw rate while dragging (for the fling)
var _last_tap := -10.0
const IDLE_SPIN := 0.32
## Shots: car yaw (0 = tail to camera, PI = nose), camera lift, zoom.
const SHOTS := {
	"performance": [PI - 0.62, 0.0, 1.0],
	"workshop": [PI - 0.32, -0.035, 0.9],
	"style": [PI * 0.5 + 0.12, 0.01, 0.96],
	"start": [0.62, 0.03, 1.0],
}


func _ready() -> void:
	stretch = true
	vp = SubViewport.new()
	vp.own_world_3d = true
	vp.transparent_bg = false
	# The device's quality preset, like the game's own view (it used to be
	# 4x MSAA at full native resolution even on Low).
	var pre: Dictionary = Settings.preset()
	vp.msaa_3d = pre["msaa"]
	vp.scaling_3d_scale = Settings.render_scale_cap()
	if RenderingServer.get_current_rendering_driver_name() == "metal" and vp.scaling_3d_scale < 0.99:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_METALFX_SPATIAL
	add_child(vp)
	stage = Node3D.new()
	vp.add_child(stage)
	# A black showroom: glossy floor, softbox strips overhead (reflected in the
	# paint through a tiny generated studio panorama), a red rim from behind.
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.012, 0.013, 0.016)
	var sky := Sky.new()
	var pano := PanoramaSkyMaterial.new()
	pano.panorama = _studio_panorama()
	sky.sky_material = pano
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.3, 0.31, 0.34)
	env.ambient_light_energy = 0.45
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 1.05
	env.glow_enabled = true
	env.glow_intensity = 0.35
	env.glow_hdr_threshold = 1.2
	env.fog_enabled = true
	env.fog_light_color = Color(0.012, 0.013, 0.016)
	env.fog_density = 0.035
	env.fog_sky_affect = 0.0
	var we := WorldEnvironment.new()
	we.environment = env
	stage.add_child(we)
	var key := SpotLight3D.new()
	key.position = Vector3(1.5, 7.5, 3.0)
	key.light_energy = 28.0
	key.spot_range = 16.0
	key.spot_angle = 34.0
	key.spot_attenuation = 0.6
	key.shadow_enabled = true
	stage.add_child(key)
	key.look_at(Vector3.ZERO, Vector3.FORWARD)
	_key = key
	# The sweep: a hard, narrow softbox that slides across the paint once.
	_sweep = SpotLight3D.new()
	_sweep.spot_angle = 9.0
	_sweep.spot_range = 22.0
	_sweep.light_energy = 0.0
	_sweep.light_specular = 2.5
	_sweep.light_color = Color(0.95, 0.97, 1.0)
	stage.add_child(_sweep)
	for l in [[Vector3(-4.0, 2.2, -4.5), UiStyle.RED, 7.0, 11.0], [Vector3(4.5, 3.0, -3.5), Color(0.85, 0.9, 1.0), 3.5, 11.0],
			[Vector3(0, 3.0, 7.0), Color(1, 1, 1), 1.4, 14.0]]:
		var o := OmniLight3D.new()
		o.position = l[0]
		o.light_color = l[1]
		o.light_energy = l[2]
		o.omni_range = l[3]
		o.light_specular = 0.0   # rim/fill only: no hot spots on the lacquer floor
		stage.add_child(o)
	# Floor: near-black lacquer, glossy, falling off into the dark.
	var floor_m := ShaderMaterial.new()
	var fsh := Shader.new()
	fsh.code = _FLOOR_SHADER_CODE
	floor_m.shader = fsh
	var floor := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(40, 40)
	floor.mesh = pm
	floor.material_override = floor_m
	stage.add_child(floor)
	# Turntable: a slightly raised graphite disc with a thin red edge.
	var disc_m := StandardMaterial3D.new()
	disc_m.albedo_color = Color(0.035, 0.037, 0.042)
	disc_m.roughness = 0.22
	disc_m.metallic = 0.5
	var disc := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 4.2
	cm.bottom_radius = 4.3
	cm.height = 0.06
	cm.radial_segments = 64
	disc.mesh = cm
	disc.material_override = disc_m
	disc.position.y = -0.03
	stage.add_child(disc)
	_disc.append(disc)
	var ring := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 4.26
	tm.outer_radius = 4.31
	tm.rings = 96
	ring.mesh = tm
	var rm := StandardMaterial3D.new()
	rm.albedo_color = UiStyle.RED
	rm.emission_enabled = true
	rm.emission = UiStyle.RED
	rm.emission_energy_multiplier = 1.6
	rm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring.material_override = rm
	ring.scale = Vector3(1, 0.15, 1)
	stage.add_child(ring)
	_disc.append(ring)
	_ring_mat = rm
	# Soft contact shadow, so the car sits on the disc rather than floats.
	var sh := MeshInstance3D.new()
	var qm := PlaneMesh.new()
	qm.size = Vector2(1, 1)
	sh.mesh = qm
	var shm := ShaderMaterial.new()
	var ssh := Shader.new()
	ssh.code = _SHADOW_SHADER_CODE
	shm.shader = ssh
	sh.material_override = shm
	sh.position.y = 0.012
	sh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	stage.add_child(sh)
	_shadow = sh
	# Unlock wave + sparks (idle until celebrate()).
	_wave = MeshInstance3D.new()
	var wm := TorusMesh.new()
	wm.inner_radius = 0.97
	wm.outer_radius = 1.0
	wm.rings = 96
	_wave.mesh = wm
	_wave_mat = StandardMaterial3D.new()
	_wave_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_wave_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_wave_mat.albedo_color = Color(UiStyle.RED_HOT, 0.0)
	_wave.material_override = _wave_mat
	_wave.visible = false
	stage.add_child(_wave)
	_sparks = CPUParticles3D.new()
	_sparks.emitting = false
	_sparks.one_shot = true
	_sparks.amount = 90
	_sparks.lifetime = 1.4
	_sparks.explosiveness = 0.92
	_sparks.emission_shape = CPUParticles3D.EMISSION_SHAPE_RING
	_sparks.emission_ring_axis = Vector3.UP
	_sparks.emission_ring_radius = 3.0
	_sparks.emission_ring_inner_radius = 2.6
	_sparks.emission_ring_height = 0.05
	_sparks.direction = Vector3.UP
	_sparks.spread = 28.0
	_sparks.initial_velocity_min = 3.5
	_sparks.initial_velocity_max = 7.5
	_sparks.gravity = Vector3(0, -7.0, 0)
	_sparks.scale_amount_min = 0.5
	_sparks.scale_amount_max = 1.0
	var spm := BoxMesh.new()
	spm.size = Vector3(0.05, 0.05, 0.16)
	var spmat := StandardMaterial3D.new()
	spmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	spmat.vertex_color_use_as_albedo = true
	spm.material = spmat
	_sparks.mesh = spm
	_sparks.particle_flag_align_y = true
	var grad := Gradient.new()
	grad.set_color(0, Color(1.6, 1.5, 1.4))
	grad.set_color(1, Color(UiStyle.RED, 0.0))
	_sparks.color_ramp = grad
	stage.add_child(_sparks)
	cam = Camera3D.new()
	cam.fov = 34.0
	stage.add_child(cam)
	cam.position = Vector3(-2.6, 1.9, 8.6)
	cam.look_at(Vector3(-2.6, 0.45, 0), Vector3.UP)
	cam.current = true


const _SHADOW_SHADER_CODE := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;
void fragment() {
	vec2 d = (UV - 0.5) * 2.0;
	float r = length(d);
	ALBEDO = vec3(0.0);
	ALPHA = 0.72 * (1.0 - smoothstep(0.35, 1.0, r));
}
"""
const _FLOOR_SHADER_CODE := """
shader_type spatial;
render_mode cull_back;
void fragment() {
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float r = length(wp.xz);
	ALBEDO = vec3(0.012, 0.013, 0.016);
	ROUGHNESS = mix(0.16, 0.5, smoothstep(4.0, 14.0, r));
	METALLIC = 0.0;
	SPECULAR = 0.6;
	// A faint brushed-metal grid of seams, fading out.
	vec2 g = abs(fract(wp.xz / 3.0 + 0.5) - 0.5);
	float seam = smoothstep(0.008, 0.0, min(g.x, g.y)) * (1.0 - smoothstep(4.5, 9.0, r));
	ALBEDO += vec3(0.018) * seam;
}
"""
## A tiny equirectangular "studio": black, two long overhead softboxes, a
## warm wall strip, a red one behind. Only used for reflections.
static var _pano: Texture2D
static func _studio_panorama() -> Texture2D:
	if _pano:
		return _pano   # (generated once: ~30k pixel writes in GDScript)
	_pano = _studio_panorama_build()
	return _pano


static func _studio_panorama_build() -> Texture2D:
	var w := 256
	var h := 128
	var img := Image.create(w, h, false, Image.FORMAT_RGBF)
	for y in h:
		var lat := (0.5 - float(y) / h) * PI   # +up
		for x in w:
			var lon := float(x) / w * TAU
			var c := Color(0.01, 0.01, 0.012)
			# Overhead softboxes: two long strips across the ceiling.
			if lat > 0.75:
				var sx := sin(lon)
				if absf(sx - 0.35) < 0.12 or absf(sx + 0.35) < 0.12:
					c = Color(3.2, 3.2, 3.3)
			# A horizon strip all round (wall light).
			if absf(lat - 0.12) < 0.035:
				c = Color(0.9, 0.92, 1.0)
			# Red strip behind.
			if absf(lat - 0.2) < 0.06 and absf(lon - PI) < 0.5:
				c = Color(2.2, 0.15, 0.12)
			img.set_pixel(x, y, c)
	return ImageTexture.create_from_image(img)


## Shows a car. Another model slides the old one off and the new one on
## (`dir` = which way the list moved); the same model (paint, wheels, kit)
## swaps in place so the turntable doesn't jump.
func show_car(spec: Dictionary, id := "", dir := 0) -> void:
	var same := car != null and id != "" and id == car_id
	var keep_yaw := _yaw
	var keep_spin := _spin
	if car:
		if same or dir == 0 or Settings.reduce_motion or not is_visible_in_tree():
			car.queue_free()
		else:
			_slide_off(car, dir)
	car_id = id
	car = Car.new()
	car.setup(spec, "player")
	car.freeze = true
	stage.add_child(car)
	visual = CarVisual.new()
	car.add_child(visual)
	visual.setup(car)
	for i in 4:
		car.wheel_comp_visual[i] = 0.08
	car.position = Vector3.ZERO
	car.rotation.y = 0.0
	_measure()
	if same:
		_yaw = keep_yaw
		_spin = keep_spin
		car.rotation.y = _yaw
		_flash = maxf(_flash, 0.35)
		_frame()
		return
	car.rotation.y = _yaw
	_swoop = 0.0 if Settings.reduce_motion else 1.0
	_sweep_t = 0.0
	if dir != 0 and not Settings.reduce_motion and is_visible_in_tree():
		# Glides in from the side it was waiting on, turning as it comes.
		var side := _cam_right() * float(dir) * (_radius * 3.2 + 4.0)
		car.position = side
		_yaw -= 0.9 * float(dir)
		car.rotation.y = _yaw
		_spin = 1.4 * float(dir)
		var tw := car.create_tween()
		tw.tween_property(car, "position", Vector3.ZERO, 0.55).set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
	_frame()


func _cam_right() -> Vector3:
	var r := cam.global_basis.x
	r.y = 0.0
	return r.normalized() if r.length() > 0.01 else Vector3.RIGHT


func _slide_off(old: Node3D, dir: int) -> void:
	_leaving.append(old)
	var to := old.position - _cam_right() * float(dir) * (_radius * 3.2 + 4.0)
	var tw := old.create_tween()
	tw.tween_property(old, "position", to, 0.34).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	tw.tween_callback(func():
		_leaving.erase(old)
		old.queue_free())


## Each garage tab looks at the car its own way: the car turns to the angle,
## holds a few seconds, then the turntable carries on.
func set_shot(kind: String) -> void:
	var s: Array = SHOTS.get(kind, SHOTS["performance"])
	_shot_yaw = float(s[0])
	_shot_elev = float(s[1])
	_shot_zoom = float(s[2])
	_hold = 4.0
	_spin = 0.0
	if Settings.reduce_motion:
		_yaw = _shot_yaw
		_shot_yaw = NAN


## A locked car sits under cold, low light; one you own gets the full rig.
func set_locked(locked: bool) -> void:
	_lit_target = 0.0 if locked else 1.0
	if car == null or car.get_tree() == null:
		_lit = _lit_target


## The car just became yours: lights slam up, a ring races out, sparks,
## the car hops on its springs and the turntable whips round once.
func celebrate() -> void:
	_lit = 0.0
	_lit_target = 1.0
	_flash = 1.0
	_wave_t = 0.0
	_wave.visible = true
	_sweep_t = 0.0
	_hold = 0.0
	_shot_yaw = NAN
	if not Settings.reduce_motion:
		_hop = 1.0
		_spin = 7.0
		_swoop = 0.35
		_sparks.emission_ring_radius = _disc[0].scale.x * 4.2
		_sparks.emission_ring_inner_radius = _sparks.emission_ring_radius * 0.85
		_sparks.restart()
		_sparks.emitting = true


## The car's real drawn bounds (body, wheels, bars – not the catalogue size):
## a sphere round them fits whatever way the turntable faces.
func _measure() -> void:
	var inv := car.global_transform.affine_inverse()
	var box := AABB()
	var first := true
	for mi: MeshInstance3D in car.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or not mi.is_visible_in_tree():
			continue
		var b := (inv * mi.global_transform) * mi.get_aabb()
		box = b if first else box.merge(b)
		first = false
	if first:
		var sz: Vector3 = car.spec.get("size", Vector3(2, 1.5, 4.6)) if "spec" in car else Vector3(2, 1.5, 4.6)
		box = AABB(Vector3(-sz.x, 0, -sz.z) * 0.5, sz)
	box.position.y = maxf(box.position.y, 0.0)
	var half_xz := Vector2(maxf(absf(box.position.x), absf(box.end.x)), maxf(absf(box.position.z), absf(box.end.z))).length()
	_centre = Vector3(0, box.get_center().y, 0)
	if _shadow:
		_shadow.scale = Vector3(box.size.x * 1.35, 1, box.size.z * 1.25)
	# Turntable just wider than the car's swept circle; the framed sphere
	# holds both, so the rim never runs off the free area either.
	var disc_r := half_xz + 0.45
	var k := disc_r / 4.3
	for d in _disc:
		d.scale = Vector3(k, d.scale.y, k)
	# Frame the car itself (large in the showroom); the disc may run past
	# the edges, that reads as floor.
	_radius = Vector2(half_xz * 0.86, maxf(box.size.y * 0.5, _centre.y)).length()


## Camera distance and lens shift so the sphere sits in `focus` at any aspect.
func _frame() -> void:
	if size.x < 8.0 or size.y < 8.0:
		return
	var r := Rect2(Vector2.ZERO, size)
	if focus and is_instance_valid(focus) and focus.size.x > 40.0 and focus.size.y > 40.0:
		r = Rect2(focus.get_global_rect().position - get_global_rect().position, focus.size).intersection(r)
	var asp := size.x / size.y
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.fov = 34.0
	var tv := tan(deg_to_rad(cam.fov) * 0.5)
	var th := tv * asp
	# Focus rect in normalised device coordinates (centre, half extents).
	var cx := r.get_center().x / size.x * 2.0 - 1.0
	var cy := 1.0 - r.get_center().y / size.y * 2.0
	var a := atan(minf(r.size.x / size.x * th, r.size.y / size.y * tv))
	var dist := _radius / sin(a) * _zoom
	# Cinematic: arrives from further out and lower, then breathes slowly.
	var e := _swoop * _swoop
	dist *= 1.0 + 0.35 * e
	var elev := ELEV - 0.08 * e + _tilt + _shot_elev + (0.0 if Settings.reduce_motion else 0.035 * sin(_t * 0.31))
	var dir := Vector3(0, elev, 1).normalized()
	cam.position = _centre + dir * dist
	cam.look_at(_centre, Vector3.UP)
	cam.h_offset = -cx * dist * th
	cam.v_offset = -cy * dist * tv
	cam.far = dist + _radius * 4.0 + 20.0


func _gui_input(ev: InputEvent) -> void:
	# Touch (the iPhone build sends no emulated mouse events): one finger
	# turns the car (and tilts the lens a little), two fingers pinch-zoom.
	if ev is InputEventScreenTouch:
		var st := ev as InputEventScreenTouch
		if st.pressed:
			_touches[st.index] = st.position
			if _touches.size() == 1 and st.double_tap:
				_reset_view()
		else:
			_touches.erase(st.index)
		_drag = not _touches.is_empty()
		if _drag:
			_grab()
		else:
			_release()
		if _touches.size() == 2:
			var p: Array = _touches.values()
			_pinch0 = maxf(1.0, (p[0] as Vector2).distance_to(p[1]))
			_zoom0 = _zoom_target
		accept_event()
	elif ev is InputEventScreenDrag:
		var sd := ev as InputEventScreenDrag
		_touches[sd.index] = sd.position
		if _touches.size() >= 2:
			var p: Array = _touches.values()
			var d := maxf(1.0, (p[0] as Vector2).distance_to(p[1]))
			_zoom_target = clampf(_zoom0 * _pinch0 / d, 0.62, 1.3)
		else:
			_turn(sd.relative, sd.velocity.x)
		accept_event()
	elif ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_zoom_target = clampf(_zoom_target * 0.92, 0.62, 1.3)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_zoom_target = clampf(_zoom_target / 0.92, 0.62, 1.3)
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			_drag = mb.pressed
			if mb.pressed:
				_grab()
				if mb.double_click:
					_reset_view()
			else:
				_release()
	elif ev is InputEventMouseMotion and _drag:
		var mm := ev as InputEventMouseMotion
		_turn(mm.relative, mm.velocity.x)
	elif ev is InputEventMagnifyGesture:
		_zoom_target = clampf(_zoom_target / (ev as InputEventMagnifyGesture).factor, 0.62, 1.3)


func _grab() -> void:
	_spin = 0.0
	_drag_v = 0.0
	_shot_yaw = NAN
	_hold = 0.0


func _turn(rel: Vector2, vx: float) -> void:
	_yaw += rel.x * 0.011
	_tilt = clampf(_tilt + rel.y * 0.0016, -0.12, 0.36)
	_drag_v = vx * 0.011


## Let go: the turntable keeps the flick's speed and eases back to idle.
func _release() -> void:
	_spin = clampf(_drag_v, -9.0, 9.0)
	_hold = 0.0


func _reset_view() -> void:
	_zoom_target = 1.0
	_tilt = 0.0


func _process(dt: float) -> void:
	if size.x < 8.0 and get_parent() is Control:
		size = (get_parent() as Control).size
	if size.x > 8.0 and Vector2i(size) != vp.size:
		vp.size = Vector2i(size)
	_t += dt
	_swoop = move_toward(_swoop, 0.0, dt * 1.3)
	_zoom = lerpf(_zoom, _zoom_target * _shot_zoom, 1.0 - exp(-6.0 * dt))
	if not _drag:
		_tilt = lerpf(_tilt, 0.0, 1.0 - exp(-0.6 * dt)) if _hold <= 0.0 else _tilt
	_lights(dt)
	if car:
		_frame()  # (cheap; follows window/layout changes, iPad and wide phones)
		if not _drag:
			if not is_nan(_shot_yaw):
				# Turn the short way round to the tab's angle, then hold.
				var k := 1.0 - exp(-4.5 * dt)
				var d := wrapf(_shot_yaw - _yaw, -PI, PI)
				_yaw += d * k
				if absf(d) < 0.01:
					_shot_yaw = NAN
			elif _hold > 0.0:
				_hold -= dt
			else:
				_spin = lerpf(_spin, IDLE_SPIN, 1.0 - exp(-1.1 * dt))
				_yaw += _spin * dt
		car.rotation.y = _yaw
		if _hop > 0.0:
			_hop = maxf(0.0, _hop - dt * 1.6)
			# One springy bounce: up, settle, a smaller rebound.
			var u := 1.0 - _hop
			car.position.y = 0.32 * sin(u * PI * 2.0) * exp(-u * 3.0) if u < 1.0 else 0.0


func _lights(dt: float) -> void:
	_lit = move_toward(_lit, _lit_target, dt * 1.6)
	_flash = maxf(0.0, _flash - dt * 1.8)
	if _key:
		_key.light_energy = lerpf(9.0, 28.0, _lit) + 40.0 * _flash * _flash
		_key.light_color = Color(0.62, 0.72, 0.95).lerp(Color(1, 1, 1), _lit)
	if _ring_mat:
		_ring_mat.emission_energy_multiplier = lerpf(0.35, 1.6, _lit) + 5.0 * _flash
	# The sweep crosses from the left of the car to the right over ~1 s.
	if _sweep:
		_sweep_t += dt
		var u := clampf(_sweep_t / 1.1, 0.0, 1.0)
		var on := sin(u * PI)
		_sweep.light_energy = 0.0 if u >= 1.0 or Settings.reduce_motion else 70.0 * on
		var r := _cam_right()
		_sweep.position = Vector3(0, 6.5, 0) + r * lerpf(-7.0, 7.0, u) + Vector3(0, 0, 0) - cam.global_basis.z * -2.5
		if _sweep.position.distance_to(_centre) > 0.1:
			_sweep.look_at(_centre, Vector3.UP)
	if _wave and _wave.visible:
		_wave_t += dt
		var u := clampf(_wave_t / 1.1, 0.0, 1.0)
		var r0: float = _disc[0].scale.x * 4.3
		var rr := lerpf(r0, r0 + 14.0, 1.0 - pow(1.0 - u, 3.0))
		_wave.scale = Vector3(rr, 0.12, rr)
		_wave.position.y = 0.03
		_wave_mat.albedo_color = Color(UiStyle.RED_HOT, (1.0 - u) * 0.9)
		if u >= 1.0:
			_wave.visible = false
