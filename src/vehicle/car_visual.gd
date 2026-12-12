class_name CarVisual
extends Node3D
## The drawn car: body mesh (assets/vehicles/<body>.glb) with runtime
## materials keyed off the glTF material names, four wheels that spin, steer
## and ride the suspension, brake/reverse lamps, police beacons (a shader –
## no CPU per flash), and procedural dents: impacts push nearby body vertices
## in along the hit direction (one ArrayMesh copy per car, made on the first
## dent), so damage accumulates where the car was actually hit.

const DIR := "res://assets/vehicles/"
const BEACON_SHADER := preload("res://src/vehicle/beacon.gdshader")
const PAINT_SHADER := preload("res://src/vehicle/car_paint.gdshader")
## Bodies whose see-through cab reads as a hollow shell (the Mammoth: a tall
## cab-over box with a bare dash, so the windscreen looked half missing):
## their clear glass is drawn sealed, tracing a cabin in these bounds
## (model space, before cabin_box's inset: they land on the cab itself).
const SEALED_CAB := {"mammoth": [Vector3(-1.15, 0.31, -2.55), Vector3(1.15, 2.61, -0.505)]}
const GLASS_SHADER := preload("res://src/vehicle/car_glass.gdshader")
const RUBBER_SHADER := preload("res://src/vehicle/wheel_rubber.gdshader")
const ROTOR_SHADER := preload("res://src/vehicle/brake_rotor.gdshader")
const REVERSE_SHADER := preload("res://src/vehicle/reverse_lamp.gdshader")
const FLARE_SHADER := preload("res://src/vehicle/lamp_flare.gdshader")
const LENS_SHADER := preload("res://src/vehicle/lamp_lens.gdshader")

static var _mesh_cache := {}
static var _mesh_cache_order: Array[String] = []
const MESH_CACHE_MAX := 8
static var _mat_cache := {}
static var _lamp_cache := {}
static var _flare_mat: ShaderMaterial
static var _wheel_mats := {}
## 0 day .. 1 night (street lamps on). Set by Atmosphere every frame.
static var lamps := 0.0
static var visible_wetness := 0.0
## WorldState: every Car's own impacts dent its body (player, wrecked
## traffic, police alike). Off for games that dent from their own impact
## handlers (NEVER STOP calls dent() itself).
static var auto_dent := false

var car: Car
var body: MeshInstance3D
var wheels: Array[Node3D] = []      # steer pivots
var _spins: Array[Node3D] = []      # spin nodes under them
var paint_mat: ShaderMaterial
## Panel gaps: the body colour in shadow, not black (2026-11-26: the
## near-black "seam" strips aliased into dashed black outlines round doors,
## bumpers and the tailgate – the cartoon look).
var seam_mat: StandardMaterial3D
const SEAM_SHADE := 0.42


static func seam_colour(paint: Color) -> Color:
	return Color(paint.r * SEAM_SHADE, paint.g * SEAM_SHADE, paint.b * SEAM_SHADE)
var flares: MeshInstance3D
var head_lights: Array[SpotLight3D] = []
var lamp_pos := {}                  # "head"/"tail" -> Array[Vector3] (local, one per side)
var tail_mat: ShaderMaterial
var head_mat: ShaderMaterial
## Per-car copies of the shared glass materials, made on the first crack.
var _glass_mats: Array[ShaderMaterial] = []
## Dents as they happened (body-local centre, direction, depth, radius):
## saved with an owned car and replayed when it is spawned again.
var dent_log: Array = []
const DENT_LOG_MAX := 48
var _reverse_mat: ShaderMaterial
var _reverse_light: SpotLight3D
var _brake_light: OmniLight3D
var _brake_level := 0.0
var _reverse_level := 0.0
var _contact_weight := 0.0
var _shadow_strength := 0.0
var _showroom := false
var _road_film := 0.0
var _visible_film := -1.0
var beacon_mat: ShaderMaterial
var beacon_light_a: OmniLight3D
var beacon_light_b: OmniLight3D
var _deformed := false
var _dent_cooldown := 0.0
var _arrays: Array = []           # per surface: [arrays, material]
var _rest: Array = []             # per surface: original vertices
## Per surface: Vector3i(0.5 m cell) -> PackedInt32Array of vertex indices
## (2026-11-27: a dent only visits the vertices near it – it used to loop
## over the whole body, tens of ms on the 50k-triangle cars).
var _cells: Array = []
var _vtris: Array = []
## The car's own body mesh once dented, and per surface its encoded vertex
## stream (positions, then normal/tangent): later dents patch that stream in
## place (surface_update_vertex_region) instead of building a new mesh, so
## a collision no longer allocates and uploads a whole 20-surface body (perf
## pass 2026-12-11). _lods: the model's LOD index lists, kept on rebuilds.
var _own_mesh: ArrayMesh
var _own_lost_n := -1
var _vdata: Array = []
var _lods: Array = []
const DENT_CELL := 0.5
var dirt := 0.0
var siren_on := false
var _t := randf() * 10.0
var _tail_e := -1.0
var _head_e := -1.0
var _heads_ok := 1.0             # share of headlamps still working


static func load_mesh(name: String) -> Mesh:
	if _mesh_cache.has(name):
		_mesh_cache_order.erase(name)
		_mesh_cache_order.append(name)
		return _mesh_cache[name]
	var path := DIR + name + ".glb"
	var m: Mesh = null
	if ResourceLoader.exists(path):
		var sc: PackedScene = load(path)
		var n := sc.instantiate()
		var mis := n.find_children("*", "MeshInstance3D", true, false)
		if mis.size() > 0:
			m = (mis[0] as MeshInstance3D).mesh
		n.free()
	_mesh_cache[name] = m
	_mesh_cache_order.erase(name)
	_mesh_cache_order.append(name)
	while _mesh_cache_order.size() > MESH_CACHE_MAX:
		var evict: String = _mesh_cache_order.pop_front()
		_mesh_cache.erase(evict)
		_lamp_cache.erase(evict)
		_sealed_glass.erase(evict)
	return m


static func shared_mat(name: String) -> Material:
	if _mat_cache.has(name):
		return _mat_cache[name]
	var m := StandardMaterial3D.new()
	if name == "glass" or name == "glass_clear":
		var g := ShaderMaterial.new()
		# (glass_clear: bodies with a modelled cabin - see-through)
		g.shader = GLASS_SHADER if name == "glass" else preload("res://src/vehicle/car_glass_clear.gdshader")
		_mat_cache[name] = g
		return g
	# Two-sided: a dented or open shell shows its inside, not a hole.
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	match name:
		"trim", "liner", "grille":
			m.albedo_color = Color(0.035, 0.035, 0.04) if name != "liner" else Color(0.015, 0.015, 0.015)
			m.roughness = 0.55 if name == "trim" else 0.85
			m.metallic = 0.2 if name == "grille" else 0.0
		"chrome":
			m.albedo_color = Color(0.86, 0.88, 0.91)
			m.metallic = 1.0
			m.roughness = 0.12
		"rim":
			# Machined diamond-cut alloy: crisp specular edge contrast against the dark wheel well.
			m.albedo_color = Color(0.84, 0.85, 0.88)
			m.metallic = 0.84
			m.roughness = 0.21
			m.clearcoat_enabled = true
			m.clearcoat = 0.45
			m.clearcoat_roughness = 0.14
		"tyre_wall":
			m.albedo_color = Color(0.115, 0.112, 0.107)
			m.roughness = 0.86
			m.metallic_specular = 0.26
		"disc":
			m.albedo_color = Color(0.38, 0.38, 0.40)
			m.metallic = 0.86
			m.roughness = 0.36
		"caliper":
			# Gloss painted performance caliper (Brembo-style finish).
			m.albedo_color = Color(0.82, 0.08, 0.05)
			m.roughness = 0.24
			m.metallic = 0.35
			m.clearcoat_enabled = true
			m.clearcoat = 0.82
			m.clearcoat_roughness = 0.12
		"rim_dark":
			m.albedo_color = Color(0.09, 0.09, 0.10)
			m.metallic = 0.85
			m.roughness = 0.28
			m.clearcoat_enabled = true
			m.clearcoat = 0.40
		"tyre":
			m.albedo_color = Color(0.082, 0.079, 0.075)
			m.roughness = 0.93
			m.metallic_specular = 0.23
		"seam":
			m.albedo_color = Color(0.008, 0.008, 0.010)
			m.roughness = 0.92
		"carbon":
			m.albedo_color = Color(0.048, 0.050, 0.056)
			m.roughness = 0.20
			m.metallic = 0.38
			m.clearcoat_enabled = true
			m.clearcoat = 0.88
			m.clearcoat_roughness = 0.08
		"cladding":
			m.albedo_color = Color(0.075, 0.075, 0.08)
			m.roughness = 0.85
		"bed":
			m.albedo_color = Color(0.05, 0.05, 0.05)
			m.roughness = 0.95
		"lamp_housing":
			m.albedo_color = Color(0.02, 0.02, 0.025)
			m.roughness = 0.12
			m.metallic = 0.7
		"lamp_amber", "sign":
			m.albedo_color = Color(0.95, 0.5, 0.06) if name == "lamp_amber" else Color(1.0, 0.86, 0.35)
			m.emission_enabled = true
			m.emission = m.albedo_color
			m.emission_energy_multiplier = 0.6 if name == "lamp_amber" else 1.2
			m.roughness = 0.25
		"plate":
			m.albedo_color = Color(0.9, 0.88, 0.78)
			m.roughness = 0.6
		"plate_rear":
			m.albedo_color = Color(0.95, 0.76, 0.1)
			m.roughness = 0.5
		# Kestrel kit (tools/blender/kestrel.py).
		"rubber":
			m.albedo_color = Color(0.02, 0.02, 0.022)
			m.roughness = 0.8
		"plastic":
			m.albedo_color = Color(0.045, 0.047, 0.052)
			m.roughness = 0.48
			m.metallic_specular = 0.42
		"interior":
			m.albedo_color = Color(0.062, 0.060, 0.064)
			m.roughness = 0.72
			m.metallic_specular = 0.36
		"reflector":
			m.albedo_color = Color(0.85, 0.86, 0.88)
			m.metallic = 1.0
			m.roughness = 0.2
		"livery_blue", "livery_yellow", "livery_green":
			# Battenburg checks (traffic police / ambulance bodies).
			m.albedo_color = {"livery_blue": Color(0.04, 0.16, 0.62), "livery_yellow": Color(0.98, 0.85, 0.05),
				"livery_green": Color(0.1, 0.55, 0.22)}[name]
			m.roughness = 0.4
		"headliner":
			m.albedo_color = Color(0.6, 0.6, 0.58)
			m.roughness = 0.9
		"reflex":
			# Red reflex reflectors / rear fog (unlit): deep red, glossy.
			m.albedo_color = Color(0.32, 0.012, 0.014)
			m.roughness = 0.2
			m.metallic_specular = 0.8
		"lens", "lens_red":
			# Clear headlamp cover / red tail-lamp lens over the modelled
			# lamp inside (one transparent sheet per lamp).
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			m.albedo_color = Color(0.9, 0.93, 0.97, 0.06) if name == "lens" else Color(0.62, 0.03, 0.03, 0.34)
			m.roughness = 0.03
			m.metallic_specular = 0.9
		"lamp_rev":
			m.albedo_color = Color(0.85, 0.85, 0.85)
			m.roughness = 0.2
		_:
			m.albedo_color = Color(0.5, 0.5, 0.5)
	_mat_cache[name] = m
	return m


## A body surface's finish: the shared look of `name` on the textured
## car_surface shader with `model`'s Blender bake (VehicleTex), plus the
## name's detail family if it has one. Glass, lenses and lamps keep their own.
static func body_finish(name: String, model: String) -> Material:
	var base := shared_mat(name)
	var std := base as StandardMaterial3D
	if std and std.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and not std.emission_enabled \
			and (VehicleTex.FINISH.has(name) or VehicleTex.bake(model) != null):
		# (No family: the bake's AO and cavity only - mirrors, reflex, plates.)
		return VehicleTex.surface(name, std, model)
	return base


## Contact shadow: rounded-rectangle underbody ambient occlusion plus tight
## tyre-contact pads so every vehicle sits firmly grounded on the road.
const CONTACT_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
global uniform float night;
uniform float strength = 0.82;
void fragment() {
	vec2 q = (UV - 0.5) * 2.0;
	// Rounded-box SDF matching the chassis footprint with soft penumbra.
	vec2 b = vec2(0.62, 0.72);
	vec2 d = abs(q) - b;
	float box_d = length(max(d, vec2(0.0))) + min(max(d.x, d.y), 0.0);
	float body_ao = 1.0 - smoothstep(-0.08, 0.34, box_d);
	float deep_core = 1.0 - smoothstep(-0.18, 0.14, box_d);
	// Four tight tyre-contact darkening pads near the corners.
	vec2 wq = abs(q) - vec2(0.56, 0.54);
	float wheel_ao = 1.0 - smoothstep(0.06, 0.24, length(wq * vec2(1.35, 0.95)));
	float occ = clamp(body_ao * 0.62 + deep_core * 0.42 + wheel_ao * 0.48, 0.0, 1.0);
	ALBEDO = vec3(0.01, 0.012, 0.016);
	ALPHA = occ * strength * mix(1.0, 0.68, night);
}
"""
static var _contact_shader: Shader
var _contact: MeshInstance3D


static func contact_shader() -> Shader:
	if _contact_shader == null:
		_contact_shader = Shader.new()
		_contact_shader.code = CONTACT_SHADER
	return _contact_shader


func _add_contact_shadow(size: Vector3) -> void:
	var pm := PlaneMesh.new()
	pm.size = Vector2(size.x * 1.24, size.z * 1.16)
	var sm := ShaderMaterial.new()
	sm.shader = contact_shader()
	_contact = MeshInstance3D.new()
	_contact.name = "ContactShadow"
	_contact.mesh = pm
	_contact.material_override = sm
	_contact.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_contact.visibility_range_end = 75.0
	_contact.position = Vector3(0, 0.04, 0)
	add_child(_contact)
	_contact.top_level = true
	_contact.visible = false


func _ground_shadow(dt: float) -> void:
	var up := Vector3.ZERO
	var origin := Vector3.ZERO
	var count := 0
	for i in 4:
		if car.wheel_contact(i):
			var n := car.wheel_contact_normal(i)
			if n.y < 0.56:
				continue
			up += n
			origin += car.wheel_contact_point(i)
			count += 1
	var support := float(count) / 4.0
	if _showroom:
		up = car.global_basis.y
		origin = car.global_transform * Vector3(0, car.wheel_local(0).y - float(car.spec["wheel_r"]), 0)
		count = 1
		support = 1.0
	if count >= 2 or _showroom:
		up = up.normalized()
		origin /= float(count)
		var fwd := -car.global_basis.z
		var flat := fwd.slide(up).normalized()
		if flat.length_squared() > 0.5:
			var distance := (car.global_position - origin).dot(up)
			var foot := car.global_position - up * distance
			var xf := Transform3D(Basis.looking_at(flat, up), foot + up * 0.028)
			_contact.global_transform = xf
	else:
		support = 0.0
	_contact_weight = lerpf(_contact_weight, support, 1.0 - exp(-dt * 15.0))
	_contact.visible = _contact_weight >= 0.02
	var strength := _contact_weight * 0.84
	if _contact.visible and absf(_shadow_strength - strength) > 0.008:
		_shadow_strength = strength
		(_contact.material_override as ShaderMaterial).set_shader_parameter("strength", strength)


func set_showroom() -> void:
	_showroom = true
	paint_mat.set_shader_parameter("showroom", true)
	if flares:
		flares.hide()


static func _wheel_finish(name: String, offroad: bool, model := "") -> Material:
	if name not in ["tyre", "tyre_wall", "disc"]:
		return body_finish(name, model) if model != "" else shared_mat(name)
	var key := name + ("_offroad" if offroad and name == "tyre" else "") + "@" + model
	if not _wheel_mats.has(key):
		var finish := ShaderMaterial.new()
		finish.shader = ROTOR_SHADER if name == "disc" else RUBBER_SHADER
		# Baked tread/sidewall/rotor maps on the wheel's Blender unwrap.
		var textured := VehicleTex.bake(model) != null and VehicleTex.tex("tread_n") != null
		finish.set_shader_parameter("textured", textured)
		if name == "disc":
			finish.set_shader_parameter("rotor_n", VehicleTex.tex("rotor_n"))
			finish.set_shader_parameter("rotor_m", VehicleTex.tex("rotor_m"))
		else:
			finish.set_shader_parameter("sidewall", name == "tyre_wall")
			finish.set_shader_parameter("offroad", offroad and name == "tyre")
			finish.set_shader_parameter("tread_n", VehicleTex.tex("tread_n"))
			finish.set_shader_parameter("tread_m", VehicleTex.tex("tread_m"))
			finish.set_shader_parameter("wall_n", VehicleTex.tex("sidewall_n"))
			finish.set_shader_parameter("wall_m", VehicleTex.tex("sidewall_m"))
			if textured:
				finish.set_shader_parameter("bake_tex", VehicleTex.bake(model))
				finish.set_shader_parameter("ao_strength", 1.0)
		_wheel_mats[key] = finish
	return _wheel_mats[key]


var has_clear_cabin := false
static var _sealed_glass := {}   # body kind -> its traced-cabin glass
var cabin_profile: Dictionary
var driver_seat := Vector3.ZERO


func setup(p_car: Car) -> void:
	car = p_car
	var spec := car.spec
	_add_contact_shadow(spec.get("size", Vector3(2.0, 1.5, 4.6)))
	body = MeshInstance3D.new()
	body.name = "Body"
	add_child(body)
	var mesh := load_mesh(spec["body"])
	body.mesh = mesh
	paint_mat = ShaderMaterial.new()
	paint_mat.shader = PAINT_SHADER
	paint_mat.set_shader_parameter("base_color", spec["paint"])
	# Orange peel + the body's Blender bake (VehicleTex): the colour stays the
	# uniform above, so resprays and liveries work as before.
	var body_bake := VehicleTex.bake(String(spec["body"]))
	paint_mat.set_shader_parameter("peel_n", VehicleTex.tex("paint_n"))
	if body_bake:
		paint_mat.set_shader_parameter("bake_tex", body_bake)
		paint_mat.set_shader_parameter("ao_strength", 1.0)
	if float(spec["size"].y) > 1.70:
		paint_mat.set_shader_parameter("metallic", 0.19)
		paint_mat.set_shader_parameter("roughness", 0.39)
		paint_mat.set_shader_parameter("gloss", 0.64)
		paint_mat.set_shader_parameter("flake", 0.3)
		_road_film = 0.12 if car.role != "display" else 0.0
	var paint2_base := StandardMaterial3D.new()
	paint2_base.albedo_color = spec.get("paint2", Color(0.9, 0.9, 0.9))
	paint2_base.roughness = 0.35
	paint2_base.metallic = 0.1
	paint2_base.clearcoat_enabled = true
	paint2_base.clearcoat = 0.6
	var paint2: Material = paint2_base
	if body_bake:
		# (Its own material: each car's second colour differs.)
		paint2 = VehicleTex.make_surface("paint2", paint2_base, String(spec["body"]))
		paint2.set_shader_parameter("detail_n", VehicleTex.tex("paint_n"))
		paint2.set_shader_parameter("detail_scale", 8.3)
		paint2.set_shader_parameter("normal_depth", 0.06)
	head_mat = ShaderMaterial.new()
	head_mat.shader = LENS_SHADER
	head_mat.set_shader_parameter("albedo", Color(0.95, 0.95, 0.9))
	head_mat.set_shader_parameter("emission_color", Color(1.0, 0.95, 0.85))
	head_mat.set_shader_parameter("energy", 0.16)
	tail_mat = ShaderMaterial.new()
	tail_mat.shader = LENS_SHADER
	tail_mat.set_shader_parameter("albedo", Color(0.5, 0.02, 0.02))
	tail_mat.set_shader_parameter("emission_color", Color(1.0, 0.04, 0.02))
	tail_mat.set_shader_parameter("energy", 0.0)
	var hs: Vector3 = (spec.get("size", Vector3(1.8, 1.5, 4.6)) as Vector3) * 0.5
	paint_mat.set_shader_parameter("half_size", hs)
	if mesh:
		for i in mesh.get_surface_count():
			var src := mesh.surface_get_material(i)
			var n := src.resource_name if src else ""
			if n == "glass_clear" and SEALED_CAB.has(String(spec["body"])):
				n = "glass"
			has_clear_cabin = has_clear_cabin or n == "glass_clear"
			var m: Material
			match n:
				"paint": m = paint_mat
				"paint2": m = paint2
				"seam":
					if seam_mat == null:
						seam_mat = StandardMaterial3D.new()
						seam_mat.albedo_color = seam_colour(spec["paint"])
						seam_mat.roughness = 0.7
					m = seam_mat
				"lamp_head": m = head_mat
				"lamp_tail": m = tail_mat
				"lamp_rev":
					if _reverse_mat == null:
						_reverse_mat = ShaderMaterial.new()
						_reverse_mat.shader = REVERSE_SHADER
					m = _reverse_mat
				"beacon_red", "beacon_blue":
					if beacon_mat == null:
						beacon_mat = ShaderMaterial.new()
						beacon_mat.shader = BEACON_SHADER
					m = beacon_mat
				_: m = body_finish(n, String(spec["body"]))
			body.set_surface_override_material(i, m)
		if not has_clear_cabin and mesh:
			# Sealed shells (no modelled cabin): the glass traces one
			# (fake_cabin.gdshaderinc) instead of showing the paint behind it.
			# One material per body kind (bounds differ), shared by its cars.
			for i in mesh.get_surface_count():
				var gm := body.get_surface_override_material(i) as ShaderMaterial
				if gm and gm.shader == GLASS_SHADER:
					var key := String(spec["body"])
					if not _sealed_glass.has(key):
						var sg := gm.duplicate() as ShaderMaterial
						var bb := mesh.get_aabb()
						var lim: Array = SEALED_CAB.get(key, [bb.position, bb.end])
						sg.set_shader_parameter("sealed", true)
						sg.set_shader_parameter("body_min", lim[0])
						sg.set_shader_parameter("body_max", lim[1])
						_sealed_glass[key] = sg
					body.set_surface_override_material(i, _sealed_glass[key])
	# (WorldState's VehicleAccess door/seat profile: NEVER STOP has no
	# on-foot entry, so only a plain seat estimate from the body size.)
	var dims: Vector3 = spec["size"]
	driver_seat = Vector3(minf(dims.x * 0.23, dims.x * 0.5 - 0.42), dims.y * 0.30, -dims.z * 0.11)
	cabin_profile = {"seat": driver_seat}
	# Wheels.
	var wheel_style := String(spec.get("wheel", "five"))
	var wmesh := load_mesh("wheel_" + wheel_style)
	var wr: float = spec["wheel_r"]
	for i in 4:
		var pivot := Node3D.new()
		pivot.name = "Wheel%d" % i
		add_child(pivot)
		var spin := Node3D.new()
		pivot.add_child(spin)
		var wm := MeshInstance3D.new()
		wm.mesh = wmesh
		# Mesh: radius 1, tyre 0.44 wide along X.
		wm.scale = Vector3(float(spec.get("tyre_w", 0.26)) / 0.44, wr, wr)
		if wmesh:
			for s in wmesh.get_surface_count():
				var src := wmesh.surface_get_material(s)
				wm.set_surface_override_material(s, _wheel_finish(src.resource_name if src else "tyre", wheel_style == "offroad", "wheel_" + wheel_style))
		# Left wheels face outward the other way.
		if i % 2 == 0:
			wm.rotation.y = PI
		spin.add_child(wm)
		# Brake caliper: on the steering pivot, not the spinning wheel.
		var cal := MeshInstance3D.new()
		cal.name = "Caliper"
		cal.mesh = _caliper_mesh()
		var painted_caliper := spec.get("caliper", wheel_style not in ["steel", "offroad"]) as bool
		cal.material_override = shared_mat("caliper") if painted_caliper else shared_mat("trim")
		var sx := -1.0 if i % 2 == 0 else 1.0
		var rr := wr * 0.53
		# Behind the axle (front wheels) / ahead of it (rear), at about 10 o'clock.
		var ang := deg_to_rad(35.0)
		var zs := 1.0 if i < 2 else -1.0
		cal.position = Vector3(sx * float(spec.get("tyre_w", 0.26)) * 0.25, rr * cos(ang), zs * rr * sin(ang))
		cal.rotation.x = -zs * ang
		cal.scale = Vector3.ONE * wr / 0.33
		pivot.add_child(cal)
		wheels.append(pivot)
		_spins.append(spin)
	if beacon_mat:
		beacon_mat.set_shader_parameter("phase", randf())
	lamp_pos = lamp_spots(spec["body"], mesh)
	_make_flares()
	_build_mods()
	car.part_lost.connect(detach)
	car.repaired.connect(reset_dents)
	car.repaired.connect(refresh_damage)
	car.damaged.connect(_on_damaged)
	if auto_dent:
		car.impact.connect(_auto_dent)
	if car.role != "player" and car.role != "display":
		_use_shadow_proxy.call_deferred()


## Shadows (perf pass 2026-12): every car used to cast its full body (~43k
## triangles on the WorldState meshes) and four 4k-triangle wheels into the
## sun's shadow map – a million primitives and ~240 draws in a busy chase,
## for shadows that read as a dark rounded block under a car at chase-camera
## distance. Other cars now cast from a two-box proxy (lower body + cabin,
## 24 triangles); your own car keeps its exact shadow.
static var _proxy_cache := {}
var shadow_proxy: MeshInstance3D


func _use_shadow_proxy() -> void:
	if shadow_proxy or not is_inside_tree():
		return
	_shadows_off(self)
	var spec := car.spec
	var size: Vector3 = spec.get("size", Vector3(1.8, 1.4, 4.5))
	var ride := float(spec.get("ride", 0.16))
	var key := "%.2f_%.2f_%.2f_%.2f" % [size.x, size.y, size.z, ride]
	if not _proxy_cache.has(key):
		_proxy_cache[key] = _proxy_mesh(size, ride)
	shadow_proxy = MeshInstance3D.new()
	shadow_proxy.name = "ShadowProxy"
	shadow_proxy.mesh = _proxy_cache[key]
	shadow_proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	add_child(shadow_proxy)


## Everything under `n` stops casting (the proxy casts instead). Parts added
## later (debris, decals, mods) are created without shadows or are tiny.
static func _shadows_off(n: Node) -> void:
	for c in n.find_children("*", "GeometryInstance3D", true, false):
		(c as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


static func _proxy_mesh(size: Vector3, ride: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var hw := size.x * 0.48
	var hl := size.z * 0.48
	var y0 := ride + 0.05
	var y1 := ride + size.y * 0.55
	var y2 := ride + size.y * 0.97
	_box(st, Vector3(-hw, y0, -hl), Vector3(hw, y1, hl))
	_box(st, Vector3(-hw * 0.84, y1, -hl * 0.38), Vector3(hw * 0.84, y2, hl * 0.62))
	var m := st.commit()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.surface_set_material(0, mat)
	return m


static func _box(st: SurfaceTool, a: Vector3, b: Vector3) -> void:
	var c := [Vector3(a.x, a.y, a.z), Vector3(b.x, a.y, a.z), Vector3(b.x, b.y, a.z), Vector3(a.x, b.y, a.z),
		Vector3(a.x, a.y, b.z), Vector3(b.x, a.y, b.z), Vector3(b.x, b.y, b.z), Vector3(a.x, b.y, b.z)]
	for f in [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [3, 7, 6, 2], [0, 4, 7, 3], [1, 2, 6, 5]]:
		st.add_vertex(c[f[0]]); st.add_vertex(c[f[1]]); st.add_vertex(c[f[2]])
		st.add_vertex(c[f[0]]); st.add_vertex(c[f[2]]); st.add_vertex(c[f[3]])


## Localised deformation from the impact itself: depth and spread grow with
## the velocity change (which already carries both cars' masses), a parking
## nudge leaves only paint marks, a rollover dents the roof it landed on.
func _auto_dent(strength: float, at: Vector3, n: Vector3, _other: Object) -> void:
	if strength < 3.2 or _showroom or body == null or body.mesh == null:
		return
	var depth := clampf((strength - 3.2) / 55.0, 0.02, 0.26)
	var radius := clampf(0.55 + strength / 30.0, 0.6, 1.35)
	var path := String(car.spec["body"]) if car != null else ""
	if path != "" and not _dent_cache.has(path):
		# First impact on an uncached vehicle model: build vertex/triangle/part
		# spatial indices off-thread so physics never stalls 100+ ms mid-crash.
		var local_at := body.to_local(at)
		var local_dir := (body.global_basis.inverse() * -n).normalized()
		warm_dent_cache_async(path, load_mesh(path), func():
			if is_inside_tree() and is_instance_valid(body):
				dent(body.to_global(local_at), body.global_basis * local_dir, depth, radius))
		return
	dent(at, -n, depth, radius)


func paint_colour() -> Color:
	return paint_mat.get_shader_parameter("base_color") if paint_mat else Color.GRAY


func _on_damaged(kind: String, _what: Variant, _at: Vector3) -> void:
	if kind in ["glass", "lamp", "scrape", "roof"]:
		Prof.begin("visual_refresh_damage")
		refresh_damage()
		Prof.end("visual_refresh_damage")


## Car damage state → materials: scratches / paint transfer, glass cracks,
## smashed lamps (and their night glow and beam).
func refresh_damage() -> void:
	if car == null or paint_mat == null:
		return
	var sc: Dictionary = car.scuff
	paint_mat.set_shader_parameter("scuff", Vector4(sc["front"], sc["rear"], sc["left"], sc["right"]))
	var on := Vector4.ZERO
	var keys := ["front", "rear", "left", "right"]
	var names := ["tr_front", "tr_rear", "tr_left", "tr_right"]
	for i in 4:
		if car.transfer.has(keys[i]):
			on[i] = 1.0
			paint_mat.set_shader_parameter(names[i], car.transfer[keys[i]])
	paint_mat.set_shader_parameter("transfer_on", on)
	var g: Dictionary = car.glass
	var cr := Vector4(g["front"], g["rear"], g["left"], g["right"])
	if cr.length() > 0.001 and _glass_mats.is_empty() and body and body.mesh:
		# (Glass materials are shared by every car of a kind: crack a copy.)
		for i in body.mesh.get_surface_count():
			var m := body.get_surface_override_material(i)
			if m is ShaderMaterial and (m as ShaderMaterial).shader and String((m as ShaderMaterial).shader.resource_path).contains("car_glass"):
				var mine := (m as ShaderMaterial).duplicate() as ShaderMaterial
				mine.set_shader_parameter("half_size", (car.spec["size"] as Vector3) * 0.5)
				body.set_surface_override_material(i, mine)
				_glass_mats.append(mine)
	for gm in _glass_mats:
		gm.set_shader_parameter("crack", cr)
	var ok: Dictionary = car.lamps_ok
	head_mat.set_shader_parameter("broken_l", 0.0 if ok["head_l"] else 1.0)
	head_mat.set_shader_parameter("broken_r", 0.0 if ok["head_r"] else 1.0)
	tail_mat.set_shader_parameter("broken_l", 0.0 if ok["tail_l"] else 1.0)
	tail_mat.set_shader_parameter("broken_r", 0.0 if ok["tail_r"] else 1.0)
	var heads := (1 if ok["head_l"] else 0) + (1 if ok["head_r"] else 0)
	var new_ok := heads / 2.0
	var sig := "%d%d%d%d" % [int(ok["head_l"]), int(ok["head_r"]), int(ok["tail_l"]), int(ok["tail_r"])]
	_heads_ok = new_ok
	if sig != _lamp_sig:
		_lamp_sig = sig
		if flares:
			flares.queue_free()
			flares = null
		_make_flares()


var _lamp_sig := "1111"


## Dents, lost panels: everything visual that has to come back with a saved car.
func visual_state() -> Dictionary:
	return {"dents": dent_log.map(func(d): return [d[0].x, d[0].y, d[0].z, d[1].x, d[1].y, d[1].z, d[2], d[3]]), "lost": _lost.keys()}


func apply_visual_state(d: Dictionary) -> void:
	for e in d.get("dents", []):
		if (e as Array).size() < 8:
			continue
		var c := Vector3(e[0], e[1], e[2])
		var dir := Vector3(e[3], e[4], e[5])
		_dent_local(c, dir, float(e[6]), float(e[7]))
		dent_log.append([c, dir, float(e[6]), float(e[7])])
	for part in d.get("lost", []):
		if not _lost.has(part):
			_lost[part] = true
	if not (d.get("lost", []) as Array).is_empty():
		_ensure_copy()
		_rebuild()
		for part in d.get("lost", []):
			if not String(part).begins_with("plate"):
				_spawn_internals(String(part))
	refresh_damage()


static var _cal_mesh: ArrayMesh
static func _caliper_mesh() -> Mesh:
	if _cal_mesh == null:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		_add_box(st, Vector3(0.065, 0.050, 0.129), Vector3.ZERO)
		_add_box(st, Vector3(0.079, 0.042, 0.090), Vector3(0, -0.020, 0))
		_add_box(st, Vector3(0.053, 0.027, 0.021), Vector3(0, 0.021, 0.074))
		_add_box(st, Vector3(0.053, 0.027, 0.021), Vector3(0, 0.021, -0.074))
		_cal_mesh = st.commit()
	return _cal_mesh


func set_paint(c: Color) -> void:
	paint_mat.set_shader_parameter("base_color", c)
	if seam_mat:
		seam_mat.albedo_color = seam_colour(c)


## Where the head and tail lamps are (body-local, one point per side), read
## once per body from the vertices of its lamp_head / lamp_tail surfaces.
static func lamp_spots(body_name: String, mesh: Mesh) -> Dictionary:
	if _lamp_cache.has(body_name):
		return _lamp_cache[body_name]
	var out := {"head": [], "tail": []}
	if mesh:
		for i in mesh.get_surface_count():
			var src := mesh.surface_get_material(i)
			var n := src.resource_name if src else ""
			var key := "head" if n == "lamp_head" else ("tail" if n == "lamp_tail" else "")
			if key == "":
				continue
			var v: PackedVector3Array = mesh.surface_get_arrays(i)[Mesh.ARRAY_VERTEX]
			for side in [-1.0, 1.0]:
				var sum := Vector3.ZERO
				var cnt := 0
				var end := INF if key == "head" else -INF
				for q in v:
					if q.x * side > 0.05:
						sum += q
						cnt += 1
						end = minf(end, q.z) if key == "head" else maxf(end, q.z)
				if cnt > 0:
					var c := sum / cnt
					out[key].append(Vector3(c.x, c.y, end))
	_lamp_cache[body_name] = out
	return out


## Night glows on every lamp: one mesh, one draw call (see lamp_flare.gdshader).
func _make_flares() -> void:
	if _flare_mat == null:
		_flare_mat = ShaderMaterial.new()
		_flare_mat.shader = FLARE_SHADER
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	var lamps_list := []
	var ok: Dictionary = car.lamps_ok if car else {}
	for p in lamp_pos["head"]:
		if ok.get("head_l" if p.x < 0.0 else "head_r", true):
			lamps_list.append([dented_point(p), Vector3.FORWARD, Color(1.0, 0.93, 0.8, 1.0), 1.15])
	for p in lamp_pos["tail"]:
		if ok.get("tail_l" if p.x < 0.0 else "tail_r", true):
			lamps_list.append([dented_point(p), Vector3.BACK, Color(1.0, 0.08, 0.05, 0.55), 0.7])
	if lamps_list.is_empty():
		return
	for l in lamps_list:
		var b := verts.size()
		var h: float = l[3] * 0.5
		for c in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
			verts.append(l[0])
			norms.append(l[1])
			cols.append(l[2])
			uvs.append((c + Vector2.ONE) * 0.5)
			uv2s.append(c * h)
		idx.append_array([b, b + 1, b + 2, b, b + 2, b + 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	am.custom_aabb = AABB(Vector3(-3, -2, -5), Vector3(6, 5, 10))
	flares = MeshInstance3D.new()
	flares.name = "LampGlow"
	flares.mesh = am
	flares.material_override = _flare_mat
	flares.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(flares)


## One dipped low beam keeps Mobile's light budget constant. Its pitch,
## falloff and range concentrate spill near the road.
func enable_headlights(_shadows := false) -> void:
	if not head_lights.is_empty() or lamp_pos["head"].is_empty():
		return
	var heads: Array = lamp_pos["head"]
	var mid := Vector3.ZERO
	for p: Vector3 in heads:
		mid += p
	mid /= float(heads.size())
	var main := SpotLight3D.new()
	main.name = "Headlight"
	main.light_color = Color(0.95, 0.96, 1.0)
	main.spot_range = 85.0
	main.spot_angle = 38.0
	main.spot_angle_attenuation = 1.05
	main.spot_attenuation = 1.0
	main.light_specular = 0.72
	main.position = Vector3(0.0, mid.y, mid.z - 0.54)
	main.rotation = Vector3(deg_to_rad(-7.0), 0.0, 0.0)
	main.light_energy = 0.0
	main.shadow_enabled = false
	main.visible = false
	add_child(main)
	head_lights.append(main)
	if not lamp_pos["tail"].is_empty():
		var tail := Vector3.ZERO
		for p: Vector3 in lamp_pos["tail"]:
			tail += p
		tail /= float(lamp_pos["tail"].size())
		_brake_light = OmniLight3D.new()
		_brake_light.name = "BrakeSpill"
		_brake_light.position = Vector3(0, tail.y * 0.72, tail.z + 0.40)
		_brake_light.light_color = Color(1.0, 0.09, 0.035)
		_brake_light.omni_range = 3.4
		_brake_light.omni_attenuation = 1.35
		_brake_light.light_specular = 0.35
		_brake_light.visible = false
		add_child(_brake_light)
		if _reverse_mat == null:
			return
		_reverse_light = SpotLight3D.new()
		_reverse_light.name = "ReverseSpill"
		_reverse_light.light_color = Color(0.84, 0.91, 1.0)
		_reverse_light.spot_range = 7.0
		_reverse_light.spot_angle = 52.0
		_reverse_light.spot_angle_attenuation = 1.6
		_reverse_light.light_specular = 0.18
		_reverse_light.position = Vector3(0, tail.y, tail.z + 0.28)
		_reverse_light.rotation = Vector3(deg_to_rad(-12), PI, 0)
		_reverse_light.visible = false
		add_child(_reverse_light)


func set_siren(on: bool) -> void:
	siren_on = on
	if beacon_mat:
		beacon_mat.set_shader_parameter("on", 1.0 if on else 0.0)


## A real light pair for the nearest few police (the director hands them out).
func set_beacon_lights(on: bool) -> void:
	if on and beacon_light_a == null:
		beacon_light_a = _beacon_light(Color(1.0, 0.1, 0.08), -0.5)
		beacon_light_b = _beacon_light(Color(0.15, 0.3, 1.0), 0.5)
	if beacon_light_a:
		beacon_light_a.visible = on
		beacon_light_b.visible = on


func _beacon_light(c: Color, x: float) -> OmniLight3D:
	var l := OmniLight3D.new()
	l.light_color = c
	l.omni_range = 9.0
	l.light_energy = 0.0
	l.shadow_enabled = false
	var s: Vector3 = car.spec["size"]
	l.position = Vector3(x, s.y + car.spec["ride"] + 0.25, 0.0)
	add_child(l)
	return l


func _process(dt: float) -> void:
	if car == null:
		return
	if _contact:
		_ground_shadow(dt)
	_t += dt
	_dent_cooldown -= dt
	if _dent_task != -1:
		_poll_dent()
	if not _detach_jobs.is_empty():
		_poll_detach()
	if _kit_task != -1 or not _kit_pending.is_empty():
		KitDamage.poll(self)
	_tick_debris(dt, get_viewport().get_camera_3d())
	for i in 4:
		var p := wheels[i]
		p.position = car.wheel_local(i)
		if i < 2:
			p.rotation.y = -car.wheel_steering(i)
		_spins[i].rotation.x = -car.wheel_spin[i]
	# Subtle chassis weight-transfer pitch & roll (dive on braking, squat on
	# acceleration, lean in high-speed corners) while keeping wheels planted.
	var flex_on := not _showroom and _access_nodes == null and not (car.park_lock and not car.occupied)
	var bp := car.body_pitch if flex_on else 0.0
	var br := car.body_roll if flex_on else 0.0
	if body:
		body.rotation = Vector3(bp, 0.0, br)
	if flares:
		flares.rotation = Vector3(bp, 0.0, br)
	if _mods:
		_mods.rotation = Vector3(bp, 0.0, br)
		if not _showroom:
			KitDamage.react(self, dt)
	_nitro_flames(dt, bp, br)
	for f: Node3D in _frames:
		if is_instance_valid(f):
			f.rotation = Vector3(bp, 0.0, br)
	# Running lights, service brake and reverse are separate circuits.
	var rise := 1.0 - exp(-dt * 30.0)
	_brake_level = lerpf(_brake_level, 1.0 if car.brake_lamps else 0.0, rise)
	_reverse_level = lerpf(_reverse_level, 1.0 if car.reverse_gear else 0.0, rise)
	var switched_off := _showroom or car.disabled or (car.park_lock and not car.occupied)
	var night_lights := 0.0 if switched_off else lamps
	if flares:
		flares.visible = not switched_off
	var te := night_lights * 0.81 + _brake_level * 2.55
	var he := 0.16 + night_lights * 4.0
	if absf(te - _tail_e) > 0.005:
		_tail_e = te
		tail_mat.set_shader_parameter("energy", te)
	if absf(he - _head_e) > 0.005:
		_head_e = he
		head_mat.set_shader_parameter("energy", he)
	if _reverse_mat:
		_reverse_mat.set_shader_parameter("reverse_level", _reverse_level * 2.9)
	if _brake_light:
		_brake_light.visible = not switched_off and _brake_level > 0.04 and night_lights > 0.08
		_brake_light.light_energy = 1.05 * _brake_level * night_lights
	if _reverse_light:
		_reverse_light.visible = _reverse_level > 0.025 and night_lights > 0.08
		_reverse_light.light_energy = _reverse_level * night_lights * 3.1
	if car.occupied and not _showroom:
		var wet := visible_wetness
		_road_film = minf(0.46, _road_film + dt * smoothstep(5.0, 22.0, car.speed) * wet * 0.008)
	if absf(_visible_film - _road_film) > 0.013:
		_visible_film = _road_film
		paint_mat.set_shader_parameter("road_film", _visible_film)
	if not head_lights.is_empty():
		var on := night_lights > 0.05
		head_lights[0].visible = on and _heads_ok > 0.0
		head_lights[0].light_energy = 19.0 * night_lights * (1.0 if _heads_ok > 0.99 else 0.55)
		if head_lights.size() > 1:
			head_lights[1].visible = on
			head_lights[1].light_energy = 3.0 * night_lights
	if beacon_light_a and beacon_light_a.visible:
		var ph := fmod(_t * 2.6, 1.0)
		var a := 1.0 if ph < 0.5 else 0.0
		var flick := 0.6 + 0.4 * sin(_t * 40.0)
		beacon_light_a.light_energy = 3.0 * a * flick
		beacon_light_b.light_energy = 3.0 * (1.0 - a) * flick
	# Damage tint: dirt and scorch build with damage.
	var d := 1.0 - car.health
	if absf(d - dirt) > 0.02:
		dirt = d
		paint_mat.set_shader_parameter("dirt", d)


## Dents the body around `world_at`, pushing along `dir` (world), by
## `amount` metres at the centre, falling off over `radius`.
## NEVER STOP dent budget (next-gen perf pass): a dent re-uploads the whole
## body mesh, and a heat-8 pile-up asks for dozens a second. Other cars dent
## only when you could see it (in view, or within 25 m), within 80 m, one
## per physics frame across the city, and never on a model whose dent data
## isn't built yet (built off-thread instead; your own car always dents).
static var _dent_frame := -1


## Fade the whole car out (0 = solid .. 1 = gone) when the chase camera's
## lens is inside or right against it.
var _lens_fade := 0.0


func set_lens_fade(f: float) -> void:
	if absf(f - _lens_fade) < 0.01 and not (f == 0.0 and _lens_fade != 0.0):
		return
	_lens_fade = f
	for gi in find_children("*", "GeometryInstance3D", true, false):
		(gi as GeometryInstance3D).transparency = clampf(f * 0.92, 0.0, 0.92) if f < 0.999 else 1.0


func dent(world_at: Vector3, dir: Vector3, amount: float, radius := 0.9) -> void:
	if body == null or body.mesh == null or _dent_cooldown > 0.0:
		return
	if car != null and car.role != "player":
		var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
		if cam:
			var dist := cam.global_position.distance_to(world_at)
			if dist > 80.0 or (dist > 25.0 and not cam.is_position_in_frustum(world_at)):
				return
		if Engine.get_physics_frames() == _dent_frame:
			return
		var path := String(car.spec["body"])
		if not _deformed and not _dent_cache.has(path):
			warm_dent_cache_async(path, load_mesh(path))
			return
		_dent_frame = Engine.get_physics_frames()
	elif car != null and not _deformed and not _dent_cache.has(String(car.spec["body"])):
		# Your car: never skip the dent – it lands once the data is ready.
		var p2 := String(car.spec["body"])
		warm_dent_cache_async(p2, load_mesh(p2), dent.bind(world_at, dir, amount, radius))
		return
	_dent_cooldown = 0.12
	var inv := body.global_transform.affine_inverse()
	var c := inv * world_at
	var d := (inv.basis * dir).normalized()
	_dent_async(c, d, amount, radius)
	if dent_log.size() >= DENT_LOG_MAX:
		dent_log.remove_at(0)
	dent_log.append([c, d, amount, radius])


func _dent_local(c: Vector3, d: Vector3, amount: float, radius: float) -> void:
	if body == null or body.mesh == null:
		return
	Prof.begin("dent")
	_ensure_copy()
	_dent_apply(_dent_compute(_dent_job([[c, d, amount, radius]])))
	Prof.end("dent")
	_shove_mods(c, d, amount, radius)


## Gameplay dents (perf pass 2026-12): the vertex work (~15–20 ms of GDScript
## on a 43k-triangle body – the hitch in every pile-up) runs on a worker
## thread over private copies of the touched arrays; this frame only queues
## it, and _poll_dent() swaps the finished arrays in and rebuilds the mesh
## (~1.5 ms). Dents arriving meanwhile wait and go together in the next job.
var _dent_task := -1
var _dent_pending: Array = []
var _dent_running: Dictionary = {}
var _dent_gen := 0


func _dent_async(c: Vector3, d: Vector3, amount: float, radius: float) -> void:
	_ensure_copy()
	_dent_pending.append([c, d, amount, radius])
	_shove_mods(c, d, amount, radius)
	if _dent_task == -1:
		_start_dent_job()


func _start_dent_job() -> void:
	if _dent_pending.is_empty() or not _deformed:
		return
	var job := _dent_job(_dent_pending)
	_dent_pending = []
	job["gen"] = _dent_gen
	_dent_running = job
	_dent_task = WorkerThreadPool.add_task(_dent_compute_into.bind(job), false, "car dent")


static func _dent_compute_into(job: Dictionary) -> void:
	job["result"] = _dent_compute(job)


func _poll_dent() -> void:
	if _dent_task == -1 or not WorkerThreadPool.is_task_completed(_dent_task):
		return
	WorkerThreadPool.wait_for_task_completion(_dent_task)
	_dent_task = -1
	var job := _dent_running
	_dent_running = {}
	if int(job.get("gen", -1)) == _dent_gen and _deformed and job.has("result"):
		Prof.begin("dent_apply")
		_dent_apply(job["result"])
		Prof.end("dent_apply")
	_start_dent_job()


func _finish_dent_task() -> void:
	KitDamage.finish(self)
	for job: Dictionary in _detach_jobs:
		WorkerThreadPool.wait_for_task_completion(int(job["task"]))
	_detach_jobs.clear()
	if _dent_task != -1:
		WorkerThreadPool.wait_for_task_completion(_dent_task)
		_dent_task = -1
		_dent_running = {}


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_finish_dent_task()


## Everything one dent pass needs, as values the worker can own: current
## vertex / normal arrays (copied on write) and the shared, read-only rest
## data of the body model.
func _dent_job(dents: Array) -> Dictionary:
	var surfs: Array = []
	for s in _arrays.size():
		var arr: Array = _arrays[s]
		surfs.append({
			"v": arr[Mesh.ARRAY_VERTEX], "n": arr[Mesh.ARRAY_NORMAL],
			"rest": _rest[s], "cells": _cells[s], "idx": _rest_idx[s],
			"vtris": _vtris[s] if s < _vtris.size() else [],
			"kind": _surf_kinds[s] if s < _surf_kinds.size() else "",
			"vb": _vdata[s] if s < _vdata.size() else PackedByteArray()})
	return {"dents": dents.duplicate(), "surfs": surfs, "size": car.spec["size"], "aabb": body.mesh.get_aabb()}


## {surface index: [vertices, normals]} for the surfaces that moved.
static func _dent_compute(job: Dictionary) -> Dictionary:
	var out := {}
	var size: Vector3 = job["size"]
	var aabb: AABB = job["aabb"]
	var body_center := Vector3(0.0, aabb.position.y + aabb.size.y * 0.45, aabb.get_center().z)
	var surfs: Array = job["surfs"]
	var moved_all := {}   # surface -> {vertex: true} over every dent of the job
	for dent: Array in job["dents"]:
		var c: Vector3 = dent[0]
		var d: Vector3 = dent[1]
		var amount: float = dent[2]
		var radius: float = dent[3]
		var r2 := radius * radius
		# (vertices are indexed by their rest positions in 0.5 m cells)
		var reach := radius + 0.36
		var lo := Vector3i(((c - Vector3.ONE * reach) / DENT_CELL).floor())
		var hi := Vector3i(((c + Vector3.ONE * reach) / DENT_CELL).floor())
		for s in surfs.size():
			var sf: Dictionary = surfs[s]
			# (Packed arrays are shared by reference: the car's own array is
			# never written here – the first write copies it, and the copy is
			# swapped in on the main thread by _dent_apply.)
			var v: PackedVector3Array = out[s][0] if out.has(s) else sf["v"]
			var own := out.has(s)
			var rest: PackedVector3Array = sf["rest"]
			var cells: Dictionary = sf["cells"]
			var skind: String = sf["kind"]
			var is_brittle := skind in ["glass", "glass_clear"]
			var is_interior := skind in ["interior", "headliner"]
			var surf_scale := 0.22 if is_brittle else (0.30 if is_interior else 1.0)
			var max_off := 0.055 if is_brittle else (0.09 if is_interior else 0.28)
			var hit := false
			var moved := {}
			for cx in range(lo.x, hi.x + 1):
				for cy in range(lo.y, hi.y + 1):
					for cz in range(lo.z, hi.z + 1):
						var ids = cells.get(Vector3i(cx, cy, cz))
						if ids == null:
							continue
						for i: int in (ids as PackedInt32Array):
							var r0 := rest[i]
							var dd := r0.distance_squared_to(c)
							if dd < r2:
								var f := 1.0 - dd / r2
								var f2 := f * f
								# Ensure impacts always crumple inward into the chassis,
								# never pulling spikes outward or distorting pillars.
								var inward := (body_center - r0)
								if inward.length_squared() > 0.0001:
									inward = inward.normalized()
								var push_dir := d
								if push_dir.dot(inward) < 0.15:
									push_dir = push_dir.lerp(inward, 0.65).normalized()
								var ny := (r0.y - aabb.position.y) / maxf(aabb.size.y, 0.01)
								var pillar_k := 0.58 if (ny > 0.68 and d.y > -0.45 and not is_brittle) else 1.0
								var disp := amount * f2 * surf_scale * pillar_k
								# Subtle deterministic sheet-metal crease buckling on outer panels.
								var crease := 0.0
								if not is_brittle and not is_interior:
									var hval := sin(r0.x * 29.0 + r0.z * 23.0 + r0.y * 37.0)
									crease = hval * amount * f * (1.0 - f) * 0.22
								var np := v[i] + push_dir * (disp + crease)
								var off := np - r0
								var off_len := off.length()
								if off_len > max_off:
									np = r0 + off * (max_off / off_len)
								# Keep deformed vertices strictly inside chassis silhouette bounds.
								np.x = clampf(np.x, -size.x * 0.5, size.x * 0.5)
								np.y = maxf(np.y, aabb.position.y - 0.02)
								if not own:
									v = v.duplicate()
									own = true
								v[i] = np
								moved[i] = true
								hit = true
			if hit:
				var ma: Dictionary = moved_all.get(s, {})
				ma.merge(moved)
				moved_all[s] = ma
				var nrm = out[s][1] if out.has(s) else sf["n"]
				var idx: PackedInt32Array = sf["idx"]
				if not is_brittle and nrm != null and idx.size() >= 3:
					nrm = _recompute_normals(v, idx, nrm as PackedVector3Array, moved, sf["vtris"])
				out[s] = [v, nrm]
	# The new vertex streams, for patching the car's mesh in place.
	for s: int in out:
		var vb: PackedByteArray = (surfs[s] as Dictionary).get("vb", PackedByteArray())
		out[s].append(_patch_stream(vb, out[s][0], out[s][1], moved_all.get(s, {})))
	return out


func _dent_apply(res: Dictionary) -> void:
	if res.is_empty():
		return
	var patch := _own_mesh != null and body.mesh == _own_mesh and _own_lost_n == _lost.size()
	for s: int in res:
		if s >= _arrays.size():
			continue
		var arr: Array = _arrays[s]
		arr[Mesh.ARRAY_VERTEX] = res[s][0]
		if res[s][1] != null:
			arr[Mesh.ARRAY_NORMAL] = res[s][1]
		var b: PackedByteArray = res[s][2] if (res[s] as Array).size() > 2 else PackedByteArray()
		if s < _vdata.size():
			_vdata[s] = b
		if b.is_empty():
			patch = false
	if patch:
		for s: int in res:
			if s < _arrays.size():
				_own_mesh.surface_update_vertex_region(s, 0, res[s][2])
		return
	_rebuild()


func _shove_mods(c: Vector3, d: Vector3, amount: float, radius: float) -> void:
	# Bolt-on kit is wrapped to the body (owner 2026-12-09): every piece's
	# vertices take the same dent as the panel under them (KitDamage), so a
	# crushed nose bends the ram bar and plating with it instead of sliding
	# the whole piece in. Exhaust tips and lamp glows ride the dent too.
	if body == null or body.mesh == null:
		return
	var aabb := body.mesh.get_aabb()
	if _mods:
		for ch in _mods.get_children():
			var mi := ch as MeshInstance3D
			if mi and mi.visible and mi.mesh:
				KitDamage.bend(self, mi, c, d, amount, radius)
	_follow_dent(c, d, amount, radius, aabb)


## Points that ride on the body's dents (body space): exhaust tips (NOS
## flames) and lamp centres (glows, the headlight beam). rest -> offset.
var _pt_off := {}


func _follow_dent(c: Vector3, d: Vector3, amount: float, radius: float, aabb: AABB) -> void:
	var pts: Array = []
	pts.append_array(lamp_pos.get("head", []))
	pts.append_array(lamp_pos.get("tail", []))
	var lamps_moved := false
	if car:
		pts.append_array(exhaust_tips(String(car.spec["body"])))
	for p: Vector3 in pts:
		var cur: Vector3 = p + (_pt_off.get(p, Vector3.ZERO) as Vector3)
		var np := KitDamage.dent_point(p, cur, c, d, amount, radius, aabb, car.spec["size"], 1.0)
		if np.distance_squared_to(cur) > 1e-8:
			_pt_off[p] = np - p
			if p in lamp_pos.get("head", []) or p in lamp_pos.get("tail", []):
				lamps_moved = true
	if lamps_moved and flares:
		flares.queue_free()
		flares = null
		_make_flares()
	if not head_lights.is_empty():
		var heads: Array = lamp_pos["head"]
		var mid := Vector3.ZERO
		for p: Vector3 in heads:
			mid += p + (_pt_off.get(p, Vector3.ZERO) as Vector3)
		mid /= float(maxi(heads.size(), 1))
		head_lights[0].position = Vector3(0.0, mid.y, mid.z - 0.54)
	if _flame_root:
		var tips := exhaust_tips(String(car.spec["body"]))
		for i in mini(tips.size(), _flame_root.get_child_count()):
			var pv := _flame_root.get_child(i) as Node3D
			if pv and not pv is Light3D:
				pv.position = (tips[i] as Vector3) + (_pt_off.get(tips[i], Vector3.ZERO) as Vector3) + Vector3(0, 0, 0.02)


func dented_point(p: Vector3) -> Vector3:
	return p + (_pt_off.get(p, Vector3.ZERO) as Vector3)


## Fast localized normal recomputation for dented vertices so crumpled metal
## catches light with realistic creases instead of flat showroom shading.
## Uses prebuilt vertex->triangle adjacency `vtris` when available (O(|moved|)
## instead of scanning all ~50k triangles in GDScript on every impact).
static func _recompute_normals(v: PackedVector3Array, idx: PackedInt32Array, old_nrm: PackedVector3Array, moved: Dictionary, vtris: Array = []) -> PackedVector3Array:
	var nrm := old_nrm.duplicate()
	var accum := {}
	if vtris.size() == 2:
		var off: PackedInt32Array = vtris[0]
		var ids: PackedInt32Array = vtris[1]
		var seen := {}
		for mvi: int in moved:
			if mvi < 0 or mvi + 1 >= off.size():
				continue
			for k in range(off[mvi], off[mvi + 1]):
				var t := ids[k]
				if seen.has(t):
					continue
				seen[t] = true
				var base := t * 3
				var i0 := idx[base]
				var i1 := idx[base + 1]
				var i2 := idx[base + 2]
				var fn := (v[i1] - v[i0]).cross(v[i2] - v[i0])
				if fn.length_squared() < 1e-10:
					continue
				if moved.has(i0):
					accum[i0] = (accum.get(i0, Vector3.ZERO) as Vector3) + fn
				if moved.has(i1):
					accum[i1] = (accum.get(i1, Vector3.ZERO) as Vector3) + fn
				if moved.has(i2):
					accum[i2] = (accum.get(i2, Vector3.ZERO) as Vector3) + fn
	else:
		var tri_count := idx.size() / 3
		for t in tri_count:
			var base := t * 3
			var i0 := idx[base]
			var i1 := idx[base + 1]
			var i2 := idx[base + 2]
			if not (moved.has(i0) or moved.has(i1) or moved.has(i2)):
				continue
			var fn := (v[i1] - v[i0]).cross(v[i2] - v[i0])
			if fn.length_squared() < 1e-10:
				continue
			if moved.has(i0):
				accum[i0] = (accum.get(i0, Vector3.ZERO) as Vector3) + fn
			if moved.has(i1):
				accum[i1] = (accum.get(i1, Vector3.ZERO) as Vector3) + fn
			if moved.has(i2):
				accum[i2] = (accum.get(i2, Vector3.ZERO) as Vector3) + fn
	for vi: int in accum:
		var n: Vector3 = accum[vi]
		if n.length_squared() > 1e-10:
			n = n.normalized()
			if n.dot(old_nrm[vi]) < 0.0:
				n = -n
			nrm[vi] = old_nrm[vi].lerp(n, 0.78).normalized()
	return nrm


func _ensure_copy() -> void:
	if _deformed:
		return
	Prof.begin("vis_ensure_copy")
	_ensure_copy_now()
	Prof.end("vis_ensure_copy")


func _ensure_copy_now() -> void:
	_deformed = true
	var path := String(car.spec["body"])
	var src: Mesh = load_mesh(path)
	_part_tri = part_map(path, src)
	# The body's rest data is shared by every car of that model (built
	# once; warm_dent_cache() does it during loading for your own cars):
	# a dent then only copies the working arrays (native copies).
	var cache: Dictionary = warm_dent_cache(path, src)
	_part_idx = _part_lists(path, cache["idx"], _part_tri)
	_surf_kinds = cache["kinds"]
	for s in (cache["arrays"] as Array).size():
		var arr: Array = (cache["arrays"][s] as Array).duplicate()
		arr[Mesh.ARRAY_VERTEX] = (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
		if arr[Mesh.ARRAY_NORMAL] != null:
			arr[Mesh.ARRAY_NORMAL] = (arr[Mesh.ARRAY_NORMAL] as PackedVector3Array).duplicate()
		_arrays.append(arr)
		_rest.append(cache["rest"][s])
		_rest_idx.append(cache["idx"][s])
		_cells.append(cache["cells"][s])
		_vtris.append(cache["vtris"][s])
		_vdata.append(cache["vdata"][s] if s < (cache.get("vdata", []) as Array).size() else PackedByteArray())
		_lods.append(cache["lods"][s] if s < (cache.get("lods", []) as Array).size() else {})


static var _dent_cache := {}
static var _dent_cache_order: Array[String] = []
const DENT_CACHE_MAX := 5
static var _part_lists_cache := {}
static var _warm_tasks := {}         # path -> task_id
static var _warm_waiters := {}       # path -> Array[Callable]


## Bodies whose dent data stays cached (your car and the police bodies,
## set by Game at the start of a run): evicting the player's body for a few
## traffic cars' meant an ~85 ms rebuild on your next crash.
static var dent_pinned := {}


static func pin_dent_cache(path: String) -> void:
	dent_pinned[path] = true
	warm_dent_cache_async(path)


static func _trim_dent_cache() -> void:
	# At most DENT_CACHE_MAX bodies in all, or the pinned ones plus two
	# (each is ~9 MB; it used to allow DENT_CACHE_MAX on top of the pins).
	var cap := maxi(DENT_CACHE_MAX, dent_pinned.size() + 2)
	var i := 0
	while _dent_cache_order.size() > cap and i < _dent_cache_order.size():
		var k: String = _dent_cache_order[i]
		if dent_pinned.has(k):
			i += 1
			continue
		_dent_cache_order.remove_at(i)
		_dent_cache.erase(k)
		_part_lists_cache.erase(k)


static func warm_dent_cache_async(path: String, src: Mesh = null, on_ready := Callable()) -> void:
	if _dent_cache.has(path):
		if on_ready.is_valid():
			on_ready.call()
		return
	if on_ready.is_valid():
		var w: Array = _warm_waiters.get(path, [])
		w.append(on_ready)
		_warm_waiters[path] = w
	if _warm_tasks.has(path):
		return
	if src == null:
		src = load_mesh(path)
	if src == null:
		return
	# Extract read-only mesh surface arrays on main thread (< 1 ms native copy),
	# then build all spatial/part/triangle indices on WorkerThreadPool.
	var raw_arrays: Array = []
	var raw_kinds: Array = []
	var aabb := src.get_aabb()
	for s in src.get_surface_count():
		raw_arrays.append(src.surface_get_arrays(s))
		var sm := src.surface_get_material(s)
		raw_kinds.append(sm.resource_name if sm else "")
	var task_id := WorkerThreadPool.add_task(func():
		var c := {"arrays": [], "rest": [], "idx": [], "cells": [], "vtris": [], "kinds": [], "vdata": [], "lods": []}
		var pm_all: Array = []
		for s in raw_arrays.size():
			var arr: Array = raw_arrays[s]
			# (Read-only: packed arrays are copy-on-write, so these share the
			# surface arrays' memory instead of copying it.)
			var rv: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var ridx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			var skind: String = raw_kinds[s]
			c["arrays"].append(arr)
			c["rest"].append(rv)
			c["idx"].append(ridx)
			c["cells"].append(_cells_for(rv))
			c["vtris"].append(_vtris_for(rv.size(), ridx))
			c["kinds"].append(skind)
			c["vdata"].append(_encode_stream(arr))
			pm_all.append(_part_map_surface(rv, ridx, skind, aabb))
		c["lods"] = _gen_lods(c["arrays"])
		var plists := _build_part_lists(c["idx"], pm_all)
		_finish_warm_async.call_deferred(path, c, pm_all, plists), false, "car dent cache")
	_warm_tasks[path] = task_id


static func _finish_warm_async(path: String, c: Dictionary, pm_all: Array, plists: Array) -> void:
	if not _warm_tasks.has(path):
		return
	var tid: int = _warm_tasks[path]
	_warm_tasks.erase(path)
	WorkerThreadPool.wait_for_task_completion(tid)
	_part_cache[path] = pm_all
	_part_lists_cache[path] = plists
	_dent_cache[path] = c
	_dent_cache_order.erase(path)
	_dent_cache_order.append(path)
	_trim_dent_cache()
	var waiters: Array = _warm_waiters.get(path, [])
	_warm_waiters.erase(path)
	for cb: Callable in waiters:
		if cb.is_valid():
			cb.call()


## Release cached mesh/damage/part arrays for vehicle bodies not in `keep_bodies`.
static func trim_caches(keep_bodies: Array = []) -> void:
	# (The shared traffic bodies stay: civilians respawn all chase long, and
	# a reload from disk mid-chase is a hitch – as VehicleTex.trim_unused.)
	keep_bodies = keep_bodies.duplicate()
	for k in _mesh_cache.keys():
		if String(k).begins_with("civ_") and k not in keep_bodies:
			keep_bodies.append(k)
	for k in _mesh_cache.keys():
		if k not in keep_bodies:
			_mesh_cache.erase(k)
			_mesh_cache_order.erase(k)
	for k in _lamp_cache.keys():
		if k not in keep_bodies:
			_lamp_cache.erase(k)
	for k in _sealed_glass.keys():
		if k not in keep_bodies:
			_sealed_glass.erase(k)
	for k in _dent_cache.keys():
		if k not in keep_bodies:
			_dent_cache.erase(k)
			_dent_cache_order.erase(k)
	for k in _part_lists_cache.keys():
		if k not in keep_bodies:
			_part_lists_cache.erase(k)
	for k in _part_cache.keys():
		if k not in keep_bodies:
			_part_cache.erase(k)
## Per surface: part id -> PackedInt32Array of its triangles' vertex indices
## (3 per triangle), in source order. Losing a panel then only touches its
## own triangles (detach) and the kept lists are joined natively (_rebuild).
var _part_idx: Array = []


static func _part_lists(path: String, idx_per_surface: Array, part_tri: Array) -> Array:
	if _part_lists_cache.has(path):
		return _part_lists_cache[path]
	var out := _build_part_lists(idx_per_surface, part_tri)
	_part_lists_cache[path] = out
	return out


static func _build_part_lists(idx_per_surface: Array, part_tri: Array) -> Array:
	var out: Array = []
	for s in idx_per_surface.size():
		var src_idx: PackedInt32Array = idx_per_surface[s]
		var pm: PackedByteArray = part_tri[s] if s < part_tri.size() else PackedByteArray()
		var lists := {}
		var tmp := {}
		for t in pm.size():
			var pid := pm[t]
			var l: Array = tmp.get(pid, [])
			if l.is_empty():
				tmp[pid] = l
			l.append(src_idx[t * 3])
			l.append(src_idx[t * 3 + 1])
			l.append(src_idx[t * 3 + 2])
		for pid in tmp:
			lists[pid] = PackedInt32Array(tmp[pid])
		out.append(lists)
	return out


## Rest arrays + vertex cells of a body, cached per model.
static func warm_dent_cache(path: String, src: Mesh = null) -> Dictionary:
	if _dent_cache.has(path):
		return _dent_cache[path]
	if src == null:
		src = load_mesh(path)
	var c := {"arrays": [], "rest": [], "idx": [], "cells": [], "vtris": [], "kinds": [], "vdata": [], "lods": []}
	if src != null:
		for s in src.get_surface_count():
			var arr := src.surface_get_arrays(s)
			# (Read-only: packed arrays are copy-on-write, so these share the
			# surface arrays' memory instead of copying it.)
			var rv: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var ridx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			var sm := src.surface_get_material(s)
			c["arrays"].append(arr)
			c["rest"].append(rv)
			c["idx"].append(ridx)
			c["cells"].append(_cells_for(rv))
			c["vtris"].append(_vtris_for(rv.size(), ridx))
			c["kinds"].append(sm.resource_name if sm else "")
			c["vdata"].append(_encode_stream(arr))
		c["lods"] = _gen_lods(c["arrays"])
		_part_lists(path, c["idx"], part_map(path, src))   # (panels: loading, not mid-crash)
	_dent_cache[path] = c
	_dent_cache_order.erase(path)
	_dent_cache_order.append(path)
	_trim_dent_cache()
	return c


## Vertex indices bucketed by 0.5 m cell (rest positions).
static func _cells_for(rv: PackedVector3Array) -> Dictionary:
	var lists := {}
	for i in rv.size():
		var k := Vector3i((rv[i] / DENT_CELL).floor())
		var l: Array = lists.get(k, [])
		if l.is_empty():
			lists[k] = l
		l.append(i)
	var out := {}
	for k in lists:
		out[k] = PackedInt32Array(lists[k])
	return out


## Per-vertex incident triangle index lists for O(|moved|) normal recomputation.
## Vertex -> triangles adjacency, compact (perf pass 2026-12-11): [offsets
## (v_count + 1), triangle ids] – the triangles of vertex i are
## ids[offsets[i] .. offsets[i + 1]). (Was one PackedInt32Array per vertex:
## ~10 MB per body model in the dent cache, now ~0.6 MB.)
static func _vtris_for(v_count: int, idx: PackedInt32Array) -> Array:
	var off := PackedInt32Array()
	off.resize(v_count + 1)
	off.fill(0)
	for vi in idx:
		off[vi + 1] += 1
	for i in v_count:
		off[i + 1] += off[i]
	var fill := off.slice(0, v_count)
	var ids := PackedInt32Array()
	ids.resize(idx.size())
	for k in idx.size():
		var vi := idx[k]
		ids[fill[vi]] = k / 3
		fill[vi] += 1
	return [off, ids]


## The working copy back into the body (dents, minus any panels that fell off).
func _rebuild() -> void:
	var am := ArrayMesh.new()
	var mats: Array = []
	for s in body.mesh.get_surface_count():
		mats.append(body.get_surface_override_material(s))
	for s in _arrays.size():
		var arr: Array = _arrays[s]
		if not _lost.is_empty():
			var idx := PackedInt32Array()
			var lists: Dictionary = _part_idx[s] if s < _part_idx.size() else {}
			for pid: int in lists:
				if pid != NO_PART and _lost.has(Car.PARTS[pid]):
					continue
				idx.append_array(lists[pid])
			if idx.is_empty():
				idx = PackedInt32Array([0, 0, 0])  # keep the surface (materials stay in step)
			arr[Mesh.ARRAY_INDEX] = idx
		else:
			arr[Mesh.ARRAY_INDEX] = _rest_idx[s]
		# The model's LODs (same vertices, so still valid) while the body is
		# whole; with a panel gone they'd still draw it, so none then.
		var lods: Dictionary = _lods[s] if _lost.is_empty() and s < _lods.size() else {}
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], lods)
	body.mesh = am
	_own_mesh = am
	_own_lost_n = _lost.size()
	for s in mats.size():
		body.set_surface_override_material(s, mats[s])


## A surface's vertex stream as the engine encodes it for this format
## (format version 2, uncompressed): float positions for every vertex, then
## per vertex the normal and tangent as octahedral 2 x u16 each. Built here
## because the engine's own read-back (RenderingServer.mesh_get_surface)
## reads the GPU buffer and, in 4.5, returns a self-referencing "lods"
## array (a leak, and a hang for anything that walks it).
static func _encode_stream(arr: Array) -> PackedByteArray:
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var n := v.size()
	var out := v.to_byte_array()
	var nrm = arr[Mesh.ARRAY_NORMAL]
	if nrm == null:
		return out
	var tan = arr[Mesh.ARRAY_TANGENT]
	var na := nrm as PackedVector3Array
	var ta := tan as PackedFloat32Array if tan != null else PackedFloat32Array()
	var has_t := ta.size() == n * 4
	var nts := 8 if has_t else 4
	var base := out.size()
	out.resize(base + n * nts)
	for i in n:
		var e := _oct(na[i])
		var o := base + i * nts
		out.encode_u16(o, e.x)
		out.encode_u16(o + 2, e.y)
		if has_t:
			var te := _oct_tangent(Vector3(ta[i * 4], ta[i * 4 + 1], ta[i * 4 + 2]), ta[i * 4 + 3])
			out.encode_u16(o + 4, te.x)
			out.encode_u16(o + 6, te.y)
	return out


static func _oct_tangent(tv: Vector3, sgn: float) -> Vector2i:
	var o := _oct_f(tv)
	var y := maxf(o.y, 1.0 / 32767.0) * 0.5 + 0.5
	if sgn < 0.0:
		y = 1.0 - y
	return Vector2i(clampi(int(o.x * 65535.0), 0, 65535), clampi(int(y * 65535.0), 0, 65535))


## The model's LODs, generated as the importer does (the imported ones
## can't be read back: see _encode_stream). The vertices stay as they are,
## so the lists index the car's own (dented) arrays. Per surface:
## {edge length: indices}.
static func _gen_lods(arrays: Array) -> Array:
	var im := ImporterMesh.new()
	for a: Array in arrays:
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, a)
	im.generate_lods(25.0, 60.0, [])
	var out: Array = []
	for s in im.get_surface_count():
		var d := {}
		for l in im.get_surface_lod_count(s):
			d[im.get_surface_lod_size(s, l)] = im.get_surface_lod_indices(s, l)
		out.append(d)
	return out


## The car's vertex stream after a dent: positions replaced wholesale
## (native), the normal re-encoded for each moved vertex only (Godot's
## octahedral 2 x u16 encoding), tangents untouched (dents never change them).
static func _patch_stream(vb: PackedByteArray, v: PackedVector3Array, nrm, moved: Dictionary) -> PackedByteArray:
	var n := v.size()
	if vb.is_empty() or n == 0:
		return PackedByteArray()
	var nts := (vb.size() - n * 12) / n
	var out := v.to_byte_array()
	if nts == 0:
		return out
	out.append_array(vb.slice(n * 12))
	if nrm == null:
		return out
	var na := nrm as PackedVector3Array
	var base := n * 12
	for i: int in moved:
		var e := _oct(na[i])
		out.encode_u16(base + i * nts, e.x)
		out.encode_u16(base + i * nts + 2, e.y)
	return out


static func _oct(nv: Vector3) -> Vector2i:
	var o := _oct_f(nv)
	return Vector2i(clampi(int(o.x * 65535.0), 0, 65535), clampi(int(o.y * 65535.0), 0, 65535))


## Vector3.octahedron_encode(): 0..1 on both axes.
static func _oct_f(nv: Vector3) -> Vector2:
	var l1 := absf(nv.x) + absf(nv.y) + absf(nv.z)
	if l1 < 1e-12:
		return Vector2(0.5, 0.5)
	var q := nv / l1
	var o := Vector2(q.x, q.y)
	if q.z < 0.0:
		o = Vector2((1.0 - absf(q.y)) * (1.0 if q.x >= 0.0 else -1.0), (1.0 - absf(q.x)) * (1.0 if q.y >= 0.0 else -1.0))
	return o * 0.5 + Vector2(0.5, 0.5)


func reset_dents() -> void:
	# A pooled car comes back clean: its materials follow the reset damage
	# state (scuffs, glass, lamps) and it's solid again (no lens fade left
	# over from the camera brushing it in its last life).
	refresh_damage()
	set_lens_fade(0.0)
	_finish_dent_task()
	_dent_pending.clear()
	_dent_gen += 1
	dent_log.clear()
	for f in _frames:
		if is_instance_valid(f):
			f.queue_free()
	_frames.clear()
	_lost.clear()
	if not _pt_off.is_empty():
		_pt_off.clear()
		if flares:
			flares.queue_free()
			flares = null
			_make_flares()
		if _flame_root:
			_flame_root.queue_free()
			_flame_root = null
			_flames.clear()
			_flame_light = null
	if _mods:
		_build_mods()
	if not _deformed:
		return
	_deformed = false
	_own_mesh = null
	_own_lost_n = -1
	_vdata.clear()
	_lods.clear()
	_arrays.clear()
	_rest.clear()
	_cells.clear()
	_vtris.clear()
	_rest_idx.clear()
	var mats: Array = []
	for s in body.mesh.get_surface_count():
		mats.append(body.get_surface_override_material(s))
	body.mesh = load_mesh(car.spec["body"])
	for s in mats.size():
		body.set_surface_override_material(s, mats[s])


# ------------------------------------------------------------------ panels
## Which triangles belong to which removable panel, per body (cached):
## per surface, one byte per triangle (Car.PARTS index, or NO_PART). Regions
## are fractions of the body's bounds, so one rule fits every model; glass,
## lamps and the dark under-liners always stay on the car.
const NO_PART := 255
const KEEP_MATS := ["glass", "glass_clear", "lens", "lens_red", "reflex", "interior", "reflector", "liner", "lamp_head", "lamp_tail", "lamp_rev", "lamp_housing", "beacon_red", "beacon_blue",
	"tyre", "tyre_wall", "rim", "rim_dark", "disc", "caliper"]
static var _part_cache := {}
static var _profile_cache := {}
static var _frame_mat: StandardMaterial3D
static var _engine_mat: StandardMaterial3D
static var _radiator_mat: StandardMaterial3D
static var _steel_mat: StandardMaterial3D
static var _spike_mat: StandardMaterial3D
static var _debris_phys_mat: PhysicsMaterial
static var _debris: Array = []        # [{body, age, still, frozen, fading, fade_t}]
static var _debris_frame := -1
const DEBRIS_LIFE := 10.0

var _part_tri: Array = []        # per surface: PackedByteArray
var _rest_idx: Array = []        # per surface: original index array
var _surf_kinds: Array = []      # per surface: material name
var _lost := {}                  # part -> true
var _frames: Array = []          # chassis-anchored exposed internals where panels came off
var _mods: Node3D                # Workshop kit
var _kit_pending: Array = []     # KitDamage: queued kit bends
var _kit_task := -1
var _kit_job := {}


static func _debris_budget() -> int:
	var loop := Engine.get_main_loop() as SceneTree
	if loop and loop.root:
		var st := loop.root.get_node_or_null("Settings")
		if st and st.has_method("preset"):
			var q := int(st.preset().get("debris", 32))
			if q <= 16:
				return 6
			if q <= 32:
				return 10
			return 14
	return 10


static func part_of(c: Vector3, aabb: AABB) -> int:
	var nx := (c.x - aabb.get_center().x) / maxf(aabb.size.x * 0.5, 0.01)
	var ny := (c.y - aabb.position.y) / maxf(aabb.size.y, 0.01)
	var nz := (c.z - aabb.get_center().z) / maxf(aabb.size.z * 0.5, 0.01)
	if nz < -0.76 and ny < 0.44:
		return 0  # bumper_f
	if nz > 0.78 and ny < 0.46:
		return 1  # bumper_r
	if nz < -0.36 and ny >= 0.42 and ny < 0.78 and absf(nx) < 0.88:
		return 2  # hood
	if nz > 0.50 and ny >= 0.44 and ny < 0.78 and absf(nx) < 0.88:
		return 3  # boot
	if absf(nx) > 0.68 and nz >= -0.36 and nz <= 0.48 and ny > 0.12 and ny < 0.68:
		return 4 if nx < 0.0 else 5  # door_l / door_r
	return NO_PART


static func _part_map_surface(v: PackedVector3Array, idx: PackedInt32Array, skind: String, aabb: AABB) -> PackedByteArray:
	var keep := skind in KEEP_MATS
	var pm := PackedByteArray()
	pm.resize(idx.size() / 3)
	for t in pm.size():
		if keep:
			pm[t] = NO_PART
			continue
		var c := (v[idx[t * 3]] + v[idx[t * 3 + 1]] + v[idx[t * 3 + 2]]) / 3.0
		pm[t] = part_of(c, aabb)
	return pm


static func part_map(body_name: String, mesh: Mesh) -> Array:
	if _part_cache.has(body_name):
		return _part_cache[body_name]
	var out: Array = []
	var aabb := mesh.get_aabb()
	for s in mesh.get_surface_count():
		var src := mesh.surface_get_material(s)
		var skind := src.resource_name if src else ""
		var arr := mesh.surface_get_arrays(s)
		out.append(_part_map_surface(arr[Mesh.ARRAY_VERTEX], arr[Mesh.ARRAY_INDEX], skind, aabb))
	_part_cache[body_name] = out
	return out


## Heights and widths the Workshop kit is fitted to (per body, cached).
static func profile(body_name: String, mesh: Mesh) -> Dictionary:
	if _profile_cache.has(body_name):
		return _profile_cache[body_name]
	var aabb := mesh.get_aabb()
	var pr := {"aabb": aabb, "hood_y": aabb.position.y + aabb.size.y * 0.55, "boot_y": aabb.position.y + aabb.size.y * 0.55,
		"side_x": aabb.size.x * 0.5, "front_z": aabb.position.z, "rear_z": aabb.end.z, "belt_y": aabb.position.y + aabb.size.y * 0.55}
	var hz := -INF
	var bz := -INF
	var sx := 0.0
	var gx := 0.0
	var gy0 := INF
	var gy1 := -INF
	var ws := Vector3.ZERO
	var ws_n := 0
	for s in mesh.get_surface_count():
		var src := mesh.surface_get_material(s)
		if src and src.resource_name in ["glass", "glass_clear"]:
			# Side windows: the glasshouse width and height mid-car.
			for q: Vector3 in mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]:
				var gz := (q.z - aabb.get_center().z) / (aabb.size.z * 0.5)
				if gz < -0.05 and absf(q.x) < aabb.size.x * 0.25:
					ws += q
					ws_n += 1
				if gz > -0.25 and gz < 0.25 and absf(q.x) > aabb.size.x * 0.25:
					gx = maxf(gx, absf(q.x))
					gy0 = minf(gy0, q.y)
					gy1 = maxf(gy1, q.y)
			continue
		if src == null or src.resource_name != "paint":
			continue
		for q: Vector3 in mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]:
			var nz := (q.z - aabb.get_center().z) / (aabb.size.z * 0.5)
			if nz > -0.75 and nz < -0.5:
				hz = maxf(hz, q.y)
			elif nz > 0.6 and nz < 0.82:
				bz = maxf(bz, q.y)
			if nz > -0.2 and nz < 0.3 and q.y < aabb.position.y + aabb.size.y * 0.5:
				sx = maxf(sx, absf(q.x))
	if hz > -INF:
		pr["hood_y"] = hz
	if bz > -INF:
		pr["boot_y"] = bz
	if sx > 0.0:
		pr["side_x"] = sx
	pr["glass_x"] = gx if gx > 0.0 else aabb.size.x * 0.4
	pr["windscreen"] = ws / ws_n if ws_n > 0 else Vector3(0, aabb.position.y + aabb.size.y * 0.75, aabb.position.z + aabb.size.z * 0.3)
	pr["glass_y0"] = gy0 if gy0 < INF else aabb.position.y + aabb.size.y * 0.62
	pr["glass_y1"] = gy1 if gy1 > -INF else aabb.position.y + aabb.size.y * 0.85
	_profile_cache[body_name] = pr
	return pr


static func _mat_frame() -> StandardMaterial3D:
	if _frame_mat == null:
		_frame_mat = StandardMaterial3D.new()
		# Structural stamped steel chassis rails & crash beams.
		_frame_mat.albedo_color = Color(0.18, 0.19, 0.21)
		_frame_mat.metallic = 0.72
		_frame_mat.roughness = 0.52
	return _frame_mat


static func _mat_engine() -> StandardMaterial3D:
	if _engine_mat == null:
		_engine_mat = StandardMaterial3D.new()
		# Cast aluminium engine block, valve cover & exhaust components.
		_engine_mat.albedo_color = Color(0.56, 0.58, 0.60)
		_engine_mat.metallic = 0.82
		_engine_mat.roughness = 0.38
	return _engine_mat


static func _mat_radiator() -> StandardMaterial3D:
	if _radiator_mat == null:
		_radiator_mat = StandardMaterial3D.new()
		# Dark finned radiator core, hoses & recessed engine-bay tub.
		_radiator_mat.albedo_color = Color(0.08, 0.085, 0.095)
		_radiator_mat.metallic = 0.45
		_radiator_mat.roughness = 0.68
	return _radiator_mat


static func _debris_phys() -> PhysicsMaterial:
	if _debris_phys_mat == null:
		_debris_phys_mat = PhysicsMaterial.new()
		_debris_phys_mat.friction = 0.72
		_debris_phys_mat.bounce = 0.14
	return _debris_phys_mat


static func steel_mat() -> StandardMaterial3D:
	if _steel_mat == null:
		_steel_mat = StandardMaterial3D.new()
		# Raw gunmetal: lighter than any paint's shadow side, so the kit
		# reads from the chase camera behind the car.
		_steel_mat.albedo_color = Color(0.43, 0.44, 0.46)
		_steel_mat.metallic = 0.6
		_steel_mat.roughness = 0.36
	return _steel_mat


static func spike_mat() -> StandardMaterial3D:
	if _spike_mat == null:
		_spike_mat = StandardMaterial3D.new()
		_spike_mat.albedo_color = Color(0.78, 0.78, 0.8)
		_spike_mat.metallic = 1.0
		_spike_mat.roughness = 0.2
	return _spike_mat


## A panel comes off: it leaves the body, exposes solid chassis-anchored
## internal components (no floating ghost shells), shatters any window glass
## belonging to a detached door, and tumbles away as grounded physical debris.
func detach(part: String, world_at: Vector3, normal: Vector3) -> void:
	if body == null or body.mesh == null or _lost.has(part):
		return
	if part.begins_with("plate"):
		_detach_plate(part, normal)
		return
	var pid := Car.PARTS.find(part)
	if pid < 0:
		return
	if not _deformed and car != null:
		# The body's rest data isn't ready (it's built off-thread for other
		# cars): building it here was a 50–110 ms hitch on the first panel
		# torn off each model. The panel comes off when it's ready (~0.1 s).
		var path := String(car.spec["body"])
		if not _dent_cache.has(path):
			warm_dent_cache_async(path, load_mesh(path), _detach_when_ready.bind(part, world_at, normal))
			return
	Prof.begin("vis_detach")
	_ensure_copy()
	# The panel's vertices are copied out on a worker (perf pass 2026-12: a
	# ~30 ms GDScript loop per panel); the body loses the panel now, the
	# loose piece is built and thrown when the copy is back (a frame or two).
	var surfs: Array = []
	for s in _arrays.size():
		var mine: PackedInt32Array = (_part_idx[s] as Dictionary).get(pid, PackedInt32Array()) if s < _part_idx.size() else PackedInt32Array()
		if mine.is_empty():
			continue
		var arr: Array = _arrays[s]
		surfs.append([arr[Mesh.ARRAY_VERTEX], arr[Mesh.ARRAY_NORMAL], arr[Mesh.ARRAY_TANGENT], arr[Mesh.ARRAY_TEX_UV], arr[Mesh.ARRAY_TEX_UV2], mine, body.get_surface_override_material(s)])
	_lost[part] = true
	_rebuild()
	# Shatter door glass when a door detaches so window panes never float in mid-air.
	if part == "door_l" and float(car.glass.get("left", 0.0)) < 1.0:
		car.glass["left"] = 1.0
		car.damaged.emit("glass", ["left", 1.0], world_at)
		refresh_damage()
	elif part == "door_r" and float(car.glass.get("right", 0.0)) < 1.0:
		car.glass["right"] = 1.0
		car.damaged.emit("glass", ["right", 1.0], world_at)
		refresh_damage()
	if not surfs.is_empty():
		_spawn_internals(part)
		var job := {"surfs": surfs, "part": part, "normal": normal, "gen": _dent_gen}
		job["task"] = WorkerThreadPool.add_task(_extract_part.bind(job), false, "car part")
		_detach_jobs.append(job)
	Prof.end("vis_detach")


var _detach_jobs: Array = []


static func _extract_part(job: Dictionary) -> void:
	var surf_data: Array = []
	var bounds := AABB()
	var has_bounds := false
	for sd: Array in job["surfs"]:
		var v: PackedVector3Array = sd[0]
		var nrm = sd[1]
		var tan = sd[2]
		var uv0 = sd[3]
		var uv1 = sd[4]
		var mine: PackedInt32Array = sd[5]
		var pv := PackedVector3Array()
		var pn := PackedVector3Array()
		var pt := PackedFloat32Array()
		var pu := PackedVector2Array()
		var pu2 := PackedVector2Array()
		for vi: int in mine:
			var q := v[vi]
			var qn: Vector3 = nrm[vi] if nrm != null else Vector3.UP
			pv.append(q)
			pn.append(qn)
			if not has_bounds:
				bounds = AABB(q, Vector3.ZERO)
				has_bounds = true
			else:
				bounds = bounds.expand(q)
			if uv0 != null:
				pu.append(uv0[vi])
			if uv1 != null:
				pu2.append(uv1[vi])
			if tan != null:
				pt.append(tan[vi * 4])
				pt.append(tan[vi * 4 + 1])
				pt.append(tan[vi * 4 + 2])
				pt.append(tan[vi * 4 + 3])
		surf_data.append([pv, pn, pu, pu2, pt, sd[6]])
	if has_bounds:
		var center := bounds.get_center()
		for sd2: Array in surf_data:
			var pv2: PackedVector3Array = sd2[0]
			for k in pv2.size():
				pv2[k] -= center
			sd2[0] = pv2
	job["surf_data"] = surf_data
	job["bounds"] = bounds if has_bounds else null


func _poll_detach() -> void:
	while not _detach_jobs.is_empty():
		var job: Dictionary = _detach_jobs[0]
		if not WorkerThreadPool.is_task_completed(int(job["task"])):
			return
		WorkerThreadPool.wait_for_task_completion(int(job["task"]))
		_detach_jobs.pop_front()
		if int(job["gen"]) == _dent_gen and job.get("bounds") != null:
			Prof.begin("vis_detach_finish")
			_finish_detach(job["surf_data"], job["bounds"], String(job["part"]), job["normal"])
			Prof.end("vis_detach_finish")


func _finish_detach(surf_data: Array, bounds: AABB, part: String, normal: Vector3) -> void:
	var center := bounds.get_center()
	var piece := ArrayMesh.new()
	var piece_mats: Array = []
	for sd: Array in surf_data:
		var pv: PackedVector3Array = sd[0]   # (already centred by _extract_part)
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = pv
		a[Mesh.ARRAY_NORMAL] = sd[1]
		if (sd[2] as PackedVector2Array).size() == pv.size():
			a[Mesh.ARRAY_TEX_UV] = sd[2]
		if (sd[3] as PackedVector2Array).size() == pv.size():
			a[Mesh.ARRAY_TEX_UV2] = sd[3]
		if (sd[4] as PackedFloat32Array).size() == pv.size() * 4:
			a[Mesh.ARRAY_TANGENT] = sd[4]
		piece.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
		if (sd[2] as PackedVector2Array).size() == pv.size() and (sd[4] as PackedFloat32Array).size() != pv.size() * 4:
			piece.regen_normal_maps()
		piece_mats.append(sd[5])
	_throw(piece, piece_mats, Transform3D(Basis.IDENTITY, center), normal, part)


func _detach_when_ready(part: String, world_at: Vector3, normal: Vector3) -> void:
	if is_inside_tree() and car != null and is_instance_valid(car):
		# (the car moved meanwhile: the hit point rides along with it)
		detach(part, world_at, normal)


## Solid, chassis-anchored internal vehicle components revealed when a panel
## detaches (replaces the old floating normal-offset ghost shell).
func _spawn_internals(part: String) -> void:
	if body == null or body.mesh == null:
		return
	var pr := profile(String(car.spec["body"]), load_mesh(String(car.spec["body"])))
	var aabb: AABB = pr["aabb"]
	var w := aabb.size.x
	var h := aabb.size.y
	var l := aabb.size.z
	var y0 := aabb.position.y
	var fz := aabb.position.z
	var rz := aabb.end.z
	var cz := aabb.get_center().z
	var hood_y: float = pr["hood_y"]
	var boot_y: float = pr["boot_y"]
	var st_frame := SurfaceTool.new()
	st_frame.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_eng := SurfaceTool.new()
	st_eng.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_rad := SurfaceTool.new()
	st_rad.begin(Mesh.PRIMITIVE_TRIANGLES)
	match part:
		"bumper_f":
			var by := y0 + h * 0.23
			# Front crash beam + twin steel chassis rail mounts, tucked safely
			# inside the nose so heavy frontal crumpling never exposes a protruding bar.
			_add_box(st_frame, Vector3(w * 0.60, h * 0.085, 0.09), Vector3(0.0, by, fz + 0.38))
			for sx: float in [-1.0, 1.0]:
				_add_box(st_frame, Vector3(0.09, h * 0.10, 0.28), Vector3(sx * w * 0.24, by, fz + 0.52))
			# Lower radiator / intercooler core recessed behind crash beam
			_add_box(st_rad, Vector3(w * 0.50, h * 0.20, 0.07), Vector3(0.0, by + h * 0.06, fz + 0.46))
			_add_box(st_eng, Vector3(w * 0.46, h * 0.055, 0.08), Vector3(0.0, by - h * 0.05, fz + 0.44))
		"hood":
			var ey := y0 + h * 0.32
			var ez := fz + l * 0.17
			# Recessed dark engine bay tub & firewall
			_add_box(st_rad, Vector3(w * 0.68, h * 0.18, l * 0.24), Vector3(0.0, ey, ez))
			# Cast aluminium engine block + ribbed valve cover + intake
			_add_box(st_eng, Vector3(w * 0.30, h * 0.22, l * 0.15), Vector3(0.0, ey + h * 0.11, ez + 0.02))
			_add_box(st_frame, Vector3(w * 0.24, h * 0.06, l * 0.13), Vector3(0.0, ey + h * 0.23, ez + 0.02))
			# Front radiator + top coolant hose + strut towers + battery
			_add_box(st_rad, Vector3(w * 0.56, h * 0.22, 0.08), Vector3(0.0, ey + h * 0.10, fz + 0.22))
			_add_box(st_frame, Vector3(0.06, 0.05, l * 0.10), Vector3(-w * 0.10, ey + h * 0.20, fz + 0.34))
			for sx: float in [-1.0, 1.0]:
				_add_box(st_frame, Vector3(0.14, h * 0.20, 0.16), Vector3(sx * w * 0.30, ey + h * 0.12, ez))
			_add_box(st_rad, Vector3(0.18, 0.15, 0.14), Vector3(w * 0.22, ey + h * 0.15, fz + 0.36))
		"bumper_r":
			var ry := y0 + h * 0.24
			# Rear steel crash bar + chassis rail mounts, recessed inside tail.
			_add_box(st_frame, Vector3(w * 0.60, h * 0.085, 0.09), Vector3(0.0, ry, rz - 0.36))
			for sx: float in [-1.0, 1.0]:
				_add_box(st_frame, Vector3(0.09, h * 0.10, 0.26), Vector3(sx * w * 0.24, ry, rz - 0.48))
			# Exhaust muffler & tailpipe
			_add_box(st_eng, Vector3(0.28, 0.13, 0.32), Vector3(w * 0.20, ry - h * 0.07, rz - 0.46))
			_add_box(st_eng, Vector3(0.07, 0.07, 0.18), Vector3(w * 0.22, ry - h * 0.08, rz - 0.28))
		"boot":
			var by := y0 + h * 0.34
			var bz := rz - l * 0.14
			# Recessed trunk bay floor & structural cross-brace
			_add_box(st_rad, Vector3(w * 0.66, h * 0.16, l * 0.18), Vector3(0.0, by, bz))
			_add_box(st_frame, Vector3(w * 0.68, 0.06, 0.08), Vector3(0.0, minf(boot_y - 0.08, by + h * 0.14), rz - 0.18))
		"door_l", "door_r":
			var sx := -1.0 if part == "door_l" else 1.0
			var dx := sx * (w * 0.41)
			var dy := y0 + h * 0.36
			# Reinforced door sill / rocker beam + A/B pillar inner jambs + hinges
			_add_box(st_frame, Vector3(0.09, 0.10, l * 0.38), Vector3(dx, y0 + h * 0.14, cz + l * 0.02))
			_add_box(st_frame, Vector3(0.08, h * 0.44, 0.09), Vector3(dx, dy, cz - l * 0.16))
			_add_box(st_frame, Vector3(0.08, h * 0.44, 0.09), Vector3(dx, dy, cz + l * 0.20))
			for hy: float in [y0 + h * 0.24, y0 + h * 0.46]:
				_add_box(st_eng, Vector3(0.06, 0.05, 0.06), Vector3(dx + sx * 0.03, hy, cz - l * 0.15))
		_:
			return
	var root := Node3D.new()
	root.name = "Internals_" + part
	for pair: Array in [[st_frame, _mat_frame()], [st_eng, _mat_engine()], [st_rad, _mat_radiator()]]:
		var m := (pair[0] as SurfaceTool).commit()
		if m and m.get_surface_count() > 0:
			var mi := MeshInstance3D.new()
			mi.mesh = m
			mi.material_override = pair[1]
			root.add_child(mi)
	if root.get_child_count() > 0:
		add_child(root)
		_frames.append(root)
	else:
		root.queue_free()


func _detach_plate(part: String, normal: Vector3) -> void:
	_lost[part] = true
	if _mods == null:
		return
	var n := _mods.get_node_or_null(part) as MeshInstance3D
	if n == null or not n.visible:
		return
	n.visible = false
	var mats: Array = []
	for i in n.mesh.get_surface_count():
		mats.append(n.get_surface_override_material(i) if n.get_surface_override_material(i) else n.material_override)
	_throw(n.mesh, mats, n.transform, normal, part)


## Debris: a recentered loose panel with a tight, grounded box collider,
## flung off the car. Budgeted for iOS; freezes once settled on the ground
## and fades out smoothly at end of lifetime.
func _throw(mesh: Mesh, mats: Array, local: Transform3D, normal: Vector3, part := "") -> void:
	var world := car.get_parent()
	if world == null or not car.is_inside_tree():
		return
	var budget := _debris_budget()
	while _debris.size() >= budget:
		var old: Dictionary = _debris.pop_front()
		var ob = old.get("body")
		if is_instance_valid(ob):
			ob.queue_free()
	var b := RigidBody3D.new()
	b.name = "Debris_" + part if part != "" else "DebrisPanel"
	b.collision_layer = 1 << 5
	b.collision_mask = 1
	b.physics_material_override = _debris_phys()
	b.linear_damp = 0.28
	b.angular_damp = 0.65
	b.can_sleep = true
	var aabb := mesh.get_aabb()
	var sz := aabb.size
	# Tight collider matching the panel's true thin profile so doors, bonnets
	# and bumpers settle flat on the asphalt instead of hovering on AABB corners.
	var col_sz := Vector3(maxf(sz.x * 0.86, 0.07), maxf(sz.y * 0.86, 0.07), maxf(sz.z * 0.86, 0.07))
	if part in ["hood", "boot"]:
		col_sz.y = clampf(col_sz.y, 0.07, 0.14)
	elif part in ["door_l", "door_r"]:
		col_sz.x = clampf(col_sz.x, 0.07, 0.14)
	elif part in ["bumper_f", "bumper_r"]:
		col_sz.z = clampf(col_sz.z, 0.10, 0.24)
		col_sz.y = clampf(col_sz.y, 0.12, 0.34)
	b.mass = clampf(col_sz.x * col_sz.y * col_sz.z * 85.0, 5.0, 28.0)
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = col_sz
	cs.shape = bs
	cs.position = aabb.get_center()
	b.add_child(cs)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	for i in mini(mats.size(), mesh.get_surface_count()):
		if mats[i]:
			mi.set_surface_override_material(i, mats[i])
	b.add_child(mi)
	world.add_child(b)
	b.global_transform = global_transform * local
	var out := normal if normal.length() > 0.1 else (global_transform.basis * local.origin).normalized()
	if out.length_squared() < 0.01:
		out = global_transform.basis.y
	b.linear_velocity = car.linear_velocity * randf_range(0.45, 0.72) + out * randf_range(1.6, 3.6) + Vector3.UP * randf_range(1.2, 2.8)
	b.angular_velocity = Vector3(randf_range(-4.5, 4.5), randf_range(-3.5, 3.5), randf_range(-4.5, 4.5))
	_debris.append({"body": b, "age": 0.0, "still": 0.0, "frozen": false, "fading": false, "fade_t": 0.0})


## Shared once-per-frame debris manager: freezes settled panels (0 physics CPU
## on iOS) and smoothly sinks/cleans expired or distant debris.
static func _tick_debris(dt: float, cam: Camera3D) -> void:
	var f := Engine.get_process_frames()
	if f == _debris_frame or _debris.is_empty():
		return
	_debris_frame = f
	var cam_p := cam.global_position if cam else Vector3.ZERO
	var has_cam := cam != null
	var keep: Array = []
	for d: Dictionary in _debris:
		var b = d["body"]
		if not is_instance_valid(b):
			continue
		var rb := b as RigidBody3D
		d["age"] = float(d["age"]) + dt
		if rb.global_position.y < -40.0:
			rb.queue_free()
			continue
		var far := has_cam and rb.global_position.distance_squared_to(cam_p) > 95.0 * 95.0
		if not bool(d["frozen"]) and not bool(d["fading"]):
			if rb.sleeping or (rb.linear_velocity.length_squared() < 0.04 and rb.angular_velocity.length_squared() < 0.08):
				d["still"] = float(d["still"]) + dt
				if float(d["still"]) >= 0.55:
					rb.freeze = true
					rb.collision_layer = 0
					rb.collision_mask = 0
					d["frozen"] = true
			else:
				d["still"] = 0.0
		if not bool(d["fading"]) and (float(d["age"]) >= DEBRIS_LIFE or far):
			d["fading"] = true
			d["fade_t"] = 0.0
			rb.freeze = true
			rb.collision_layer = 0
			rb.collision_mask = 0
		if bool(d["fading"]):
			var ft := float(d["fade_t"]) + dt
			d["fade_t"] = ft
			var k := clampf(1.0 - ft / 0.55, 0.0, 1.0)
			rb.global_position.y -= dt * 0.25
			for ch in rb.get_children():
				if ch is MeshInstance3D:
					(ch as MeshInstance3D).scale = Vector3.ONE * maxf(k, 0.01)
			if ft >= 0.55:
				rb.queue_free()
				continue
		keep.append(d)
	_debris = keep


# ------------------------------------------------------------------ Workshop kit
## Bolt-on battle kit from the spec's mods: ram bar / plough, armour plates
## (one node per side so each can come off), window cages, spiked hubs, the
## rear dropper. Primitive shapes merged per piece: a handful of draw calls.
func _build_mods() -> void:
	if _mods:
		_mods.queue_free()
		_mods = null
	for sp in _spins:
		var old := sp.get_node_or_null("Spikes")
		if old:
			old.queue_free()
	var spec := car.spec
	var ram := int(spec.get("mod_ram", 0))
	var pl := int(spec.get("mod_plating", 0))
	var spikes := int(spec.get("mod_spikes", 0))
	var rear := str(spec.get("mod_rear", ""))
	if ram == 0 and pl == 0 and spikes == 0 and rear == "":
		return
	_mods = Node3D.new()
	_mods.name = "Mods"
	add_child(_mods)
	var kit := kit_meshes(String(spec["body"]))
	if kit.is_empty():
		_build_mods_primitive(ram, pl, spikes, rear)
		KitDamage.register_all(self)
		return
	# Fitted kit (tools/blender/build_workshop_kit.py): every piece was
	# ray-cast onto this body, so it sits on the paint, not off it.
	if ram > 0:
		_kit_piece(kit, "ram_%d" % ram, "ram")
	if pl > 0:
		for k: String in Car.PLATES:
			var mi := _kit_piece(kit, "%s_%d" % [k, pl], k)
			if mi:
				mi.visible = not _lost.has(k)
		if pl >= 3:
			_kit_piece(kit, "cage_3", "cage")
	if rear != "":
		_kit_piece(kit, "dropper_" + rear, "dropper")
	if spikes > 0:
		var hub: Mesh = kit_shared("spike_hub").get("spike_hub")
		var tw: float = spec.get("tyre_w", 0.26)
		var wr: float = spec["wheel_r"]
		for i in _spins.size():
			var mi := MeshInstance3D.new()
			mi.name = "Spikes"
			mi.mesh = hub
			_kit_finish(mi)
			var side := -1.0 if i % 2 == 0 else 1.0
			mi.position = Vector3(side * tw * 0.5, 0, 0)
			mi.scale = Vector3.ONE * wr
			if side < 0.0:
				mi.rotation.y = PI
			_spins[i].add_child(mi)
	KitDamage.register_all(self)


# ------------------------------------------------------------------ NOS flames
var _flames: Array[MeshInstance3D] = []
var _flame_root: Node3D
var _flame_light: OmniLight3D
var _flame_k := 0.0
const FLAME_LEN := 1.25


## Blue NOS flames out of each exhaust tip while nitro burns (built the first
## time a car uses it); a little light on the road behind for the player.
func _nitro_flames(dt: float, bp: float, br: float) -> void:
	var on := car.nitro and car.nitro_amount > 0.0 and not car.disabled and not _showroom
	if not on and _flame_k <= 0.0:
		return
	_flame_k = move_toward(_flame_k, 1.0 if on else 0.0, dt * (9.0 if on else 4.0))
	if _flame_root == null:
		_flame_root = Node3D.new()
		_flame_root.name = "NosFlames"
		add_child(_flame_root)
		var tips := exhaust_tips(String(car.spec["body"]))
		if tips.is_empty():
			var sz: Vector3 = car.spec["size"]
			tips = [Vector3(sz.x * 0.3, float(car.spec["ride"]) + 0.2, sz.z * 0.5)]
		var cone := CylinderMesh.new()
		cone.top_radius = 0.0
		cone.bottom_radius = 0.13
		cone.height = FLAME_LEN
		cone.radial_segments = 10
		cone.rings = 3
		for i in tips.size():
			var mi := MeshInstance3D.new()
			mi.mesh = cone
			var m := ShaderMaterial.new()
			m.shader = preload("res://src/vehicle/nos_flame.gdshader")
			m.set_shader_parameter("seed", float(i) + randf())
			m.set_shader_parameter("len_m", FLAME_LEN)
			mi.material_override = m
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			# Cone along +Y -> pointing back (+Z), base on the pipe; the
			# pivot at the tip stretches it.
			var pivot := Node3D.new()
			pivot.position = dented_point(tips[i] as Vector3) + Vector3(0, 0, 0.02)
			_flame_root.add_child(pivot)
			mi.rotation.x = PI * 0.5
			mi.position = Vector3(0, 0, FLAME_LEN * 0.5)
			pivot.add_child(mi)
			_flames.append(mi)
		if car.role == "player":
			_flame_light = OmniLight3D.new()
			_flame_light.light_color = Color(0.45, 0.6, 1.0)
			_flame_light.omni_range = 5.0
			_flame_light.shadow_enabled = false
			_flame_light.position = (tips[0] as Vector3) + Vector3(0, 0.1, 0.6)
			_flame_root.add_child(_flame_light)
	_flame_root.rotation = Vector3(bp, 0.0, br)
	_flame_root.visible = _flame_k > 0.0
	var spd := clampf(absf(car.forward_speed) / 40.0, 0.0, 1.0)
	for i in _flames.size():
		var f := _flames[i]
		var j := 0.85 + 0.3 * sin(_t * 53.0 + i * 2.1) * sin(_t * 17.0 + i)
		var len_k := maxf((0.55 + 0.6 * spd) * j * _flame_k, 0.01)
		(f.get_parent() as Node3D).scale = Vector3(0.7 + 0.3 * _flame_k, 0.7 + 0.3 * _flame_k, len_k)
		(f.material_override as ShaderMaterial).set_shader_parameter("power", _flame_k)
	if _flame_light:
		_flame_light.light_energy = 1.6 * _flame_k * (0.8 + 0.2 * sin(_t * 41.0))


# ------------------------------------------------------------------ fitted kit
const KIT_DIR := "res://assets/vehicles/kit/"
static var _kit_cache := {}
static var _kit_meta := {}
static var _kit_mats := {}


## Kit pieces fitted to one body: {object name: Mesh}; empty if none built.
static func kit_meshes(body_name: String) -> Dictionary:
	if _kit_cache.has(body_name):
		return _kit_cache[body_name]
	var out := {}
	var path := KIT_DIR + body_name + ".glb"
	if ResourceLoader.exists(path):
		var n := (load(path) as PackedScene).instantiate()
		for mi: MeshInstance3D in n.find_children("*", "MeshInstance3D", true, false):
			out[String(mi.name)] = mi.mesh
		n.free()
	_kit_cache[body_name] = out
	return out


## Shared kit models (spike_hub, caltrop, mine).
static func kit_shared(file: String) -> Dictionary:
	return kit_meshes(file)


## Exhaust tips of a body (car-local), for NOS flames.
static func exhaust_tips(body_name: String) -> Array:
	if _kit_meta.is_empty():
		var f := FileAccess.open(KIT_DIR + "kit.json", FileAccess.READ)
		_kit_meta = JSON.parse_string(f.get_as_text()) if f else {}
		if _kit_meta == null or _kit_meta.is_empty():
			_kit_meta = {"_": {}}
	var out: Array = []
	for t: Array in (_kit_meta.get(body_name, {}) as Dictionary).get("exhaust", []):
		out.append(Vector3(t[0], t[1], t[2]))
	return out


## Kit finishes: brushed gunmetal plate, black powder-coat tube, bright bolts
## (the car_surface shader with the shared detail maps), lit lenses, and
## hazard chevrons.
static func kit_mat(name: String) -> Material:
	if _kit_mats.has(name):
		return _kit_mats[name]
	var m: Material
	match name:
		"hazard":
			var h := ShaderMaterial.new()
			h.shader = preload("res://src/vehicle/hazard.gdshader")
			m = h
		"kit_lamp", "kit_amber", "kit_red":
			var e := StandardMaterial3D.new()
			var c := Color(1.0, 0.96, 0.88) if name == "kit_lamp" else (Color(1.0, 0.5, 0.05) if name == "kit_amber" else Color(1.0, 0.06, 0.03))
			e.albedo_color = c
			e.roughness = 0.08
			e.emission_enabled = true
			e.emission = c
			e.emission_energy_multiplier = 1.6 if name == "kit_lamp" else 2.4
			m = e
		_:
			var b := StandardMaterial3D.new()
			match name:
				"kit_frame":
					b.albedo_color = Color(0.045, 0.046, 0.05)
					b.roughness = 0.42
					b.metallic = 0.25
				"kit_bolt":
					# Bright machined steel, rough enough not to mirror the sky blue.
					b.albedo_color = Color(0.66, 0.65, 0.63)
					b.roughness = 0.36
					b.metallic = 0.9
				_:
					# Raw gunmetal: lighter than any paint's shadow side, so the
					# kit reads from the chase camera behind the car.
					b.albedo_color = Color(0.36, 0.37, 0.385)
					b.roughness = 0.42
					b.metallic = 0.7
			m = VehicleTex.surface(name if name in ["kit_frame", "kit_bolt"] else "kit_steel", b, "")
	_kit_mats[name] = m
	return m


func _kit_finish(mi: MeshInstance3D) -> void:
	for s in mi.mesh.get_surface_count():
		var src := mi.mesh.surface_get_material(s)
		mi.set_surface_override_material(s, kit_mat(src.resource_name.get_slice(".", 0) if src else "kit_steel"))


func _kit_piece(kit: Dictionary, key: String, node_name: String) -> MeshInstance3D:
	var mesh: Mesh = kit.get(key)
	if mesh == null:
		return null
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	_kit_finish(mi)
	_mods.add_child(mi)
	return mi


## The old primitive kit, for bodies without a fitted kit file.
func _build_mods_primitive(ram: int, pl: int, spikes: int, rear: String) -> void:
	var spec := car.spec
	var pr := profile(spec["body"], load_mesh(spec["body"]))
	var aabb: AABB = pr["aabb"]
	var y0 := aabb.position.y
	var h := aabb.size.y
	var w := aabb.size.x
	var fz: float = pr["front_z"]
	var rz: float = pr["rear_z"]
	var steel := steel_mat()
	if ram > 0:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var bar_y := y0 + h * 0.22
		if ram == 1:
			# Push bar: two uprights and two cross tubes ahead of the bumper.
			for x in [-w * 0.28, w * 0.28]:
				_add_box(st, Vector3(0.09, h * 0.36, 0.09), Vector3(x, bar_y + h * 0.1, fz - 0.12))
			for yy in [bar_y, bar_y + h * 0.22]:
				_add_box(st, Vector3(w * 0.86, 0.08, 0.08), Vector3(0, yy, fz - 0.14))
		else:
			# Spiked plough: a raked wedge across the nose with a row of spikes.
			var plate := Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-32.0)), Vector3(0, bar_y + h * 0.04, fz - 0.2))
			_add_box(st, Vector3(w * 1.02, h * 0.36, 0.06), Vector3.ZERO, plate)
			for x in [-w * 0.3, w * 0.3]:
				_add_box(st, Vector3(0.1, 0.1, 0.35), Vector3(x, bar_y, fz + 0.02))
			for i in 6:
				var x2 := lerpf(-w * 0.42, w * 0.42, i / 5.0)
				_add_cone(st, Vector3(x2, bar_y + h * 0.02, fz - 0.27), Vector3.FORWARD, 0.06, 0.3, true)
		var mi := MeshInstance3D.new()
		mi.name = "ram"
		mi.mesh = st.commit()
		mi.material_override = steel
		_mods.add_child(mi)
	if pl > 0:
		var sx: float = pr["side_x"] + 0.03
		var door_h := h * (0.26 + 0.04 * pl)
		var door_y := y0 + h * 0.36
		var door_l := aabb.size.z * 0.46
		var dz := aabb.get_center().z + aabb.size.z * 0.03
		var defs := {
			"plate_l": [Vector3(0.05, door_h, door_l), Vector3(-sx, door_y, dz)],
			"plate_rt": [Vector3(0.05, door_h, door_l), Vector3(sx, door_y, dz)],
			"plate_f": [Vector3(w * 0.7, 0.05, aabb.size.z * 0.16), Vector3(0, float(pr["hood_y"]) + 0.03, fz + aabb.size.z * 0.14)],
			"plate_r": [Vector3(w * 0.78, h * 0.22, 0.05), Vector3(0, y0 + h * 0.3, rz + 0.04)],
		}
		for k in defs:
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			var sz: Vector3 = defs[k][0]
			_add_box(st, sz, Vector3.ZERO)
			# Rivets along the edges.
			var axis := Vector3(0, 0, 1) if sz.z > sz.x else Vector3(1, 0, 0)
			var span := maxf(sz.x, sz.z)
			var out_n: Vector3 = Vector3(signf((defs[k][1] as Vector3).x), 0, 0) if k in ["plate_l", "plate_rt"] else (Vector3.UP if k == "plate_f" else Vector3.BACK)
			for i in 5:
				var t := lerpf(-span * 0.42, span * 0.42, i / 4.0)
				for e: float in [-1.0, 1.0]:
					var edge: Vector3 = Vector3(0, 0, e * sz.z * 0.38) if k == "plate_f" else Vector3.UP * e * sz.y * 0.38
					_add_box(st, Vector3(0.035, 0.035, 0.035), axis * t + edge + out_n * 0.03)
			var mi := MeshInstance3D.new()
			mi.name = k
			mi.mesh = st.commit()
			mi.material_override = steel
			mi.position = defs[k][1]
			mi.visible = not _lost.has(k)
			_mods.add_child(mi)
		if pl >= 3:
			# Juggernaut: cages over the side windows and the windscreen.
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			var gx: float = pr["glass_x"]
			var gy0: float = pr["glass_y0"]
			var gy1: float = pr["glass_y1"]
			var gl := aabb.size.z * 0.36
			for side in [-1.0, 1.0]:
				# Rails along the side windows, uprights between them.
				for t in [0.25, 0.6]:
					_add_box(st, Vector3(0.04, 0.04, gl), Vector3(side * (gx + 0.03), lerpf(gy0, gy1, t), aabb.get_center().z))
				for i in 4:
					var z := aabb.get_center().z + lerpf(-gl * 0.45, gl * 0.45, i / 3.0)
					_add_box(st, Vector3(0.04, (gy1 - gy0) * 0.6, 0.04), Vector3(side * (gx + 0.03), lerpf(gy0, gy1, 0.42), z))
			var wsc: Vector3 = pr["windscreen"]
			for i in 4:
				var x := lerpf(-w * 0.26, w * 0.26, i / 3.0)
				_add_box(st, Vector3(0.04, 0.04, aabb.size.z * 0.13), Vector3(x, wsc.y + 0.05, wsc.z - 0.03),
					Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-34.0)), Vector3.ZERO))
			var mi := MeshInstance3D.new()
			mi.name = "cage"
			mi.mesh = st.commit()
			mi.material_override = steel
			_mods.add_child(mi)
	if rear != "":
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		# A dark hopper under the rear bumper with a coloured hazard band.
		_add_box(st, Vector3(w * 0.36, h * 0.09, 0.2), Vector3(0, y0 + h * 0.2, rz - 0.04))
		var hop := MeshInstance3D.new()
		hop.name = "dropper_box"
		hop.mesh = st.commit()
		hop.material_override = steel
		_mods.add_child(hop)
		st = SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		_add_box(st, Vector3(w * 0.37, h * 0.025, 0.21), Vector3(0, y0 + h * 0.2, rz - 0.04))
		var mi := MeshInstance3D.new()
		mi.name = "dropper"
		mi.mesh = st.commit()
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.95, 0.6, 0.05) if rear == "caltrops" else Color(0.75, 0.1, 0.06)
		m.roughness = 0.5
		m.emission_enabled = true
		m.emission = m.albedo_color
		m.emission_energy_multiplier = 0.25
		mi.material_override = m
		_mods.add_child(mi)
	if spikes > 0:
		var tw: float = spec.get("tyre_w", 0.26)
		var wr: float = spec["wheel_r"]
		for i in _spins.size():
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			var side := -1.0 if i % 2 == 0 else 1.0
			var hub := Vector3(side * tw * 0.5, 0, 0)
			_add_cone(st, hub, Vector3(side, 0, 0), 0.07, 0.28, true)
			for k in 6:
				var a := TAU * k / 6.0
				var p := hub + Vector3(0, sin(a), cos(a)) * wr * 0.45
				_add_cone(st, p, Vector3(side, 0, 0), 0.035, 0.14, true)
			var mi := MeshInstance3D.new()
			mi.name = "Spikes"
			mi.mesh = st.commit()
			mi.material_override = spike_mat()
			_spins[i].add_child(mi)


static func _add_box(st: SurfaceTool, size: Vector3, at: Vector3, xf := Transform3D.IDENTITY) -> void:
	var bm := BoxMesh.new()
	bm.size = size
	st.append_from(bm, 0, Transform3D(xf.basis, xf.origin + at))


## A cone from `base` pointing along `dir` (spikes).
static func _add_cone(st: SurfaceTool, base: Vector3, dir: Vector3, r: float, length: float, _sharp: bool) -> void:
	var cm := CylinderMesh.new()
	cm.top_radius = 0.0
	cm.bottom_radius = r
	cm.height = length
	cm.radial_segments = 8
	cm.rings = 1
	var y := dir.normalized()
	var x := y.cross(Vector3.UP if absf(y.y) < 0.9 else Vector3.RIGHT).normalized()
	var z := x.cross(y)
	st.append_from(cm, 0, Transform3D(Basis(x, y, z), base + y * length * 0.5))


static var _access_meshes := {}
var _access_nodes: Node3D
var _access_panels: Array[Node3D] = []
var _access_handles: Array[Node3D] = []


func pose_access(side: float, amount: float, profile: Dictionary) -> Node3D:
	if _access_nodes == null:
		_build_access(profile)
	var i := 1 if side > 0.0 else 0
	_access_panels[i].rotation.y = side * amount * deg_to_rad(57.0)
	return _access_handles[i]


func end_access() -> void:
	if _access_nodes:
		_access_nodes.queue_free()
		_access_nodes = null
		_access_panels.clear()
		_access_handles.clear()
	body.show()


func _build_access(profile: Dictionary) -> void:
	var id := String(car.spec["body"])
	var pieces: Dictionary = _access_meshes.get(id, {})
	if not _access_meshes.has(id):
		var path := "res://assets/vehicle_entries/" + id + ".glb"
		if ResourceLoader.exists(path):
			var scene := (load(path) as PackedScene).instantiate()
			for n: MeshInstance3D in scene.find_children("*", "MeshInstance3D", true, false):
				pieces[String(n.name)] = n.mesh
			scene.free()
		_access_meshes[id] = pieces
	_access_nodes = Node3D.new()
	_access_nodes.name = "VehicleDoors"
	add_child(_access_nodes)
	var animated := not _deformed and pieces.has("CabinOpening") and pieces.has("DoorLeft") and pieces.has("DoorRight")
	if animated:
		body.hide()
		_access_nodes.add_child(_access_piece(pieces["CabinOpening"]))
	for side: float in [-1.0, 1.0]:
		var pivot := Node3D.new()
		var hinge: Array = profile["hinge"]
		pivot.position = Vector3(side * float(profile["edge"]), float(hinge[1]), float(hinge[0]))
		_access_nodes.add_child(pivot)
		_access_panels.append(pivot)
		if animated:
			var door := _access_piece(pieces["DoorLeft" if side < 0.0 else "DoorRight"])
			door.position = -pivot.position
			pivot.add_child(door)
		var handle := Marker3D.new()
		var pull: Array = profile["handle"]
		handle.position = Vector3(side * 0.039, float(pull[1]) - float(hinge[1]), float(pull[0]) - float(hinge[0]))
		pivot.add_child(handle)
		_access_handles.append(handle)


func _access_piece(mesh: Mesh) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	var finishes := {}
	for i in body.mesh.get_surface_count():
		var source := body.mesh.surface_get_material(i)
		if source:
			finishes[source.resource_name] = body.get_surface_override_material(i)
	for i in mesh.get_surface_count():
		var source := mesh.surface_get_material(i)
		if source:
			# Blender suffixes duplicate material names when processing a fleet in one scene.
			var name := source.resource_name.get_slice(".", 0)
			instance.set_surface_override_material(i, finishes.get(name, shared_mat(name)))
	return instance
