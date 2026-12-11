class_name PursuitIntel
extends RefCounted
## What the police have learned about how THIS player drives, in THIS chase
## (2026-12 police intelligence pass). Lightweight and temporary: a handful
## of decaying counters sampled 4x a second, reset with the pursuit, never
## saved. Every score is 0..1 and fades within about a minute when the player
## stops doing it, so the police adapt back too.
##
##   nos      share of recent time on NOS            -> interceptors staged further ahead
##   drift    share of recent time drifting           -> corner exits anticipated
##   reverse  recent U-turns / sudden reversals       -> reserves kept behind the player
##   ram      recent hits the player dealt to police  -> more distance, side approaches
##   circle   driving round the same few blocks       -> containment at the loop's exits
## Plus route habits: which lane the player took out of each junction lately
## (AmbushPlanner weights those exits up: "they went that way last time").

const SAMPLE_DT := 0.25
const TAU := 25.0                # s: time constant of the share-of-time scores
const EVENT_TAU := 40.0          # s: decay of event counts (U-turns, rams)
const CELL := 80.0               # m: grid for the circling detector
const WINDOW := 90.0             # s of cell visits remembered

var director: PursuitDirector
var _acc := 0.0
var _nos_ema := 0.0
var _drift_ema := 0.0
var _rev := 0.0                  # decaying count of reversals
var _ram := 0.0                  # decaying count of player rams
var _rev_cd := 0.0
var _headings: Array = []        # [time, Vector3] for the last ~3 s
var _cells: Array = []           # [time, Vector2i, Vector3 pos] cell entries
var _cell := Vector2i(1 << 30, 0)
var _speed_ema := 0.0
## lane-pair key -> weight (decays): the exits the player chose.
var habits := {}
var _habit_decay_t := 0.0
## Circling: where and how big the loop is (valid while circle > 0).
var loop_center := Vector3.INF
var loop_radius := 0.0
var circle := 0.0
var events := {"reversals": 0, "rams": 0, "loops": 0}


func _init(p_director: PursuitDirector) -> void:
	director = p_director


func clear() -> void:
	_acc = 0.0
	_nos_ema = 0.0
	_drift_ema = 0.0
	_rev = 0.0
	_ram = 0.0
	_rev_cd = 0.0
	_headings.clear()
	_cells.clear()
	_cell = Vector2i(1 << 30, 0)
	_speed_ema = 0.0
	habits.clear()
	loop_center = Vector3.INF
	loop_radius = 0.0
	circle = 0.0
	events = {"reversals": 0, "rams": 0, "loops": 0}


func nos() -> float:
	return clampf(_nos_ema * 3.0, 0.0, 1.0)      # NOS a third of the time = 1


func drift() -> float:
	return clampf(_drift_ema * 4.0, 0.0, 1.0)    # drifting a quarter of the time = 1


func reverse() -> float:
	return clampf(_rev / 2.5, 0.0, 1.0)


func ram() -> float:
	return clampf(_ram / 4.0, 0.0, 1.0)


## Called by the director every physics frame (cheap: work is 4 Hz).
func update(dt: float) -> void:
	_acc += dt
	if _acc < SAMPLE_DT:
		return
	var st := _acc
	_acc = 0.0
	var p: Car = director.player
	var t: float = director.time
	var k := 1.0 - exp(-st / TAU)
	_nos_ema = lerpf(_nos_ema, 1.0 if (p.nitro and p.nitro_amount > 0.01 and p.speed > 8.0) else 0.0, k)
	var slip := 0.0
	if p.speed > 8.0:
		var v := p.linear_velocity
		v.y = 0.0
		var f := -p.global_basis.z
		f.y = 0.0
		slip = absf(f.normalized().signed_angle_to(v.normalized(), Vector3.UP))
	_speed_ema = lerpf(_speed_ema, p.speed, k)
	_drift_ema = lerpf(_drift_ema, 1.0 if (p.drift_mode or slip > 0.45) else 0.0, k)
	var ke := exp(-st / EVENT_TAU)
	_rev *= ke
	_ram *= ke
	# Reversals: travel direction now vs ~3 s ago turned through > 130°.
	var hv := p.linear_velocity
	hv.y = 0.0
	if hv.length() > 4.0:
		_headings.append([t, hv.normalized()])
	while _headings.size() > 0 and t - float(_headings[0][0]) > 3.0:
		_headings.pop_front()
	_rev_cd -= st
	if _rev_cd <= 0.0 and _headings.size() > 4 and hv.length() > 4.0:
		var then: Vector3 = _headings[0][1]
		if then.dot(hv.normalized()) < -0.64:
			_rev += 1.0
			_rev_cd = 4.0
			events["reversals"] += 1
	_circle_update(t, p.global_position)
	_habit_decay_t += st
	if _habit_decay_t > 30.0:
		_habit_decay_t = 0.0
		for key in habits.keys():
			habits[key] = float(habits[key]) * 0.6
			if float(habits[key]) < 0.1:
				habits.erase(key)


## A hit between the player and a police car: counted when the player was
## the one driving into it (their velocity carries them into the police car).
func on_contact(police: Car, strength: float) -> void:
	var p: Car = director.player
	if strength < 4.0 or p.speed < 6.0:
		return
	var to := police.global_position - p.global_position
	to.y = 0.0
	if to.length() < 0.1:
		return
	var mine := p.linear_velocity.dot(to.normalized())
	var theirs := -police.linear_velocity.dot(to.normalized())
	if mine > 5.0 and mine > theirs + 2.0:
		_ram += 1.0
		events["rams"] += 1


## The player left one lane for another (junction choice): remembered.
func on_lane_change(from_lane: int, to_lane: int) -> void:
	if from_lane < 0 or to_lane < 0 or from_lane == to_lane:
		return
	var key := from_lane * 100003 + to_lane
	habits[key] = minf(float(habits.get(key, 0.0)) + 1.0, 4.0)


## How strongly the player tends to take lane `to_lane` out of `from_lane`
## (0 = never seen, up to ~1).
func habit(from_lane: int, to_lane: int) -> float:
	return clampf(float(habits.get(from_lane * 100003 + to_lane, 0.0)) / 2.0, 0.0, 1.0)


## Circling: the share of recent cell entries that went back into a cell
## already visited 15+ s earlier in the window, once the player has covered
## real distance (a player sat in one place isn't circling).
func _circle_update(t: float, pos: Vector3) -> void:
	var c := Vector2i(floori(pos.x / CELL), floori(pos.z / CELL))
	if c != _cell:
		_cell = c
		_cells.append([t, c, pos])
	while _cells.size() > 0 and t - float(_cells[0][0]) > WINDOW:
		_cells.pop_front()
	if _cells.size() < 8:
		circle = move_toward(circle, 0.0, 0.02)
		return
	var revisits := 0
	var seen := {}
	for e in _cells:
		var key: Vector2i = e[1]
		if seen.has(key) and float(e[0]) - float(seen[key]) > 15.0:
			revisits += 1
		if not seen.has(key):
			seen[key] = e[0]
	var share := float(revisits) / float(_cells.size())
	var moving := _speed_ema > 6.0
	var was := circle
	circle = clampf((share - 0.15) / 0.35, 0.0, 1.0) if moving else 0.0
	if circle > 0.5 and was <= 0.5:
		events["loops"] += 1
	# The loop: centre and size of the recent positions.
	var sum := Vector3.ZERO
	for e in _cells:
		sum += e[2]
	loop_center = sum / float(_cells.size())
	var r := 0.0
	for e in _cells:
		r += (e[2] as Vector3).distance_to(loop_center)
	loop_radius = r / float(_cells.size())


func report() -> String:
	return "nos %.2f drift %.2f reverse %.2f ram %.2f circle %.2f  events %s  habits %d" % [nos(), drift(), reverse(), ram(), circle, events, habits.size()]
