extends Node
## Showroom captures in the real game lighting: parks the given cars in a
## row on the bridge deck and photographs each one from a few angles.
##   tools/lineup.sh [ids] [angles]   (run via the main scene: --lineup=<ids> --lineup-out=<dir>)
## An id can carry Workshop mods and missing panels:
##   kestrel+ram2+plating3+spikes1+mines2~bumper_f~door_l
## and a crushed side with "!" (dents, as a crash would): marlin+ram2!front;
## "!front*" also wears that side's kit through (it hangs off its bolts)

var game: Node
var ids: Array = []
var out_dir := ""


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_run.call_deferred()


func _spec(full: String) -> Dictionary:
	full = full.split("!")[0]
	var id := full.split("~")[0].split("+")[0]
	var mods := {}
	for m in full.split("~")[0].split("+").slice(1):
		var key := m.rstrip("0123456789")
		mods[key] = int(m.substr(key.length())) if m.length() > key.length() else 1
		if key in ["caltrops", "mines"]:
			mods["rear"] = key
	if not mods.is_empty():
		return CarCatalog.spec(id, {}, mods)
	if id.begins_with("police_"):
		return CarCatalog.police_spec(id.trim_prefix("police_"))
	if id.begins_with("civ_"):
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(id)
		return CarCatalog.civ_spec(id, rng)
	return CarCatalog.spec(id)


func _run() -> void:
	for i in 20:
		await get_tree().process_frame
	var cars: Array = []
	var x0 := -140.0
	for i in ids.size():
		var id: String = ids[i]
		var s := _spec(id)
		var car := Car.new()
		car.setup(s, "player" if not id.begins_with("police") else "police")
		car.freeze = true
		game.add_child(car)
		var v := CarVisual.new()
		car.add_child(v)
		v.setup(car)
		car.visual = v
		v.enable_headlights()
		if id.begins_with("police"):
			v.set_siren(true)
		for w in 4:
			car.wheel_comp_visual[w] = 0.08
		car.global_transform = Transform3D(Basis(Vector3.UP, PI * 0.5), Vector3(x0 - i * 16.0, CityLayout.BRIDGE_DECK, CityLayout.BRIDGE_Z + 6.0))
		cars.append(car)
		for part in id.split("!")[0].split("~").slice(1):
			v.detach(part, car.global_position, Vector3.ZERO)
		for side_spec in id.split("!").slice(1):
			# "left*": crushed AND worn – the kit on that side hangs off its
			# bolts (KitDamage), as after a long fight.
			var side := String(side_spec).trim_suffix("*")
			if String(side_spec).ends_with("*"):
				car.dmg[side] = 0.95
				if car.parts.has(Car.SIDE_PLATE[side]):
					car.parts[Car.SIDE_PLATE[side]] = 0.12
			var sz0: Vector3 = car.spec["size"]
			var f0 := -car.global_basis.z
			var r0 := car.global_basis.x
			var at: Vector3 = car.global_position + Vector3.UP * 0.55
			var dir := -f0
			match side:
				"front":
					at += f0 * sz0.z * 0.5
				"rear":
					at -= f0 * sz0.z * 0.5
					dir = f0
				"left":
					at -= r0 * sz0.x * 0.5
					dir = r0
				"right":
					at += r0 * sz0.x * 0.5
					dir = -r0
			for k in 4:
				v._dent_cooldown = 0.0
				v.dent(at + r0 * (k - 1.5) * 0.35, dir, 0.4, 1.1)
	if game.player:
		game.player.global_position = Vector3(x0 + 60, CityLayout.BRIDGE_DECK + 0.5, CityLayout.BRIDGE_Z + 5)
		game.player.freeze = true
	var cam := Camera3D.new()
	cam.fov = 38.0
	game.add_child(cam)
	cam.current = true
	if game.camera:
		game.camera.set_process(false)
		game.camera.set_physics_process(false)
	if game.hud:
		game.hud.visible = false
	for i in cars.size():
		var car: Car = cars[i]
		var sz: Vector3 = car.spec["size"]
		var k := maxf(1.0, sz.z / 4.6)
		var c := car.global_position
		var fwd := -car.global_basis.z
		var right := car.global_basis.x
		if right.z > 0.0:
			right = -right  # look from the deck's far side, not through the girder
		var views := {
			"front": c + (fwd * 5.2 + right * 3.4) * k + Vector3.UP * 1.5 * k,
			"rear": c + (-fwd * 5.4 - right * 3.0) * k + Vector3.UP * 1.7 * k,
			"side": c + (right * 7.5) * minf(k, 1.6) + Vector3.UP * 1.0 * k,
		}
		for vn in views:
			cam.global_position = views[vn]
			cam.look_at(c + Vector3.UP * 0.6 * k, Vector3.UP)
			for f in 6:
				await get_tree().process_frame
			var img := get_viewport().get_texture().get_image()
			img.save_png("%s/%s_%s.png" % [out_dir, i, vn])
			print("LINEUP ", ids[i], " ", vn)
	get_tree().quit()
