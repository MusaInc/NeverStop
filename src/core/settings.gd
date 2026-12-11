extends Node
## Player settings + graphics quality presets (user://settings.cfg).

signal changed

const PATH := "user://settings.cfg"

enum Quality { LOW, MEDIUM, HIGH }

## pixels: 3D pixel budget per frame (see render_scale_cap).
## view_distance: city chunk streaming; props/traffic: density scales (the
## world's parked cars and street furniture); cars_near: how many vehicles get
## full physics before the pursuit downgrades the farthest to a lighter tier.
## MSAA: Low none (older devices, 30 fps), Medium 2x (mid-range: most of the
## edge smoothing for half the multisample load), High 4x. Under GPU load the
## FrameGovernor drops 4x to 2x before it lowers the resolution.
const PRESETS := {
	Quality.LOW: {
		"fps": 30, "render_scale": 0.8, "pixels": 1.2e6, "shadows": false, "view_distance": 650.0, "fsr": true, "shadow_map": 2048,
		"msaa": Viewport.MSAA_DISABLED, "fog": true, "props": 0.5, "traffic": 0.5, "glow": false,
		"civilians": 14, "cars_near": 12, "debris": 24, "lights": 2, "lod": 3.0,
	},
	Quality.MEDIUM: {
		"fps": 60, "render_scale": 1.0, "pixels": 2.0e6, "shadows": true, "view_distance": 900.0, "fsr": false, "shadow_map": 4096,
		"msaa": Viewport.MSAA_2X, "fog": true, "props": 0.8, "traffic": 0.75, "glow": true,
		"civilians": 22, "cars_near": 18, "debris": 48, "lights": 4, "lod": 2.0,
	},
	Quality.HIGH: {
		"fps": 60, "render_scale": 1.0, "pixels": 2.8e6, "shadows": true, "view_distance": 1200.0, "fsr": false, "shadow_map": 4096,
		"msaa": Viewport.MSAA_4X, "fog": true, "props": 1.0, "traffic": 1.0, "glow": true,
		"civilians": 30, "cars_near": 24, "debris": 80, "lights": 6, "lod": 1.25,
	},
}

## 2 (perf pass 2026-12-11): the default look became "clean" (hardware
## MSAA, no post pass); saves from 1 that still hold the old default move to it.
const VERSION := 2
var quality: int = Quality.MEDIUM
var haptics := true
var show_perf := false
## Steering: "zones" (hold left/right halves of the left side), "wheel"
## (drag a virtual wheel), "tilt" (accelerometer).
var steer_mode := "zones"
var steer_sensitivity := 1.0
## "pedal": press GAS to go (default). "auto": the car accelerates by itself.
var accelerate := "pedal"
## Right thumb: "stick" (smart analog – press = gas, drag up = NOS, down =
## brake/reverse, sideways = drift) or "pedals" (GAS / BRAKE / DRIFT / NOS).
var right_mode := "stick"
## Camera distance: 0 near, 1 normal, 2 far.
var camera_distance := 1
var music_volume := 0.5
var sfx_volume := 1.0
## Post-process style (LookFilter.STYLES): "clean" = no filter, hardware
## MSAA (default since the 2026-12 performance pass: sharper, and no
## full-screen pass reading depth on Apple GPUs); "crisp" = WorldState's
## stylised clean-up pass (the default from 1.3 until then).
var look := "clean"
## Sky: "cycle", or fixed "day" / "sunset" / "night".
var time_of_day := "cycle"
var weather := "changing"
var reduce_motion := false   # accessibility: no shake, no slow-mo FOV punches
var high_contrast_hud := false


func _ready() -> void:
	var cfg := ConfigFile.new()
	var first_launch := cfg.load(PATH) != OK
	if first_launch and OS.has_feature("mobile"):
		# First launch: start on the preset this device can hold (WorldState's
		# DeviceProfile: chip generation + memory). The player's own choice
		# stands from then on.
		var prof := DeviceProfile.classify()
		quality = int(prof["quality"])
	if not first_launch:
		quality = cfg.get_value("gfx", "quality", quality)
		show_perf = cfg.get_value("gfx", "show_perf", show_perf)
		time_of_day = cfg.get_value("gfx", "time_of_day", time_of_day)
		weather = cfg.get_value("gfx", "weather", weather)
		haptics = cfg.get_value("input", "haptics", haptics)
		steer_mode = cfg.get_value("input", "steer_mode", steer_mode)
		steer_sensitivity = cfg.get_value("input", "steer_sensitivity", steer_sensitivity)
		accelerate = cfg.get_value("input", "accelerate", accelerate)
		right_mode = cfg.get_value("input", "right_mode", right_mode)
		camera_distance = cfg.get_value("input", "camera_distance", camera_distance)
		music_volume = cfg.get_value("audio", "music", music_volume)
		sfx_volume = cfg.get_value("audio", "sfx", sfx_volume)
		reduce_motion = cfg.get_value("access", "reduce_motion", reduce_motion)
		high_contrast_hud = cfg.get_value("access", "high_contrast_hud", high_contrast_hud)
		look = cfg.get_value("gfx", "look", look)
		# (Every save holds the look, chosen or not: one written before the
		# default changed moves to the new one, once. "Crisp" stays a choice.)
		if int(cfg.get_value("meta", "version", 1)) < 2 and look == "crisp":
			look = "clean"
	apply()


func preset() -> Dictionary:
	return PRESETS[quality]


## 3D render scale for this screen: the preset's scale, capped so the 3D
## image never exceeds the preset's pixel budget. An iPhone panel is ~3 MP
## and a 13" iPad ~5.7 MP; rendering all of it (with 4x MSAA) is what stalled
## CitySwing on review devices. MetalFX upscales the rest sharply, the HUD
## stays native, and FrameGovernor lowers it further only under load.
func render_scale_cap() -> float:
	if "--fullres" in OS.get_cmdline_user_args():
		return 1.0   # store captures: every 3D pixel native (never in the app)
	var p := preset()
	var size := Vector2(DisplayServer.window_get_size())
	var px := maxf(size.x * size.y, 1.0)
	return clampf(minf(p["render_scale"], sqrt(p["pixels"] / px)), 0.5, 1.0)


func apply() -> void:
	var p := preset()
	Engine.max_fps = p["fps"]
	var vp := get_viewport()
	if vp:
		vp.scaling_3d_scale = render_scale_cap()
		if RenderingServer.get_current_rendering_driver_name() == "metal":
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_METALFX_SPATIAL
		elif p.get("fsr", false) and vp.scaling_3d_scale < 1.0:
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR
		else:
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		# The Crisp / comic passes read the depth buffer, which MSAA leaves
		# empty on the Mobile renderer: they bring their own edge smoothing
		# instead. Clean (no pass) and Cinematic (screen texture only, see
		# look_cinematic.gdshader) keep hardware MSAA.
		var stylised := look not in ["clean", "cinematic"] and RenderingServer.get_current_rendering_method() != "gl_compatibility"
		vp.msaa_3d = Viewport.MSAA_DISABLED if stylised else p["msaa"]
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if stylised and p["msaa"] != Viewport.MSAA_DISABLED else Viewport.SCREEN_SPACE_AA_DISABLED
		# Sharper anisotropic filtering of textures seen at grazing angles (roads).
		vp.anisotropic_filtering_level = Viewport.ANISOTROPY_8X if quality != Quality.LOW else Viewport.ANISOTROPY_2X
		# Mesh LOD switch (screen-space error in px): the WorldState meshes
		# carry importer LODs; at chase-camera distances the coarser ones are
		# indistinguishable, so pick them sooner below High.
		vp.mesh_lod_threshold = float(p.get("lod", 1.0))
		RenderingServer.directional_shadow_atlas_set_size(int(p.get("shadow_map", 2048)), true)
	changed.emit()


func save() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("gfx", "quality", quality)
	cfg.set_value("gfx", "show_perf", show_perf)
	cfg.set_value("gfx", "time_of_day", time_of_day)
	cfg.set_value("gfx", "weather", weather)
	cfg.set_value("gfx", "look", look)
	cfg.set_value("input", "haptics", haptics)
	cfg.set_value("input", "steer_mode", steer_mode)
	cfg.set_value("input", "steer_sensitivity", steer_sensitivity)
	cfg.set_value("input", "accelerate", accelerate)
	cfg.set_value("input", "right_mode", right_mode)
	cfg.set_value("input", "camera_distance", camera_distance)
	cfg.set_value("audio", "music", music_volume)
	cfg.set_value("audio", "sfx", sfx_volume)
	cfg.set_value("access", "reduce_motion", reduce_motion)
	cfg.set_value("access", "high_contrast_hud", high_contrast_hud)
	cfg.set_value("meta", "version", VERSION)
	cfg.save(PATH)
	apply()


func haptic(ms: int, amplitude: float = 0.5) -> void:
	if haptics and OS.has_feature("mobile"):
		Input.vibrate_handheld(ms, amplitude)
