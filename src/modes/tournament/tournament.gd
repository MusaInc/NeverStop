class_name Tournament
extends Node3D
## Sky Tournament: 24 cars, three rounds above the clouds, one champion.
##
##   Round 1  obstacle race (TourneyRace): first 16 over the line qualify.
##   Round 2  survival (TourneySurvival, Tile Drop or Spin Out): the last 8 on
##            the floor qualify.
##   Final    survival (the other arena, harder): the last car up wins.
##
## Everything here is deterministic from the tournament seed and the round
## clock (`clock`), and every car is driven through a Controller (local
## input, a bot, or later a remote peer): the multiplayer seam. Each thing
## that happens is appended to `events` and emitted on `logged`, which is the
## stream a host would broadcast (docs/TOURNAMENT.md).

signal logged(e: Dictionary)
signal player_qualified(round_i: int, pos: int)
signal player_eliminated(round_i: int, place: int)
signal finished(result: Dictionary)
signal knockout(victim: Car, by: Car)
signal crowned(champ_car: Car, is_player: bool)

enum Phase { LOBBY, INTRO, COUNTDOWN, RUNNING, ROUND_OVER, CHAMPION, DONE }

const ALT := 360.0                # venue height (the cloud deck is 290-330 m)
const ROUNDS := [
	{"kind": "race", "keep": 16, "name": "ROUND 1"},
	{"kind": "survival", "keep": 8, "name": "ROUND 2"},
	{"kind": "final", "keep": 1, "name": "FINAL"},
]
const LOBBY_T := 7.0
const INTRO_T := 6.0
const COUNTDOWN_T := 3.0
const ROUND_OVER_T := 5.5
const CHAMPION_T := 7.0
const RACE_LIMIT := 180.0
const SURVIVAL_SUDDEN := 70.0
const SURVIVAL_LIMIT := 160.0
const CREDIT_WINDOW := 4.0
const SKIES := {
	"sunset": {"hour": 18.15, "label": "SUNSET", "clouds": 0.55, "dark": 0.0},
	"dusk": {"hour": 19.25, "label": "DUSK", "clouds": 0.5, "dark": 0.2},
	"night": {"hour": 22.6, "label": "NIGHT", "clouds": 0.45, "dark": 0.55},
}

var seed_ := 0
var rng := RandomNumberGenerator.new()
var phase := Phase.LOBBY
var phase_t := 0.0                # seconds in this phase
var clock := 0.0                  # the round clock (venue time; 0 at GO)
var round_i := 0
var sky := "sunset"
var racers: Array = []            # Racer, the player first
var me: Racer
var venue: Node3D                 # TourneyRace / TourneySurvival
var site := Vector3.ZERO
var events: Array = []
var feed: Array = []              # [text, colour, age] for the HUD
var finish_order: Array = []      # this round: racers in qualifying order
var out_order: Array = []         # this round: racers in elimination order
var spectating: Racer
var champion: Racer
var cam: ChaseCamera
var atmosphere: Atmosphere
var clouds: CloudLayer
var auto := false                 # --bot: the player's car is a bot too
var fast := false                 # --quick (tests): short lobby and intros
var variants: Array = []          # survival arena per round 2 / final
var result := {}
var _atmo_saved := {}
var _respawn_slot := 0
var _lights_n := -2
var _touch_t := 0.0


## One entrant: profile info, the car, who drives it and how it's doing.
class Racer:
	extends RefCounted
	var info: Dictionary
	var car: Car
	var ctl: Controller
	var state := "in"             # in | done (qualified this round) | out
	var seg := 0
	var s := 0.0
	var best_s := 0.0
	var stall_s := -INF       # progress mark for the stall check (reset on respawn)
	var cp := 0
	var finish_t := -1.0
	var falls := 0
	var kos := 0
	var place := 0                # final standing (set when out / champion)
	var rounds := 0               # rounds qualified from
	var stall_t := 0.0
	var parked := false
	var lane := 0.0
	var out_t := 0.0

	func label() -> String:
		return str(info.get("name", "?"))

	func colour() -> Color:
		return TourneyRoster.COLOURS[int(info.get("colour", 0)) % TourneyRoster.COLOURS.size()]

	func is_me() -> bool:
		return str(info.get("kind", "")) == "local"


## Who drives a car. The local player's inputs come from DriveInput (the
## game), a bot's from BotCtl, a remote peer's from snapshots (RemoteCtl).
class Controller:
	extends RefCounted
	var r: Racer
	func drive(_dt: float, _space: PhysicsDirectSpaceState3D, _t: Tournament) -> void:
		pass


class LocalCtl:
	extends Controller


## A peer on the network (not used offline): applies the newest snapshot
## {t, xf, vel, steer, throttle, brake} and lets physics carry it between.
class RemoteCtl:
	extends Controller
	var snaps: Array = []

	func push(snap: Dictionary) -> void:
		snaps.append(snap)
		if snaps.size() > 8:
			snaps.pop_front()

	func drive(_dt: float, _space: PhysicsDirectSpaceState3D, _t: Tournament) -> void:
		if snaps.is_empty():
			return
		var sn: Dictionary = snaps[-1]
		var c := r.car
		c.steer = float(sn.get("steer", 0.0))
		c.throttle = float(sn.get("throttle", 0.0))
		c.brake = float(sn.get("brake", 0.0))
		var xf: Transform3D = sn.get("xf", c.global_transform)
		if xf.origin.distance_to(c.global_position) > 4.0:
			c.place(xf, sn.get("vel", Vector3.ZERO))


## An AI driver with a personality (TourneyRoster.PERSONAS): pace, nerve,
## roughness and focus shape what the venue's advice turns into.
class BotCtl:
	extends Controller
	var drv: AIDriver
	var who := {}
	var _think := 0.0
	var _lane_t := 0.0
	var _target := Vector3.INF
	var _cap := 20.0
	var _upside := 0.0
	var _rev := 0.0                  # backing away from a drop (survival)
	var cruise := 22.0

	func _init(p_r: Racer, rnd: RandomNumberGenerator) -> void:
		r = p_r
		drv = AIDriver.new(r.car)
		drv.avoid = false
		drv.use_handbrake = false
		drv.ram = true
		var pz: Dictionary = TourneyRoster.PERSONAS.get(str(r.info.get("persona", "steady")), TourneyRoster.PERSONAS["steady"])
		var sk := float(r.info.get("skill", 0.6))
		who = {"lane": rnd.randf_range(-1.0, 1.0), "nerve": float(pz["nerve"]), "rough": float(pz["rough"]),
			"focus": clampf(float(pz["focus"]) * lerpf(0.75, 1.1, sk), 0.1, 1.0), "skill": sk}
		cruise = lerpf(19.0, 27.5, sk) * float(pz["pace"])
		drv.skill = lerpf(0.8, 0.95, sk)

	func drive(dt: float, space: PhysicsDirectSpaceState3D, t: Tournament) -> void:
		var c := r.car
		if c.upside_time > 1.2:
			_upside += dt
			if _upside > 0.5:
				_upside = 0.0
				t.recover(r)
				return
		_lane_t -= dt
		if _lane_t <= 0.0:
			_lane_t = randf_range(2.5, 6.0)
			who["lane"] = clampf(float(who["lane"]) + randf_range(-0.6, 0.6), -1.0, 1.0)
		_think -= dt
		if _think <= 0.0 or _target == Vector3.INF:
			# Sharper drivers re-read the course more often.
			_think = lerpf(0.32, 0.1, float(who["focus"]))
			who["speed"] = maxf(c.speed, 4.0)
			var a: Dictionary = t.advise(r, who)
			_target = a.get("target", c.global_position - c.global_basis.z * 10.0)
			_cap = float(a.get("cap", 99.0))
			if a.get("reverse", false) and _rev <= 0.0:
				_rev = 0.9
		if _rev > 0.0:
			# Reverse (brake held at a standstill), tail swinging toward the
			# way out so the nose comes round to it.
			_rev -= dt
			var to := _target - c.global_position
			var side := to.dot(c.global_basis.x)
			c.throttle = 0.0
			c.brake = 1.0
			c.handbrake = false
			c.steer = clampf(-side * 0.3, -1.0, 1.0)
			return
		drv.direct_target = _target
		drv.direct_vel = Vector3.ZERO
		drv.speed_cap = minf(_cap * lerpf(0.9, 1.05, float(who["nerve"])), cruise)
		drv.update(dt, space)


func _init() -> void:
	name = "Tournament"


## Sets up the field and the lobby. `player` drives racer 0.
func begin(p_player: Car, car_id: String, p_seed: int, p_site: Vector3, p_auto := false) -> void:
	seed_ = p_seed
	rng.seed = p_seed
	auto = p_auto
	site = Vector3(p_site.x, ALT, p_site.z)
	var keys := SKIES.keys()
	sky = keys[rng.randi() % keys.size()]
	variants = ["tiles", "spin"] if rng.randf() < 0.5 else ["spin", "tiles"]
	var prof := TourneyRoster.player_profile(SaveData)
	var field := TourneyRoster.deal(p_seed, prof, car_id, CarCatalog.ORDER, CarCatalog.PAINTS.size())
	racers.clear()
	events.clear()
	feed.clear()
	for info: Dictionary in field:
		var rc := Racer.new()
		rc.info = info
		rc.lane = rng.randf_range(-1.0, 1.0)
		if str(info["kind"]) == "local":
			rc.car = p_player
			me = rc
			rc.ctl = BotCtl.new(rc, rng) if auto else LocalCtl.new()
			if not auto:
				rc.ctl.r = rc
		else:
			var spec := CarCatalog.spec(str(info["car"]), {}, info.get("mods", {}))
			spec["paint"] = CarCatalog.PAINTS[int(info["paint"]) % CarCatalog.PAINTS.size()][1]
			var c := Car.new()
			c.name = "Racer%02d" % int(info["id"])
			c.setup(spec, "rival")
			c.immortal = true
			add_child(c)
			var v := CarVisual.new()
			c.add_child(v)
			v.setup(c)
			c.visual = v
			rc.car = c
			rc.ctl = BotCtl.new(rc, rng)
			c.impact.connect(_on_impact.bind(rc))
		racers.append(rc)
	_override_sky()
	if clouds == null:
		clouds = CloudLayer.new()
		clouds.name = "Clouds"
		add_child(clouds)
	clouds.cover = float(SKIES[sky]["clouds"])
	clouds.dark = float(SKIES[sky]["dark"])
	clouds.view_fn = func() -> Vector3: return cam.global_position if cam else site
	round_i = 0
	_build_venue()
	_place_field()
	_set_phase(Phase.LOBBY)
	_log({"type": "lobby", "seed": seed_, "sky": sky, "field": field.map(func(f): return {"id": f["id"], "name": f["name"], "car": f["car"], "kind": f["kind"]})})


## Puts the world back (sky, clouds) and frees every rival car.
func cleanup() -> void:
	_restore_sky()
	for rc: Racer in racers:
		if rc != me and is_instance_valid(rc.car):
			rc.car.queue_free()
	racers.clear()
	me = null
	spectating = null
	champion = null
	if venue:
		venue.queue_free()
		venue = null
	phase = Phase.DONE


# ------------------------------------------------------------------ queries

func round_info() -> Dictionary:
	return ROUNDS[round_i]


func keep() -> int:
	return int(ROUNDS[round_i]["keep"])


func entrants() -> Array:
	return racers.filter(func(rc: Racer): return rc.state != "out")


## Still competing this round (not yet qualified or out).
func live() -> Array:
	return racers.filter(func(rc: Racer): return rc.state == "in")


func venue_title() -> String:
	if venue == null:
		return ""
	return str(venue.get("title"))


func venue_rule() -> String:
	if venue is TourneyRace:
		return "First %d across the finish line qualify." % keep()
	if round_i == 2:
		return "%s  Last car standing wins the crown." % str(venue.get("rule"))
	return "%s  The last %d qualify." % [str(venue.get("rule")), keep()]


func is_race() -> bool:
	return venue is TourneyRace


func player_driving() -> bool:
	return phase == Phase.RUNNING and me != null and me.state == "in" and not auto


func racer_of(c: Car) -> Racer:
	for rc: Racer in racers:
		if rc.car == c:
			return rc
	return null


## The car the camera should be on: ours, or whoever we're spectating.
func focus_car() -> Car:
	if spectating and is_instance_valid(spectating.car) and not spectating.parked:
		return spectating.car
	return me.car if me else null


## Positions in this round (race: by distance; survival: whoever's still up).
func standings() -> Array:
	var l: Array = racers.filter(func(rc: Racer): return rc.state != "out" or rc in out_order)
	if is_race():
		l.sort_custom(func(a: Racer, b: Racer):
			var fa := finish_order.find(a)
			var fb := finish_order.find(b)
			if fa >= 0 or fb >= 0:
				return fb < 0 or (fa >= 0 and fa < fb)
			return a.best_s > b.best_s)
	return l


func race_pos(rc: Racer) -> int:
	return standings().find(rc) + 1


# ------------------------------------------------------------------ flow

func _set_phase(p: int) -> void:
	phase = p
	phase_t = 0.0
	match p:
		Phase.INTRO:
			_intro_camera()
		Phase.COUNTDOWN:
			_follow(me.car if me.state == "in" else focus_car())
			_log({"type": "countdown", "round": round_i})
		Phase.RUNNING:
			clock = 0.0
			if venue is TourneySurvival:
				(venue as TourneySurvival).live = true
			_log({"type": "go", "round": round_i})
		Phase.CHAMPION:
			if champion and is_instance_valid(champion.car):
				cam.set_target(champion.car, true)
				cam.orbit(cam.view_yaw() + PI)
				crowned.emit(champion.car, champion == me)


func _physics_process(dt: float) -> void:
	if racers.is_empty() or phase == Phase.DONE:
		return
	phase_t += dt
	for f in feed:
		f[2] += dt
	feed = feed.filter(func(f): return f[2] < 5.0)
	var space := get_world_3d().direct_space_state
	match phase:
		Phase.LOBBY:
			_hold_all()
			if phase_t > (0.3 if fast else LOBBY_T):
				_set_phase(Phase.INTRO)
		Phase.INTRO:
			_hold_all()
			if phase_t > (0.3 if fast else INTRO_T):
				_set_phase(Phase.COUNTDOWN)
		Phase.COUNTDOWN:
			_hold_all()
			if venue is TourneyRace:
				var n := clampi(int(phase_t / COUNTDOWN_T * 5.0) + 1, 1, 5)
				if n != _lights_n:
					_lights_n = n
					(venue.segs[0] as TourneyRace.StartSeg).lights(n)
			if phase_t > COUNTDOWN_T:
				if venue is TourneyRace:
					(venue.segs[0] as TourneyRace.StartSeg).lights(-1)
					_lights_n = -1
				_set_phase(Phase.RUNNING)
		Phase.RUNNING:
			clock += dt
			_run(dt, space)
		Phase.ROUND_OVER:
			_coast(dt, space)
			if phase_t > (1.0 if fast else ROUND_OVER_T):
				_next_round()
		Phase.CHAMPION:
			_coast(dt, space)
			if phase_t > (1.5 if fast else CHAMPION_T):
				_finish()


func _hold_all() -> void:
	for rc: Racer in racers:
		if rc.state != "out" and not rc.parked:
			Arena._hold(rc.car)


func _run(dt: float, space: PhysicsDirectSpaceState3D) -> void:
	var lv := live()
	venue.set("cars", lv.map(func(rc: Racer): return rc.car))
	_touches(dt, lv)
	for rc: Racer in lv:
		if not is_instance_valid(rc.car):
			continue
		if is_race():
			_race_tick(rc, dt)
		else:
			_survival_tick(rc, dt)
		if rc.state == "in":
			if rc.ctl:
				rc.ctl.drive(dt, space, self)
			if rc == me and not auto:
				_player_recover()
	if OS.get_environment("TOURNEY_DEBUG") != "":
		_dbg_t -= dt
		if _dbg_t <= 0.0:
			_dbg_t = 1.0
			if is_race():
				_race_debug(OS.get_environment("TOURNEY_DEBUG"))
			else:
				_survival_debug()
	_park_finished(dt)
	_check_end()


## After the round: those still on drive on (bots) so the scene stays alive.
func _coast(dt: float, space: PhysicsDirectSpaceState3D) -> void:
	for rc: Racer in racers:
		if rc.parked or rc.state == "out" or not is_instance_valid(rc.car):
			continue
		if rc == champion and phase == Phase.CHAMPION:
			Arena._hold(rc.car)
			continue
		if rc.ctl is BotCtl and venue:
			if is_race() and venue.fallen(rc.car.global_position, rc.seg):
				_park(rc)
				continue
			rc.ctl.drive(dt, space, self)
		else:
			Arena._hold(rc.car)
	_park_finished(dt)


func _race_tick(rc: Racer, dt: float) -> void:
	var c := rc.car
	var p := c.global_position
	var loc: Vector2 = venue.locate(p, rc.seg)
	rc.seg = int(loc.y)
	rc.s = loc.x
	if venue.seg_local(rc.seg, p).y > -2.0 and venue.seg_local(rc.seg, p).y < 3.0:
		var k: int = venue.checkpoint_of(rc.seg)
		if k > rc.cp:
			rc.cp = k
	rc.best_s = maxf(rc.best_s, rc.s)
	if rc.s > rc.stall_s + 0.5:
		rc.stall_s = rc.s
		rc.stall_t = 0.0
	elif rc.ctl is BotCtl and (rc.ctl as BotCtl)._cap < 1.0:
		# Waiting for a gap on purpose isn't being stuck (slowly, in case
		# the gap never comes).
		rc.stall_t += dt * 0.3
	else:
		rc.stall_t += dt
	if venue.fallen(p, rc.seg):
		rc.falls += 1
		_log({"type": "fall", "id": rc.info["id"], "seg": rc.seg, "smack": snappedf(float(venue.t) - float(c.get_meta("smacked", -99.0)), 0.1)})
		if rc == me:
			_say("BACK TO THE CHECKPOINT", UiStyle.AMBER)
		respawn(rc)
		return
	if rc.ctl is BotCtl and rc.stall_t > 7.0:
		_log({"type": "stall", "id": rc.info["id"], "seg": rc.seg})
		respawn(rc)
		return
	if venue.finished(p, rc.seg):
		_qualify(rc)


var _dbg_t := 0.0
## TOURNEY_DEBUG=<segment kind>: each bot on that obstacle, once a second.
func _race_debug(kind: String) -> void:
	var rows: Array = []
	for rc: Racer in live():
		var sg = venue.segs[rc.seg]
		if sg.kind != kind:
			continue
		var lp: Vector3 = venue.seg_local(rc.seg, rc.car.global_position)
		var cap := -1.0
		if rc.ctl is BotCtl:
			cap = (rc.ctl as BotCtl)._cap
		rows.append("#%d x%.1f z%.1f v%.1f cap%.0f st%.1f" % [rc.info["id"], lp.x, lp.z, rc.car.speed, cap, rc.stall_t])
	if rows.size() > 0:
		print("RACE t=%.0f %s: %s" % [clock, kind, " | ".join(rows)])


func _survival_debug() -> void:
	var sv := venue as TourneySurvival
	var per := {}
	for rc: Racer in live():
		var y := sv.to_local(rc.car.global_position).y
		var k := "%d" % int(round(-y / TourneySurvival.LAYER_GAP)) if sv.variant == "tiles" else "%.0f" % y
		per[k] = per.get(k, 0) + 1
	var tl := []
	if sv.variant == "tiles":
		for k in sv.layers:
			tl.append(sv.tiles_left(k))
	var sp: Array = live().map(func(rc: Racer): return int(rc.car.speed))
	var rr: Array = live().map(func(rc: Racer):
		var q := sv.to_local(rc.car.global_position)
		return "%d:%d" % [rc.info["id"], int(Vector2(q.x, q.z).length())])
	print("SURV t=%.1f per-layer %s tiles %s speeds %s r %s" % [clock, per, tl, sp, rr])


func _survival_tick(rc: Racer, _dt: float) -> void:
	if venue.is_out(rc.car):
		_eliminate(rc, _credit(rc))


## Recover: on the race, back to the checkpoint; in an arena, upright where it is.
func recover(rc: Racer) -> void:
	if is_race():
		respawn(rc)
		return
	var c := rc.car
	var p := c.global_position
	var f := -c.global_basis.z
	f.y = 0.0
	if f.length() < 0.1:
		f = Vector3.FORWARD
	c.place(Transform3D(Basis.looking_at(f.normalized(), Vector3.UP), p + Vector3.UP * 1.2))


func respawn(rc: Racer) -> void:
	_respawn_slot = (_respawn_slot + 1) % 15
	var xf: Transform3D = venue.respawn_at(rc.cp, _respawn_slot)
	rc.car.place(xf, -xf.basis.z * 6.0)
	rc.stall_t = 0.0
	# Progress is measured again from here: kept at the spot of the fall,
	# a bot had 7 s to get back past it or it was reset again (and again).
	rc.stall_s = -INF
	if rc.ctl is BotCtl:
		# Decisions about the obstacle ahead are made afresh.
		for k in ["gate_go", "sweep_go", "waited"]:
			(rc.ctl as BotCtl).who.erase(k)
	if rc == me:
		cam.set_target(rc.car, true)


func _player_recover() -> void:
	var c := me.car
	if c.upside_time > 2.0 or Input.is_action_just_pressed("recover") or (is_race() and c.stuck_time > 4.0):
		recover(me)


## Bodies pushing bodies (a slow shove never fires an impact) for KO credit.
func _touches(dt: float, lv: Array) -> void:
	_touch_t -= dt
	if _touch_t > 0.0:
		return
	_touch_t = 0.1
	for rc: Racer in lv:
		for o in rc.car.get_colliding_bodies():
			if o is Car and o != rc.car:
				rc.car.last_hit_by = o
				rc.car.set_meta("hit_t", clock)


func _credit(rc: Racer) -> Racer:
	var by := rc.car.last_hit_by
	if by and is_instance_valid(by) and by != rc.car and clock - float(rc.car.get_meta("hit_t", -99.0)) < CREDIT_WINDOW:
		return racer_of(by)
	return null


func advise(rc: Racer, who: Dictionary) -> Dictionary:
	if is_race():
		var a: Dictionary = venue.advise(rc.car.global_position, rc.seg, who)
		# Bullies lean on a car alongside.
		if float(who.get("rough", 0.0)) > 0.6 and randf() < 0.3:
			for o: Racer in live():
				if o != rc and o.car.global_position.distance_to(rc.car.global_position) < 7.0:
					var t: Vector3 = a["target"]
					a["target"] = t.lerp(o.car.global_position, 0.35)
					break
		return a
	var others: Array = live().map(func(o: Racer): return o.car)
	return venue.advise(rc.car, who, others)


func _qualify(rc: Racer) -> void:
	if rc.state != "in" or (is_race() and finish_order.size() >= keep()):
		return
	rc.state = "done"
	rc.finish_t = clock
	rc.rounds += 1
	finish_order.append(rc)
	var pos := finish_order.size()
	_log({"type": "qualified", "id": rc.info["id"], "pos": pos, "t": clock})
	if rc == me:
		player_qualified.emit(round_i, pos)
		_spectate_next(1)
	elif pos <= 3 or rc.info.get("persona", "") == "showboat":
		_say("%s QUALIFIED  #%d" % [rc.label().to_upper(), pos], TourneyKit.LIME)
	rc.out_t = 0.0


func _eliminate(rc: Racer, by: Racer) -> void:
	if rc.state == "out":
		return
	var place := entrants().size()
	rc.state = "out"
	rc.place = place
	rc.out_t = 0.0
	out_order.append(rc)
	if by:
		by.kos += 1
		knockout.emit(rc.car, by.car)
	_log({"type": "eliminated", "id": rc.info["id"], "place": place, "by": by.info["id"] if by else -1, "t": clock})
	var who := rc.label().to_upper()
	if by and by != rc:
		_say("%s  ›  %s" % [by.label().to_upper(), who], UiStyle.RED if by == me else UiStyle.AMBER)
	else:
		_say("%s IS OUT" % who, Color(1, 1, 1, 0.8))
	if rc == me:
		player_eliminated.emit(round_i, place)
		_spectate_next(1)
	elif spectating == rc:
		_spectate_next(1)


## Qualified/out cars leave after a moment (the finish stays clear).
func _park_finished(dt: float) -> void:
	for rc: Racer in racers:
		if rc.parked or rc.state == "in":
			continue
		rc.out_t += dt
		if rc.out_t > (1.8 if rc.state == "done" else 3.0):
			_park(rc)


func _park(rc: Racer) -> void:
	rc.parked = true
	var c := rc.car
	if not is_instance_valid(c):
		return
	c.throttle = 0.0
	c.steer = 0.0
	c.visible = false
	c.freeze = true
	c.collision_layer = 0
	c.global_position = site + Vector3(rc.info["id"] * 6.0, -500.0, 0.0)
	if spectating == rc:
		_spectate_next(1)


func _unpark(rc: Racer) -> void:
	rc.parked = false
	var c := rc.car
	c.freeze = false
	c.visible = true
	c.collision_layer = Car.BODY_LAYER


func _check_end() -> void:
	if is_race():
		if finish_order.size() >= keep() or clock > RACE_LIMIT or live().is_empty():
			_end_round()
		return
	var v := venue as TourneySurvival
	if not v.sudden and clock > (SURVIVAL_SUDDEN - (15.0 if round_i == 2 else 0.0)):
		v.sudden = true
		_say("SUDDEN DEATH", UiStyle.RED)
		_log({"type": "sudden", "t": clock})
	var lv := live()
	if lv.size() <= keep() or clock > SURVIVAL_LIMIT:
		_end_round()


func _end_round() -> void:
	var lv := live()
	if is_race():
		# Not over the line: eliminated, furthest along placed highest. If
		# the clock ran out short of the quota, the furthest along go through.
		lv.sort_custom(func(a: Racer, b: Racer): return a.best_s > b.best_s)
		while finish_order.size() < keep() and not lv.is_empty() and clock > RACE_LIMIT:
			_qualify(lv.pop_front())
		for rc: Racer in lv:
			_eliminate(rc, null)
	else:
		# Survival: everyone still up goes through; past the limit, the
		# lowest cars drop out until the quota is met.
		lv.sort_custom(func(a: Racer, b: Racer): return a.car.global_position.y < b.car.global_position.y)
		while lv.size() > keep():
			_eliminate(lv.pop_front(), null)
		for rc: Racer in lv:
			if round_i == 2:
				champion = rc
				rc.place = 1
				rc.state = "done"
			else:
				_qualify(rc)
	_log({"type": "round_end", "round": round_i, "qualified": finish_order.map(func(rc: Racer): return rc.info["id"])})
	if round_i == 2 and champion:
		_log({"type": "champion", "id": champion.info["id"]})
		_set_phase(Phase.CHAMPION)
	else:
		_set_phase(Phase.ROUND_OVER)


func _next_round() -> void:
	if me.state == "out" or round_i >= ROUNDS.size() - 1:
		_simulate_rest()
		_finish()
		return
	round_i += 1
	for rc: Racer in racers:
		if rc.state == "done":
			rc.state = "in"
	_build_venue()
	_place_field()
	_set_phase(Phase.INTRO)


## Player out before the final: the rest of the tournament is decided
## quickly (skill-weighted) so the results can name a champion.
func _simulate_rest() -> void:
	if champion:
		return
	var pool := racers.filter(func(rc: Racer): return rc.state != "out")
	var ri := round_i
	while pool.size() > 1:
		ri += 1
		var k := int(ROUNDS[mini(ri, 2)]["keep"])
		if k >= pool.size():
			k = maxi(1, pool.size() / 2)
		var scored := pool.map(func(rc: Racer): return [rc, float(rc.info.get("skill", 0.6)) + rng.randf() * 0.6])
		scored.sort_custom(func(a, b): return a[1] > b[1])
		pool = []
		for i in scored.size():
			var rc: Racer = scored[i][0]
			if i < k:
				pool.append(rc)
			else:
				rc.state = "out"
				rc.place = i + 1
	champion = pool[0] if not pool.is_empty() else null
	if champion:
		champion.place = 1


func _finish() -> void:
	if phase == Phase.DONE:
		return
	phase = Phase.DONE
	result = _rewards()
	finished.emit(result)


# ------------------------------------------------------------------ venue

func _build_venue() -> void:
	if venue:
		venue.queue_free()
		venue = null
	finish_order.clear()
	out_order.clear()
	_lights_n = -2
	clock = 0.0
	var kind := str(ROUNDS[round_i]["kind"])
	var vs := seed_ * 31 + round_i * 977
	# Floodlights after dark (edge strips and a little self-light on the decks).
	TourneyKit.glow_amount = {"sunset": 0.0, "dusk": 0.55, "night": 1.0}[sky]
	if kind == "race":
		var rc := TourneyRace.new()
		rc.build(vs)
		venue = rc
		add_child(rc)
		# Centre the course over the site.
		var mid: Vector3 = rc.segs[rc.segs.size() / 2].xf.origin
		rc.global_position = site - Vector3(mid.x, 0.0, mid.z)
	else:
		var sv := TourneySurvival.new()
		sv.build(vs, variants[0] if round_i == 1 else variants[1], round_i == 2)
		venue = sv
		add_child(sv)
		sv.global_position = site
	var e := {"type": "round", "round": round_i, "kind": kind, "venue": venue_title(), "seed": vs}
	if venue is TourneyRace:
		e["segs"] = (venue as TourneyRace).segs.map(func(sg): return "%s/%.0f" % [sg.kind, sg.length])
		e["total"] = (venue as TourneyRace).total
	_log(e)


func _place_field() -> void:
	var ent := entrants()
	var slots: Array = venue.start_slots(ent.size())
	# Random grid order (seeded).
	var order := range(ent.size())
	for i in order.size():
		var j := rng.randi_range(i, order.size() - 1)
		var tmp = order[i]
		order[i] = order[j]
		order[j] = tmp
	for i in ent.size():
		var rc: Racer = ent[i]
		if rc.parked:
			_unpark(rc)
		rc.seg = 0
		rc.s = 0.0
		rc.best_s = 0.0
		rc.stall_s = -INF
		rc.cp = 0
		rc.stall_t = 0.0
		rc.out_t = 0.0
		rc.finish_t = -1.0
		rc.car.repair_full()
		rc.car.last_hit_by = null
		rc.car.place(slots[order[i]])
		Arena._hold(rc.car)
		if rc.ctl is BotCtl:
			(rc.ctl as BotCtl)._target = Vector3.INF
	spectating = null
	if me.state != "out" and cam:
		cam.set_target(me.car, true)


# ------------------------------------------------------------------ camera

func _follow(c: Car) -> void:
	if cam == null or c == null:
		return
	cam.chase()
	cam.set_target(c, false)


func _intro_camera() -> void:
	if cam == null:
		return
	var keys: Array = []
	if venue is TourneyRace:
		# Down the course from the finish to the grid, high then low.
		var rc := venue as TourneyRace
		var n := rc.segs.size()
		var pts: Array = []
		for k in [n - 1, int(n * 0.75), int(n * 0.5), int(n * 0.25), 0]:
			pts.append(rc.to_world(k, Vector3(0.0, 0.0, -(rc.segs[k] as TourneyRace.Seg).length * 0.5)))
		for i in pts.size():
			var p: Vector3 = pts[i]
			var nxt: Vector3 = pts[mini(i + 1, pts.size() - 1)]
			var back := (p - nxt)
			back.y = 0.0
			back = back.normalized() if back.length() > 0.1 else Vector3.BACK
			var side := back.cross(Vector3.UP)
			var h := lerpf(70.0, 18.0, float(i) / (pts.size() - 1))
			keys.append([p + back * 30.0 + side * 24.0 + Vector3.UP * h, nxt if i < pts.size() - 1 else p, INTRO_T * i / (pts.size() - 1)])
		# End behind our car (or the grid).
		var cn: Node3D = me.car if me.state == "in" else (rc.segs[0] as TourneyRace.Seg).root
		var cp: Vector3 = cn.global_position
		var fwd := -cn.global_basis.z
		keys.append([cp - fwd * 9.0 + Vector3.UP * 3.5, cp + fwd * 20.0, INTRO_T + 0.6])
	else:
		var sv := venue as TourneySurvival
		var c0 := sv.global_position
		for i in 5:
			var a := TAU * i / 5.0 * 0.6 + 0.4
			var r := lerpf(80.0, 48.0, i / 4.0)
			keys.append([c0 + Vector3(cos(a) * r, lerpf(55.0, 24.0, i / 4.0), sin(a) * r), c0 + Vector3.DOWN * 6.0, INTRO_T * i / 4.0])
	cam.rail(keys)


## Tests / captures: jump to round r, the field cut at random (we go through).
func debug_skip_to(r: int) -> void:
	while round_i < mini(r, ROUNDS.size() - 1):
		var ent := entrants()
		ent.erase(me)
		for i in ent.size():
			var j := rng.randi_range(i, ent.size() - 1)
			var tmp = ent[i]
			ent[i] = ent[j]
			ent[j] = tmp
		var k := keep() - 1
		for i in ent.size():
			var rc: Racer = ent[i]
			if i >= k:
				rc.state = "out"
				rc.place = entrants().size()
				_park(rc)
			else:
				rc.rounds += 1
		me.rounds += 1
		round_i += 1
	_build_venue()
	_place_field()


## Out and done watching: the rest is decided and the results come up.
func forfeit() -> void:
	if phase == Phase.DONE:
		return
	_simulate_rest()
	_finish()


## Cycles who the camera follows once we're out or through.
func spectate(step: int) -> void:
	_spectate_next(step)


func _spectate_next(step: int) -> void:
	var pool := live()
	if pool.is_empty():
		pool = racers.filter(func(rc: Racer): return not rc.parked and rc.state != "out" and is_instance_valid(rc.car))
	if pool.is_empty():
		return
	var i := pool.find(spectating)
	i = (i + step) % pool.size() if i >= 0 else 0
	if i < 0:
		i += pool.size()
	spectating = pool[i]
	_follow(spectating.car)


# ------------------------------------------------------------------ sky

func _override_sky() -> void:
	if atmosphere == null or not _atmo_saved.is_empty():
		return
	_atmo_saved = {"live": atmosphere.live, "hour": atmosphere.hour, "weather": atmosphere.weather}
	atmosphere.live = false
	atmosphere.hour = float(SKIES[sky]["hour"])
	atmosphere.set_weather("clear", true)


func _restore_sky() -> void:
	if atmosphere == null or _atmo_saved.is_empty():
		return
	atmosphere.live = bool(_atmo_saved["live"])
	atmosphere.hour = float(_atmo_saved["hour"])
	atmosphere.set_weather(str(_atmo_saved["weather"]), true)
	_atmo_saved = {}


# ------------------------------------------------------------------ contact

## Rivals shove like the player does (so bots can knock each other, and
## you, off the edge).
func _on_impact(strength: float, _at: Vector3, _n: Vector3, other: Object, rc: Racer) -> void:
	if phase != Phase.RUNNING or not (other is Car):
		return
	var me_c := rc.car
	var oc := other as Car
	me_c.set_meta("hit_t", clock)
	var pv := me_c.vel_before()
	var to := oc.global_position - me_c.global_position
	to.y = 0.0
	if to.length() < 0.1:
		return
	to = to.normalized()
	var closing := pv.dot(to) - oc.vel_before().dot(to)
	if closing < 5.0 or strength < 3.0:
		return
	oc.last_hit_by = me_c
	oc.set_meta("hit_t", clock)
	var rough := 0.5
	if rc.ctl is BotCtl:
		rough = float((rc.ctl as BotCtl).who.get("rough", 0.5))
	var weight := clampf(me_c.mass / maxf(oc.mass, 1.0), 0.6, 1.5) * float(me_c.spec.get("ram", 1.0)) * lerpf(0.8, 1.15, rough)
	var k := clampf((closing - 5.0) / 22.0, 0.0, 1.0)
	oc.linear_velocity += to * closing * (0.16 + 0.14 * k) * weight + Vector3.UP * (0.6 + 1.6 * k)
	oc.angular_velocity += Vector3(0.0, signf(pv.cross(to).y + 0.001) * (0.5 + 1.2 * k) * weight, 0.0)


# ------------------------------------------------------------------ log

func _log(e: Dictionary) -> void:
	e["clock"] = snappedf(clock, 0.01)
	e["phase"] = phase
	events.append(e)
	logged.emit(e)


func _say(text: String, col: Color) -> void:
	feed.push_front([text, col, 0.0])
	if feed.size() > 5:
		feed.pop_back()


# ------------------------------------------------------------------ rewards

## Profile stats, tournament XP / level, cash and game XP for the player.
func _rewards() -> Dictionary:
	var prof := TourneyRoster.player_profile(SaveData)
	var won := champion == me
	var reached := me.rounds + (1 if won else 0)       # 0..3 rounds cleared (3 = won)
	var place := 1 if won else maxi(me.place, 1)
	var xp := 120 + me.rounds * 260 + me.kos * 60 + (900 if won else 0)
	var lvl0 := TourneyRoster.level_for(int(prof.get("xp", 0)))
	prof["xp"] = int(prof.get("xp", 0)) + xp
	var lvl1 := TourneyRoster.level_for(int(prof["xp"]))
	prof["played"] = int(prof.get("played", 0)) + 1
	prof["wins"] = int(prof.get("wins", 0)) + (1 if won else 0)
	prof["finals"] = int(prof.get("finals", 0)) + (1 if me.rounds >= 2 else 0)
	prof["rounds"] = int(prof.get("rounds", 0)) + mini(round_i + 1, 3)
	prof["qualified"] = int(prof.get("qualified", 0)) + me.rounds
	prof["falls"] = int(prof.get("falls", 0)) + me.falls
	prof["knockouts"] = int(prof.get("knockouts", 0)) + me.kos
	var records: Array = []
	if reached > int(prof.get("best", 0)):
		prof["best"] = reached
		if int(prof["played"]) > 1:
			records.append("best_round")
	prof["streak"] = int(prof.get("streak", 0)) + 1 if won else 0
	if place < int(prof.get("best_place", 99)):
		prof["best_place"] = place
	SaveData.data["tourney"] = prof
	var cash := 150 + me.rounds * 250 + me.kos * 40 + (1500 if won else 0)
	return {"won": won, "place": place, "rounds": me.rounds, "reached": reached, "falls": me.falls, "knockouts": me.kos,
		"tourney_xp": xp, "level_before": lvl0, "level": lvl1, "cash": cash, "records": records,
		"champion": champion.label() if champion else "", "champion_car": str(champion.info.get("car", "")) if champion else "",
		"sky": sky, "round_name": str(ROUNDS[round_i]["name"]), "venue": venue_title(), "seed": seed_}
