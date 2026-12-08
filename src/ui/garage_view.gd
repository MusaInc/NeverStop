class_name GarageView
extends SubViewportContainer
## The garage's car preview: its own small 3-D world (a dark studio floor,
## key/rim/fill lights, a slow turntable) so it never touches the city.
## Drag to spin the car.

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


func _ready() -> void:
	stretch = true
	vp = SubViewport.new()
	vp.own_world_3d = true
	vp.transparent_bg = false
	vp.msaa_3d = Viewport.MSAA_4X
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
	cam = Camera3D.new()
	cam.fov = 34.0
	stage.add_child(cam)
	cam.position = Vector3(-2.6, 1.9, 8.6)
	cam.look_at(Vector3(-2.6, 0.45, 0), Vector3.UP)
	cam.current = true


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
static func _studio_panorama() -> Texture2D:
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


func show_car(spec: Dictionary) -> void:
	if car:
		car.queue_free()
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
	car.rotation.y = _yaw
	_swoop = 0.0 if Settings.reduce_motion else 1.0
	_frame()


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
	var dist := _radius / sin(a)
	# Cinematic: arrives from further out and lower, then breathes slowly.
	var e := _swoop * _swoop
	dist *= 1.0 + 0.35 * e
	var elev := ELEV - 0.08 * e + (0.0 if Settings.reduce_motion else 0.035 * sin(_t * 0.31))
	var dir := Vector3(0, elev, 1).normalized()
	cam.position = _centre + dir * dist
	cam.look_at(_centre, Vector3.UP)
	cam.h_offset = -cx * dist * th
	cam.v_offset = -cy * dist * tv
	cam.far = dist + _radius * 4.0 + 20.0


func _gui_input(ev: InputEvent) -> void:
	if ev is InputEventMouseButton:
		_drag = (ev as InputEventMouseButton).pressed
	elif ev is InputEventMouseMotion and _drag:
		_yaw += (ev as InputEventMouseMotion).relative.x * 0.01
		_spin = 0.0


func _process(dt: float) -> void:
	if size.x < 8.0 and get_parent() is Control:
		size = (get_parent() as Control).size
	if size.x > 8.0 and Vector2i(size) != vp.size:
		vp.size = Vector2i(size)
	_t += dt
	_swoop = move_toward(_swoop, 0.0, dt * 1.3)
	if car:
		_frame()  # (cheap; follows window/layout changes, iPad and wide phones)
		if not _drag:
			_spin = move_toward(_spin, 0.35, dt * 0.3)
		_yaw += _spin * dt
		car.rotation.y = _yaw
