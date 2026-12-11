class_name AIDriver
extends RefCounted
## Drives a Car the way a person would: through the same throttle / brake /
## steering inputs the player uses (so AI cars skid, overshoot and crash for
## real). Used by every police unit and the capture autopilot.
##
##  * Pure-pursuit steering on a route polyline (look-ahead grows with speed),
##    or straight at a moving point (direct pursuit).
##  * Corner speed from the tightest curvature ahead within braking distance:
##    v = sqrt(a_lat · R), a_lat = grip · g · `skill`. Skill above ~0.95
##    overcooks corners; below 0.7 it's cautious.
##  * Whisker rays (vehicles + walls) steer round obstacles and brake for
##    stopped traffic; `ram` disables the vehicle whiskers toward the target.
##  * Stuck recovery: reverse out with opposite lock, then go again.

const WALL_MASK := 1
const CAR_MASK := 1 << 2

var car: Car
var path := PackedVector3Array()
var path_i := 0
var skill := 0.85
var speed_cap := 999.0
var lateral_offset := 0.0       # m: drive beside the route line (+ = right), e.g. flanking
var direct_target := Vector3.INF # when set: steer at this point instead of the path
var direct_vel := Vector3.ZERO   # target's velocity (lead the aim)
## Velocity-matching guidance for a moving target (rams, PITs, box-in): steer
## along the target's velocity plus a closing speed toward the aim point,
## instead of straight at the point. Aiming at the point made a car beside
## the player turn hard into empty road and (through the arc speed limit)
## brake to 7 m/s right before contact – it dropped back every time.
var chase := false
## Target's yaw rate (rad/s, +Y): predict along the arc it's turning on, not
## a straight line (a straight-line lead aimed at empty road on every corner
## or swerve).
var direct_omega := 0.0
var closing := 8.0               # m/s toward the aim point on top of the target's speed
var ram := false
var brake_hold := false          # roadblock / parked
## Dab the handbrake for tight turns. Off for the autopilot driving the
## player's car: there a handbrake tap starts a held drift (Car.drift_mode),
## which this driver doesn't steer.
var use_handbrake := true
var avoid := true
var avoid_bias := 0.0
## The player's autopilot (tests, benches): keep the throttle down through
## other cars like a player would – steer round them, but only brake for one
## a few metres ahead (braking for every police car let it be boxed in).
var push_cars := false
var _reverse_t := 0.0
var _reverse_steer := 0.0
var _ray := PhysicsRayQueryParameters3D.new()
var _wh_t := 0.0
var _whisk := Vector3.ZERO       # [steer bias, brake, unused]
var _safe_v := INF               # speed we can still stop / follow from (whiskers)
var target_speed := 0.0
## Longest lead (s) when aiming at a moving target.
var lead_max := 1.6
## Seconds spent nosed up against something with nowhere to go (whiskers
## blocked dead ahead, barely moving): backs out after a moment.
var blocked_t := 0.0


func _init(p_car: Car) -> void:
	car = p_car
	_ray.collision_mask = WALL_MASK | CAR_MASK
	_ray.exclude = [car.get_rid()]


func set_path(p: PackedVector3Array) -> void:
	path = p
	path_i = 0
	_advance_index()


func _advance_index() -> void:
	if path.size() < 2:
		return
	var cp := car.global_position
	var best := path_i
	var bd := INF
	var hi := mini(path.size(), path_i + 25)
	for i in range(maxi(0, path_i - 2), hi):
		var d := path[i].distance_squared_to(cp)
		if d < bd:
			bd = d
			best = i
	path_i = best


## Distance from the car to the route line (m), for "lost the route" checks.
func off_route() -> float:
	if path.size() < 2:
		return INF
	return path[path_i].distance_to(car.global_position)


func remaining() -> int:
	return path.size() - path_i


func update(dt: float, space: PhysicsDirectSpaceState3D) -> void:
	Prof.begin("driver")
	if car.disabled:
		car.throttle = 0.0
		car.brake = 1.0
		car.steer = 0.0
		Prof.end("driver")
		return
	if brake_hold:
		car.throttle = 0.0
		car.brake = 1.0
		car.handbrake = car.speed < 2.0
		car.steer = 0.0
		Prof.end("driver")
		return
	# Stuck: back out.
	if _reverse_t > 0.0:
		_reverse_t -= dt
		car.throttle = 0.0
		car.brake = 1.0
		car.handbrake = false
		car.steer = _reverse_steer
		Prof.end("driver")
		return
	if car.stuck_time > 1.1:
		_reverse_t = 1.2
		_reverse_steer = -signf(car.steer + 0.01)
		car.stuck_time = 0.0
		Prof.end("driver")
		return
	var xf := car.global_transform
	var pos := xf.origin
	var fwd := -xf.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var right := Vector3(-fwd.z, 0.0, fwd.x)
	var spd := car.speed
	var grip: float = car.spec["grip"]
	var a_lat := grip * Car.GRAVITY * skill
	var aim: Vector3
	var v_target := speed_cap
	if direct_target != Vector3.INF:
		# Aim where the target will be when we get there: solve
		# |r + v·t| = s·t for our likely speed s (not a fixed lead, which
		# aimed behind a fast car and straight past a slow one).
		var r := direct_target - pos
		r.y = 0.0
		var vt := Vector3(direct_vel.x, 0.0, direct_vel.z)
		var s := clampf(maxf(spd + 3.0, 10.0), 10.0, minf(speed_cap, 70.0))
		var t := clampf(_intercept_time(r, vt, s), 0.0, lead_max)
		aim = direct_target + direct_vel * t
		if absf(direct_omega) > 0.05 and vt.length() > 3.0:
			# Refine on the arc: where it is after t turning at ω, and the
			# time to get there (a few fixed-point steps).
			for it in 3:
				aim = direct_target + predict_arc(vt, direct_omega, t)
				var d2 := aim - pos
				d2.y = 0.0
				t = clampf(d2.length() / s, 0.0, lead_max)
			aim = direct_target + predict_arc(vt, direct_omega, t)
		if chase and vt.length() > 4.0:
			# Desired velocity = target's velocity + closing speed toward the
			# aim; steer along it a short way ahead (heading-matched, so a car
			# alongside slides in instead of turning across).
			var to_aim := aim - pos
			to_aim.y = 0.0
			var dl := to_aim.length()
			var cv := minf(closing, dl * 1.6 + 1.0)
			var want := vt + (to_aim / maxf(dl, 0.01)) * cv
			if want.length() > 0.5:
				aim = pos + want.normalized() * maxf(6.0, spd * 0.5)
				v_target = minf(v_target, want.length() + 2.0 + maxf(0.0, dl - 4.0) * 0.3)
		# Corner speed for a direct chase too: the arc that reaches the aim
		# point from our heading (R = d / (2 sin θ)). Cars used to arrive
		# flat out at a 90° turn and pile into the wall.
		var to2 := aim - pos
		to2.y = 0.0
		var dd := to2.length()
		if dd > 1.0:
			var th := absf(fwd.signed_angle_to(to2 / dd, Vector3.UP))
			if th > 0.15 and th < 2.6:
				var rr := dd / (2.0 * sin(minf(th, PI * 0.5)))
				v_target = minf(v_target, maxf(sqrt(a_lat * maxf(rr, 2.0)), 7.0))
			elif th >= 2.6:
				# Overshot (the target turned off behind us): scrub the speed
				# and turn round, rather than a flat-out arc into the scenery.
				v_target = minf(v_target, 6.0)
	else:
		_advance_index()
		if path.size() < 2:
			car.throttle = 0.0
			car.brake = 0.6
			car.steer = 0.0
			Prof.end("driver")
			return
		var look := 5.0 + spd * 0.45
		var k := path_i
		var acc := 0.0
		while k < path.size() - 1 and acc < look:
			acc += path[k].distance_to(path[k + 1])
			k += 1
		aim = path[k]
		if lateral_offset != 0.0 and k > 0:
			var d := path[k] - path[k - 1]
			d.y = 0.0
			if d.length() > 0.01:
				d = d.normalized()
				aim += Vector3(-d.z, 0.0, d.x) * lateral_offset
		# Corner speed: tightest bend within braking distance.
		var horizon := 15.0 + spd * spd / (2.0 * 9.0) + 10.0
		acc = 0.0
		var j := path_i
		while j < path.size() - 3 and acc < horizon:
			var a := path[j]
			var b := path[j + 1]
			var c := path[j + 2]
			var ab := Vector2(b.x - a.x, b.z - a.z)
			var bc := Vector2(c.x - b.x, c.z - b.z)
			var la := ab.length()
			var lb := bc.length()
			acc += la
			if la > 0.3 and lb > 0.3:
				var turn := absf(ab.angle_to(bc))
				if turn > 0.01:
					var r := (la + lb) * 0.5 / turn
					var vc := sqrt(a_lat * r)
					# Allow for the distance left to brake before it.
					var vb := sqrt(vc * vc + 2.0 * 8.0 * maxf(acc - 4.0, 0.0))
					v_target = minf(v_target, vb)
			j += 1
		if path_i >= path.size() - 2:
			v_target = minf(v_target, 6.0)
	var to := aim - pos
	to.y = 0.0
	var ang := fwd.signed_angle_to(to.normalized(), Vector3.UP) if to.length() > 0.1 else 0.0
	# Godot: positive angle about +Y = turning left; steer + = right.
	var steer := clampf(-ang / maxf(car.max_steer_angle(), 0.05) * 0.9, -1.0, 1.0)
	# Whiskers a few times a second.
	_wh_t -= dt
	if avoid and _wh_t <= 0.0:
		_wh_t = 0.1
		_whiskers(space, pos, fwd, right, spd)
	steer = clampf(steer + _whisk.x, -1.0, 1.0)
	v_target = minf(v_target, maxf(0.0, spd - _whisk.y * 20.0) if _whisk.y > 0.0 else v_target)
	if avoid and _safe_v < INF:
		v_target = minf(v_target, maxf(_safe_v, 2.0))
	target_speed = v_target
	var dv := v_target - car.forward_speed
	car.steer = steer
	car.handbrake = false
	# Nosed into a wall / wreck: the whiskers hold the target speed at 0,
	# which used to leave a gentle 0.4 throttle creeping into it forever
	# (under the car's own stuck threshold). Back out and swing round.
	if _whisk.y > 0.5 and spd < 2.0:
		blocked_t += dt
		if blocked_t > 0.9:
			blocked_t = 0.0
			_reverse_t = 1.4
			_reverse_steer = -signf(steer + 0.01)
			Prof.end("driver")
			return
	else:
		blocked_t = maxf(0.0, blocked_t - dt)
	if v_target < 0.5 and car.forward_speed < 1.0:
		car.throttle = 0.0
		car.brake = 0.3
	elif dv > -1.0:
		car.throttle = clampf(dv / 4.0 + 0.4, 0.0, 1.0)
		car.brake = 0.0
	else:
		car.throttle = 0.0
		car.brake = clampf(-dv / 6.0, 0.2, 1.0)
	# A sharp turn at low speed: a dab of handbrake gets the nose round.
	if use_handbrake and absf(ang) > 1.2 and spd > 7.0 and spd < 22.0:
		car.handbrake = true
	# Facing away from a close target: reverse-and-turn is quicker.
	if absf(ang) > 2.3 and spd < 4.0 and to.length() < 25.0:
		_reverse_t = 0.8
		_reverse_steer = signf(ang)
	Prof.end("driver")


## Displacement after t seconds moving at v while turning at ω (+Y, rad/s).
static func predict_arc(v: Vector3, w: float, t: float) -> Vector3:
	w = clampf(w, -1.5, 1.5)
	var a := w * t
	if absf(a) < 0.01:
		return v * t
	# ∫ R(wτ) v dτ over [0, t], rotation about +Y.
	var sa := sin(a)
	var ca := cos(a)
	var k1 := sa / w
	var k2 := (1.0 - ca) / w
	return Vector3(v.x * k1 + v.z * k2, 0.0, v.z * k1 - v.x * k2)


## Smallest t > 0 with |r + v t| = s t (0 if it can't be caught: aim at it).
static func _intercept_time(r: Vector3, v: Vector3, s: float) -> float:
	var a := v.dot(v) - s * s
	var b := 2.0 * r.dot(v)
	var c := r.dot(r)
	if absf(a) < 0.001:
		return -c / b if b < -0.001 else 0.0
	var disc := b * b - 4.0 * a * c
	if disc < 0.0:
		return 0.0
	var sq := sqrt(disc)
	var t1 := (-b - sq) / (2.0 * a)
	var t2 := (-b + sq) / (2.0 * a)
	var t := INF
	for x in [t1, t2]:
		if x > 0.0 and x < t:
			t = x
	return t if t < INF else 0.0


func _whiskers(space: PhysicsDirectSpaceState3D, pos: Vector3, fwd: Vector3, right: Vector3, spd: float) -> void:
	# Five rays (ahead, ±20°, ±40°) a few times a second. Ahead: the speed we
	# can still stop from (or match a moving car's) before what's there –
	# police used to brake only when something was very close dead ahead and
	# hit walls, traffic and each other hard. Sides: steer to the more open side.
	_whisk = Vector3.ZERO
	_safe_v = INF
	var reach := 10.0 + spd * 1.1
	var base := pos + Vector3.UP * 0.7
	var dirs := [fwd, (fwd + right * 0.36).normalized(), (fwd - right * 0.36).normalized(),
		(fwd + right * 0.84).normalized(), (fwd - right * 0.84).normalized()]
	var lens := [reach, reach * 0.8, reach * 0.8, reach * 0.45, reach * 0.45]
	var hits := [0.0, 0.0, 0.0, 0.0, 0.0]
	var decel := 6.0 + 3.0 * skill
	var car_ahead := false
	for i in 5:
		_ray.from = base + fwd * 2.2
		_ray.to = _ray.from + (dirs[i] as Vector3) * float(lens[i])
		var hit := space.intersect_ray(_ray)
		if hit.is_empty():
			continue
		var col = hit.get("collider")
		if ram and col is Car and (col as Car).role == "player":
			continue
		# Closing in for a hit: shove through other cars instead of stopping
		# behind them (rammers used to sit dead behind a pack-mate or a
		# civilian a few metres from the player). Walls still stop it.
		if ram and chase and col is Car and direct_target != Vector3.INF and pos.distance_to(direct_target) < 30.0:
			continue
		var d := (_ray.from as Vector3).distance_to(hit["position"])
		hits[i] = 1.0 - d / float(lens[i])
		if push_cars and col is Car and d > 4.0:
			if i == 0:
				car_ahead = true
			continue
		if i < 3:
			# Something solid on our line: what speed still stops (or
			# follows) in time? A car moving our way only needs matching.
			var ov := 0.0
			if col is RigidBody3D:
				ov = maxf(0.0, (col as RigidBody3D).linear_velocity.dot(fwd))
			var room := maxf(d - (3.0 if i == 0 else 1.5), 0.0)
			var w := 1.0 if i == 0 else 0.55   # a diagonal hit is only partly in the way
			var v_ok := ov + sqrt(2.0 * decel * room) / w
			_safe_v = minf(_safe_v, v_ok)
	# Steer to the open side (near diagonals weigh most).
	_whisk.x = (hits[2] - hits[1]) * 0.9 + (hits[4] - hits[3]) * 0.35
	if hits[0] > 0.0 and absf(_whisk.x) < 0.2:
		_whisk.x = 0.5 * (1.0 if avoid_bias >= 0.0 else -1.0) * hits[0]
	_whisk.y = hits[0] if hits[0] > 0.55 and not car_ahead else 0.0
