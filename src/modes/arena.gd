class_name Arena
extends Node3D
## Battle arena: ten cars, one surface high above the city, last car on it
## wins. SKY ("Sky Arena"): a floating disc 64 m across hovering over a
## low-rise block on the edge of downtown, the towers all round, built from
## the city layout at start-up. (Rooftop Rumble was retired in 3.3.0 for the
## Sky Tournament: src/modes/tournament/.)
##
## No rails anywhere: off the edge is out. A car whose centre drops KO_DROP
## under the lowest deck is knocked out (credit to whoever hit it last, if
## that was in the last few seconds) and falls into the streets for real.
##
## Rivals are the player's own garage cars, driven by AIDriver aimed at a
## victim (direct pursuit, rams on) with an edge sense on top: they look
## ahead along their velocity and brake / turn in rather than drive off,
## unless they're carrying a hit.

signal knocked_out(car: Car, by: Car, place: int)
signal finished(winner: Car)

enum Kind { SKY }

const KO_DROP := 7.0
const CREDIT_WINDOW := 4.0
const N_CARS := 10
const SKY_R := 32.0
const SKY_H := 2.4
const SKY_ALT := 72.0       # metres above the street
signal crashed_down(car: Car, at: Vector3)
## Sudden death and the arena coming apart: HUD call-outs.
signal alert(text: String, warn: bool)

## Sky Arena: the disc's edge falls away in stages (each warned WARN_T s
## ahead with the doomed band strobing red) so every fight comes to a head.
const COLLAPSE_AT := [40.0, 62.0, 84.0, 106.0]
const COLLAPSE_R := [27.0, 22.5, 18.0, 14.0]
const WARN_T := 4.0
## Sudden death: every shove in the arena is this much harder.
const SUDDEN_PUSH := 1.4
var sudden_death := false
var time_skip := 0.0           # captures (--arena-time=s): jump the clock at GO
var sky_r := SKY_R
var _stage := 0
var _warned := -1
var _debris: Array = []        # [Node3D, velocity, spin axis, spin rate, age, keep (restore later)]
var _sky_cs: CylinderShape3D
var _sky_top_mat: ShaderMaterial
var _sky_rim: MeshInstance3D
var _sky_under: Node3D
var _sky_wall: MeshInstance3D
var powerups: ArenaPowerups

var kind := Kind.SKY
var layout: CityLayout
## Walkable pieces: {type:"disc"|"deck"|"bridge", xf:Transform3D (top-centre, deck
## frame), half:Vector2 (x/z half size; disc: radius in x), id}
var pieces: Array = []
var decks: Array = []          # indices into pieces (the disc)
var floor_y := 0.0             # lowest deck top
var centre := Vector3.ZERO
var built := false
var cars: Array = []           # every car in the battle, the player first
var alive: Array = []
var bots := {}                 # car instance id -> Bot
var kos := {}                  # car instance id -> knockouts made
var out_order: Array = []      # cars in the order they went out
var player: Car
var running := false
var time := 0.0
var countdown := 0.0		   # 3-2-1: everyone held on the brakes
const COUNTDOWN := 3.0
var rng := RandomNumberGenerator.new()
var _fallen: Array = []        # [car, seconds since KO]
var _body: StaticBody3D
var _touch_t := 0.0
static var _shader: Shader


func build(p_layout: CityLayout, p_kind: int) -> Arena:
	layout = p_layout
	kind = p_kind
	name = "Arena"
	_body = StaticBody3D.new()
	_body.collision_layer = 1 | (1 << 3)
	_body.collision_mask = 0
	add_child(_body)
	_build_sky()
	built = true
	return self


# ------------------------------------------------------------------ geometry

## Where the disc floats: the open spot nearest downtown whose buildings
## all stay well under it (so it reads as floating, with the towers around).
func _sky_site() -> Vector3:
	var grid := layout._building_grid()
	var best := Vector3(330, 0, -60)
	var best_s := INF
	var c0 := Vector3(CityLayout.CBD_CENTER.x, 0.0, CityLayout.CBD_CENTER.y)
	for gx in range(-14, 15):
		for gz in range(-14, 15):
			var p := c0 + Vector3(gx * 22.0, 0.0, gz * 22.0)
			if layout.is_water(p) or not layout.island.has_point(Vector2(p.x, p.z)):
				continue
			var g := layout.ground_y(p.x, p.z)
			var top := g + SKY_ALT
			var clear := true
			for k in 32:
				var a := TAU * k / 32.0
				for rr: float in [0.0, SKY_R * 0.35, SKY_R * 0.7, SKY_R, SKY_R + 8.0]:
					var q := p + Vector3(cos(a), 0.0, sin(a)) * rr
					for bd in grid.get(Vector2i(floori(q.x / 50.0), floori(q.z / 50.0)), []):
						for yy: float in [top - 22.0, top - 8.0, top + 4.0, top + 30.0]:
							if layout.inside(bd, Vector3(q.x, yy, q.z), 4.0):
								clear = false
								break
						if not clear:
							break
					if not clear:
						break
				if not clear:
					break
			if not clear:
				continue
			var s := p.distance_to(c0)
			if s < best_s:
				best_s = s
				best = Vector3(p.x, top, p.z)
	return best


func _build_sky() -> void:
	var at := _sky_site()
	centre = at
	floor_y = at.y
	var xf := Transform3D(Basis(), at)
	pieces.append({"type": "disc", "xf": xf, "half": Vector2(SKY_R, SKY_R)})
	decks.append(0)
	# Collision: one cylinder, top flush with `at`.
	var cs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = SKY_R
	cyl.height = SKY_H
	cs.shape = cyl
	cs.position = at - Vector3.UP * SKY_H * 0.5
	_body.add_child(cs)
	_sky_cs = cyl
	# Top: a disc with the arena markings (shader), then the hull under it.
	var top := MeshInstance3D.new()
	var tm := CylinderMesh.new()
	tm.top_radius = SKY_R
	tm.bottom_radius = SKY_R
	tm.height = SKY_H
	tm.radial_segments = 48
	tm.rings = 1
	top.mesh = tm
	_sky_top_mat = _deck_mat(0, Vector2(SKY_R, SKY_R))
	top.material_override = _sky_top_mat
	top.position = at - Vector3.UP * SKY_H * 0.5
	add_child(top)
	# The side wall at the current edge (the top's own wall is cut away with
	# the collapsed band).
	_sky_wall = MeshInstance3D.new()
	var wm := CylinderMesh.new()
	wm.top_radius = 1.0
	wm.bottom_radius = 1.0
	wm.height = SKY_H
	wm.radial_segments = 48
	wm.rings = 1
	wm.cap_top = false
	wm.cap_bottom = false
	_sky_wall.mesh = wm
	_sky_wall.material_override = _metal(Color(0.17, 0.18, 0.2))
	_sky_wall.position = top.position
	_sky_wall.scale = Vector3(SKY_R, 1.0, SKY_R)
	# Hidden until the edge first falls in: at full size it sat exactly on
	# the top's own wall and z-fought with it (as _set_sky_radius decides).
	_sky_wall.visible = false
	add_child(_sky_wall)
	# Everything under the deck hangs from one pivot (scaled with the disc).
	_sky_under = Node3D.new()
	_sky_under.name = "Under"
	_sky_under.position = at - Vector3.UP * SKY_H
	add_child(_sky_under)
	var hull := MeshInstance3D.new()
	var hm := CylinderMesh.new()
	hm.top_radius = SKY_R - 0.4
	hm.bottom_radius = SKY_R * 0.3
	hm.height = 13.0
	hm.radial_segments = 24
	hm.rings = 1
	hull.mesh = hm
	hull.material_override = _metal(Color(0.16, 0.17, 0.19))
	hull.position = -Vector3.UP * 6.5
	_sky_under.add_child(hull)
	# Glowing rim and thrusters (emissive only: no lights, cheap on phones).
	var rim := MeshInstance3D.new()
	var rm := TorusMesh.new()
	rm.inner_radius = SKY_R - 0.35
	rm.outer_radius = SKY_R + 0.25
	rm.rings = 64
	rm.ring_segments = 6
	rim.mesh = rm
	rim.material_override = _glow(Color(1.0, 0.62, 0.12), 2.5)
	rim.position = at - Vector3.UP * 0.9
	rim.name = "Rim"
	add_child(rim)
	_sky_rim = rim
	for k in 6:
		var a := TAU * k / 6.0 + 0.3
		var pod := MeshInstance3D.new()
		var pm := CylinderMesh.new()
		pm.top_radius = 2.4
		pm.bottom_radius = 1.6
		pm.height = 3.0
		pm.radial_segments = 12
		pod.mesh = pm
		pod.material_override = _metal(Color(0.24, 0.25, 0.28))
		pod.position = Vector3(cos(a) * SKY_R * 0.62, -4.0, sin(a) * SKY_R * 0.62)
		_sky_under.add_child(pod)
		var jet := MeshInstance3D.new()
		var jm := CylinderMesh.new()
		jm.top_radius = 1.4
		jm.bottom_radius = 0.2
		jm.height = 5.0
		jm.radial_segments = 12
		jet.mesh = jm
		jet.material_override = _glow(Color(0.35, 0.75, 1.0), 3.0, true)
		jet.position = pod.position - Vector3.UP * 4.0
		_sky_under.add_child(jet)
	var core := MeshInstance3D.new()
	var co := SphereMesh.new()
	co.radius = 3.5
	co.height = 5.0
	core.mesh = co
	core.material_override = _glow(Color(0.35, 0.75, 1.0), 4.0)
	core.position = -Vector3.UP * 13.0
	_sky_under.add_child(core)

func _box_mesh(size: Vector3, xf: Transform3D, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.transform = xf
	add_child(mi)

# ------------------------------------------------------------------ materials

func _deck_mat(shape: int, half: Vector2, base := Color(0.13, 0.135, 0.15)) -> Material:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = DECK_SHADER
	var m := ShaderMaterial.new()
	m.shader = _shader
	m.set_shader_parameter("shape", shape)
	m.set_shader_parameter("half_size", half)
	m.set_shader_parameter("base", Vector3(base.r, base.g, base.b))
	return m


func _metal(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.metallic = 0.6
	m.roughness = 0.45
	return m


func _glow(c: Color, e: float, fade := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = c * e if not fade else Color(c.r * e, c.g * e, c.b * e, 0.55)
	if fade:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


## Arena surface: dark grippy deck, a hazard band round the edge (the drop),
## faint panel seams, and the centre ring. shape 0 disc / 1 deck / 2 bridge.
const DECK_SHADER := """
shader_type spatial;
render_mode cull_back;
uniform int shape = 0;
uniform vec2 half_size = vec2(30.0);
uniform vec3 base = vec3(0.13, 0.135, 0.15);
uniform float doom_r = 0.0;
uniform float doom_all = 0.0;
varying vec3 lp;
varying vec3 ln;
void vertex() { lp = VERTEX; ln = NORMAL; }
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
void fragment() {
	if (shape == 0 && length(lp.xz) > half_size.x + 0.02) {
		discard;
	}
	if (ln.y < 0.5) {
		ALBEDO = vec3(0.17, 0.18, 0.2);
		METALLIC = 0.5;
		ROUGHNESS = 0.5;
	} else {
		vec2 p = lp.xz;
		float n = hash(floor(p * 3.0)) * 0.03;
		vec3 col = base + n;
		float edge;
		float along;
		if (shape == 0) {
			edge = half_size.x - length(p);
			along = atan(p.y, p.x) * half_size.x;
		} else if (shape == 1) {
			vec2 e = half_size - abs(p);
			edge = min(e.x, e.y);
			along = (e.x < e.y) ? p.y : p.x;
		} else {
			edge = half_size.x - abs(p.x);
			along = p.y;
		}
		// Panel seams.
		vec2 g = abs(fract(p / 4.0) - 0.5);
		col *= 1.0 - 0.18 * step(0.48, max(g.x, g.y));
		// Hazard band: amber / black chevrons along the edge (thinner on
		// narrow links).
		float band = min(1.6, half_size.x * 0.22);
		if (edge < band) {
			float s = step(0.5, fract((along + edge) / 2.2));
			col = mix(vec3(0.02), vec3(0.95, 0.6, 0.06), s);
		} else if (edge < band + 0.4) {
			col = vec3(0.85);
		}
		if (shape == 3) {
			// Kicker: big chevrons pointing up the ramp.
			float c = step(0.5, fract((p.y + abs(p.x) * 0.8) / 2.0));
			col = mix(vec3(0.03), base, c);
		} else if (shape != 2) {
			float r = length(p);
			float ring = min(half_size.x, half_size.y) * 0.32;
			if (abs(r - ring) < 0.35) col = vec3(0.85, 0.12, 0.1);
			if (r < 1.2) col = vec3(0.85);
		} else if (abs(p.x) < 0.15 && fract(p.y / 4.0) < 0.5) {
			col = vec3(0.8);
		}
		if (shape == 0 && doom_r > 0.0 && length(p) > doom_r) {
			// The band that's about to fall: strobing red.
			float pulse = 0.5 + 0.5 * sin(TIME * 14.0);
			col = mix(col, vec3(1.0, 0.08, 0.04), 0.45 + 0.4 * pulse);
			EMISSION = vec3(1.0, 0.1, 0.05) * pulse * 1.2;
		}
		if (doom_all > 0.0) {
			float pulse2 = 0.5 + 0.5 * sin(TIME * 14.0);
			col = mix(col, vec3(1.0, 0.08, 0.04), 0.45 + 0.4 * pulse2);
			EMISSION = vec3(1.0, 0.1, 0.05) * pulse2 * 1.2;
		}
		ALBEDO = col;
		ROUGHNESS = 0.82;
	}
}
"""


# ------------------------------------------------------------------ queries

## Index of the piece under p (within `slack` m of its top), or -1.
func piece_at(p: Vector3, inset := 0.0, slack := 3.0) -> int:
	for i in pieces.size():
		var pc: Dictionary = pieces[i]
		if pc.get("gone", false):
			continue
		var xf: Transform3D = pc["xf"]
		var half: Vector2 = pc["half"]
		var lp := xf.affine_inverse() * p
		if lp.y < -slack or lp.y > slack + 2.0:
			continue
		if pc["type"] == "disc":
			if Vector2(lp.x, lp.z).length() < half.x - inset:
				return i
		elif absf(lp.x) < half.x - inset and absf(lp.z) < half.y - inset:
			return i
	return -1


func on_surface(p: Vector3, inset := 0.0) -> bool:
	return piece_at(p, inset) >= 0


## Metres of deck ahead of p along dir before the drop (up to max_d).
func edge_dist(p: Vector3, dir: Vector3, max_d := 45.0) -> float:
	dir.y = 0.0
	dir = dir.normalized()
	var d := 1.5
	while d < max_d:
		var q := p + dir * d
		if piece_at(q, 0.8, 5.0) < 0:
			return d
		d += 1.5
	return max_d


## Nearest drop from p: [outward direction (flat, unit), metres to it]
## (on the piece under p, or the nearest deck).
func edge_out(p: Vector3) -> Array:
	if kind == Kind.SKY:
		var r := Vector3(p.x - centre.x, 0.0, p.z - centre.z)
		var l := r.length()
		return [r / l if l > 0.1 else Vector3.FORWARD, sky_r - l]
	var pi := piece_at(p, 0.0, 4.0)
	if pi < 0:
		pi = decks[deck_of(p)]
	var pc: Dictionary = pieces[pi]
	var xf: Transform3D = pc["xf"]
	var half: Vector2 = pc["half"]
	var lp := xf.affine_inverse() * p
	var ex := half.x - absf(lp.x)
	var ez := half.y - absf(lp.z)
	var dir: Vector3
	var dist: float
	if ex < ez or pc["type"] == "bridge":
		dir = xf.basis.x * signf(lp.x + 0.001)
		dist = ex
	else:
		dir = xf.basis.z * signf(lp.z + 0.001)
		dist = ez
	dir.y = 0.0
	return [dir.normalized(), dist]


## Deck a car is on or nearest (graph node index into `decks`).
func deck_of(p: Vector3) -> int:
	var pi := piece_at(p)
	if pi >= 0 and decks.has(pi):
		return decks.find(pi)
	var best := 0
	var bd := INF
	for k in decks.size():
		var o := (pieces[decks[k]]["xf"] as Transform3D).origin
		var d := Vector2(p.x - o.x, p.z - o.z).length() + absf(p.y - o.y) * 0.5
		if d < bd:
			bd = d
			best = k
	return best


## Start grid: ten slots spread over the arena, facing inward.
func slots() -> Array:
	var out: Array = []
	for i in N_CARS:
		var a := TAU * i / N_CARS + PI * 0.5
		var p := centre + Vector3(cos(a), 0.0, sin(a)) * SKY_R * 0.62 + Vector3.UP * 0.6
		out.append(Transform3D(Basis.looking_at((centre - p) * Vector3(1, 0, 1), Vector3.UP), p))
	return out


# ------------------------------------------------------------------ the battle

func begin(p_player: Car, rivals: Array, seed := -1, player_bot := false) -> void:
	if seed >= 0:
		rng.seed = seed
	else:
		rng.randomize()
	player = p_player
	cars = [player] + rivals
	alive = cars.duplicate()
	kos.clear()
	out_order.clear()
	bots.clear()
	_fallen.clear()
	time = 0.0
	countdown = COUNTDOWN
	running = true
	_restore()
	if powerups == null:
		powerups = ArenaPowerups.new()
		powerups.name = "Powerups"
		add_child(powerups)
		powerups.arena = self
	var sl := slots()
	for i in cars.size():
		var c: Car = cars[i]
		c.place(sl[i % sl.size()])
		kos[c.get_instance_id()] = 0
		if c == player:
			if not player.impact.is_connected(_on_player_impact):
				player.impact.connect(_on_player_impact)
		if c != player or player_bot:
			var b := Bot.new(c, self)
			b.aggression = rng.randf_range(0.7, 1.0)
			# (2026-12-12: sharper - "CPUs aren't good enough": quicker
			# re-targeting, and most charges near a drop are read.)
			b.reaction = rng.randf_range(0.2, 0.5) if Bot.smart else rng.randf_range(0.3, 0.7)
			b.dodge_skill = rng.randf_range(0.5, 0.85) if Bot.smart else rng.randf_range(0.25, 0.6)
			b.idle = i * 0.08  # a slightly staggered start
			bots[c.get_instance_id()] = b
			if c != player:
				c.impact.connect(_on_bot_impact.bind(c))
	powerups.begin(rng.randi())


## Parked: brakes on (under the 0.5 that means reverse) and the handbrake.
static func _hold(c: Car) -> void:
	c.throttle = 0.0
	c.brake = 0.45
	c.handbrake = true
	c.steer = 0.0


func stop() -> void:
	running = false


func rivals_alive() -> int:
	return alive.size() - (1 if player in alive else 0)


func place_of(c: Car) -> int:
	var i := out_order.find(c)
	return N_CARS - i if i >= 0 else 1


func knockouts(c: Car) -> int:
	return int(kos.get(c.get_instance_id(), 0))


## Puts a car the right way up where it is (or on the nearest deck).
func right_car(c: Car) -> void:
	var p := c.global_position
	if not on_surface(p, 1.0):
		var k := deck_of(p)
		p = (pieces[decks[k]]["xf"] as Transform3D).origin
	var f := -c.global_basis.z
	f.y = 0.0
	if f.length() < 0.1:
		f = Vector3.FORWARD
	c.place(Transform3D(Basis.looking_at(f.normalized(), Vector3.UP), Vector3(p.x, _top_y(p) + 0.8, p.z)))


func _top_y(p: Vector3) -> float:
	var i := piece_at(p, 0.0, 6.0)
	if i < 0:
		return floor_y
	var xf: Transform3D = pieces[i]["xf"]
	var lp := xf.affine_inverse() * p
	lp.y = 0.0
	return (xf * lp).y


func _physics_process(dt: float) -> void:
	# (Keeps going after the player is out: the others fight on behind the results.)
	if cars.is_empty():
		return
	if countdown > 0.0:
		countdown -= dt
		for c: Car in cars:
			_hold(c)
		if countdown <= 0.0:
			time += time_skip
		return
	time += dt
	if running:
		_hazards()
	if powerups:
		powerups.update(dt)
	# Who's touching whom (a slow bulldozing push never fires an impact).
	_touch_t -= dt
	if _touch_t <= 0.0:
		_touch_t = 0.1
		for c: Car in alive:
			if not is_instance_valid(c):
				continue
			for o in c.get_colliding_bodies():
				if o is Car and o != c and (o as Car) in cars:
					c.last_hit_by = o
					c.set_meta("hit_t", time)
	var space := get_world_3d().direct_space_state
	for i in range(alive.size() - 1, -1, -1):
		var c: Car = alive[i]
		if not is_instance_valid(c):
			alive.remove_at(i)
			continue
		var cp := c.global_position
		var pi_on := piece_at(cp, 0.0, 4.0)
		var off := pi_on < 0
		var ot: float = c.get_meta("off_t", 0.0)
		ot = ot + dt if off else 0.0
		c.set_meta("off_t", ot)
		if not off:
			c.set_meta("edge_at", cp)
		if cp.y < floor_y - KO_DROP or (off and ot > 1.2 and cp.y < floor_y - 1.0):
			# Out: well under the deck, or off it for a moment and below it.
			_knock_out(c)
			continue
		var b: Bot = bots.get(c.get_instance_id())
		if b:
			b.update(dt, space)
	for f in _fallen:
		f[1] += dt
	if alive.size() <= 1 and running:
		running = false
		finished.emit(alive[0] if alive.size() == 1 else null)


## A car fits at p: flat surface right under it at the deck's height, and
## nothing solid in a car-sized box over it.
func _slot_open(p: Vector3, xf: Transform3D) -> bool:
	var space := get_world_3d().direct_space_state
	var rq := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 3.0, p - Vector3.UP * 3.0, Car.RAY_MASK)
	var hit := space.intersect_ray(rq)
	if hit.is_empty() or absf((hit["position"] as Vector3).y - xf.origin.y) > 0.25 or (hit["normal"] as Vector3).y < 0.97:
		return false
	var sq := PhysicsShapeQueryParameters3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(3.0, 1.6, 6.0)
	sq.shape = box
	sq.transform = Transform3D(xf.basis, Vector3(p.x, xf.origin.y + 1.1, p.z))
	sq.collision_mask = 1 | (1 << 7)
	return space.intersect_shape(sq, 1).is_empty()

func _knock_out(c: Car) -> void:
	alive.erase(c)
	out_order.append(c)
	var by: Car = null
	if c.last_hit_by and is_instance_valid(c.last_hit_by) and c.last_hit_by != c \
			and c.last_hit_by in cars and time - float(c.get_meta("hit_t", -99.0)) < CREDIT_WINDOW:
		by = c.last_hit_by
		kos[by.get_instance_id()] = int(kos.get(by.get_instance_id(), 0)) + 1
	if OS.get_environment("ARENA_DEBUG") != "":
		var e: Vector3 = c.get_meta("edge_at", c.global_position)
		var pi := piece_at(e, 0.0, 4.0)
		print("KO %s t=%.1f by %s at %s piece %d %s" % [c.name, time, by.name if by else "-", e.snapped(Vector3.ONE),
			pi, pieces[pi].get("style", pieces[pi]["type"]) if pi >= 0 else "?"])
	bots.erase(c.get_instance_id())
	if c != player:
		c.throttle = 0.0
		c.steer = 0.0
		_fallen.append([c, 0.0])
	knocked_out.emit(c, by, alive.size() + 1)


## Rivals hit like the player does: a car driven into another at speed
## shoves it (so the bots can push each other, and you, over the edge).
func _on_bot_impact(strength: float, _at: Vector3, _n: Vector3, other: Object, me: Car) -> void:
	if cars.is_empty() or not (other is Car):
		return
	var oc := other as Car
	me.set_meta("hit_t", time)
	var pv := me.vel_before()
	var to := oc.global_position - me.global_position
	to.y = 0.0
	if to.length() < 0.1:
		return
	to = to.normalized()
	var closing := pv.dot(to) - oc.vel_before().dot(to)
	if closing < 5.0 or strength < 3.0:
		return
	oc.last_hit_by = me
	oc.set_meta("hit_t", time)
	var mb: Bot = bots.get(me.get_instance_id())
	if mb:
		mb.hit_t = time
	var weight := clampf(me.mass / maxf(oc.mass, 1.0), 0.6, 1.6) * float(me.spec.get("ram", 1.0)) * shove_mult(me, oc)
	var k := clampf((closing - 5.0) / 22.0, 0.0, 1.0)
	oc.linear_velocity += to * closing * (0.2 + 0.18 * k) * weight + Vector3.UP * (0.8 + 2.0 * k)
	oc.angular_velocity += Vector3(0.0, signf(pv.cross(to).y + 0.001) * (0.6 + 1.6 * k) * weight, 0.0)


func _on_player_impact(_s: float, _at: Vector3, _n: Vector3, other: Object) -> void:
	if running and other is Car:
		player.set_meta("hit_t", time)


func cleanup() -> void:
	running = false
	if player and is_instance_valid(player) and player.impact.is_connected(_on_player_impact):
		player.impact.disconnect(_on_player_impact)
	for c in cars:
		if is_instance_valid(c) and c != player:
			c.queue_free()
	cars.clear()
	alive.clear()
	bots.clear()
	_fallen.clear()
	if powerups:
		powerups.clear()
	_restore()


## Rival cars that fell more than a few seconds ago: gone (they've landed in
## the streets by then, the camera never goes back for them).
func _process(dt: float) -> void:
	_update_debris(dt)
	for i in range(_fallen.size() - 1, -1, -1):
		var f: Array = _fallen[i]
		var c: Car = f[0]
		if not is_instance_valid(c):
			_fallen.remove_at(i)
		elif f[1] > 9.0 or c.global_position.y < floor_y - 400.0:
			cars.erase(c)
			c.queue_free()
			_fallen.remove_at(i)


# ------------------------------------------------------------------ hazards

## How hard a shove from `by` lands on `victim` right now: sudden death,
## a SLAM charge (used up by this hit) and a SHIELD all count.
func shove_mult(by: Car, victim: Car) -> float:
	var m := SUDDEN_PUSH if sudden_death else 1.0
	if powerups:
		m *= powerups.on_shove(by, victim)
	return m


func _hazards() -> void:
	if _stage >= COLLAPSE_AT.size():
		return
	var t_fall: float = COLLAPSE_AT[_stage]
	if time >= t_fall - WARN_T and _warned < _stage:
		_warned = _stage
		_sky_top_mat.set_shader_parameter("doom_r", COLLAPSE_R[_stage])
		alert.emit("THE EDGE IS GOING  ·  GET TO THE MIDDLE", true)
	if time >= t_fall:
		_collapse_sky(_stage)
		_stage += 1


## The band outside COLLAPSE_R[stage] drops off the disc: collision, deck,
## wall, rim and underside all shrink, and the band falls away in pieces.
## Sky: the radius the edge is about to fall back to (0 when no warning).
func doom_r() -> float:
	if kind != Kind.SKY or _stage >= COLLAPSE_AT.size() or _warned < _stage:
		return 0.0
	return float(COLLAPSE_R[_stage])


func _collapse_sky(stage: int) -> void:
	var r0 := sky_r
	var r1: float = COLLAPSE_R[stage]
	sky_r = r1
	if not sudden_death:
		sudden_death = true
	_set_sky_radius(r1)
	pieces[0]["half"] = Vector2(r1, r1)
	alert.emit("THE EDGE FELL  ·  %d m ACROSS" % int(r1 * 2.0) if stage < COLLAPSE_AT.size() - 1 else "LAST STAND  ·  %d m ACROSS" % int(r1 * 2.0), false)
	# The band in pieces: slabs of deck (hazard-striped edge side up) that
	# tip and drop away.
	var n := 22
	var deck := _metal(Color(0.15, 0.155, 0.17))
	var stripe := _glow(Color(1.0, 0.55, 0.06), 1.6)
	for i in n:
		var a := TAU * (i + rng.randf() * 0.4) / n
		var rr := (r0 + r1) * 0.5
		var w := (r0 - r1)
		var arc := TAU * rr / n * 0.92
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(w, SKY_H, arc)
		mi.mesh = bm
		mi.material_override = deck if i % 3 else stripe
		add_child(mi)
		var dir := Vector3(cos(a), 0.0, sin(a))
		mi.global_transform = Transform3D(Basis(Vector3.UP, -a), centre + dir * rr - Vector3.UP * SKY_H * 0.5)
		var axis := Vector3(-dir.z, 0.0, dir.x)
		_debris.append([mi, dir * rng.randf_range(1.0, 4.0) + Vector3.UP * rng.randf_range(-1.0, 1.5), axis, rng.randf_range(0.6, 1.8), 0.0, false])


func _set_sky_radius(r: float) -> void:
	if _sky_cs == null:
		return
	_sky_cs.radius = r
	_sky_top_mat.set_shader_parameter("half_size", Vector2(r, r))
	_sky_top_mat.set_shader_parameter("doom_r", 0.0)
	_sky_wall.scale = Vector3(r, 1.0, r)
	_sky_wall.visible = r < SKY_R - 0.1
	var rm := _sky_rim.mesh as TorusMesh
	rm.inner_radius = r - 0.35
	rm.outer_radius = r + 0.25
	var k := r / SKY_R
	_sky_under.scale = Vector3(k, k, k)

func _update_debris(dt: float) -> void:
	for i in range(_debris.size() - 1, -1, -1):
		var d: Array = _debris[i]
		var n: Node3D = d[0]
		d[4] += dt
		if not is_instance_valid(n):
			_debris.remove_at(i)
			continue
		d[1] += Vector3.DOWN * 16.0 * dt
		n.global_position += (d[1] as Vector3) * dt
		if (d[2] as Vector3).length() > 0.1:
			n.global_basis = Basis((d[2] as Vector3).normalized(), float(d[3]) * dt) * n.global_basis
		if d[4] > 5.0:
			if d[5]:
				n.visible = false
			else:
				n.queue_free()
			_debris.remove_at(i)


## Everything back as built (a new battle in a kept arena).
func _restore() -> void:
	sudden_death = false
	_stage = 0
	_warned = -1
	sky_r = SKY_R
	for d in _debris:
		if is_instance_valid(d[0]) and not d[5]:
			(d[0] as Node).queue_free()
	_debris.clear()
	if not pieces.is_empty():
		pieces[0]["half"] = Vector2(SKY_R, SKY_R)
		_set_sky_radius(SKY_R)


## A rival's brain: who to hit, how to get there, and not driving off.
class Bot:
	var car: Car
	var arena: Arena
	var drv: AIDriver
	var target: Car
	var aggression := 0.85
	var reaction := 0.5
	var idle := 0.0
	var _think := 0.0
	var _upside := 0.0
	var _charge := 0.0              # committed to a hit (edge sense off)
	var _room := 45.0  # deck left ahead (m)
	var _room_t := 0.0
	var dodge_skill := 0.6          # chance of reading a charge in time
	var _dodge_t := 0.0
	var _dodge_dir := Vector3.ZERO
	var _threat_t := 0.0
	var _read := {}                 # attacker id -> already judged this charge
	var _sd := false
	var hit_t := -99.0              # when we last landed a hit (arena time)
	var _settle := 0.0              # braking after a hit near a drop
	## (A/B: ARENA_OLD_BOTS=1 turns the 2026-12 tactics off.)
	static var smart := OS.get_environment("ARENA_OLD_BOTS") == ""

	func _init(c: Car, a: Arena) -> void:
		car = c
		arena = a
		drv = AIDriver.new(c)
		drv.ram = true
		drv.avoid = false
		drv.skill = 0.92

	func update(dt: float, space: PhysicsDirectSpaceState3D) -> void:
		if idle > 0.0:
			idle -= dt
			Arena._hold(car)
			return
		# Upside down / on its side: put it back after a moment (the player gets the same).
		if car.upside_time > 1.6:
			_upside += dt
			if _upside > 0.4:
				arena.right_car(car)
				_upside = 0.0
		if arena.sudden_death and not _sd:
			_sd = true
			aggression = minf(1.0, aggression + 0.15)
			reaction *= 0.7
		# Someone charging at us near a drop: get out of the line.
		_threat_t -= dt
		if _threat_t <= 0.0 and smart:
			_threat_t = 0.12
			_check_threats()
		# Just hit someone near a drop: don't follow them over. Stop, then
		# back towards the middle (the victim's momentum does the rest).
		if smart and arena.time - hit_t < 0.15 and _settle <= 0.0:
			var hv := car.linear_velocity
			hv.y = 0.0
			if hv.length() > 4.0:
				var room := arena.edge_dist(car.global_position, hv, 30.0)
				var stop_d := hv.length_squared() / (2.0 * 9.0)
				if room < stop_d + 6.0:
					_settle = 0.55
					_charge = 0.0
		if _settle > 0.0:
			# (Steering in while it scrubs speed: a locked slide goes off too.)
			_settle -= dt
			var pi := arena.piece_at(car.global_position, 0.0, 4.0)
			drv.direct_target = (arena.pieces[pi]["xf"] as Transform3D).origin if pi >= 0 else arena.centre
			drv.direct_vel = Vector3.ZERO
			drv.speed_cap = 4.0
			drv.update(dt, space)
			_edge_sense()
			return
		if _dodge_t > 0.0:
			_dodge_t -= dt
			drv.direct_target = car.global_position + _dodge_dir * 14.0
			drv.direct_vel = Vector3.ZERO
			drv.speed_cap = 30.0
			drv.update(dt, space)
			car.throttle = 1.0
			car.brake = 0.0
			car.handbrake = false
			_edge_sense()
			return
		_think -= dt
		if _think <= 0.0 or target == null or not (target in arena.alive):
			_think = reaction + randf() * 0.6
			_pick_target()
		if target == null:
			Arena._hold(car)
			return
		var pos := car.global_position
		var tp := target.global_position
		var aim := tp
		var vel := target.linear_velocity
		# Hit them toward the drop: get round to the inside of a target near
		# an edge first, then drive through it outward.
		if aim == tp and smart:
			var eo := arena.edge_out(tp)
			var out: Vector3 = eo[0]
			var edist: float = eo[1]
			if edist < 12.0:
				var rel := pos - tp
				rel.y = 0.0
				var inside := -rel.dot(out)       # > 0: we're between it and the middle
				if inside < -2.0 and rel.length() > 8.0:
					# On the drop side: a hit from here pushes it to safety.
					# Swing round to the inside first.
					var stage := tp - out * 8.0
					if arena.on_surface(stage, 2.0):
						aim = stage
				elif inside > 2.0:
					# Lined up from the inside: drive it out over the edge.
					aim = tp + out * 3.0
		# A power-up crate close by (and nearer than the fight): grab it first.
		if (aim == tp or _pushing(aim, tp)) and arena.powerups and arena.powerups.status(car).is_empty():
			var cr := arena.powerups.nearest(pos, 24.0)
			if cr != Vector3.INF and cr.distance_to(pos) < tp.distance_to(pos) * 0.85:
				aim = cr
				vel = Vector3.ZERO
		# Sky: the band that's about to fall – get in off it.
		var doom := arena.doom_r()
		if doom > 0.0:
			var off_c := Vector2(pos.x - arena.centre.x, pos.z - arena.centre.z).length()
			if off_c > doom - 2.5:
				aim = arena.centre
				vel = Vector3.ZERO
		drv.direct_target = aim
		drv.direct_vel = vel
		# Only as fast as the deck ahead lets us stop (the bold ones cut it fine).
		_room_t -= dt
		if _room_t <= 0.0:
			_room_t = 0.1
			var hv := car.linear_velocity
			hv.y = 0.0
			var hd := hv if hv.length() > 3.0 else -car.global_basis.z
			_room = arena.edge_dist(pos, hd)
		var decel := 5.5 + 3.5 * aggression
		var v_room := sqrt(2.0 * decel * maxf(0.0, _room - 3.0))
		var base := (25.0 if arena.kind == Kind.SKY else 20.0) * (0.8 + 0.2 * aggression)
		drv.speed_cap = clampf(v_room, 5.0, base)
		drv.update(dt, space)
		# Charging: close and lined up on the target, keep the foot down.
		var to := tp - pos
		to.y = 0.0
		var fwd := -car.global_basis.z
		fwd.y = 0.0
		var lined := to.length() < 14.0 and fwd.normalized().dot(to.normalized()) > 0.8 and (aim == tp or _pushing(aim, tp)) \
			and to.length() < _room + 3.0 * aggression
		_charge = 0.6 if lined else maxf(0.0, _charge - dt)
		if _charge > 0.0:
			car.throttle = 1.0
			car.brake = 0.0
		_edge_sense()

	## Look ahead along the velocity: if that point is off the arena, brake
	## and steer for the middle (unless mid-charge on a target near us).
	func _edge_sense() -> void:
		var pos := car.global_position
		var v := car.linear_velocity
		v.y = 0.0
		var sp := v.length()
		var look := 2.5 + sp * (0.55 + 0.25 * (1.0 - aggression))
		var dir := v.normalized() if sp > 1.0 else -car.global_basis.z
		dir.y = 0.0
		var ahead := pos + dir.normalized() * look
		var nose := pos - car.global_basis.z * 3.5
		var safe_ahead := arena.on_surface(ahead, 1.0)
		var safe_nose := arena.on_surface(nose, 0.6)
		if safe_ahead and safe_nose:
			return
		if _charge > 0.0 and target and target.global_position.distance_to(pos) < 7.0 and safe_nose and sp < 14.0 \
				and (not smart or sp * sp / 18.0 < arena.edge_dist(pos, dir, 30.0) - 1.5):
			return
		# Toward the middle of whatever we're on.
		var pi := arena.piece_at(pos, 0.0, 4.0)
		var mid: Vector3 = (arena.pieces[pi]["xf"] as Transform3D).origin if pi >= 0 else arena.centre
		if pi >= 0 and arena.pieces[pi]["type"] == "bridge":
			# On a bridge the middle is the centre line, ahead.
			var bx: Transform3D = arena.pieces[pi]["xf"]
			var along := -bx.basis.z
			mid = bx.origin + along * (pos - bx.origin).dot(along) + along * signf(along.dot(dir) + 0.001) * 8.0
		var to := mid - pos
		to.y = 0.0
		var fwd := -car.global_basis.z
		fwd.y = 0.0
		var ang := fwd.normalized().signed_angle_to(to.normalized(), Vector3.UP)
		var going_fwd := car.forward_speed > 0.0
		if not safe_nose and car.forward_speed > -1.0:
			# Nose over the edge: back off it, steering to swing the nose in.
			car.throttle = 0.0
			car.brake = 1.0
			car.steer = clampf(ang * 1.5, -1.0, 1.0)
			car.handbrake = false
			return
		car.steer = clampf(-ang * 1.6, -1.0, 1.0)
		if going_fwd and absf(ang) > 0.5 and sp > 6.0:
			car.throttle = 0.0
			car.brake = clampf(sp / 18.0, 0.3, 1.0)
		else:
			car.throttle = 0.5
			car.brake = 0.0

	## aim is a push-line point round the target (not a route waypoint).
	func _pushing(aim: Vector3, tp: Vector3) -> bool:
		return Vector2(aim.x - tp.x, aim.z - tp.z).length() < 10.0 and absf(aim.y - tp.y) < 2.0

	func _check_threats() -> void:
		var pos := car.global_position
		var my_v := car.linear_velocity
		for c: Car in arena.alive:
			if c == car or not is_instance_valid(c):
				continue
			var rel := pos - c.global_position
			rel.y = 0.0
			var d := rel.length()
			if d < 2.5 or d > 18.0:
				continue
			var v := c.linear_velocity
			v.y = 0.0
			var sp := v.length()
			if sp < 6.0:
				continue
			var u := rel / d
			var closing := v.dot(u) - my_v.dot(u)
			if closing < 7.0 or v.normalized().dot(u) < 0.95:
				continue
			var slam := arena.powerups != null and arena.powerups.left(c, "slam") > 0.0
			var room := arena.edge_dist(pos, v, 30.0)
			if room > (20.0 if slam else 7.0):
				continue
			# One judgement per charge: read it or not.
			var key := c.get_instance_id()
			if _read.has(key) and arena.time - float(_read[key]) < 1.5:
				continue
			_read[key] = arena.time
			if randf() > dodge_skill:
				continue
			var side := Vector3(-v.z, 0.0, v.x).normalized()
			var mid := arena.centre
			var pi := arena.piece_at(pos, 0.0, 4.0)
			if pi >= 0:
				mid = (arena.pieces[pi]["xf"] as Transform3D).origin
			if side.dot(mid - pos) < 0.0:
				side = -side
			_dodge_dir = (side * 0.85 + (mid - pos).normalized() * 0.3).normalized()
			_dodge_t = 0.65
			return

	func _pick_target() -> void:
		var pos := car.global_position
		var best: Car = null
		var bs := INF
		for c: Car in arena.alive:
			if c == car or not is_instance_valid(c):
				continue
			var d := c.global_position.distance_to(pos)
			# Everybody likes hitting the player a bit more; a car near an
			# edge is a juicier target.
			if c == arena.player:
				d *= 0.85
			# Near a drop, on its back, or with no shield: easier to finish.
			if not smart:
				if not arena.on_surface(c.global_position, 6.0):
					d *= 0.7
			var ed: float = arena.edge_out(c.global_position)[1]
			var slam_me := arena.powerups != null and arena.powerups.left(car, "slam") > 0.0
			var lo := 0.35 if slam_me else 0.55
			if not smart:
				lo = 1.0
			d *= lo + (1.0 - lo) * clampf(ed / 14.0, 0.0, 1.0)
			if c.upside_time > 0.4:
				d *= 0.6
			if arena.powerups and arena.powerups.left(c, "shield") > 0.0:
				d *= 1.6
			# Spread out: a car already being hunted by two others is less appealing.
			var hunters := 0
			for b: Bot in arena.bots.values():
				if b != self and b.target == c:
					hunters += 1
			d *= 1.0 + 0.4 * maxf(0.0, hunters - 1.0)
			d += randf() * 10.0
			if d < bs:
				bs = d
				best = c
		target = best
