class_name DriveInput
extends Node
## Merges keyboard, gamepad and touch into car controls each physics frame.
## Press to accelerate: GAS pedal (touch), W / Up, or the right trigger.
## Settings → Accelerate → Auto brings back the old always-on throttle.

var car: Car
var enabled := true
var auto_accelerate := false
## Touch writes these (TouchDrive); -1..1 steer, 0..1 the rest.
var touch_steer := 0.0
var touch_gas := 0.0
var touch_brake := 0.0
var touch_handbrake := false
var touch_nitro := false
var touch_active := false
## Workshop gear (one-shot presses from touch; keys/pad read here).
var kit: BattleKit
var touch_jump := false
var touch_drop := false
var _steer_smooth := 0.0
## Analog steering filter (touch stick, tilt, pad): a one-euro filter – heavy
## smoothing while the thumb is nearly still (finger tremor, accelerometer
## noise), almost none while it moves fast (a deliberate flick isn't delayed).
const EURO_MIN_HZ := 7.0
const EURO_BETA := 0.9
var _euro_x := 0.0
var _euro_dx := 0.0


func _ready() -> void:
	process_physics_priority = -10  # before the cars read their controls


func _physics_process(dt: float) -> void:
	Prof.begin("input")
	if car == null or not is_instance_valid(car):
		Prof.end("input")
		return
	if not enabled:
		Prof.end("input")
		return  # someone else (autopilot, cinematic) is driving
	var key_steer := Input.get_action_strength("steer_right") - Input.get_action_strength("steer_left")
	var steer := key_steer if absf(key_steer) > absf(touch_steer) else touch_steer
	# Digital keys ramp in (a tap is a small correction, a hold a full turn).
	var digital := absf(key_steer) == 1.0 and not touch_active
	if digital:
		_steer_smooth = move_toward(_steer_smooth, steer, dt * 6.5 if signf(steer) == signf(_steer_smooth) else dt * 10.0)
		steer = _steer_smooth
	else:
		_steer_smooth = steer
		steer = analog_filter(steer, dt)
		# Speed-aware expo: at town speeds the thumb maps straight to the
		# wheel (U-turns, tight corners); on fast roads the centre softens so
		# small corrections stay small, while full deflection is still full lock.
		var expo := 0.42 * smoothstep(9.0, 32.0, absf(car.forward_speed))
		var m := absf(steer)
		steer = signf(steer) * lerpf(m, m * m, expo)
	var sens: float = Settings.steer_sensitivity
	steer = clampf(signf(steer) * pow(absf(steer), 1.0 / maxf(sens, 0.3)), -1.0, 1.0)
	var brake := maxf(Input.get_action_strength("brake"), touch_brake)
	var thr := maxf(Input.get_action_strength("accelerate"), touch_gas)
	auto_accelerate = Settings.accelerate == "auto"
	if auto_accelerate:
		thr = maxf(thr, 1.0 if brake < 0.1 else 0.0)
	car.steer = steer
	car.throttle = thr
	car.brake = brake
	car.handbrake = Input.is_action_pressed("handbrake") or touch_handbrake
	car.nitro = Input.is_action_pressed("nitro") or touch_nitro
	if kit:
		if Input.is_action_just_pressed("jump") or touch_jump:
			kit.jump()
		if Input.is_action_just_pressed("drop") or touch_drop:
			kit.drop()
	touch_jump = false
	touch_drop = false
	Prof.end("input")




## One-euro low-pass on an analog steering signal (see EURO_*). Static
## math, stateful in _euro_x / _euro_dx; exposed for tests.
func analog_filter(x: float, dt: float) -> float:
	if dt <= 0.0:
		return x
	var dx := (x - _euro_x) / dt
	var a_d := _euro_alpha(1.0, dt)
	_euro_dx = lerpf(_euro_dx, dx, a_d)
	var cutoff := EURO_MIN_HZ + EURO_BETA * absf(_euro_dx)
	_euro_x = lerpf(_euro_x, x, _euro_alpha(cutoff, dt))
	# Centre is never delayed: a lifted thumb (or one back inside the dead
	# zone) reads exactly 0, and the wheels straighten at once.
	if x == 0.0:
		_euro_x = 0.0
		_euro_dx = 0.0
	return _euro_x


static func _euro_alpha(cutoff_hz: float, dt: float) -> float:
	var tau := 1.0 / (TAU * cutoff_hz)
	return 1.0 / (1.0 + tau / dt)
