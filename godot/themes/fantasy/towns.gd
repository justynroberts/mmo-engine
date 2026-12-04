extends RefCounted
## Settlements and their character. Every square in the world file is the heart of a village or town (the squares
## inside the city are all the city), and each gets a look and a trade from the square itself, so every client
## agrees and no two neighbouring villages look alike:
## - a palette: what colour its roofs, plaster, timber and stone are (tints on the Medieval Village materials),
## - a way of building: stone or plaster ground floors, round or flat doors, how many storeys, jettied upper
##   floors, how steep the roofs are, fences, paving,
## - a trade, from what is round it, that decides what lies about the yards and the square: fishing by the sea or
##   a lake, mining under the crags, a market town when it is big, farming otherwise.
## A house in no settlement is a farmstead, styled by the stretch of country it stands in.

const REACH := 150.0   # how far from its square a village's houses go
const COUNTRY := 320.0 # farmsteads share a look across a stretch of country this wide

## Tints on the kit's materials, by material name: a colour to multiply by, or [colour, saturation] to wash the
## texture's own colour out first (so red tiles can become slate). The first is the kit as it comes.
const PALETTES := [
	{"name": "terracotta"},
	{"name": "slate", "MI_RoundTiles": [Color(0.66, 0.74, 0.88), 0.0], "MI_Plaster": Color(0.97, 0.97, 0.95), "MI_WoodTrim": Color(0.62, 0.57, 0.54)},
	{"name": "straw", "MI_RoundTiles": [Color(1.12, 0.94, 0.62), 0.0], "MI_Plaster": Color(1.03, 1.02, 0.97), "MI_WoodTrim": Color(0.62, 0.55, 0.48)},
	{"name": "moss", "MI_RoundTiles": [Color(0.62, 0.82, 0.48), 0.15], "MI_Plaster": Color(0.93, 0.92, 0.84), "MI_WoodTrim": Color(0.56, 0.52, 0.46)},
	{"name": "ochre", "MI_RoundTiles": Color(0.7, 0.48, 0.38), "MI_Plaster": Color(1.0, 0.78, 0.5), "MI_WoodTrim": Color(0.76, 0.63, 0.5)},
	{"name": "plum", "MI_RoundTiles": [Color(0.66, 0.46, 0.6), 0.0], "MI_Plaster": Color(1.0, 0.88, 0.86), "MI_WoodTrim": Color(0.6, 0.5, 0.5)},
	{"name": "charcoal", "MI_RoundTiles": [Color(0.46, 0.46, 0.5), 0.0], "MI_Plaster": Color(0.82, 0.88, 1.0), "MI_WoodTrim": Color(0.44, 0.41, 0.41), "MI_UnevenBrick": Color(0.78, 0.8, 0.88)},
	{"name": "sandstone", "MI_RoundTiles": [Color(1.05, 0.82, 0.62), 0.5], "MI_Plaster": Color(0.98, 0.9, 0.74), "MI_UnevenBrick": Color(1.05, 0.9, 0.7), "MI_Brick": Color(1.0, 0.86, 0.7)},
	# The capital's own (villages draw only from the eight above: VILLAGE_PALETTES).
	{"name": "grime", "MI_RoundTiles": [Color(0.5, 0.43, 0.38), 0.1], "MI_Plaster": Color(0.62, 0.57, 0.5), "MI_WoodTrim": Color(0.4, 0.36, 0.33), "MI_UnevenBrick": Color(0.66, 0.62, 0.58), "MI_Brick": Color(0.6, 0.52, 0.48)},
	{"name": "soot", "MI_RoundTiles": [Color(0.4, 0.38, 0.4), 0.0], "MI_Plaster": Color(0.7, 0.62, 0.52), "MI_WoodTrim": Color(0.36, 0.33, 0.31), "MI_UnevenBrick": Color(0.6, 0.58, 0.56), "MI_Brick": Color(0.55, 0.5, 0.47)},
	{"name": "limestone", "MI_RoundTiles": [Color(0.56, 0.66, 0.84), 0.0], "MI_Plaster": Color(1.04, 1.02, 0.96), "MI_WoodTrim": Color(0.7, 0.66, 0.6), "MI_UnevenBrick": Color(1.12, 1.08, 1.0), "MI_Brick": Color(1.1, 1.05, 0.98)},
	{"name": "verdigris", "MI_RoundTiles": [Color(0.5, 0.8, 0.7), 0.0], "MI_Plaster": Color(1.02, 0.98, 0.9), "MI_WoodTrim": Color(0.66, 0.6, 0.54), "MI_UnevenBrick": Color(1.08, 1.02, 0.94)},
	{"name": "claret", "MI_RoundTiles": Color(0.78, 0.36, 0.34), "MI_Plaster": Color(1.0, 0.93, 0.82), "MI_WoodTrim": Color(0.52, 0.4, 0.34), "MI_Brick": Color(1.0, 0.8, 0.74)},
	{"name": "honey", "MI_RoundTiles": [Color(0.86, 0.6, 0.4), 0.4], "MI_Plaster": Color(1.0, 0.86, 0.6), "MI_WoodTrim": Color(0.68, 0.56, 0.44), "MI_UnevenBrick": Color(1.0, 0.92, 0.78)},
]
const VILLAGE_PALETTES := 8

## The capital's districts (worldgen `city_districts` marks each with a `district_<name>` box): how each builds, the
## palettes its houses are painted from (each house one of them, so a street is of a kind without being of a
## colour), what trade lies about its yards, and whether lanterns hang in its streets. The upper town and the
## citadel build tall in pale stone under blue slate; the merchants in tall jettied terraces of every colour; the
## craftsmen plainer, in timber and ochre; the Liberties low, dark and unlit.
const DISTRICTS := {
	"citadel": {"title": "An Caisleán", "pals": [10], "trade": "mining", "lanterns": 2,
		"style": {"stone": 1.0, "round_door": 0.85, "timber_frame": false, "floors": [2, 3], "jetty": 0.0, "pitch": 1.1, "woodgrid": 0.0, "shutters_open": true, "fence": "metal", "paving": "Floor_Brick", "vines": 0.0, "balconies": false, "chimney": 1}},
	"noble": {"title": "An Baile Uachtarach", "pals": [10, 10, 11, 1], "trade": "market", "lanterns": 2,
		"style": {"stone": 1.0, "round_door": 0.85, "timber_frame": false, "floors": [3, 4], "jetty": 0.0, "pitch": 1.3, "woodgrid": 0.0, "shutters_open": true, "fence": "metal", "paving": "Floor_Brick", "vines": 0.35, "balconies": true, "chimney": 1}},
	"close": {"title": "Clós na hArdeaglaise", "pals": [10, 1], "trade": "market", "lanterns": 2,
		"style": {"stone": 1.0, "round_door": 0.85, "timber_frame": false, "floors": [2, 3], "jetty": 0.0, "pitch": 1.3, "woodgrid": 0.0, "shutters_open": true, "fence": "metal", "paving": "Floor_Brick", "vines": 0.35, "balconies": false, "chimney": 1}},
	"merchant": {"title": "Sráid na gCeannaithe", "pals": [12, 0, 5, 13, 1, 7], "trade": "market", "lanterns": 2,
		"style": {"stone": 0.7, "round_door": 0.5, "timber_frame": true, "floors": [3, 4], "jetty": 0.45, "pitch": 1.3, "woodgrid": 0.4, "shutters_open": true, "fence": "metal", "paving": "Floor_RedBrick", "vines": 0.15, "balconies": true, "chimney": 0}},
	"craft": {"title": "Ceathrú na gCeardaithe", "pals": [4, 13, 0, 7], "trade": "mining", "lanterns": 3,
		"style": {"stone": 0.35, "round_door": 0.15, "timber_frame": true, "floors": [2, 3], "jetty": 0.2, "pitch": 0.95, "woodgrid": 0.8, "shutters_open": true, "fence": "wood", "paving": "Floor_UnevenBrick", "vines": 0.0, "balconies": false, "chimney": 0}},
	"slum": {"title": "Na Saoirsí", "pals": [8, 9, 8, 6], "trade": "fishing", "lanterns": 0,
		"style": {"stone": 0.0, "round_door": 0.15, "timber_frame": true, "floors": [1, 2], "jetty": 0.45, "pitch": 0.8, "woodgrid": 0.8, "shutters_open": false, "fence": "none", "paving": "Floor_UnevenBrick", "vines": 0.0, "balconies": false, "chimney": 0}},
}
var districts: Array = [] # [{name, rect, town}], smallest first
var earths: Array = []    # city ground worn to earth, not paved: the Liberties and its yard
var greens: Array = []    # city ground left as grass: the park, gardens, the cathedral's close

## What lies about, by trade: [name, scale], a name being a Resource Bits file, or "d:" a Dungeon piece, "v:" a
## village one, "t:" a tool, "p:" a Fantasy Props one (theme.gd _dress_path). Yards draw a few from `yard`; one house in `work_every` is the
## trade's workshop and has `work` laid out by its door; the square has `stall` goods on its tables and `square`
## piles round its edge.
const TRADES := {
	"farming": {
		"yard": [["Wood_Log_Stack", 1.3], ["p:FarmCrate_Apple", 1.4], ["Pallet_Wood_Covered_A", 1.2], ["p:Barrel_Apples", 1.3], ["Textiles_B", 1.2], ["p:FarmCrate_Carrot", 1.4], ["p:Bucket_Wooden_1", 1.4], ["p:Bag", 1.3], ["d:trunk_small_A", 1.0]],
		"work": [["p:Workbench", 1.3], ["t:axe", 1.4], ["t:saw", 1.3], ["p:FarmCrate_Empty", 1.4], ["Wood_Planks_Stack_Medium", 1.2], ["Wood_Log_Stack", 1.3]],
		"work_every": 4,
		"stall": ["p:FarmCrate_Apple", "d:plate_food_B", "p:FarmCrate_Carrot", "d:plate_food_A", "Textiles_A", "p:Pot_1_Lid", "d:bottle_C_brown", "p:Carrot"],
		"square": [["Wood_Log_Stack", 1.3], ["p:Barrel_Apples", 1.3], ["p:Barrel_Holder", 1.3], ["Pallet_Wood_Covered_B", 1.2], ["p:FarmCrate_Carrot", 1.4]],
		"stalls": 2,
	},
	"fishing": {
		"yard": [["Pallet_Wood_Covered_A", 1.2], ["p:Rope_3", 1.4], ["d:barrel_small_stack", 1.0], ["t:rope_bundle_B", 1.4], ["p:Barrel", 1.3], ["p:Bucket_Wooden_1", 1.4], ["p:Crate_Wooden", 1.2]],
		"work": [["Pallet_Wood_Covered_B", 1.2], ["t:rope_bundle_A", 1.4], ["t:rope_bundle_B", 1.4], ["t:bucket_metal", 1.2], ["t:lantern", 1.3], ["d:barrel_small", 1.0]],
		"work_every": 3,
		"stall": ["d:plate_food_A", "d:barrel_small", "t:bucket_metal", "d:plate_food_B", "d:box_small", "d:bottle_C_green", "d:plate_stack"],
		"square": [["d:barrel_large", 1.0], ["p:Rope_2", 1.5], ["Pallet_Wood_Covered_A", 1.2], ["p:Crate_Wooden", 1.2], ["p:Barrel", 1.3]],
		"stalls": 3,
	},
	"mining": {
		"yard": [["Stone_Bricks_Stack_Small", 1.2], ["p:Pickaxe_Bronze", 1.3], ["Iron_Nuggets", 1.4], ["t:shovel", 1.3], ["p:Crate_Metal", 1.2], ["t:bucket_metal", 1.2], ["p:Chain_Coil", 1.3]],
		"work": [["p:Anvil_Log", 1.3], ["p:Whetstone", 1.3], ["t:tongs", 1.3], ["t:hammer", 1.3], ["Iron_Bars_Stack_Small", 1.2], ["p:Crate_Metal", 1.2]],
		"work_every": 3,
		"stall": ["Iron_Bars_Stack_Small", "p:Sword_Bronze", "Copper_Bars_Stack_Small", "p:Axe_Bronze", "Iron_Nuggets", "p:Pickaxe_Bronze", "p:Shield_Wooden"],
		"square": [["Stone_Bricks_Stack_Large", 1.2], ["Stone_Chunks_Large", 1.3], ["Iron_Bars_Stack_Medium", 1.2], ["t:anvil", 1.4], ["d:trunk_medium_A", 1.0]],
		"stalls": 2,
	},
	"market": {
		"yard": [["d:crates_stacked", 1.0], ["p:Barrel", 1.3], ["Textiles_Stack_Large_Colored", 1.1], ["p:Vase_2", 1.3], ["Pallet_Wood_Covered_B", 1.2], ["p:Crate_Wooden", 1.2], ["p:Vase_4", 1.3], ["d:box_small_decorated", 1.0], ["p:Bag", 1.3]],
		"work": [["p:Anvil_Log", 1.3], ["p:Whetstone", 1.3], ["t:hammer", 1.3], ["p:WeaponStand", 1.3], ["Iron_Bars_Stack_Small", 1.2], ["p:Dummy", 1.3]],
		"work_every": 6,
		"stall": ["Textiles_Stack_Large_Colored", "p:Potion_1", "d:coin_stack_medium", "t:map", "p:Chalice", "t:journal_open", "p:Potion_4", "p:SmallBottles_1", "p:Coin_Pile_2", "p:Pouch_Large", "p:Book_Stack_1", "p:Vase_4"],
		"square": [["d:barrel_large_decorated", 1.0], ["p:WeaponStand", 1.3], ["Textiles_Stack_Large", 1.1], ["p:Barrel_Holder", 1.3], ["p:Chest_Wood", 1.2], ["p:Crate_Wooden", 1.2]],
		"stalls": 6,
	},
}

var list: Array = []   # [{c, r, v, trade, pal, style}], the city's squares as one
var _city := Rect2()
## land.gd cold_at, set by the theme before survey: how cold it is at a latitude, for the north's palettes.
var cold_at := Callable()
const COLD_PALETTES := [1, 6, 3] # slate, charcoal, moss
var _country := {}     # stretch of country key -> farmstead character

## Look the world over once: its squares, and what is round each.
const HOUSE_GRID := 110.0
var grounds: Array = [] # every square's ground (Rect2), for the land to pave or wear bare

func survey(world: RefCounted) -> void:
	list.clear()
	grounds.clear()
	earths.clear()
	greens.clear()
	districts.clear()
	_country.clear()
	var squares: Array = []
	var crags: Array = []
	var houses: Array = []
	for o in world.objects:
		var t := String(o.get("t", ""))
		if not o.has("b"):
			continue
		var b: Array = o["b"]
		var c := Vector2((float(b[0]) + float(b[2])) / 2.0, (float(b[1]) + float(b[3])) / 2.0)
		match t:
			"city": _city = Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1]))
			"square":
				squares.append([c, absi(int(o.get("v", 0)))])
				grounds.append(Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1])))
			"crag": crags.append(c)
			"house": houses.append(c)
			"park", "garden", "close":
				greens.append(Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1])))
			"plaza":
				grounds.append(Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1])))
			_:
				if t.begins_with("district_") and DISTRICTS.has(t.trim_prefix("district_")):
					var name := t.trim_prefix("district_")
					var rect := Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1]))
					var dd: Dictionary = DISTRICTS[name]
					districts.append({"name": name, "rect": rect, "town": {"c": c, "r": rect.size.length() / 2.0, "v": absi(int(o.get("v", 0))), "trade": dd["trade"], "pal": int(dd["pals"][0]),
						"pals": dd["pals"], "style": dd["style"], "kind": "town", "district": name, "lanterns": int(dd["lanterns"]), "describe": "%s (%s)" % [dd["title"], name]}})
	districts.sort_custom(func(a, b): return (a["rect"] as Rect2).get_area() < (b["rect"] as Rect2).get_area())
	if not districts.is_empty():
		# A city of districts is paved from wall to wall, but for its green places and the Liberties' earth.
		grounds.append(_city.grow(-9.0))
	for d in districts:
		if d["name"] == "slum":
			earths.append(d["rect"])
	# Houses by HOUSE_GRID square, so counting those round a square looks at its neighbours, not every house there is.
	var grid := {}
	for h in houses:
		var k := Vector2i(int(floor(h.x / HOUSE_GRID)), int(floor(h.y / HOUSE_GRID)))
		if not grid.has(k):
			grid[k] = []
		grid[k].append(h)
	var city_done := false
	for s in squares:
		var c: Vector2 = s[0]
		var v: int = s[1]
		if _city.has_area() and _city.has_point(c):
			if city_done:
				continue
			city_done = true
			list.append(_make(_city.get_center(), _city.size.length() / 2.0, v, "market", world))
			continue
		var count := 0
		for gx in range(int(floor(c.x / HOUSE_GRID)) - 1, int(floor(c.x / HOUSE_GRID)) + 2):
			for gy in range(int(floor(c.y / HOUSE_GRID)) - 1, int(floor(c.y / HOUSE_GRID)) + 2):
				for h in grid.get(Vector2i(gx, gy), []):
					if (h as Vector2).distance_to(c) < 110.0:
						count += 1
		var trade := "farming"
		if _near_water(world, c, 110.0):
			trade = "fishing"
		elif _near(crags, c, 95.0):
			trade = "mining"
		elif count >= 20:
			trade = "market"
		list.append(_make(c, REACH, v, trade, world))
	# Each settlement's inn, as the server picks it (folk.rs inn_of): the house nearest its square, the city's nearest
	# its middle. Folk gather there of an evening; the theme sets tables outside.
	inns.clear()
	for s in list:
		var c: Vector2 = s["c"]
		var best := Vector2.INF
		for gx in range(int(floor(c.x / HOUSE_GRID)) - 1, int(floor(c.x / HOUSE_GRID)) + 2):
			for gy in range(int(floor(c.y / HOUSE_GRID)) - 1, int(floor(c.y / HOUSE_GRID)) + 2):
				for h in grid.get(Vector2i(gx, gy), []):
					if (h as Vector2).distance_to(c) < best.distance_to(c):
						best = h
		if best.distance_to(c) < 80.0:
			inns[Vector2i(roundi(best.x), roundi(best.y))] = true

var inns := {} # rounded house middle -> true

## Whether the house with this middle is its settlement's inn.
func is_inn(middle: Vector2) -> bool:
	return inns.has(Vector2i(roundi(middle.x), roundi(middle.y)))

func in_city(p: Vector2) -> bool:
	return _city.has_area() and _city.has_point(p)

## The settlement `p` is in, or the character of the farmsteads round it.
## The capital's district `p` is in ("" outside them all).
func district_at(p: Vector2) -> String:
	for d in districts:
		if (d["rect"] as Rect2).has_point(p):
			return d["name"]
	return ""

func at(p: Vector2) -> Dictionary:
	for d in districts:
		if (d["rect"] as Rect2).has_point(p):
			return d["town"]
	var best: Dictionary = {}
	var bd := INF
	for s in list:
		var d: float = (s["c"] as Vector2).distance_to(p)
		if d < s["r"] and d < bd:
			bd = d
			best = s
	if not best.is_empty():
		return best
	var k := Vector2i(floori(p.x / COUNTRY), floori(p.y / COUNTRY))
	if not _country.has(k):
		_country[k] = _make(Vector2(k) * COUNTRY, 0.0, absi(k.x * 73856093 ^ k.y * 19349663), "farming", null)
		_country[k]["farmstead"] = true
	return _country[k]

func _make(c: Vector2, r: float, v: int, trade: String, _world) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = v * 2654435761 + 17
	var big := trade == "market"
	var style := {
		"stone": [0.0, 0.35, 0.7, 1.0][rng.randi() % 4],        # share of houses with a stone ground floor
		"round_door": [0.15, 0.5, 0.85][rng.randi() % 3],
		"timber_frame": rng.randf() < 0.5,                        # door frames of timber, or brick
		"floors": [1, 2] if not big else [2, 3],                   # storeys, least and most
		"jetty": [0.0, 0.2, 0.45][rng.randi() % 3],
		"pitch": [0.8, 0.95, 1.1, 1.3][rng.randi() % 4],          # how steep the roofs are
		"woodgrid": [0.1, 0.4, 0.8][rng.randi() % 3],             # share of upper walls with timber framing
		"shutters_open": rng.randf() < 0.5,
		"fence": ["wood", "wood", "metal", "none"][rng.randi() % 4],
		"paving": ["Floor_UnevenBrick", "Floor_Brick", "Floor_RedBrick"][rng.randi() % 3],
		"vines": [0.0, 0.15, 0.35][rng.randi() % 3],
		"balconies": rng.randf() < 0.5,
		"chimney": rng.randi() % 2,
	}
	if trade == "fishing":
		style["floors"] = [1, 2]
	var pal := rng.randi() % VILLAGE_PALETTES
	if cold_at.is_valid() and float(cold_at.call(c.y)) > 0.55:
		pal = COLD_PALETTES[pal % COLD_PALETTES.size()] # the north builds in slate and dark stone, under moss
	return {"c": c, "r": r, "v": v, "trade": trade, "pal": pal, "style": style,
		"describe": "%s village, %s" % [trade, PALETTES[pal]["name"]] if r > 0.0 else "farmstead"}

static func _near(points: Array, c: Vector2, d: float) -> bool:
	for p in points:
		if (p as Vector2).distance_to(c) < d:
			return true
	return false

## Sea (ground below sea level) or a lake within `d` of `c`.
static func _near_water(world: RefCounted, c: Vector2, d: float) -> bool:
	if world.has_sea:
		for k in 16:
			var a := TAU * k / 16.0
			for r: float in [d * 0.35, d * 0.7, d]:
				var p := c + Vector2(cos(a), sin(a)) * r
				if world.height(p.x, p.y) < world.sea_level - 0.2:
					return true
	# The lakes of the cells within `d` (world_data.gd water_near), not every lake there is.
	var cell: float = world.CELL
	for gx in range(int(floor((c.x - d) / cell)), int(floor((c.x + d) / cell)) + 1):
		for gy in range(int(floor((c.y - d) / cell)), int(floor((c.y + d) / cell)) + 1):
			for l in world.water_near((gx + 0.5) * cell, (gy + 0.5) * cell).lakes:
				var b: Array = l["b"]
				var q := Vector2(clampf(c.x, float(b[0]), float(b[2])), clampf(c.y, float(b[1]), float(b[3])))
				if q.distance_to(c) < d:
					return true
	return false
