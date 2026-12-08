extends Node
## Before/after screenshots of every interface in one run (real time, so it
## keeps going while the game is paused):
##   godot -- --uicap=<out_dir> [--uicap-only=title,garage,...]
## tools/ui_shots.sh wraps it under Xvfb and tiles a contact sheet.
## Steps: boot (loading/intro), title, garage, settings, help, records,
## about, then a chase: HUD early and at speed, pause, bust, results.

var game: Node
var out_dir := "/tmp"
var only: PackedStringArray = []
var _t := 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_run()


func _want(n: String) -> bool:
	return only.is_empty() or only.has(n)


func _wait(sec: float) -> void:
	var end := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < end:
		await get_tree().process_frame


func _shot(n: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := out_dir.path_join(n + ".png")
	img.save_png(path)
	print("UICAP %s" % path)


func _run() -> void:
	await _wait(1.0)
	if _want("boot"):
		await _shot("00_boot")
	# Let the title settle (intro animations, attract drive).
	await _wait(6.0)
	var m = game.menus
	if m == null:
		print("UICAP no menus")
		get_tree().quit()
		return
	var names := ["title", "garage", "settings", "help", "records", "about", "maps"]
	for n in names:
		if not _want(n):
			continue
		if n == "garage" and game.has_method("open_garage"):
			game.open_garage()
		else:
			m.show_screen(n)
		await _wait(float(game.args.get("uicap-wait", "2.5")))
		await _shot("%02d_%s" % [[1, 2, 3, 4, 5, 6, 13][names.find(n)], n])
	if _want("hud") or _want("pause") or _want("results") or _want("bust") or _want("intro"):
		m.show_screen("")
		game.args["bot"] = "1"
		game.args["heat"] = str(game.args.get("uicap-heat", "3"))
		game.start_run()
		await _wait(0.6)
		if _want("intro"):
			await _shot("06b_intro_card")
		await _wait(4.4)
		if _want("hud"):
			await _shot("07_hud_start")
		await _wait(9.0)
		if _want("hud"):
			await _shot("08_hud_chase")
		if _want("pause"):
			game.pause()
			await _wait(1.5)
			await _shot("09_pause")
			game.resume()
			await _wait(0.5)
		if _want("bust") or _want("results"):
			game.director.no_bust = false
			game._on_busted()
			await _wait(1.0)
			if _want("bust"):
				await _shot("10_bust")
			# (Slow motion then the results: slow under software rendering.)
			var until := Time.get_ticks_msec() + 60000
			while m.current != "results" and not (m.screens.has("results") and (m.screens["results"] as Control).visible) and Time.get_ticks_msec() < until:
				await get_tree().process_frame
			await _wait(1.0)
			if _want("results"):
				await _shot("11_results")
				await _wait(float(game.args.get("uicap-wait", "2.5")))
				await _shot("12_results_counted")
	print("UICAP done")
	get_tree().quit()
