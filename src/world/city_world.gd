class_name CityWorld
extends Node3D
## The procedural city at runtime.
##  * Collision for every building tier is created up front (cheap boxes on the
##    world + grappleable layers), so traversal never depends on streaming.
##  * Visuals stream by distance in 200 m chunks: mesh arrays are generated on
##    worker threads (~1.6 ms/chunk on the dev VPS) and turned into nodes on
##    the main thread, a couple per frame.
##  * Each chunk has a detailed LOD (cornices, plinths) and a low LOD (plain
##    massing) switched with visibility ranges, MultiMesh props with short
##    ranges, GPU-animated traffic, and an occluder for occlusion culling.

const CHUNK := CityLayout.CHUNK
## Street furniture, lamp posts, trunks, roof units and parked cars: solid to
## the body (and ragdoll), but not web targets and not in the way of webs.
const PROPS_LAYER := 1 << 4
## Solid to vehicles too (Car.BODY_MASK bit 7): bus shelters, planters and
## parked cars. Everything else on PROPS_LAYER is breakable (Destructibles)
## and cars knock it flying instead of stopping dead (NEVER STOP's rule).
const SOLID_LAYER := 1 << 7
const SOLID_PROPS := ["bus_shelter", "planter"]
## Solid for people only (Player sets mask bit 6 for humans): trains,
## balconies, rooftop plant – detail bots and recorded courses ignore.
const HUMAN_LAYER := 1 << 5
const HUMAN_ONLY_PROPS := ["cooling_tower"]
const MODEL_DIR := "res://assets/models/"
const PROP_RANGES := {
	"streetlight": 260.0, "tree": 320.0, "water_tower": 520.0, "ac_unit": 240.0, "antenna": 700.0, "crane": 1200.0,
	"traffic_light": 220.0, "roof_hut": 650.0, "tree_tall": 320.0, "cooling_tower": 450.0,
}
## Street furniture (tools/blender/build_street.py), merged into one mesh per
## chunk: [kind, inset from the kerb line (m)].
const FURNITURE := ["bench", "bin", "hydrant", "bollard", "sign_post", "bus_shelter", "planter", "grass_tuft", "hedge_cluster"]
const FURNITURE_RANGE := 260.0
## Traffic: [kind, how common, Never Stop civilian body (assets/vehicles)].
## The bodies are ~3x the old build_cars.py models' triangles, so there are
## fewer of them (Traffic.SPACING, PARKED_KEEP): quieter roads, better cars.
## (tools/blender/ws_fleet.py builds them: Kestrel-generator bodies at
## traffic detail, each with a ~1.2k-triangle "_lod1" for mid distance.)
const CAR_KINDS := [["car_sedan", 0.24, "civ_sedan"], ["car_hatch", 0.19, "civ_compact"], ["car_suv", 0.15, "civ_suv"],
	["car_taxi", 0.12, "civ_taxi"], ["car_van", 0.09, "civ_van"], ["car_police", 0.025, "civ_police"],
	["car_ambulance", 0.015, "civ_ambulance"],
	# The cars you buy and drive, on the road too (2026-11-21): the same
	# Kestrel-pipeline bodies, cut to ~6k (near) / 1.3k (mid) for traffic.
	["car_kestrel", 0.05, "kestrel"], ["car_marlin", 0.03, "marlin"], ["car_scout", 0.03, "scout"],
	["car_warden", 0.025, "warden"], ["car_goliath", 0.02, "goliath"], ["car_vanta", 0.015, "vanta"],
	["car_brute", 0.015, "brute"], ["car_halcyon", 0.01, "halcyon"]]
const MODEL_VEH := "res://assets/vehicles/"
const TRAFFIC_SHARE := 0.5
## Share of the kerbside parking spots that hold a car.
const PARKED_KEEP := 0.35
## Traffic material per glTF material name: [merge group, tint, emission, roughness].
## Groups with the same look are merged into one surface (fewer draw calls).
const TRAFFIC_MATS := {
	"paint": ["paint", Color(1, 1, 1), 0.0, 0.4], "paint2": ["paint2", Color(0.88, 0.88, 0.86), 0.0, 0.4],
	# Panel gaps take the body colour (the bake's cavity darkens the groove):
	# black strips aliased into cartoon outlines (2026-11-26).
	"seam": ["paint", Color(1, 1, 1), 0.0, 0.4],
	"glass": ["glass", Color(0.05, 0.06, 0.07), 0.0, 0.25],
	"chrome": ["chrome", Color(0.62, 0.63, 0.66), 0.0, 0.2], "lamp_rev": ["chrome", Color(0.62, 0.63, 0.66), 0.0, 0.2],
	"plate": ["plate", Color(0.9, 0.88, 0.78), 0.0, 0.6],
	"lamp_head": ["lamp", Color(0.95, 0.93, 0.85), 2.0, 0.3], "lamp_tail": ["lamp_red", Color(0.7, 0.03, 0.02), 1.2, 0.3],
	"lamp_amber": ["lamp_amber", Color(0.95, 0.5, 0.06), 0.6, 0.3], "sign": ["sign", Color(1.0, 0.86, 0.35), 1.2, 0.4],
	"tyre": ["tyre", Color(0.045, 0.045, 0.045), 0.0, 0.88], "rim": ["rim", Color(0.42, 0.43, 0.45), 0.0, 0.35],
	"reflector": ["chrome", Color(0.62, 0.63, 0.66), 0.0, 0.2],
	"plate_rear": ["plate_rear", Color(0.95, 0.76, 0.1), 0.0, 0.5],
	"livery_blue": ["livery_blue", Color(0.04, 0.16, 0.62), 0.0, 0.4],
	"livery_yellow": ["livery_yellow", Color(0.98, 0.85, 0.05), 0.0, 0.4],
	"livery_green": ["livery_green", Color(0.1, 0.55, 0.22), 0.0, 0.4],
	"beacon_blue": ["beacon_blue", Color(0.1, 0.3, 1.0), 1.4, 0.3],
	"reflex": ["reflex", Color(0.32, 0.012, 0.014), 0.0, 0.25],   # red reflex lenses / unlit tail lenses
}
const TRAFFIC_DARK := ["dark", Color(0.035, 0.035, 0.04), 0.0, 0.6]  # trim, liner, grille, seam, cladding, housings
const TAXI_YELLOW := Color(0.98, 0.76, 0.12)


## A kind's body colour: liveried kinds always wear theirs.
static func kind_colour(k: int, col: Color) -> Color:
	match String(CAR_KINDS[k][0]):
		"car_taxi":
			return TAXI_YELLOW
		"car_police":
			return Color(0.92, 0.93, 0.94)
		"car_ambulance":
			return Color(0.97, 0.86, 0.1)
	return col
const CAR_COLORS := [Color(0.85, 0.85, 0.83), Color(0.1, 0.1, 0.11), Color(0.62, 0.08, 0.07), Color(0.12, 0.24, 0.45),
	Color(0.55, 0.57, 0.6), Color(0.9, 0.72, 0.15), Color(0.2, 0.35, 0.3)]

var layout: CityLayout
var street_interiors_enabled := false
var _standard_layout := false
var street_units: Array = []
var viewer: Node3D
## Streams round this instead of the viewer while set (VehicleGarage).
var stream_anchor: Node3D
var detail_range := 380.0
## Fire escapes, fins, portals, chimneys: small detail, drawn nearer than the
## detailed LOD (they still collide at any distance).
var feature_range := 280.0
## Main-thread time budget (ms) for progressive multi-stage chunk uploads during
## live traversal: keeps GPU buffer uploads & collision registration smoothly
## distributed across frames without driving stutters.
var upload_budget_ms := 2.2 if OS.has_feature("mobile") else 3.0
const MAX_CACHED_CHUNKS := 8
const SECTOR_FORMAT := 3
const SECTOR_DIR := "res://assets/world/sectors/"
## The streamed chunk grid: its ground is drawn per chunk; beyond it, the
## outskirts draw (and collide) a coarser ground.
var grid_rect := Rect2()
var view_distance := 900.0
var prop_density := 1.0
var traffic_density := 1.0
var traffic: Traffic
var max_builds_per_frame := 2
## Main-thread time a frame may spend putting finished chunks into the scene
## (one is always allowed): at speed the next chunk waits a frame instead of
## two big ones landing together as a hitch.
var _last_pos := Vector3.INF
var _vel := Vector3.ZERO     # the viewer's smoothed velocity (m/s), for prefetching

var building_mat: ShaderMaterial
var fronts_mat: ShaderMaterial   # street-front stand-ins (building_fronts.gdshader)
var ground_mat: ShaderMaterial
var water_mat: ShaderMaterial
const SEABED := "res://assets/world/seabed.png"
var prop_meshes := {}
var car_meshes: Array[Mesh] = []  # CAR_KINDS order; null where the model is missing (parked cars, with static wheels)
var car_moving_meshes: Array[Mesh] = []  # near moving traffic: wheels animated separately by NearTrafficPool + night beam
var car_mid_meshes: Array[Mesh] = []  # "<body>_lod1" (~1.2k tris) between CAR_NEAR and CAR_MID
var car_far_meshes: Array[Mesh] = []  # two-box stand-ins (24 tris) past CAR_MID
## Full car models only in chunks this close (centre distance); 1 650 tris each
## is wasted on a car a few pixels long.
## (ws_fleet bodies are ~9k triangles: full models only this close, the
## mid LOD beyond. Same total cost as the 170 m band of the old bodies.)
const CAR_NEAR := 90.0
## Trees: the Blender-grown model within this range, the procedural one beyond.
const CAR_MID := 240.0
const CAR_FAR := 520.0
var walker_mesh: Mesh
var walker_meshes: Array = []   # one per body type
var _walker_mat_male: ShaderMaterial
var _walker_mat_female: ShaderMaterial
## Within this many metres of the hero a CPU crowd draws the pavements (0: none).
static var walker_crowd_radius := 0.0
var furniture_mat: Material
var _shadow_mat: StandardMaterial3D
var _lamps_by_chunk := {}   # Vector2i -> Array[Transform3D] (cached per prop_density)
var _lamps_density := -1.0
var trains: Trains
var sea_sky: SeaAndSky   # port ships, boats, helicopter, airliner, gulls (visual only)
var ads: AdScreens
var _lamp_mat: BaseMaterial3D   # the streetlight head's emissive material (brightened at night)
var _lamp_base := 1.0
var _glow_mats: Array[ShaderMaterial] = []  # [pool, halo]
var _glow_meshes: Array[Mesh] = []  # [pool (PlaneMesh), halo (QuadMesh)]
var _glow_nodes: Array = []
## Knocked down / driven off this session (Destructibles, Wrecks): item key ->
## true. Filtered out of what chunks draw and collide with.
var broken := {}
var _prop_lock := Mutex.new()
var _shape_by_key := {}   # item key -> CollisionShape3D (props, furniture, parked cars)
var _glow_on := false
## Lamp head (the LED panel) in the streetlight model's frame (ws_street.py).
const LAMP_HEAD := Vector3(0.0, 6.85, -1.45)
var _furn_src := {}             # kind -> [verts, normals, colors, indices] (material colours baked in)
## Card foliage (foliage_kit.glb, build_foliage_cards.py): kind -> [verts,
## normals, colors, uvs, indices]; hedge_cluster / grass_tuft items draw from
## it (one alpha-tested mesh a chunk) instead of the solid furniture shapes.
var _fol_src := {}
var foliage_mat: ShaderMaterial
const FOLIAGE_BUSHES := ["bush_round", "bush_low", "box_ball", "shrub_tall", "flower_bed", "bush_round", "bush_low"]
var _furniture_by_chunk := {}   # Vector2i -> Array of [kind, Transform3D]
var _parked_cache := {}  # immutable layouts, shared by collision and streamed visuals
var _walk_paths: Array = []  # [from, to] pavement segments (directional)
const WALKER_RANGE := 130.0
const CLOTHES := [Color(0.85, 0.85, 0.82), Color(0.12, 0.13, 0.16), Color(0.55, 0.12, 0.12), Color(0.16, 0.28, 0.5),
	Color(0.36, 0.42, 0.3), Color(0.75, 0.6, 0.35), Color(0.45, 0.45, 0.48), Color(0.62, 0.36, 0.5), Color(0.2, 0.45, 0.48)]

var _by_chunk := {}
var _props_by_chunk := {}
var _planter_spots := {}  # (trees in planters are never thinned out: a bare planter reads as an empty box)
var _all_keys: Array[Vector2i] = []
var _loaded := {}      # key -> Node3D
var _chunk_cache := {} # key -> hidden Node3D (LRU cache for fast U-turn / bridge restore)
var _chunk_cache_order: Array[Vector2i] = []
var _staging: Array[Dictionary] = []  # progressive 4-stage chunk upload queue
var _staging_keys := {} # key -> true
var _retire_chunks: Array[Node] = []
var last_upload_ms := 0.0
var lod_swaps := 0
var sector_hits := 0
## Far versions of every chunk (FarCity), shown while a chunk isn't loaded.
var far_city: FarCity
var _pending := {}     # key -> WorkerThreadPool task id
var _results := {}     # key -> Dictionary of mesh arrays
var _mutex := Mutex.new()
var _stream_pos := Vector2.INF
var _stream_axis := Vector2.ZERO
var _stream_vista := -1.0
var _stream_lead := 0.0
var _stream_order: Array = []
var _stream_cursor := 0
var _stream_cam_axis := Vector2.ZERO
var _want := {}        # key -> distance, from the latest streaming update
var chunks_built := 0
var gen_ms_total := 0.0


## The mainland (Westbank) is a second CityWorld, `secondary`, streaming its
## own layout (CityLayout.generate_mainland) as a child of the island's.
var secondary := false
## Primary CityWorld whose immutable prop/vehicle/walker/foliage meshes are shared
## with mainland (0.23.0 memory pass: avoids duplicating ~100 MB of meshes & textures).
var shared_assets_from: CityWorld
var mainland: CityWorld
## The terrain the walkers' ground_height texture was baked from (the
## island's; the mainland world borrows it).
var texture_terrain: CityTerrain


## Built (the whole of _ready's work) – at once, or over many frames when
## LoadPacer is active (the launch): wait with `if not w.is_built: await w.built`.
signal built
var is_built := false


func _ready() -> void:
	_build.call()


func _build() -> void:
	var t0 := Time.get_ticks_msec()
	var tree := get_tree()
	if layout == null:
		_standard_layout = true
		# (Node-free and deterministic: on a worker thread at launch, the same
		# city as built in line – tests/test_load_async.gd.)
		StartupTrace.mark("layout generation started")
		layout = (await LoadPacer.run(tree, func(): return CityLayout.new().generate())) as CityLayout
		StartupTrace.mark("layout generation complete")
		await LoadPacer.step(tree, 0.2)
	if street_interiors_enabled and not secondary:
		street_units = layout.premises.cover_streets(layout)
		if layout.mainland:
			street_units.append_array(layout.mainland.premises.cover_streets(layout.mainland))
	if SkyportIsland.enabled:
		# (Before the ground is built: the sea-wall railing opens for its bridge.)
		var sp := SkyportIsland.plan(layout)
		BuildingMesher.rail_gaps = []
		for bb: Dictionary in sp["bridges"]:
			BuildingMesher.rail_gaps.append(bb["rail_gap"])
		# (No benches, bins or bollards under the bridges' ramps and decks.)
		for L: CityLayout in [layout, layout.mainland]:
			if L != null:
				L.props = L.props.filter(func(pr): return not SkyportIsland.under_bridge((pr[1] as Transform3D).origin.x, (pr[1] as Transform3D).origin.z))
	if Landforms.enabled:
		# (Also before the ground: the quay railing opens where land joins.)
		Landforms.forms(layout)
		BuildingMesher.rail_gaps.append_array(Landforms.rail_gaps())
	# (The shore apron's rows, once, on this thread: chunk builders only read them.)
	BuildingMesher.shore_rows(layout)
	if Landforms.enabled:
		# Lookouts, cove steps, jetties, quay ladders, headland viewpoints
		# (before collision and structures; they open the railing).
		BuildingMesher.rail_gaps.append_array(CoastKit.gaps)
		var ck := CoastKit.new(layout).build()
		print("CoastKit%s: %s" % [" (mainland)" if layout.is_mainland else "", ck])
		if OS.get_cmdline_user_args().has("--coast-places"):
			for pl: Array in CoastKit.places:
				print("COAST_PLACE %s %.1f %.1f %.1f %.3f %.3f" % [pl[0], pl[1].x, pl[1].y, pl[1].z, pl[2].x, pl[2].y])
	_by_chunk = layout.buildings_by_chunk()
	_props_by_chunk = layout.props_by_chunk()
	for g: Vector3 in layout.public_gardens:
		_planter_spots[_tree_position_key(g)] = true
	var settings := get_node_or_null("/root/Settings")
	if settings:
		var p: Dictionary = settings.preset()
		view_distance = p["view_distance"]
		prop_density = p["props"]
		# Half the moving traffic and street walkers of before on every preset
		# (2026-11-21, owner's call): fewer, better-looking cars and people,
		# and the frame time goes to quality instead of quantity.
		traffic_density = p["traffic"] * TRAFFIC_SHARE
		detail_range = minf(380.0, view_distance * 0.45)
	var _ma := OS.get_cmdline_user_args().has("--mem-audit")
	var _lt := LoadPacer.timing()
	var _m0 := Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0
	var _tl := [t0]
	if _lt:
		print("LOAD_T CW[%s] %-22s %6d ms" % ["M" if secondary else "I", "layout+coast+setup", Time.get_ticks_msec() - t0])
		_tl[0] = Time.get_ticks_msec()
	var _mp := func(lbl: String) -> void:
		if _lt:
			print("LOAD_T CW[%s] %-22s %6d ms" % ["M" if secondary else "I", lbl, Time.get_ticks_msec() - int(_tl[0])])
			_tl[0] = Time.get_ticks_msec()
		StartupTrace.mark("world %s: %s" % ["mainland" if secondary else "island", lbl])
		if not _ma:
			return
		var m := Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0
		print("  MEM_CW[%s] %-22s %7.1f MB (%+6.1f) | nodes %d" % ["M" if secondary else "I", lbl, m, m - _m0, int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))])
		_m0 = m
	_materials()
	_mp.call("materials")
	await LoadPacer.step(tree, 0.22 if not secondary else 0.0)
	if shared_assets_from != null:
		_share_props_from(shared_assets_from)
	else:
		StartupTrace.mark("world prop and traffic mesh load started")
		await _load_props()
	_mp.call("props")
	await LoadPacer.step(tree, 0.36 if not secondary else 0.0)
	if traffic_density > 0.0 and not car_meshes.is_empty():
		traffic = Traffic.new()
		traffic.name = "Traffic"
		traffic.is_primary_clock = not secondary
		traffic.near_range = CAR_NEAR
		traffic.mid_range = CAR_MID
		traffic.far_range = CAR_FAR
		add_child(traffic)
		traffic.setup(layout, car_moving_meshes if not car_moving_meshes.is_empty() else car_meshes, car_far_meshes, traffic_density, car_mid_meshes)
		for pole in traffic.signal_poles:
			var p: Vector3 = (pole[1] as Transform3D).origin
			var key := CityLayout.chunk_of(Vector2(p.x, p.z))
			if not _props_by_chunk.has(key):
				_props_by_chunk[key] = []
			_props_by_chunk[key].append(pole)
	_mp.call("traffic")
	await LoadPacer.step(tree, 0.42 if not secondary else 0.0)
	if settings and not settings.changed.is_connected(_on_settings_changed):
		settings.changed.connect(_on_settings_changed)
	var land := layout.island.grow(130.0)  # (the shore apron reaches past the coast)
	var kx := Vector2i(floori(land.position.x / CHUNK) - 1, ceili(land.end.x / CHUNK))
	var kz := Vector2i(floori(land.position.y / CHUNK), ceili(land.end.y / CHUNK))
	grid_rect = Rect2(kx.x * CHUNK, kz.x * CHUNK, (kx.y - kx.x) * CHUNK, (kz.y - kz.x) * CHUNK)
	for cx in range(kx.x, kx.y):
		for cz in range(kz.x, kz.y):
			_all_keys.append(Vector2i(cx, cz))
	for key in _by_chunk:
		if not key in _all_keys:
			_all_keys.append(key)  # e.g. the far bridge anchorage across the river
	_build_collision()
	_mp.call("build_collision")
	await LoadPacer.step(tree, 0.47 if not secondary else 0.0)
	_build_prop_collision()
	_mp.call("build_prop_collision")
	await LoadPacer.step(tree, 0.49 if not secondary else 0.0)
	if not secondary:
		_build_water()
		await LoadPacer.pace(tree)
		# The real sea floor under the shallows (the water shows it there).
		if water_mat.get_shader_parameter("has_seabed"):
			var sb := SeabedMesh.build((load(SEABED) as Texture2D).get_image(), Rect2(-2400.0, -1800.0, 4800.0, 4800.0), 32.0)
			if sb:
				add_child(sb)
	_build_landmarks()
	_build_structures()
	_build_homes()
	_mp.call("water+lm+struct+homes")
	await LoadPacer.step(tree, 0.54 if not secondary else 0.0)
	if not secondary:
		ads = AdScreens.new()
		ads.name = "Ads"
		add_child(ads)
		ads.build(layout)
	trains = Trains.new()
	trains.name = "Trains"
	add_child(trains)
	trains.setup(layout.rail.lines, _load_mesh("train_car"), _load_mesh("train_cab"))
	sea_sky = SeaAndSky.new()
	sea_sky.name = "SeaAndSky"
	add_child(sea_sky)
	sea_sky.setup(layout)
	_bake_street_maps()
	_mp.call("ads+trains+sea+stmaps")
	await LoadPacer.step(tree, 0.57 if not secondary else 0.0)
	# The whole map from far off (shown where chunks aren't streamed in).
	far_city = FarCity.new()
	add_child(far_city)
	far_city.setup(self)
	_mp.call("far_city")
	await LoadPacer.step(tree, 0.58 if not secondary else 0.0)
	if secondary:
		print("Mainland: %d buildings, %d chunks, %d ms" % [layout.buildings.size(), _all_keys.size(),
			Time.get_ticks_msec() - t0])
		_done()
		return
	_bake_ground_height()
	_build_birds()
	_mp.call("ground_height+birds")
	await LoadPacer.step(tree, 0.60 if not secondary else 0.0)
	var hinter := Hinterland.new()
	hinter.name = "Hinterland"
	add_child(hinter)
	await hinter.build()
	_mp.call("hinterland")
	mainland = CityWorld.new()
	mainland.name = "Mainland"
	mainland.secondary = true
	mainland._standard_layout = _standard_layout
	mainland.street_interiors_enabled = street_interiors_enabled
	mainland.shared_assets_from = self
	mainland.texture_terrain = layout.terrain
	# (The island's layout made Westbank's already: the railway crosses to it.)
	mainland.layout = layout.mainland if layout.mainland else CityLayout.new().generate_mainland(layout.seed)
	add_child(mainland)
	if not mainland.is_built:
		await mainland.built
	layout.mainland = mainland.layout
	_mp.call("hinterland+mainland")
	await LoadPacer.step(tree, 0.72 if not secondary else 0.0)
	# (The bridge's anchor lines are the island layout's; the mainland's
	# approach viaduct edges join them.)
	print("CityWorld: %d buildings, %d props, %d chunks, layout+collision %d ms" % [
		layout.buildings.size(), layout.props.size(), _all_keys.size(), Time.get_ticks_msec() - t0])
	_done()


func _done() -> void:
	is_built = true
	built.emit()


func _exit_tree() -> void:
	var settings := get_node_or_null("/root/Settings")
	if settings and settings.changed.is_connected(_on_settings_changed):
		settings.changed.disconnect(_on_settings_changed)
	for task in _pending.values():
		WorkerThreadPool.wait_for_task_completion(task)
	_pending.clear()
	for task in _refreshing.values():
		WorkerThreadPool.wait_for_task_completion(task)
	_refreshing.clear()
	for st in _staging:
		var sr: Node = st.get("root")
		if is_instance_valid(sr):
			sr.free()
	_staging.clear()
	_staging_keys.clear()
	for cached in _chunk_cache.values():
		if is_instance_valid(cached):
			(cached as Node).free()
	_chunk_cache.clear()
	_chunk_cache_order.clear()
	for chunk in _retire_chunks:
		if is_instance_valid(chunk):
			chunk.free()
	_retire_chunks.clear()
	_results.clear()
	_lamps_by_chunk.clear()
	_ground_cache.clear()
	_parked_cache.clear()
	_furniture_by_chunk.clear()
	_by_chunk.clear()
	prop_meshes.clear()
	car_meshes.clear()
	car_moving_meshes.clear()
	car_mid_meshes.clear()
	car_far_meshes.clear()
	walker_meshes.clear()
	_furn_src.clear()
	_fol_src.clear()
	_glow_mats.clear()
	_glow_meshes.clear()


func _on_settings_changed() -> void:
	var settings := get_node_or_null("/root/Settings")
	if settings == null:
		return
	var p: Dictionary = settings.preset()
	if view_distance != p["view_distance"] or prop_density != p["props"]:
		evict_chunk_cache()
		_stream_pos = Vector2.INF
	view_distance = p["view_distance"]
	prop_density = p["props"]
	detail_range = minf(380.0, view_distance * 0.45)
	_lamps_by_chunk.clear()
	_lamps_density = -1.0


## Cached streetlamp transforms for LampLights (avoids rebuilding chunk_props every 0.3 s).
func chunk_lamps(key: Vector2i) -> Array:
	if _lamps_density != prop_density:
		_lamps_by_chunk.clear()
		_lamps_density = prop_density
	if _lamps_by_chunk.has(key):
		return _lamps_by_chunk[key]
	var out: Array = []
	for p in chunk_props(key):
		if p[0] == "streetlight":
			out.append(p[1])
	_lamps_by_chunk[key] = out
	return out


func set_viewer(v: Node3D) -> void:
	viewer = v
	if mainland:
		mainland.set_viewer(v)


func spawn_point() -> Vector3:
	# A tall rooftop near the business district with open avenue ahead.
	var best: Dictionary = {}
	var best_score := -INF
	for b in layout.buildings:
		if b["kind"] != "normal":
			continue
		var t: Array = b["tiers"][-1]
		var tc := CityLayout.top_center(b)
		var c := Vector2(tc.x, tc.z)
		var h: float = t[5] - BuildingMesher.base_of(b)  # above its street
		if h < 55.0 or h > 95.0 or t[2] - t[0] < 14.0 or t[3] - t[1] < 14.0 or b.get("roof_blocked", false):
			continue
		var s := -c.distance_to(CityLayout.CBD_CENTER + Vector2(-60, 260)) - absf(h - 75.0) * 2.0
		if s > best_score:
			best_score = s
			best = b
	if best.is_empty():
		return Vector3(300, 120, 0)
	var tc := CityLayout.top_center(best)
	return Vector3(tc.x, BuildingMesher.roof_y(best) + 2.0, tc.z)


## Clearance (m) to keep from each kind of rooftop prop when standing.
const PROP_CLEARANCE := {"water_tower": 6.0, "ac_unit": 4.0, "antenna": 3.0, "roof_hut": 5.5, "cooling_tower": 5.0}
const ROOF_EDGE_CLEARANCE := 4.5

var _roof_spawns: Array = []
var _ground_cache := {}  # chunk key -> ground mesh arrays (built with the collision, at startup)
var _ground_meshers: Array = []
var _ground_lock := Mutex.new()


func _ground_task(i: int) -> void:
	var gm := BuildingMesher.new()
	var key: Vector2i = _all_keys[i]
	gm.add_ground(layout, Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK)))
	_ground_lock.lock()
	_ground_meshers[i] = gm
	_ground_lock.unlock()


## Every rooftop that makes a good start: high enough for an exciting first
## swing, big enough to walk on, clear of props, facing a promising route.
## [{position: Vector3 (capsule centre, standing), yaw: float, height: float}]
func rooftop_spawns() -> Array:
	if not _roof_spawns.is_empty():
		return _roof_spawns
	var roof_props := {}
	for pr in layout.props:
		if pr[0] in PROP_CLEARANCE:
			var o: Vector3 = pr[1].origin
			var k := Vector2i(roundi(o.x / 50.0), roundi(o.z / 50.0))
			if not roof_props.has(k):
				roof_props[k] = []
			roof_props[k].append(pr)
	for b in layout.buildings:
		if b["kind"] != "normal" or b.get("roof_blocked", false):
			continue
		var t: Array = b["tiers"][-1]
		var h: float = t[5] - BuildingMesher.base_of(b)  # above its street
		if h < 50.0 or h > 150.0 or t[2] - t[0] < 18.0 or t[3] - t[1] < 18.0:
			continue
		var spot := _clear_spot(t, roof_props, b)
		if spot.is_empty():
			continue
		var p := CityLayout.bxf(b) * Vector3(spot["x"], BuildingMesher.roof_y(b) + 0.95, spot["z"])
		_roof_spawns.append({"position": p, "height": h})  # yaw is computed when picked
	return _roof_spawns


## Picks a valid rooftop, avoiding `avoid` (the previous spawn) when possible.
func random_rooftop(rng: RandomNumberGenerator, avoid := Vector3.INF) -> Dictionary:
	var all := rooftop_spawns()
	if all.is_empty():
		return {"position": spawn_point(), "yaw": 0.0, "height": 0.0}
	var fallback := {}
	for attempt in 24:
		var c: Dictionary = all[rng.randi() % all.size()]
		if not c.has("yaw"):
			# Best-scoring heading where holding SWING from a standstill gives a
			# swing that clears every wall (a new player's first move).
			# Otherwise the best heading with a web in reach (Player's
			# first-swing grace covers the wall there).
			c["yaw"] = NAN
			var hs := _headings(c["position"], c["height"])
			for yaw in hs:
				if _first_swing_clear(c["position"], yaw):
					c["yaw"] = yaw
					break
			if is_nan(c["yaw"]):
				for yaw in hs:
					if _web_in_reach(c["position"], yaw):
						c["yaw"] = yaw
						break
		if is_nan(c["yaw"]):
			continue  # nowhere promising to swing from this roof
		if avoid == Vector3.INF or c["position"].distance_to(avoid) > 150.0:
			return c
		fallback = c
	return fallback if not fallback.is_empty() else {"position": spawn_point(), "yaw": 0.0, "height": 0.0}


## (WorldState's web-swing launch checks: NEVER STOP has no swinging, so every
## roof heading counts as clear.)
func _web_in_reach(_p: Vector3, _yaw: float) -> bool:
	return true


func _first_swing_clear(_p: Vector3, _yaw: float) -> bool:
	return true


func _clear_spot(t: Array, roof_props: Dictionary, b: Dictionary = {}) -> Dictionary:
	# Props are in the world; the roof is in the building's frame.
	var to_local := CityLayout.bxf(b).affine_inverse() if not b.is_empty() else Transform3D.IDENTITY
	var x0: float = t[0] + ROOF_EDGE_CLEARANCE
	var z0: float = t[1] + ROOF_EDGE_CLEARANCE
	var x1: float = t[2] - ROOF_EDGE_CLEARANCE
	var z1: float = t[3] - ROOF_EDGE_CLEARANCE
	var nearby: Array = []
	var wc := to_local.affine_inverse() * Vector3((t[0] + t[2]) * 0.5, 0.0, (t[1] + t[3]) * 0.5)
	var c := Vector2i(roundi(wc.x / 50.0), roundi(wc.z / 50.0))
	for dx in [-1, 0, 1]:
		for dz in [-1, 0, 1]:
			nearby.append_array(roof_props.get(c + Vector2i(dx, dz), []))
	var best := {}
	var best_margin := 0.0
	# A shaped roof (round, chamfered, notched): only spots inside its real
	# outline, the edge clearance in from it.
	var roof_poly := PackedVector2Array()
	if not b.is_empty() and BuildingMesher.shaped(b):
		var ins := Geometry2D.offset_polygon(BuildingMesher.footprint(b, t), -ROOF_EDGE_CLEARANCE)
		if ins.is_empty():
			return {}
		roof_poly = ins[0]
	for i in 5:
		for j in 5:
			var x := lerpf(x0, x1, i / 4.0)
			var z := lerpf(z0, z1, j / 4.0)
			if not roof_poly.is_empty() and not Geometry2D.is_point_in_polygon(Vector2(x, z), roof_poly):
				continue
			var margin := 30.0
			for pr in nearby:
				var o: Vector3 = to_local * (pr[1].origin as Vector3)
				if absf(o.y - t[5]) > 1.0:
					continue
				margin = minf(margin, Vector2(o.x - x, o.z - z).length() - PROP_CLEARANCE[pr[0]])
			if margin > best_margin:
				best_margin = margin
				best = {"x": x, "z": z}
	return best


## Headings (camera-style yaw: looking along -Z rotated by yaw) with taller
## anchors ahead and nothing blocking the run-up, best first.
func _headings(p: Vector3, roof_h: float) -> Array:
	var ranked: Array = []
	# Roof props right by the spawn (huts, tanks, units, masts): don't face one.
	var near_props: Array = []
	for pr in _props_by_chunk.get(CityLayout.chunk_of(Vector2(p.x, p.z)), []):
		if pr[0] in PROP_CLEARANCE:
			var o: Vector3 = (pr[1] as Transform3D).origin
			if absf(o.y - (p.y - 0.95)) < 2.0 and Vector2(o.x - p.x, o.z - p.z).length() < 12.0:
				near_props.append(o)
	for k in 16:
		var dir := Vector3.FORWARD.rotated(Vector3.UP, k * TAU / 16.0)
		var score := 0.0
		var blocked := false
		for o in near_props:
			var off := Vector3(o.x - p.x, 0.0, o.z - p.z)
			if off.length() < 11.0 and off.normalized().dot(dir) > 0.8:
				blocked = true
		for b in layout.buildings:
			if b["kind"] == "invisible":
				continue
			var t: Array = b["tiers"][0]
			var top: float = b["tiers"][-1][5]
			# In the building's frame (lots are turned to their street).
			var pl := p
			var dl := dir
			if float(b.get("rot", 0.0)) != 0.0:
				var inv := CityLayout.bxf(b).affine_inverse()
				pl = inv * p
				dl = inv.basis * dir
			var near := Vector3(clampf(pl.x, t[0], t[2]), 0.0, clampf(pl.z, t[1], t[3]))
			var off := Vector3(near.x - pl.x, 0.0, near.z - pl.z)
			var d := off.length()
			if d < 0.5:
				continue  # the building we're standing on
			var along := off.dot(dl)
			if along > 0.0 and d < 9.0 and top > roof_h + 2.0 and off.normalized().dot(dl) > 0.7:
				blocked = true
			if d < 25.0 or d > 110.0 or off.normalized().dot(dl) < 0.8 or top < roof_h + 5.0:
				continue
			score += minf(top - roof_h, 60.0) / d
		if not blocked:  # weak headings rank last, but a safe one beats none
			ranked.append([score, atan2(-dir.x, -dir.z)])
	ranked.sort_custom(func(a, b): return a[0] > b[0])
	return ranked.map(func(r): return r[1])


func bot_heading() -> Vector3:
	return Vector3.FORWARD


## Autopilot goal: 90 m on along a boulevard. The bot keeps to its road and
## direction (picked from the nearest boulevard and the way it was moving)
## until it strays from it; at the coast it turns back.
func bot_goal(p: Node3D) -> Vector3:
	if _boulevards.is_empty():
		for name in ["diagonal", "diagonal_east", "spine", "valley", "heights", "crescent", "inner"]:
			var r: Dictionary = layout.roads.by_name.get(name, {})
			if not r.is_empty():
				_boulevards.append(r["pts"])
	var q := Vector2(p.global_position.x, p.global_position.z)
	var id := p.get_instance_id()
	var st: Dictionary = _goal_state.get(id, {})
	var bi := -1
	if not st.is_empty():
		var pts0: PackedVector2Array = _boulevards[st["road"]]
		var bd := INF
		for i in pts0.size():
			var d := pts0[i].distance_squared_to(q)
			if d < bd:
				bd = d
				bi = i
		if bd > 80.0 * 80.0:
			st = {}
	if st.is_empty():
		var best_d := INF
		for ri in _boulevards.size():
			var pts1: PackedVector2Array = _boulevards[ri]
			for i in range(0, pts1.size(), 2):
				var d := pts1[i].distance_squared_to(q)
				if d < best_d:
					best_d = d
					st = {"road": ri}
					bi = i
		if st.is_empty():
			return p.global_position + Vector3.FORWARD * 90.0
		var pts2: PackedVector2Array = _boulevards[st["road"]]
		var v := Vector3.FORWARD
		if "velocity" in p and (p.velocity as Vector3).length() > 3.0:
			v = p.velocity
		var fwd := pts2[mini(bi + 1, pts2.size() - 1)] - pts2[maxi(bi - 1, 0)]
		st["dir"] = 1 if fwd.dot(Vector2(v.x, v.z)) >= 0.0 else -1
		_goal_state[id] = st
	var bp: PackedVector2Array = _boulevards[st["road"]]
	var j: int = bi + 15 * int(st["dir"])
	if j < 0 or j >= bp.size():
		st["dir"] = -int(st["dir"])  # the coast: turn back
		j = bi + 15 * int(st["dir"])
	j = clampi(j, 0, bp.size() - 1)
	return Vector3(bp[j].x, 0.0, bp[j].y)


var _goal_state := {}  # player instance id -> {road, dir}
var _boulevards: Array = []


## Bench and bus-shelter transforms across this city (for Crowd sitting / waiting).
func activity_furniture() -> Array:
	var out: Array = []
	for items in _furniture_by_chunk.values():
		for it in items:
			var k := String(it[0])
			if k == "bench" or k == "bus_shelter":
				out.append(it)
	return out


func is_water(p: Vector3) -> bool:
	return layout.is_water(p)


## The homes' interiors (one small mesh + lights + furniture collision each).
func _build_homes() -> void:
	if layout.apartments == null:
		return
	for h in layout.apartments.homes:
		add_child(HomeInteriors.build(h, building_mat))


# ------------------------------------------------------------- materials
## Street graffiti pieces (tools/graffiti/make_atlas.py) for building.gdshader.
const GRAFFITI := "res://assets/world/graffiti_atlas.png"


func _materials() -> void:
	building_mat = ShaderMaterial.new()
	building_mat.shader = load("res://src/world/shaders/building.gdshader")
	if ResourceLoader.exists(GRAFFITI):
		building_mat.set_shader_parameter("graffiti_atlas", load(GRAFFITI))
		building_mat.set_shader_parameter("has_graffiti", true)
	ground_mat = ShaderMaterial.new()
	ground_mat.shader = load("res://src/world/shaders/ground.gdshader")
	# Packed surface detail (assets/textures/pbr/SOURCES.md).
	ground_mat.set_shader_parameter("asph_tex", load("res://assets/textures/pbr/street_asphalt_scan.png"))
	ground_mat.set_shader_parameter("pave_tex", load("res://assets/textures/pbr/pavement_concrete_scan.png"))
	ground_mat.set_shader_parameter("pbr_on", true)
	building_mat.set_shader_parameter("asph_tex", load("res://assets/textures/pbr/street_asphalt_scan.png"))
	building_mat.set_shader_parameter("pbr_on", true)
	building_mat.set_shader_parameter("wall_tex", load("res://assets/textures/pbr/concrete_wall_008.png"))
	building_mat.set_shader_parameter("brick_tex", load("res://assets/textures/pbr/codex_brick.png"))
	building_mat.set_shader_parameter("metal_tex", load("res://assets/textures/pbr/metal_plate_02.png"))
	building_mat.set_shader_parameter("struct_tex", load("res://assets/textures/pbr/codex_concrete.png"))
	fronts_mat = fronts_material(building_mat)
	water_mat = ShaderMaterial.new()
	water_mat.shader = load("res://src/world/shaders/water.gdshader")
	# The baked seabed (tools/bake_seabed.gd) is City Empire's three-island
	# bay; games without that geography keep the plain deep sea.
	if SkyportIsland.enabled and Landforms.enabled and ResourceLoader.exists(SEABED):
		water_mat.set_shader_parameter("seabed", load(SEABED))
		water_mat.set_shader_parameter("has_seabed", true)
	# (The water is see-through in the shallows: drawn first among the
	# transparent surfaces, so foam strips and wakes land on top of it.)
	water_mat.render_priority = -1


## (Sky colours and the sun now reach every shader as global uniforms, set by
## Atmosphere as the day turns; kept for callers.)
func set_sky_colors(_top: Color, _horizon: Color) -> void:
	pass


## Lamps on (0 = day, 1 = full night): streetlight heads glow, their light
## pools and halos fade in. Called by Atmosphere every frame (cheap: two
## material values and, on a change of state, the glow nodes' visibility).
var night_amount := 0.0


func set_night(n: float) -> void:
	night_amount = n
	if trains:
		trains.set_night(n)
	if sea_sky:
		sea_sky.set_night(n)
	if ads:
		ads.set_night(n)
	if mainland:
		mainland.set_night(n)
	if _lamp_mat:
		_lamp_mat.emission_energy_multiplier = lerpf(_lamp_base, _lamp_base * 7.0, n)
	var on := n > 0.2
	if on != _glow_on:
		_glow_on = on
		for g in _glow_nodes:
			if is_instance_valid(g):
				(g as Node3D).visible = on
		_glow_nodes = _glow_nodes.filter(func(g): return is_instance_valid(g))


func _load_mesh(name: String) -> Mesh:
	var path := MODEL_DIR + name + ".glb"
	if not ResourceLoader.exists(path):
		return null
	var scene: PackedScene = load(path)
	var inst := scene.instantiate()
	var mis := inst.find_children("*", "MeshInstance3D", true, false)
	var mesh: Mesh = (mis[0] as MeshInstance3D).mesh if mis.size() > 0 else null
	inst.free()
	return mesh


## Every mesh in a model file, in name order (person_0, person_1, …).
func _load_meshes(name: String) -> Array:
	var path := MODEL_DIR + name + ".glb"
	if not ResourceLoader.exists(path):
		return []
	var inst := (load(path) as PackedScene).instantiate()
	var mis := inst.find_children("*", "MeshInstance3D", true, false)
	mis.sort_custom(func(a, b):
		var sa := String(a.name)
		var sb := String(b.name)
		if sa.begins_with("person_") and sb.begins_with("person_"):
			return int(sa.trim_prefix("person_")) < int(sb.trim_prefix("person_"))
		return sa < sb)
	var out: Array = []
	for mi in mis:
		out.append((mi as MeshInstance3D).mesh)
	inst.free()
	return out


func _share_props_from(src: CityWorld) -> void:
	prop_meshes = src.prop_meshes
	_lamp_mat = src._lamp_mat
	_lamp_base = src._lamp_base
	_glow_mats = src._glow_mats
	_glow_meshes = src._glow_meshes
	car_meshes = src.car_meshes
	car_moving_meshes = src.car_moving_meshes
	car_mid_meshes = src.car_mid_meshes
	car_far_meshes = src.car_far_meshes
	walker_meshes = src.walker_meshes
	walker_mesh = src.walker_mesh
	_walker_mat_male = src._walker_mat_male
	_walker_mat_female = src._walker_mat_female
	_walk_paths = _pavement_paths()
	_furn_src = src._furn_src
	_fol_src = src._fol_src
	foliage_mat = src.foliage_mat
	furniture_mat = src.furniture_mat
	_shadow_mat = src._shadow_mat
	_furniture_by_chunk = _place_furniture()


func _load_props() -> void:
	var _lt := LoadPacer.timing()
	var _t := [Time.get_ticks_msec()]
	var _lp := func(lbl: String) -> void:
		if _lt:
			print("LOAD_T   props.%-18s %6d ms" % [lbl, Time.get_ticks_msec() - int(_t[0])])
			_t[0] = Time.get_ticks_msec()
	for k in ["streetlight", "water_tower", "ac_unit", "antenna", "crane", "viaduct", "clock_crown",
			"harbour_dome", "beacon", "cathedral_top", "traffic_light", "roof_hut", "cooling_tower"]:
		var m := _load_mesh(k)
		if m:
			if k == "streetlight":
				m = m.duplicate()
				for i in m.get_surface_count():
					var sm := m.surface_get_material(i) as BaseMaterial3D
					if sm and sm.emission_enabled:
						_lamp_mat = sm.duplicate()
						_lamp_base = _lamp_mat.emission_energy_multiplier
						m.surface_set_material(i, _lamp_mat)
			prop_meshes[k] = m
	_lp.call("prop_glbs")
	# Street/park trees: TreeKit species (replace the single glTF tree).
	for sp in TreeKit.SPECIES:
		prop_meshes["tree_" + sp] = TreeKit.mesh(sp)
		TreeKit.near_mesh(sp)  # warm resource cache under the loading screen
	for mode in 2:
		var gm := ShaderMaterial.new()
		gm.shader = load("res://src/world/shaders/lamp_glow.gdshader")
		gm.set_shader_parameter("mode", mode)
		var q: PrimitiveMesh
		if mode == 0:
			# (The pools are draped per chunk: _pool_arrays. This mesh only
			# carries their material.)
			q = PlaneMesh.new()
			(q as PlaneMesh).size = Vector2(1.0, 1.0)
		else:
			q = QuadMesh.new()
			(q as QuadMesh).size = Vector2(1.8, 1.8)
		q.material = gm
		_glow_mats.append(gm)
		_glow_meshes.append(q)
	_lp.call("trees+glow")
	var shader: Shader = load("res://src/world/shaders/traffic.gdshader")
	# (~3 s on a VPS core, the bulk of this step. On the main thread: merging
	# a glTF body reads and writes mesh arrays through the RenderingServer,
	# which a worker would wait on frame by frame – tried, 3.5× slower. Paced
	# between meshes instead so the splash keeps moving.)
	for kind in CAR_KINDS:
		var b: Array = await _car_kind_meshes(kind, shader)
		car_meshes.append(b[0])
		car_moving_meshes.append(b[1])
		car_mid_meshes.append(b[2])
		car_far_meshes.append(b[3])
	# Four body types (tools/blender/build_street.py), one surface each;
	# pedestrian.gdshader colours and poses them from their UVs.
	# Far walkers from the current hero too (crowd_far.glb, build_crowd.py at
	# ~900 tris): the old four-body pedestrians.glb read as a different, older
	# game next to the near crowd (2026-11-21). Same part/limb encoding.
	_lp.call("cars")
	walker_meshes = _load_meshes("crowd_far") if ResourceLoader.exists("res://assets/models/crowd_far.glb") else _load_meshes("pedestrians")
	if not walker_meshes.is_empty():
		var wsh: Shader = load("res://src/world/shaders/pedestrian.gdshader")
		_walker_mat_male = ShaderMaterial.new()
		_walker_mat_male.shader = wsh
		_walker_mat_male.set_shader_parameter("crowd_radius", walker_crowd_radius)
		_walker_mat_male.set_shader_parameter("pivot_k", 1.0)
		_walker_mat_female = ShaderMaterial.new()
		_walker_mat_female.shader = wsh
		_walker_mat_female.set_shader_parameter("crowd_radius", walker_crowd_radius)
		_walker_mat_female.set_shader_parameter("pivot_k", 0.925)
		walker_mesh = walker_meshes[0]
	_lp.call("walkers")
	_walk_paths = _pavement_paths()
	_lp.call("pavement_paths")
	for k in FURNITURE:
		var fm := _load_mesh(k)
		if fm:
			_furn_src[k] = _flatten_colors(fm)
	# Procedural street clutter and district banners (StreetClutter).
	for k in StreetClutter.kinds():
		_furn_src[k] = StreetClutter.build(k)
	_lp.call("furniture+clutter")
	_load_foliage()
	_lp.call("foliage")
	if ResourceLoader.exists("res://src/world/shaders/furniture.gdshader"):
		var fsh := ShaderMaterial.new()
		fsh.shader = load("res://src/world/shaders/furniture.gdshader")
		furniture_mat = fsh
	else:
		var fm_std := StandardMaterial3D.new()
		fm_std.vertex_color_use_as_albedo = true
		fm_std.vertex_color_is_srgb = true
		fm_std.roughness = 0.75
		furniture_mat = fm_std
	_shadow_mat = StandardMaterial3D.new()
	_shadow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_furniture_by_chunk = _place_furniture()
	_lp.call("place_furniture")


## One traffic kind's [near, near moving, mid, far] meshes, pacing the
## launch between them.
func _car_kind_meshes(kind: Array, shader: Shader) -> Array:
	var tree := get_tree()
	# Near model: <body>_traffic.glb when there is one (the catalogue cars
	# are ~40k tris in full; a ~6k cut for traffic), else the body itself.
	var near_name := String(kind[2]) + "_traffic"
	var has_tr := ResourceLoader.exists(MODEL_VEH + near_name + ".glb")
	var cm := _traffic_car_mesh(near_name, shader, String(kind[2]), true, false) if has_tr \
		else _traffic_car_mesh(String(kind[2]), shader, "", true, false)
	if cm == null:  # (the old low-detail model as a fallback)
		cm = _legacy_car_mesh(String(kind[0]), shader)
	await LoadPacer.pace(tree)
	# Near moving traffic: omit static wheels (NearTrafficPool animates them
	# with spin + front-wheel steering) and include the night dipped-beam grid.
	var cm_mov := _traffic_car_mesh(near_name, shader, String(kind[2]), false, true) if has_tr \
		else _traffic_car_mesh(String(kind[2]), shader, "", false, true)
	await LoadPacer.pace(tree)
	var mid := _traffic_car_mesh(String(kind[2]) + "_lod1", shader, String(kind[2]), true, false)
	await LoadPacer.pace(tree)
	return [cm, cm_mov if cm_mov else cm, mid if mid else cm, _car_far_mesh(cm) if cm else null]


## Body + cabin boxes sized from the full model, sharing its paint and glass
## materials (so the GPU drive, instance colour and taxi yellow still apply).
## A traffic car: the Never Stop civilian body with four light wheels (a
## 16-sided tyre and a hub disc, not the 1.5k-triangle player wheel), all
## merged into one mesh with a surface per look. Front along -Z like the
## old models; ground at y = 0.
## A traffic cut's texture bake: its own, else (2026-11-27) the full body's –
## lod1.py's decimation keeps UV2, so the civ_*_traffic cuts share the bake
## of the model they were cut from.
static func _traffic_bake(body: String, dims_of: String) -> Texture2D:
	var t := VehicleTex.bake(body)
	if t == null and dims_of != "" and body.ends_with("_traffic"):
		t = VehicleTex.bake(dims_of)
	return t


func _traffic_car_mesh(body: String, shader: Shader, dims_of := "", include_wheels := true, include_beam := false) -> Mesh:
	var path := "res://assets/vehicles/%s.glb" % body
	var d: Dictionary = BodyDims.DIMS.get(dims_of if dims_of != "" else body, {})
	if not ResourceLoader.exists(path) or d.is_empty():
		return null
	var inst := (load(path) as PackedScene).instantiate()
	var mis := inst.find_children("*", "MeshInstance3D", true, false)
	var src: Mesh = (mis[0] as MeshInstance3D).mesh if mis.size() > 0 else null
	inst.free()
	if src == null:
		return null
	var tools := {}   # group -> SurfaceTool
	var looks := {}   # group -> TRAFFIC_MATS entry
	var add := func(group_look: Array) -> SurfaceTool:
		var g: String = group_look[0]
		if not tools.has(g):
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			tools[g] = st
			looks[g] = group_look
		return tools[g]
	# Sealed fleet shells (ws_fleet.py: panes laid on the painted shell, no
	# cabin) get opaque tinted glass: see-through glass showed the paint
	# behind it as body-coloured windows. Bodies with a cabin keep clear glass.
	var sealed := true
	for i in src.get_surface_count():
		var sm0 := src.surface_get_material(i)
		if sm0 and String(sm0.resource_name) == "interior":
			sealed = false
	if body.ends_with("_lod1"):
		# The ~1k-triangle mid level has no cabin left to see: opaque glass
		# with the traced cabin there; the real one from the near level in.
		sealed = true
	for i in src.get_surface_count():
		var m := src.surface_get_material(i)
		var n := String(m.resource_name) if m else ""
		# Traffic uses opaque reflective glass for both imported pane types.
		var look: Array = TRAFFIC_MATS.get("glass" if n == "glass_clear" else n, TRAFFIC_DARK)
		(add.call(look) as SurfaceTool).append_from(_surface_mesh(src, i), 0, Transform3D.IDENTITY)
	var aabb := src.get_aabb()
	var beam_fz := aabb.position.z if include_beam else 0.0
	var beam_w := float(d["W"]) if include_beam else 0.0
	if not include_wheels:
		return _commit_traffic(tools, looks, shader, beam_fz, beam_w, aabb, _traffic_bake(body, dims_of), sealed)
	var wr: float = d["wheel_r"]
	var tw: float = d["tyre_w"]
	var track: float = float(d["W"]) - tw - 0.05
	# The light alloy (ws_fleet wheel_traffic: ~430 triangles, radius 1, width
	# 0.44, axle X, face +X); the mid LOD keeps the plain cylinders.
	var wpath := "res://assets/vehicles/wheel_traffic.glb"
	if not body.ends_with("_lod1") and ResourceLoader.exists(wpath):
		var wi := (load(wpath) as PackedScene).instantiate()
		var wmis := wi.find_children("*", "MeshInstance3D", true, false)
		var wm: Mesh = (wmis[0] as MeshInstance3D).mesh if wmis.size() > 0 else null
		wi.free()
		if wm:
			for az in d["axles"]:
				for side in [-1.0, 1.0]:
					var wb := Basis.from_scale(Vector3(tw / 0.44, wr, wr))
					if side < 0.0:
						wb = Basis(Vector3.UP, PI) * wb
					var wxf := Transform3D(wb, Vector3(side * track * 0.5, wr, -float(az)))
					for si in wm.get_surface_count():
						var smat := wm.surface_get_material(si)
						var sn := String(smat.resource_name) if smat else ""
						(add.call(TRAFFIC_MATS.get(sn, TRAFFIC_DARK)) as SurfaceTool).append_from(_surface_mesh(wm, si, true), 0, wxf)
			return _commit_traffic(tools, looks, shader, beam_fz, beam_w, aabb, _traffic_bake(body, dims_of), sealed)
	var tyre := CylinderMesh.new()
	tyre.top_radius = wr
	tyre.bottom_radius = wr
	tyre.height = tw
	tyre.radial_segments = 16
	tyre.rings = 1
	var hub := CylinderMesh.new()
	hub.top_radius = wr * 0.56
	hub.bottom_radius = wr * 0.56
	hub.height = tw + 0.012
	hub.radial_segments = 12
	hub.rings = 1
	for az in d["axles"]:
		for side in [-1.0, 1.0]:
			var xf := Transform3D(Basis(Vector3.BACK, PI * 0.5), Vector3(side * track * 0.5, wr, -float(az)))
			(add.call(TRAFFIC_MATS["tyre"]) as SurfaceTool).append_from(_white_uv2(tyre), 0, xf)
			(add.call(TRAFFIC_MATS["rim"]) as SurfaceTool).append_from(_white_uv2(hub), 0, xf)
	return _commit_traffic(tools, looks, shader, beam_fz, beam_w, aabb, _traffic_bake(body, dims_of), sealed)


const BEAM_SHADER := preload("res://src/world/shaders/traffic_beam.gdshader")
const AO_SHADER := preload("res://src/world/shaders/traffic_ao.gdshader")


## The headlight beam ahead of a moving car: a grid on the road ahead of
## the bumper (front along -Z), UV.y 0 at the car .. 1 at the far end, UV.x
## across. traffic_path_beam.gdshader lays every row on the lane the car is
## about to drive, so the beam follows crests, dips and bends. (The old beam
## was one flat quad in the car's plane: over a crest or into a dip it
## floated or vanished – the user asked for those gone on 2026-11-18. Parked
## cars' beams collapse: traffic_beam.gdshader.)
const BEAM_REACH := 35.0
const BEAM_ROWS := 9
const BEAM_COLS := 6

static func _beam_grid(st: SurfaceTool, front_z: float, w: float) -> void:
	var pts: Array = []
	for j in BEAM_ROWS + 1:
		var t := pow(float(j) / BEAM_ROWS, 1.3)   # (rows closer near the car)
		var half := lerpf(w * 0.48, w * 1.9, t)
		var row: Array = []
		for i in BEAM_COLS + 1:
			var u := float(i) / BEAM_COLS
			row.append([Vector3((u - 0.5) * 2.0 * half, 0.05, front_z - 0.3 - t * BEAM_REACH), Vector2(u, t)])
		pts.append(row)
	for j in BEAM_ROWS:
		for i in BEAM_COLS:
			for q in [pts[j][i], pts[j][i + 1], pts[j + 1][i + 1], pts[j][i], pts[j + 1][i + 1], pts[j + 1][i]]:
				st.set_normal(Vector3.UP)
				st.set_uv(q[1])
				st.add_vertex(q[0])


func _commit_traffic(tools: Dictionary, looks: Dictionary, shader: Shader, front_z := 0.0, width := 0.0, body := AABB(), bake: Texture2D = null, sealed := false) -> ArrayMesh:
	var out := ArrayMesh.new()
	if body.size.x > 0.5:
		# Contact shadow: a soft ellipse a little wider/longer than the body.
		var ast := SurfaceTool.new()
		ast.begin(Mesh.PRIMITIVE_TRIANGLES)
		var c := body.get_center()
		var hx := body.size.x * 0.62
		var hz := body.size.z * 0.58
		var q := [[Vector3(c.x - hx, 0.035, c.z - hz), Vector2(0, 0)], [Vector3(c.x + hx, 0.035, c.z - hz), Vector2(1, 0)],
			[Vector3(c.x + hx, 0.035, c.z + hz), Vector2(1, 1)], [Vector3(c.x - hx, 0.035, c.z + hz), Vector2(0, 1)]]
		for k in [0, 1, 2, 0, 2, 3]:
			ast.set_normal(Vector3.UP)
			ast.set_uv(q[k][1])
			ast.add_vertex(q[k][0])
		ast.commit(out)
		var am := ShaderMaterial.new()
		am.shader = AO_SHADER
		out.surface_set_material(out.get_surface_count() - 1, am)
	if width > 0.0:
		var bst := SurfaceTool.new()
		bst.begin(Mesh.PRIMITIVE_TRIANGLES)
		_beam_grid(bst, front_z, width)
		bst.commit(out)
		var bm := ShaderMaterial.new()
		bm.shader = BEAM_SHADER
		out.surface_set_material(out.get_surface_count() - 1, bm)
	for g in tools:
		var look: Array = looks[g]
		(tools[g] as SurfaceTool).commit(out)
		var sm := ShaderMaterial.new()
		sm.shader = preload("res://src/world/shaders/traffic_glass.gdshader") if g == "glass" and not sealed else shader
		sm.set_shader_parameter("tint", look[1])
		sm.set_shader_parameter("use_instance_color", g == "paint")
		sm.set_shader_parameter("finish", {"paint": 1, "paint2": 1, "glass": 2, "chrome": 3}.get(g, 0))
		sm.set_shader_parameter("emission", look[2])
		sm.set_shader_parameter("roughness", look[3])
		if g == "glass" and sealed and body.size.x > 0.5:
			# See-through windows on the sealed shell: a traced cabin
			# (fake_cabin.gdshaderinc), 2026-11-26.
			sm.set_shader_parameter("sealed", true)
			sm.set_shader_parameter("body_min", body.position)
			sm.set_shader_parameter("body_max", body.end)
		if bake:
			# The kind's Blender bake on UV2 (VehicleTex): AO in the shut lines,
			# arches and grille; no sky in the recesses.
			sm.set_shader_parameter("bake_tex", bake)
			sm.set_shader_parameter("has_bake", true)
		out.surface_set_material(out.get_surface_count() - 1, sm)
	return out


static func _surface_mesh(m: Mesh, i: int, white_uv2 := false) -> ArrayMesh:
	var a := ArrayMesh.new()
	var arr := m.surface_get_arrays(i)
	if white_uv2:
		_fill_uv2(arr)
	a.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return a


## Parts merged into a traffic body without a bake of their own (wheels,
## far boxes) sample the white texel every vehicle bake keeps free.
static func _fill_uv2(arr: Array) -> void:
	var n := (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	var uv2 := PackedVector2Array()
	uv2.resize(n)
	uv2.fill(VehicleTex.WHITE_UV2)
	arr[Mesh.ARRAY_TEX_UV2] = uv2
	if arr[Mesh.ARRAY_TEX_UV] == null:
		var uv := PackedVector2Array()
		uv.resize(n)
		arr[Mesh.ARRAY_TEX_UV] = uv


static func _white_uv2(prim: PrimitiveMesh) -> ArrayMesh:
	var a := ArrayMesh.new()
	var arr := prim.get_mesh_arrays()
	_fill_uv2(arr)
	a.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return a


## The old build_cars.py traffic model (only if a Never Stop body is missing).
func _legacy_car_mesh(name: String, shader: Shader) -> Mesh:
	var car := _load_mesh(name)
	if car == null:
		return null
	var cm: Mesh = car.duplicate()
	for i in cm.get_surface_count():
		var src := cm.surface_get_material(i)
		var sm := ShaderMaterial.new()
		sm.shader = shader
		var n := String(src.resource_name) if src else ""
		if src is BaseMaterial3D:
			sm.set_shader_parameter("tint", (src as BaseMaterial3D).albedo_color)
		sm.set_shader_parameter("use_instance_color", n == "paint")
		sm.set_shader_parameter("finish", 1 if n == "paint" else (2 if n == "car_glass" else 0))
		sm.set_shader_parameter("emission", 2.0 if n.begins_with("lamp") else 0.0)
		sm.set_shader_parameter("roughness", 0.25 if n == "car_glass" else 0.45)
		cm.surface_set_material(i, sm)
	return cm


static func _car_far_mesh(full: Mesh) -> Mesh:
	var paint: Material
	var glass: Material
	var bb := AABB()
	var first := true
	for i in full.get_surface_count():
		var m := full.surface_get_material(i) as ShaderMaterial
		if m == null or m.shader == BEAM_SHADER or m.shader == AO_SHADER:
			continue   # (the headlight beam: not part of the body's size or looks)
		var verts: PackedVector3Array = full.surface_get_arrays(i)[Mesh.ARRAY_VERTEX]
		for v in verts:
			if first:
				bb = AABB(v, Vector3.ZERO)
				first = false
			else:
				bb = bb.expand(v)
		if m.get_shader_parameter("use_instance_color"):
			paint = m
		elif m.get_shader_parameter("finish") == 2:
			glass = m
	var h := bb.size.y
	var c := bb.get_center()
	var out := ArrayMesh.new()
	for part in [[Vector3(bb.size.x * 0.96, h * 0.42, bb.size.z * 0.98), Vector3(c.x, bb.position.y + h * 0.34, c.z), paint],
			[Vector3(bb.size.x * 0.84, h * 0.4, bb.size.z * 0.5), Vector3(c.x, bb.position.y + h * 0.74, c.z + bb.size.z * 0.04), glass]]:
		# Only the traffic shader decodes the instance's lane transform.
		if part[2] == null:
			continue
		var box := BoxMesh.new()
		box.size = part[0]
		var arr := box.get_mesh_arrays()
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		for j in v.size():
			v[j] += part[1]
		arr[Mesh.ARRAY_VERTEX] = v
		_fill_uv2(arr)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		out.surface_set_material(out.get_surface_count() - 1, part[2])
	return out


## One mesh's surfaces flattened into a single vertex-coloured array set.
static func _flatten_colors(m: Mesh) -> Array:
	var v := PackedVector3Array()
	var nrm := PackedVector3Array()
	var col := PackedColorArray()
	var idx := PackedInt32Array()
	for i in m.get_surface_count():
		var a := m.surface_get_arrays(i)
		var mat := m.surface_get_material(i) as BaseMaterial3D
		var c := mat.albedo_color if mat else Color.WHITE
		var base := v.size()
		v.append_array(a[Mesh.ARRAY_VERTEX])
		nrm.append_array(a[Mesh.ARRAY_NORMAL])
		for j in (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size():
			col.append(c)
		for j in a[Mesh.ARRAY_INDEX]:
			idx.append(base + j)
	return [v, nrm, col, idx]


## Street furniture along every built-up block (not parks or dock basins):
## kerbside bins, bollards, hydrants and corner street signs; benches,
## planters and – on avenues – bus shelters back by the building line.
## Placement walks each block edge with its own RNG (the layout's random
## streams are untouched), keeps clear of junction corners, streetlights and
## the two pedestrian walking lines (1.7 m / 3.0 m in from the kerb).
func _place_furniture() -> Dictionary:
	var out := {}
	# (City Empire: keep shop doorways clear of benches, bins and bollards.)
	var doors: Array = []
	if layout.get("premises") != null:
		for u in layout.premises.units:
			var dp := Premises.door_point(u)
			doors.append(Vector2(dp.x, dp.z))
	for blk in layout.blocks:
		if blk["kind"] == "park":
			# Scatter real 3D grass blade tufts & sculpted shrubs along park borders and lawns.
			var ppoly: PackedVector2Array = blk["poly"]
			var pc := CityRoads._centroid(ppoly)
			var prng := RandomNumberGenerator.new()
			prng.seed = hash(Vector2i(int(pc.x), int(pc.y))) ^ 0x6a55
			var psimple := CityRoads._simplify(CityLayout._closed(ppoly), 1.5)
			psimple.remove_at(psimple.size() - 1)
			for ei in psimple.size():
				var o: Vector2 = psimple[ei]
				var e: Vector2 = psimple[(ei + 1) % psimple.size()] - o
				var length := e.length()
				if length < 8.0:
					continue
				var along := e / length
				var nrm := Vector2(along.y, -along.x)
				if not Geometry2D.is_point_in_polygon(o + along * length * 0.5 + nrm * 0.5, ppoly):
					nrm = -nrm
				var pd := 1.8
				while pd < length - 1.8:
					var inset := prng.randf_range(0.55, 2.8)
					var p2 := o + along * pd + nrm * inset
					if Geometry2D.is_point_in_polygon(p2, ppoly):
						var key := Vector2i(floori(p2.x / CHUNK), floori(p2.y / CHUNK))
						if not out.has(key):
							out[key] = []
						var kind := "hedge_cluster" if prng.randf() < 0.24 else "grass_tuft"
						var sc := prng.randf_range(0.85, 1.35) if kind == "grass_tuft" else prng.randf_range(0.82, 1.25)
						var b := Basis(Vector3.UP, prng.randf() * TAU).scaled(Vector3(sc, sc, sc))
						out[key].append([kind, Transform3D(b, Vector3(p2.x, layout.ground_y(p2.x, p2.y), p2.y))])
					pd += prng.randf_range(2.6, 5.4)
			# Across the lawn too (it was a flat green sheet inside the border):
			# low clumps of long grass and the odd shrub, one per ~140 m².
			var pbb := Rect2(ppoly[0], Vector2.ZERO)
			for v in ppoly:
				pbb = pbb.expand(v)
			var clumps := int(pbb.get_area() / 140.0)
			for ci in clumps:
				var cq := Vector2(prng.randf_range(pbb.position.x, pbb.end.x), prng.randf_range(pbb.position.y, pbb.end.y))
				if not Geometry2D.is_point_in_polygon(cq, ppoly):
					continue
				var key := Vector2i(floori(cq.x / CHUNK), floori(cq.y / CHUNK))
				if not out.has(key):
					out[key] = []
				var shrub := prng.randf() < 0.1
				for t in (1 if shrub else prng.randi_range(2, 5)):
					var q := cq + Vector2(prng.randf_range(-1.4, 1.4), prng.randf_range(-1.4, 1.4))
					var sc := prng.randf_range(0.8, 1.3)
					out[key].append(["hedge_cluster" if shrub else "grass_tuft",
						Transform3D(Basis(Vector3.UP, prng.randf() * TAU).scaled(Vector3(sc, sc, sc)), Vector3(q.x, layout.ground_y(q.x, q.y), q.y))])
			continue
		if blk["kind"] not in ["block", "plaza"]:
			continue
		var poly: PackedVector2Array = blk["poly"]
		var c := CityRoads._centroid(poly)
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(Vector2i(int(c.x), int(c.y))) ^ 0xf00d
		# (Clutter has its own stream: the furniture above stays where it was.)
		var rng2 := RandomNumberGenerator.new()
		rng2.seed = hash(Vector2i(int(c.x), int(c.y))) ^ 0x7c1a
		var dist := layout.district(c.x, c.y)
		var worn := 1.0 if (dist == "docks" or layout.is_mainland) else (0.25 if dist == "cbd" else 0.6)
		# Curved kerbs are sampled every few metres: merge them into runs.
		var simple := CityRoads._simplify(CityLayout._closed(poly), 1.5)
		simple.remove_at(simple.size() - 1)
		var full := poly
		poly = simple
		for ei in poly.size():
			var o: Vector2 = poly[ei]
			var e: Vector2 = poly[(ei + 1) % poly.size()] - o
			var length := e.length()
			if length < 16.0:
				continue
			var along := e / length
			var nrm := Vector2(along.y, -along.x)  # towards the road
			if Geometry2D.is_point_in_polygon(o + along * length * 0.5 + nrm * 0.5, poly):
				nrm = -nrm
			var inward := -nrm
			var basis := Basis.looking_at(Vector3(nrm.x, 0, nrm.y), Vector3.UP)  # front faces the road
			var fw: Vector4 = layout.roads.field_at(o + along * length * 0.5 + nrm * 3.0)
			var avenue := absf(fw.y) * 2.0 > 20.0
			var put := func(kind: String, d: float, inset: float, yaw := 0.0):
				var p2 := o + along * d + inward * inset
				if not Geometry2D.is_point_in_polygon(p2, full):
					return
				for dp: Vector2 in doors:
					if dp.distance_to(p2) < 4.5:
						return
				var key := Vector2i(floori(p2.x / CHUNK), floori(p2.y / CHUNK))
				if not out.has(key):
					out[key] = []
				out[key].append([kind, Transform3D(basis * Basis(Vector3.UP, yaw), Vector3(p2.x, layout.ground_y(p2.x, p2.y), p2.y))])
			# Corner street sign at the start of every other edge.
			if ei % 2 == 0:
				put.call("sign_post", 2.2, 0.5, PI * 0.25)
			# Kerbside line, clear of the street lights (every 32 m from 8 m).
			var d := 7.0 + rng.randf_range(0.0, 6.0)
			while d < length - 7.0:
				var lamp_d := fposmod(d - 8.0, 32.0)
				if lamp_d > 1.5 and lamp_d < 30.5:
					var roll := rng.randf()
					if roll < 0.32:
						put.call("bin", d, 0.55)
						if rng2.randf() < 0.45 * worn:
							put.call("litter", d + 0.9, 0.8, rng2.randf() * TAU)
					elif roll < 0.44:
						put.call("hydrant", d, 0.5, PI * 0.5)
					elif roll < 0.58:
						put.call("bollard", d, 0.45)
						put.call("bollard", d + 1.4, 0.45)
					elif rng2.randf() < 0.12:
						# A street cabinet at the back of the kerb strip.
						put.call("utility_box", d, 0.55, PI)
				d += rng.randf_range(11.0, 22.0)
			# Building line: one bus shelter per boulevard edge, benches/planters.
			var shelter_at := length * rng.randf_range(0.35, 0.65) if avenue and length > 40.0 and rng.randf() < 0.7 else -100.0
			if shelter_at > 0.0:
				put.call("bus_shelter", shelter_at, 3.95)
			d = 12.0 + rng.randf_range(0.0, 10.0)
			while d < length - 10.0:
				if absf(d - shelter_at) > 5.0:
					var roll := rng.randf()
					if roll < 0.4:
						put.call("bench", d, 4.1)
					elif roll < 0.6:
						put.call("planter", d, 4.0)
					elif rng2.randf() < 0.14 * worn:
						# Deliveries left by a shopfront (more in the older quarters).
						put.call("crates", d, 4.15, rng2.randf_range(-0.2, 0.2))
				d += rng.randf_range(16.0, 34.0)
	# District banners on every other street light: each quarter its own
	# colours, so streets are recognisable without the map. (Not on the
	# quiet residential streets.)
	for pr in layout.props:
		if pr[0] != "streetlight":
			continue
		var lxf: Transform3D = pr[1]
		var lp := lxf.origin
		if absi(hash(Vector2i(int(lp.x), int(lp.z)))) % 2 == 1 or layout.block_at(lp.x, lp.z) < 0:
			continue   # (only lamps on a pavement block: not the esplanade's)
		var dk := layout.district(lp.x, lp.z)
		if layout.is_mainland:
			dk = "shops" if dk != "suburb" else ""
		if dk == "" or not StreetClutter.BANNERS.has(dk):
			continue
		var bkey := Vector2i(floori(lp.x / CHUNK), floori(lp.z / CHUNK))
		if not out.has(bkey):
			out[bkey] = []
		out[bkey].append(["banner_" + dk, lxf])
	for item in layout.public_furniture:
		var p: Vector3 = item[1].origin
		var key := Vector2i(floori(p.x / CHUNK), floori(p.z / CHUNK))
		if not out.has(key):
			out[key] = []
		out[key].append(item)
	# Waterfront headlands & coastal promenade: scatter 3D grass tufts & shrubs on
	# Landforms slopes, plus benches, planters & bollards along the north/coastal esplanade.
	if not layout.is_mainland and Landforms.enabled:
		var crng := RandomNumberGenerator.new()
		crng.seed = layout.seed ^ 0x5ea1
		for f: Dictionary in Landforms.forms(layout):
			var pts: PackedVector2Array = f.get("outline", PackedVector2Array())
			var ftop: float = float(f.get("top", 3.0))
			if pts.size() < 4:
				continue
			var fc := CityRoads._centroid(pts)
			for i in pts.size():
				var a: Vector2 = pts[i]
				var b: Vector2 = pts[(i + 1) % pts.size()]
				var seg := a.distance_to(b)
				if seg < 4.0:
					continue
				var steps := maxi(1, int(seg / 5.5))
				for si in steps:
					var p2 := a.lerp(b, (float(si) + crng.randf_range(0.15, 0.85)) / float(steps))
					var inward := (fc - p2).normalized()
					for ring_d: float in [crng.randf_range(2.2, 6.0), crng.randf_range(7.0, 16.0)]:
						var gp: Vector2 = p2 + inward * ring_d
						if not Geometry2D.is_point_in_polygon(gp, pts):
							continue
						var key := Vector2i(floori(gp.x / CHUNK), floori(gp.y / CHUNK))
						if not out.has(key):
							out[key] = []
						var kind := "hedge_cluster" if crng.randf() < 0.28 else "grass_tuft"
						var sc := crng.randf_range(0.95, 1.55) if kind == "grass_tuft" else crng.randf_range(0.9, 1.45)
						var bas := Basis(Vector3.UP, crng.randf() * TAU).scaled(Vector3(sc, sc, sc))
						out[key].append([kind, Transform3D(bas, Vector3(gp.x, ftop, gp.y))])
		# Coastal promenade furniture (benches, planters, bollards) facing the sea.
		var csmps: Array = BuildingMesher.shore_samples(layout.coast)
		var last_cs := -INF
		for sm in csmps:
			var sp: Vector2 = sm[0]
			var sn: Vector2 = sm[1]
			var ss: float = sm[2]
			if ss - last_cs < 18.0:
				continue
			last_cs = ss
			var inset := sp - sn * 2.2
			if SkyportIsland.under_bridge(inset.x, inset.y):
				continue
			if layout.is_water(Vector3(inset.x, 0.0, inset.y)):
				continue
			var key := Vector2i(floori(inset.x / CHUNK), floori(inset.y / CHUNK))
			if not out.has(key):
				out[key] = []
			var gy := layout.terrain.road_y(inset.x, inset.y) + CityTerrain.KERB
			var sea_basis := Basis.looking_at(Vector3(sn.x, 0.0, sn.y), Vector3.UP)
			var pick := int(ss / 18.0) % 3
			var fkind := "bench" if pick == 0 else ("planter" if pick == 1 else "bollard")
			out[key].append([fkind, Transform3D(sea_basis, Vector3(inset.x, gy, inset.y))])
	var footprint := {}
	var removed := 0
	for key in out:
		var safe: Array = []
		for item in out[key]:
			var kind := String(item[0])
			var xf: Transform3D = item[1]
			if kind not in ["bench", "planter", "bus_shelter", "bollard", "bin", "hydrant", "sign_post", "utility_box", "crates"]:
				safe.append(item)
				continue
			if not footprint.has(kind):
				var radius := 0.25
				for box in _prop_boxes(kind):
					var size: Vector3 = box[0]
					var centre: Vector3 = box[1]
					var extent := Vector2(absf(centre.x) + size.x * 0.5, absf(centre.z) + size.z * 0.5)
					radius = maxf(radius, extent.length())
				footprint[kind] = radius
			var scale := maxf(xf.basis.x.length(), xf.basis.z.length())
			var margin := float(footprint[kind]) * scale + 0.2
			var pos := Vector2(xf.origin.x, xf.origin.z)
			if not layout.roads.furniture_road_clear(pos, margin):
				removed += 1
				continue
			safe.append(item)
		out[key] = safe
	print("FURNITURE_ROAD_AUDIT removed=", removed, " mainland=", layout.is_mainland)
	return out


## Merged furniture arrays for one chunk (worker-thread safe: reads only).
## The chunk's card foliage: visible a little past the furniture (bushes
## are big enough to pop otherwise), no shadow beyond the near cascade.
func _add_foliage(root: Node3D, mesh: Mesh) -> void:
	if mesh == null or foliage_mat == null:
		return
	var fo := MeshInstance3D.new()
	fo.name = "Foliage"
	fo.mesh = mesh
	fo.material_override = foliage_mat
	fo.visibility_range_end = FURNITURE_RANGE + 60.0
	fo.visibility_range_end_margin = 30.0
	root.add_child(fo)


func _load_foliage() -> void:
	var path := "res://assets/models/foliage_kit.glb"
	if not ResourceLoader.exists(path):
		return
	var inst := (load(path) as PackedScene).instantiate()
	for mi in inst.find_children("*", "MeshInstance3D", true, false):
		var m := (mi as MeshInstance3D).mesh
		if m == null:
			continue
		var a := m.surface_get_arrays(0)
		var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		_fol_src[String(mi.name)] = [a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_NORMAL], a[Mesh.ARRAY_COLOR], a[Mesh.ARRAY_TEX_UV], idx]
	inst.free()
	foliage_mat = ShaderMaterial.new()
	foliage_mat.shader = load("res://src/world/shaders/foliage.gdshader")
	foliage_mat.set_shader_parameter("atlas", load("res://assets/world/foliage_atlas.png"))


## The foliage source for a furniture item (hedge_cluster: a bush picked by
## position, so neighbours differ), or [] for ordinary furniture.
func _foliage_for(kind: String, at: Vector3) -> Array:
	if _fol_src.is_empty():
		return []
	if kind == "grass_tuft":
		return _fol_src.get("grass_tuft", [])
	if kind == "hedge_cluster":
		var h := absi(hash(Vector2i(roundi(at.x * 3.0), roundi(at.z * 3.0))))
		return _fol_src.get(FOLIAGE_BUSHES[h % FOLIAGE_BUSHES.size()], [])
	return []


## A chunk's foliage as one mesh (arrays: built on the chunk thread).
func _foliage_arrays(key: Vector2i):
	var items: Array = chunk_furniture(key)
	if items.is_empty() or _fol_src.is_empty():
		return null
	var v := PackedVector3Array()
	var nrm := PackedVector3Array()
	var col := PackedColorArray()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	for it in items:
		var xf: Transform3D = it[1]
		var src := _foliage_for(String(it[0]), xf.origin)
		if src.is_empty():
			continue
		var base := v.size()
		for p in src[0]:
			v.append(xf * p)
		for q in src[1]:
			nrm.append((xf.basis * q).normalized())
		col.append_array(src[2])
		uv.append_array(src[3])
		for i in src[4]:
			idx.append(base + i)
	if v.is_empty():
		return null
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_NORMAL] = nrm
	a[Mesh.ARRAY_COLOR] = col
	a[Mesh.ARRAY_TEX_UV] = uv
	a[Mesh.ARRAY_INDEX] = idx
	return a


func _furniture_arrays(key: Vector2i):
	var items: Array = chunk_furniture(key)
	if items.is_empty() or _furn_src.is_empty():
		return null
	var v := PackedVector3Array()
	var nrm := PackedVector3Array()
	var col := PackedColorArray()
	var idx := PackedInt32Array()
	for it in items:
		var src: Array = _furn_src.get(it[0], [])
		if src.is_empty() or (not _fol_src.is_empty() and String(it[0]) in ["grass_tuft", "hedge_cluster"]):
			continue   # (card foliage: _foliage_arrays)
		var xf: Transform3D = it[1]
		var base := v.size()
		for p in src[0]:
			v.append(xf * p)
		for q in src[1]:
			nrm.append(xf.basis * q)
		col.append_array(src[2])
		for i in src[3]:
			idx.append(base + i)
	if v.is_empty():
		return null
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_NORMAL] = nrm
	a[Mesh.ARRAY_COLOR] = col
	a[Mesh.ARRAY_INDEX] = idx
	return a


# ------------------------------------------------------------- collision
## Collision mirrors the drawn city exactly (BuildingMesher.collision_boxes):
## roofs at the height they're drawn, cornices, parapets, plinths and awnings
## solid, the street at 0 and the raised pavements at their kerb height.
func _build_collision() -> void:
	var by_chunk := _by_chunk
	for key in by_chunk:
		var body := StaticBody3D.new()
		body.name = "Col_%d_%d" % [key.x, key.y]
		body.collision_layer = 1 | (1 << 1)
		body.collision_mask = 0
		for b in by_chunk[key]:
			var X := CityLayout.bxf(b)
			var turned := float(b.get("rot", 0.0)) != 0.0
			for box in BuildingMesher.collision_boxes(b):
				if turned:
					_add_box_xf(body, box, X)
				else:
					_add_box(body, box)
			for hull: PackedVector3Array in BuildingMesher.collision_hulls(b):
				var cp := ConvexPolygonShape3D.new()
				cp.points = hull
				var oid := body.create_shape_owner(body)
				body.shape_owner_set_transform(oid, X)
				body.shape_owner_add_shape(oid, cp)
		add_child(body)
	var street := StaticBody3D.new()
	street.name = "Street"
	street.collision_layer = 1 << 3
	street.collision_mask = 0
	street.add_to_group("street")
	# The ground follows the terrain: collide with exactly the triangles drawn
	# (streets, sloping pavements and kerbs, terraces and retaining walls).
	# Every chunk's ground on the worker pool (pure data), then collision on
	# the main thread from exactly those triangles.
	_ground_meshers.clear()
	_ground_meshers.resize(_all_keys.size())
	var task := WorkerThreadPool.add_group_task(_ground_task, _all_keys.size(), -1, true)
	WorkerThreadPool.wait_for_group_task_completion(task)
	for i in _all_keys.size():
		var gm: BuildingMesher = _ground_meshers[i]
		_add_faces(street, gm)
	_ground_meshers.clear()
	var og := BuildingMesher.new()
	for r in outer_ground_rects():
		og.terrain_patch(layout.terrain, r, 0.0, Color.WHITE, OUTER_STEP)
	_add_faces(street, og)
	# River wall along the promenade (the parapet drawn by add_ground).
	if not layout.is_mainland:
		# (Open where the headland parks join it: BuildingMesher.strait_quay_spans.)
		for span: Vector2 in BuildingMesher.strait_quay_spans(layout.island.position.y, layout.island.end.y):
			_add_box(street, AABB(Vector3(CityLayout.RIVER_EDGE, -4.0, span.x), Vector3(0.6, 5.1, span.y - span.x)))
	add_child(street)
	var water_floor := StaticBody3D.new()
	water_floor.name = "WaterFloor"
	water_floor.collision_layer = 1 << 3
	water_floor.add_to_group("street")
	water_floor.add_to_group("water")
	for w in layout.water:
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(w.size.x, 2.0, w.size.y)
		shape.shape = box
		shape.position = Vector3(w.get_center().x, -4.0, w.get_center().y)
		water_floor.add_child(shape)
	add_child(water_floor)
	# Set pieces: oriented beams and convex prisms (their boxes are buildings).
	var kit := StaticBody3D.new()
	kit.name = "SetPieceCol"
	kit.collision_layer = 1 | (1 << 1)
	kit.collision_mask = 0
	for ob in layout.kit_obbs:
		var cs := CollisionShape3D.new()
		var bs := BoxShape3D.new()
		bs.size = ob[1]
		cs.shape = bs
		cs.transform = ob[0]
		kit.add_child(cs)
	for hull in layout.kit_hulls:
		var cs2 := CollisionShape3D.new()
		var cv := ConvexPolygonShape3D.new()
		cv.points = hull
		cs2.shape = cv
		kit.add_child(cs2)
	add_child(kit)
	if not layout.kit_obbs_solid.is_empty():
		var solid := StaticBody3D.new()
		solid.name = "SetPieceSolid"
		solid.collision_layer = 1  # (no web layer: see CityLayout.kit_solid_only)
		solid.collision_mask = 0
		for ob in layout.kit_obbs_solid:
			var cs3 := CollisionShape3D.new()
			var bs3 := BoxShape3D.new()
			bs3.size = ob[1]
			cs3.shape = bs3
			cs3.transform = ob[0]
			solid.add_child(cs3)
		add_child(solid)


## Solid shapes for every drawn prop, in the prop's own frame:
## [size, centre] boxes (poles, trunks, units, furniture, cars).
func _prop_boxes(kind: String) -> Array:
	match kind:
		"streetlight":
			return [[Vector3(0.24, 7.0, 0.24), Vector3(0, 3.5, 0)]]
		"traffic_light":
			return [[Vector3(0.3, 6.2, 0.3), Vector3(0, 2.8, 0)]]
		"sign_post":
			return [[Vector3(0.14, 2.9, 0.14), Vector3(0, 1.45, 0)]]
		"tree", "tree_tall", "tree_oak", "tree_birch", "tree_pine":
			return [[Vector3(0.36, 2.6, 0.36), Vector3(0, 1.3, 0)]]
		"antenna":
			return [[Vector3(0.3, 14.3, 0.3), Vector3(0, 7.15, 0)]]
		"roof_hut", "crane":
			return []  # the layout's own boxes
	if kind in StreetClutter.NO_COLLISION:
		return []
	var m: Mesh = prop_meshes.get(kind)
	if m == null:
		var src: Array = _furn_src.get(kind, [])
		if src.is_empty():
			return []
		var bb := AABB((src[0] as PackedVector3Array)[0], Vector3.ZERO)
		for v in src[0]:
			bb = bb.expand(v)
		return [[bb.size, bb.get_center()]]
	var a := m.get_aabb()
	return [[a.size, a.get_center()]]


func _build_prop_collision() -> void:
	var car_boxes: Array = []
	for k in CAR_KINDS:
		var d: Dictionary = BodyDims.DIMS.get(String(k[2]), {})
		if not d.is_empty():
			var w := float(d["W"])
			var h := float(d["roof"])
			var l := float(d["L"])
			car_boxes.append([Vector3(w, h, l), Vector3(0.0, h * 0.5, 0.0)])
		else:
			car_boxes.append([Vector3(2.0, 1.45, 4.6), Vector3(0.0, 0.725, 0.0)])
	var cache := {}
	var keys := {}
	for k in _props_by_chunk:
		keys[k] = true
	for k in _furniture_by_chunk:
		keys[k] = true
	for k in _all_keys:
		keys[k] = true
	for key in keys:
		var body := StaticBody3D.new()
		body.name = "Props_%d_%d" % [key.x, key.y]
		body.collision_layer = PROPS_LAYER
		body.collision_mask = 0
		var solid := StaticBody3D.new()
		solid.name = "PropsSolid_%d_%d" % [key.x, key.y]
		solid.collision_layer = PROPS_LAYER | SOLID_LAYER
		solid.collision_mask = 0
		var items: Array = chunk_props(key) + chunk_furniture(key)
		for it in items:
			var kind: String = it[0]
			if kind in HUMAN_ONLY_PROPS:
				continue
			if not cache.has(kind):
				cache[kind] = _prop_boxes(kind)
			var target := solid if kind in SOLID_PROPS else body
			for bx in cache[kind]:
				var sh := _add_oriented_box(target, it[1], bx[0], bx[1])
				_shape_by_key[item_key((it[1] as Transform3D).origin)] = sh
		# Parked cars: solid to vehicles (you used to drive through them);
		# Wrecks turns one into a real car when you hit it.
		for pc in parked_cars(key):
			var bx: Array = car_boxes[int(pc[1])]
			_shape_by_key[item_key((pc[0] as Transform3D).origin)] = _add_oriented_box(solid, pc[0], bx[0], bx[1])
		for b2 in [body, solid]:
			if b2.get_shape_owners().size() > 0:
				add_child(b2)
			else:
				b2.free()


## Shared BoxShape3D pool (quantized to 2 cm) to avoid tens of thousands of duplicate physics shapes.
static var _box_shapes := {}


static func _shared_box(size: Vector3) -> BoxShape3D:
	var k := Vector3i(maxi(1, roundi(size.x * 50.0)), maxi(1, roundi(size.y * 50.0)), maxi(1, roundi(size.z * 50.0)))
	var bs: BoxShape3D = _box_shapes.get(k)
	if bs == null:
		bs = BoxShape3D.new()
		bs.size = Vector3(k.x * 0.02, k.y * 0.02, k.z * 0.02)
		_box_shapes[k] = bs
	return bs


## A box of `size` at `centre` in the frame `xf` (uniform scale baked into the size).
## Uses direct shape owners instead of CollisionShape3D nodes (~26k fewer SceneTree nodes).
static func _add_oriented_box(body: StaticBody3D, xf: Transform3D, size: Vector3, centre: Vector3) -> Array:
	var sc := xf.basis.get_scale()
	var oid := body.create_shape_owner(body)
	body.shape_owner_set_transform(oid, Transform3D(xf.basis.orthonormalized(), xf * centre))
	body.shape_owner_add_shape(oid, _shared_box(size * sc))
	return [body, oid]


static func item_key(p: Vector3) -> Vector3i:
	return Vector3i(roundi(p.x * 10.0), roundi(p.y * 10.0), roundi(p.z * 10.0))


## Something knocked down or driven off: gone from drawing and collision.
func break_item(p: Vector3) -> void:
	var k := item_key(p)
	_prop_lock.lock()
	broken[k] = true
	_prop_lock.unlock()
	_invalidate_cached_props(p)
	var entry = _shape_by_key.get(k)
	if entry is Array and entry.size() == 2 and is_instance_valid(entry[0]):
		(entry[0] as StaticBody3D).call_deferred("shape_owner_set_disabled", int(entry[1]), true)


## Puts a driven-off parked car back (a near miss that never touched it).
func unbreak_item(p: Vector3) -> void:
	var k := item_key(p)
	_prop_lock.lock()
	broken.erase(k)
	_prop_lock.unlock()
	_invalidate_cached_props(p)
	var entry = _shape_by_key.get(k)
	if entry is Array and entry.size() == 2 and is_instance_valid(entry[0]):
		(entry[0] as StaticBody3D).call_deferred("shape_owner_set_disabled", int(entry[1]), false)


func _invalidate_cached_props(p: Vector3) -> void:
	var key := CityLayout.chunk_of(Vector2(p.x, p.z))
	var cached: Node = _chunk_cache.get(key)
	if is_instance_valid(cached):
		_chunk_cache.erase(key)
		_chunk_cache_order.erase(key)
		_retire_chunks.append(cached)


func _broken_snapshot() -> Dictionary:
	_prop_lock.lock()
	var items := broken.duplicate()
	_prop_lock.unlock()
	return items


## Rebuilds a loaded chunk's props and furniture (after something broke).
## (2026-11-27 engine pass) The arrays are made on a worker; only the node
## swap happens here – this was a 45–50 ms stall each time a car knocked
## over a lamp post or a bench.
var _refreshing := {}      # chunk key -> worker task
var _refresh_again := {}


func refresh_props(key: Vector2i) -> void:
	if not _loaded.has(key):
		return
	if not is_inside_tree():
		# (Tools and tests: nobody is driving, and the world may be freed
		# right after – a worker must never outlive it. Built in place.)
		_apply_refresh(key, _props_by_kind(key), _furniture_arrays(key), _foliage_arrays(key))
		return
	if _refreshing.has(key):
		_refresh_again[key] = true
		return
	_refreshing[key] = WorkerThreadPool.add_task(_refresh_worker.bind(key), false, "props refresh")


func _refresh_worker(key: Vector2i) -> void:
	var by_kind := _props_by_kind(key)
	var furn = _furniture_arrays(key)
	var fol = _foliage_arrays(key)
	_finish_refresh.call_deferred(key, by_kind, furn, fol)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for task in _refreshing.values():
			WorkerThreadPool.wait_for_task_completion(task)
		_refreshing.clear()


func _finish_refresh(key: Vector2i, by_kind: Dictionary, furn_arrays: Variant, fol_arrays: Variant) -> void:
	if not _refreshing.has(key):
		return   # (the world left the tree meanwhile; _exit_tree already waited)
	WorkerThreadPool.wait_for_task_completion(_refreshing[key])
	_refreshing.erase(key)
	if _refresh_again.has(key):
		_refresh_again.erase(key)
		refresh_props(key)   # (something else broke meanwhile: once more)
		return
	_apply_refresh(key, by_kind, furn_arrays, fol_arrays)


func _apply_refresh(key: Vector2i, by_kind: Dictionary, furn_arrays: Variant, fol_arrays: Variant) -> void:
	var root: Node3D = _loaded.get(key)
	if root == null:
		return
	for ch in root.get_children():
		if ch.name.begins_with("Props_") or ch.name == "Furniture" or ch.name == "LampHalos" or ch.name == "Foliage" or ch.name.begins_with("Signal"):
			root.remove_child(ch)
			ch.queue_free()
	_add_props_kinds(root, by_kind, null)   # (the ground pools stay: only the halos are rebuilt)
	_add_street_contacts(root, key)
	var furn := _mesh_from(furn_arrays)
	if furn:
		var fi := MeshInstance3D.new()
		fi.name = "Furniture"
		fi.mesh = furn
		fi.material_override = furniture_mat
		fi.visibility_range_end = FURNITURE_RANGE
		fi.visibility_range_end_margin = 20.0
		root.add_child(fi)
	_add_foliage(root, _mesh_from(fol_arrays))


## Rebuilds a loaded chunk's parked cars (one was driven off as a wreck).
func refresh_parked(key: Vector2i) -> void:
	var root: Node3D = _loaded.get(key)
	if root == null:
		return
	for ch in root.get_children():
		if ch.name.begins_with("Traffic_"):
			root.remove_child(ch)
			ch.queue_free()
	_add_traffic(root, key)
	_add_street_contacts(root, key)


static var _street_contact_mat: ShaderMaterial


## One feathered contact mesh per visible block, rebuilt from the same parked
## cars and furniture lists used by the renderer. The patches hug the slope.
func _add_street_contacts(root: Node3D, key: Vector2i) -> void:
	if layout == null or prop_density < 0.75:
		return
	var old := root.get_node_or_null("StreetContacts")
	if old:
		root.remove_child(old)
		old.queue_free()
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	var wrote := false
	for item: Array in parked_cars(key):
		wrote = _street_contact_quad(mesh, item[0], Vector2(2.65, 5.8), true) or wrote
	for item: Array in chunk_furniture(key):
		var size := Vector2.ZERO
		match String(item[0]):
			"bench":
				size = Vector2(2.15, 0.82)
			"bin", "bollard":
				size = Vector2(0.65, 0.64)
		if size != Vector2.ZERO:
			wrote = _street_contact_quad(mesh, item[1], size, false) or wrote
	if not wrote:
		return
	if _street_contact_mat == null:
		_street_contact_mat = ShaderMaterial.new()
		_street_contact_mat.shader = CarVisual.contact_shader()
		_street_contact_mat.set_shader_parameter("strength", 0.30)
	var instance := MeshInstance3D.new()
	instance.name = "StreetContacts"
	instance.mesh = mesh.commit()
	instance.material_override = _street_contact_mat
	instance.visibility_range_end = 86.0
	instance.visibility_range_end_margin = 12.0
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(instance)


func _street_contact_quad(mesh: SurfaceTool, placement: Transform3D, size: Vector2, road: bool) -> bool:
	var points := PackedVector3Array()
	var uvs := PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN])
	for uv in uvs:
		var local := (uv - Vector2.ONE * 0.5) * size
		var p := placement * Vector3(local.x, 0.0, local.y)
		var ground := layout.terrain.road_y(p.x, p.z) if road else layout.ground_y(p.x, p.z)
		if not is_finite(ground) or absf(p.y - ground) > 0.25:
			return false
		p.y = ground + 0.035
		points.append(p)
	for index in [0, 1, 2, 0, 2, 3]:
		mesh.set_uv(uvs[index])
		mesh.add_vertex(points[index])
	return true


static func _add_faces(body: StaticBody3D, m: BuildingMesher) -> void:
	if m.is_empty():
		return
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(m.faces())
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)


## A box in a building's frame (turned lots).
static func _add_box_xf(body: StaticBody3D, box: AABB, xf: Transform3D) -> void:
	if box.size.x <= 0.0 or box.size.y <= 0.0 or box.size.z <= 0.0:
		return
	var oid := body.create_shape_owner(body)
	body.shape_owner_set_transform(oid, xf * Transform3D(Basis(), box.get_center()))
	body.shape_owner_add_shape(oid, _shared_box(box.size))


static func _add_box(body: StaticBody3D, box: AABB) -> void:
	if box.size.x <= 0.0 or box.size.y <= 0.0 or box.size.z <= 0.0:
		return
	var oid := body.create_shape_owner(body)
	body.shape_owner_set_transform(oid, Transform3D(Basis(), box.get_center()))
	body.shape_owner_add_shape(oid, _shared_box(box.size))


## Ground outside the streamed chunks: the mainland across the strait.
func ground_rects() -> Array:
	return []  # (the mainland is its own world now; sea all round)


const OUTER_STEP := 400.0  # m: the mainland is level (the landform is clamped past its grid)


func outer_ground_rects() -> Array:
	var out: Array = []
	for r in ground_rects():
		out.append_array(CityLayout._subtract(r, grid_rect))
	return out


func _build_water() -> void:
	# Foam along the sea walls and quays (one transparent strip).
	if layout.coast.size() >= 3:
		# (Along the water's edge out on the beaches and rocks; it used to
		# follow the sea wall, buried under the shore.)
		var fe: Array = BuildingMesher.waterline_edges(layout) if Landforms.enabled else Shoreline.polygon_edges(layout.coast)
		add_child(Shoreline.build(fe))
	var m := BuildingMesher.new()
	for w in layout.water:
		if w in layout.basins:
			continue  # (the sea surface runs under the whole island and shows through the basins)
		var r: Rect2 = w
		# In tiles (200 m near the islands, 1 km beyond): one 470 x 5000 m
		# quad over the strait interpolated its world position so coarsely
		# that pale straight stripes ran along it near the quays.
		var x := r.position.x
		while x < r.end.x - 0.01:
			var tx := 200.0 if absf(x) < 3000.0 else 1000.0
			var x1 := minf(x + tx, r.end.x)
			var z := r.position.y
			while z < r.end.y - 0.01:
				var tz := 200.0 if absf(z) < 3000.0 and absf(x) < 3000.0 else 1000.0
				var z1 := minf(z + tz, r.end.y)
				m.top(x, z, x1, z1, -1.6, Color.WHITE, 0, 0, 0)
				z = z1
			x = x1
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, m.arrays())
	var mi := MeshInstance3D.new()
	mi.name = "Water"
	mi.mesh = mesh
	mi.material_override = water_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.layers = WaterMirror.LAYER   # (not in its own reflection)
	add_child(mi)


func _build_landmarks() -> void:
	var groups := {}
	for lm in layout.landmarks:
		if not groups.has(lm[0]):
			groups[lm[0]] = []
		groups[lm[0]].append(lm[1])
	for k in groups:
		var mesh: Mesh = prop_meshes.get(k)
		if mesh == null:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		mm.instance_count = groups[k].size()
		for i in groups[k].size():
			mm.set_instance_transform(i, groups[k][i])
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Landmark_" + k
		mmi.multimesh = mm
		add_child(mmi)
		# Landmarks collide with their exact surface (domes, crowns, the
		# viaduct's arches), not a box round them.
		var body := StaticBody3D.new()
		body.name = "LandmarkCol_" + k
		body.collision_layer = 1 | (1 << 1)
		body.collision_mask = 0
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(mesh.get_faces())
		for xf in groups[k]:
			var cs := CollisionShape3D.new()
			cs.shape = shape
			cs.transform = xf
			body.add_child(cs)
		add_child(body)


## Cranes and the bridge: one mesh per structure (own culling box), detailed
## lattices near, solid massing far. Always loaded – they're the skyline's
## landmarks and few in number. Collision comes from the layout boxes.
func _build_structures() -> void:
	for i in layout.structures.size():
		var s: Dictionary = layout.structures[i]
		var root := Node3D.new()
		root.name = "Structure_%s_%d" % [s["type"], i]
		for detailed in [true, false]:
			var m := BuildingMesher.new()
			m.add_structure(s, detailed)
			if m.is_empty():
				continue
			var mi := MeshInstance3D.new()
			mi.name = "Detail" if detailed else "Low"
			mi.mesh = _mesh_from(m.arrays())
			mi.material_override = building_mat
			if detailed:
				mi.visibility_range_end = detail_range
				mi.visibility_range_end_margin = 30.0
			else:
				mi.visibility_range_begin = detail_range
				mi.visibility_range_begin_margin = 30.0
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(mi)
		add_child(root)
		link_lods(root.get_node_or_null("Detail"), root.get_node_or_null("Low"))
		if s.has("kit_meshes"):
			InfraKit.place(root, s["kit_meshes"], 1400.0)   # (Blender piers: InfraKit)


## One visibility decision for a pair: separate AABB centres/margins can
## draw coplanar walls together or leave a gap. The far mesh owns hysteresis.
static func link_lods(near: GeometryInstance3D, far: GeometryInstance3D) -> void:
	if near == null or far == null:
		return
	near.visibility_range_end = 0.0
	near.visibility_range_end_margin = 0.0
	near.visibility_parent = near.get_path_to(far)


## Pigeon flocks circling over parks, plazas and a few rooftops – a little
## life in the sky. A tiny procedural bird; flight is all in the shader.
func _build_birds() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	# Body (thin diamond) and two wings, facing -Z, ~0.6 m span.
	for tri in [[Vector3(0, 0, -0.16), Vector3(0.05, 0, 0.0), Vector3(0, 0, 0.18)],
			[Vector3(0, 0, -0.16), Vector3(0, 0, 0.18), Vector3(-0.05, 0, 0.0)],
			[Vector3(0.04, 0, -0.06), Vector3(0.32, 0.02, 0.02), Vector3(0.04, 0, 0.07)],
			[Vector3(-0.04, 0, -0.06), Vector3(-0.04, 0, 0.07), Vector3(-0.32, 0.02, 0.02)]]:
		for v in tri:
			st.set_normal(Vector3.UP)
			st.add_vertex(v)
	var mesh := st.commit()
	var mat := ShaderMaterial.new()
	mat.shader = load("res://src/world/shaders/birds.gdshader")
	mesh.surface_set_material(0, mat)
	var rng := RandomNumberGenerator.new()
	rng.seed = layout.seed * 7
	var homes: Array = []
	for blk in layout.blocks:
		if blk["kind"] == "park":
			var pc := CityRoads._centroid(blk["poly"])
			homes.append(Vector3(pc.x, layout.ground_y(pc.x, pc.y) + rng.randf_range(18.0, 34.0), pc.y))
	for i in 10:
		var b: Dictionary = layout.buildings[rng.randi() % layout.buildings.size()]
		if b["kind"] == "normal":
			homes.append(CityLayout.top_center(b) + Vector3.UP * rng.randf_range(10.0, 22.0))
	for h in homes:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = mesh
		var n := rng.randi_range(6, 12)
		mm.instance_count = n
		var dir := 1.0 if rng.randf() < 0.5 else -1.0
		var base_r := rng.randf_range(10.0, 22.0)
		for i in n:
			var c := (h as Vector3) + Vector3(rng.randf_range(-2.0, 2.0), rng.randf_range(-2.5, 2.5), rng.randf_range(-2.0, 2.0))
			mm.set_instance_transform(i, Transform3D(Basis(), c))
			mm.set_instance_custom_data(i, Color(base_r + rng.randf_range(-3.0, 3.0), dir * rng.randf_range(0.45, 0.6),
				i * 0.35 + rng.randf_range(0.0, 0.2), rng.randf_range(0.5, 1.6)))
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Birds"
		mmi.multimesh = mm
		mmi.extra_cull_margin = 30.0
		mmi.visibility_range_end = 320.0
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)


## The road surface as a texture for the GPU-driven traffic and pedestrians
## (global shader uniforms ground_height / ground_rect). 2 m texels over the
## junction grid; clamped sampling continues it level beyond, like road_y.
func _bake_ground_height() -> void:
	var T := layout.terrain
	var cell := 2.0
	var r := Rect2(T.xs[0], T.zs[0], T.xs[-1] - T.xs[0], T.zs[-1] - T.zs[0])
	var tex := T.bake(r, cell)
	var w := tex.get_width()
	var h := tex.get_height()
	RenderingServer.global_shader_parameter_set(&"ground_height", tex)
	RenderingServer.global_shader_parameter_set(&"ground_rect",
		Vector4(r.position.x - cell * 0.5, r.position.y - cell * 0.5, cell * w, cell * h))


## The road field (CityRoads.bake_field) for ground.gdshader: lane paint,
## crossings, kerbs and paving all follow the real roads, curves included.
func _bake_street_maps() -> void:
	var R := layout.roads
	ground_mat.set_shader_parameter("road_field", R.field_texture())
	ground_mat.set_shader_parameter("road_rect", Vector4(R.field_rect.position.x, R.field_rect.position.y,
		R.field_w * R.field_cell, R.field_h * R.field_cell))
	ground_mat.set_shader_parameter("has_streets", true)


# ------------------------------------------------------------- streaming
func _process(dt: float) -> void:
	if not secondary:
		Traffic.signal_time = fposmod(Traffic.signal_time + dt, Traffic.SIGNAL_CYCLE)
		RenderingServer.global_shader_parameter_set(&"signal_time", Traffic.signal_time)
	if viewer == null:
		return
	# (A stream anchor overrides the viewer: underground in the Vehicle
	# Collection, the street round your building stays loaded.)
	var src: Node3D = stream_anchor if stream_anchor and is_instance_valid(stream_anchor) else viewer
	var p := src.global_position
	if _last_pos != Vector3.INF and dt > 0.0:
		var v := (p - _last_pos) / dt
		# (A teleport – entering a car, a respawn – isn't speed; allow supersonic/jet flight up to 260 m/s.)
		_vel = _vel.lerp(v, 1.0 - exp(-3.0 * dt)) if (p - _last_pos).length() < 45.0 and v.length() < 260.0 else Vector3.ZERO
	_last_pos = p
	update_streaming(p)


## Request, stage and retire chunks around `pos`. `budget` caps live upload stages.
func update_streaming(pos: Vector3, budget := -1) -> void:
	if budget < 0:
		budget = max_builds_per_frame
	Prof.begin("stream_select")
	var here := Vector2(pos.x, pos.z)
	var want := {}
	# Elevated homes need distant skyline chunks after the initial spawn load.
	var elevation := maxf(0.0, pos.y - layout.ground_y(pos.x, pos.z))
	var vista_range := view_distance + minf(elevation * 1.5, 550.0)
	var v2 := Vector2(_vel.x, _vel.z)
	var speed := v2.length()
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var camera_axis := Vector2.ZERO
	if cam != null:
		var cf := -cam.global_basis.z
		camera_axis = Vector2(cf.x, cf.z).normalized()
	var fwd := v2.normalized() if speed > 3.5 else camera_axis
	# Keep both the direction of travel and the view represented when the
	# driver pans sideways. Extend a predictive corridor well ahead of fast cars
	# and aircraft so sectors finish staging before they enter detail range.
	var max_lead := 620.0 if (speed > 45.0 or elevation > 30.0) else 420.0
	var lead := clampf(speed * 6.0, 60.0 if speed > 3.5 else 0.0, max_lead)
	if here.distance_squared_to(_stream_pos) > 7.0 * 7.0 or fwd.distance_squared_to(_stream_axis) > 0.03 \
			or camera_axis.distance_squared_to(_stream_cam_axis) > 0.12 \
			or absf(vista_range - _stream_vista) > 12.0 or absf(lead - _stream_lead) > 15.0:
		_stream_pos = here
		_stream_axis = fwd
		_stream_vista = vista_range
		_stream_lead = lead
		_stream_cam_axis = camera_axis
		var route_axis := fwd
		if speed > 7.5 and elevation < 4.0:
			var road_axis := layout.roads.travel_axis(here, fwd)
			var upcoming := layout.roads.travel_axis(here + road_axis * minf(lead, 64.0), road_axis)
			route_axis = fwd.lerp(upcoming, 0.6).normalized()
		# Pre-stage detailed chunks 160 m beyond detail_range so buildings and
		# trees are 100% ready before the player reaches visual transition distance.
		var detail_stream := minf(vista_range, detail_range + 160.0) if far_city != null else vista_range
		var unload_r2 := pow(detail_stream + CHUNK * 1.15, 2.0)
		for key in _all_keys:
			var c := (Vector2(key) + Vector2(0.5, 0.5)) * CHUNK
			var offset := c - here
			var radius := detail_stream + CHUNK * 0.45
			var d2 := offset.length_squared()
			var along := offset.dot(route_axis)
			var cross_track := absf(offset.cross(route_axis))
			var corridor := speed > 7.5 and along > 0.0 and along < radius + lead and cross_track < CHUNK * 1.45
			if d2 < radius * radius or corridor:
				var facing := along / sqrt(d2) if d2 > CHUNK * CHUNK else 0.0
				var camera_facing := camera_axis.dot(offset) / maxf(sqrt(d2), 1.0)
				want[key] = sqrt(d2) * (1.0 - 0.36 * maxf(facing, 0.0) - 0.14 * maxf(camera_facing, 0.0) + 0.38 * maxf(-facing, 0.0))
			elif _loaded.has(key) and d2 > unload_r2:
				var old := _loaded[key] as Node3D
				# Restore FarCity BEFORE detaching the detailed chunk so there is
				# never a single frame with missing geometry.
				if far_city:
					far_city.set_streamed(key, false)
				old.visible = false
				old.process_mode = Node.PROCESS_MODE_DISABLED
				remove_child(old)
				_loaded.erase(key)
				_cache_chunk(key, old)
		_want = want
		_stream_order = want.keys()
		_stream_order.sort_custom(func(a, b): return _want[a] < _want[b])
		_stream_cursor = 0
	if not _retire_chunks.is_empty():
		var freed := 0
		var ops := 0
		while not _retire_chunks.is_empty() and freed < 48 and ops < 96:
			var node: Node = _retire_chunks.pop_back()
			ops += 1
			if not is_instance_valid(node):
				continue
			var cc := node.get_child_count()
			if cc > 0:
				_retire_chunks.append(node)
				var take := mini(cc, 24)
				for _i in take:
					var ch := node.get_child(node.get_child_count() - 1)
					node.remove_child(ch)
					_retire_chunks.append(ch)
					ops += 1
			else:
				node.queue_free()
				freed += 1
	var in_flight := _pending.size()
	var max_flight := 5 if (speed > 45.0 or elevation > 30.0) else (4 if speed > 15.0 else 3)
	while _stream_cursor < _stream_order.size() and in_flight < max_flight:
		var key: Vector2i = _stream_order[_stream_cursor]
		_stream_cursor += 1
		if _loaded.has(key):
			continue
		# Fast-path: restore recently visited chunk from LRU cache in ~0.05 ms.
		if _chunk_cache.has(key):
			_restore_cached_chunk(key)
			continue
		_mutex.lock()
		var ready: bool = _results.has(key)
		_mutex.unlock()
		if _pending.has(key) or _staging_keys.has(key) or ready:
			continue
		_request(key)
		in_flight += 1
	Prof.end("stream_select")
	_collect(budget)


func _cache_chunk(key: Vector2i, node: Node3D) -> void:
	if _chunk_cache.has(key) or _refreshing.has(key):
		_retire_chunks.append(node)
		return
	_chunk_cache[key] = node
	_chunk_cache_order.append(key)
	while _chunk_cache_order.size() > MAX_CACHED_CHUNKS:
		var evict: Vector2i = _chunk_cache_order.pop_front()
		var old: Node = _chunk_cache.get(evict)
		_chunk_cache.erase(evict)
		if is_instance_valid(old):
			_retire_chunks.append(old)


func _restore_cached_chunk(key: Vector2i) -> void:
	var node: Node3D = _chunk_cache.get(key)
	_chunk_cache.erase(key)
	_chunk_cache_order.erase(key)
	if not is_instance_valid(node):
		return
	node.visible = true
	node.process_mode = Node.PROCESS_MODE_INHERIT
	add_child(node)
	_loaded[key] = node
	if far_city:
		far_city.set_streamed(key, true)
	lod_swaps += 1


## Flush LRU chunk cache under memory pressure (called by EmpireGame / FrameGovernor).
func evict_chunk_cache() -> void:
	for key in _chunk_cache_order:
		var old: Node = _chunk_cache.get(key)
		if is_instance_valid(old):
			_retire_chunks.append(old)
	_chunk_cache.clear()
	_chunk_cache_order.clear()


## Real-time streaming diagnostics for the on-device iOS/iPadOS perf overlay.
func stream_stats() -> Dictionary:
	var want_n := _want.size()
	var ready_n := 0
	for k in _want:
		if _loaded.has(k):
			ready_n += 1
	_mutex.lock()
	var res_n := _results.size()
	_mutex.unlock()
	return {
		"loaded": _loaded.size(),
		"cached": _chunk_cache.size(),
		"pending": _pending.size(),
		"staging": _staging.size() + res_n,
		"retiring": _retire_chunks.size(),
		"want": want_n,
		"ready_pct": (100.0 * ready_n / maxf(want_n, 1)) if want_n > 0 else 100.0,
		"upload_ms": last_upload_ms,
		"lod_swaps": lod_swaps,
		"sector_hits": sector_hits,
	}


func _sector_path(key: Vector2i) -> String:
	var tag := "westbank" if (layout != null and layout.is_mainland) else "city"
	return "%s%s_%d_%d.res" % [SECTOR_DIR, tag, key.x, key.y]


func _try_load_sector(key: Vector2i) -> Dictionary:
	if not _standard_layout or not street_interiors_enabled or not SkyportIsland.enabled or not Landforms.enabled:
		return {}
	var path := _sector_path(key)
	if not ResourceLoader.exists(path):
		return {}
	var res_obj := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if res_obj == null or int(res_obj.get_meta("sector_format", 0)) != SECTOR_FORMAT:
		return {}
	var data: Dictionary = res_obj.get_meta("sector_data")
	if data.is_empty():
		return {}
	return data


## Finished chunks are put in the scene most-wanted first.
func _ready_order(keys: Array) -> Array:
	keys.sort_custom(func(a, b): return float(_want.get(a, INF)) < float(_want.get(b, INF)))
	return keys


func _request(key: Vector2i) -> void:
	var need_low := far_city == null or far_city.low_mesh(key) == null
	_pending[key] = WorkerThreadPool.add_task(_generate.bind(key, need_low), false, "city chunk")


func _generate(key: Vector2i, need_low := true) -> void:
	var res := _prepare_chunk(key, need_low)
	_mutex.lock()
	_results[key] = res
	_mutex.unlock()


## Return static geometry from disk where available and rebuild state-dependent
## arrays against the current preset and destroyed props.
func _prepare_chunk(key: Vector2i, need_low: bool) -> Dictionary:
	var t0 := Time.get_ticks_usec()
	var res := _try_load_sector(key)
	var baked := not res.is_empty()
	if not baked:
		res = generate_sector_arrays(key)
	if need_low:
		res["low"] = _low_arrays(key)
	res["furniture"] = _furniture_arrays(key)
	res["foliage"] = _foliage_arrays(key)
	res["pools"] = _pool_arrays(key)
	res["walkers"] = _walker_buffers(key)
	res["usec"] = Time.get_ticks_usec() - t0
	res["baked"] = baked
	return res


## Procedural fallback and offline bake share the same static mesh builder.
func generate_sector_arrays(key: Vector2i) -> Dictionary:
	var rect := Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK))
	var detail := BuildingMesher.new()
	var feats := BuildingMesher.new()
	var col_human: Array = []
	for b in _by_chunk.get(key, []):
		detail.add_building(b, true)
		if b["kind"] == "normal":
			var bf := BuildingMesher.features(b)
			feats.add_features(b)
			if not (bf["col_human"] as Array).is_empty():
				col_human.append([CityLayout.bxf(b), bf["col_human"]])
			detail.add_skyline(b)
	var gm := BuildingMesher.new()
	gm.add_ground(layout, rect)
	return {
		"detail": null if detail.is_empty() else detail.arrays(),
		"fronts": detail.fronts_arrays(),
		"features": null if feats.is_empty() else feats.arrays(),
		"col_human": col_human,
		"ground": null if gm.is_empty() else gm.arrays(),
		"shopfronts": ShopfrontKit.bays_for(_by_chunk.get(key, []), layout),
	}


func _low_arrays(key: Vector2i) -> Variant:
	var low := BuildingMesher.new()
	for b in _by_chunk.get(key, []):
		low.add_building(b, false)
		if b["kind"] == "normal":
			low.add_skyline(b)
	return null if low.is_empty() else low.arrays()


## Used by map audit tools to generate a complete chunk without reading a bake.
func generate_chunk_arrays(key: Vector2i) -> Dictionary:
	var res := generate_sector_arrays(key)
	res["low"] = _low_arrays(key)
	res["furniture"] = _furniture_arrays(key)
	res["foliage"] = _foliage_arrays(key)
	res["pools"] = _pool_arrays(key)
	res["walkers"] = _walker_buffers(key)
	return res


## Street-lamp pools for a chunk, draped over the real ground (worker
## thread): each lamp's oval is a grid whose every vertex sits on
## layout.ground_y, so the light follows a sloping street, steps up the kerb
## and wraps a corner. (The old pool was one flat 15 m quad at the foot of the
## post: on a hill it floated over the street downhill and sank into it uphill,
## cut off in a hard straight edge.) UV 0..1 over the oval (lamp_glow.gdshader).
const POOL_ALONG := 10.5   # m: half the oval along the road (the lamp's local X)
const POOL_ACROSS := 7.0   # m: half across
const POOL_NX := 10
const POOL_NZ := 7
const POOL_STEP := 1.2    # m: a cell rising more than this is a step, not a slope
const POOL_PROBE := [Vector2(1.1, 0.0), Vector2(-1.1, 0.0), Vector2(0.0, 1.1), Vector2(0.0, -1.1)]

func _pool_arrays(key: Vector2i) -> Variant:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	for p in chunk_props(key):
		if p[0] != "streetlight":
			continue
		var xf: Transform3D = p[1]
		var head := xf * LAMP_HEAD
		var yaw := Basis(Vector3.UP, xf.basis.get_euler().y)
		var ax := yaw * Vector3.RIGHT
		var az := yaw * Vector3.BACK
		var base := verts.size()
		# A lamp standing well above the ground under it is on a bridge deck
		# or ramp (ground_y doesn't know decks): its pool lies on the deck's
		# plane, the post's foot, instead of on the ground beneath.
		var on_deck := xf.origin.y - layout.ground_y(xf.origin.x, xf.origin.z) > 0.5
		if on_deck:
			# A flat sheet at the post's foot overhangs the deck's edges and
			# slopes (light floating over the water). Bridge and ramp lamps are
			# lit by real lights near you (LampLights) and their halo beyond.
			continue
		for j in POOL_NZ + 1:
			for i in POOL_NX + 1:
				var u := float(i) / POOL_NX
				var v := float(j) / POOL_NZ
				var w := Vector3(head.x, 0.0, head.z) + ax * (u - 0.5) * 2.0 * POOL_ALONG + az * (v - 0.5) * 2.0 * POOL_ACROSS
				# The highest ground within ~1 m (a vertex beside a kerb rides on
				# the pavement rather than slicing under it), never above the
				# lantern (a wall or set piece under the oval).
				if on_deck:
					w.y = xf.origin.y + 0.1
					verts.append(w)
					uvs.append(Vector2(u, v))
					cols.append(Color.WHITE)
					continue
				var gy := layout.ground_y(w.x, w.z)
				for o in POOL_PROBE:
					gy = maxf(gy, layout.ground_y(w.x + o.x, w.z + o.y))
				w.y = minf(gy, head.y - 1.0) + 0.1
				verts.append(w)
				uvs.append(Vector2(u, v))
				# Ground well below the lantern (down a hill, under a
				# terrace) gets less of it.
				var drop := head.y - w.y
				var k := clampf(1.0 - maxf(drop - LAMP_HEAD.y, 0.0) / 6.0, 0.0, 1.0)
				cols.append(Color(k, k, k))
		for j in POOL_NZ:
			for i in POOL_NX:
				var a := base + j * (POOL_NX + 1) + i
				var q := [a, a + 1, a + POOL_NX + 2, a + POOL_NX + 1]
				# A cell across a step (a terrace edge, a retaining wall) would
				# be a sheet of light hanging in the air: leave it out, the
				# pool ends at the edge.
				var lo := INF
				var hi := -INF
				for qi in q:
					lo = minf(lo, verts[qi].y)
					hi = maxf(hi, verts[qi].y)
				if hi - lo > POOL_STEP:
					continue
				idx.append_array([q[0], q[1], q[2], q[0], q[2], q[3]])
	if idx.is_empty():
		return null
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	return arrays


func _collect(budget: int) -> void:
	var done: Array = []
	for key in _pending:
		if WorkerThreadPool.is_task_completed(_pending[key]):
			WorkerThreadPool.wait_for_task_completion(_pending[key])
			done.append(key)
	for key in done:
		_pending.erase(key)
	# Move newly completed worker results into the progressive 4-stage upload queue.
	_mutex.lock()
	var keys := _ready_order(_results.keys())
	for key in keys:
		var res: Dictionary = _results[key]
		_results.erase(key)
		if _want.has(key) and not _loaded.has(key) and not _staging_keys.has(key):
			var root := Node3D.new()
			root.name = "Chunk_%d_%d" % [key.x, key.y]
			_staging.append({"key": key, "res": res, "root": root, "stage": 0})
			_staging_keys[key] = true
	_mutex.unlock()
	if budget == 0 or _staging.is_empty():
		last_upload_ms = 0.0
		return
	# Keep staging queue ordered closest/most-wanted first.
	if _staging.size() > 1:
		_staging.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(_want.get(a["key"], INF)) < float(_want.get(b["key"], INF)))
	# Time-sliced multi-stage upload: distribute GPU buffer uploads, MultiMeshes,
	# occluders and collision registration across frames within `upload_budget_ms`.
	var t0 := Time.get_ticks_usec()
	var budget_us := upload_budget_ms * 1000.0 if budget <= max_builds_per_frame else 1e9
	var stages_done := 0
	var max_stages := 4 * budget if budget > max_builds_per_frame else budget
	while not _staging.is_empty() and stages_done < max_stages:
		if stages_done > 0 and (Time.get_ticks_usec() - t0) >= budget_us:
			break
		var st: Dictionary = _staging[0]
		var key: Vector2i = st["key"]
		if not _want.has(key) or _loaded.has(key):
			_staging.pop_front()
			_staging_keys.erase(key)
			var orphan: Node = st["root"]
			if is_instance_valid(orphan):
				_retire_chunks.append(orphan)
			continue
		var finished := _stage_step(st)
		stages_done += 1
		if finished:
			_staging.pop_front()
			_staging_keys.erase(key)
	last_upload_ms = (Time.get_ticks_usec() - t0) / 1000.0


func _stage_step(st: Dictionary) -> bool:
	var key: Vector2i = st["key"]
	var res: Dictionary = st["res"]
	var root: Node3D = st["root"]
	var stage: int = int(st["stage"])
	Prof.begin("chunk_upload")
	match stage:
		0:
			gen_ms_total += res.get("usec", 0) / 1000.0
			if res.get("baked", false):
				sector_hits += 1
			var detail := _mesh_from(res.get("detail"))
			var shared_low: Mesh = far_city.low_mesh(key) if far_city else null
			var low: Mesh = shared_low if shared_low != null else _mesh_from(res.get("low"))
			var ground := _mesh_from(res.get("ground"))
			if detail:
				var mi := MeshInstance3D.new()
				mi.name = "Detail"
				mi.mesh = detail
				mi.material_override = building_mat
				mi.visibility_range_end = detail_range
				mi.visibility_range_end_margin = 35.0
				root.add_child(mi)
				var fr := _mesh_from(res.get("fronts"))
				if fr:
					var fmi := MeshInstance3D.new()
					fmi.name = "Fronts"
					fmi.mesh = fr
					fmi.material_override = fronts_mat
					fmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					fmi.visibility_range_end = detail_range
					fmi.visibility_range_end_margin = 35.0
					root.add_child(fmi)
				if low:
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					var sh := MeshInstance3D.new()
					sh.name = "ShadowProxy"
					sh.mesh = low
					sh.material_override = _shadow_mat if _shadow_mat else building_mat
					sh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
					sh.visibility_range_end = detail_range
					sh.visibility_range_end_margin = 30.0
					root.add_child(sh)
			if low:
				var lo := MeshInstance3D.new()
				lo.name = "Low"
				lo.mesh = low
				lo.material_override = building_mat
				lo.visibility_range_begin = detail_range
				lo.visibility_range_begin_margin = 35.0
				lo.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				root.add_child(lo)
			if ground:
				var gi := MeshInstance3D.new()
				gi.name = "Ground"
				gi.mesh = ground
				gi.material_override = ground_mat
				gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				root.add_child(gi)
			st["stage"] = 1
			Prof.end("chunk_upload")
			return false
		1:
			var feats := _mesh_from(res.get("features"))
			if feats:
				var fi := MeshInstance3D.new()
				fi.name = "Features"
				fi.mesh = feats
				fi.material_override = building_mat
				fi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				fi.visibility_range_end = feature_range
				fi.visibility_range_end_margin = 35.0
				root.add_child(fi)
			ShopfrontKit.place(root, res.get("shopfronts", []))
			var furn := _mesh_from(res.get("furniture"))
			if furn:
				var fui := MeshInstance3D.new()
				fui.name = "Furniture"
				fui.mesh = furn
				fui.material_override = furniture_mat
				fui.visibility_range_end = FURNITURE_RANGE
				fui.visibility_range_end_margin = 30.0
				root.add_child(fui)
			_add_foliage(root, _mesh_from(res.get("foliage")))
			st["stage"] = 2
			Prof.end("chunk_upload")
			return false
		2:
			Prof.begin("chunk_props")
			_add_props(root, key, res.get("pools"))
			Prof.end("chunk_props")
			Prof.begin("chunk_walkers")
			_add_walkers(root, key, res.get("walkers", []))
			Prof.end("chunk_walkers")
			st["stage"] = 3
			Prof.end("chunk_upload")
			return false
		_:
			Prof.begin("chunk_cars")
			_add_traffic(root, key)
			_add_street_contacts(root, key)
			Prof.end("chunk_cars")
			_add_occluder(root, key)
			_add_chunk_human_collision(root, key, res.get("col_human", []))
			# Atomic swap: attach fully staged chunk FIRST, then hide FarCity.
			_loaded[key] = root
			add_child(root)
			if far_city:
				far_city.set_streamed(key, true)
			var far := root.get_node_or_null("Low") as GeometryInstance3D
			link_lods(root.get_node_or_null("Detail"), far)
			link_lods(root.get_node_or_null("ShadowProxy"), far)
			chunks_built += 1
			lod_swaps += 1
			Prof.end("chunk_upload")
			return true


## Blocks until every chunk within `radius` of `pos` is built (loading screen).
func build_all_near(pos: Vector3, radius: float) -> void:
	# Westbank streams as its own world: without this, a spawn there (the
	# starter shop) opened on bare sea while its chunks trickled in.
	if mainland:
		mainland.build_all_near(pos, radius)
	var here := Vector2(pos.x, pos.z)
	var keys: Array = []
	for key in _all_keys:
		var c := (Vector2(key) + Vector2(0.5, 0.5)) * CHUNK
		if c.distance_to(here) < radius and not _loaded.has(key):
			keys.append(key)
	if keys.is_empty():
		return
	# (2026-11-27) The chunks' mesh arrays are pure data (generate_chunk_arrays
	# runs on workers when streaming): build them all at once across the cores
	# – one after another this was ~1 s of a teleport / Continue / New game on
	# the VPS. Chunks streaming already have a task in flight: reuse it.
	var fresh: Array[Vector2i] = []
	for key: Vector2i in keys:
		if _chunk_cache.has(key):
			_restore_cached_chunk(key)
			continue
		if _staging_keys.has(key):
			for i in _staging.size():
				var staged := _staging[i]
				if staged["key"] == key:
					_staging.remove_at(i)
					_staging_keys.erase(key)
					while not _stage_step(staged):
						pass
					break
			continue
		if _pending.has(key):
			WorkerThreadPool.wait_for_task_completion(_pending[key])
			_pending.erase(key)
		else:
			fresh.append(key)
	var out: Array = []
	out.resize(fresh.size())
	if not fresh.is_empty():
		var missing_low := {}
		for key in fresh:
			missing_low[key] = far_city == null or far_city.low_mesh(key) == null
		var gid := WorkerThreadPool.add_group_task(func(i: int) -> void:
			var key := fresh[i]
			out[i] = _prepare_chunk(key, missing_low[key]), fresh.size(), -1, true, "chunks near")
		WorkerThreadPool.wait_for_group_task_completion(gid)
	for i in fresh.size():
		_instantiate(fresh[i], out[i])
	for key in keys:
		_mutex.lock()
		var res: Dictionary = _results.get(key, {})
		_results.erase(key)
		_mutex.unlock()
		if not res.is_empty() and not _loaded.has(key):
			_instantiate(key, res)


## The fronts variant of a building material, with the same parameters.
static func fronts_material(from: ShaderMaterial) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = load("res://src/world/shaders/building_fronts.gdshader")
	for u in from.shader.get_shader_uniform_list():
		var v: Variant = from.get_shader_parameter(u["name"])
		if v != null:
			m.set_shader_parameter(u["name"], v)
	return m


func _mesh_from(arrays) -> ArrayMesh:
	if arrays == null:
		return null
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _instantiate(key: Vector2i, res: Dictionary) -> void:
	if _loaded.has(key):
		return
	var root := Node3D.new()
	root.name = "Chunk_%d_%d" % [key.x, key.y]
	var st := {"key": key, "res": res, "root": root, "stage": 0}
	while not _stage_step(st):
		pass


## Streamed HUMAN_LAYER collision (balconies, fire escapes, awnings, benches, bins)
## built with the chunk and freed when the chunk unloads (0.23.0 memory pass).
func _add_chunk_human_collision(root: Node3D, key: Vector2i, col_human: Array) -> void:
	var soft := StaticBody3D.new()
	soft.name = "ColHuman_%d_%d" % [key.x, key.y]
	soft.collision_layer = HUMAN_LAYER
	soft.collision_mask = 0
	for entry in col_human:
		var X: Transform3D = entry[0]
		for box: AABB in entry[1]:
			_add_box_xf(soft, box, X)
	var cache := {}
	for it in chunk_props(key) + chunk_furniture(key):
		var kind: String = it[0]
		if kind not in HUMAN_ONLY_PROPS:
			continue
		if not cache.has(kind):
			cache[kind] = _prop_boxes(kind)
		for bx in cache[kind]:
			_add_oriented_box(soft, it[1], bx[0], bx[1])
	if soft.get_shape_owners().size() > 0:
		root.add_child(soft)
	else:
		soft.free()


## The props drawn in a chunk at the current density: [kind, Transform3D].
## Collision is built from the same list, so a prop you can't see never blocks you.
## Keep the established planter and kerb positions, thinning existing groups
## by a stable spatial hash so revisiting a block preserves its planting.
const TREE_CELL := 12.0
const TREE_SCALE := 1.45


static func _tree_position_key(p: Vector3) -> Vector2i:
	return Vector2i(roundi(p.x * 4.0), roundi(p.z * 4.0))


static func _tree_cell(p: Vector3) -> Vector2i:
	return Vector2i(floori(p.x / TREE_CELL), floori(p.z / TREE_CELL))


func chunk_props(key: Vector2i) -> Array:
	var missing := _broken_snapshot()
	var out: Array = []
	var i := 0
	# Trees thin no further than Medium's density on any preset: on Low the
	# 0.5 density plus one verge tree in three emptied the parks (audit VD-13),
	# while trees are instanced, LOD-faded and cheap next to how much they
	# shape a street. Lamps, units and furniture still thin with the preset.
	var tree_density := maxf(prop_density, 0.8)
	var verge_keep := 2
	# A planted tree reserves its cell. Otherwise pick one verge tree per cell.
	var holder := {}
	for p in _props_by_chunk.get(key, []):
		if p[0] == "tree" or p[0] == "tree_tall":
			var o: Vector3 = (p[1] as Transform3D).origin
			var cell := _tree_cell(o)
			var spot := _tree_position_key(o)
			var rank := -1 if _planter_spots.has(spot) else hash(spot)
			if not holder.has(cell) or rank < holder[cell]:
				holder[cell] = rank
	for p in _props_by_chunk.get(key, []):
		i += 1
		var kind: String = p[0]
		var xf: Transform3D = p[1]
		var thinned := prop_density < 1.0 and fmod(i * 0.618, 1.0) > prop_density
		if kind == "tree" or kind == "tree_tall":
			thinned = tree_density < 1.0 and fmod(i * 0.618, 1.0) > tree_density
			var spot := _tree_position_key(xf.origin)
			var planted := _planter_spots.has(spot)
			var rank := hash(spot)
			if not planted:
				if (thinned and kind == "tree") or holder[_tree_cell(xf.origin)] != rank:
					continue
				if hash(Vector3i(spot.x, spot.y, 43)) % 3 >= verge_keep:
					continue
			var vary := 0.88 + 0.24 * float(rank % 1000) / 1000.0
			var sc := xf.basis.get_scale().y * (1.15 if planted else TREE_SCALE * vary)
			kind = "tree_" + TreeKit.pick(xf.origin)
			xf.basis = TreeKit.shape(xf.origin, sc)
		elif thinned and kind in ["streetlight", "ac_unit"]:
			continue
		if not missing.is_empty() and missing.has(item_key(xf.origin)):
			continue
		out.append([kind, xf])
	return out


## Furniture drawn in a chunk at the current density: [kind, Transform3D].
func chunk_furniture(key: Vector2i) -> Array:
	var missing := _broken_snapshot()
	var out: Array = []
	var n := 0
	# (Banners hang on street lights: only where that light is drawn.)
	var lamps := {}
	if prop_density < 1.0:
		for pp in chunk_props(key):
			if pp[0] == "streetlight":
				lamps[Vector2i(int((pp[1] as Transform3D).origin.x * 10.0), int((pp[1] as Transform3D).origin.z * 10.0))] = true
	for it in _furniture_by_chunk.get(key, []):
		if not missing.is_empty() and missing.has(item_key((it[1] as Transform3D).origin)):
			continue
		if String(it[0]).begins_with("banner_"):
			var bo: Vector3 = (it[1] as Transform3D).origin
			if prop_density >= 1.0 or lamps.has(Vector2i(int(bo.x * 10.0), int(bo.z * 10.0))):
				out.append(it)
			continue
		n += 1
		if prop_density < 1.0 and fmod(n * 0.618, 1.0) > prop_density:
			continue
		out.append(it)
	return out



## The twelve transform floats for each prop instance.
static func _prop_buffer(list: Array) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(list.size() * 12)
	var j := 0
	for x: Transform3D in list:
		for r in 3:
			buf[j] = x.basis.x[r]
			buf[j + 1] = x.basis.y[r]
			buf[j + 2] = x.basis.z[r]
			buf[j + 3] = x.origin[r]
			j += 4
	return buf

func _add_props(root: Node3D, key: Vector2i, pools: Variant = null) -> void:
	_add_props_kinds(root, _props_by_kind(key), pools)


## The chunk's props grouped by kind (pure: runs on a worker for refreshes).
func _props_by_kind(key: Vector2i) -> Dictionary:
	var by_kind := {}
	for p in chunk_props(key):
		var kind: String = p[0]
		var xf: Transform3D = p[1]
		if not by_kind.has(kind):
			by_kind[kind] = []
		by_kind[kind].append(xf)
	return by_kind


func _add_props_kinds(root: Node3D, by_kind: Dictionary, pools: Variant = null) -> void:
	for kind in by_kind:
		var mesh: Mesh = prop_meshes.get(kind)
		if mesh == null:
			continue
		var list: Array = by_kind[kind]
		if kind.begins_with("tree_"):
			var trees := Node3D.new()
			trees.name = "Props_" + kind
			root.add_child(trees)
			TreeKit.instance_batch(trees, kind.trim_prefix("tree_"), list, 460.0)
			if TreeImpostors.ready():
				TreeImpostors.place(trees, {kind.trim_prefix("tree_"): list}, 440.0, 2600.0)
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		mm.instance_count = list.size()
		mm.buffer = _prop_buffer(list)
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Props_" + kind
		mmi.multimesh = mm
		mmi.visibility_range_end = PROP_RANGES.get(kind, 300.0)
		mmi.visibility_range_end_margin = 20.0
		if kind in ["ac_unit", "streetlight", "traffic_light"]:
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mmi)
		if kind == "traffic_light":
			_add_signal_glow(root, list)
		if kind == "streetlight" and not _glow_meshes.is_empty():
			_add_lamp_glow(root, list, pools)


## Traffic signals that work (2026-11-21): a lens disc per aspect over the
## modelled lenses (one lit: red, amber or green) and a halo round the lit
## one, cycling (signal_glow.gdshader). A junction's lights share a phase;
## the cross street runs half a cycle off. Lenses in the model's frame:
## heads at x 2.6 / 4.9 m, red / amber / green at 5.62 / 5.30 / 4.98 m,
## facing -Z (ws_street.py traffic_light).
const SIGNAL_HEADS := [2.6, 4.9]
const SIGNAL_Y := [5.62, 5.30, 4.98]
static var _signal_mats: Array = []


func _add_signal_glow(root: Node3D, lights: Array) -> void:
	if _signal_mats.is_empty():
		for f in ["signal_glow", "signal_halo"]:
			var sm := ShaderMaterial.new()
			sm.shader = load("res://src/world/shaders/%s.gdshader" % f)
			_signal_mats.append(sm)
	var n := lights.size() * SIGNAL_HEADS.size() * 3
	for which in 2:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		var q := QuadMesh.new()
		q.size = Vector2(0.2, 0.2) if which == 0 else Vector2(1.0, 1.0)
		mm.mesh = q
		mm.instance_count = n
		var i := 0
		for xf: Transform3D in lights:
			var off := float(traffic.signal_phases.get(xf.origin, Traffic.signal_offset(xf))) if traffic else Traffic.signal_offset(xf)
			for hx in SIGNAL_HEADS:
				for a in 3:
					var local := Transform3D(Basis(), Vector3(hx, SIGNAL_Y[a], -0.135 if which == 0 else -0.2))
					mm.set_instance_transform(i, xf * local)
					mm.set_instance_custom_data(i, Color(float(a) / 3.0, off, 0.0, 0.0))
					i += 1
		var mi := MultiMeshInstance3D.new()
		mi.name = "Signals" if which == 0 else "SignalHalos"
		mi.multimesh = mm
		mi.material_override = _signal_mats[which]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.visibility_range_end = 260.0 if which == 0 else 420.0
		root.add_child(mi)


## Night light for a chunk's streetlights: the draped ground pools (one mesh,
## _pool_arrays) and a halo round each head (instanced), hidden by day.
func _add_lamp_glow(root: Node3D, lamps: Array, pools: Variant) -> void:
	var pm := _mesh_from(pools)
	if pm:
		var pi := MeshInstance3D.new()
		pi.name = "LampPools"
		pi.mesh = pm
		pi.material_override = _glow_mats[0]
		pi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pi.visibility_range_end = 420.0
		pi.visible = _glow_on
		root.add_child(pi)
		_glow_nodes.append(pi)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _glow_meshes[1]
	mm.instance_count = lamps.size()
	for j in lamps.size():
		mm.set_instance_transform(j, Transform3D(Basis(), (lamps[j] as Transform3D) * LAMP_HEAD))
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "LampHalos"
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.visibility_range_end = 700.0
	mmi.extra_cull_margin = 4.0
	mmi.visible = _glow_on
	root.add_child(mmi)
	_glow_nodes.append(mmi)
	if _glow_nodes.size() > 160:
		_glow_nodes = _glow_nodes.filter(func(g): return is_instance_valid(g))


func _add_traffic(root: Node3D, key: Vector2i) -> void:
	if car_meshes.is_empty() or traffic_density <= 0.0:
		return
	var rect := Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(key)
	# (Moving cars are the Traffic node's; chunks only hold the parked ones.)
	var xf: Array = []
	var custom: Array = []
	var moving := xf.size()
	var parked := parked_cars(key)
	for pc in parked:
		var m: Transform3D = pc[0]
		xf.append(Transform3D(m.basis, m.origin + m.basis.z * 5.0))  # the shader's 5 m phase
		custom.append(Color(0.0, 5.0, 10.0, 0.0))
	if xf.is_empty():
		return
	# Sort the cars into one MultiMesh per model (own RNG: the colour draws
	# below stay as they were).
	var kind_rng := RandomNumberGenerator.new()
	kind_rng.seed = hash(key) ^ 0xca75
	var groups: Array = []
	for k in CAR_KINDS.size():
		groups.append([])
	for i in xf.size():
		var k := _car_kind(kind_rng.randf(), layout.is_mainland) if i < moving else int(parked[i - moving][1])
		if car_meshes[k] == null:
			k = 0
		var col: Color
		if i < moving:
			col = kind_colour(k, CAR_COLORS[rng.randi() % CAR_COLORS.size()])
		else:
			var pc: Array = parked[i - moving]
			col = pc[2] if pc.size() > 2 else kind_colour(k, CAR_COLORS[rng.randi() % CAR_COLORS.size()])
		groups[k].append([xf[i], custom[i], col])
	# Cars only ever drive inside their chunk (lanes are clipped to it), so the
	# chunk itself is an exact culling box for the GPU-moved instances.
	var bounds := AABB(Vector3(rect.position.x, -1.0, rect.position.y), Vector3(CHUNK, 70.0, CHUNK))  # (terrain)
	for k in groups.size():
		var g: Array = groups[k]
		if g.is_empty() or car_meshes[k] == null:
			continue
		# One packed buffer for both LODs (much cheaper than per-instance setters
		# on the main thread while chunks stream in).
		var buf := _instance_buffer(g)
		var band_nodes: Array[MultiMeshInstance3D] = []
		for band in 3:   # near full model / mid LOD / far boxes
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.use_custom_data = true
			mm.mesh = [car_meshes[k], car_mid_meshes[k], car_far_meshes[k]][band]
			mm.instance_count = g.size()
			mm.buffer = buf
			mm.custom_aabb = bounds
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "Traffic_" + CAR_KINDS[k][0] + ["", "_mid", "_far"][band]
			mmi.multimesh = mm
			mmi.visibility_range_begin = [0.0, CAR_NEAR, CAR_MID][band]
			mmi.visibility_range_end = [CAR_NEAR, CAR_MID, CAR_FAR][band]
			mmi.visibility_range_begin_margin = 0.0 if band == 0 else 12.0
			mmi.visibility_range_end_margin = 12.0
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(mmi)
			band_nodes.append(mmi)
		# Link parked-car LOD bands so transitions never double-draw two bands at once.
		if band_nodes.size() == 3:
			link_lods(band_nodes[0], band_nodes[1])
			link_lods(band_nodes[1], band_nodes[2])


## MultiMesh buffer (TRANSFORM_3D + colour + custom) for [xform, custom, colour] items.
static func _instance_buffer(items: Array) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(items.size() * 20)
	var j := 0
	for it in items:
		var x: Transform3D = it[0]
		var cu: Color = it[1]
		var co: Color = (it[2] as Color).srgb_to_linear()
		for r in 3:
			buf[j] = x.basis.x[r]
			buf[j + 1] = x.basis.y[r]
			buf[j + 2] = x.basis.z[r]
			buf[j + 3] = x.origin[r]
			j += 4
		buf[j] = co.r; buf[j + 1] = co.g; buf[j + 2] = co.b; buf[j + 3] = co.a
		buf[j + 4] = cu.r; buf[j + 5] = cu.g; buf[j + 6] = cu.b; buf[j + 7] = cu.a
		j += 8
	return buf


## Two walking lines along every pavement (one each way), between the kerb
## and the building line; round park edges too. Not on dock quays.
func _pavement_paths() -> Array:
	var out: Array = []
	for blk in layout.blocks:
		if blk["kind"] not in ["block", "plaza", "park"]:
			continue
		var poly: PackedVector2Array = blk["poly"]
		for inset_dir in [[1.7, 1.0], [3.0, -1.0]]:
			var ring := Geometry2D.offset_polygon(poly, -float(inset_dir[0]))
			if ring.is_empty():
				continue
			var r: PackedVector2Array = ring[0]
			var fwd: bool = inset_dir[1] > 0.0
			for k in r.size():
				var a := Vector3(r[k].x, 0.15, r[k].y)
				var b := Vector3(r[(k + 1) % r.size()].x, 0.15, r[(k + 1) % r.size()].y)
				if a.distance_to(b) > 6.0:
					out.append([a, b] if fwd else [b, a])
	# The quay promenade has its own walking route, clear of the garden bays.
	if not layout.is_mainland:
		for z in range(-500, 501, 100):
			var a := Vector3(33.8, 0.15, z)
			var b := a + Vector3(0, 0, 85)
			if not layout.is_water(a) and not layout.is_water(b):
				out.append([a, b])
				out.append([b + Vector3(1.1, 0, 0), a + Vector3(1.1, 0, 0)])
	return out


## Worker-side placement; only packed buffers cross to the render thread.
func _walker_buffers(key: Vector2i) -> Array:
	if walker_meshes.is_empty() or traffic_density <= 0.0:
		return []
	var rect := Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(key) ^ 0x5eed
	var groups: Array = []  # per body type: [xf, custom, colour]
	for i in walker_meshes.size():
		groups.append([])
	for path in _walk_paths:
		var seg := _clip_segment(path[0], path[1], rect)
		if seg.is_empty():
			continue
		var s0: Vector3 = seg[0]
		var s1: Vector3 = seg[1]
		var length := s0.distance_to(s1)
		if length < 6.0:
			continue
		var dir := (s1 - s0) / length
		var basis := Basis.looking_at(dir, Vector3.UP)
		# Pavements on terraced blocks sit at the block's level, not a kerb
		# above the road the height texture holds: lift linearly along the run.
		var l0 := _walk_lift(s0)
		var slope := (_walk_lift(s1) - l0) / length
		var n := int(length / 7.5 * traffic_density + rng.randf())
		for i in n:
			var sc := rng.randf_range(0.9, 1.08)
			(groups[rng.randi() % groups.size()] as Array).append([Transform3D(basis.scaled(Vector3.ONE * sc), Vector3(s0.x, l0, s0.z)),
				Color(rng.randf_range(1.1, 1.6), rng.randf_range(0.0, length), length, slope), CLOTHES[rng.randi() % CLOTHES.size()]])
		# Now and then two people stopped for a chat, facing each other.
		if length > 16.0 and rng.randf() < 0.3 * traffic_density:
			var at := rng.randf_range(4.0, length - 4.0)
			var side := Vector3(-dir.z, 0.0, dir.x) * rng.randf_range(-0.3, 0.3)
			var pa := s0 + dir * at + side
			var pb := pa + dir * 0.85
			for q in [[pa, basis], [pb, Basis.looking_at(-dir, Vector3.UP)]]:
				var sc2 := rng.randf_range(0.92, 1.06)
				(groups[rng.randi() % groups.size()] as Array).append([Transform3D((q[1] as Basis).scaled(Vector3.ONE * sc2), Vector3(q[0].x, _walk_lift(q[0]), q[0].z)),
					Color(0.0, 0.0, 10.0, 0.0), CLOTHES[rng.randi() % CLOTHES.size()]])
	var buffers: Array = []
	for items: Array in groups:
		buffers.append(_instance_buffer(items))
	return buffers


func _add_walkers(root: Node3D, key: Vector2i, buffers: Array) -> void:
	var rect := Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK))
	for gi in buffers.size():
		var buf: PackedFloat32Array = buffers[gi]
		if buf.is_empty():
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = walker_meshes[gi]
		mm.instance_count = buf.size() / 20
		mm.buffer = buf
		mm.custom_aabb = AABB(Vector3(rect.position.x, -1.0, rect.position.y), Vector3(CHUNK, 70.0, CHUNK))  # walks stay in the chunk
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Walkers%d" % gi
		mmi.multimesh = mm
		if _walker_mat_male != null and _walker_mat_female != null:
			mmi.material_override = _walker_mat_female if (gi % 2 == 1) else _walker_mat_male
		mmi.visibility_range_end = WALKER_RANGE
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mmi)


## How far the pavement at p stands above what the walkers' height texture
## gives there (a kerb, a terraced block's level – and on Westbank, which the
## texture doesn't cover, the whole difference from its clamped edge).
func _walk_lift(p: Vector3) -> float:
	var T := texture_terrain if texture_terrain else layout.terrain
	var lift := layout.ground_y(p.x, p.z) - T.road_y(p.x, p.z)
	return clampf(lift, -40.0, 40.0) if not is_nan(lift) else 0.15


## Cars parked along both kerbs of the ordinary streets (not the avenues,
## not near junctions), with gaps. Same MultiMesh as traffic: speed 0 and a
## phase in the middle of a short "segment", the transform offset to match.
static func _car_kind(r: float, west := false) -> int:
	var total := 0.0
	for k0 in CAR_KINDS.size():
		total += kind_weight(k0, west)
	r *= total
	var k := 0
	while k < CAR_KINDS.size() - 1 and r > kind_weight(k, west):
		r -= kind_weight(k, west)
		k += 1
	return k


## How common a kind of car is on each side of the strait (district
## character): Westbank's yards and terraces get more vans and fewer
## taxis; the Commercial Island more taxis and fewer vans. Weights, not
## shares (callers normalise).
static func kind_weight(k: int, west: bool) -> float:
	var w := float(CAR_KINDS[k][1])
	match String(CAR_KINDS[k][0]):
		"car_van":
			w *= 2.6 if west else 0.8
		"car_taxi":
			w *= 0.35 if west else 1.4
		"car_hatch":
			w *= 1.25 if west else 1.0
		"car_warden", "car_vanta", "car_halcyon":
			w *= 0.45 if west else 1.6   # (the pricier cars: the Commercial Island)
	return w


## Parked cars in a chunk: [Transform3D of the model, CAR_KINDS index]. Own
## random stream per chunk, independent of the traffic density, so the
## collision built up front matches what the chunk later draws.
func parked_cars(key: Vector2i) -> Array:
	if not _parked_cache.has(key):
		_parked_cache[key] = _generate_parked_cars(key)
	var cached: Array = _parked_cache[key]
	# Callers (Wrecks) remove entries from their working list, never the cache.
	return cached.duplicate() if broken.is_empty() else cached.filter(func(pc): return not broken.has(item_key((pc[0] as Transform3D).origin)))


func _generate_parked_cars(key: Vector2i) -> Array:
	var rect := Rect2(Vector2(key) * CHUNK, Vector2(CHUNK, CHUNK))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(key) ^ 0x9a4c
	var xf: Array = []
	var custom: Array = []
	_parked_cars(rect, rng, xf, custom)
	var out: Array = []
	for t in xf:
		if rng.randf() > PARKED_KEEP:
			continue
		# The shader shifts a parked car 5 m back along its segment (see below).
		var at := (t as Transform3D).origin - (t as Transform3D).basis.z * 5.0
		var kind := _car_kind(rng.randf(), layout.is_mainland)   # (drawn first: the others keep theirs)
		var col := kind_colour(kind, CAR_COLORS[rng.randi() % CAR_COLORS.size()])
		out.append([Transform3D((t as Transform3D).basis, at), kind, col])
	return out


func _parked_cars(rect: Rect2, rng: RandomNumberGenerator, xf: Array, custom: Array) -> void:
	var T := layout.terrain
	for r in layout.roads.roads:
		if r["kind"] != "minor" or float(r["w"]) < 14.0:
			continue
		var pts := CityRoads._simplify(r["pts"], 0.5)
		var hw: float = float(r["w"]) * 0.5
		var total := CityRoads.length_of(pts)
		var acc := 0.0
		for i in pts.size() - 1:
			var a := pts[i]
			var b := pts[i + 1]
			var L := a.distance_to(b)
			var dir := (b - a) / maxf(L, 0.001)
			var right := Vector2(-dir.y, dir.x)
			for side: float in [-1.0, 1.0]:
				var d := 0.0
				while d < L:
					var along := acc + d
					var p2 := a + dir * d + right * side * (hw - 1.5)
					if along > 12.0 and along < total - 12.0 and rect.has_point(p2) and rng.randf() < 0.6 \
							and layout.roads.field_at(p2).w > 6.0:
						# Parked facing with the traffic on that side (right-hand drive lanes: +side = with dir).
						var f2 := dir if side > 0.0 else -dir
						var fwd := Vector3(f2.x, 0.0, f2.y)
						var pos := Vector3(p2.x, 0.02 + T.road_y(p2.x, p2.y), p2.y)
						var grade := (T.road_y(p2.x + f2.x, p2.y + f2.y) - T.road_y(p2.x - f2.x, p2.y - f2.y)) * 0.5
						var basis := Basis.looking_at((fwd + Vector3.UP * grade).normalized(), Vector3.UP)
						xf.append(Transform3D(basis, pos + basis.z * 5.0))
						custom.append(Color(0.0, 5.0, 10.0, 0.0))
					d += rng.randf_range(6.2, 7.5)
			acc += L


## The part of segment a→b inside r (Liang–Barsky), or [] if under 1 m.
static func _clip_segment(a: Vector3, b: Vector3, r: Rect2) -> Array:
	var t0 := 0.0
	var t1 := 1.0
	var dx := b.x - a.x
	var dz := b.z - a.z
	for e in [[-dx, a.x - r.position.x], [dx, r.end.x - a.x], [-dz, a.z - r.position.y], [dz, r.end.y - a.z]]:
		var pp: float = e[0]
		var q: float = e[1]
		if absf(pp) < 1e-9:
			if q < 0.0:
				return []
		else:
			var t := q / pp
			if pp < 0.0:
				t0 = maxf(t0, t)
			else:
				t1 = minf(t1, t)
	if t1 - t0 <= 0.0:
		return []
	var s0 := a.lerp(b, t0)
	var s1 := a.lerp(b, t1)
	s0.y = 0.0
	s1.y = 0.0
	return [] if s0.distance_to(s1) < 1.0 else [s0, s1]


func _add_occluder(root: Node3D, key: Vector2i) -> void:
	var v := PackedVector3Array()
	var idx := PackedInt32Array()
	for b in _by_chunk.get(key, []):
		if b["kind"] not in ["normal", "landmark"] or BuildingMesher.shaped(b):
			continue  # a rectangular occluder leaks outside rounded/notched facades
		var t: Array = b["tiers"][0]
		if t[5] - t[4] < 20.0 or t[2] - t[0] < 12.0 or t[3] - t[1] < 12.0:
			continue
		# Slightly shrunken so occluders never poke out of their building.
		var x0: float = t[0] + 0.5
		var z0: float = t[1] + 0.5
		var x1: float = t[2] - 0.5
		var z1: float = t[3] - 0.5
		var y1: float = t[5] - 0.5
		var y0: float = t[4] + 0.5
		if b.has("street_use"):
			# Preserve the tower occluder above the accessible ground floor.
			y0 = maxf(y0, float(b["apt"]["y1"]) + 0.5)
		elif b.has("apt"):
			# A home is cut into this tower: an occluder round the room would
			# hide the whole city from inside it (the view is the point), so
			# it stops below the room's floor.
			y1 = minf(y1, float(b["apt"]["y0"]) - 0.5)
		if y1 - y0 < 19.0:
			continue
		var base := v.size()
		var X := CityLayout.bxf(b)
		for q: Vector3 in [Vector3(x0, y0, z0), Vector3(x1, y0, z0), Vector3(x1, y0, z1), Vector3(x0, y0, z1),
				Vector3(x0, y1, z0), Vector3(x1, y1, z0), Vector3(x1, y1, z1), Vector3(x0, y1, z1)]:
			v.append(X * q)
		for f in [[0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7], [4, 5, 6, 7]]:
			idx.append_array([base + f[0], base + f[1], base + f[2], base + f[0], base + f[2], base + f[3]])
	if v.is_empty():
		return
	var occ := ArrayOccluder3D.new()
	occ.set_arrays(v, idx)
	var oi := OccluderInstance3D.new()
	oi.occluder = occ
	root.add_child(oi)


func loaded_chunk_count() -> int:
	return _loaded.size()
