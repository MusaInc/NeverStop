class_name AudioDirector
extends Node
## The whole mix.
##  * Player engine: two loops (low / high firing) per engine type, pitch
##    and crossfade from rpm, louder under throttle; a gear-change clunk.
##  * Tyres (squeal + scrub from wheel slip), wind (speed), metal scrape.
##  * Police: real 3-D sirens on the nearest few units (wail / yelp, with
##    doppler), their engines on the nearest two, the helicopter's rotor.
##    The siren pool is capped so a 30-car pursuit is a wall of sound, not
##    distortion.
##  * One-shots: crashes (heavy/light by impact), glass, landings, tyre pop,
##    nitro, chimes for score events, the BUSTED sting. 3-D one-shots for
##    crashes between other cars near the camera.
##  * Ear pass (2026-12-11): sirens are rounder and quieter, muffled with
##    distance (attenuation filter), and ease down by up to 6 dB over a
##    long chase (`_siren_fatigue`) so they stay information, not noise;
##    a new or much closer unit brings them back up. Squeal/scrape capped
##    lower, and a gentle EQ on the SFX bus trims 3-10 kHz glare.
##  * Music: a pulse bed and an intensity stem crossfaded by heat.
##  * Next-gen pass (2026-12-04): a torque-cut dip on every upshift, a rough
##    wavering note as the engine takes damage or boils, tyre hiss on wet
##    roads, and a reverb send that opens under viaducts, the expressway
##    and between tall buildings (one upward ray, 5 times a second).
## Buses: Music, SFX (Settings volumes) and Room (reverb, fed from SFX by
## the engine/tyre layer), a limiter on Master.

const DIR := "res://assets/audio/"
const ENGINE_OF := {"kestrel": "i4", "marlin": "v6", "brute": "v8", "vanta": "f6", "halcyon": "v10", "warden": "diesel",
	"police_patrol": "v6", "police_interceptor": "f6", "police_heavy": "diesel"}
const SIRENS := 4
const SHOTS_3D := 8

var game: Node
var player: Car
var director: PursuitDirector
var _streams := {}
var _eng_lo: AudioStreamPlayer
var _eng_hi: AudioStreamPlayer
var _eng_kind := ""
var _loops := {}
var _sirens: Array[AudioStreamPlayer3D] = []
var _siren_owner: Array = []
var _police_eng: Array[AudioStreamPlayer3D] = []
var _shots3d: Array[AudioStreamPlayer3D] = []
var _shot_i := 0
var _pool: Array[AudioStreamPlayer] = []
var _pool_i := 0
var _heli: AudioStreamPlayer3D
var _gear := 1
var _nitro_was := false
var _music_bed: AudioStreamPlayer
var _music_int: AudioStreamPlayer
var _music_peak: AudioStreamPlayer
var _music_menu: AudioStreamPlayer
var _intensity := 0.0
var _peak := 0.0
var _menu_mix := 1.0
var menu_mode := true
var _shift_dip := 0.0          # 0..1, eased out after an upshift
var _t := 0.0
var _room := 0.0               # 0 open sky .. 1 enclosed (under a deck / canyon)
var _room_t := 0.0
var _room_fx: AudioEffectReverb
var _ray := PhysicsRayQueryParameters3D.new()
var _siren_fatigue := 0.0      # seconds of continuous sirens (capped)
var _siren_quiet := 0.0        # seconds with no siren playing
var _siren_near := 1e9         # nearest unit's distance last frame


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_buses()
	_eng_lo = _player("SFX")
	_eng_hi = _player("SFX")
	for k in ["tyre_squeal", "tyre_scrub", "wind", "scrape", "city_ambience"]:
		var p := _player("SFX")
		p.stream = _loop(k)
		p.volume_db = -80.0
		p.play()
		_loops[k] = p
	# Wet roads: the scrub loop pitched up into a hiss.
	var wh := _player("SFX")
	wh.stream = _loop("tyre_scrub")
	wh.volume_db = -80.0
	wh.play()
	_loops["wet_hiss"] = wh
	# The engine also feeds the Room bus (reverb) so it rings under decks.
	_eng_lo.bus = "Room"
	_eng_hi.bus = "Room"
	for i in 10:
		_pool.append(_player("SFX"))
	for i in SIRENS:
		var s := AudioStreamPlayer3D.new()
		s.bus = "SFX"
		s.stream = _loop("siren_wail" if i % 2 == 0 else "siren_yelp")
		s.unit_size = 16.0
		s.max_distance = 380.0
		s.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_PHYSICS_STEP
		s.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
		# Distant sirens lose their edge, like they do across a real city.
		s.attenuation_filter_cutoff_hz = 2600.0
		s.attenuation_filter_db = -18.0
		s.volume_db = -10.0
		add_child(s)
		_sirens.append(s)
		_siren_owner.append(null)
	for i in 2:
		var e := AudioStreamPlayer3D.new()
		e.bus = "SFX"
		e.unit_size = 10.0
		e.max_distance = 160.0
		e.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_PHYSICS_STEP
		add_child(e)
		_police_eng.append(e)
	for i in SHOTS_3D:
		var s3 := AudioStreamPlayer3D.new()
		s3.bus = "SFX"
		s3.unit_size = 14.0
		s3.max_distance = 220.0
		add_child(s3)
		_shots3d.append(s3)
	_heli = AudioStreamPlayer3D.new()
	_heli.bus = "SFX"
	_heli.stream = _loop("heli_rotor")
	_heli.unit_size = 45.0
	_heli.max_distance = 500.0
	add_child(_heli)
	_music_bed = _player("Music")
	_music_bed.stream = _loop("music_bed")
	_music_int = _player("Music")
	_music_int.stream = _loop("music_intense")
	_music_peak = _player("Music")
	_music_peak.stream = _loop("music_peak")
	_music_menu = _player("Music")
	_music_menu.stream = _loop("music_menu")
	# The chase stems share one tempo and length: started together they
	# stay locked; the menu theme crossfades with them.
	_music_bed.play()
	_music_int.play()
	_music_peak.play()
	_music_menu.play()
	_music_int.volume_db = -80.0
	_music_peak.volume_db = -80.0
	Settings.changed.connect(_volumes)
	_volumes()


func _buses() -> void:
	if AudioServer.get_bus_index("Music") < 0:
		for name in ["Music", "SFX"]:
			AudioServer.add_bus()
			var i := AudioServer.bus_count - 1
			AudioServer.set_bus_name(i, name)
			AudioServer.set_bus_send(i, "Master")
		var lim := AudioEffectHardLimiter.new()
		lim.ceiling_db = -0.5
		AudioServer.add_bus_effect(0, lim)
		var comp := AudioEffectCompressor.new()
		comp.threshold = -14.0
		comp.ratio = 3.0
		AudioServer.add_bus_effect(AudioServer.get_bus_index("SFX"), comp)
		# Ear-friendly top: a little off the presence and air bands.
		var eq := AudioEffectEQ6.new()
		eq.set_band_gain_db(4, -3.0)   # 3.2 kHz
		eq.set_band_gain_db(5, -2.0)   # 10 kHz
		AudioServer.add_bus_effect(AudioServer.get_bus_index("SFX"), eq)
	if AudioServer.get_bus_index("Room") < 0:
		AudioServer.add_bus()
		var ri := AudioServer.bus_count - 1
		AudioServer.set_bus_name(ri, "Room")
		AudioServer.set_bus_send(ri, "SFX")
		var rv := AudioEffectReverb.new()
		rv.room_size = 0.55
		rv.damping = 0.55
		rv.spread = 0.8
		rv.dry = 1.0
		rv.wet = 0.0
		rv.predelay_msec = 35.0
		AudioServer.add_bus_effect(ri, rv)
	var room_i := AudioServer.get_bus_index("Room")
	_room_fx = AudioServer.get_bus_effect(room_i, 0) as AudioEffectReverb


func _volumes() -> void:
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index("Music"), linear_to_db(maxf(Settings.music_volume, 0.0001)))
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index("SFX"), linear_to_db(maxf(Settings.sfx_volume, 0.0001)))


func _player(bus: String) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.bus = bus
	add_child(p)
	return p


func _stream(name: String) -> AudioStream:
	if _streams.has(name):
		return _streams[name]
	var path := DIR + name + ".wav"
	var s: AudioStream = load(path) if ResourceLoader.exists(path) else null
	_streams[name] = s
	return s


func _loop(name: String) -> AudioStream:
	# Cached: the police engines ask every frame, and a fresh copy each time
	# both churned memory and (stream != want) restarted their playback.
	var key := name + "#loop"
	if _streams.has(key):
		return _streams[key]
	var s := _stream(name)
	if s is AudioStreamWAV:
		var w := (s as AudioStreamWAV).duplicate() as AudioStreamWAV
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = int(w.get_length() * w.mix_rate)
		_streams[name + "#loop"] = w
		return w
	return s


func attach(p_game: Node, p_player: Car, p_director: PursuitDirector) -> void:
	game = p_game
	director = p_director
	set_player(p_player)
	director.busted.connect(func(): play("busted", 0.0))
	director.spiked.connect(func(): play("tyre_pop", 0.0))
	director.unit_wrecked.connect(func(u: PoliceUnit, _b):
		if u.car:
			play_at("crash_heavy_%d" % (randi() % 3), u.car.global_position, 4.0))
	director.roadblock_escaped.connect(func(): play("chime", -2.0, 1.2))


func set_player(p: Car) -> void:
	player = p
	var kind: String = ENGINE_OF.get(str(p.spec.get("id", "kestrel")), str(p.spec.get("engine_sound", "v6")))
	if kind != _eng_kind:
		_eng_kind = kind
		_eng_lo.stream = _loop("engine_%s_low" % kind)
		_eng_hi.stream = _loop("engine_%s_high" % kind)
		_eng_lo.play()
		_eng_hi.play()
	p.impact.connect(_on_player_impact)
	p.landed.connect(func(a, v): if a > 0.3: play("land", linear_to_db(clampf(v / 10.0, 0.3, 1.0))))


func _on_player_impact(strength: float, _at: Vector3, _n: Vector3, _other: Object) -> void:
	if strength > 12.0:
		play("crash_heavy_%d" % (randi() % 3), linear_to_db(clampf(strength / 30.0, 0.5, 1.0)), randf_range(0.9, 1.05))
		if strength > 20.0:
			play("glass", -6.0, randf_range(0.9, 1.1))
	elif strength > 3.0:
		play("crash_light_%d" % (randi() % 3), linear_to_db(clampf(strength / 12.0, 0.25, 1.0)), randf_range(0.9, 1.15))


func play(name: String, db := 0.0, pitch := 1.0) -> void:
	var s := _stream(name)
	if s == null:
		return
	var p := _pool[_pool_i]
	_pool_i = (_pool_i + 1) % _pool.size()
	p.stream = s
	p.volume_db = db
	p.pitch_scale = pitch
	p.play()


func play_at(name: String, at: Vector3, db := 0.0) -> void:
	var s := _stream(name)
	if s == null:
		return
	var p := _shots3d[_shot_i]
	_shot_i = (_shot_i + 1) % _shots3d.size()
	p.stream = s
	p.global_position = at
	p.volume_db = db
	p.pitch_scale = randf_range(0.9, 1.1)
	p.play()


func ui_click() -> void:
	play("ui_click", -4.0)


## Menu sounds (2026-12 identity): subtle, metallic, short.
func ui_whoosh() -> void:
	play("ui_whoosh", -6.0, randf_range(0.97, 1.03))


func ui_tick() -> void:
	play("ui_tick", -8.0, randf_range(0.96, 1.04))


func ui_confirm() -> void:
	play("ui_confirm", -3.0)


func ui_stamp() -> void:
	play("ui_stamp", -1.0)


func event_chime(points: int) -> void:
	play("chime", linear_to_db(clampf(points / 800.0, 0.25, 0.8)), 1.0 + randf() * 0.1)


func _process(dt: float) -> void:
	if player == null or not is_instance_valid(player):
		return
	var paused := get_tree().paused
	var k := 1.0 - exp(-10.0 * dt)
	_t += dt
	# Engine.
	var rpm := player.rpm
	var thr := player.throttle
	var hi_mix := smoothstep(0.35, 0.85, rpm)
	var base := lerpf(-9.0, -2.0, thr) if not paused else -40.0
	# Upshift: the torque cut – a short dip in level and pitch, then back on.
	_shift_dip = move_toward(_shift_dip, 0.0, dt * 7.0)
	base -= 7.0 * _shift_dip
	# A hurt engine runs rough: an uneven waver in pitch that grows with the
	# damage, worst when it boils.
	var hurt := clampf((1.0 - player.engine) * 1.4 + (0.6 if player.overheated else 0.0) + (1.0 - player.health) * 0.35, 0.0, 1.0)
	var rough := 1.0 + hurt * (0.022 * sin(_t * 23.0) + 0.014 * sin(_t * 61.0 + 1.3))
	var dip_p := 1.0 - 0.06 * _shift_dip
	_eng_lo.pitch_scale = (lerpf(0.75, 2.2, rpm) if rpm < 0.7 else lerpf(1.9, 2.4, (rpm - 0.7) / 0.3)) * rough * dip_p
	_eng_hi.pitch_scale = lerpf(0.45, 1.05, rpm) * rough * dip_p
	_eng_lo.volume_db = lerpf(_eng_lo.volume_db, base + linear_to_db(maxf(1.0 - hi_mix, 0.02)), k)
	_eng_hi.volume_db = lerpf(_eng_hi.volume_db, base + linear_to_db(maxf(hi_mix, 0.02)), k)
	if player.gear != _gear:
		if player.gear > _gear and thr > 0.5:
			play("gear", -8.0, randf_range(0.95, 1.05))
			_shift_dip = 1.0
		_gear = player.gear
	_update_room(dt)
	if player.nitro and player.nitro_amount > 0.0 and not _nitro_was and float(player.spec.get("nitro", 0.0)) > 0.0:
		play("nitro", -3.0)
	_nitro_was = player.nitro
	# Tyres, wind, scrape.
	var slip := 0.0
	for i in 4:
		slip = maxf(slip, player.wheel_slip[i])
	var sp := player.speed
	_set_loop("tyre_squeal", -80.0 if paused or slip < 0.25 or sp < 6.0 else lerpf(-22.0, -9.0, slip), k, lerpf(0.9, 1.1, clampf(sp / 50.0, 0.0, 1.0)))
	_set_loop("tyre_scrub", -80.0 if paused or slip < 0.15 else lerpf(-24.0, -10.0, slip), k)
	_set_loop("wind", -80.0 if paused else lerpf(-40.0, -6.0, clampf(sp / 60.0, 0.0, 1.0)), k, lerpf(0.8, 1.3, clampf(sp / 60.0, 0.0, 1.0)))
	_set_loop("scrape", -80.0 if paused or player.scraping < 0.1 or sp < 3.0 else lerpf(-20.0, -9.0, player.scraping), k * 2.0)
	var wet := clampf(CarVisual.visible_wetness, 0.0, 1.0)
	_set_loop("wet_hiss", -80.0 if paused or wet < 0.05 or sp < 2.0 else lerpf(-34.0, -13.0, clampf(sp / 40.0, 0.0, 1.0)) + linear_to_db(wet),
		k, lerpf(1.35, 1.9, clampf(sp / 50.0, 0.0, 1.0)))
	_set_loop("city_ambience", -14.0 if not paused else -30.0, k)
	_police_audio(dt)
	# Music: heat drives the intensity stem.
	var heat: int = director.level() if director and director.active else 1
	var want := 0.0 if menu_mode else clampf((heat - 1) / 3.0, 0.0, 1.0)
	if director and director.busted_flag:
		want = 0.0
	_intensity = move_toward(_intensity, want, dt * 0.25)
	_music_int.volume_db = linear_to_db(maxf(_intensity, 0.0001))
	# Peak layer from heat 5 up (the whole city after you).
	var want_peak := 0.0 if menu_mode or (director and director.busted_flag) else clampf((heat - 4) / 2.0, 0.0, 1.0)
	_peak = move_toward(_peak, want_peak, dt * 0.2)
	_music_peak.volume_db = linear_to_db(maxf(_peak * 0.9, 0.0001))
	# Menu theme in the menus, chase bed in a chase.
	_menu_mix = move_toward(_menu_mix, 1.0 if menu_mode else 0.0, dt * 0.6)
	_music_menu.volume_db = linear_to_db(maxf(_menu_mix, 0.0001))
	_music_bed.volume_db = linear_to_db(maxf(1.0 - _menu_mix, 0.0001)) - 3.0


func _set_loop(name: String, db: float, k: float, pitch := 1.0) -> void:
	var p: AudioStreamPlayer = _loops[name]
	p.volume_db = lerpf(p.volume_db, db, clampf(k, 0.0, 1.0))
	p.pitch_scale = pitch


func _police_audio(dt := 0.016) -> void:
	if director == null:
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var cp := cam.global_position
	# Nearest sirens (physical cars only; virtual units are silent until close).
	var cars: Array = []
	for u in director.units:
		if u.car and u.alive():
			cars.append(u.car)
	cars.sort_custom(func(a, b): return a.global_position.distance_squared_to(cp) < b.global_position.distance_squared_to(cp))
	# Siren fatigue: after a while the ear has the message, so the sirens
	# settle up to 6 dB lower. A unit arriving much closer resets it, and a
	# few seconds of quiet clears it.
	var near := 1e9 if cars.is_empty() else (cars[0] as Car).global_position.distance_to(cp)
	if cars.is_empty():
		_siren_quiet += dt
		if _siren_quiet > 4.0:
			_siren_fatigue = 0.0
	else:
		_siren_quiet = 0.0
		if near < 25.0 and _siren_near > 60.0:
			_siren_fatigue = minf(_siren_fatigue, 6.0)
		_siren_fatigue = minf(_siren_fatigue + dt, 40.0)
	_siren_near = near
	var settle := -6.0 * smoothstep(8.0, 40.0, _siren_fatigue)
	for i in SIRENS:
		var s := _sirens[i]
		if i < cars.size():
			var c: Car = cars[i]
			s.global_position = c.global_position + Vector3.UP * 1.5
			if not s.playing:
				s.play(randf() * 3.0)
			# More units: each one a little quieter (keeps the mix clean).
			s.volume_db = -9.0 - i * 3.5 + settle
			if i < 3:
				(c.visual as CarVisual).set_beacon_lights(true)
		elif s.playing:
			s.stop()
	for i in 2:
		var e := _police_eng[i]
		if i < cars.size():
			var c2: Car = cars[i]
			var kind: String = ENGINE_OF.get(str(c2.spec["id"]), str(c2.spec.get("engine_sound", "v6")))
			var want: AudioStream = _loop("engine_%s_low" % kind)
			if e.stream != want:
				e.stream = want
			e.global_position = c2.global_position
			e.pitch_scale = lerpf(0.8, 2.1, c2.rpm)
			e.volume_db = -6.0
			if not e.playing:
				e.play()
		elif e.playing:
			e.stop()
	for i in range(3, cars.size()):
		(cars[i].visual as CarVisual).set_beacon_lights(false)
	if director.heli:
		_heli.global_position = director.heli.global_position
		if not _heli.playing:
			_heli.play()
	elif _heli.playing:
		_heli.stop()


## Enclosure: is there a deck, viaduct or overhang right above the car, or
## are we in a canyon of tall buildings? Feeds the Room reverb's wet level.
func _update_room(dt: float) -> void:
	_room_t -= dt
	if _room_t <= 0.0 and player.is_inside_tree():
		_room_t = 0.2
		var space := player.get_world_3d().direct_space_state
		var p := player.global_position + Vector3.UP * 2.2
		var want := 0.0
		_ray.from = p
		_ray.to = p + Vector3.UP * 22.0
		_ray.collision_mask = 1 | 2 | 8   # world, buildings, street decks
		_ray.exclude = [player.get_rid()]
		var hit := space.intersect_ray(_ray)
		if not hit.is_empty():
			want = lerpf(1.0, 0.55, clampf((float(hit["position"].y) - p.y) / 22.0, 0.0, 1.0))
		else:
			# Walls close on both sides: a street canyon rings a little.
			var walls := 0
			for side: Vector3 in [player.global_basis.x, -player.global_basis.x]:
				_ray.to = p + side * 18.0
				if not space.intersect_ray(_ray).is_empty():
					walls += 1
			want = 0.3 if walls == 2 else 0.0
		_room = want if _room_fx == null else _room
		if _room_fx:
			_room = lerpf(_room, want, 0.5)
	if _room_fx:
		_room_fx.wet = lerpf(_room_fx.wet, 0.32 * _room, 1.0 - exp(-4.0 * dt))
