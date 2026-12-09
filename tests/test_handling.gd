extends Node
## Handling feel (2026-12 pass): what the car looks like it is doing, not
## just where it ends up.
##   crawl turn   at parking / town speed the body follows the arc its front
##                wheels describe (yaw ≈ v·tan(δ)/L) and the rear axle doesn't
##                slide sideways (no pivot-on-the-spot look)
##   turn-in      a full-lock stab at crawl speed builds yaw smoothly (no snap)
##   drift        handbrake entry, angle set by steering, held on throttle,
##                clean exit, and linked left-right
##   360          the pushed spin (full lock + DRIFT held at the drift's limit while
##                sliding) carries the car through a full turn while moving
##                and exits clean; normal drifts never turn into one

var bench: DriveBench


func setup() -> void:
	bench = DriveBench.new()
	add_child(bench)
	await get_tree().physics_frame


func teardown() -> void:
	bench.queue_free()
	await get_tree().physics_frame


func _ctl(car: Car, thr: float, brk: float, steer: float, hb := false) -> void:
	car.throttle = thr
	car.brake = brk
	car.steer = steer
	car.handbrake = hb


func _car(id: String, kmh := 0.0) -> Car:
	var car := bench.spawn_car(id)
	await DriveBench.frames(get_tree(), 30)
	if kmh > 0.0:
		car.linear_velocity = -car.global_basis.z * kmh / 3.6
	await get_tree().physics_frame
	return car


func _done(car: Car) -> void:
	car.queue_free()
	await DriveBench.frames(get_tree(), 2)


func _hold(car: Car, kmh: float) -> void:
	car.throttle = clampf((kmh / 3.6 - car.forward_speed) * 0.5 + 0.35, 0.0, 1.0)


## Sideways speed of the rear axle's centre (m/s): 0 on a clean arc.
static func rear_slip(car: Car) -> float:
	var wb: float = car.spec["wheelbase"]
	var rear := car.global_basis * Vector3(0, 0, wb * 0.5)
	var v := car.linear_velocity + car.angular_velocity.cross(rear)
	return v.dot(car.global_basis.x)


func test_crawl_turn_follows_the_wheels(t) -> void:
	for id in CarCatalog.ORDER:
		var line := "%-8s" % id
		for kmh in [6.0, 12.0, 20.0]:
			for amount in [0.5, 1.0]:
				var car: Car = await _car(id, kmh)
				var ratio := 0.0
				var slip := 0.0
				var n := 0
				for i in 150:
					_ctl(car, 0.0, 0.0, amount)
					_hold(car, kmh)
					await get_tree().physics_frame
					if i >= 60:
						var kin := car.forward_speed * tan(absf(car.steer_angle)) / float(car.spec["wheelbase"])
						ratio += absf(car.angular_velocity.y) / maxf(kin, 0.01)
						slip = maxf(slip, absf(rear_slip(car)))
						n += 1
				ratio /= n
				line += "  %2d km/h %.1f: yaw/kin %.2f rear slip %.2f m/s δ %2.0f°" % [kmh, amount, ratio, slip, rad_to_deg(absf(car.steer_angle))]
				t.check(ratio > 0.8 and ratio < 1.25, "%s %d km/h steer %.1f: body turns with its wheels (yaw/kinematic %.2f)" % [id, kmh, amount, ratio])
				t.check(slip < 0.9, "%s %d km/h steer %.1f: rear axle doesn't slide out (%.2f m/s)" % [id, kmh, amount, slip])
				await _done(car)
		t.note(line)


func test_crawl_turn_in_is_smooth(t) -> void:
	for id in CarCatalog.ORDER:
		var car: Car = await _car(id, 10.0)
		var prev := 0.0
		var peak_acc := 0.0
		var t90 := -1.0
		var yaws: Array = []
		for i in 90:
			_ctl(car, 0.0, 0.0, 1.0)
			_hold(car, 10.0)
			await get_tree().physics_frame
			var y := absf(car.angular_velocity.y)
			peak_acc = maxf(peak_acc, (y - prev) * 60.0)
			prev = y
			yaws.append(y)
		var steady: float = (yaws.slice(70) as Array).reduce(func(a, b): return a + b, 0.0) / 20.0
		for i in yaws.size():
			if yaws[i] >= steady * 0.9:
				t90 = (i + 1) / 60.0
				break
		t.note("%-8s full-lock stab at 10 km/h: yaw %.2f rad/s, t90 %.2f s, peak yaw accel %.1f rad/s²" % [id, steady, t90, peak_acc])
		t.check(t90 > 0.12, "%s: crawl turn-in builds over > 0.12 s (%.2f)" % [id, t90])
		t.check(t90 < 0.65, "%s: crawl turn-in still answers within 0.65 s (%.2f)" % [id, t90])
		t.check(peak_acc < 18.0, "%s: no yaw snap at crawl speed (%.1f rad/s²)" % [id, peak_acc])
		await _done(car)


## Handbrake entry at 75 km/h, then hold on throttle with the steering at
## `amount`; returns the held angle and speed.
func _drift(id: String, amount: float) -> Dictionary:
	var car: Car = await _car(id, 75.0)
	for i in 20:
		_ctl(car, 0.6, 0.0, amount, true)
		await get_tree().physics_frame
	var angles: Array = []
	var drifting := 0
	for i in 150:
		_ctl(car, 0.75, 0.0, amount, false)
		await get_tree().physics_frame
		if i >= 40:
			angles.append(absf(rad_to_deg(car.drift_angle)))
		if car.drifting:
			drifting += 1
	var avg: float = angles.reduce(func(a, b): return a + b, 0.0) / maxf(angles.size(), 1)
	var kmh := car.speed * 3.6
	# Exit: centre the wheel, keep the throttle on.
	var exit_t := -1.0
	for i in 120:
		_ctl(car, 0.8, 0.0, 0.0, false)
		await get_tree().physics_frame
		if exit_t < 0.0 and absf(car.drift_angle) < deg_to_rad(5.0) and absf(car.angular_velocity.y) < 0.25:
			exit_t = (i + 1) / 60.0
	var out := {"angle": avg, "kmh": kmh, "frames": drifting, "exit": exit_t, "upright": car.global_basis.y.dot(Vector3.UP)}
	await _done(car)
	return out


func test_drift_angle_follows_the_wheel_and_exits_clean(t) -> void:
	for id in CarCatalog.ORDER:
		var mild: Dictionary = await _drift(id, 0.45)
		var full: Dictionary = await _drift(id, 1.0)
		t.note("%-8s drift held: steer 0.45 → %2.0f° at %3.0f km/h (exit %.2f s) | full → %2.0f° at %3.0f km/h (exit %.2f s), drifting %d/%d frames" % [
			id, mild["angle"], mild["kmh"], mild["exit"], full["angle"], full["kmh"], full["exit"], mild["frames"], full["frames"]])
		t.check(full["frames"] > 100, "%s: a handbrake entry on throttle holds the slide (%d/150 frames)" % [id, full["frames"]])
		t.check(full["angle"] > mild["angle"] + 5.0, "%s: more lock = more angle (%.0f° vs %.0f°)" % [id, full["angle"], mild["angle"]])
		t.check(full["angle"] > 18.0 and full["angle"] < 50.0, "%s: full-lock drift angle in a stylish, controllable range (%.0f°)" % [id, full["angle"]])
		t.check(full["kmh"] > 40.0, "%s: the slide carries its speed (%.0f km/h)" % [id, full["kmh"]])
		t.check(full["exit"] > 0.0 and full["exit"] < 1.0, "%s: centring the wheel straightens it within 1 s (%.2f)" % [id, full["exit"]])
		t.check(full["upright"] > 0.9 and mild["upright"] > 0.9, "%s: stays on its wheels" % id)


## A left-hand slide straight into a right-hand one (an S-bend) without
## losing it: the flick across is caught and the second slide holds.
func test_linked_drifts(t) -> void:
	for id in CarCatalog.ORDER:
		var car: Car = await _car(id, 75.0)
		for i in 18:
			_ctl(car, 0.6, 0.0, -1.0, true)
			await get_tree().physics_frame
		for i in 60:
			_ctl(car, 0.75, 0.0, -1.0)
			await get_tree().physics_frame
		var first := rad_to_deg(car.drift_angle)
		for i in 12:
			_ctl(car, 0.6, 0.0, 1.0, true)
			await get_tree().physics_frame
		var max_a := 0.0
		var second := 0.0
		for i in 70:
			_ctl(car, 0.75, 0.0, 1.0)
			await get_tree().physics_frame
			max_a = maxf(max_a, absf(rad_to_deg(car.drift_angle)))
			second = rad_to_deg(car.drift_angle)
		t.note("%-8s linked: first %+.0f°, second %+.0f°, worst %.0f°, %.0f km/h" % [id, first, second, max_a, car.speed * 3.6])
		t.check(signf(first) != signf(second) and absf(second) > 12.0, "%s: the slide swaps sides (%+.0f° → %+.0f°)" % [id, first, second])
		t.check(max_a < 75.0, "%s: the swap doesn't spin it (%.0f°)" % [id, max_a])
		t.check(car.speed * 3.6 > 35.0, "%s: momentum kept for the next bend (%.0f km/h)" % [id, car.speed * 3.6])
		await _done(car)


## No 360 (removed 2026-12-09, owner): a drift pushed as hard as the
## controls go – full lock, DRIFT and full throttle held for 4 s – stays a
## drift. The body never swings round past the slide, and letting go
## straightens it up pointing where it's going.
func test_pushed_drift_never_spins_round(t) -> void:
	for id in CarCatalog.ORDER:
		var car: Car = await _car(id, 80.0)
		var worst := 0.0
		var upright := 1.0
		for i in 240:
			_ctl(car, 1.0, 0.0, 1.0, true)
			await get_tree().physics_frame
			var vh := Vector3(car.linear_velocity.x, 0.0, car.linear_velocity.z)
			if vh.length() > 4.0:
				var f := -car.global_basis.z
				f.y = 0.0
				worst = maxf(worst, rad_to_deg(f.angle_to(vh)))
			upright = minf(upright, car.global_basis.y.dot(Vector3.UP))
		for i in 90:
			_ctl(car, 0.6, 0.0, 0.0, false)
			await get_tree().physics_frame
		var slip := absf(rad_to_deg(car.drift_angle))
		t.note("%-8s pushed drift at 80 km/h: widest %3.0f° to the travel, slip after release %2.0f°, upright %.2f" % [id, worst, slip, upright])
		t.check(worst < 80.0, "%s: a pushed drift never swings round (%.0f°)" % [id, worst])
		t.check(slip < 25.0, "%s: let go, it straightens up (%.0f° slip)" % [id, slip])
		t.check(upright > 0.85, "%s: stays on its wheels" % id)
		await _done(car)


## Normal driving never spins the car round: a held drift with steering
## changes, handbrake held through a corner, and feathered handbrake.
func test_normal_drifts_never_spin(t) -> void:
	for id in ["marlin", "vanta", "mammoth"]:
		var car: Car = await _car(id, 75.0)
		var worst := 0.0
		for i in 240:
			var hb := i < 20 or (i > 100 and i < 115) or (i > 160 and i % 20 < 6)
			var st := 1.0 if i < 120 else 0.6
			_ctl(car, 0.75, 0.0, st, hb)
			await get_tree().physics_frame
			var vh := Vector3(car.linear_velocity.x, 0.0, car.linear_velocity.z)
			if vh.length() > 4.0:
				var f := -car.global_basis.z
				f.y = 0.0
				worst = maxf(worst, rad_to_deg(f.angle_to(vh)))
		t.check(worst < 80.0, "%s: holding / feathering the handbrake never spins it round (%.0f°)" % [id, worst])
		await _done(car)
