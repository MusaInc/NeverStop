extends Node
## FrameGovernor (perf pass 2026-12-11): each kind of pressure gets its own
## answer – GPU-bound lowers the render scale a rung, CPU-bound locks a
## steady 30 (resolution can't help a busy CPU), headroom unlocks, and a 60
## that fails again soon after is retried later each time.

func _gov() -> FrameGovernor:
	var g := FrameGovernor.new()
	g.enabled = false   # (driven by hand below, not by _process)
	add_child(g)
	g._cap = 1.0
	g.rung = 0
	g.scale = 1.0
	g.msaa_pref = Viewport.MSAA_DISABLED
	g.msaa = Viewport.MSAA_DISABLED
	g._since_change = 99.0
	return g


## Feeds `secs` of half-second windows with these p85 timings (ms).
func _feed(g: FrameGovernor, secs: float, frame: float, cpu: float, gpu: float) -> void:
	var n := int(secs / FrameGovernor.WINDOW)
	for i in n:
		g._clock += FrameGovernor.WINDOW
		g._since_change += FrameGovernor.WINDOW
		g._decide(FrameGovernor.WINDOW, frame, cpu, gpu, gpu > 0.0)


func test_governor_answers_each_pressure(t) -> void:
	var fps0 := Engine.max_fps
	var vs0 := get_viewport().scaling_3d_scale
	Engine.max_fps = 60
	# GPU-bound: frames late, the GPU over budget, the CPU clear.
	var g := _gov()
	_feed(g, 2.0, 21.0, 8.0, 19.0)
	t.check(g.rung == 1 and not g.pacing_locked, "GPU-bound: one rung down (rung %d, locked %s)" % [g.rung, g.pacing_locked])
	_feed(g, 1.0, 21.0, 8.0, 19.0)
	t.check(g.rung == 1, "no second change inside MIN_GAP")
	# Recovers with clear GPU headroom.
	_feed(g, 14.0, 15.0, 8.0, 7.0)
	t.check(g.rung == 0, "GPU headroom: back up to full scale")
	g.queue_free()
	# CPU-bound: the resolution is left alone, the frame rate locks to 30.
	g = _gov()
	_feed(g, 7.0, 21.0, 16.0, 7.0)
	t.check(g.pacing_locked and g.lock_reason == "cpu" and g.rung == 0, "CPU-bound: steady 30, scale untouched (locked %s, reason %s, rung %d)" % [g.pacing_locked, g.lock_reason, g.rung])
	t.check(Engine.max_fps == 30, "locked at 30 fps")
	# Headroom at 30 for UNLOCK_AFTER: tries 60 again.
	_feed(g, FrameGovernor.UNLOCK_AFTER + 1.0, 33.3, 6.0, 6.0)
	t.check(not g.pacing_locked and Engine.max_fps == 60, "headroom: back to 60")
	# Fails again at once: locked again, and the next retry waits longer.
	_feed(g, 7.0, 21.0, 16.0, 7.0)
	t.check(g.pacing_locked and g._unlock_wait > FrameGovernor.UNLOCK_AFTER, "a 60 that fails again is retried later (wait %.0f s)" % g._unlock_wait)
	g.queue_free()
	# With 4x MSAA: MSAA goes to 2x before any resolution step, off only at
	# the lowest rung, and comes back in reverse.
	var aa0 := get_viewport().msaa_3d
	g = _gov()
	g.msaa_pref = Viewport.MSAA_4X
	g.msaa = Viewport.MSAA_4X
	_feed(g, 2.0, 21.0, 8.0, 19.0)
	t.check(g.msaa == Viewport.MSAA_2X and g.rung == 0, "GPU-bound with 4x: MSAA to 2x first (msaa %d, rung %d)" % [g.msaa, g.rung])
	var floor_hit := false
	for i in 8:
		_feed(g, FrameGovernor.MIN_GAP + 2.0, 21.0, 8.0, 19.0)
		if g.rung == FrameGovernor.RUNGS.size() - 1 and g.msaa == Viewport.MSAA_DISABLED and not g.pacing_locked:
			floor_hit = true
	t.check(floor_hit, "lowest rung, then MSAA off, before a 30 fps lock")
	t.check(g.pacing_locked, "nothing left to lower: steady 30")
	g._lock(false, "")
	_feed(g, 120.0, 15.0, 8.0, 7.0)
	t.check(g.rung == 0 and g.msaa == Viewport.MSAA_4X, "headroom: everything restored (msaa %d, rung %d)" % [g.msaa, g.rung])
	g.queue_free()
	get_viewport().msaa_3d = aa0
	Engine.max_fps = fps0
	get_viewport().scaling_3d_scale = vs0
