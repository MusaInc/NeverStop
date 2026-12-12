class_name TourneyRace
extends Node3D
## Round type 1: an obstacle race in the sky. Start grid, six obstacles drawn
## at random from the pool (and their order, timing and the bends between
## them), finish arch. Everything moves as a pure function of the round clock
## `t`, so a second machine with the same seed and clock draws the same
## course (see docs/TOURNAMENT.md).
##
## Course-local frame: each segment starts at seg.xf and runs along its -Z for
## seg.length; x is across (+ right), deck tops at y = 0.

const POOL := ["spin", "hammer", "sweep", "gates", "crumble", "tilt", "bridge", "blink", "jump", "strike"]
const N_OBSTACLES := 6
const FALL_Y := -24.0            # below the deck: fallen (respawn at the last checkpoint)
const NAMES := ["Skyline Circuit", "High Line Run", "Sunset Sprint", "Stormfront Run", "Night Shift",
	"Rooftop Rush", "Overpass Gauntlet", "Redline Run"]

var title := ""
var segs: Array = []
var total := 0.0
var rng := RandomNumberGenerator.new()
var body: StaticBody3D           # every static deck/rail
var t := 0.0
var cars: Array = []             # live racers this tick (set by the tournament)
var finish_z := -6.0             # finish line, local to the last segment


func build(seed: int) -> TourneyRace:
	rng.seed = seed
	name = "RaceCourse"
	title = NAMES[rng.randi() % NAMES.size()]
	body = TourneyKit.static_body(self)
	body.name = "Decks"
	var pool: Array = POOL.duplicate()
	for i in pool.size():
		var j := rng.randi_range(i, pool.size() - 1)
		var tmp = pool[i]
		pool[i] = pool[j]
		pool[j] = tmp
	var picks: Array = pool.slice(0, N_OBSTACLES)
	# The jump is never first (the pack is still bunched up), nor last.
	var ji := picks.find("jump")
	if ji == 0 or ji == picks.size() - 1:
		var k := 2
		var tmp2 = picks[k]
		picks[k] = picks[ji]
		picks[ji] = tmp2
	# Nor is a narrow one (hammers, turntables): the first obstacle has to
	# take 24 cars at once.
	if picks[0] in ["hammer", "spin", "bridge", "strike"]:
		for k2 in range(1, picks.size()):
			if not (picks[k2] in ["hammer", "spin", "bridge", "jump", "strike"]):
				var tmp3 = picks[0]
				picks[0] = picks[k2]
				picks[k2] = tmp3
				break
	var xf := Transform3D()
	_add(StartSeg.new(), xf)
	for i in picks.size():
		_add(RunSeg.new(), _end_of(segs[-1]))
		_add(_make(picks[i]), _end_of(segs[-1]))
	_add(RunSeg.new(), _end_of(segs[-1]))
	_add(FinishSeg.new(), _end_of(segs[-1]))
	var s := 0.0
	for sg in segs:
		sg.s0 = s
		s += sg.length
	total = s
	_dress()
	return self


func _make(kind: String) -> Seg:
	match kind:
		"spin": return SpinSeg.new()
		"hammer": return HammerSeg.new()
		"sweep": return SweepSeg.new()
		"gates": return GateSeg.new()
		"crumble": return CrumbleSeg.new()
		"tilt": return TiltSeg.new()
		"bridge": return BridgeSeg.new()
		"blink": return BlinkSeg.new()
		"strike": return StrikeSeg.new()
	return JumpSeg.new()


func _add(sg: Seg, xf: Transform3D) -> void:
	sg.c = self
	sg.xf = xf
	sg.index = segs.size()
	sg.root = Node3D.new()
	sg.root.name = "%d_%s" % [segs.size(), sg.kind]
	sg.root.transform = xf
	add_child(sg.root)
	sg.build(rng)
	segs.append(sg)


## Where the next segment starts: the end of this one, turned through the
## bend the run segment asked for (about the joint, covered by a pad).
func _end_of(sg: Seg) -> Transform3D:
	var e: Transform3D = sg.xf * Transform3D(Basis(), Vector3(0.0, sg.exit_drop, -sg.length))
	return e * Transform3D(Basis(Vector3.UP, sg.bend), Vector3.ZERO)


## Floodlight towers rising out of the drop beside the obstacles, aimed
## at the deck (no collision; cheap).
func _dress() -> void:
	for sg in segs:
		if sg.kind == "run" or sg.kind == "start":
			continue
		for side in [-1.0, 1.0]:
			if rng.randf() < 0.6:
				var z := -rng.randf_range(sg.length * 0.2, sg.length * 0.8)
				var p := Vector3(side * (sg.width * 0.5 + rng.randf_range(9.0, 15.0)), -34.0, z)
				TourneyKit.floodlight(sg.root, p, rng.randf_range(44.0, 52.0), Vector3(0.0, 0.0, z))


# ------------------------------------------------------------------ queries

## Course distance of a world point (s), and which segment, from a hint index.
func locate(p: Vector3, hint := 0) -> Vector2:
	var cl := global_transform.affine_inverse() * p
	var best_i := -1
	var best_d := INF
	for k in range(maxi(0, hint - 1), mini(segs.size(), hint + 3)):
		var sg: Seg = segs[k]
		var lp := sg.xf.affine_inverse() * cl
		var dz := 0.0
		if lp.z > 1.0:
			dz = lp.z - 1.0
		elif lp.z < -sg.length - 1.0:
			dz = -sg.length - 1.0 - lp.z
		var dx := maxf(0.0, absf(lp.x) - sg.width * 0.5)
		var d := dz * 2.0 + dx + absf(lp.y) * 0.1
		if d < best_d:
			best_d = d
			best_i = k
	if best_i < 0:
		return Vector2(0.0, 0.0)
	var sb: Seg = segs[best_i]
	var lq := sb.xf.affine_inverse() * cl
	return Vector2(sb.s0 + clampf(-lq.z, 0.0, sb.length), best_i)


func seg_local(i: int, p: Vector3) -> Vector3:
	return (segs[i] as Seg).xf.affine_inverse() * (global_transform.affine_inverse() * p)


func to_world(i: int, lp: Vector3) -> Vector3:
	return global_transform * ((segs[i] as Seg).xf * lp)


func seg_basis(i: int) -> Basis:
	return global_transform.basis * (segs[i] as Seg).xf.basis


## Fallen: well under the deck it was over.
func fallen(p: Vector3, i: int) -> bool:
	return seg_local(i, p).y < FALL_Y


func finished(p: Vector3, i: int) -> bool:
	return i == segs.size() - 1 and seg_local(i, p).z < finish_z


## Grid slots on the start deck (front row first).
func start_slots(n: int) -> Array:
	var out: Array = []
	var sg: Seg = segs[0]
	for k in n:
		var row := k / 4
		var col := k % 4
		var x := -9.6 + col * 6.4 + (1.6 if row % 2 == 1 else 0.0) - 0.8
		var z := -sg.length + 8.0 + row * 6.4
		out.append(Transform3D(seg_basis(0), to_world(0, Vector3(x, 0.7, z))))
	return out


## A respawn spot at checkpoint segment i (spread across the deck).
func respawn_at(i: int, slot: int) -> Transform3D:
	# Checkpoints are the run decks (and the start); fall back to the nearest one before.
	var k := i
	while k > 0 and not (segs[k] as Seg).checkpoint:
		k -= 1
	var sg: Seg = segs[k]
	var x := (float(slot % 5) - 2.0) * (sg.width * 0.17)
	var z := -minf(5.0 + (slot / 5) * 6.0, sg.length - 3.0)
	return Transform3D(seg_basis(k), to_world(k, Vector3(x, 1.0, z)))


func checkpoint_of(i: int) -> int:
	var k := i
	while k > 0 and not (segs[k] as Seg).checkpoint:
		k -= 1
	return k


## Bot guidance: where to aim and how fast, for a car at p on segment i.
## `who` carries the bot's lane, nerve and focus.
func advise(p: Vector3, i: int, who: Dictionary) -> Dictionary:
	var sg: Seg = segs[i]
	var lp := seg_local(i, p)
	var a: Dictionary = sg.advise(lp, who)
	var x: float = a.get("x", float(who.get("lane", 0.0)))
	var look: float = a.get("look", 9.0)
	var z := lp.z - look
	var tgt: Vector3
	if z < -sg.length and i + 1 < segs.size():
		var nx: Seg = segs[i + 1]
		# Asked from where we really are (z > 0 = still short of it), so
		# timed obstacles can judge when we'll get there.
		var na: Dictionary = nx.advise(Vector3(x, 0.0, maxf(lp.z + sg.length, 0.5)), who)
		var x2: float = na.get("x", float(who.get("lane", 0.0)))
		tgt = to_world(i + 1, Vector3(lerpf(x, x2, 0.6), 0.0, -(-sg.length - z)))
		a["cap"] = minf(float(a.get("cap", 99.0)), float(na.get("entry_cap", 99.0)))
	else:
		tgt = to_world(i, Vector3(x, 0.0, maxf(z, -sg.length - 4.0)))
	a["target"] = tgt
	return a


func _physics_process(dt: float) -> void:
	t += dt
	for sg in segs:
		sg.tick(t, dt)


func _process(dt: float) -> void:
	# Bobbing balloons and turning rings (cosmetic).
	var tt := Time.get_ticks_msec() / 1000.0
	for sg in segs:
		for n in sg.root.get_children():
			if n.has_meta("bob"):
				var ph: float = n.get_meta("bob")
				n.position.y += sin(tt * 0.9 + ph) * 0.006
			elif n.has_meta("spin"):
				n.rotate_object_local(Vector3.FORWARD, float(n.get_meta("spin")) * dt)


## Cars over a local rect of segment `sg` (for triggers).
func cars_on(sg: Seg, x0: float, x1: float, z0: float, z1: float, ymax := 3.0) -> Array:
	var out: Array = []
	var inv := (global_transform * sg.xf).affine_inverse()
	for c in cars:
		if not is_instance_valid(c):
			continue
		var lp: Vector3 = inv * (c as Node3D).global_position
		if lp.x >= x0 and lp.x <= x1 and lp.z <= z0 and lp.z >= z1 and lp.y > -2.5 and lp.y < ymax:
			out.append(c)
	return out


# ================================================================== segments

class Seg:
	extends RefCounted
	var c: TourneyRace
	var kind := "run"
	var label := ""
	var index := 0
	var length := 20.0
	var width := 22.0
	var xf := Transform3D()
	var root: Node3D
	var s0 := 0.0
	var bend := 0.0         # yaw to the next segment (rad)
	var exit_drop := 0.0    # the next segment starts this much higher (+) / lower (-)
	var checkpoint := false

	func build(_r: RandomNumberGenerator) -> void:
		pass

	func tick(_t: float, _dt: float) -> void:
		pass

	func advise(_lp: Vector3, who: Dictionary) -> Dictionary:
		return {"x": float(who.get("lane", 0.0)) * width * 0.3, "cap": 99.0}

	## Plain deck with a pattern; collision on the course's static body.
	func deck(size: Vector2, at_z: float, a: Color, b: Color, e: Color, pattern := 0, stripe := 4.0, x := 0.0, y := 0.0) -> MeshInstance3D:
		var dxf := Transform3D(Basis(), Vector3(x, y - 0.7, at_z))
		var mi := TourneyKit.box(root, Vector3(size.x, 1.4, size.y), dxf, TourneyKit.deck_mat(a, b, e, size * 0.5, pattern, stripe))
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(size.x, 1.4, size.y)
		cs.shape = sh
		cs.transform = xf * dxf
		c.body.add_child(cs)
		return mi

	## Rails along both sides of a local stretch z0 > z1.
	func rails(z0: float, z1: float, half: float) -> void:
		for s in [-1.0, 1.0]:
			_rail(Vector3(s * (half - 0.3), 0.0, z0), Vector3(s * (half - 0.3), 0.0, z1))

	func _rail(a: Vector3, b: Vector3) -> void:
		# Visuals under root (local), collision on the course body (course frame).
		var holder := Node3D.new()
		root.add_child(holder)
		TourneyKit.rail(holder, null, a, b)
		var d := b - a
		var l := d.length()
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(0.6, 0.9, l)
		cs.shape = sh
		cs.transform = xf * Transform3D(Basis.looking_at(d / l, Vector3.UP), (a + b) * 0.5 + Vector3.UP * 0.45)
		c.body.add_child(cs)

	## Under-structure: a dark keel and a glow strip, so decks read as solid things in the sky.
	func keel(size: Vector2, at_z: float, x := 0.0) -> void:
		var k := TourneyKit.box(root, Vector3(size.x * 0.55, 2.4, size.y * 0.8), Transform3D(Basis(), Vector3(x, -2.6, at_z)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), null, false)
		k.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	## Big lettering board over the entry (name of the obstacle).
	func sign_board(text: String, col: Color) -> void:
		var z := -0.5
		for s in [-1.0, 1.0]:
			TourneyKit.box(root, Vector3(0.8, 9.0, 0.8), Transform3D(Basis(), Vector3(s * (width * 0.5 + 1.2), 4.5, z)), TourneyKit.gloss(TourneyKit.CREAM, 0.4), null)
		TourneyKit.box(root, Vector3(width + 3.2, 2.2, 0.6), Transform3D(Basis(), Vector3(0.0, 9.6, z)), TourneyKit.gloss(col, 0.3), null)
		var l := Label3D.new()
		l.text = text
		l.font = UiStyle.font("black")
		l.font_size = 96
		l.pixel_size = 0.012
		l.outline_size = 18
		l.outline_modulate = TourneyKit.NAVY
		l.modulate = Color.WHITE
		l.position = Vector3(0.0, 9.6, z + 0.35)
		l.rotation.y = PI
		l.double_sided = false
		root.add_child(l)
		var l2 := l.duplicate() as Label3D
		l2.position = Vector3(0.0, 9.6, z - 0.35)
		l2.rotation.y = 0.0
		root.add_child(l2)


# ---------------------------------------------------------------- start / run / finish

class StartSeg:
	extends Seg

	func build(_r: RandomNumberGenerator) -> void:
		kind = "start"
		label = "Start"
		length = 50.0
		width = 27.0
		checkpoint = true
		deck(Vector2(width, length), -length * 0.5, TourneyKit.GRAPE, TourneyKit.CREAM, TourneyKit.LEMON, 1, 6.4)
		keel(Vector2(width, length), -length * 0.5)
		rails(-1.0, -length, width * 0.5)
		_rail(Vector3(-width * 0.5 + 0.3, 0.0, -0.3), Vector3(width * 0.5 - 0.3, 0.0, -0.3))
		# The start gantry at the front of the grid: pillars, beam and lights.
		for s in [-1.0, 1.0]:
			TourneyKit.box(root, Vector3(1.2, 10.0, 1.2), Transform3D(Basis(), Vector3(s * (width * 0.5 + 1.0), 5.0, -length + 1.0)), TourneyKit.gloss(TourneyKit.PINK, 0.3))
		TourneyKit.box(root, Vector3(width + 3.4, 2.0, 1.2), Transform3D(Basis(), Vector3(0.0, 10.4, -length + 1.0)), TourneyKit.gloss(TourneyKit.NAVY, 0.5))
		for k in 5:
			var lamp := TourneyKit.sphere(root, 0.55, Transform3D(Basis(), Vector3(-4.0 + k * 2.0, 10.4, -length + 0.3)), TourneyKit.glow(Color(0.2, 0.05, 0.05), 1.0))
			lamp.name = "Lamp%d" % k
			lamp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	func advise(_lp: Vector3, who: Dictionary) -> Dictionary:
		return {"x": clampf(_lp.x, -8.0, 8.0) * 0.6 + float(who.get("lane", 0.0)) * 3.0, "cap": 99.0, "look": 12.0}

	## Countdown lights: n of 5 lit red, then all green at GO (n < 0).
	func lights(n: int) -> void:
		for k in 5:
			var lamp := root.get_node_or_null("Lamp%d" % k) as MeshInstance3D
			if lamp:
				var col := Color(0.2, 0.05, 0.05)
				if n < 0:
					col = TourneyKit.GO
				elif k < n:
					col = Color(1.0, 0.12, 0.1)
				lamp.material_override = TourneyKit.glow(col, 1.0 if col.v < 0.3 else 3.0)


class RunSeg:
	extends Seg
	var boost := false

	func build(r: RandomNumberGenerator) -> void:
		kind = "run"
		length = r.randf_range(20.0, 28.0)
		width = 22.0
		checkpoint = true
		bend = deg_to_rad(r.randf_range(-26.0, 26.0))
		var cols := [[TourneyKit.CYAN, TourneyKit.CREAM, TourneyKit.PINK], [TourneyKit.LIME, TourneyKit.CREAM, TourneyKit.GRAPE],
			[TourneyKit.TANGERINE, TourneyKit.CREAM, TourneyKit.CYAN], [TourneyKit.LEMON, TourneyKit.CREAM, TourneyKit.PINK]]
		var cc: Array = cols[r.randi() % cols.size()]
		deck(Vector2(width, length), -length * 0.5, cc[0], cc[1], cc[2], 0, 3.0)
		keel(Vector2(width, length), -length * 0.5)
		rails(-0.5, -length + 0.5, width * 0.5)
		# The joint pad that covers the bend's outside corner.
		var pad := TourneyKit.disc(root, width * 0.5 + 1.0, 1.4, Transform3D(Basis(), Vector3(0.0, -0.002, -length)),
			TourneyKit.deck_mat(cc[0], cc[1], cc[2], Vector2(width, width) * 0.5, 3, 3.0, width * 0.5 + 1.0), null, 32)
		var cs := CollisionShape3D.new()
		var sh := CylinderShape3D.new()
		sh.radius = width * 0.5 + 1.0
		sh.height = 1.4
		cs.shape = sh
		cs.transform = xf * Transform3D(Basis(), Vector3(0.0, -0.702, -length))
		c.body.add_child(cs)
		pad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# Boost chevrons now and then: a shove forward for whoever drives over.
		boost = r.randf() < 0.45
		if boost:
			for k in 3:
				var ch := TourneyKit.box(root, Vector3(7.0, 0.06, 1.2), Transform3D(Basis(), Vector3(0.0, 0.04, -length * 0.5 + 2.0 - k * 1.8)), TourneyKit.glow(TourneyKit.LEMON, 2.4), null, false)
				ch.name = "Chevron%d" % k

	func tick(_t: float, dt: float) -> void:
		if not boost:
			return
		var z0 := -length * 0.5 + 3.0
		for car in c.cars_on(self, -4.0, 4.0, z0, z0 - 5.0, 2.0):
			var fwd := -c.seg_basis(index).z
			var v: Vector3 = car.linear_velocity
			if v.dot(fwd) < 30.0:
				car.apply_central_force(fwd * car.mass * 16.0)

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var lane := float(who.get("lane", 0.0)) * 6.0
		if boost and float(who.get("focus", 0.5)) > 0.6:
			lane *= 0.4
		return {"x": lerpf(clampf(lp.x, -8.0, 8.0), lane, 0.5), "cap": 99.0, "look": 11.0}


class FinishSeg:
	extends Seg

	func build(_r: RandomNumberGenerator) -> void:
		kind = "finish"
		label = "Finish"
		length = 34.0
		width = 26.0
		checkpoint = true
		c.finish_z = -6.0
		deck(Vector2(width, length), -length * 0.5, TourneyKit.LEMON, TourneyKit.CREAM, TourneyKit.PINK, 1, 3.25)
		keel(Vector2(width, length), -length * 0.5)
		rails(-0.5, -length, width * 0.5)
		_rail(Vector3(-width * 0.5 + 0.3, 0.0, -length + 0.3), Vector3(width * 0.5 - 0.3, 0.0, -length + 0.3))
		# Chequered line and the arch.
		var line := TourneyKit.box(root, Vector3(width - 1.0, 0.05, 2.0), Transform3D(Basis(), Vector3(0.0, 0.03, -6.0)),
			TourneyKit.deck_mat(Color.WHITE, Color(0.05, 0.05, 0.08), Color.WHITE, Vector2(width - 1.0, 2.0) * 0.5, 1, 1.0), null, false)
		line.name = "Line"
		for s in [-1.0, 1.0]:
			TourneyKit.box(root, Vector3(1.6, 12.0, 1.6), Transform3D(Basis(), Vector3(s * (width * 0.5 + 1.2), 6.0, -6.0)), TourneyKit.gloss(TourneyKit.PINK, 0.25))
			TourneyKit.sphere(root, 1.4, Transform3D(Basis(), Vector3(s * (width * 0.5 + 1.2), 12.6, -6.0)), TourneyKit.glow(TourneyKit.LEMON, 2.5))
		TourneyKit.box(root, Vector3(width + 4.0, 3.0, 1.4), Transform3D(Basis(), Vector3(0.0, 12.0, -6.0)), TourneyKit.gloss(TourneyKit.NAVY, 0.5))
		var l := Label3D.new()
		l.text = "FINISH"
		l.font = UiStyle.font("black")
		l.font_size = 140
		l.pixel_size = 0.02
		l.outline_size = 24
		l.outline_modulate = TourneyKit.PINK
		l.position = Vector3(0.0, 12.0, -5.2)
		l.rotation.y = PI
		root.add_child(l)

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		return {"x": clampf(lp.x, -9.0, 9.0) * 0.7 + float(who.get("lane", 0.0)) * 2.0, "cap": 99.0, "look": 12.0}


# ---------------------------------------------------------------- obstacles

## Spinning turntables over the drop, side by side down the course.
class SpinSeg:
	extends Seg
	var discs: Array = []      # [AnimatableBody3D, omega, centre z]
	const R := 10.0

	func build(r: RandomNumberGenerator) -> void:
		kind = "spin"
		label = "Turntables"
		var n := 3
		length = n * (2.0 * R + 0.8) + 0.8
		width = 2.0 * R
		sign_board("TURNTABLES", TourneyKit.PINK)
		var dir := 1.0 if r.randf() < 0.5 else -1.0
		for k in n:
			var z := -(0.8 + R + k * (2.0 * R + 0.8))
			var b := TourneyKit.mover(root, TourneyKit.FLOOR_LAYER, "Disc%d" % k)
			b.position = Vector3(0.0, 0.0, z)
			var col: Color = [TourneyKit.CYAN, TourneyKit.PINK, TourneyKit.LIME][k % 3]
			TourneyKit.disc(b, R, 1.4, Transform3D(), TourneyKit.deck_mat(col, TourneyKit.CREAM, TourneyKit.LEMON, Vector2(R, R), 3, 2.5, R), b, 40)
			# Bumper posts on the rim turn with it.
			for p in 4:
				var a := TAU * p / 4.0 + 0.4
				var post := Transform3D(Basis(), Vector3(cos(a) * (R - 1.6), 0.6, sin(a) * (R - 1.6)))
				TourneyKit.cyl(b, 0.7, 0.8, 1.2, post, TourneyKit.gloss(TourneyKit.LEMON, 0.3), 12)
				var cs := CollisionShape3D.new()
				var sh := CylinderShape3D.new()
				sh.radius = 0.75
				sh.height = 1.2
				cs.shape = sh
				cs.transform = post
				b.add_child(cs)
			TourneyKit.cyl(b, 1.2, 3.2, 6.0, Transform3D(Basis(), Vector3(0.0, -4.4, 0.0)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), 12)
			discs.append([b, dir * r.randf_range(0.36, 0.56), z])
			dir = -dir

	func tick(tt: float, _dt: float) -> void:
		for d in discs:
			(d[0] as AnimatableBody3D).rotation.y = float(d[1]) * tt

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var focus := float(who.get("focus", 0.5))
		var look := 8.0
		var x := float(who.get("lane", 0.0)) * (2.5 if focus > 0.6 else 5.0)
		# Stay inside the disc under the aim point: where two discs meet
		# there's only a neck in the middle to cross by.
		var az := lp.z - look
		var best := INF
		for d in discs:
			var dz := absf(az - float(d[2]))
			best = minf(best, dz)
		var hw := sqrt(maxf(R * R - best * best, 0.0)) - lerpf(4.2, 3.0, focus)
		x = clampf(x, -maxf(hw, 0.0), maxf(hw, 0.0))
		# The disc turns under the car: correct for it (aim upstream of
		# its sweep at the aim point) so the drift doesn't carry us to the rim.
		var dk := 0
		for k in discs.size():
			if absf(az - float(discs[k][2])) < absf(az - float(discs[dk][2])):
				dk = k
		var om := float(discs[dk][1])
		var rz := az - float(discs[dk][2])
		x -= om * rz * lerpf(0.25, 0.45, focus)
		x = clampf(x, -maxf(hw, 0.0), maxf(hw, 0.0))
		return {"x": x, "cap": lerpf(13.5, 12.0, focus), "look": look, "entry_cap": lerpf(14.0, 12.0, focus)}


## Pendulum hammers swinging across an open deck.
class HammerSeg:
	extends Seg
	var hammers: Array = []    # [AnimatableBody3D (head), z, amplitude, period, phase]
	var _hit := {}             # car id -> cooldown end
	const PIVOT_Y := 15.0
	const ARM := 13.2

	func build(r: RandomNumberGenerator) -> void:
		kind = "hammer"
		label = "Wrecking Crew"
		length = 66.0
		width = 18.0
		deck(Vector2(width, length), -length * 0.5, TourneyKit.TANGERINE, TourneyKit.CREAM, TourneyKit.LEMON, 2, 5.0)
		keel(Vector2(width, length), -length * 0.5)
		rails(-0.5, -length + 0.5, width * 0.5)
		sign_board("WRECKING CREW", TourneyKit.LEMON)
		var ph := r.randf() * TAU
		for k in 3:
			var z := -14.0 - k * 19.0
			# Gantry.
			for s in [-1.0, 1.0]:
				TourneyKit.box(root, Vector3(1.0, PIVOT_Y + 2.0, 1.0), Transform3D(Basis(), Vector3(s * (width * 0.5 + 2.2), PIVOT_Y * 0.5 - 1.0, z)), TourneyKit.gloss(TourneyKit.CREAM, 0.4))
			TourneyKit.box(root, Vector3(width + 5.4, 1.2, 1.4), Transform3D(Basis(), Vector3(0.0, PIVOT_Y + 0.6, z)), TourneyKit.gloss(TourneyKit.NAVY, 0.5))
			var b := TourneyKit.mover(root, TourneyKit.OBST_LAYER, "Hammer%d" % k)
			b.position = Vector3(0.0, PIVOT_Y, z)
			# Arm (looks only) and the head (solid), hung from the pivot.
			TourneyKit.box(b, Vector3(0.6, ARM, 0.6), Transform3D(Basis(), Vector3(0.0, -ARM * 0.5, 0.0)), TourneyKit.gloss(TourneyKit.CREAM, 0.4))
			var head := Transform3D(Basis(), Vector3(0.0, -ARM, 0.0))
			# A steel wrecking drum (the box is its collision, drawn as a
			# drum along the swing's axis), hazard bands and red LED rings.
			var bx_cs := CollisionShape3D.new()
			var bx_sh := BoxShape3D.new()
			bx_sh.size = Vector3(3.2, 2.8, 4.6)
			bx_cs.shape = bx_sh
			bx_cs.transform = head
			b.add_child(bx_cs)
			var along := Basis(Vector3.RIGHT, PI * 0.5)
			TourneyKit.cyl(b, 1.55, 1.55, 4.6, head * Transform3D(along, Vector3.ZERO), TourneyKit.gloss(TourneyKit.GRAPE, 0.35, 0.6), 20)
			for s2 in [-1.0, 1.0]:
				TourneyKit.cyl(b, 1.6, 1.6, 0.5, head * Transform3D(along, Vector3(0.0, 0.0, s2 * 1.6)), TourneyKit.gloss(TourneyKit.LEMON, 0.4), 20)
				TourneyKit.ring(b, 1.25, 0.12, head * Transform3D(along, Vector3(0.0, 0.0, s2 * 2.32)), TourneyKit.glow(TourneyKit.PINK, 2.2))
			ph += r.randf_range(1.6, 2.6)
			hammers.append([b, z, deg_to_rad(r.randf_range(58.0, 66.0)), r.randf_range(2.6, 3.4), ph])

	## Time to cover d metres from v0, speeding up (~6 m/s²) to vmax: a bot
	## pulling away from a stop is much slower to get under a hammer than
	## the cruising speed says.
	static func arrival(d: float, v0: float, vmax: float) -> float:
		var a := 6.0
		v0 = minf(v0, vmax)
		var d_acc := (vmax * vmax - v0 * v0) / (2.0 * a)
		if d <= d_acc:
			return (sqrt(v0 * v0 + 2.0 * a * d) - v0) / a
		return (vmax - v0) / a + (d - d_acc) / vmax

	func angle(h: Array, tt: float) -> float:
		return float(h[2]) * sin(TAU * tt / float(h[3]) + float(h[4]))

	func head_x(h: Array, tt: float) -> float:
		return sin(angle(h, tt)) * ARM

	func tick(tt: float, _dt: float) -> void:
		for h in hammers:
			(h[0] as AnimatableBody3D).rotation.z = angle(h, tt)
		# A solid smack: kinematic contact alone only nudges a heavy car.
		for car in c.cars_on(self, -width * 0.5 - 2.0, width * 0.5 + 2.0, 0.0, -length, 4.0):
			var id: int = car.get_instance_id()
			if _hit.get(id, -1.0) > tt:
				continue
			var lp := c.seg_local(index, car.global_position)
			for h in hammers:
				if absf(lp.z - float(h[1])) > 3.3:
					continue
				var a := angle(h, tt)
				var hx := sin(a) * ARM
				var hy := PIVOT_Y - cos(a) * ARM
				# Only a head low enough to meet the car (bottom under its
				# roof): at the ends of the swing it passes well overhead.
				# (Checked sideways only, heads 4–8 m up knocked cars off.)
				if absf(lp.x - hx) < 2.9 and hy - 1.4 < lp.y + 1.7:
					var w := float(h[2]) * cos(TAU * tt / float(h[3]) + float(h[4])) * TAU / float(h[3])
					var vx := w * ARM * cos(a)
					var push := signf(vx if absf(vx) > 0.5 else lp.x - hx) * clampf(absf(vx) * 1.0 + 5.0, 7.0, 15.0)
					var bx := c.seg_basis(index)
					# The hop grows with the swing: a full-speed hit clears the rail.
					car.linear_velocity += bx.x * push + Vector3.UP * clampf(absf(vx) * 0.22 + 2.0, 2.5, 4.8)
					car.angular_velocity += bx.z * signf(push) * -2.0
					_hit[id] = tt + 0.8
					car.set_meta("smacked", tt)
					break

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var nerve := float(who.get("nerve", 0.5))
		var focus := float(who.get("focus", 0.5))
		# Under the middle of the swing the head goes by fastest: cross there.
		var x := float(who.get("lane", 0.0)) * lerpf(4.0, 1.2, focus)
		var cap := 99.0
		# Judged at the speed we'd cross at (speeding up from the speed we
		# have), over the head's whole reach: front bumper meets its back
		# face 4.6 m out, rear bumper clears its front face 4.6 m past.
		var sp := 13.0
		var v0 := float(who.get("speed", 0.0))
		for h in hammers:
			var dz := lp.z - float(h[1])
			if dz < -4.6 or dz > 26.0:
				continue
			var t_in := arrival(maxf(dz - 4.6, 0.0), v0, sp)
			var t_out := arrival(dz + 4.6, v0, sp)
			var risky := false
			var margin := 3.0 + (1.0 - nerve) * 1.0
			var tk := t_in
			while tk <= t_out:
				var a := angle(h, c.t + tk)
				if absf(sin(a) * ARM - x) < margin and PIVOT_Y - cos(a) * ARM - 1.4 < 2.2:
					risky = true
					break
				tk += 0.06
			# Too late to stop short of the head: commit (and keep the speed).
			var stop_d := v0 * v0 / 14.0 + 1.0
			var committed := dz - 4.6 < stop_d
			var waited := float(who.get("waited", 0.0))
			if committed or not risky or waited > 4.0:
				if not risky or committed:
					who["waited"] = 0.0 if dz < 0.0 or not risky else waited
				cap = sp + 2.0
			elif randf() < focus * 0.85 + 0.15:
				who["waited"] = waited + 0.15
				cap = 0.0 if dz < 11.0 else 6.0
			else:
				cap = sp + 2.0
			break
		return {"x": x, "cap": cap, "look": 10.0, "entry_cap": 99.0}


## A round deck with a spinning sweeper bar round a central pillar.
class SweepSeg:
	extends Seg
	var bar: AnimatableBody3D
	var omega := 1.0
	var arms := 1
	const R := 20.0
	const BAR_H := 1.0
	var _hit := {}

	func build(r: RandomNumberGenerator) -> void:
		kind = "sweep"
		label = "Crane Sweep"
		length = 2.0 * R
		width = 2.0 * R
		sign_board("CRANE SWEEP", TourneyKit.LEMON)
		var m := TourneyKit.deck_mat(TourneyKit.GRAPE, TourneyKit.CREAM, TourneyKit.LIME, Vector2(R, R), 3, 4.0, R)
		TourneyKit.disc(root, R, 1.4, Transform3D(Basis(), Vector3(0.0, 0.0, -R)), m, null, 48)
		var cs := CollisionShape3D.new()
		var sh := CylinderShape3D.new()
		sh.radius = R
		sh.height = 1.4
		cs.shape = sh
		cs.transform = xf * Transform3D(Basis(), Vector3(0.0, -0.7, -R))
		c.body.add_child(cs)
		TourneyKit.cyl(root, R * 0.6, R * 0.25, 9.0, Transform3D(Basis(), Vector3(0.0, -5.9, -R)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), 24)
		# A kerb round the rim, open where the course comes in and goes out.
		var n := 20
		for k in n:
			var a0 := TAU * k / n
			var a1 := TAU * (k + 1) / n
			var mid := (a0 + a1) * 0.5
			if absf(wrapf(mid - PI * 0.5, -PI, PI)) < 0.42 or absf(wrapf(mid + PI * 0.5, -PI, PI)) < 0.42:
				continue
			var rr := R - 0.4
			_rail(Vector3(cos(a0) * rr, 0.0, -R + sin(a0) * rr), Vector3(cos(a1) * rr, 0.0, -R + sin(a1) * rr))
		# The pillar (solid) and the bar(s).
		TourneyKit.cyl(root, 2.0, 2.4, 3.2, Transform3D(Basis(), Vector3(0.0, 1.6, -R)), TourneyKit.gloss(TourneyKit.LEMON, 0.3), 20)
		var pc := CollisionShape3D.new()
		var ps := CylinderShape3D.new()
		ps.radius = 2.3
		ps.height = 3.2
		pc.shape = ps
		pc.transform = xf * Transform3D(Basis(), Vector3(0.0, 1.6, -R))
		c.body.add_child(pc)
		arms = 1 if r.randf() < 0.55 else 2
		omega = (1.0 if r.randf() < 0.5 else -1.0) * (r.randf_range(0.95, 1.25) if arms == 1 else r.randf_range(0.6, 0.8))
		bar = TourneyKit.mover(root, TourneyKit.OBST_LAYER, "Sweeper")
		bar.position = Vector3(0.0, BAR_H, -R)
		for k in arms:
			var bxf := Transform3D(Basis(Vector3.UP, PI * 0.5 * k), Vector3.ZERO)
			TourneyKit.box(bar, Vector3(2.0 * R - 1.0, 1.2, 1.3), bxf, TourneyKit.hazard(TourneyKit.LEMON), bar)
			for s in [-1.0, 1.0]:
				TourneyKit.box(bar, Vector3(1.6, 1.3, 1.4), bxf * Transform3D(Basis(), Vector3(s * (R - 1.3), 0.0, 0.0)), TourneyKit.glow(TourneyKit.LEMON, 2.0), null, false)

	func tick(tt: float, _dt: float) -> void:
		bar.rotation.y = omega * tt
		# Smack whoever the bar meets (tangential velocity + a hop).
		for car in c.cars_on(self, -R, R, 0.0, -2.0 * R, 3.0):
			var id: int = car.get_instance_id()
			if _hit.get(id, -1.0) > tt:
				continue
			var lp := c.seg_local(index, car.global_position) - Vector3(0.0, 0.0, -R)
			var rr := Vector2(lp.x, lp.z).length()
			if rr < 2.4 or rr > R:
				continue
			var a_car := atan2(lp.z, lp.x)
			for k in arms:
				for s in [0.0, PI]:
					var a_bar: float = -(omega * tt + PI * 0.5 * k) + s
					var da := wrapf(a_car - a_bar, -PI, PI)
					if absf(da * rr) < 1.6:
						var tang := Vector3(-sin(a_bar), 0.0, cos(a_bar)) * -signf(omega)
						var push := tang * clampf(absf(omega) * rr * 1.1 + 5.0, 7.0, 18.0)
						car.linear_velocity += c.seg_basis(index) * push + Vector3.UP * 3.0
						_hit[id] = tt + 0.6
						car.set_meta("smacked", tt)

	## Bar angle (course-local, from +x toward -z) at time tt.
	func bar_angles(tt: float) -> Array:
		var out: Array = []
		for k in arms:
			for s in [0.0, PI]:
				out.append(-(omega * tt + PI * 0.5 * k) + s)
		return out

	## Would a car crossing on line x, from local z0 at speed v, starting in
	## `delay` s, meet the bar? (Simulated in 0.1 s steps across the deck.)
	func crossing_clear(x: float, z0: float, v: float, delay: float, max_t := 99.0) -> bool:
		var z := z0
		var tt := delay
		while z > -2.0 * R and tt - delay < max_t:
			var rel := Vector2(x, z + R)
			var rr := rel.length()
			if rr > 2.4 and rr < R:
				var a_car := atan2(rel.y, rel.x)
				for a in bar_angles(c.t + tt):
					if absf(wrapf(a_car - a, -PI, PI)) * rr < 2.6:
						return false
			z -= v * 0.1
			tt += 0.1
		return true

	## Bots time the entry: the bar's ends cover every angle every 2–3 s, so
	## a whole clear crossing almost never comes. They hold short only if
	## the bar would sweep them in their first 1.2 s on the deck (so they
	## go in right behind it), never for more than 2.5 s, then go flat out
	## and never slow down on the deck (braking under the bar was the
	## worst thing to do: 33 falls a race).
	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var side := 1.0 if float(who.get("lane", 0.0)) >= 0.0 else -1.0
		var x := side * 8.5
		var focus := float(who.get("focus", 0.5))
		var v := 17.0
		if lp.z > -1.0:
			var dist := maxf(lp.z, 0.0) + 1.0
			var eta := dist / maxf(float(who.get("speed", 8.0)), 6.0)
			var z0 := minf(lp.z, 0.0)
			var clear := crossing_clear(x, z0, v, eta, 1.2)
			if not clear and randf() < focus and crossing_clear(-x, z0, v, eta, 1.2):
				x = -x
				clear = true
			var waited := float(who.get("waited", 0.0))
			var going := int(who.get("sweep_go", -1)) == index
			if not going and not clear and waited < 2.5 and lp.z < 14.0 and randf() < focus + 0.15:
				who["waited"] = waited + 0.15
				return {"x": x, "cap": 0.0, "look": 10.0, "entry_cap": 0.0}
			# Decided: go, and stay decided until we're across.
			who["waited"] = 0.0
			who["sweep_go"] = index
			return {"x": x, "cap": 99.0, "look": 10.0, "entry_cap": 99.0}
		# On the deck: keep the line, keep the speed (the decision is spent;
		# after a fall the next approach decides afresh).
		who.erase("sweep_go")
		var rel := lp - Vector3(0.0, 0.0, -R)
		var cross_x := lerpf(x, x * 0.7, clampf(1.0 - absf(rel.z) / R, 0.0, 1.0))
		return {"x": cross_x, "cap": 99.0, "look": 10.0}


## Rows of sliding barriers; find the gap.
class GateSeg:
	extends Seg
	var rows: Array = []      # [z, [ [body, base x, amp, period, phase] ]]

	func build(r: RandomNumberGenerator) -> void:
		kind = "gates"
		label = "Roadblock"
		length = 64.0
		width = 22.0
		deck(Vector2(width, length), -length * 0.5, TourneyKit.MINT, TourneyKit.CREAM, TourneyKit.PINK, 0, 4.0)
		keel(Vector2(width, length), -length * 0.5)
		rails(-0.5, -length + 0.5, width * 0.5)
		sign_board("ROADBLOCK", TourneyKit.PINK)
		for k in 4:
			var z := -11.0 - k * 14.0
			var blocks: Array = []
			var per := r.randf_range(2.4, 3.6)
			var ph := r.randf() * TAU
			for j in 3:
				var bx := -7.0 + j * 7.0
				var b := TourneyKit.mover(root, TourneyKit.OBST_LAYER, "Door%d_%d" % [k, j])
				b.position = Vector3(bx, 1.3, z)
				var col: Color = [TourneyKit.PINK, TourneyKit.LEMON, TourneyKit.CYAN][(j + k) % 3]
				TourneyKit.box(b, Vector3(4.6, 2.6, 1.4), Transform3D(), TourneyKit.hazard(col, TourneyKit.NAVY if col != TourneyKit.PINK else TourneyKit.LIME, 1.1), b)
				TourneyKit.box(b, Vector3(4.7, 0.3, 1.5), Transform3D(Basis(), Vector3(0.0, 1.2, 0.0)), TourneyKit.glow(TourneyKit.CREAM, 1.2), null, false)
				blocks.append([b, bx, 2.8, per, ph + (PI if j == 1 else 0.0)])
			rows.append([z, blocks, []])
		# Where to wait: the lines across each row that are clear most often
		# (the gaps open and shut about fixed centres).
		for row in rows:
			var per: float = row[1][0][3]
			var fr := {}
			for xi in range(-18, 19):
				var x := xi * 0.5
				var n := 0
				for k in 40:
					for sgm in spans_at(row, per * k / 40.0):
						if x > sgm[0] and x < sgm[1]:
							n += 1
				fr[x] = n / 40.0
			for x in fr:
				var f: float = fr[x]
				if f >= 0.25 and f >= float(fr.get(x - 0.5, 0.0)) and f >= float(fr.get(x + 0.5, 0.0)):
					(row[2] as Array).append(x)

	func block_x(bl: Array, tt: float) -> float:
		return float(bl[1]) + float(bl[2]) * sin(TAU * tt / float(bl[3]) + float(bl[4]))

	func tick(tt: float, _dt: float) -> void:
		for row in rows:
			for bl in row[1]:
				(bl[0] as AnimatableBody3D).position.x = block_x(bl, tt)

	## Free spans across the deck for row `row` at time tt (car-sized margins).
	func spans_at(row: Array, tt: float) -> Array:
		var spans: Array = [[-width * 0.5 + 1.6, width * 0.5 - 1.6]]
		for bl in row[1]:
			var bx := block_x(bl, tt)
			var lo := bx - 2.3 - 1.15
			var hi := bx + 2.3 + 1.15
			var nxt: Array = []
			for sgm in spans:
				if hi <= sgm[0] or lo >= sgm[1]:
					nxt.append(sgm)
				else:
					if lo > sgm[0]:
						nxt.append([sgm[0], lo])
					if hi < sgm[1]:
						nxt.append([hi, sgm[1]])
			spans = nxt
		return spans

	## Bots line up early on one of the row's good lines (gaps open and shut
	## about fixed centres) and drive through when it will be open as they
	## get there; otherwise they stop short (6 m, room to steer) and wait,
	## for 4 s at most. Driving into a block pinned them (146 stall resets
	## in one race); a stopped car can't move sideways to a gap.
	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var focus := float(who.get("focus", 0.5))
		var lane := float(who.get("lane", 0.0)) * 6.0
		for row in rows:
			var dz := lp.z - float(row[0])
			if dz < -1.6:
				continue
			var x := lp.x
			var good: Array = row[2]
			if not good.is_empty() and randf() < focus + 0.3:
				# Nearest good line to where we are (leaning to our lane).
				var best := INF
				for g in good:
					var cost := absf(float(g) - lp.x) + absf(float(g) - lane) * 0.25
					if cost < best:
						best = cost
						x = float(g)
			var go_v := 11.0
			var ta := maxf(dz - 1.0, 0.0) / go_v
			var through := true
			for k in 3:
				var ok := false
				for sgm in spans_at(row, c.t + ta + k * 0.18):
					if lp.x > sgm[0] and lp.x < sgm[1]:
						ok = true
				if not ok:
					through = false
					break
			var waited := float(who.get("waited", 0.0))
			var committed := is_equal_approx(float(who.get("gate_go", INF)), float(row[0]))
			if dz < 1.0 or committed or (through and absf(lp.x - x) < 1.2):
				# Going for this row: stays decided until we're through it.
				who["waited"] = 0.0
				who["gate_go"] = float(row[0])
				return {"x": x if not committed else lp.x, "cap": go_v + 3.0, "look": 7.0}
			if dz > 9.0:
				return {"x": x, "cap": 9.0, "look": 7.0}
			if waited > 4.0:
				# Had enough: go for it (and stick to it).
				who["waited"] = 0.0
				who["gate_go"] = float(row[0])
				return {"x": x, "cap": go_v, "look": 7.0}
			who["waited"] = waited + 0.15
			return {"x": x, "cap": 2.5 if dz > 6.0 else 0.0, "look": 7.0}
		return {"x": lp.x * 0.5, "cap": 20.0, "look": 9.0}


## A bridge of tiles that drop a moment after a car touches them (and come back).
class CrumbleSeg:
	extends Seg
	var tiles: Array = []     # {body, x, z, state, t}
	const COLS := 3
	const ROWS := 8
	const TW := 5.0
	const TL := 6.5
	const SHAKE := 0.85
	const BACK := 6.0

	func build(_r: RandomNumberGenerator) -> void:
		kind = "crumble"
		label = "Collapse"
		length = ROWS * TL
		width = COLS * TW
		sign_board("COLLAPSE", TourneyKit.TANGERINE)
		for row in ROWS:
			for col in COLS:
				var x := -width * 0.5 + TW * (col + 0.5)
				var z := -TL * (row + 0.5)
				var b := TourneyKit.mover(root, TourneyKit.FLOOR_LAYER, "Tile%d_%d" % [row, col])
				b.position = Vector3(x, 0.0, z)
				var m := TourneyKit.deck_mat(TourneyKit.LEMON if (row + col) % 2 == 0 else TourneyKit.TANGERINE, TourneyKit.CREAM, TourneyKit.NAVY,
					Vector2(TW - 0.15, TL - 0.15) * 0.5, 4, 4.0, 0.0, TourneyKit.TANGERINE)
				TourneyKit.box(b, Vector3(TW - 0.15, 1.2, TL - 0.15), Transform3D(Basis(), Vector3(0.0, -0.6, 0.0)), m, b)
				tiles.append({"body": b, "x": x, "z": z, "state": 0, "t": 0.0, "mat": m})

	func tick(tt: float, dt: float) -> void:
		# Touch → shake → fall → (later) back.
		for car in c.cars_on(self, -width * 0.5, width * 0.5, 0.0, -length, 2.5):
			var lp := c.seg_local(index, car.global_position)
			var col := clampi(int((lp.x + width * 0.5) / TW), 0, COLS - 1)
			var row := clampi(int(-lp.z / TL), 0, ROWS - 1)
			var tl: Dictionary = tiles[row * COLS + col]
			if int(tl["state"]) == 0:
				tl["state"] = 1
				tl["t"] = tt
		for tl in tiles:
			var b: AnimatableBody3D = tl["body"]
			var st := int(tl["state"])
			var age := tt - float(tl["t"])
			if st == 1:
				var k := age / SHAKE
				b.position = Vector3(float(tl["x"]) + sin(tt * 60.0) * 0.08 * k, sin(tt * 47.0) * 0.05 * k, float(tl["z"]))
				(tl["mat"] as ShaderMaterial).set_shader_parameter("flash", 0.5 + 0.5 * sin(tt * 30.0) if k > 0.3 else 0.0)
				if age > SHAKE:
					tl["state"] = 2
					tl["t"] = tt
					(tl["mat"] as ShaderMaterial).set_shader_parameter("flash", 0.0)
			elif st == 2:
				b.position = Vector3(float(tl["x"]), -0.5 * 9.8 * age * age, float(tl["z"]))
				b.rotation = Vector3(age * 0.8, 0.0, age * 0.5)
				if age > 2.2:
					tl["state"] = 3
					tl["t"] = tt
					b.visible = false
					b.process_mode = Node.PROCESS_MODE_DISABLED
			elif st == 3 and age > BACK - 2.2:
				# Back up from below, ready for the stragglers.
				tl["state"] = 4
				tl["t"] = tt
				b.visible = true
				b.process_mode = Node.PROCESS_MODE_INHERIT
				b.rotation = Vector3.ZERO
			elif st == 4:
				var k2 := clampf(age / 0.8, 0.0, 1.0)
				b.position = Vector3(float(tl["x"]), lerpf(-8.0, 0.0, 1.0 - (1.0 - k2) * (1.0 - k2)), float(tl["z"]))
				if k2 >= 1.0:
					tl["state"] = 0

	func solid(col: int, row: int) -> bool:
		if row < 0 or row >= ROWS:
			return true
		return int(tiles[row * COLS + col]["state"]) == 0

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var row := clampi(int(-lp.z / TL) + 1, 0, ROWS - 1)
		var cur := clampi(int((lp.x + width * 0.5) / TW), 0, COLS - 1)
		var best := cur
		var best_s := -1.0
		for col in COLS:
			var s := 0.0
			for k in 3:
				s += 1.0 if solid(col, row + k) else 0.0
			s -= absf(col - cur) * 0.4
			if s > best_s:
				best_s = s
				best = col
		if randf() > float(who.get("focus", 0.5)) + 0.25:
			best = cur
		return {"x": -width * 0.5 + TW * (best + 0.5), "cap": 22.0, "look": 7.0}


## Slippery see-saw decks that tip toward whichever side carries the weight.
class TiltSeg:
	extends Seg
	var decks: Array = []     # [body, z, angle, idle phase]
	const DL := 21.0

	func build(r: RandomNumberGenerator) -> void:
		kind = "tilt"
		label = "Tilt Deck"
		length = 3 * DL + 1.0
		width = 18.0
		sign_board("TILT DECK", TourneyKit.LEMON)
		for k in 3:
			var z := -0.5 - DL * (k + 0.5)
			var b := TourneyKit.mover(root, TourneyKit.FLOOR_LAYER, "Tilt%d" % k)
			b.position = Vector3(0.0, 0.0, z)
			var m := TourneyKit.deck_mat(TourneyKit.LIME if k % 2 == 0 else TourneyKit.CYAN, TourneyKit.CREAM, TourneyKit.GRAPE, Vector2(width, DL - 0.4) * 0.5, 2, 3.0)
			TourneyKit.box(b, Vector3(width, 1.2, DL - 0.4), Transform3D(Basis(), Vector3(0.0, -0.6, 0.0)), m, b)
			TourneyKit.box(b, Vector3(1.2, 1.2, DL - 1.0), Transform3D(Basis(), Vector3(0.0, -1.6, 0.0)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), null, false)
			TourneyKit.cyl(root, 0.9, 1.4, 6.0, Transform3D(Basis(), Vector3(0.0, -5.0, z)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), 10)
			decks.append([b, z, 0.0, r.randf() * TAU])

	func tick(tt: float, dt: float) -> void:
		var bx := c.seg_basis(index)
		for d in decks:
			var b: AnimatableBody3D = d[0]
			var z := float(d[1])
			var on := c.cars_on(self, -width * 0.5 - 1.0, width * 0.5 + 1.0, z + DL * 0.5, z - DL * 0.5, 3.0)
			var moment := 0.0
			for car in on:
				moment += c.seg_local(index, car.global_position).x
			var want := clampf(-moment * 0.035, -0.36, 0.36) + 0.07 * sin(tt * 0.8 + float(d[3]))
			var a := move_toward(float(d[2]), want, dt * 0.42)
			d[2] = a
			b.rotation.z = a
			# Slick: the tilt slides cars downhill (tyre grip alone would hold them).
			for car in on:
				car.apply_central_force(bx.x * -sin(a) * car.mass * 9.8 * 0.9)

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var k := clampi(int((-lp.z - 0.5) / DL), 0, 2)
		var a := float(decks[k][2])
		var x := float(who.get("lane", 0.0)) * 2.0
		if randf() < float(who.get("focus", 0.5)) and absf(a) > 0.05:
			x = signf(a) * 4.5   # +z rotation lifts the +x side: stay on the high side
		return {"x": x, "cap": 16.0, "look": 8.0}


## Two planks shuttling sideways across the gap; drive on when one lines up.
class BridgeSeg:
	extends Seg
	var planks: Array = []    # [body, base x, amp, period, phase]
	const GAP := 36.0
	const PW := 7.4

	func build(r: RandomNumberGenerator) -> void:
		kind = "bridge"
		label = "Shifting Lanes"
		length = GAP + 12.0
		width = 24.0
		deck(Vector2(width, 6.0), -3.0, TourneyKit.PINK, TourneyKit.CREAM, TourneyKit.LEMON, 0, 2.0)
		deck(Vector2(width, 6.0), -length + 3.0, TourneyKit.PINK, TourneyKit.CREAM, TourneyKit.LEMON, 0, 2.0)
		keel(Vector2(width, 6.0), -3.0)
		keel(Vector2(width, 6.0), -length + 3.0)
		sign_board("SHIFTING LANES", TourneyKit.PINK)
		var per := r.randf_range(5.5, 7.0)
		var ph := r.randf() * TAU
		for k in 2:
			var bx := -6.0 if k == 0 else 6.0
			var b := TourneyKit.mover(root, TourneyKit.FLOOR_LAYER, "Plank%d" % k)
			b.position = Vector3(bx, 0.0, -6.0 - GAP * 0.5)
			var m := TourneyKit.deck_mat(TourneyKit.CYAN if k == 0 else TourneyKit.LIME, TourneyKit.CREAM, TourneyKit.LEMON, Vector2(PW, GAP) * 0.5, 0, 2.5)
			TourneyKit.box(b, Vector3(PW, 1.0, GAP), Transform3D(Basis(), Vector3(0.0, -0.5, 0.0)), m, b)
			for s in [-1.0, 1.0]:
				TourneyKit.box(b, Vector3(0.35, 0.5, GAP), Transform3D(Basis(), Vector3(s * (PW * 0.5 - 0.18), 0.25, 0.0)), TourneyKit.glow(TourneyKit.LEMON, 1.6), null, false)
			planks.append([b, bx, 3.8, per, ph + (PI if k == 1 else 0.0)])

	func plank_x(p: Array, tt: float) -> float:
		return float(p[1]) + float(p[2]) * sin(TAU * tt / float(p[3]) + float(p[4]))

	func tick(tt: float, _dt: float) -> void:
		for p in planks:
			(p[0] as AnimatableBody3D).position.x = plank_x(p, tt)

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var sp := maxf(float(who.get("speed", 8.0)), 6.0)
		var pick: Array = planks[0] if float(who.get("lane", 0.0)) < 0.0 else planks[1]
		if lp.z > -6.0:
			# On the near deck: line up with where the plank will be.
			var ta := maxf(0.0, (lp.z + 6.0)) / sp
			var px := plank_x(pick, c.t + ta + 0.3)
			var cap := 99.0
			if absf(px - lp.x) > 1.6 and lp.z < -1.0 and randf() < float(who.get("focus", 0.5)) + 0.2:
				cap = 2.0
			return {"x": px, "cap": minf(cap, 14.0), "look": 5.0}
		elif lp.z > -6.0 - GAP:
			# On a plank: stay on its middle.
			var best: Array = planks[0]
			for p in planks:
				if absf(plank_x(p, c.t) - lp.x) < absf(plank_x(best, c.t) - lp.x):
					best = p
			return {"x": plank_x(best, c.t + 0.3), "cap": 13.0, "look": 7.0}
		return {"x": clampf(lp.x, -8.0, 8.0), "cap": 99.0, "look": 9.0}


## A floor that blinks: tiles flash, vanish and come back in a rolling pattern.
class BlinkSeg:
	extends Seg
	var tiles: Array = []     # {shape, mesh, mat, x, z, phase}
	const COLS := 4
	const ROWS := 6
	const TW := 5.0
	const TL := 8.0
	const PERIOD := 5.2
	const ON := 0.6
	const WARN := 0.78

	func build(r: RandomNumberGenerator) -> void:
		kind = "blink"
		label = "Blackout"
		length = ROWS * TL + 4.0
		width = COLS * TW
		sign_board("BLACKOUT", TourneyKit.CYAN)
		deck(Vector2(width, 2.0), -1.0, TourneyKit.GRAPE, TourneyKit.CREAM, TourneyKit.LEMON, 4, 2.0)
		deck(Vector2(width, 2.0), -length + 1.0, TourneyKit.GRAPE, TourneyKit.CREAM, TourneyKit.LEMON, 4, 2.0)
		var shift := r.randf()
		for row in ROWS:
			for col in COLS:
				var x := -width * 0.5 + TW * (col + 0.5)
				var z := -2.0 - TL * (row + 0.5)
				var m := TourneyKit.deck_mat([TourneyKit.CYAN, TourneyKit.PINK, TourneyKit.LIME, TourneyKit.LEMON][(col + row) % 4], TourneyKit.CREAM,
					TourneyKit.NAVY, Vector2(TW - 0.2, TL - 0.2) * 0.5, 1, 1.6, 0.0, TourneyKit.GRAPE)
				m.set_shader_parameter("flash_col", Color(1.0, 1.0, 1.0))
				var mi := TourneyKit.box(root, Vector3(TW - 0.2, 0.8, TL - 0.2), Transform3D(Basis(), Vector3(x, -0.4, z)), m, null)
				var cs := CollisionShape3D.new()
				var sh := BoxShape3D.new()
				sh.size = Vector3(TW - 0.2, 0.8, TL - 0.2)
				cs.shape = sh
				cs.transform = xf * Transform3D(Basis(), Vector3(x, -0.4, z))
				c.body.add_child(cs)
				var ph := fposmod(col * 0.25 + row * 0.13 + shift + r.randf_range(-0.03, 0.03), 1.0)
				tiles.append({"shape": cs, "mesh": mi, "mat": m, "phase": ph, "on": true})

	func phase_at(tl: Dictionary, tt: float) -> float:
		return fposmod(tt / PERIOD + float(tl["phase"]), 1.0)

	func tick(tt: float, _dt: float) -> void:
		for tl in tiles:
			var f := phase_at(tl, tt)
			var on := f < WARN
			if on != bool(tl["on"]):
				tl["on"] = on
				(tl["shape"] as CollisionShape3D).disabled = not on
				(tl["mesh"] as MeshInstance3D).visible = on
			var fl := 0.0
			if f > ON and f < WARN:
				fl = 0.55 + 0.45 * sin(tt * 26.0)
			(tl["mat"] as ShaderMaterial).set_shader_parameter("flash", fl)

	func solid_at(col: int, row: int, tt: float) -> bool:
		if row < 0 or row >= ROWS:
			return true
		return phase_at(tiles[row * COLS + col], tt) < WARN - 0.02

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var sp := maxf(float(who.get("speed", 8.0)), 6.0)
		var cur := clampi(int((lp.x + width * 0.5) / TW), 0, COLS - 1)
		var row0 := clampi(int((-lp.z - 2.0) / TL), -1, ROWS - 1)
		var best := cur
		var best_s := -INF
		for col in COLS:
			var s := 0.0
			for k in 3:
				var row := row0 + k
				var tz := -2.0 - TL * (row + 0.5)
				var ta := maxf(0.0, lp.z - tz) / sp
				s += 1.0 if solid_at(col, row, c.t + ta) else -1.5
			s -= absf(col - cur) * 0.5
			if s > best_s:
				best_s = s
				best = col
		if randf() > float(who.get("focus", 0.5)) + 0.2:
			best = cur
		var cap := 15.0
		if best_s < 0.0 and lp.z > -2.0:
			cap = 2.0   # nothing safe ahead yet: wait on the entry
		return {"x": -width * 0.5 + TW * (best + 0.5), "cap": cap, "look": 6.0}


## Tyre Run (kind "strike"): four lanes, giant truck tyres rolling back
## down them at the drivers. Weave between the lanes and time the gaps; a
## hit throws you back and sideways. Every tyre is a pure function of the
## round clock (the code still calls them balls: the collision is a sphere).
class StrikeSeg:
	extends Seg
	static var TYRE_MAT: StandardMaterial3D = _tyre_mat()
	static func _tyre_mat() -> StandardMaterial3D:
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.045, 0.045, 0.05)
		m.roughness = 0.88
		return m
	var balls: Array = []     # [body, lane x, speed, phase, spin node]
	var _hit := {}
	const BR := 2.2           # ball radius
	const LANES := [-7.5, -2.5, 2.5, 7.5]
	const IN := -4.0          # where a ball sinks into the gutter (near end)
	var far := -66.0          # where it drops back in (far end)

	func build(r: RandomNumberGenerator) -> void:
		kind = "strike"
		label = "Tyre Run"
		length = 72.0
		width = 20.0
		far = -length + 5.0
		deck(Vector2(width, length), -length * 0.5, TourneyKit.GRAPE, TourneyKit.CREAM, TourneyKit.LEMON, 1, 5.0)
		keel(Vector2(width, length), -length * 0.5)
		rails(-0.5, -length + 0.5, width * 0.5)
		sign_board("TYRE RUN", TourneyKit.LEMON)
		# Lane lines (paint) and a gutter glow at each end.
		for k in range(1, LANES.size()):
			var lx := (float(LANES[k - 1]) + float(LANES[k])) * 0.5
			TourneyKit.box(root, Vector3(0.18, 0.04, length - 6.0), Transform3D(Basis(), Vector3(lx, 0.03, -length * 0.5)), TourneyKit.glow(TourneyKit.CREAM, 0.9), null, false)
		for gz in [IN + 1.0, far - 1.6]:
			TourneyKit.box(root, Vector3(width - 1.2, 0.05, 0.7), Transform3D(Basis(), Vector3(0.0, 0.03, gz)), TourneyKit.glow(TourneyKit.PINK, 2.2), null, false)
		# Traffic cones lined up either side of the exit (looks only).
		for sd in [-1.0, 1.0]:
			for k in 4:
				var px: float = sd * (width * 0.5 + 1.6 + (k % 2) * 1.4)
				var pz := -length + 3.0 + k * 1.6
				TourneyKit.cyl(root, 0.08, 0.5, 1.5, Transform3D(Basis(), Vector3(px, 0.75, pz)), TourneyKit.gloss(TourneyKit.TANGERINE, 0.4), 12)
				TourneyKit.cyl(root, 0.24, 0.31, 0.22, Transform3D(Basis(), Vector3(px, 0.95, pz)), TourneyKit.gloss(TourneyKit.LIME, 0.3), 12)
				TourneyKit.box(root, Vector3(1.1, 0.08, 1.1), Transform3D(Basis(), Vector3(px, 0.04, pz)), TourneyKit.gloss(TourneyKit.NAVY, 0.6), null, false)
		# One ball a lane, spread evenly down the deck (shuffled order), so
		# there's always a lane with its ball well out of the way. (Two a
		# lane met a car every ~1.4 s: nobody got through.)
		var cols := [TourneyKit.LEMON, TourneyKit.PINK, TourneyKit.LEMON, TourneyKit.PINK]
		var order := [0, 1, 2, 3]
		for i in order.size():
			var j := r.randi_range(i, order.size() - 1)
			var tmp = order[i]
			order[i] = order[j]
			order[j] = tmp
		var v := r.randf_range(7.0, 8.5)
		for li in LANES.size():
			var b := TourneyKit.mover(root, TourneyKit.OBST_LAYER, "Ball%d" % li)
			var spin := Node3D.new()
			b.add_child(spin)
			# A giant truck tyre on its tread (axle across the lane), a silver
			# hub and an amber hazard band on each wall.
			var ax := Basis(Vector3.FORWARD, PI * 0.5)
			TourneyKit.cyl(spin, BR, BR, 3.6, Transform3D(ax, Vector3.ZERO), TYRE_MAT, 28)
			TourneyKit.cyl(spin, BR * 0.5, BR * 0.5, 3.7, Transform3D(ax, Vector3.ZERO), TourneyKit.gloss(TourneyKit.CYAN, 0.25, 0.8), 16)
			for sw in [-1.0, 1.0]:
				TourneyKit.ring(spin, BR * 0.78, 0.12, Transform3D(ax, Vector3(sw * 1.82, 0.0, 0.0)), TourneyKit.glow(cols[li], 1.6))
			var cs := CollisionShape3D.new()
			var sh := SphereShape3D.new()
			sh.radius = BR
			cs.shape = sh
			b.add_child(cs)
			var ph := (IN - far) * (float(order[li]) + 0.5) / 4.0
			balls.append([b, float(LANES[li]), v, ph, spin])

	## Ball position along its lane (local z) and height at time tt.
	func ball_at(bl: Array, tt: float) -> Vector2:
		var run := IN - far
		var d := fposmod(tt * float(bl[2]) + float(bl[3]), run)
		var z := far + d
		var y := BR
		# Drops back in at the far end over the first 6 m (a bounce in).
		if d < 6.0:
			var k := d / 6.0
			y += 7.0 * (1.0 - k) * (1.0 - k)
		# Sinks into the gutter over the last 2.5 m.
		if d > run - 2.5:
			y -= (d - (run - 2.5)) / 2.5 * (BR * 2.2)
		return Vector2(z, y)

	func tick(tt: float, _dt: float) -> void:
		for bl in balls:
			var zy := ball_at(bl, tt)
			(bl[0] as AnimatableBody3D).position = Vector3(float(bl[1]), zy.y, zy.x)
			(bl[4] as Node3D).rotation.x = (tt * float(bl[2]) + float(bl[3])) / BR
		# A solid bowl-over: kinematic contact alone only nudges a heavy car.
		for car in c.cars_on(self, -width * 0.5 - 2.0, width * 0.5 + 2.0, 0.0, -length, 4.0):
			var id: int = car.get_instance_id()
			if _hit.get(id, -1.0) > tt:
				continue
			var lp := c.seg_local(index, car.global_position)
			for bl in balls:
				var zy := ball_at(bl, tt)
				if zy.y > BR + 2.5 or zy.y < 0.2:
					continue
				var dx := lp.x - float(bl[1])
				var dz := lp.z - zy.x
				if absf(dx) < BR + 1.0 and absf(dz) < BR + 2.0:
					var bx := c.seg_basis(index)
					var side := signf(dx) if absf(dx) > 0.3 else (1.0 if randf() < 0.5 else -1.0)
					car.linear_velocity = car.linear_velocity * 0.3 + bx.z * (float(bl[2]) + 3.0) + bx.x * side * 5.0 + Vector3.UP * 3.2
					car.angular_velocity += bx.y * side * 2.5
					_hit[id] = tt + 0.9
					car.set_meta("smacked", tt)
					break

	## Seconds until a car driving up lane x at speed v from local z meets a
	## ball in that lane (INF if it gets through first).
	func meet(x: float, z: float, v: float, tt0: float) -> float:
		var tk := 0.0
		var zc := z
		while zc > far and tk < 6.0:
			for bl in balls:
				if absf(float(bl[1]) - x) > BR + 1.1:
					continue
				var zy := ball_at(bl, tt0 + tk)
				if zy.y < BR + 2.5 and zy.y > 0.2 and absf(zy.x - zc) < BR + 2.4:
					return tk
			tk += 0.12
			zc -= v * 0.12
		return INF

	func advise(lp: Vector3, who: Dictionary) -> Dictionary:
		var focus := float(who.get("focus", 0.5))
		var v := 13.0
		var z0 := minf(lp.z, -0.5)
		# The lane we're in versus its neighbours: take whichever meets a
		# ball latest (sharper drivers look across more lanes).
		var cur := 0
		for k in LANES.size():
			if absf(float(LANES[k]) - lp.x) < absf(float(LANES[cur]) - lp.x):
				cur = k
		var best := cur
		var best_t := meet(float(LANES[cur]), z0, v, c.t)
		var reach := 1 if focus < 0.6 else 2
		for k in range(maxi(cur - reach, 0), mini(cur + reach + 1, LANES.size())):
			if k == cur:
				continue
			var tk := meet(float(LANES[k]), z0, v, c.t + 0.4 * absf(k - cur))
			if tk > best_t + 0.6 and randf() < focus + 0.2:
				best_t = tk
				best = k
		# Nowhere clear: commit to the best lane at speed (slowing down in
		# front of a ball rolling at you only lets it hit harder).
		return {"x": float(LANES[best]), "cap": 15.0, "look": 6.0}



## A speed-regulated run-up, a kicker and a long landing.
class JumpSeg:
	extends Seg
	const RUN := 22.0
	const RAMP := 14.0
	const RISE := 4.2
	const GAP := 18.0
	const LAND := 46.0

	func build(_r: RandomNumberGenerator) -> void:
		kind = "jump"
		label = "The Gap"
		width = 18.0
		length = RUN + RAMP + GAP + LAND
		sign_board("THE GAP", TourneyKit.PINK)
		deck(Vector2(width, RUN), -RUN * 0.5, TourneyKit.TANGERINE, TourneyKit.CREAM, TourneyKit.LEMON, 2, 3.0)
		keel(Vector2(width, RUN), -RUN * 0.5)
		rails(-0.5, -RUN, width * 0.5)
		for k in 4:
			TourneyKit.box(root, Vector3(8.0, 0.06, 1.1), Transform3D(Basis(), Vector3(0.0, 0.04, -6.0 - k * 2.2)), TourneyKit.glow(TourneyKit.LEMON, 2.4), null, false)
		# Kicker: a tilted slab from the deck up to the lip.
		var ang := atan2(RISE, RAMP)
		var sl := sqrt(RAMP * RAMP + RISE * RISE)
		var rxf := Transform3D(Basis(Vector3.RIGHT, ang), Vector3(0.0, RISE * 0.5 - 0.7 * cos(ang), -RUN - RAMP * 0.5 + 0.7 * sin(ang)))
		var m := TourneyKit.deck_mat(TourneyKit.PINK, TourneyKit.CREAM, TourneyKit.LEMON, Vector2(width, sl) * 0.5, 2, 2.0)
		TourneyKit.box(root, Vector3(width, 1.4, sl), rxf, m, null)
		var cs := CollisionShape3D.new()
		var sh := BoxShape3D.new()
		sh.size = Vector3(width, 1.4, sl)
		cs.shape = sh
		cs.transform = xf * rxf
		c.body.add_child(cs)
		# Landing, a little lower than the take-off deck.
		var lz := -RUN - RAMP - GAP - LAND * 0.5
		deck(Vector2(width + 6.0, LAND), lz, TourneyKit.LEMON, TourneyKit.CREAM, TourneyKit.PINK, 0, 4.0, 0.0, -1.0)
		keel(Vector2(width + 6.0, LAND), lz)
		rails(-RUN - RAMP - GAP - 8.0, -length + 0.5, width * 0.5 + 3.0)
		exit_drop = -1.0
		# Rings to fly through (looks).
		TourneyKit.ring(root, 7.5, 0.45, Transform3D(Basis(), Vector3(0.0, RISE + 5.0, -RUN - RAMP - GAP * 0.5)), TourneyKit.glow(TourneyKit.CYAN, 2.6))

	func tick(_t: float, _dt: float) -> void:
		# The run-up sets everyone to the same take-off speed (fast cars would
		# overshoot the landing, slow ones fall short).
		var bx := c.seg_basis(index)
		var fwd := -bx.z
		for car in c.cars_on(self, -width * 0.5, width * 0.5, -5.0, -RUN, 2.0):
			var v: Vector3 = car.linear_velocity
			var along := v.dot(fwd)
			var want := 23.0
			var side := v.dot(bx.x)
			car.linear_velocity = v + fwd * clampf(want - along, -1.5, 0.9) - bx.x * side * 0.08

	func advise(lp: Vector3, _who: Dictionary) -> Dictionary:
		if lp.z > -RUN - RAMP - 2.0:
			return {"x": 0.0, "cap": 40.0, "look": 14.0}
		return {"x": clampf(lp.x, -6.0, 6.0) * 0.5, "cap": 99.0, "look": 10.0}
