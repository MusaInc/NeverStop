class_name Car
extends RigidBody3D
## Arcade raycast-suspension car on Jolt. One model drives the player, every
## police unit and wrecked civilians, so police mistakes (overshot corners,
## pile-ups) come from the same physics the player fights.
##
##  * Four suspension rays: spring + damper along the body's up axis, the
##    reaction applied at the contact point (so braking dives, cornering rolls
##    and landings compress for real).
##  * Tyres: lateral force from slip angle (peak at SLIP_PEAK, then a lower
##    sliding grip), longitudinal drive/brake; both clamped by a friction
##    circle on each wheel's normal load. The handbrake locks the rears and
##    drops their sliding grip: oversteer you can hold.
##  * Arcade layer (all tunable in the spec): speed-sensitive steering, a yaw
##    assist toward the steering's intended yaw rate while gripping, a drift
##    assist that holds a slide's angle instead of spinning out, mild
##    downforce, self-levelling and a little yaw control in the air.
##  * Damage: contact impulses (from _integrate_forces) become per-side
##    damage, a short loss of grip after a heavy side hit, less power, a
##    steering pull and smoke. Body panels (bumpers, bonnet, boot, doors and
##    any Workshop armour plates) wear down per hit and fall off (`parts`,
##    `part_lost`); a side with its panel gone takes more damage. `health` 0
##    = immobilised, except the player's car: its engine never dies
##    (`immortal`), it just gets slower and smokier until it is repaired.

signal impact(strength: float, at: Vector3, normal: Vector3, other: Object)
signal landed(airtime: float, impact_speed: float)
signal wrecked
signal part_lost(part: String, at: Vector3, normal: Vector3)
signal repaired
signal splashed(at: Vector3, speed: float)
## A localised damage event (CarVisual and the game's feedback listen):
## kind = "glass" (what = front/rear/left/right, crack 0..1, 1 = shattered),
## "lamp" (head_l/head_r/tail_l/tail_r broken), "tyre" (wheel index),
## "susp" (wheel index), "overheat", "breakdown", "scrape" (side), "roof".
signal damaged(kind: String, what: Variant, at: Vector3)

## Body panels that can come off, and the impact side that wears each one.
## (Plates only exist with Workshop armour plating; they take the hit first.)
const PARTS := ["bumper_f", "bumper_r", "hood", "boot", "door_l", "door_r"]
const PLATES := ["plate_f", "plate_r", "plate_l", "plate_rt"]
const SIDE_PARTS := {"front": ["bumper_f", "hood"], "rear": ["bumper_r", "boot"], "left": ["door_l"], "right": ["door_r"]}
const SIDE_PLATE := {"front": "plate_f", "rear": "plate_r", "left": "plate_l", "right": "plate_rt"}

const GRAVITY := 9.8
const SLIP_PEAK := deg_to_rad(9.0)
const RAY_MASK := 1 | (1 << 3)          # buildings/structures + street surface
const BODY_LAYER := 1 << 2              # vehicles
const BODY_MASK := 1 | (1 << 2) | (1 << 3) | (1 << 6) | (1 << 7)  # world, vehicles, street, trains, solid props
## Kerbs are 0.15 m; the hull floor stays above this so they go under the car.
const KERB_CLEAR := 0.3
## Ledges up to this tall (above the ground under the car) are climbed, not crashed into.
const STEP_MAX := 0.62
## Arcade turning at town speeds (fading out by ~50 km/h): how far past plain
## tyre grip full lock may rotate the car, and the extra pivot (U-turns fit a street).
const TURN := 2.3
## (Was 1.6: the body rotated faster than its wheels pointed at town speeds,
## which looked like a pivot on the spot with the tail sliding out. The extra
## tightness now comes from more wheel lock at low speed – LOW_LOCK.)
const LOW_SPEED_PIVOT := 1.0
## Extra front-wheel lock at crawl / town speed (x spec lock, fading out by
## ~50 km/h): U-turns still fit a street and the wheels show why.
const LOW_LOCK := 0.2
## How hard a held drift curves round (x tyre grip): a slide turns tighter than gripping.
const DRIFT_PATH := 1.25
## The 360: one full turn of the body relative to the direction of travel.
const SPIN_RATE_MAX := 8.5      # rad/s of rotation relative to the travel direction
const SPIN_DECEL := 16.0        # rad/s² – the rotation eases off into the exit
## A police car hitting the player this hard (m/s of impulse) on a side or
## rear quarter spins the player out: control comes back after spin_out_t.
## (Was 12.5: only a T-bone at ~45 km/h counted, so police contact rarely
## did anything – owner: "too easy, poor aim".)
const SPIN_OUT_DV := 8.0

var spec: Dictionary
## Controls, set every frame by the driver (player input or an AI brain).
var throttle := 0.0   # 0..1
var brake := 0.0      # 0..1
var reverse_enabled := true
var steer := 0.0      # -1 left .. +1 right
var handbrake := false
## Engine and top-speed multiplier (police catch-up out of view; 1 = stock).
var pace := 1.0
var power_slide := 0.0  # 0..1 progressive rear slip from the drive pad
## A one-off "stunt" (the 360): kind, clean exit. Score + HUD listen.
signal stunt(kind: String, clean: bool)
var nitro := false
## Kickdown: the gearbox drops a gear for full-throttle overtaking (City
## Empire's drive pad, slide up). More pull through the mid range, no boost
## past the car's top speed and nothing like NOS. Off everywhere else.
var kickdown := false
## Driver: "player", "police", "civilian" (affects damage scale and scoring).
var role := "player"

# --- state (read by camera, audio, HUD, AI) ---
var reverse_gear := false
var brake_lamps := false
var forward_speed := 0.0       # m/s along the body's forward axis
var speed := 0.0               # |velocity| m/s
var drift_angle := 0.0         # rad, signed slip of the body's velocity vs heading
var drifting := false
var wheels_on_ground := 0
var airtime := 0.0
var rpm := 0.0                 # 0..1 for engine audio
var gear := 1
var health := 1.0
var dmg := {"front": 0.0, "rear": 0.0, "left": 0.0, "right": 0.0}
var wheel_slip: PackedFloat32Array = [0.0, 0.0, 0.0, 0.0]  # 0..1 for smoke/skids
var scraping := 0.0            # 0..1, metal on wall
var nitro_amount := 1.0
var disabled := false          # wrecked: no drive, no steering
var stuck_time := 0.0
var upside_time := 0.0
## Rollover (player, 2026-12-08 owner: "have my car roll"): a hard side hit
## or a fast sideways trip tips the car over. While roll_t > 0 the roll
## damping and air levelling let it tumble; once it comes to rest on its
## side or roof it rights itself in place (righting_t) instead of being
## teleported back to a lane.
var roll_t := 0.0
var righting_t := 0.0
var rolls := 0
const ROLL_DV := 15.0
var steer_angle := 0.0
var last_impact_time := -10.0
var last_impact_strength := 0.0
var grip_loss := 0.0           # seconds of reduced grip after a heavy hit
var puncture := 0.0            # 1 = tyres shredded by a spike strip
var climbed_kerb := 0.0        # > 0 just after hopping a kerb/ledge (camera, audio)
## Panel condition 1..0; a part at 0 has fallen off. Plates only with plating.
var parts := {}
## The player's engine never dies: damage slows the car, never stops it.
var immortal := false
# --- localised damage (vehicle damage overhaul 2026-11-25) ---------------
## Per wheel FL, FR, RL, RR: 0 sound .. 1 flat / collapsed.
var tyre := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
var susp := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
## Engine 1 healthy .. 0 seized; coolant 1 full .. 0 dry; temp 0 cold .. 1 boiling.
var engine := 1.0
var coolant := 1.0
var temp := 0.0
var overheated := false        # boiling: limp power until it cools down
## Glazing: crack level per pane group (>= 1 shattered).
var glass := {"front": 0.0, "rear": 0.0, "left": 0.0, "right": 0.0}
## Lamps that still work.
var lamps_ok := {"head_l": true, "head_r": true, "tail_l": true, "tail_r": true}
## Paint scratches / bare metal per side 0..1, and the colour scraped onto
## each side by the other car (paint transfer).
var scuff := {"front": 0.0, "rear": 0.0, "left": 0.0, "right": 0.0}
var transfer := {}             # side -> Color
var roof := 0.0                # roof crush from rollovers 0..1
var impact_kind := ""          # last: parking / scrape / crash / heavy / rollover
var _hits_near: Array = []     # [time, side] recent impacts (repeated-hit escalation)
var _scrape_t := 0.0
var _scrapes: Array = []       # low, sliding contacts this step: [at, other]
var last_hit_by: Car            # who hit us last (for kill credit)
var jump_cd := 0.0              # hydraulics cooldown (Workshop)
# --- drift mode (2026-12 handling pass) -----------------------------------
## Held drift: started by DRIFT (handbrake) + steering at speed, or the drive
## pad's power slide, or a big slide on throttle. While on, steering INTO the
## slide sets the angle and how tightly it curves, throttle holds the speed
## and adds angle, centring the wheel (or braking) ends it with a smooth
## grip recovery, and full opposite lock flicks it across into the next bend.
var drift_mode := false
var drift_side := 0.0           # +1 sliding round a right-hander, -1 left
var drift_amt := 0.0            # 0..1 blend between grip and drift handling
var _drift_age := 0.0
var _drift_exit_t := 0.0
var _counter_t := 0.0
var _hb_prev := false
## Over-rotation (2026-12-08 rework – no double-tap, owner: "part of the
## same control"): hold a drift at full lock with DRIFT held (or full
## throttle) once it's at its widest angle and the car keeps rotating;
## how hard you push sets how fast. Ease the wheel off and it stops where
## it is – back into the drift under ~110°, a slide-round U-turn past that,
## all the way round is the 360.
var spin_active := false
var spin_side := 0.0
var spin_progress := 0.0        # 0..1 of the full rotation (HUD)
var last_spin_clean := false
var _spin_u := 0.0              # unwrapped body angle vs travel (rad)
var _spin_t := 0.0
var _spin_v0 := 0.0
var _beta_prev := 0.0
var _push_t := 0.0
## After a slide U-turn: hold the heading while the tyres scrub the old
## travel off (grip alone swung the body back round), then drive away.
var _uturn_t := 0.0
const OVER_HOLD := 0.3          # s pushed at the widest angle before it rotates on
const UTURN_A := 110.0          # deg: released past this = a U-turn, not a drift
## Seconds of a police spin-out left (no yaw help).
var spin_out_t := 0.0
var _tyre_f := Vector3.ZERO      # planar sum of the tyre forces this step

# wheel layout (local, at the suspension top), filled from spec
var _wheel_pos: Array[Vector3] = []
var _rays: Array[RayCast3D] = []
var _comp: PackedFloat32Array = [0.0, 0.0, 0.0, 0.0]
var _contact: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
var _normal: Array[Vector3] = [Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP]
var _hit: Array[bool] = [false, false, false, false]
var wheel_spin: PackedFloat32Array = [0.0, 0.0, 0.0, 0.0]
var _wheel_omega: PackedFloat32Array = [0.0, 0.0, 0.0, 0.0]
var wheel_comp_visual: PackedFloat32Array = [0.0, 0.0, 0.0, 0.0]
var body_pitch := 0.0            # rad, visual weight-transfer pitch (dive < 0, squat > 0)
var body_roll := 0.0             # rad, visual weight-transfer roll (lean outward in corners)
var _prev_vel := Vector3.ZERO
var _prev_fwd_speed := 0.0
var _was_air := false
var _air_peak_fall := 0.0
var _gear_timer := 0.0
var _impacts: Array = []       # filled in _integrate_forces, handled in _physics_process
var _loads := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
var _steps: Array = []         # low contacts with the world: [at, normal, dv]
var _time := 0.0
var visual: Node3D             # CarVisual (optional)
## Water: the sea / river surface is at WATER_Y and its collision floor sits
## ~1.4 m under it, so a car that goes in would otherwise drive about on the
## bottom. In the water the engine is dead and the car wallows to a stop;
## whoever owns the car (Game / PursuitDirector / CivilianTraffic) reacts to
## `in_water` / `water_t` (recover, write off, recycle).
const WATER_Y := -1.6
static var water_check := Callable()   # (Vector3) -> bool, set by Game
var in_water := false
var water_t := 0.0


func setup(p_spec: Dictionary, p_role := "player") -> void:
	spec = p_spec.duplicate()
	role = p_role
	immortal = role == "player"
	_reset_parts()
	process_physics_priority = 10  # after every driver has set the controls
	mass = float(spec["mass"]) * float(spec.get("mass_scale", 1.0))
	collision_layer = BODY_LAYER
	collision_mask = BODY_MASK
	contact_monitor = true
	max_contacts_reported = 6
	continuous_cd = true
	can_sleep = false
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp = 0.6
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, spec.get("com_y", 0.25), 0)
	var mat := PhysicsMaterial.new()
	mat.friction = 0.20
	mat.bounce = 0.12
	physics_material_override = mat
	var size: Vector3 = spec["size"]  # width, height, length
	var shape := CollisionShape3D.new()
	# A chamfered hull (not a box) so corners glance off walls and other cars.
	var h := ConvexPolygonShape3D.new()
	var hw := size.x * 0.5
	var hl := size.z * 0.5
	var y0 := spec["ride"] as float - 0.05
	var y1 := y0 + size.y * 0.55
	var y2 := y0 + size.y
	var ch := 0.28
	# The hull's floor sits above kerb height and its nose and tail are
	# wedged, so kerbs and low ledges go under the car (the wheels ride up
	# them) and anything a little taller is ramped over instead of stopping
	# the car dead. The drawn body hangs a few cm lower; nobody can tell.
	var yb := maxf(y0, KERB_CLEAR)
	var wedge := 0.34
	var pts := PackedVector3Array()
	for z in [-hl, hl]:
		var zi := (z as float) - signf(z) * ch
		var zb := (z as float) - signf(z) * (ch + wedge)
		pts.append_array([Vector3(-hw + 0.1, yb, zb), Vector3(hw - 0.1, yb, zb),
			Vector3(-hw, y1, zi), Vector3(hw, y1, zi), Vector3(-hw + ch, y1, z), Vector3(hw - ch, y1, z)])
	# Lower side line, a little in from the sides (kerbs scraped sideways in a drift).
	for z in [-hl * 0.55, hl * 0.55]:
		pts.append_array([Vector3(-hw, yb + 0.12, z), Vector3(hw, yb + 0.12, z)])
	var cab_f := -hl * 0.35
	var cab_r := hl * 0.7
	for z in [cab_f, cab_r]:
		pts.append_array([Vector3(-hw * 0.82, y2, z), Vector3(hw * 0.82, y2, z)])
	# Bumper band: square ends from just above the step the wedges must ramp
	# (STEP_MAX) to the shoulder line, in the same hull (a second shape made a
	# compound body that took ledges worse). Two cars meet face to face here;
	# with wedges only, a rear-ender ramped one car up onto the other's bonnet
	# (a struck taxi ended up on your car). Kerbs and ledges up to STEP_MAX
	# still pass under it and ride the wedge.
	var bb := STEP_MAX + 0.16
	var bt := maxf(y1, bb + 0.25)
	if bt < y2:
		for z in [-hl + 0.04, hl - 0.04]:
			for y in [bb, bt]:
				pts.append_array([Vector3(-hw + 0.06, y, z), Vector3(hw - 0.06, y, z)])
	h.points = pts
	shape.shape = h
	add_child(shape)
	_wheel_pos.clear()
	var wb: float = spec["wheelbase"] * 0.5
	var tr: float = spec["track"] * 0.5
	var top: float = spec["wheel_r"] + spec["susp_len"] - 0.08
	_wheel_pos = [Vector3(-tr, top, -wb), Vector3(tr, top, -wb), Vector3(-tr, top, wb), Vector3(tr, top, wb)]
	for i in 4:
		var r := RayCast3D.new()
		r.position = _wheel_pos[i]
		r.target_position = Vector3(0, -(spec["susp_len"] + spec["wheel_r"] + 0.1), 0)
		r.collision_mask = RAY_MASK
		r.add_exception(self)
		r.hit_back_faces = false
		add_child(r)
		_rays.append(r)
	# Inertia: a box of the car's size, a little more yaw inertia for stability.
	inertia = Vector3(
		mass * (size.y * size.y + size.z * size.z) / 12.0,
		mass * (size.x * size.x + size.z * size.z) / 12.0 * 1.1,
		mass * (size.x * size.x + size.y * size.y) / 12.0)


func wheel_local(i: int) -> Vector3:
	var top := _wheel_pos[i]
	var rest: float = spec["susp_len"]
	return top + Vector3(0, -(rest - wheel_comp_visual[i]) - 0.0, 0)


## Inside front tyre follows a tighter arc than the outside tyre.
func wheel_steering(i: int) -> float:
	if i >= 2:
		return 0.0
	var wb: float = spec["wheelbase"]
	var tangent := tan(steer_angle)
	return atan2(wb * tangent, wb - _wheel_pos[i].x * tangent)


func wheel_contact_normal(i: int) -> Vector3:
	return _normal[i]


func wheel_contact(i: int) -> bool:
	return _hit[i]


func wheel_contact_point(i: int) -> Vector3:
	return _contact[i]


func reset_damage() -> void:
	health = 1.0
	for k in dmg:
		dmg[k] = 0.0
	disabled = false
	grip_loss = 0.0
	puncture = 0.0
	nitro_amount = 1.0
	_reset_parts()
	reset_mechanical()
	reset_body()


## Garage: the mechanical half of a repair (engine, cooling, tyres,
## suspension, alignment) – the bodywork stays as it is.
func reset_mechanical() -> void:
	tyre = PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	susp = PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	engine = 1.0
	coolant = 1.0
	temp = 0.0
	overheated = false
	puncture = 0.0
	disabled = false
	health = maxf(health, 1.0 - 0.5 * body_damage())
	for k in dmg:
		dmg[k] = minf(dmg[k], 0.35)   # (no pull, no power loss left over)


## Garage: bodywork, glass, lamps and paint as new.
func reset_body() -> void:
	for k in glass:
		glass[k] = 0.0
	for k in lamps_ok:
		lamps_ok[k] = true
	for k in scuff:
		scuff[k] = 0.0
	transfer = {}
	roof = 0.0
	_reset_parts()


## 0..1: how bad the bodywork looks (panels, dents by side, glass, roof).
func body_damage() -> float:
	var d := 0.0
	for k in dmg:
		d = maxf(d, float(dmg[k]))
	var g := 0.0
	for k in glass:
		g += minf(1.0, float(glass[k])) * 0.25
	var lost := float(parts_lost()) / maxf(float(parts.size()), 1.0)
	return clampf(d * 0.6 + g * 0.2 + lost * 0.3 + roof * 0.3, 0.0, 1.0)


## 0..1: how bad it drives (engine, cooling, tyres, suspension).
func mech_damage() -> float:
	var t := 0.0
	var su := 0.0
	for i in 4:
		t = maxf(t, tyre[i])
		su = maxf(su, susp[i])
	return clampf((1.0 - engine) * 0.5 + (1.0 - coolant) * 0.15 + t * 0.2 + su * 0.25 + maxf(puncture, 0.0) * 0.1, 0.0, 1.0)


## Everything that has to survive parking, storage and a save.
func damage_state() -> Dictionary:
	return {"health": health, "dmg": dmg.duplicate(), "parts": parts.duplicate(), "tyre": Array(tyre), "susp": Array(susp),
		"engine": engine, "coolant": coolant, "glass": glass.duplicate(), "lamps": lamps_ok.duplicate(),
		"scuff": scuff.duplicate(), "transfer": transfer.keys().map(func(k): return [k, (transfer[k] as Color).to_html()]),
		"roof": roof, "puncture": puncture}


func apply_damage_state(d: Dictionary) -> void:
	if d.is_empty():
		return
	health = float(d.get("health", 1.0))
	for k in (d.get("dmg", {}) as Dictionary):
		dmg[k] = float(d["dmg"][k])
	for k in (d.get("parts", {}) as Dictionary):
		parts[k] = float(d["parts"][k])
	var ty: Array = d.get("tyre", [])
	var su: Array = d.get("susp", [])
	for i in mini(4, ty.size()):
		tyre[i] = float(ty[i])
	for i in mini(4, su.size()):
		susp[i] = float(su[i])
	engine = float(d.get("engine", 1.0))
	coolant = float(d.get("coolant", 1.0))
	for k in (d.get("glass", {}) as Dictionary):
		glass[k] = float(d["glass"][k])
	for k in (d.get("lamps", {}) as Dictionary):
		lamps_ok[k] = bool(d["lamps"][k])
	for k in (d.get("scuff", {}) as Dictionary):
		scuff[k] = float(d["scuff"][k])
	transfer = {}
	for e in d.get("transfer", []):
		transfer[String(e[0])] = Color.html(String(e[1]))
	roof = float(d.get("roof", 0.0))
	puncture = float(d.get("puncture", 0.0))


func _reset_parts() -> void:
	parts = {}
	for p in PARTS:
		parts[p] = 1.0
	if int(spec.get("mod_plating", 0)) > 0:
		for p in PLATES:
			parts[p] = 1.0


## A repair pickup: good as new (panels back on, dents out, tyres fixed).
func repair_full() -> void:
	var keep_nitro := nitro_amount
	reset_damage()
	nitro_amount = maxf(keep_nitro, 0.5)
	repaired.emit()


func parts_lost() -> int:
	var n := 0
	for p in parts:
		if parts[p] <= 0.0:
			n += 1
	return n


## Hydraulics (Workshop): a hop straight up – over a roadblock, a spike
## strip or a pile-up. Needs wheels on the ground.
func hydraulic_jump() -> bool:
	var lvl := int(spec.get("mod_jump", 0))
	if lvl <= 0 or jump_cd > 0.0 or wheels_on_ground < 2 or disabled:
		return false
	jump_cd = 6.0 if lvl == 1 else 4.0
	var up := global_basis.y
	linear_velocity += up * (7.5 if lvl == 1 else 9.5) + Vector3.UP * 0.5
	angular_velocity *= 0.3
	return true


## Full lock at this speed. Speed-sensitive the way a good arcade racer is:
## at every speed full lock asks for (a touch more than) what the tyres can
## actually deliver, so the whole stick/slider range does something and the
## fronts never get thrown to a huge slip angle (the old curve saturated grip
## at ~60 % input above 100 km/h, then snapped the nose in and overshot).
func max_steer_angle() -> float:
	var v := maxf(absf(forward_speed), 1.0)
	# Town speed: more lock (and long-wheelbase trucks at least enough for
	# a ~3.7 m rear-axle radius, so they still U-turn across a street).
	var lock0 := deg_to_rad(spec["steer_lock"])
	var lock_low := maxf(lock0 * (1.0 + LOW_LOCK), minf(atan(float(spec["wheelbase"]) / 3.7), deg_to_rad(46.0)))
	var lock := lerpf(lock0, lock_low, 1.0 - smoothstep(5.0, 17.0, v))
	var fast := deg_to_rad(spec["steer_fast"])
	var grip_yaw: float = spec["grip"] * GRAVITY * 1.1 / maxf(v, 4.0)
	# Arcade: full lock asks for well over what the tyres alone could do
	# (the yaw assist and path-follow force below deliver it), so a full
	# flick is a genuinely sharp turn at any speed.
	var ideal := atan(float(spec["wheelbase"]) * grip_yaw * float(spec.get("turn", 1.7)) / v) + SLIP_PEAK * float(spec.get("steer_slip", 0.3))
	return clampf(ideal, minf(fast, lock), lock)


## A game's own parked car (`park_lock`): once it has settled with nobody
## in it, it locks in place (frozen static), so walking into it doesn't shove
## it; getting in (`occupied`) or place() releases it.
var park_lock := false
var occupied := false
var _still := 0.0


func _physics_process(dt: float) -> void:
	Prof.begin("car")
	if freeze:
		Prof.end("car")
		return
	if park_lock and not occupied:
		_still = _still + dt if linear_velocity.length() < 0.15 and angular_velocity.length() < 0.15 else 0.0
		if _still > 0.6:
			freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
			reverse_gear = false
			brake_lamps = false
			freeze = true
			linear_velocity = Vector3.ZERO
			angular_velocity = Vector3.ZERO
			Prof.end("car")
			return
	_time += dt
	var xf := global_transform
	var b := xf.basis
	var up := b.y
	var fwd := -b.z
	var right := b.x
	var vel := linear_velocity
	speed = vel.length()
	forward_speed = vel.dot(fwd)
	var lat_speed := vel.dot(right)
	var planar := Vector2(forward_speed, lat_speed)
	drift_angle = atan2(lat_speed, absf(forward_speed)) if planar.length() > 4.0 else 0.0

	# Perk: some cars patch themselves up when they're left alone for a bit.
	var rep: float = spec.get("repair", 0.0)
	if rep > 0.0 and not disabled and _time - last_impact_time > 4.0 and health < 1.0:
		health = minf(1.0, health + rep * dt)
		for k in dmg:
			dmg[k] = maxf(0.0, dmg[k] - rep * dt)
	# --- controls with damage ---
	var power_scale: float = 1.0 - 0.45 * maxf(dmg["front"], dmg["rear"]) - 0.25 * (1.0 - health)
	if immortal:
		power_scale = maxf(power_scale, 0.62)  # beaten up, never dead
	_cooling(dt)
	# A tired engine pulls less; a boiling one limps home. (Your own car,
	# 2026-11-26: a much tougher engine – the penalties no longer stack
	# down to a standstill after a few crashes; it always keeps >= 78 %.)
	power_scale *= lerpf(0.8 if immortal else 0.45, 1.0, engine)
	if overheated:
		power_scale *= 0.85 if immortal else 0.3
	if immortal:
		power_scale = maxf(power_scale, 0.78)
	jump_cd = maxf(0.0, jump_cd - dt)
	_check_water(dt)
	var thr := 0.0 if disabled or in_water else throttle
	var brk := 1.0 if disabled else brake
	var str_in := 0.0 if disabled else steer
	var slide := clampf(power_slide, 0.0, 1.0) if not disabled and not in_water and brk < 0.18 and forward_speed > 7.0 else 0.0
	# Front-end damage pulls the steering (misalignment) – correctable.
	var pull: float = (dmg["left"] - dmg["right"]) * 0.12 + dmg["front"] * 0.05 * sin(_time * 0.7)
	# Bent front suspension and a flat front tyre drag the car to their side.
	pull += (susp[1] - susp[0]) * 0.16 + (tyre[1] - tyre[0]) * 0.12
	var target_steer := clampf(str_in + pull, -1.0, 1.0) * max_steer_angle()
	# Constant time from centre to full lock at any speed (~0.17 s, quicker
	# on the sharper cars): fast enough to feel direct, slow enough that a
	# flick at 150 km/h can't spike the yaw rate.
	var steer_rate := max_steer_angle() / 0.09 * float(spec.get("steer_rate", 200.0)) / 200.0 * float(spec.get("turn_rate", 1.0))
	# Unwinding (back to centre or across to counter-steer) is quicker than
	# winding on: catching a slide should never feel laggy.
	if absf(target_steer) < absf(steer_angle) or signf(target_steer) != signf(steer_angle):
		steer_rate *= 1.7
	# Crawling: the rack winds on at a believable pace (a thumb jumping to
	# full lock at walking pace used to swing the nose in one frame).
	steer_rate *= lerpf(0.8, 1.0, smoothstep(2.0, 9.0, speed))
	steer_angle = move_toward(steer_angle, target_steer, steer_rate * dt)

	# The parking brake holds the car after exit. Only an active driver
	# holding the service brake at near standstill selects reverse.
	var active_driver := not disabled and not in_water and (not park_lock or occupied)
	var reversing := active_driver and reverse_enabled and not handbrake and brk > 0.5 \
		and forward_speed < 0.45 and thr < 0.5
	reverse_gear = reversing
	brake_lamps = active_driver and not reversing and brk > 0.1
	var drive := 0.0
	var top: float = spec["top_speed"] * pace * (1.0 - 0.2 * (1.0 - health)) * (1.0 - 0.18 * puncture)
	if reversing:
		drive = -0.45 * brk
		brk = 0.0
		top = 12.0
	else:
		drive = thr
	var using_nitro: bool = nitro and nitro_amount > 0.0 and thr > 0.1 and not disabled and spec.get("nitro", 0.0) > 0.0
	if using_nitro:
		nitro_amount = maxf(0.0, nitro_amount - dt / spec.get("nitro_time", 4.0))
		top *= 1.18
	elif not nitro:
		nitro_amount = minf(1.0, nitro_amount + dt * float(spec.get("nitro_regen", 0.02)))

	# Engine force curve: strong low down, tapering to zero at top speed.
	var sp_t := clampf(absf(forward_speed) / maxf(top, 1.0), 0.0, 1.2)
	var curve := clampf(1.0 - pow(sp_t, 3.0), 0.0, 1.0)
	if forward_speed < 0.0 and drive > 0.0:
		curve = 1.0
	var launch := lerpf(1.0, lerpf(1.26, 1.0, smoothstep(0.0, 0.48, sp_t)), smoothstep(0.68, 1.0, absf(drive)))
	var engine_f: float = spec["engine"] * float(spec.get("engine_gain", 1.0)) * 1.10 * launch * mass * drive * curve * power_scale * pace
	if kickdown and drive > 0.9 and not reversing:
		# A lower gear: strongest in the middle of the rev range, fading
		# toward top speed (a kickdown can't add speed the car doesn't have).
		engine_f *= 1.0 + 0.34 * clampf(1.0 - sp_t, 0.0, 1.0) * clampf(sp_t * 4.0, 0.45, 1.0)
	# Nitro is a straight shove (not through the tyres: on a RWD muscle car
	# the rears were already spinning, so the boost just became wheelspin).
	var nitro_f := 0.0
	if using_nitro:
		nitro_f = spec["engine"] * mass * 0.75 * spec.get("nitro", 0.0)
	# Engine braking: lifting off GAS slows the car like a real one (it used
	# to coast at 0.4 m/s², which made press-to-go feel like driving on ice).
	var coast := 0.0
	if thr < 0.05 and not reversing and not disabled:
		coast = mass * (float(spec.get("engine_brake", 1.2)) + 1.3 * minf(sp_t, 1.0))
	# GAS while still rolling backwards brakes first, then drives off.
	var auto_brk := clampf(thr, 0.0, 1.0) if (thr > 0.1 and forward_speed < -0.5 and not reversing) else 0.0
	brake_lamps = brake_lamps or (active_driver and auto_brk > 0.1)
	_update_gears(sp_t, thr, dt)

	# --- wheels ---
	var susp_stiff: float = maxf(float(spec.get("susp_stiff", 1.0)), 0.35)
	var k: float = spec["spring"] * mass * susp_stiff
	var c: float = spec["damper"] * mass * sqrt(susp_stiff)
	var rest0: float = spec["susp_len"]
	var rest := rest0
	var wr: float = spec["wheel_r"]
	var wet_grip := 1.0 - 0.11 * clampf(CarVisual.visible_wetness, 0.0, 1.0)
	var mu: float = spec["grip"] * wet_grip * (1.0 - 0.25 * (1.0 - health)) * (1.0 - 0.28 * puncture)
	var brake_scale: float = float(spec.get("brake_force", 1.0))
	var rear_slip_k: float = float(spec.get("drift_slip", 1.0))
	var roll_gain: float = float(spec.get("roll_gain", 1.0))
	var turn_rate_k: float = float(spec.get("turn_rate", 1.0))
	if grip_loss > 0.0:
		mu *= 0.45
		grip_loss -= dt
	var ground := 0
	var drv: String = spec["drive"]
	var n_driven := 2 if drv != "awd" else 4
	var loads := _loads
	loads[0] = 0.0
	loads[1] = 0.0
	loads[2] = 0.0
	loads[3] = 0.0
	var rear_sliding := 0.0
	_tyre_f = Vector3.ZERO
	var roll_lift: float = spec.get("com_y", 0.4) * spec.get("roll_center", 0.75)
	for i in 4:
		var r := _rays[i]
		# Cast now: a RayCast3D's own update is a physics frame old, which at
		# 25 m/s puts the hit 40 cm behind the wheel and unloads it.
		var front := i < 2
		var driven := drv == "awd" or (drv == "rwd" and not front) or (drv == "fwd" and front)
		var hb := handbrake and not front and not disabled
		# A collapsed strut sits low and soft; a flat tyre rides on its rim.
		rest = rest0 * (1.0 - 0.38 * susp[i]) - 0.06 * tyre[i]
		r.force_raycast_update()
		_hit[i] = r.is_colliding()
		if not _hit[i]:
			_comp[i] = move_toward(_comp[i], 0.0, dt * 2.0)
			wheel_comp_visual[i] = _comp[i]
			wheel_slip[i] = 0.0
			var free_spin := _wheel_omega[i] * exp(-dt * 0.65)
			if driven and absf(drive) > 0.12 and not hb:
				free_spin = clampf(free_spin + drive * 32.0 * dt, -12.0 / wr, maxf(top, speed) / wr + 16.0)
			_spin_wheel(i, 0.0 if hb else free_spin, 24.0 if hb else 60.0, dt)
			continue
		ground += 1
		var p := r.get_collision_point()
		var n := r.get_collision_normal()
		var origin := xf * _wheel_pos[i]
		var dist := (origin - p).dot(up)
		var comp := clampf(rest + wr - dist, 0.0, rest + 0.15)
		# Rolling onto a kerb compresses the spring 15 cm in one tick; an
		# unclamped damper turns that into a launch. Cap the damper speed and
		# use automotive asymmetric damping (softer bump, firmer rebound).
		var comp_v := clampf((comp - _comp[i]) / dt, -3.0, 3.0)
		_comp[i] = comp
		wheel_comp_visual[i] = lerpf(wheel_comp_visual[i], minf(comp, rest), 1.0 - exp(-26.0 * dt))
		var damp_k := 0.92 if comp_v >= 0.0 else 1.18
		var fz := maxf(0.0, k * (1.0 - 0.3 * susp[i]) * comp + c * (1.0 - 0.45 * susp[i]) * damp_k * comp_v)
		# Progressive bump stop: smooth cushion near full travel, firm past rest.
		var cushion := rest * 0.85
		if comp > cushion:
			var t_stop := clampf((comp - cushion) / maxf(rest - cushion, 0.01), 0.0, 1.0)
			fz += t_stop * t_stop * k * rest * 0.28
		if comp > rest:
			fz += (comp - rest) * k * 6.0
		fz = minf(fz, mass * GRAVITY * 3.5)
		loads[i] = fz
		_contact[i] = p
		_normal[i] = n
		var at := p - global_position
		apply_force(up * fz, at)
		# Tyre frame on the contact plane.
		var wfwd := fwd
		if i < 2:
			wfwd = fwd.rotated(up, -wheel_steering(i))
		wfwd = (wfwd - n * wfwd.dot(n)).normalized()
		var wside := wfwd.cross(n).normalized()  # points right
		var pv := vel + angular_velocity.cross(at)
		var v_long := pv.dot(wfwd)
		var v_lat := pv.dot(wside)
		var mu_w: float = mu * (spec["grip_front"] if front else spec["grip_rear"] * rear_slip_k) * (1.0 - 0.42 * tyre[i]) * (1.0 - 0.15 * susp[i])
		var slide_mu: float = mu_w * spec.get("slide", 0.82)
		if hb:
			slide_mu = mu_w * spec.get("hb_grip", 0.42)
		# Lateral: slip angle -> force (peak, then sliding grip).
		var slip := atan2(v_lat, maxf(absf(v_long), 2.5))
		var s_ratio := absf(slip) / SLIP_PEAK
		var lat_mu: float = mu_w * minf(s_ratio, 1.0) if s_ratio <= 1.0 else lerpf(mu_w, slide_mu, clampf((s_ratio - 1.0) / 2.0, 0.0, 1.0))
		if hb:
			lat_mu = minf(lat_mu, slide_mu)
		elif not front and slide > 0.0:
			lat_mu = minf(lat_mu, mu_w * lerpf(1.0, 0.53, slide))
		# Drift mode: the rears let go (the drift controller does the rest);
		# in the 360 neither axle fights the rotation.
		if spin_active:
			lat_mu *= 0.3
		elif not front and drift_amt > 0.0:
			lat_mu = minf(lat_mu, mu_w * lerpf(1.0, 0.5, drift_amt))
		var f_lat: float = -signf(slip) * lat_mu * fz
		# Low speed: kill creep sideways (parking-lot stability).
		if absf(v_long) < 3.0 and absf(v_lat) < 2.0:
			f_lat = -v_lat * mass * 0.25 * 4.0
			f_lat = clampf(f_lat, -mu_w * fz, mu_w * fz)
		# Longitudinal.
		var drive_force := engine_f / n_driven if driven else 0.0
		var f_long := drive_force
		var b_in := maxf(brk, auto_brk)
		if b_in > 0.0 and not reversing:
			var bf: float = spec["brake"] * brake_scale * mass * b_in * (0.64 if front else 0.36)
			f_long -= signf(v_long) * minf(bf, absf(v_long) * mass * 0.25 / dt)
		if hb:
			f_long -= signf(v_long) * minf(mass * 3.5 * 0.5, absf(v_long) * mass * 0.25 / dt)
		f_long -= v_long * mass * (0.0015 + 0.03 * tyre[i])  # rolling resistance (a flat drags)
		if disabled:
			f_long -= signf(v_long) * minf(mass * 6.0 * 0.25, absf(v_long) * mass * 0.25 / dt)
		# Engine braking on the driven wheels.
		if driven and coast > 0.0:
			f_long -= signf(v_long) * minf(coast / n_driven, absf(v_long) * mass * 0.25 / dt)
		# Friction circle.
		var cap: float = (mu_w if not hb else slide_mu * 1.3) * fz
		# ABS: braking never takes the grip the tyre needs to corner, so
		# braking mid-turn slows the car instead of spinning it (it used to
		# slide every car out to ~65°).
		if b_in > 0.0 and not hb and absf(f_long) > 0.0:
			var room := sqrt(maxf(cap * cap - f_lat * f_lat, 0.0))
			f_long = signf(f_long) * minf(absf(f_long), maxf(room, cap * 0.35))
		var f := Vector2(f_long, f_lat)
		var excess := 0.0
		if f.length() > cap and f.length() > 0.0:
			excess = f.length() / maxf(cap, 1.0) - 1.0
			f = f.normalized() * cap
		# Lateral force acts at a raised roll centre (arcade: cars lean but
		# don't trip over their own tyres); drive/brake at the contact patch.
		apply_force(wfwd * f.x, at)
		apply_force(wside * f.y, at + up * roll_lift)
		_tyre_f += wfwd * f.x + wside * f.y
		var ws := clampf(maxf((s_ratio - 1.3) * 0.5, excess * 1.5), 0.0, 1.0)
		if hb and absf(v_long) > 4.0:
			ws = maxf(ws, 0.7)
		if absf(pv.length()) < 3.0:
			ws *= 0.3
		wheel_slip[i] = ws
		if not front:
			rear_sliding = maxf(rear_sliding, s_ratio)
		var target_omega := v_long / wr
		if absf(drive_force) > 1.0 and b_in < 0.1:
			var unmet := 1.0 - clampf(absf(f.x / drive_force), 0.0, 1.0)
			target_omega += signf(drive_force) * unmet * absf(drive) * 23.0
		_spin_wheel(i, 0.0 if hb else target_omega, 26.0 if hb else 48.0, dt)
	wheels_on_ground = ground

	# Anti-roll bars (front and rear axle pairs).
	var arb: float = spec.get("anti_roll", 0.6) * k / clampf(roll_gain, 0.55, 1.55)
	for axle in [[0, 1], [2, 3]]:
		var dl := _comp[axle[0]] - _comp[axle[1]]
		if _hit[axle[0]] or _hit[axle[1]]:
			var fa := dl * arb
			# The more compressed side is held up, the other pulled down.
			apply_force(up * fa, (xf * _wheel_pos[axle[0]]) - global_position)
			apply_force(up * -fa, (xf * _wheel_pos[axle[1]]) - global_position)

	if nitro_f > 0.0 and ground > 0:
		apply_central_force(fwd * nitro_f)
	# Aerodynamics: drag + downforce.
	apply_central_force(-vel * speed * spec.get("drag", 0.0009) * mass)
	if ground > 0:
		apply_central_force(-up * speed * speed * spec.get("downforce", 0.012) * float(spec.get("downforce_gain", 1.0)) * mass * 0.1)

	# --- arcade assists ---
	# Drift state with hysteresis: in above 11°, out below 6°.
	var beta := -drift_angle   # > 0: nose turned right of the direction of travel
	if drifting:
		drifting = ground >= 2 and absf(beta) > deg_to_rad(6.0) and speed > 7.0
	else:
		drifting = ground >= 2 and absf(beta) > deg_to_rad(11.0) and speed > 9.0
	var yaw_rate := angular_velocity.dot(up)
	# Full-circle body angle vs travel (the 360 needs more than ±90°).
	var beta_full := -atan2(lat_speed, forward_speed) if planar.length() > 2.0 else 0.0
	_drift_state(dt, beta, beta_full, str_in, thr, brk, slide, ground)
	spin_out_t = maxf(0.0, spin_out_t - dt)
	if ground >= 3 and not disabled:
		var wb: float = spec["wheelbase"]
		var fs := signf(forward_speed + 0.01)
		# The yaw rate the tyres can actually deliver at this speed.
		var grip_yaw := mu * GRAVITY * 1.1 / maxf(speed, 4.0)
		# Arcade turning: the more you steer, the further past plain tyre grip
		# the car is allowed to rotate (full lock ~1.7x).
		var town := 1.0 - smoothstep(5.0, 14.0, speed)
		var turn_k := lerpf(1.0, lerpf(float(spec.get("turn", 1.7)), TURN, town), clampf(absf(str_in), 0.0, 1.0))
		# Braking hard: the extra arcade rotation backs off (the tyres are busy stopping).
		turn_k = lerpf(turn_k, 1.0, clampf(brk, 0.0, 1.0) * 0.7)
		# Grip turning is the kinematic arc of the front wheels (Ackermann:
		# yaw = v·tan δ / L). Town-speed tightness now comes from the extra
		# wheel lock at low speed (max_steer_angle), which the wheels show,
		# instead of spinning the body faster than its wheels point (the old
		# 1.6x pivot read as the car swivelling on the spot).
		var want := clampf(-forward_speed * tan(steer_angle) / wb * LOW_SPEED_PIVOT, -grip_yaw * turn_k, grip_yaw * turn_k)
		var assist: float = spec.get("yaw_assist", 0.35)
		# Centred steering while gripping: hold the heading firmly (planted
		# on the straights; also cancels solver drift).
		# (Blended in, so a touch of steering doesn't drop the car off a cliff
		# from fully held to loose.)
		assist = lerpf(1.0, assist, smoothstep(0.03, 0.35, absf(str_in)))
		if drifting:
			assist = maxf(assist, 0.9)  # an unwanted slide: catch it
		if role == "player" and _time - last_impact_time < 0.6:
			assist = maxf(assist, 1.0)  # just been hit: straighten up fast
		# Stability control: rotating faster than the wheel asks for
		# (the nose snapping in on a flick) is caught firmly; turning in
		# is still left to the tyres.
		if yaw_rate * want > 0.0 and absf(yaw_rate) > absf(want) + 0.02:
			assist = maxf(assist, float(spec.get("stability", 0.9)))
		elif absf(str_in) > 0.2:
			# Turning in: the assist brings the nose round quickly.
			assist = maxf(assist, float(spec.get("turn_assist", 0.7)) * clampf(turn_rate_k, 0.85, 1.35))
		# Path follow: the direction of travel swings round with the nose
		# instead of the car sliding wide (arcade grip). The target is the
		# sideways speed of a body turning about its rear axle (the centre
		# of the car moves slightly toward the inside), so the rear tyres
		# track the arc instead of stepping out. Stronger while steering;
		# capped so a crash or a ramp still behaves; faded out in a drift.
		var grip_w := 1.0 - drift_amt
		if speed > 1.5 and grip_w > 0.0:
			var lat := vel.dot(right)
			var lat_kin := -yaw_rate * wb * 0.5
			var pf := -(lat - lat_kin) * mass * float(spec.get("path_follow", 3.0)) * (0.35 + 0.65 * absf(str_in))
			pf *= smoothstep(1.5, 3.0, speed)
			apply_central_force(right * clampf(pf, -mass * GRAVITY * 0.9, mass * GRAVITY * 0.9) * (1.0 - 0.88 * slide) * grip_w)
		if drift_amt > 0.0 or spin_active:
			var d := _drift_control(beta, str_in, thr, mu, fs, vel, right)
			var dk := 1.0 if spin_active else drift_amt
			want = lerpf(want, d.x, dk)
			assist = lerpf(assist, d.y, dk)
		if _uturn_t > 0.0:
			_uturn_t -= get_physics_process_delta_time()
			var fwd_v := vel.dot(-global_basis.z)
			if fwd_v > 1.0 or speed < 1.0 or spin_out_t > 0.0:
				_uturn_t = 0.0
			else:
				want = 0.0
				assist = 1.0
				var avu := angular_velocity
				angular_velocity = Vector3(avu.x, avu.y * 0.8, avu.z)
				var hv := Vector3(vel.x, 0.0, vel.z)
				if hv.length() > 0.1:
					apply_central_force(-hv.normalized() * mass * GRAVITY * minf(mu, 1.2) * 0.85)
		# Spun out by a big hit: the tyres alone, briefly (no yaw help).
		if spin_out_t > 0.0 and not spin_active:
			assist = minf(assist, lerpf(0.9, 0.08, clampf(spin_out_t / 0.5, 0.0, 1.0)))
		var dyaw := (want - yaw_rate)
		apply_torque(up * clampf(dyaw, -3.0, 3.0) * inertia.y * assist * 10.0)
		# Damp roll/pitch wobble.
		var rp := angular_velocity - up * yaw_rate
		apply_torque(-rp * inertia.x * (0.15 if roll_t > 0.0 else 1.2))
	elif ground == 0:
		airtime += dt
		_air_peak_fall = minf(_air_peak_fall, vel.y)
		# Air: level out slowly, nose follows the arc a little, small yaw control.
		var target_up := Vector3.UP
		var axis := up.cross(target_up)
		var lvl := 0.0 if roll_t > 0.0 else 1.0
		apply_torque(axis * inertia.x * spec.get("air_level", 3.5) * lvl)
		apply_torque(-angular_velocity * inertia.x * (0.1 if roll_t > 0.0 else 1.4))
		apply_torque(Vector3.UP * -str_in * inertia.y * 1.2)
	if ground > 0:
		if _was_air and airtime > 0.25:
			landed.emit(airtime, -_air_peak_fall)
		airtime = 0.0
		_air_peak_fall = 0.0
	_was_air = ground == 0

	# Wrecked / stuck / upside down tracking (the game decides what to do).
	if up.dot(Vector3.UP) < 0.3:
		upside_time += dt
	else:
		upside_time = 0.0
	roll_t = maxf(0.0, roll_t - dt)
	# On its roof or side and touching something: metal on tarmac grinds to
	# a halt (the tyres' friction was all it had – it slid like ice).
	if up.y < 0.4 and get_contact_count() > 0 and righting_t <= 0.0:
		var hv := Vector3(vel.x, 0.0, vel.z)
		var hs := hv.length()
		if hs > 0.05:
			var decel := minf(13.0, hs / maxf(dt, 0.001))
			apply_central_force(-hv / hs * mass * decel)
		apply_torque(-angular_velocity * inertia.x * 0.8)
		scraping = 1.0
	if role == "player" and not disabled:
		_righting(dt, up)
	if speed < 1.5 and (throttle > 0.3 or brake > 0.5) and not disabled:
		stuck_time += dt
	else:
		stuck_time = maxf(0.0, stuck_time - dt * 2.0)

	# Launch guard: a car squeezed out of a pile-up or a building's collision
	# can be shot out at absurd speed by the solver (a wreck was seen at
	# 130 m altitude). Nothing in the game legitimately climbs this fast.
	if vel.y > 18.0 or speed > 95.0:
		var lv := vel
		lv.y = minf(lv.y, 18.0)
		if lv.length() > 95.0:
			lv = lv.normalized() * 95.0
		linear_velocity = lv
		angular_velocity = angular_velocity.limit_length(6.0)
	climbed_kerb = maxf(0.0, climbed_kerb - dt)
	Prof.begin("car_steps")
	_handle_steps()
	Prof.end("car_steps")
	Prof.begin("car_impacts")
	_handle_impacts()
	Prof.end("car_impacts")
	Prof.begin("car_scrapes")
	_handle_scrapes(dt)
	Prof.end("car_scrapes")
	if in_water:
		# Wallow: heavy drag, no grip to speak of.
		var wv := linear_velocity
		var wk := exp(-2.2 * dt)
		linear_velocity = Vector3(wv.x * wk, minf(wv.y, 1.0), wv.z * wk)
		angular_velocity *= exp(-1.5 * dt)
	# Subtle weight-transfer pitch (brake dive / launch squat) and cornering
	# roll, scaled by body height and critically damped for CarVisual.
	var height_k := clampf(float((spec["size"] as Vector3).y) / 1.5, 0.72, 1.25)
	var pitch_k := lerpf(1.0, roll_gain, 0.55)
	var target_pitch := 0.0
	var target_roll := 0.0
	if ground >= 2 and not in_water:
		var long_g := clampf((forward_speed - _prev_fwd_speed) / maxf(dt, 0.001) / GRAVITY, -1.4, 1.4)
		var dive_scale := 0.030 if long_g < 0.0 else 0.020
		target_pitch = clampf(long_g * dive_scale * height_k * pitch_k, -0.052, 0.042)
		var lat_g := clampf(-forward_speed * yaw_rate / GRAVITY, -1.6, 1.6)
		target_roll = clampf(lat_g * 0.028 * height_k * roll_gain, -0.072, 0.072)
	var flex_k := 1.0 - exp(-9.0 * dt)
	body_pitch = lerpf(body_pitch, target_pitch, flex_k)
	body_roll = lerpf(body_roll, target_roll, flex_k)
	scraping = move_toward(scraping, 0.0, dt * 4.0)
	_prev_vel = vel
	_prev_fwd_speed = forward_speed
	Prof.end("car")


## Drift mode on/off, side swaps and the 360's trigger (see drift_mode).
func _drift_state(dt: float, beta: float, beta_full: float, str_in: float, thr: float, brk: float, slide: float, ground: int) -> void:
	var hb_edge := handbrake and not _hb_prev
	_hb_prev = handbrake
	var dbeta := wrapf(beta_full - _beta_prev, -PI, PI)
	_beta_prev = beta_full
	if disabled or in_water or spin_out_t > 0.0:
		drift_mode = false
		if spin_active:
			_end_spin(false, false)
	if spin_active:
		_spin_u += dbeta
		_spin_t += dt
		spin_progress = clampf(_spin_u * spin_side / TAU, 0.0, 1.0)
		var turned := _spin_u * spin_side
		var left := TAU - turned
		var into_s := str_in * spin_side
		if into_s < 0.35 and not handbrake and left >= deg_to_rad(18.0) and turned < deg_to_rad(250.0):
			# Let go: it stops rotating where it is (past ~250° it's nearly
			# round – it comes the rest of the way and lines up with travel).
			_end_spin(false, false)
			if turned < deg_to_rad(UTURN_A) and speed > 6.0:
				drift_mode = true
				drift_side = spin_side
				_drift_age = 0.0
				_drift_exit_t = 0.0
			elif turned >= deg_to_rad(UTURN_A):
				_uturn_t = 1.2
				drift_amt = 0.0   # (the drift controller would curve the path on)
				stunt.emit("uturn", true)
		elif left < deg_to_rad(18.0):
			# Clean: the wheel centred (or catching) as it comes round.
			var clean := str_in * spin_side < 0.45 and speed > _spin_v0 * 0.35
			_end_spin(true, clean)
			if not clean and str_in * spin_side > 0.45:
				drift_mode = true
				drift_side = spin_side
				_drift_age = 0.0
		elif ground < 2 and _spin_t > 0.2 or speed < 3.0 or _spin_t > 4.0:
			_end_spin(false, false)
	elif drift_mode:
		_drift_age += dt
		var into := str_in * drift_side
		# Pushed past the limit: full lock with DRIFT held (or full throttle)
		# at the drift's widest angle for a moment – it rotates on.
		var widest := deg_to_rad(float(spec.get("drift_max", 44.0))) * 0.8
		var pushing := into > 0.85 and (handbrake or thr > 0.9) and beta * drift_side > widest and speed > 9.0 and ground >= 3
		_push_t = _push_t + dt if pushing else 0.0
		if _push_t > OVER_HOLD:
			_push_t = 0.0
			_start_spin(beta)
			return
		# Flick across into the next bend: full opposite lock with a DRIFT
		# tap, or held opposite lock on the throttle.
		_counter_t = _counter_t + dt if into < -0.55 else 0.0
		if into < -0.55 and (hb_edge or (thr > 0.4 and _counter_t > 0.12)) and speed > 10.0:
			drift_side = -drift_side
			_drift_age = 0.0
			_counter_t = 0.0
			_drift_exit_t = 0.0
			return
		var leaving := (into < 0.12 and not handbrake and into > -0.55) or brk > 0.5 or speed < 6.0 or ground < 2
		_drift_exit_t = _drift_exit_t + dt if leaving else 0.0
		if _drift_exit_t > 0.08:
			drift_mode = false
	else:
		# (Drift mode and the 360 are the player's: AI drivers dab the
		# handbrake for tight turns and must never pirouette.)
		var moving := role == "player" and speed > 9.0 and forward_speed > 6.0 and ground >= 3 and not disabled and not in_water and spin_out_t <= 0.0
		var steering := absf(str_in) > 0.25
		var slid := absf(beta) > deg_to_rad(14.0) and thr > 0.5 and str_in * signf(beta) > 0.0
		if moving and steering and brk < 0.5 and (handbrake or slide > 0.3 or slid):
			drift_mode = true
			drift_side = signf(str_in)
			_drift_age = 0.0
			_drift_exit_t = 0.0
			_counter_t = 0.0
	var on := drift_mode or spin_active
	drift_amt = move_toward(drift_amt, 1.0 if on else 0.0, dt * (7.0 if on else 3.2))


func _start_spin(_beta: float) -> void:
	spin_active = true
	spin_side = drift_side
	_spin_u = _beta_prev
	_spin_t = 0.0
	_spin_v0 = speed
	spin_progress = 0.0
	drift_mode = false


func _end_spin(completed: bool, clean: bool) -> void:
	spin_active = false
	spin_progress = 0.0
	last_spin_clean = completed and clean
	if completed:
		stunt.emit("360", clean)


## The drift and 360 controllers: returns (wanted yaw rate, assist) and
## steers the car's path and speed with a correction on top of the tyres.
func _drift_control(beta: float, str_in: float, thr: float, mu: float, fs: float, vel: Vector3, right: Vector3) -> Vector2:
	var vflat := Vector3(vel.x, 0.0, vel.z)
	var v := vflat.length()
	if v < 1.0:
		return Vector2(0.0, 0.9)
	var vdir := vflat / v
	var side := spin_side if spin_active else drift_side
	# Toward the inside of the slide (drift_side +1 = right-hander).
	var inward := Vector3(-vdir.z, 0.0, vdir.x) * side
	var want := 0.0
	var assist := 0.0
	var a_lat := 0.0
	var a_t := 0.0
	var blend := 0.8
	if spin_active:
		# One full turn relative to the direction of travel, quick in the
		# middle and easing into the exit; the car keeps sliding the way it
		# was going, curving gently and scrubbing a little speed.
		var left := maxf(TAU - _spin_u * side, 0.0)
		# How hard you push sets the rate: just past the lock point a slow
		# swing, full lock + DRIFT a quick one. Eases into the exit.
		var push := clampf((str_in * side - 0.35) / 0.65, 0.0, 1.0)
		var top_rate := SPIN_RATE_MAX * lerpf(0.4, 1.0, push) * (1.0 if handbrake else 0.85)
		var rate := clampf(sqrt(2.0 * SPIN_DECEL * left), 2.0, maxf(top_rate, 2.0))
		a_lat = mu * GRAVITY * 0.22
		var path_rate := -side * a_lat / maxf(v, 6.0)
		# (No forward-sign flip: half-way round the car is travelling backwards.)
		want = path_rate - side * rate
		assist = 1.0
		a_t = -3.2 + 1.4 * thr
		blend = 0.95
	else:
		var max_a := deg_to_rad(float(spec.get("drift_max", 44.0)))
		var into := clampf(str_in * side, -1.0, 1.0)
		# Angle: steering into the slide and throttle open it up; the DRIFT
		# button held kicks the tail further out.
		var amt := clampf(0.3 + 0.55 * maxf(into, 0.0) + 0.25 * (thr - 0.5) + (0.25 if handbrake else 0.0), 0.15, 1.15)
		var b_t := side * max_a * amt
		# Line: how tightly it curves (steering), about a grip turn's worth.
		a_lat = mu * GRAVITY * clampf(0.5 + 0.55 * into, 0.15, 1.05) * float(spec.get("drift_turn", 1.0))
		var path_rate := -side * a_lat / maxf(v, 6.0)
		want = (path_rate - clampf((b_t - beta) * 4.0, -3.0, 3.0)) * fs
		assist = maxf(float(spec.get("drift_assist", 0.55)), 0.7)
		# Speed: throttle holds it, angle and the handbrake scrub it.
		a_t = thr * float(spec.get("drift_drive", 3.4)) - absf(beta) * 2.6 - (1.0 - thr) * 1.5 - (2.6 if handbrake else 0.0)
		blend = 0.8
	var top: float = spec["top_speed"]
	if v > top * 0.9:
		a_t = minf(a_t, 0.0)
	var desired := (vdir * a_t + inward * a_lat) * mass
	var actual := Vector3(_tyre_f.x, 0.0, _tyre_f.z)
	var corr := (desired - actual) * blend * (1.0 if spin_active else drift_amt)
	apply_central_force(corr.limit_length(mass * GRAVITY * 1.5))
	return Vector2(want, assist)


func _spin_wheel(i: int, target: float, rate: float, dt: float) -> void:
	var previous := _wheel_omega[i]
	_wheel_omega[i] = lerpf(previous, target, 1.0 - exp(-rate * dt))
	wheel_spin[i] = wrapf(wheel_spin[i] + (_wheel_omega[i] + previous) * 0.5 * dt, -PI, PI)


func _update_gears(sp_t: float, thr: float, dt: float) -> void:
	var gears: int = spec.get("gears", 6)
	var g := clampi(int(sp_t * gears * 0.999) + 1, 1, gears)
	if kickdown and thr > 0.9 and g > 1:
		g -= 1  # (revs and engine note follow the dropped gear)
	_gear_timer -= dt
	if g != gear and _gear_timer <= 0.0:
		gear = g
		_gear_timer = 0.35
	var lo := float(gear - 1) / gears
	var hi := float(gear) / gears
	var in_gear := clampf((sp_t - lo) / maxf(hi - lo, 0.01), 0.0, 1.0)
	var target := lerpf(0.28, 1.0, in_gear)
	if wheels_on_ground == 0 or (wheel_slip[2] > 0.6 and thr > 0.5):
		target = lerpf(target, 1.0, 0.5 * thr)  # spinning / air revs
	if disabled:
		target = 0.12
	rpm = lerpf(rpm, target, clampf(dt * 10.0, 0.0, 1.0))


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	Prof.begin("integrate")
	_integrate(state)
	Prof.end("integrate")


func _integrate(state: PhysicsDirectBodyState3D) -> void:
	var up := state.transform.basis.y
	var base := state.transform.origin
	for i in state.get_contact_count():
		var imp: Vector3 = state.get_contact_impulse(i)
		var j := imp.length()
		var n := state.get_contact_local_normal(i)
		var at := state.get_contact_local_position(i)
		var other := state.get_contact_collider_object(i)
		# Low on the hull against static world geometry: maybe a kerb or ledge to climb.
		# Never classify vehicle/kinematic-traffic/rigid-body impacts as climbable steps.
		if j > mass * 0.05 and not (other is Car) and not (other is AnimatableBody3D) and not (other is RigidBody3D) \
				and (at - base).dot(up) < STEP_MAX + 0.15 and n.dot(Vector3.UP) < 0.75:
			_steps.append([at, n, j / mass])
			continue
		if j < mass * 1.2:
			if j > mass * 0.15:
				scraping = minf(1.0, scraping + 0.25)
				if _scrapes.size() < 2 and n.dot(state.transform.basis.y) < 0.6:
					_scrapes.append([at, other])
			continue
		# Ground contacts under the wheels aren't impacts.
		if n.dot(state.transform.basis.y) > 0.75:
			continue
		# Nor is the nose scuffing a kerb bevel or a ramp's foot while the
		# car pitches over it (a contact facing mostly up): a bump, not a
		# wall. A hard nose-first landing (> 8 m/s) still counts.
		if n.dot(Vector3.UP) > 0.7 and j / mass < 8.0:
			continue
		# Knocked-flying street furniture and trees (Destructibles' light
		# rigid bodies) cost speed, never bodywork: NEVER STOP's rule that
		# smashing through the street is free. (WorldState's contact filter
		# stopped them counting as steps, which turned them into crashes.)
		if other is RigidBody3D and not (other is Car) and (other as RigidBody3D).mass < 400.0:
			continue
		_impacts.append([j / mass, at, n, other])


## Kerbs and low ledges: if what we touched is short enough, hop the car up
## onto it and give back the speed the contact took; otherwise it's a wall
## and goes through the normal impact path.
func _handle_steps() -> void:
	if _steps.is_empty():
		return
	var steps := _steps
	_steps = []
	if disabled or wheels_on_ground < 2:
		for s in steps:
			if s[2] > 1.2:
				_impacts.append([s[2], s[0], s[1], null])
		return
	var space := get_world_3d().direct_space_state
	var ground_y := global_position.y
	var best_top := -1.0
	for s in steps:
		var at: Vector3 = s[0]
		var n: Vector3 = s[1]
		var nh := Vector3(n.x, 0.0, n.z)
		if nh.length_squared() < 0.01:
			continue
		nh = nh.normalized()
		# A little way into the obstacle (the normal points out of it, at us).
		var probe := at - nh * 0.25
		var q := PhysicsRayQueryParameters3D.create(
			Vector3(probe.x, ground_y + STEP_MAX + 0.4, probe.z), Vector3(probe.x, ground_y - 0.3, probe.z), RAY_MASK | (1 << 7))
		q.exclude = [get_rid()]
		q.hit_from_inside = true  # starting inside a building = a wall, not a step
		var hit := space.intersect_ray(q)
		var top := INF
		if hit and (hit["normal"] as Vector3).y > 0.6:
			top = (hit["position"] as Vector3).y - ground_y
		if top <= STEP_MAX:
			best_top = maxf(best_top, top)
		elif s[2] > 1.2:
			_impacts.append([s[2], s[0], s[1], null])  # a wall after all
	if best_top < 0.0:
		return
	# Climb: enough upward speed to clear the ledge, and keep (most of) the
	# speed we had before touching it.
	var v := linear_velocity
	var pv := _prev_vel
	var h := Vector3(v.x, 0.0, v.z)
	var ph := Vector3(pv.x, 0.0, pv.z)
	if ph.length() > h.length():
		h = h.lerp(ph * 0.96, 0.85)
	var vy := maxf(v.y, sqrt(2.0 * GRAVITY * (best_top + 0.1)) * clampf(ph.length() / 4.0, 0.4, 1.0))
	linear_velocity = Vector3(h.x, vy, h.z)
	climbed_kerb = 0.25


func _handle_impacts() -> void:
	if _impacts.is_empty():
		return
	var best: Array = _impacts[0]
	for im in _impacts:
		if im[0] > best[0]:
			best = im
	_impacts.clear()
	var dv: float = best[0]
	var at: Vector3 = best[1]
	var n: Vector3 = best[2]
	# (The other body may have been freed since the contact – debris,
	# a pooled prop: treat it as plain world.)
	var other: Object = best[3] if is_instance_valid(best[3]) else null
	if dv < 2.0:
		return
	if _time - last_impact_time < 0.12 and dv < 8.0:
		return
	last_impact_time = _time
	last_impact_strength = dv
	var local := global_transform.affine_inverse() * at
	var side := "front"
	var size: Vector3 = spec["size"]
	if absf(local.x) / size.x > absf(local.z) / size.z:
		side = "right" if local.x > 0.0 else "left"
	else:
		side = "front" if local.z < 0.0 else "rear"
	var dur: float = spec.get("durability", 1.0)
	var amount := clampf((dv - 2.0) / 40.0, 0.0, 0.6) / dur
	# Heavy rammers (trucks, the armoured 4x4, a Workshop ram bar) hurt what they hit.
	if other is Car:
		var oc := other as Car
		amount *= float(oc.spec.get("ram", 1.0))
		last_hit_by = oc
		# Spiked wheels: a side swipe shreds the other car's tyres.
		if int(oc.spec.get("mod_spikes", 0)) > 0 and role != "player":
			amount *= 1.3
			if dv > 4.0:
				puncture = 1.0
	# (AI cars take more than the player, but not so much they catch fire
	# from a couple of bumps: owner 2026-12-08, was civilian 1.6 / police 2.2.)
	if role == "civilian":
		amount *= 1.15
	elif role == "police":
		amount *= 1.35
	# Workshop: a ram bar shields the nose, plating the whole car.
	if side == "front":
		amount *= float(spec.get("front_armour", 1.0))
	amount *= float(spec.get("plating_k", 1.0))
	# Panels: an armour plate takes the hit first; a side whose panel has
	# already come off is open and takes more.
	var plate: String = SIDE_PLATE[side]
	var wear := amount * (1.7 if dv > 9.0 else 1.1)
	if parts.get(plate, 0.0) > 0.0:
		_wear_part(plate, wear * 0.9, at, n)
		amount *= 0.6
	else:
		var list: Array = SIDE_PARTS[side]
		var gone := 0
		for pi in list.size():
			var pn: String = list[pi]
			if parts.get(pn, 0.0) <= 0.0:
				gone += 1
				continue
			# The bumper goes first; the bonnet / boot behind it wears slower.
			_wear_part(pn, wear * (1.0 if pi == 0 else 0.55), at, n)
		if gone > 0:
			amount *= 1.0 + 0.25 * gone
	# Repeated hits on the same side within a few seconds bite harder.
	var repeats := 0
	var keep: Array = []
	for h: Array in _hits_near:
		if _time - float(h[0]) < 6.0:
			keep.append(h)
			if h[1] == side:
				repeats += 1
	_hits_near = keep
	_hits_near.append([_time, side])
	amount *= 1.0 + 0.18 * mini(repeats, 3)
	Prof.begin("car_localised")
	_localised(side, local, dv, n, other, amount)
	Prof.end("car_localised")
	dmg[side] = minf(1.0, dmg[side] + amount)
	health = maxf(0.2 if immortal else 0.0, health - amount * 0.6)
	if dv > 9.0 and (side == "left" or side == "right"):
		grip_loss = clampf(dv / 30.0, 0.2, 0.8)
	# Arcade: the player's car shrugs off most of the spin from a ram (police
	# PIT you, they don't pirouette you into a wall).
	if role == "player" and roll_t <= 0.0 and righting_t <= 0.0 and (side == "left" or side == "right"):
		# Hit hard on a side (a T-bone, a heavy unit, a fast slide into
		# something): over she goes, away from the blow.
		# (dv is our own velocity change on the contact frame – a fraction of
		# the blow. Use the closing speed across our side before contact.)
		var heavy_k := 1.0
		var closing := dv
		if other is Car:
			var oc0 := other as Car
			heavy_k = clampf(oc0.mass / mass, 0.7, 1.6)
			var rgt := global_basis.x
			closing = maxf(dv, absf((oc0._prev_vel - _prev_vel).dot(rgt)))
		if closing * heavy_k > ROLL_DV * 1.4:
			_start_roll(1.0 if side == "left" else -1.0, closing * heavy_k / 1.4)
	if role == "player" and other is Car:
		var av := angular_velocity
		var oc2 := other as Car
		# ...except a hard hit from a police car on a side or the rear
		# quarter (an interceptor T-bone or a fast PIT): that spins you out.
		var quarter := side == "left" or side == "right" or (side == "rear" and absf(local.x) > size.x * 0.2)
		if oc2.role == "police" and dv > SPIN_OUT_DV and quarter and not spin_active:
			spin_out_t = clampf(0.7 + (dv - SPIN_OUT_DV) / 12.0, 0.7, 1.5)
			# Spin the way the hit turns the body: a blow ahead of the centre
			# swings the nose away from it, one behind swings the tail.
			var push := 0.0
			if absf(av.y) > 0.3:
				push = signf(av.y)
			elif side == "right":
				push = -signf(local.z)
			elif side == "left":
				push = signf(local.z)
			else:
				push = signf(local.x)
			angular_velocity = Vector3(av.x, av.y * 0.6 + push * clampf(dv / 7.0, 1.6, 4.2), av.z)
			drift_mode = false
		elif oc2.role == "police":
			# A lighter police hit still knocks the car's line (it used to be
			# damped as hard as a civilian bump).
			angular_velocity = Vector3(av.x, av.y * 0.85, av.z)
		else:
			angular_velocity = Vector3(av.x, av.y * 0.5, av.z)
		if spin_active and dv > 8.0:
			_end_spin(false, false)
	Prof.begin("car_impact_signal")
	impact.emit(dv, at, n, other)
	Prof.end("car_impact_signal")
	if health <= 0.0 and not disabled and not immortal:
		disabled = true
		Prof.begin("car_wrecked_signal")
		wrecked.emit()
		Prof.end("car_wrecked_signal")


## Tip the car over: `dir` +1 rolls it to the right (hit on its left).
func _start_roll(dir: float, dv: float) -> void:
	var fwd := -global_basis.z
	var k := clampf((dv - ROLL_DV) / 12.0, 0.0, 1.0)
	roll_t = lerpf(1.6, 2.6, k)
	rolls += 1
	spin_out_t = maxf(spin_out_t, 0.6)
	drift_mode = false
	# Roll about the forward axis (ω along -Z with +dir carries the roof to
	# the right), with a hop so the low side clears the road instead of
	# digging in.
	var av := angular_velocity
	angular_velocity = av + fwd * dir * lerpf(5.0, 8.5, k)
	linear_velocity += Vector3.UP * lerpf(3.0, 5.0, k)
	damaged.emit("rollover", k, global_position)


## Back on its wheels where it lies: once a rolled car has (nearly) stopped
## on its side or roof, lift it a little and turn it upright over ~0.6 s.
func _righting(dt: float, up: Vector3) -> void:
	if righting_t > 0.0:
		righting_t -= dt
		var axis := up.cross(Vector3.UP)
		apply_central_force(Vector3.UP * mass * GRAVITY * (1.25 if up.y < 0.6 else 0.9))
		apply_torque(axis * inertia.x * 40.0 - angular_velocity * inertia.x * 6.0)
		if up.y > 0.93 or righting_t <= 0.0:
			righting_t = 0.0
			if up.y < 0.6:
				# Didn't make it (wedged): stand it up directly.
				var f := -global_basis.z
				f.y = 0.0
				if f.length_squared() < 0.01:
					f = Vector3.FORWARD
				global_transform = Transform3D(Basis.looking_at(f.normalized(), Vector3.UP), global_position + Vector3.UP * 0.8)
				angular_velocity = Vector3.ZERO
			upside_time = 0.0
		return
	if up.y < 0.45 and linear_velocity.length() < 4.0 and angular_velocity.length() < 1.5 and roll_t < 1.0:
		_settle_t += dt
		if _settle_t > 0.5:
			_settle_t = 0.0
			righting_t = 0.9
	else:
		_settle_t = 0.0


var _settle_t := 0.0


## Where on the car the hit landed decides what breaks: lamps at the
## corners, the glass on that side, the wheel and strut nearest a low hit,
## the radiator and engine behind the nose, the roof in a rollover. Kind:
## parking (< 4 m/s: a scuff and maybe a lamp), crash, heavy (> 14 m/s),
## rollover (the roof or upper body hit while upside down / on its side).
func _localised(side: String, local: Vector3, dv: float, n: Vector3, other: Object, amount: float) -> void:
	var size: Vector3 = spec["size"]
	var nx := local.x / maxf(size.x * 0.5, 0.1)          # -1 left .. +1 right
	var nz := local.z / maxf(size.z * 0.5, 0.1)          # -1 front .. +1 rear
	var ny := (local.y + size.y * 0.15) / maxf(size.y, 0.1)  # ~0 sills .. 1 roof
	var at := global_transform * local
	var upright := global_basis.y.y
	if upright < 0.35 and ny > 0.55:
		impact_kind = "rollover"
	elif dv < 4.0:
		impact_kind = "parking"
	elif dv > 14.0:
		impact_kind = "heavy"
	else:
		impact_kind = "crash"
	# Paint: every hit scuffs; another car leaves its colour behind.
	scuff[side] = minf(1.0, float(scuff[side]) + clampf(dv / 30.0, 0.05, 0.35))
	if other is Car and (other as Car).visual and (other as Car).visual.has_method("paint_colour"):
		transfer[side] = (other as Car).visual.paint_colour()
	if impact_kind == "rollover":
		roof = minf(1.0, roof + clampf(dv / 16.0, 0.15, 0.6))
		for g in glass:
			_crack(g, clampf(dv / 10.0, 0.3, 1.0), at)
		damaged.emit("roof", roof, at)
		return
	# Lamps: a corner hit breaks the lamp on that corner (parking knocks too).
	var corner_x := "l" if nx < 0.0 else "r"
	if absf(nz) > 0.7 and dv > (2.6 if absf(nx) > 0.35 else 5.0):
		var lamp := ("head_" if nz < 0.0 else "tail_") + corner_x
		if lamps_ok.get(lamp, false):
			lamps_ok[lamp] = false
			damaged.emit("lamp", lamp, at)
		if dv > 10.0 and absf(nx) < 0.5:   # (square on: both go)
			var other_lamp := ("head_" if nz < 0.0 else "tail_") + ("r" if corner_x == "l" else "l")
			if lamps_ok.get(other_lamp, false):
				lamps_ok[other_lamp] = false
				damaged.emit("lamp", other_lamp, at)
	# Glass: progressive cracks, shattered past 1. Windscreen from frontal
	# hits (the body flexes), side windows from side impacts at window height.
	if dv > 6.5:
		var g := side
		var k := clampf((dv - 6.5) / 16.0, 0.08, 0.7)
		if side == "left" or side == "right":
			k *= 1.4 if ny > 0.45 else 0.6
		_crack(g, k, at)
		if side == "front" and dv > 16.0:
			_crack("left", k * 0.4, at)
			_crack("right", k * 0.4, at)
	# Wheels and struts: a low hit near a wheel (kerbing a corner, a side
	# swipe into the arch) bends the strut and can burst the tyre.
	if ny < 0.5 and dv > 5.0 and (absf(nz) > 0.45 or side == "left" or side == "right"):
		var wi := (0 if nx < 0.0 else 1) + (0 if nz < 0.0 else 2)
		if side == "front":
			wi = 0 if nx < 0.0 else 1
		elif side == "rear":
			wi = 2 if nx < 0.0 else 3
		var sk := clampf((dv - 5.0) / 22.0, 0.05, 0.5) / maxf(float(spec.get("durability", 1.0)), 0.3)
		susp[wi] = minf(1.0, susp[wi] + sk)
		damaged.emit("susp", wi, at)
		if dv > (18.0 if immortal else 11.0) and randf() < clampf((dv - 11.0) / 14.0, 0.15, 0.8) * (0.4 if immortal else 1.0):
			tyre[wi] = 1.0
			damaged.emit("tyre", wi, at)
	# Nose: radiator and engine behind the front bumper.
	if side == "front" and dv > 7.0:
		engine = maxf(0.4 if immortal else 0.0, engine - amount * (0.7 if dv > 14.0 else 0.4) * (0.35 if immortal else 1.0))
		if dmg["front"] + amount > 0.4:
			coolant = minf(coolant, 0.98)   # (a holed radiator starts to leak)


func _crack(g: String, k: float, at: Vector3) -> void:
	var before := float(glass.get(g, 0.0))
	if before >= 1.0:
		return
	glass[g] = minf(1.0, before + k)
	damaged.emit("glass", [g, float(glass[g])], at)


## Sliding contact (along a wall, down another car's flank): scratches and
## paint transfer on that side, no dents.
func _handle_scrapes(dt: float) -> void:
	_scrape_t -= dt
	if _scrapes.is_empty():
		return
	var e: Array = _scrapes[0]
	_scrapes.clear()
	if _scrape_t > 0.0 or speed < 2.5:
		return
	_scrape_t = 0.25
	var local := global_transform.affine_inverse() * (e[0] as Vector3)
	var size: Vector3 = spec["size"]
	var side := "front"
	if absf(local.x) / size.x > absf(local.z) / size.z:
		side = "right" if local.x > 0.0 else "left"
	else:
		side = "front" if local.z < 0.0 else "rear"
	impact_kind = "scrape"
	scuff[side] = minf(1.0, float(scuff[side]) + 0.035 * clampf(speed / 8.0, 0.5, 2.5))
	var other: Object = e[1] if is_instance_valid(e[1]) else null
	if other is Car and (other as Car).visual and (other as Car).visual.has_method("paint_colour"):
		transfer[side] = (other as Car).visual.paint_colour()
	damaged.emit("scrape", side, e[0])


## Cooling: a leaking radiator empties while the engine runs; without
## coolant the temperature climbs with load until it boils (limp power,
## steam) and has to cool off. A seized engine (CPU cars, engine 0) breaks
## down for good; the player's never quite does – it limps.
func _cooling(dt: float) -> void:
	if coolant < 1.0 and coolant > 0.0:
		var leak := (0.004 + 0.012 * clampf(dmg["front"], 0.0, 1.0)) * (0.3 if immortal else 1.0)
		coolant = maxf(0.0, coolant - leak * dt * (0.4 + absf(throttle)))
	var heat := (0.0 if coolant > 0.35 else (0.35 - coolant) * 0.35) * (0.3 + absf(throttle)) * (0.4 + clampf(speed / 20.0, 0.0, 1.0))
	heat += (1.0 - engine) * 0.02 * absf(throttle)
	var cool := 0.03 * (1.0 - absf(throttle) * 0.7) + (0.05 if coolant > 0.35 else 0.0)
	temp = clampf(temp + (heat - cool * temp) * dt, 0.0, 1.0)
	if not overheated and temp > 0.97:
		overheated = true
		damaged.emit("overheat", temp, global_position)
	elif overheated and temp < 0.55:
		overheated = false
	if engine <= 0.0 and not immortal and not disabled:
		disabled = true
		damaged.emit("breakdown", 0, global_position)
		wrecked.emit()


func _check_water(dt: float) -> void:
	var p := global_position
	var wet := p.y < WATER_Y + 0.5 and water_check.is_valid() and bool(water_check.call(p))
	if wet and not in_water:
		splashed.emit(p, linear_velocity.length())
	in_water = wet
	water_t = water_t + dt if wet else 0.0


## A hit from something that isn't a physics contact (a lamp post the car
## knocked flat, a storefront it smashed): handled next step exactly like a
## collision – localised damage, dents, effects, sounds. normal points from
## the obstacle back at the car.
func external_impact(at: Vector3, normal: Vector3, dv: float, other: Object = null) -> void:
	_impacts.append([dv, at, normal, other])


## Velocity on the step before this one (= just before an impact, when read
## from an `impact` handler).
func vel_before() -> Vector3:
	return _prev_vel


func _wear_part(pn: String, k: float, at: Vector3, n: Vector3) -> void:
	var before: float = parts.get(pn, 0.0)
	if before <= 0.0:
		return
	parts[pn] = maxf(0.0, before - k)
	if parts[pn] <= 0.0:
		part_lost.emit(pn, at, n)


## Teleport (recovery / pooling): zero momentum, clear wheel history.
func place(xf: Transform3D, vel := Vector3.ZERO) -> void:
	if park_lock:
		freeze = false
		_still = 0.0
	global_transform = xf
	linear_velocity = vel
	angular_velocity = Vector3.ZERO
	PhysicsServer3D.body_set_state(get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
	PhysicsServer3D.body_set_state(get_rid(), PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, vel)
	PhysicsServer3D.body_set_state(get_rid(), PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, Vector3.ZERO)
	reverse_gear = false
	brake_lamps = false
	wheels_on_ground = 0
	var rolling_speed := vel.dot(-xf.basis.z) / float(spec["wheel_r"])
	for i in 4:
		_comp[i] = 0.0
		_hit[i] = false
		_wheel_omega[i] = rolling_speed
	body_pitch = 0.0
	body_roll = 0.0
	_prev_fwd_speed = vel.dot(-xf.basis.z)
	airtime = 0.0
	_was_air = false
	stuck_time = 0.0
	upside_time = 0.0
	_impacts.clear()
	_steps.clear()
	in_water = false
	water_t = 0.0
