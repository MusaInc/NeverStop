class_name FrameGovernor
extends Node
## Adaptive performance: keeps frame pacing steady on slower, hot or
## memory-tight devices by answering each kind of pressure with the right
## lever, in this order of preference:
##   GPU pressure    -> first 4x MSAA down to 2x (edges barely change, the
##                      multisample load halves), then the 3D render scale
##                      in a few coarse rungs (each change reallocates render
##                      buffers, so few and rare), and at the lowest rung MSAA
##                      off; the HUD always stays at native resolution.
##                      Recovery runs the same steps in reverse.
##   CPU pressure    -> a steady 30 fps (resolution can't help a busy CPU;
##                      a locked 30 beats a ragged 40-55).
##   GPU at its floor-> also a steady 30 (and the scale comes back up a rung,
##                      as a 33 ms frame has twice the GPU budget).
##   Memory pressure -> caches trimmed (vehicle mesh/dent caches, the city's
##                      retired-chunk cache); also on the OS memory warning.
##   Thermal         -> no engine API: a throttling phone shows up as rising
##                      CPU / GPU times and is handled by the channels above.
## Every decision uses the 85th percentile of a half-second window of frames
## (not one sample), ignores the seconds after a resume, a pause or its own
## change, and needs pressure to persist before acting. (Rewritten in the
## 2026-12-11 performance pass; first ported from CitySwing.)

const WINDOW := 0.5            # s per sample window
const GRACE := 3.0             # s ignored after a resume / unpause / change
const DOWN_AFTER := 1.5        # s of GPU pressure before a rung down
const UP_AFTER := 6.0          # s of clear GPU headroom before a rung up
const MIN_GAP := 4.0           # s between scale changes
const RUNGS := [1.0, 0.86, 0.74, 0.62]   # fractions of the preset's cap
const ABS_FLOOR := 0.42        # never below 42% of native
const LOCK_AFTER := 6.0        # s behind (CPU-bound, or GPU at its floor) -> 30
const UNLOCK_AFTER := 20.0     # s of clear headroom at 30 before trying 60
const MEM_EVERY := 2.0         # s between memory checks
const MEM_TRIM := 0.78         # of the device budget: trim caches
const MEM_TRIM_GAP := 20.0     # s between trims

var enabled := true
var _fullres := "--fullres" in OS.get_cmdline_user_args()
var scale := 1.0
var rung := 0
var _cap := 1.0
## MSAA: what the preset / look asked for, and what is applied now.
var msaa_pref: int = Viewport.MSAA_DISABLED
var msaa: int = Viewport.MSAA_DISABLED
var _vp_rid: RID
var _last_us := 0
var _grace := GRACE
var _since_change := 99.0
var _gpu_hot_t := 0.0
var _gpu_cool_t := 0.0
var _frame_s := PackedFloat32Array()
var _cpu_s := PackedFloat32Array()
var _gpu_s := PackedFloat32Array()
var _acc := 0.0
## Pacing lock (30 fps) and why.
var pacing_locked := false
var lock_reason := ""
var _behind_t := 0.0
var _roomy_t := 0.0
var _unlock_wait := UNLOCK_AFTER
var _unlocked_at := -1.0       # clock when we last tried 60 again (backoff)
var _paused_cap := false
var _clock := 0.0
## Memory.
var memory_budget_mb := 0.0
var _mem_t := 0.0
var _trim_cool := 0.0
var trims := 0
## Last window, for the perf overlay and tests.
var last := {"frame": 0.0, "cpu": 0.0, "gpu": 0.0, "gpu_known": false, "mem_mb": 0.0}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var vp := get_viewport()
	_vp_rid = vp.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(_vp_rid, true)
	var settings := get_node_or_null("/root/Settings")
	if settings:
		settings.changed.connect(_reset)
	if OS.has_feature("mobile"):
		memory_budget_mb = float(DeviceProfile.classify().get("memory_budget_mb", 0.0))
	_reset()
	_last_us = Time.get_ticks_usec()


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_OS_MEMORY_WARNING:
			_trim_memory("os warning")
		NOTIFICATION_APPLICATION_RESUMED, NOTIFICATION_APPLICATION_FOCUS_IN:
			_grace = GRACE


func _reset() -> void:
	var settings := get_node_or_null("/root/Settings")
	_cap = settings.render_scale_cap() if settings else get_viewport().scaling_3d_scale
	rung = 0
	scale = _cap
	# (Settings.apply() set the viewport's MSAA just before emitting changed.)
	msaa_pref = get_viewport().msaa_3d if get_viewport() else Viewport.MSAA_DISABLED
	msaa = msaa_pref
	_since_change = 99.0
	_gpu_hot_t = 0.0
	_gpu_cool_t = 0.0
	pacing_locked = false
	lock_reason = ""
	_behind_t = 0.0
	_roomy_t = 0.0
	_unlock_wait = UNLOCK_AFTER
	_grace = GRACE
	_apply_fps()


func _target_fps() -> int:
	var settings := get_node_or_null("/root/Settings")
	return int(settings.preset()["fps"]) if settings else 60


func _apply_fps() -> void:
	var want := _target_fps()
	if pacing_locked or _paused_cap:
		want = mini(want, 30)
	if Engine.max_fps != want:
		Engine.max_fps = want
		_grace = maxf(_grace, 1.0)


func _floor_scale() -> float:
	return maxf(_cap * float(RUNGS[-1]), ABS_FLOOR)


func _rung_scale(i: int) -> float:
	return maxf(_cap * float(RUNGS[i]), ABS_FLOOR)


static func _p85(a: PackedFloat32Array) -> float:
	if a.is_empty():
		return 0.0
	var b := a.duplicate()
	b.sort()
	return b[mini(int(b.size() * 0.85), b.size() - 1)]


func _process(_dt: float) -> void:
	var now := Time.get_ticks_usec()
	var real_dt := (now - _last_us) / 1e6
	_last_us = now
	_clock += real_dt
	_memory(real_dt)
	var paused := get_tree().paused
	if paused != _paused_cap:
		_paused_cap = paused
		_apply_fps()
		_grace = GRACE
	if not enabled or paused or _fullres:
		_clear_window()
		return
	if real_dt > 0.25:
		# (A stall: loading, backgrounding, a breakpoint. Not a trend.)
		_grace = maxf(_grace, 1.0)
	if _grace > 0.0:
		_grace -= real_dt
		_clear_window()
		return
	# Per-frame samples: the frame interval, the main thread's own work
	# (scripts + physics, which is what a CPU-bound phone runs out of) and
	# the GPU's time for the last frame (0 where the driver doesn't say).
	_frame_s.append(real_dt * 1000.0)
	_cpu_s.append((Performance.get_monitor(Performance.TIME_PROCESS) + Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0)
	var g := RenderingServer.viewport_get_measured_render_time_gpu(_vp_rid)
	if g > 0.05:
		_gpu_s.append(g)
	_acc += real_dt
	_since_change += real_dt
	if _acc < WINDOW:
		return
	var frame_ms := _p85(_frame_s)
	var cpu_ms := _p85(_cpu_s)
	var gpu_known := _gpu_s.size() >= _frame_s.size() / 2
	var gpu_ms := _p85(_gpu_s) if gpu_known else 0.0
	var win := _acc
	_clear_window()
	last["frame"] = frame_ms
	last["cpu"] = cpu_ms
	last["gpu"] = gpu_ms
	last["gpu_known"] = gpu_known
	_decide(win, frame_ms, cpu_ms, gpu_ms, gpu_known)


func _clear_window() -> void:
	_frame_s.clear()
	_cpu_s.clear()
	_gpu_s.clear()
	_acc = 0.0


func _decide(win: float, frame_ms: float, cpu_ms: float, gpu_ms: float, gpu_known: bool) -> void:
	var fps := Engine.max_fps if Engine.max_fps > 0 else 60
	var budget := 1000.0 / float(fps)
	var behind := frame_ms > budget * 1.15
	var cpu_hot := cpu_ms > budget * 0.85
	# Without a GPU timer: behind with the CPU clear means the GPU.
	var gpu_hot := (gpu_ms > budget * 0.85) if gpu_known else (behind and not cpu_hot)
	var gpu_cool := (gpu_ms < budget * 0.62) if gpu_known else (not behind)
	# --- pacing: a steady 30 when 60 can't be held
	if _target_fps() >= 60:
		if not pacing_locked:
			var stuck := behind and (cpu_hot or _gpu_floor())
			_behind_t = _behind_t + win if stuck else 0.0
			if _behind_t >= LOCK_AFTER:
				# Tried 60 again a moment ago and it failed: wait longer next time.
				if _unlocked_at >= 0.0 and _clock - _unlocked_at < 12.0:
					_unlock_wait = minf(_unlock_wait * 2.0, 160.0)
				_lock(true, "cpu" if cpu_hot else "gpu")
				return
		else:
			# At 30 the frame interval says nothing; the work itself does.
			var fits := cpu_ms < 16.67 * 0.62 and (gpu_ms < 16.67 * 0.6 if gpu_known else true)
			_roomy_t = _roomy_t + win if fits else 0.0
			if _roomy_t >= _unlock_wait:
				_unlocked_at = _clock
				_lock(false, "")
				return
	# --- GPU: the render scale, one coarse rung at a time
	if gpu_hot and behind:
		_gpu_cool_t = 0.0
		_gpu_hot_t += win
		if _gpu_hot_t >= DOWN_AFTER and _since_change >= MIN_GAP and not _gpu_floor():
			_step_down()
			_gpu_hot_t = 0.0
		return
	_gpu_hot_t = 0.0
	_gpu_cool_t = _gpu_cool_t + win if gpu_cool else 0.0
	var wait := UP_AFTER if gpu_known else UP_AFTER * 2.0
	if _gpu_cool_t >= wait and _since_change >= MIN_GAP * 2.0 and (rung > 0 or msaa != msaa_pref):
		_gpu_cool_t = 0.0
		_step_up()


## Down: 4x -> 2x MSAA, then the scale rungs, then MSAA off at the lowest rung.
func _step_down() -> void:
	if msaa == Viewport.MSAA_4X:
		_set_msaa(Viewport.MSAA_2X)
	elif rung < RUNGS.size() - 1 and scale > _floor_scale() + 0.001:
		_set_rung(rung + 1)
	elif msaa != Viewport.MSAA_DISABLED:
		_set_msaa(Viewport.MSAA_DISABLED)


## Up: the same steps in reverse.
func _step_up() -> void:
	if msaa == Viewport.MSAA_DISABLED and msaa_pref != Viewport.MSAA_DISABLED:
		_set_msaa(mini(msaa_pref, Viewport.MSAA_2X))
	elif rung > 0:
		_set_rung(rung - 1)
	elif msaa != msaa_pref:
		_set_msaa(msaa_pref)


## Nothing left to lower on the GPU side.
func _gpu_floor() -> bool:
	return (rung == RUNGS.size() - 1 or scale <= _floor_scale() + 0.001) and msaa == Viewport.MSAA_DISABLED


func _set_msaa(m: int) -> void:
	msaa = m
	_since_change = 0.0
	_grace = maxf(_grace, 1.0)
	if is_inside_tree():
		get_viewport().msaa_3d = m as Viewport.MSAA


func _lock(on: bool, why: String) -> void:
	pacing_locked = on
	lock_reason = why
	_behind_t = 0.0
	_roomy_t = 0.0
	_apply_fps()
	_grace = GRACE


func _set_rung(i: int) -> void:
	rung = clampi(i, 0, RUNGS.size() - 1)
	var v := _rung_scale(rung)
	if absf(v - scale) < 0.001:
		return
	scale = v
	_since_change = 0.0
	_grace = maxf(_grace, 1.0)   # (the reallocation frame isn't a sample)
	get_viewport().scaling_3d_scale = v


# ---------------------------------------------------------------- memory
func _memory(dt: float) -> void:
	_trim_cool -= dt
	_mem_t -= dt
	if _mem_t > 0.0:
		return
	_mem_t = MEM_EVERY
	var used := (Performance.get_monitor(Performance.MEMORY_STATIC) + Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)) / 1048576.0
	last["mem_mb"] = used
	if memory_budget_mb > 0.0 and used > memory_budget_mb * MEM_TRIM:
		_trim_memory("budget")


## Frees what can be rebuilt: vehicle mesh / dent caches of bodies nobody is
## driving, and the city's cache of recently unloaded chunks.
func _trim_memory(why: String) -> void:
	if _trim_cool > 0.0:
		return
	_trim_cool = MEM_TRIM_GAP
	trims += 1
	var keep: Array = []
	for v in get_tree().root.find_children("*", "CarVisual", true, false):
		var c: Car = (v as CarVisual).car
		if c and c.spec.has("body"):
			keep.append(String(c.spec["body"]))
	for k in CarVisual.dent_pinned:
		keep.append(String(k))
	CarVisual.trim_caches(keep)
	VehicleTex.trim_unused(keep)
	for w in get_tree().root.find_children("*", "CityWorld", true, false):
		(w as CityWorld).evict_chunk_cache()
	print("FrameGovernor: memory trim (%s), %.0f MB" % [why, float(last["mem_mb"])])
