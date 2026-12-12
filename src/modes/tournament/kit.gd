class_name TourneyKit
extends RefCounted
## Shared building blocks for the Sky Tournament courses: game-show
## materials (one shader for every deck), boxes/discs with collision, and
## kinematic bodies for anything that moves.

## Floors: cars' wheel rays hit layers 1 and 4; bodies collide with 1.
const FLOOR_LAYER := 1 | (1 << 3)
## Moving obstacles (hammers, beams, barriers): bodies only.
const OBST_LAYER := 1

const PINK := Color("#FF3D8B")
const CYAN := Color("#22D3FF")
const LEMON := Color("#FFD60A")
const LIME := Color("#7CF24A")
const GRAPE := Color("#8B5CFF")
const TANGERINE := Color("#FF8A1F")
const MINT := Color("#2BF0B5")
const CREAM := Color("#FFF4E0")
const NAVY := Color("#1B1F3B")
const BERRY := Color("#C21E56")

const DECK_SHADER := """
shader_type spatial;
render_mode cull_back;
uniform vec4 col_a : source_color = vec4(1.0, 0.24, 0.55, 1.0);
uniform vec4 col_b : source_color = vec4(1.0, 0.95, 0.88, 1.0);
uniform vec4 edge : source_color = vec4(1.0, 0.84, 0.04, 1.0);
uniform vec4 side : source_color = vec4(0.12, 0.13, 0.25, 1.0);
uniform vec2 half_size = vec2(10.0, 10.0);
uniform float radius = 0.0;          // > 0: a disc (edge band is radial)
uniform float stripe = 4.0;
uniform float pattern = 0.0;         // 0 bands, 1 checker, 2 chevrons, 3 rings, 4 plain
uniform float band = 0.7;
uniform float glow = 0.0;            // edge light (dusk / night)
uniform float flash = 0.0;           // warning flash (collapsing tiles)
uniform vec4 flash_col : source_color = vec4(1.0, 0.1, 0.1, 1.0);
varying vec3 lp;
varying vec3 ln;
void vertex() {
	lp = VERTEX;
	ln = NORMAL;
}
void fragment() {
	vec3 c;
	float em = 0.0;
	if (ln.y > 0.5) {
		float s = 0.0;
		if (pattern < 0.5) {
			s = step(0.5, fract(lp.z / stripe));
		} else if (pattern < 1.5) {
			s = mod(floor(lp.x / stripe) + floor(lp.z / stripe), 2.0);
		} else if (pattern < 2.5) {
			s = step(0.5, fract((lp.z + abs(lp.x) * 0.7) / stripe));
		} else if (pattern < 3.5) {
			s = step(0.5, fract(length(lp.xz) / stripe));
		}
		c = mix(col_a.rgb, mix(col_a.rgb, col_b.rgb, 0.55), s);
		float e;
		if (radius > 0.0) {
			e = length(lp.xz) - (radius - band);
		} else {
			e = max(abs(lp.x) - (half_size.x - band), abs(lp.z) - (half_size.y - band));
		}
		float eb = step(0.0, e);
		c = mix(c, edge.rgb, eb);
		em = eb * glow;
		// Soft grime toward the middle so big decks don't read flat.
		c *= 0.92 + 0.08 * sin(lp.x * 0.37 + lp.z * 0.21);
	} else if (ln.y < -0.5) {
		c = side.rgb * 0.7;
	} else {
		c = side.rgb;
		float strip = step(abs(lp.y + 0.35), 0.12);
		c = mix(c, edge.rgb, strip);
		em = strip * (0.6 + glow * 2.0);
	}
	c = mix(c, flash_col.rgb, flash);
	ALBEDO = c;
	ROUGHNESS = 0.5;
	SPECULAR = 0.45;
	// After dark the stage is floodlit: the deck carries a little of its own colour.
	EMISSION = edge.rgb * em * 1.6 + flash_col.rgb * flash * 0.8 + c * glow * 0.26;
}
"""

static var _deck_shader: Shader
static var _mats := {}
static var glow_amount := 0.0   # set per round (dusk/night lights the edges)


static func deck_mat(a: Color, b: Color, e: Color, half: Vector2, pattern := 0, stripe := 4.0, radius := 0.0, sd := NAVY) -> ShaderMaterial:
	if _deck_shader == null:
		_deck_shader = Shader.new()
		_deck_shader.code = DECK_SHADER
	var m := ShaderMaterial.new()
	m.shader = _deck_shader
	m.set_shader_parameter("col_a", a)
	m.set_shader_parameter("col_b", b)
	m.set_shader_parameter("edge", e)
	m.set_shader_parameter("side", sd)
	m.set_shader_parameter("half_size", half)
	m.set_shader_parameter("radius", radius)
	m.set_shader_parameter("stripe", stripe)
	m.set_shader_parameter("pattern", float(pattern))
	m.set_shader_parameter("glow", glow_amount)
	return m


static func gloss(c: Color, rough := 0.35, metal := 0.0) -> StandardMaterial3D:
	var key := "g%s_%.2f_%.2f_%.2f" % [c.to_html(), rough, metal, glow_amount]
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	# Bounce from the lit course below (VD-15: the arches' undersides were
	# pitch black at night – only the sky's ambient reached them).
	m.emission_enabled = true
	# After dark the floodlights carry the obstacles too (they read as
	# dark lumps against the night sky otherwise).
	m.emission = c * (0.05 + 0.13 * glow_amount)
	# Game-show plastic: a soft rim of sky light on every edge and a thin
	# clear coat, so blocks and posts read as shaped, glossy props rather
	# than flat boxes (cheap: no textures, no extra passes).
	m.rim_enabled = true
	m.rim = 0.45
	m.rim_tint = 0.35
	m.clearcoat_enabled = true
	m.clearcoat = 0.55
	m.clearcoat_roughness = 0.2
	_mats[key] = m
	return m


static func glow(c: Color, energy := 2.0) -> StandardMaterial3D:
	var key := "e%s_%.2f" % [c.to_html(), energy]
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.emission_enabled = true
	m.emission = c
	m.emission_energy_multiplier = energy
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mats[key] = m
	return m


static func see_through(c: Color, a := 0.35) -> StandardMaterial3D:
	var key := "t%s_%.2f" % [c.to_html(), a]
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(c, a)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_mats[key] = m
	return m


## A box: mesh under `parent` (at xf, parent-local) and, if `body` is given,
## a matching collision shape on it (placed with the same parent-local xf;
## the body must share the parent's frame).
static func box(parent: Node3D, size: Vector3, xf: Transform3D, mat: Material, body: CollisionObject3D = null, cast := true) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.transform = xf
	if not cast:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	if body:
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = size
		cs.shape = sh
		cs.transform = xf
		body.add_child(cs)
	return mi


## A disc deck of radius r, its top at xf.origin.y (+ y up).
static func disc(parent: Node3D, r: float, h: float, xf: Transform3D, mat: Material, body: CollisionObject3D = null, segs := 40) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = r
	cm.bottom_radius = r
	cm.height = h
	cm.radial_segments = segs
	cm.rings = 1
	mi.mesh = cm
	mi.material_override = mat
	var off := Transform3D(Basis(), Vector3(0.0, -h * 0.5, 0.0))
	mi.transform = xf * off
	parent.add_child(mi)
	if body:
		var cs := CollisionShape3D.new()
		var sh := CylinderShape3D.new()
		sh.radius = r
		sh.height = h
		cs.shape = sh
		cs.transform = xf * off
		body.add_child(cs)
	return mi


static func cyl(parent: Node3D, r_top: float, r_bot: float, h: float, xf: Transform3D, mat: Material, segs := 16) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = r_top
	cm.bottom_radius = r_bot
	cm.height = h
	cm.radial_segments = segs
	cm.rings = 1
	mi.mesh = cm
	mi.material_override = mat
	mi.transform = xf
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


static func ring(parent: Node3D, r: float, thick: float, xf: Transform3D, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = r - thick
	tm.outer_radius = r + thick
	tm.rings = 40
	tm.ring_segments = 8
	mi.mesh = tm
	mi.material_override = mat
	mi.transform = xf
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


static func sphere(parent: Node3D, r: float, xf: Transform3D, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = r
	sm.height = r * 2.0
	sm.radial_segments = 16
	sm.rings = 8
	mi.mesh = sm
	mi.material_override = mat
	mi.transform = xf
	parent.add_child(mi)
	return mi


## A kinematic body that moves in physics (cars ride on it / are pushed).
static func mover(parent: Node3D, layer: int, nm := "") -> AnimatableBody3D:
	var b := AnimatableBody3D.new()
	b.sync_to_physics = true
	b.collision_layer = layer
	b.collision_mask = 0
	if nm != "":
		b.name = nm
	parent.add_child(b)
	return b


static func static_body(parent: Node3D, layer := FLOOR_LAYER) -> StaticBody3D:
	var b := StaticBody3D.new()
	b.collision_layer = layer
	b.collision_mask = 0
	parent.add_child(b)
	return b


## Red/white kerb rail along a straight edge from a to b (parent-local, top of deck at y=0).
static func rail(parent: Node3D, body: CollisionObject3D, a: Vector3, b: Vector3, h := 0.9) -> void:
	var d := b - a
	var l := d.length()
	if l < 0.5:
		return
	var basis := Basis.looking_at(d / l, Vector3.UP)
	var mid := (a + b) * 0.5 + Vector3.UP * h * 0.5
	var xf := Transform3D(basis, mid)
	# Collision: one box; looks: alternating blocks (two shared materials).
	if body:
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(0.6, h, l)
		cs.shape = sh
		cs.transform = xf
		body.add_child(cs)
	var n := maxi(1, int(l / 3.0))
	var seg := l / n
	# Two MultiMeshes would be cheaper still, but a rail is a few blocks.
	var mm_a := MultiMesh.new()
	mm_a.transform_format = MultiMesh.TRANSFORM_3D
	var bm := BoxMesh.new()
	bm.size = Vector3(0.6, h, seg)
	mm_a.mesh = bm
	mm_a.use_colors = true
	mm_a.instance_count = n
	for i in n:
		var z := -l * 0.5 + seg * (i + 0.5)
		mm_a.set_instance_transform(i, xf * Transform3D(Basis(), Vector3(0.0, 0.0, z)))
		mm_a.set_instance_color(i, BERRY if i % 2 == 0 else CREAM)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm_a
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 0.4
	mmi.material_override = m
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mmi)


## Paint every deck shader under `root` with this round's edge glow.
static func set_glow(root: Node, g: float) -> void:
	glow_amount = g
	for n in root.find_children("*", "MeshInstance3D", true, false):
		var m := (n as MeshInstance3D).material_override
		if m is ShaderMaterial and (m as ShaderMaterial).shader == _deck_shader:
			(m as ShaderMaterial).set_shader_parameter("glow", g)
