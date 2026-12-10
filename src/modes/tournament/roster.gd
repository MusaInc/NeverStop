class_name TourneyRoster
extends RefCounted
## Who drives in a Sky Tournament: the player's own driver profile (saved,
## editable name and badge, level, stats) and the 23 AI drivers dealt for a
## tournament (names, cars, paints, personalities, skills).
##
## A competitor is plain data (a Dictionary) so the same record can come from
## a future lobby service: {"id", "name", "level", "badge", "colour", "car",
## "paint", "mods", "kind" ("local" | "bot" | "remote"), "persona", "skill"}.

const SIZE := 24

## Badges (avatars): a glyph drawn by TourneyHud on the driver's colour.
const BADGES := ["bolt", "crown", "star", "flame", "skull", "wing", "heart", "diamond", "moon", "eye", "paw", "spark"]
const COLOURS := [Color("#FF3B6B"), Color("#FFB000"), Color("#2FD0FF"), Color("#7CFF4F"), Color("#B26BFF"),
	Color("#FF7A1A"), Color("#00E0B0"), Color("#FF4FD8"), Color("#FFE14D"), Color("#4F8BFF"), Color("#FFFFFF"), Color("#FF2E2E")]

## Personalities: how a bot races and fights.
##   pace      share of its car's top speed it is willing to use
##   nerve     how close it cuts timing obstacles (0 = waits for a clean gap)
##   rough     how often it shoves others (and how hard it commits)
##   focus     how well it reads the course (picks safe tiles, times hammers)
const PERSONAS := {
	"racer":     {"label": "Racer",     "pace": 1.0,  "nerve": 0.65, "rough": 0.25, "focus": 0.85},
	"bully":     {"label": "Bully",     "pace": 0.9,  "nerve": 0.7,  "rough": 0.95, "focus": 0.6},
	"careful":   {"label": "Careful",   "pace": 0.78, "nerve": 0.2,  "rough": 0.1,  "focus": 0.95},
	"showboat":  {"label": "Showboat",  "pace": 0.95, "nerve": 0.95, "rough": 0.45, "focus": 0.55},
	"steady":    {"label": "Steady",    "pace": 0.86, "nerve": 0.45, "rough": 0.3,  "focus": 0.8},
	"chaos":     {"label": "Wildcard",  "pace": 1.0,  "nerve": 1.0,  "rough": 0.7,  "focus": 0.35},
	"rookie":    {"label": "Rookie",    "pace": 0.8,  "nerve": 0.5,  "rough": 0.2,  "focus": 0.45},
}
const PERSONA_DECK := ["racer", "racer", "racer", "bully", "bully", "careful", "careful", "careful", "showboat", "showboat",
	"steady", "steady", "steady", "steady", "chaos", "chaos", "rookie", "rookie", "rookie", "racer", "steady", "careful", "bully"]

## Gamer-tag parts. Mixed styles so a lobby reads like real people picked them.
const WORDS_A := ["Turbo", "Nitro", "Drift", "Skid", "Velvet", "Rusty", "Lucky", "Sly", "Blaze", "Chrome", "Neon", "Midnight",
	"Sonic", "Mighty", "Lazy", "Cosmic", "Crispy", "Sneaky", "Wobbly", "Golden", "Frosty", "Sunny", "Grumpy", "Pixel",
	"Static", "Thunder", "Bouncy", "Rapid", "Silent", "Feral", "Mega", "Tiny", "Salty", "Spicy", "Polar", "Hyper"]
const WORDS_B := ["Badger", "Fox", "Goose", "Comet", "Pancake", "Rocket", "Wombat", "Viper", "Noodle", "Falcon", "Panda",
	"Taco", "Ghost", "Otter", "Hornet", "Toast", "Pigeon", "Llama", "Shark", "Moose", "Gremlin", "Bandit", "Biscuit",
	"Raccoon", "Yeti", "Kraken", "Waffle", "Lynx", "Cobra", "Penguin", "Dynamo", "Pickle", "Raven", "Hamster"]
const HANDLES := ["kerbcrawler", "apexpredator", "brakelate", "sidewaysSam", "nopedals", "handbrake_hero", "fullsend",
	"gridlocked", "oversteer", "pitlane", "lastlap", "redline", "ghostline", "torquey", "launchctrl", "slipstream",
	"tyresmoke", "shortshift", "dirtyair", "flatout", "bumpdraft", "wheelie", "rampage", "skydiver", "cloudsurfer"]
const FIRST := ["mia", "leo", "zara", "kai", "noah", "ava", "theo", "isla", "omar", "ruby", "jay", "lena", "max", "nia",
	"sam", "yuki", "ola", "finn", "amara", "eli", "ivy", "raf", "tess", "dev"]


## The player's saved driver profile (created on first use).
static func player_profile(save: Node) -> Dictionary:
	var d: Dictionary = save.data.get("tourney", {})
	if not (d is Dictionary) or not d.has("name"):
		var r := RandomNumberGenerator.new()
		r.randomize()
		d = {"name": "Driver%04d" % r.randi_range(1000, 9999), "badge": "bolt", "colour": 0,
			"xp": 0, "played": 0, "wins": 0, "finals": 0, "rounds": 0, "qualified": 0,
			"falls": 0, "knockouts": 0, "best": 0, "streak": 0}
		save.data["tourney"] = d
	return d


## Levels: each needs a little more than the last (lvl 2 at 1000, ~2000 per
## level by 10, capped at 99).
static func level_for(xp: int) -> int:
	var lvl := 1
	var need := 1000
	var acc := 0
	while lvl < 99 and xp >= acc + need:
		acc += need
		lvl += 1
		need = 1000 + (lvl - 1) * 120
	return lvl


## [xp into this level, xp the level needs].
static func level_progress(xp: int) -> Vector2i:
	var lvl := 1
	var need := 1000
	var acc := 0
	while lvl < 99 and xp >= acc + need:
		acc += need
		lvl += 1
		need = 1000 + (lvl - 1) * 120
	return Vector2i(xp - acc, need)


## 3–16 characters: letters, digits, _ and -. Returns "" if nothing usable is left.
static func clean_name(s: String) -> String:
	var out := ""
	for ch in s.strip_edges():
		if (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-":
			out += ch
	out = out.substr(0, 16)
	return out if out.length() >= 3 else ""


static func make_name(r: RandomNumberGenerator, taken: Dictionary) -> String:
	for attempt in 40:
		var n := ""
		match r.randi() % 7:
			0, 1:
				n = WORDS_A[r.randi() % WORDS_A.size()] + WORDS_B[r.randi() % WORDS_B.size()]
			2:
				n = WORDS_A[r.randi() % WORDS_A.size()] + WORDS_B[r.randi() % WORDS_B.size()] + str(r.randi_range(1, 99))
			3:
				n = HANDLES[r.randi() % HANDLES.size()] + ("_" + str(r.randi_range(1, 999)) if r.randf() < 0.6 else "")
			4:
				n = FIRST[r.randi() % FIRST.size()] + ["_", ".", "", "x"][r.randi() % 4] + WORDS_B[r.randi() % WORDS_B.size()].to_lower()
			5:
				n = "xX" + WORDS_B[r.randi() % WORDS_B.size()] + "Xx" if r.randf() < 0.3 else FIRST[r.randi() % FIRST.size()].capitalize() + str(r.randi_range(80, 2009))
			_:
				n = (WORDS_B[r.randi() % WORDS_B.size()] + "_" + WORDS_A[r.randi() % WORDS_A.size()]).to_lower()
		n = n.substr(0, 16)
		if not taken.has(n.to_lower()):
			taken[n.to_lower()] = true
			return n
	return "Driver%d" % r.randi_range(100, 999)


## The field for one tournament: the player first, then 23 AI drivers.
## Skill spreads from rookies to sharks; level loosely follows skill.
static func deal(seed: int, me: Dictionary, my_car: String, car_ids: Array, paints: int) -> Array:
	var r := RandomNumberGenerator.new()
	r.seed = seed
	var field: Array = []
	var taken := {str(me["name"]).to_lower(): true}
	field.append({"id": 0, "name": str(me["name"]), "level": level_for(int(me.get("xp", 0))),
		"badge": str(me.get("badge", "bolt")), "colour": int(me.get("colour", 0)), "car": my_car, "paint": -1,
		"mods": {}, "kind": "local", "persona": "", "skill": 1.0, "wins": int(me.get("wins", 0))})
	var deck: Array = PERSONA_DECK.duplicate()
	for i in deck.size():
		var j := r.randi_range(i, deck.size() - 1)
		var t = deck[i]
		deck[i] = deck[j]
		deck[j] = t
	for i in SIZE - 1:
		var persona: String = deck[i % deck.size()]
		var skill := clampf(r.randfn(0.62, 0.17), 0.25, 0.97)
		if persona == "rookie":
			skill = minf(skill, 0.5)
		var lvl := clampi(int(skill * 60.0 + r.randf_range(-12.0, 18.0)), 1, 99)
		var mods := {}
		if r.randf() < 0.35:
			mods["ram"] = r.randi_range(1, 2)
		field.append({"id": i + 1, "name": make_name(r, taken), "level": lvl,
			"badge": BADGES[r.randi() % BADGES.size()], "colour": r.randi() % COLOURS.size(),
			"car": car_ids[r.randi() % car_ids.size()], "paint": r.randi() % maxi(paints, 1), "mods": mods,
			"kind": "bot", "persona": persona, "skill": skill,
			"wins": maxi(0, int(r.randfn(lvl / 12.0, 1.5)))})
	return field
