class_name TourneyKit
extends RefCounted
## Shared building blocks for the Sky Tournament courses: materials (one
## shader for every deck), boxes/discs with collision, and kinematic bodies
## for anything that moves.
##
## Look (2026-12-12, "match the game"): NEVER STOP's own street-racing
## identity, not a pastel game show. Graphite steel decks with an asphalt
## grain and plate seams, painted markings, red-and-white kerbs, hazard
## amber on anything that moves, LED strips and floodlight towers. The
## colour names are kept (they're used everywhere) but now mean the
## brand's palette - see the comment on each.

## Floors: cars' wheel rays hit layers 1 and 4; bodies collide with 1.
const FLOOR_LAYER := 1 | (1 << 3)
## Moving obstacles (hammers, beams, barriers): bodies only.
const OBST_LAYER := 1

const PINK := Color("#E10A14")       # brand red (kerbs, LEDs, signs)
const CYAN := Color("#BFC6CF")       # brushed silver
const LEMON := Color("#FFB000")      # hazard amber (anything that moves / hurts)
const LIME := Color("#EEF0F2")       # line white
const GRAPE := Color("#3A3F47")      # gunmetal
const TANGERINE := Color("#FF5A00")  # safety orange
const MINT := Color("#7E8792")       # titanium
const CREAM := Color("#DCDAD4")      # concrete
const NAVY := Color("#101216")       # near black (keels, gantries)
const BERRY := Color("#9A0B12")      # deep red
const GO := Color("#3BE07F")         # go / qualified (lights, HUD)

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
	float rough = 0.55;
	if (ln.y > 0.5) {
		// A steel sky deck: dark asphalt grain over the deck's own tint, plate
		// seams every 6 m, then the pattern as paint in col_a.
		vec2 q = lp.xz;
		float grain = fract(sin(dot(floor(q * 7.0), vec2(12.9898, 78.233))) * 43758.5453);
		vec3 base = mix(vec3(0.085, 0.09, 0.098), col_a.rgb * 0.5, 0.16) * (0.9 + 0.14 * grain);
		vec2 g = abs(fract(q / 6.0 - 0.5) - 0.5) * 6.0;
		base *= 1.0 - 0.3 * (1.0 - smoothstep(0.0, 0.05, min(g.x, g.y)));
		float mark = 0.0;
		if (pattern < 0.5) {
			mark = step(fract(lp.z / stripe), 0.1);
		} else if (pattern < 1.5) {
			float s = mod(floor(lp.x / stripe) + floor(lp.z / stripe), 2.0);
			// Thin squares (a finish line) are a true chequer; big ones a faint grid.
			mark = stripe < 1.5 ? s : s * 0.22;
		} else if (pattern < 2.5) {
			mark = step(fract((lp.z + abs(lp.x) * 0.7) / stripe), 0.16);
		} else if (pattern < 3.5) {
			mark = step(fract(length(lp.xz) / stripe), 0.09);
		}
		c = stripe < 1.5 && pattern > 0.5 && pattern < 1.5 ? mix(col_b.rgb, col_a.rgb, mark) : mix(base, col_a.rgb, mark * 0.85);
		// The edge: a red-and-white kerb (the deck's edge colour and white).
		float e;
		float along;
		if (radius > 0.0) {
			e = length(lp.xz) - (radius - band);
			along = atan(lp.z, lp.x) * radius;
		} else {
			e = max(abs(lp.x) - (half_size.x - band), abs(lp.z) - (half_size.y - band));
			along = abs(lp.x) - (half_size.x - band) > abs(lp.z) - (half_size.y - band) ? lp.z : lp.x;
		}
		float eb = step(0.0, e);
		float kb = step(0.5, fract(along / 1.6));
		c = mix(c, mix(edge.rgb, vec3(0.92, 0.92, 0.9), kb), eb);
		em = eb * glow * (1.0 - kb);
		rough = mix(0.82, 0.45, max(mark * 0.85, eb));
	} else if (ln.y < -0.5) {
		c = side.rgb * 0.7;
	} else {
		// Gunmetal fascia with an LED strip in the edge colour.
		c = mix(side.rgb, vec3(0.16, 0.17, 0.19), 0.6);
		float strip = step(abs(lp.y + 0.35), 0.09);
		c = mix(c, edge.rgb, strip);
		em = strip * (0.8 + glow * 2.0);
		rough = 0.4;
	}
	c = mix(c, flash_col.rgb, flash);
	ALBEDO = c;
	ROUGHNESS = rough;
	SPECULAR = 0.4;
	// After dark the stage is floodlit: the deck carries a little of its own colour.
	EMISSION = edge.rgb * em * 1.6 + flash_col.rgb * flash * 0.8 + c * glow * 0.3;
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
	# Painted steel: a little metal, a satin coat and a faint rim of sky
	# light so posts and blocks read as shaped (no textures, no passes).
	m.metallic = maxf(metal, 0.25)
	m.roughness = maxf(rough, 0.3)
	m.rim_enabled = true
	m.rim = 0.2
	m.rim_tint = 0.5
	m.clearcoat_enabled = true
	m.clearcoat = 0.3
	m.clearcoat_roughness = 0.35
	_mats[key] = m
	return m


const HAZARD_SHADER := """
shader_type spatial;
uniform vec4 col_a : source_color;
uniform vec4 col_b : source_color;
uniform float stripe = 0.8;
uniform float glow = 0.0;
varying vec3 op;
varying vec3 on;
void vertex() {
	op = VERTEX;
	on = NORMAL;
}
void fragment() {
	// Diagonal hazard bands on the sides, the plain colour on top.
	float s = step(0.5, fract((op.x + op.y + op.z) / stripe));
	vec3 c = abs(on.y) > 0.6 ? col_a.rgb * 0.85 : mix(col_a.rgb, col_b.rgb, s);
	ALBEDO = c;
	METALLIC = 0.2;
	ROUGHNESS = 0.42;
	SPECULAR = 0.45;
	EMISSION = c * (0.05 + 0.13 * glow);
}
"""
static var _hazard_shader: Shader


## Hazard paint for anything that moves or blocks the way: diagonal bands of
## a and b (amber/black, red/white), object space so they ride with it.
static func hazard(a: Color, b := Color("#15171B"), stripe := 0.8) -> ShaderMaterial:
	var key := "h%s_%s_%.2f_%.2f" % [a.to_html(), b.to_html(), stripe, glow_amount]
	if _mats.has(key):
		return _mats[key]
	if _hazard_shader == null:
		_hazard_shader = Shader.new()
		_hazard_shader.code = HAZARD_SHADER
	var m := ShaderMaterial.new()
	m.shader = _hazard_shader
	m.set_shader_parameter("col_a", a)
	m.set_shader_parameter("col_b", b)
	m.set_shader_parameter("stripe", stripe)
	m.set_shader_parameter("glow", glow_amount)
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


## A floodlight tower standing up out of the drop beside a deck: a slim
## gunmetal mast, a lamp head angled at `look` (parent-local), a red air
## beacon on top. Looks only; ~5 draws.
static func floodlight(parent: Node3D, base: Vector3, h: float, look: Vector3) -> void:
	var mast := cyl(parent, 0.22, 0.34, h, Transform3D(Basis(), base + Vector3.UP * h * 0.5), gloss(GRAPE, 0.45), 8)
	mast.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var top := base + Vector3.UP * h
	var d := look - top
	d.y = 0.0
	var yaw := atan2(d.x, d.z)
	var hb := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, 0.35)
	var head := box(parent, Vector3(3.2, 1.6, 0.5), Transform3D(hb, top + Vector3.UP * 0.6), gloss(NAVY, 0.5), null, false)
	head.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var face := box(parent, Vector3(2.9, 1.3, 0.06), Transform3D(hb, top + Vector3.UP * 0.6 + hb.z * 0.28), glow(Color(1.0, 0.97, 0.9), 2.6), null, false)
	face.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var bc := sphere(parent, 0.22, Transform3D(Basis(), top + Vector3.UP * 1.65), glow(PINK, 3.0))
	bc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Paint every deck shader under `root` with this round's edge glow.
static func set_glow(root: Node, g: float) -> void:
	glow_amount = g
	for n in root.find_children("*", "MeshInstance3D", true, false):
		var m := (n as MeshInstance3D).material_override
		if m is ShaderMaterial and (m as ShaderMaterial).shader == _deck_shader:
			(m as ShaderMaterial).set_shader_parameter("glow", g)
