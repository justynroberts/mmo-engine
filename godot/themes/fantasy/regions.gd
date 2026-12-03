extends RefCounted
## Hibernia's country, region by region. The world is Ireland, so its regions are Ireland's: the bare limestone of
## the Burren, the bogs of the midlands and the blanket bog of the west, heather and granite on the mountains, the
## oakwoods of Killarney and the Wicklow glens, the lake country of the Erne, the coast all round, and the green
## pasture of the Golden Vale and Meath between. Each has its own pieces (assets/hibernia/<region>/, listed in
## assets/hibernia/manifest.json), its own ground (region_maps, read by the ground and grass shaders) and its own
## field boundaries: dry stone walls in the west, laid hedges in the east.
##
## Every named place also gets what its own story or its name says it should have (`sites`): the round tower and
## crosses of Clonmacnoise, the Lia Fáil on Tara, the passage tombs of Brú na Bóinne, a ringfort's banks by a
## village called Ráth, turf stacks by one called Móna, a church and graves by one called Cill. All of it is placed
## from positions and names alone, so every client sees the same.

const ROOT := "res://themes/fantasy/assets/hibernia/"

enum { MEADOW, OAKWOOD, BOG, BURREN, UPLANDS, LAKELAND, COAST }
const NAMES := ["meadow", "oakwood", "bog", "burren", "uplands", "lakeland", "coast"]

## Ireland's own country, in fractions of the world's size: [region, x, y, rx, ry], first match wins.
const ZONES := [
	[BURREN, 0.363, 0.572, 0.042, 0.027],   # the Burren, north Clare
	[OAKWOOD, 0.295, 0.790, 0.034, 0.030],  # Killarney's oakwoods
	[OAKWOOD, 0.712, 0.590, 0.026, 0.036],  # the Wicklow glens
	[OAKWOOD, 0.546, 0.586, 0.024, 0.022],  # Coill na Mac Tíre, the wolves' wood
	[OAKWOOD, 0.581, 0.150, 0.020, 0.016],  # Doire, the oak grove
	[OAKWOOD, 0.680, 0.650, 0.022, 0.018],  # the oaks of Shillelagh
	[LAKELAND, 0.526, 0.282, 0.064, 0.043], # Fermanagh and the Erne
	[LAKELAND, 0.603, 0.343, 0.044, 0.032], # the drumlin lakes of Cavan and Monaghan
	[BOG, 0.590, 0.528, 0.062, 0.038],      # the Bog of Allen
	[BOG, 0.490, 0.545, 0.034, 0.044],      # the Shannon bogs by Clonmacnoise
	[BOG, 0.244, 0.330, 0.070, 0.055],      # the blanket bog of Mayo
	[BOG, 0.262, 0.498, 0.050, 0.036],      # Connemara
]
## The Giant's Causeway: its coast is basalt columns.
const CAUSEWAY := [0.675, 0.118, 0.035]

var world: RefCounted
var _n := 256                  # region texels along the world's edge
var _texel := 256.0            # units per texel
var _ids := PackedByteArray()  # region per texel
var _upland := 60.0            # ground higher than this is mountain
var pieces := {}               # "folder/Stem" -> [paths]
var tall := {}                 # path -> height of the piece
var sites: Array = []          # [{c, r, title, words, seed, special}]
var _layouts := {}             # site index -> [[path, Vector2, yaw, scale, sink]]
var maps: Array = []           # [ImageTexture weights burren, bog, uplands, coast; ImageTexture oakwood, lakeland]

func setup(p_world: RefCounted, locations: Array) -> void:
	world = p_world
	_catalogue()
	_survey()
	_find_sites(locations)

# ------------------------------------------------------------------------------------------------- the pieces

func _catalogue() -> void:
	var f := FileAccess.open(ROOT + "manifest.json", FileAccess.READ)
	if f == null:
		return
	var m = JSON.parse_string(f.get_as_text())
	if not m is Dictionary:
		return
	var re := RegEx.create_from_string("^(.*)_[A-Za-z]+_\\d+$")
	for name in m:
		var e: Dictionary = m[name]
		var hit := re.search(String(name))
		if hit == null:
			continue
		var key := String(e.get("category", "")) + "/" + hit.get_string(1)
		var path := ROOT + String(e.get("category", "")) + "/" + String(name) + ".gltf"
		if not pieces.has(key):
			pieces[key] = []
		pieces[key].append(path)
		tall[path] = float(e.get("height", 1.0))
	for k in pieces:
		(pieces[k] as Array).sort()

func has(key: String) -> bool:
	return pieces.has(key)

## One of a stem's variants, by `roll` (any int; the same roll the same piece). "" when there is no such stem.
func piece(key: String, roll: int) -> String:
	var list: Array = pieces.get(key, [])
	if list.is_empty():
		return ""
	return list[absi(roll) % list.size()]

## From a weighted list [[key, weight], ...], one key by `u` in 0..1.
static func weighted(list: Array, u: float) -> String:
	var total := 0.0
	for e in list:
		total += float(e[1])
	var at := u * total
	for e in list:
		at -= float(e[1])
		if at <= 0.0:
			return String(e[0])
	return String(list[-1][0])

## What grows at a tree's foot in a region: one of its ground cover (flowers, ferns, moss, fungi; not the knolls,
## pools or logs), weighted as the cover is. [key, smallest, largest scale].
func floor_piece(reg: int, u: float) -> Array:
	var list: Array = []
	for e in COVER.get(reg, []):
		var k := String(e[0])
		if not (k.contains("Knoll") or k.contains("Pool") or k.contains("Puddle") or k.contains("Log") or k.contains("Stump") or k.contains("Bush")):
			list.append(e)
	if list.is_empty():
		return []
	var total := 0.0
	for e in list:
		total += float(e[1])
	var at := u * total
	for e in list:
		at -= float(e[1])
		if at <= 0.0:
			return [e[0], e[2], e[3]]
	return [list[-1][0], list[-1][2], list[-1][3]]

# ------------------------------------------------------------------------------------------------- the map

func _survey() -> void:
	var size: float = world.size
	_n = clampi(int(size / 256.0), 32, 256)
	_texel = size / _n
	_ids.resize(_n * _n)
	var hs := PackedFloat32Array()
	hs.resize(_n * _n)
	var sea := PackedByteArray()
	sea.resize(_n * _n)
	var land_h := []
	for j in _n:
		for i in _n:
			var x := (i + 0.5) * _texel
			var y := (j + 0.5) * _texel
			var h: float = world.height(x, y)
			hs[j * _n + i] = h
			var wet: bool = world.has_sea and h < world.sea_level - 0.3
			sea[j * _n + i] = 1 if wet else 0
			if not wet and (i + j) % 3 == 0:
				land_h.append(h)
	land_h.sort()
	# The top sixth of the land is mountain (the bold relief puts hills everywhere; only the high ground is upland).
	if not land_h.is_empty():
		_upland = maxf(float(land_h[int(land_h.size() * 0.84)]), float(world.height_top) * 0.12)
	# Lakes big enough to have a lake country round them.
	var lakeside := PackedByteArray()
	lakeside.resize(_n * _n)
	for l in world.lakes:
		var b: Array = l["b"]
		if float(b[2]) - float(b[0]) < 120.0 and float(b[3]) - float(b[1]) < 120.0:
			continue
		var r := Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1])).grow(260.0)
		for j in range(clampi(int(r.position.y / _texel), 0, _n - 1), clampi(int(r.end.y / _texel), 0, _n - 1) + 1):
			for i in range(clampi(int(r.position.x / _texel), 0, _n - 1), clampi(int(r.end.x / _texel), 0, _n - 1) + 1):
				lakeside[j * _n + i] = 1
	var a := Image.create_empty(_n, _n, false, Image.FORMAT_RGBA8)
	var b2 := Image.create_empty(_n, _n, false, Image.FORMAT_RGBA8)
	for j in _n:
		for i in _n:
			var k := j * _n + i
			var fx := (i + 0.5) / _n
			var fy := (j + 0.5) / _n
			var r := MEADOW
			var shore := false
			if sea[k] == 0 and world.has_sea:
				for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 1), Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1)]:
					var q: Vector2i = Vector2i(i, j) + d
					if q.x >= 0 and q.y >= 0 and q.x < _n and q.y < _n and sea[q.y * _n + q.x] == 1:
						shore = true
			var zone := _zone(fx, fy)
			if sea[k] == 1:
				r = COAST
			elif zone == BURREN:
				r = BURREN # the Burren's hills are its own limestone, not mountain
			elif hs[k] > _upland:
				r = UPLANDS
			elif shore and zone != BURREN:
				r = COAST
			elif zone >= 0:
				r = zone
			elif lakeside[k] == 1:
				r = LAKELAND
			_ids[k] = r
			a.set_pixel(i, j, Color(1.0 if r == BURREN else 0.0, 1.0 if r == BOG else 0.0, 1.0 if r == UPLANDS else 0.0, 1.0 if r == COAST else 0.0))
			b2.set_pixel(i, j, Color(1.0 if r == OAKWOOD else 0.0, 1.0 if r == LAKELAND else 0.0, 0.0, 0.0))
	# Soften the edges between regions so the ground blends over a texel or two.
	for img in [a, b2]:
		img.resize(_n / 4, _n / 4, Image.INTERPOLATE_BILINEAR)
		img.resize(_n, _n, Image.INTERPOLATE_CUBIC)
	maps = [ImageTexture.create_from_image(a), ImageTexture.create_from_image(b2)]

func _zone(fx: float, fy: float) -> int:
	var w := Vector2(_noise(fx * 60.0, fy * 60.0), _noise(fx * 60.0 + 17.0, fy * 60.0 + 5.0)) - Vector2(0.5, 0.5)
	fx += w.x * 0.012
	fy += w.y * 0.012
	for z in ZONES:
		var dx := (fx - float(z[1])) / float(z[3])
		var dy := (fy - float(z[2])) / float(z[4])
		if dx * dx + dy * dy < 1.0:
			return int(z[0])
	return -1

## The region at a point; the borders wander (a warp of about half a texel) so a region's edge is ragged, not
## its texels' squares.
func region_at(p: Vector2) -> int:
	if _ids.is_empty():
		return MEADOW
	var s := _texel * 0.7
	var q := p + Vector2(_noise(p.x / 300.0, p.y / 300.0) - 0.5, _noise(p.x / 300.0 + 9.0, p.y / 300.0 + 3.0) - 0.5) * s
	var i := clampi(int(q.x / _texel), 0, _n - 1)
	var j := clampi(int(q.y / _texel), 0, _n - 1)
	return _ids[j * _n + i]

func region_name(p: Vector2) -> String:
	return NAMES[region_at(p)]

func upland_line() -> float:
	return _upland

## Basalt columns on the coast of the Causeway.
func causeway(p: Vector2) -> bool:
	return Vector2(p.x / world.size, p.y / world.size).distance_to(Vector2(CAUSEWAY[0], CAUSEWAY[1])) < CAUSEWAY[2]

## West of the Shannon the fields are walled with stone; east of it, hedged.
func stone_country(p: Vector2) -> bool:
	var r := region_at(p)
	return r in [BURREN, UPLANDS, COAST, BOG] and p.x < world.size * 0.5 or r == BURREN or p.x < world.size * 0.36

static func _h2(x: int, y: int) -> float:
	var u := (x * 374761393 + y * 668265263) & 0x7fffffff
	u = ((u ^ (u >> 13)) * 1274126177) & 0x7fffffff
	return float(u & 0xffff) / 65535.0

## Smooth value noise in 0..1.
static func _noise(x: float, y: float) -> float:
	var ix := floori(x)
	var iy := floori(y)
	var fx := x - ix
	var fy := y - iy
	fx = fx * fx * (3.0 - 2.0 * fx)
	fy = fy * fy * (3.0 - 2.0 * fy)
	return lerpf(lerpf(_h2(ix, iy), _h2(ix + 1, iy), fx), lerpf(_h2(ix, iy + 1), _h2(ix + 1, iy + 1), fx), fy)

static func noise(x: float, y: float) -> float:
	return _noise(x, y)

# ------------------------------------------------------------------------------------------------- what grows where

## Trees by region: [key, weight]. In autumn the broadleaves of the low country turn (the autumn pieces).
const TREES := {
	MEADOW: [["meadow/Tree_Ash", 4], ["meadow/Tree_Oak", 2], ["meadow/Tree_Hawthorn", 3], ["meadow/Tree_Elder", 1], ["oakwood/Tree_Hazel", 1]],
	OAKWOOD: [["oakwood/Tree_Oak", 7], ["oakwood/Tree_Holly", 2], ["oakwood/Tree_Hazel", 2], ["oakwood/Tree_Yew", 1], ["oakwood/Tree_Rowan", 1], ["oakwood/Tree_Elm", 1], ["oakwood/Tree_Dead", 0.4]],
	BOG: [["bog/Tree_Birch", 4], ["bog/Tree_Pine", 2], ["bog/Tree_Dead", 2], ["bog/Tree_Willow", 1]],
	BURREN: [["burren/Tree_Hazel", 4], ["burren/Tree_Thorn", 3], ["burren/Tree_Ash", 1]],
	UPLANDS: [["uplands/Tree_Pine", 3], ["uplands/Tree_Fir", 2], ["uplands/Tree_Birch", 3], ["uplands/Tree_Rowan", 2], ["uplands/Tree_Dead", 0.6]],
	LAKELAND: [["lakeland/Tree_Willow", 3], ["lakeland/Tree_Alder", 3], ["lakeland/Tree_Birch", 2], ["lakeland/Tree_Aspen", 1], ["lakeland/Tree_Osier", 1]],
	COAST: [["coast/Tree_Thorn", 4], ["coast/Tree_Dead", 1], ["meadow/Tree_Hawthorn", 1]],
}
const AUTUMN_TREES := [["autumn/Tree_Beech", 3], ["autumn/Tree_Oak", 3], ["autumn/Tree_Birch", 2], ["autumn/Tree_Hazel", 1], ["autumn/Tree_Rowan", 1], ["autumn/Tree_Bare", 1]]
const BARE := {
	MEADOW: [["autumn/Tree_Bare", 2], ["oakwood/Tree_Dead", 1]], OAKWOOD: [["oakwood/Tree_Dead", 2], ["autumn/Tree_Bare", 1]],
	BOG: [["bog/Tree_Dead", 3]], BURREN: [["burren/Tree_Thorn", 1], ["coast/Tree_Dead", 1]], UPLANDS: [["uplands/Tree_Dead", 2]],
	LAKELAND: [["lakeland/Tree_Drowned", 2], ["autumn/Tree_Bare", 1]], COAST: [["coast/Tree_Dead", 2]],
}
const BUSHES := {
	MEADOW: [["meadow/Bush_Round", 3], ["meadow/Bush_Bramble", 2], ["meadow/Bush_Dogrose", 2], ["autumn/Bush_Haws", 1]],
	OAKWOOD: [["oakwood/Bush_Holly", 3], ["oakwood/Bush_Round", 3], ["oakwood/Fern", 2]],
	BOG: [["bog/Bush_Myrtle", 3], ["bog/Heath_Heather", 3], ["bog/Heath_Ling", 2]],
	BURREN: [["burren/Bush_Scrub", 3], ["burren/Bush_Juniper", 2]],
	UPLANDS: [["uplands/Bush_Gorse", 3], ["uplands/Bush_Bilberry", 2], ["uplands/Heath_Heather", 2]],
	LAKELAND: [["lakeland/Bush_Sallow", 1], ["meadow/Bush_Round", 2], ["oakwood/Bush_Holly", 1], ["meadow/Bush_Bramble", 1]],
	COAST: [["coast/Bush_Gorse", 4], ["coast/Heath_Thrift", 1]],
}
const ROCKS := {
	MEADOW: [["meadow/Rock_Boulder", 3], ["meadow/Rock_Pebbles", 1]], OAKWOOD: [["oakwood/Rock_Boulder", 3], ["oakwood/Rock_Slab", 1]],
	BOG: [["bog/Rock_Boulder", 2], ["bog/Rock_Slab", 1]], BURREN: [["burren/Rock_Clint", 3], ["burren/Rock_Erratic", 1], ["burren/Rock_Rubble", 1]],
	UPLANDS: [["uplands/Rock_Boulder", 3], ["uplands/Rock_Slab", 2], ["uplands/Rock_Scree", 1]], LAKELAND: [["lakeland/Rock_Boulder", 3], ["lakeland/Rock_Pebbles", 1]],
	COAST: [["coast/Rock_Boulder", 3], ["coast/Rock_Slab", 1]],
}
const BOULDERS := {
	MEADOW: [["meadow/Rock_Boulder", 1]], OAKWOOD: [["oakwood/Rock_Boulder", 2], ["oakwood/Rock_Ledge", 1]], BOG: [["bog/Rock_Boulder", 1]],
	BURREN: [["burren/Rock_Erratic", 2], ["burren/Rock_Ledge", 1]], UPLANDS: [["uplands/Rock_Boulder", 2], ["uplands/Rock_Ledge", 1]],
	LAKELAND: [["lakeland/Rock_Boulder", 1]], COAST: [["coast/Rock_Boulder", 2], ["coast/Rock_Ledge", 1]],
}
const SPIRES := {
	MEADOW: [["uplands/Rock_Tor", 1]], OAKWOOD: [["oakwood/Rock_Crag", 1]], BOG: [["uplands/Rock_Tor", 1]],
	BURREN: [["burren/Rock_Scarp", 1], ["burren/Rock_Terrace", 1]], UPLANDS: [["uplands/Rock_Tor", 2], ["uplands/Rock_Crag", 2]],
	LAKELAND: [["oakwood/Rock_Crag", 1]], COAST: [["coast/Rock_Stack", 1], ["coast/Rock_Cliff", 1]],
}

## The ground's cover by region, scattered out in the country: [key, chance per spot, scale lo, hi, drifts].
## A spot is every 4 units; drifts thin a piece to the patches a slow noise picks (bluebells under the oaks,
## bog cotton over a wet hollow) instead of an even sprinkle.
const COVER := {
	MEADOW: [["meadow/Flower_Buttercup", 0.035, 0.9, 1.3, true], ["meadow/Flower_Daisy", 0.03, 0.9, 1.3, true], ["meadow/Flower_Cowslip", 0.015, 0.9, 1.2, true],
		["meadow/Flower_Knapweed", 0.012, 0.9, 1.2, true], ["meadow/Flower_Poppy", 0.008, 0.9, 1.2, true], ["meadow/Cover_Clover", 0.02, 1.0, 1.6, true],
		["meadow/Grass_Tuft", 0.04, 0.9, 1.4, false], ["meadow/Knoll", 0.0015, 0.8, 1.1, false], ["meadow/Bush_Bramble", 0.004, 0.8, 1.2, false]],
	OAKWOOD: [["oakwood/Flower_Bluebell", 0.09, 0.9, 1.4, true], ["oakwood/Flower_Anemone", 0.03, 0.9, 1.3, true], ["oakwood/Flower_Garlic", 0.03, 0.9, 1.3, true],
		["oakwood/Flower_Foxglove", 0.012, 0.9, 1.3, true], ["oakwood/Fern", 0.06, 0.8, 1.4, false], ["oakwood/Cover_Moss", 0.03, 1.0, 1.6, false],
		["oakwood/Cover_Ivy", 0.015, 1.0, 1.5, false], ["oakwood/Cover_Sorrel", 0.015, 1.0, 1.4, true], ["oakwood/Mushroom_Bolete", 0.006, 0.8, 1.2, false],
		["oakwood/Mushroom_Flycap", 0.004, 0.8, 1.2, false], ["oakwood/Mushroom_Penny", 0.004, 0.8, 1.2, false], ["oakwood/Log", 0.004, 0.9, 1.2, false],
		["oakwood/Stump", 0.004, 0.9, 1.2, false], ["oakwood/Litter", 0.03, 1.0, 1.8, false], ["oakwood/Knoll", 0.0015, 0.8, 1.1, false]],
	BOG: [["bog/Cover_Sphagnum", 0.06, 1.0, 1.8, true], ["bog/Flower_Bogcotton", 0.07, 0.9, 1.4, true], ["bog/Flower_Asphodel", 0.015, 0.9, 1.3, true],
		["bog/Flower_Orchid", 0.004, 0.9, 1.2, true], ["bog/Grass_Moor", 0.08, 0.9, 1.5, false], ["bog/Heath_Heather", 0.05, 0.8, 1.3, true],
		["bog/Heath_Ling", 0.03, 0.8, 1.3, true], ["bog/Tussock", 0.06, 0.8, 1.4, false], ["bog/Rushes", 0.03, 0.8, 1.3, true], ["bog/Pool", 0.006, 0.8, 1.4, false],
		["bog/Puddle", 0.01, 0.8, 1.4, false], ["bog/Stump_Bogoak", 0.003, 0.9, 1.2, false], ["bog/Log_Bogoak", 0.002, 0.9, 1.2, false], ["bog/Knoll", 0.0015, 0.8, 1.1, false]],
	BURREN: [["burren/Rock_Pavement", 0.035, 1.0, 1.8, true], ["burren/Rock_Clint", 0.03, 0.8, 1.3, false], ["burren/Rock_Rubble", 0.02, 0.9, 1.3, false],
		["burren/Flower_Gentian", 0.02, 0.9, 1.3, true], ["burren/Flower_Avens", 0.02, 0.9, 1.3, true], ["burren/Flower_Cranesbill", 0.012, 0.9, 1.3, true],
		["burren/Flower_Orchid", 0.008, 0.9, 1.2, true], ["burren/Flower_Rockrose", 0.012, 0.9, 1.3, true], ["burren/Flower_Thyme", 0.015, 0.9, 1.3, true],
		["burren/Fern_Hartstongue", 0.012, 0.9, 1.3, false], ["burren/Grass_Tuft", 0.03, 0.9, 1.3, false], ["burren/Bush_Juniper", 0.006, 0.9, 1.2, false]],
	UPLANDS: [["uplands/Heath_Heather", 0.08, 0.8, 1.4, true], ["uplands/Heath_Gorse", 0.03, 0.8, 1.3, true], ["uplands/Fern_Bracken", 0.05, 0.9, 1.4, true],
		["uplands/Grass_Moor", 0.06, 0.9, 1.4, false], ["uplands/Tussock", 0.04, 0.8, 1.3, false], ["uplands/Bush_Bilberry", 0.02, 0.9, 1.3, true],
		["uplands/Flower_Harebell", 0.01, 0.9, 1.3, true], ["uplands/Flower_Tormentil", 0.012, 0.9, 1.3, true], ["uplands/Rock_Scree", 0.012, 0.9, 1.5, false],
		["uplands/Rock_Slab", 0.006, 0.8, 1.2, false], ["uplands/Knoll", 0.0015, 0.8, 1.1, false]],
	LAKELAND: [["lakeland/Flower_Iris", 0.03, 0.9, 1.3, true], ["lakeland/Flower_Meadowsweet", 0.025, 0.9, 1.3, true], ["lakeland/Flower_Loosestrife", 0.02, 0.9, 1.3, true],
		["lakeland/Flower_Marigold", 0.015, 0.9, 1.3, true], ["lakeland/Rushes", 0.04, 0.8, 1.3, true], ["lakeland/Tussock", 0.04, 0.8, 1.3, false],
		["lakeland/Grass_Tuft", 0.04, 0.9, 1.3, false], ["lakeland/Knoll", 0.0015, 0.7, 1.0, false], ["lakeland/Puddle", 0.006, 0.8, 1.3, false]],
	COAST: [["coast/Heath_Thrift", 0.05, 0.9, 1.4, true], ["coast/Flower_Thrift", 0.04, 0.9, 1.3, true], ["coast/Flower_Campion", 0.03, 0.9, 1.3, true],
		["coast/Tussock_Marram", 0.04, 0.8, 1.3, false], ["coast/Bush_Gorse", 0.01, 0.8, 1.2, false], ["coast/Rock_Slab", 0.006, 0.8, 1.2, false]],
}
## Autumn's floor, over the low country's: bracken, haws, dry grass, mushrooms and fallen leaves.
const AUTUMN_COVER := [["autumn/Fern_Bracken", 0.04, 0.9, 1.4, true], ["autumn/Grass_Dry", 0.05, 0.9, 1.4, false], ["autumn/Litter", 0.03, 1.0, 1.8, false],
	["autumn/Mushroom", 0.01, 0.8, 1.2, false], ["autumn/Bush_Haws", 0.004, 0.8, 1.2, false]]

## Once in a while out in the country, a scene of its region's life or past: [chance per cell, [[key, dx, dy, yaw, scale], ...]]
## (offsets in units from a spot, yaw in turns of the scene).
const SCENES := {
	MEADOW: [
		[0.10, [["meadow/Hay_Rick", 0, 0, 0, 1.0], ["meadow/Hay_Cock", 4, 1, 0.2, 1.0], ["meadow/Hay_Cock", 3, -3, 0.5, 1.0], ["meadow/Hay_Cock", -3, 4, 0.1, 1.0]]],
		[0.06, [["meadow/Stook", 0, 0, 0, 1.0], ["meadow/Stook", 3, 0, 0.1, 1.0], ["meadow/Stook", 6, 0.5, 0.3, 1.0], ["meadow/Stook", 1.5, 3, 0.2, 1.0], ["meadow/Scarecrow", -4, 2, 0, 1.0]]],
		[0.05, [["meadow/Skep", 0, 0, 0, 1.0], ["meadow/Skep", 1.3, 0.2, 0.3, 1.0], ["meadow/Skep", 2.6, -0.1, 0.6, 1.0], ["meadow/Flower_Cowslip", 1, 2, 0, 1.2]]],
		[0.05, [["meadow/Tree_Hawthorn", 0, 0, 0, 1.0], ["sacred/Tree_Rag", 0.1, 0.1, 0.3, 0.0], ["sacred/Stone_Standing", 3, 1, 0.2, 0.8]]], # a fairy thorn: nobody cuts it
		[0.04, [["meadow/Trough", 0, 0, 0, 1.0], ["meadow/Pond", 5, 2, 0, 1.0]]],
		[0.03, [["sacred/Stone_Standing", 0, 0, 0, 1.0]]],
		[0.03, [["ringfort", 0, 0, 0, 1.0]]], # a ringfort in a field, its bank and its thorn
	],
	OAKWOOD: [
		[0.12, [["oakwood/Mushroom_Ring", 0, 0, 0, 1.0], ["oakwood/Mushroom_Flycap", 2.5, 0.5, 0.3, 1.0]]], # a fairy ring
		[0.10, [["oakwood/Logpile", 0, 0, 0, 1.0], ["oakwood/Stump", 3, 1, 0.2, 1.0], ["oakwood/Stump", -2, 3, 0.4, 1.0], ["oakwood/Log", 2, -3, 0.25, 1.0]]],
		[0.06, [["oakwood/Campfire", 0, 0, 0, 1.0], ["oakwood/Log", 2.2, 0, 0.25, 0.9], ["oakwood/Log", -2.2, 0.4, 0.25, 0.9]]],
		[0.06, [["oakwood/Rock_Crag", 0, 0, 0, 1.0], ["oakwood/Fern", 3, 2, 0, 1.2], ["oakwood/Cover_Moss", -2, 3, 0, 1.4]]],
		[0.04, [["oakwood/Tree_Yew", 0, 0, 0, 1.2], ["sacred/Stone_Ogham", 3, 0, 0.1, 1.0]]],
	],
	BOG: [
		[0.18, [["bog/Turf_Bank", 0, 0, 0, 1.0], ["bog/Turf_Bank", 4.2, 0, 0, 1.0], ["bog/Turf_Footing", 1, 3, 0, 1.0], ["bog/Turf_Footing", 3, 3.5, 0.2, 1.0],
			["bog/Turf_Footing", 5, 3, 0.4, 1.0], ["bog/Turf_Stack", 2, 6, 0, 1.0], ["bog/Turf_Stack", 4, 6.5, 0.3, 1.0]]], # a family's cutting, turf drying
		[0.10, [["bog/Togher", 0, 0, 0, 1.0], ["bog/Togher", 0, 4, 0, 1.0], ["bog/Togher", 0, 8, 0, 1.0], ["bog/Togher", 0, 12, 0, 1.0]]], # an old trackway of planks
		[0.08, [["bog/Hag", 0, 0, 0, 1.0], ["bog/Pool", 4, 1, 0, 1.2], ["bog/Pool_Stones", 6, -1, 0, 1.0]]],
		[0.06, [["bog/Log_Bogoak", 0, 0, 0, 1.0], ["bog/Stump_Bogoak", 3, 1, 0, 1.0]]],
		[0.03, [["bog/Cairn_Kerbed", 0, 0, 0, 1.0]]],
	],
	BURREN: [
		[0.10, [["burren/Stone_Dolmen", 0, 0, 0, 1.0], ["burren/Rock_Pavement", 4, 2, 0.1, 1.2], ["burren/Rock_Pavement", -4, -1, 0.3, 1.2]]], # a portal tomb, as at Poulnabrone
		[0.08, [["burren/Stone_Wedge", 0, 0, 0, 1.0], ["burren/Flower_Gentian", 2, 1, 0, 1.2]]],
		[0.08, [["burren/Turlough", 0, 0, 0, 1.0], ["burren/Flower_Avens", 3, 3, 0, 1.2]]], # a lake that comes and goes
		[0.06, [["burren/Stone_Cairn", 0, 0, 0, 1.0]]],
		[0.05, [["burren/Hut", 0, 0, 0, 1.0], ["burren/Wall_Low", 4, 0, 0.25, 1.0]]], # a booley hut
		[0.10, [["burren/Rock_Terrace", 0, 0, 0, 1.0], ["burren/Rock_Pavement", 5, 1, 0, 1.3]]],
	],
	UPLANDS: [
		[0.10, [["uplands/Stone_Cairn", 0, 0, 0, 1.2]]],
		[0.10, [["uplands/Rock_Tor", 0, 0, 0, 1.0], ["uplands/Rock_Scree", 3, 2, 0, 1.4], ["uplands/Rock_Boulder", -3, 2, 0, 1.0]]],
		[0.06, [["uplands/Wall_Tumbled", 0, 0, 0, 1.0], ["uplands/Wall_Tumbled", 4, 0, 0, 1.0], ["uplands/Wall_Corner", 8, 0, 0, 1.0]]], # an old sheep fold
		[0.04, [["uplands/Cairn_Kerbed", 0, 0, 0, 1.0]]],
	],
	LAKELAND: [
		[0.08, [["lakeland/Knoll", 0, 0, 0, 1.4], ["lakeland/Tree_Alder", 1, 0, 0, 0.9]]], # a drumlin's crown
		[0.06, [["lakeland/Pond", 0, 0, 0, 1.0], ["lakeland/Lily_Pads", 0.5, 0.2, 0, 1.0], ["lakeland/Reeds", 2.5, 1, 0, 1.0]]],
		[0.05, [["lakeland/Log", 0, 0, 0, 1.0], ["lakeland/Flower_Iris", 2, 1, 0, 1.2]]],
	],
	COAST: [
		[0.06, [["coast/Currach", 0, 0, 0, 1.0], ["coast/Creels", 2.5, 1, 0.2, 1.0], ["coast/Creels", 3, -1, 0.5, 1.0]]],
		[0.05, [["coast/Tower_Fire", 0, 0, 0, 1.0]]], # a beacon on the headland
		[0.04, [["coast/Whalebones", 0, 0, 0, 1.0]]],
		[0.06, [["coast/Cairn_Kerbed", 0, 0, 0, 1.0]]],
		[0.06, [["coast/Wall_Low", 0, 0, 0, 1.0], ["coast/Wall_Low", 4, 0, 0, 1.0], ["coast/Wall_Gap", 8, 0, 0, 1.0], ["coast/Wall_Low", 12, 0, 0, 1.0]]],
	],
}

# ------------------------------------------------------------------------------------------------- named places

## Places whose own story gives them something no other place has, by title.
## Each item: [key, distance from the middle (in place radii, or units when negative), angle (turns), yaw (turns), scale]
## "ring:N:key:radius" lays N pieces in a ring of that radius (units), each along the ring.
const SPECIAL := {
	"Teamhair": [["sacred/Stone_Standing", 0.0, 0, 0, 1.3], ["ring:24:settlement/Rampart:22", 0, 0, 0, 1.0], ["ring:30:settlement/Rampart:30", 0, 0, 0, 1.0],
		["settlement/Tomb_Passage", -40.0, 0.15, 0, 0.9], ["settlement/Banner", -18.0, 0.6, 0, 1.0], ["settlement/Banner", -18.0, 0.85, 0, 1.0]],
	"Brú na Bóinne": [["settlement/Tomb_Passage", 0.0, 0, 0, 1.6], ["ring:16:sacred/Stone_Standing:17", 0, 0, 0, 0.8], ["settlement/Tomb_Passage", -55.0, 0.2, 0.3, 1.1],
		["settlement/Tomb_Passage", -50.0, 0.65, 0.6, 1.0], ["settlement/Cairn_Kerbed", -24.0, 0.45, 0, 1.0]],
	"Caiseal": [["burren/Rock_Terrace", 0.0, 0, 0, 2.2], ["sacred/Tower", -10.0, 0.1, 0, 1.0], ["sacred/Ruin_Wall", -9.0, 0.4, 0.25, 1.4], ["sacred/Ruin_Arch", -12.0, 0.55, 0.1, 1.2],
		["sacred/Ruin_Wall", -10.0, 0.7, 0, 1.4], ["sacred/Cross_High", -16.0, 0.3, 0, 1.0], ["sacred/Grave", -18.0, 0.85, 0, 1.0], ["sacred/Grave", -19.5, 0.88, 0, 1.0]],
	"Cluain Mhic Nóis": [["sacred/Tower", -10.0, 0.05, 0, 1.0], ["sacred/Tower", -22.0, 0.55, 0, 0.8], ["sacred/Cross_High", -6.0, 0.25, 0, 1.1], ["sacred/Cross_High", -8.0, 0.4, 0.1, 1.0],
		["sacred/Cross_High", -12.0, 0.75, 0, 1.0], ["sacred/Ruin_Wall", -14.0, 0.3, 0.25, 1.3], ["sacred/Ruin_Arch", -16.0, 0.9, 0, 1.2], ["graves:14", -12.0, 0.6, 0, 1.0]],
	"Gleann Dá Loch": [["sacred/Tower", -8.0, 0.2, 0, 1.0], ["sacred/Ruin_Arch", -14.0, 0.7, 0, 1.3], ["sacred/Ruin_Wall", -10.0, 0.5, 0.25, 1.3], ["sacred/Cross_High", -6.0, 0.4, 0, 1.0],
		["sacred/Tree_Yew", -12.0, 0.95, 0, 1.0], ["graves:10", -10.0, 0.35, 0, 1.0], ["sacred/Hut", -22.0, 0.05, 0, 1.0]], # St Kevin's
	"Ailech": [["ring:22:burren/Wall_Straight:13", 0, 0, 0, 1.3], ["uplands/Steps", -11.0, 0.0, 0.25, 1.0], ["ring:30:settlement/Rampart:24", 0, 0, 0, 1.0]],
	"Ráth Cruachan": [["lakeland/Knoll", 0.0, 0, 0, 5.0], ["sacred/Stone_Standing", -20.0, 0.3, 0, 1.0], ["settlement/Cairn_Kerbed", -28.0, 0.6, 0, 1.0],
		["sacred/Stone_Cairn", -32.0, 0.85, 0, 1.0], ["ring:20:settlement/Rampart:40", 0, 0, 0, 1.0]],
	"Dún Ailinne": [["ring:28:settlement/Rampart:26", 0, 0, 0, 1.0], ["settlement/Banner", -10.0, 0.0, 0, 1.0], ["settlement/Beacon", -6.0, 0.5, 0, 1.0]],
	"Ceann Choradh": [["ring:20:settlement/Palisade_Run:18", 0, 0, 0, 1.0], ["settlement/Watch", -10.0, 0.3, 0, 1.0], ["settlement/Banner", -8.0, 0.7, 0, 1.0], ["settlement/Banner", -8.0, 0.9, 0, 1.0]],
	"Tobar Bríde": [["settlement/Well_Holy", 0.0, 0, 0, 1.0], ["sacred/Tree_Rag", -5.0, 0.2, 0, 1.0], ["sacred/Cross_High", -6.0, 0.6, 0, 0.8], ["sacred/Stone_Standing", -5.0, 0.85, 0, 0.7]],
	"Cruach Phádraig": [["uplands/Stone_Cairn", 0.0, 0, 0, 1.4], ["sacred/Hut", -8.0, 0.4, 0, 1.0], ["uplands/Stone_Cairn", -14.0, 0.7, 0, 0.8], ["sacred/Cross_High", -6.0, 0.9, 0, 0.8]],
	"Campa na nDíbheirgeach": [["settlement/Camp", 0.0, 0, 0, 1.0], ["settlement/Tent", -7.0, 0.2, 0.3, 1.0], ["settlement/Tent", -7.0, 0.55, 0.7, 1.0], ["settlement/Rack", -9.0, 0.8, 0, 1.0],
		["settlement/Stores", -6.0, 0.4, 0, 1.0], ["ring:14:settlement/Palisade_Run:15", 0, 0, 0, 1.0]],
	"Bealach na gCreach": [["uplands/Stone_Cairn", 0.0, 0, 0, 1.0], ["settlement/Torch_Post", -5.0, 0.25, 0, 1.0], ["settlement/Torch_Post", -5.0, 0.75, 0, 1.0]],
	"Áth Cliath": [["settlement/Palisade_Gate", 1.15, 0.3, 0.3, 1.2], ["settlement/Banner", 1.1, 0.25, 0, 1.0], ["settlement/Banner", 1.1, 0.35, 0, 1.0], ["settlement/Watch", 1.2, 0.8, 0, 1.0]],
	"Duibhlinn": [["lakeland/Pond", 0.4, 0.2, 0, 3.0], ["sacred/Tower", 0.9, 0.6, 0, 0.9], ["sacred/Cross_High", 0.8, 0.75, 0, 1.0]], # the black pool, and the monastery by it
	"Port Láirge": [["settlement/Watch", 1.0, 0.1, 0, 1.3], ["settlement/Banner", 1.0, 0.6, 0, 1.0]], # Reginald's tower
	"Luimneach": [["settlement/Watch", 1.0, 0.4, 0, 1.2], ["settlement/Palisade_Gate", 1.1, 0.9, 0.2, 1.0]],
	"Loch Garman": [["settlement/Palisade_Gate", 1.1, 0.5, 0.1, 1.0], ["settlement/Banner", 1.0, 0.45, 0, 1.0]],
	"Corcaigh": [["sacred/Ruin_Arch", 1.0, 0.7, 0, 1.2], ["sacred/Cross_High", 0.9, 0.62, 0, 1.0]], # Finbarr's monastery
	"Gaillimh": [["harbour/Rack", 1.0, 0.15, 0, 1.0], ["harbour/Catch", 1.0, 0.2, 0, 1.0], ["harbour/Boat_Currach", 1.1, 0.25, 0.3, 1.0]], # the Claddagh
	"Ard Mhacha": [["sacred/Tower", 0.8, 0.1, 0, 1.0], ["sacred/Cross_High", 0.7, 0.3, 0, 1.1], ["sacred/Cross_High", 0.75, 0.45, 0, 1.0], ["sacred/Stone_Ogham", 0.9, 0.6, 0, 1.0], ["graves:10", 1.0, 0.8, 0, 1.0]],
	"Doire": [["ring:14:oakwood/Tree_Oak:16", 0, 0, 0, 1.0], ["sacred/Ruin_Wall", 1.0, 0.3, 0, 1.2], ["sacred/Cross_High", 0.9, 0.4, 0, 1.0]], # Colm Cille's oak grove
	"Cill Chainnigh": [["sacred/Tower", 0.9, 0.85, 0, 1.0], ["graves:8", 1.0, 0.9, 0, 1.0]],
	"Droichead Átha": [["roads/Bridge_Stone_Grey", 1.2, 0.5, 0, 1.0], ["harbour/Boat_Row", 1.1, 0.7, 0.2, 1.0]],
	"Sligeach": [["coast/Shells", 1.0, 0.2, 0, 2.0], ["coast/Shells", 1.05, 0.25, 0.3, 2.0], ["sacred/Stone_Cairn", 1.6, 0.6, 0, 1.6], ["settlement/Tomb_Passage", 1.7, 0.75, 0, 0.8]], # Medb's cairn, Carrowmore
	"Áth Luain": [["settlement/Watch", 1.0, 0.25, 0, 1.2], ["river/Ford", 1.2, 0.5, 0, 1.0]],
	"Dún Dealgan": [["ring:18:settlement/Rampart:16", -0.0, 0, 0, 1.0], ["sacred/Stone_Standing", 1.5, 0.4, 0, 1.2]], # Cú Chulainn's stone
	"Ceanannas": [["sacred/Tower", 0.8, 0.2, 0, 1.0], ["sacred/Cross_High", 0.7, 0.35, 0, 1.1], ["sacred/Cross_High", 0.75, 0.5, 0, 1.0], ["sacred/Hut", 0.9, 0.65, 0, 1.0]], # Kells
	"Cluain Meala": [["meadow/Skep", 1.0, 0.1, 0, 1.0], ["meadow/Skep", 1.03, 0.12, 0, 1.0], ["meadow/Skep", 1.06, 0.14, 0, 1.0], ["meadow/Flower_Cowslip", 1.1, 0.2, 0, 1.4]], # honey meadow
	"Trá Lí": [["coast/Dune", 1.2, 0.3, 0, 1.0], ["coast/Grass_Marram", 1.2, 0.35, 0, 1.2]],
	"Dún Pádraig": [["sacred/Grave", 0.8, 0.2, 0, 2.0], ["sacred/Stone_Standing", 0.85, 0.22, 0, 1.0], ["sacred/Cross_High", 0.8, 0.35, 0, 1.0], ["settlement/Well_Holy", 1.1, 0.6, 0, 1.0]], # Patrick's grave, Struell's wells
	"Inis": [["sacred/Ruin_Arch", 1.0, 0.5, 0, 1.2], ["sacred/Ruin_Wall", 1.0, 0.55, 0.25, 1.2]], # the friary
	"Ros Comáin": [["sacred/Ruin_Wall", 1.0, 0.3, 0, 1.2], ["oakwood/Tree_Oak", 1.2, 0.4, 0, 1.0]],
	"Cill Dara": [["sacred/Tower", 0.8, 0.1, 0, 1.0], ["settlement/Brazier", 0.75, 0.2, 0, 1.0], ["settlement/Well_Holy", 1.0, 0.4, 0, 1.0]], # Brigid's fire
	"Ceatharlach": [["settlement/Watch", 1.0, 0.35, 0, 1.2], ["settlement/Rampart", 1.1, 0.4, 0.25, 1.0]],
	"Muineachán": [["lakeland/Knoll", 1.3, 0.3, 0, 3.0], ["lakeland/Knoll", 1.4, 0.6, 0, 3.0], ["meadow/Bush_Round", 1.1, 0.45, 0, 1.5]], # the drumlins, the little thickets
	"Dún na nGall": [["settlement/Palisade_Gate", 1.1, 0.4, 0.2, 1.0], ["harbour/Boat_Sail", 1.3, 0.1, 0.3, 1.0]], # the foreigners' fort
	"Cathair na Mart": [["uplands/Stone_Cairn", 1.4, 0.3, 0, 1.0], ["harbour/Mooring", 1.2, 0.6, 0, 1.0]],
	"Lios Mór": [["ring:20:settlement/Rampart:20", 0, 0, 0, 1.0], ["sacred/Ruin_Wall", 1.0, 0.4, 0, 1.2]], # the great ringfort, and its monastery
	"Cúil Raithin": [["uplands/Fern_Bracken", 1.0, 0.1, 0, 1.5], ["uplands/Fern_Bracken", 1.05, 0.15, 0, 1.4], ["uplands/Fern_Bracken", 1.1, 0.2, 0, 1.5]], # the fern corner
	"Inis Ceithleann": [["lakeland/Crannog", 1.6, 0.4, 0, 1.0], ["lakeland/Jetty", 1.3, 0.4, 0, 1.0], ["lakeland/Boat_Row", 1.35, 0.45, 0.2, 1.0]],
	"Béal Feirste": [["coast/Shore_Sand", 1.2, 0.2, 0, 1.0], ["river/Ford", 1.1, 0.3, 0, 1.0]], # the sandbank ford
	"An Muileann gCearr": [["river/Mill", 1.2, 0.3, 0, 1.0]],
	"Durlas": [["ring:16:settlement/Rampart:14", 0, 0, 0, 1.0], ["settlement/Watch", 1.0, 0.2, 0, 1.0]], # the strong fort
	"Cill Airne": [["sacred/Ruin_Arch", 1.1, 0.3, 0, 1.2], ["sacred/Tree_Yew", 1.0, 0.35, 0, 1.3], ["autumn/Bush_Haws", 0.9, 0.5, 0, 1.2]], # Muckross, the sloes
	"Beanntraí": [["harbour/Boat_Sail", 1.3, 0.6, 0.2, 1.0], ["harbour/Wreck", 1.6, 0.7, 0.4, 1.0]],
	"Eochaill": [["ring:9:oakwood/Tree_Yew:10", 0, 0, 0, 1.0]], # the yew wood (the ring stands out past the houses)
	"Ceann tSáile": [["harbour/Tower_Fire", 1.2, 0.6, 0, 1.0], ["harbour/Quay_Grey_Head", 1.1, 0.5, 0, 1.0]],
	"Baile Átha Fhirdhia": [["sacred/Stone_Standing", 1.1, 0.4, 0, 1.0], ["sacred/Stone_Standing", 1.15, 0.43, 0, 0.9], ["lakeland/Path_Stones", 1.2, 0.45, 0, 1.0]], # Ferdia's ford
	"Lios Tuathail": [["ring:16:settlement/Rampart:14", 0, 0, 0, 1.0]],
	"Coill na Mac Tíre": [["oakwood/Rock_Crag", 0.0, 0, 0, 1.4], ["oakwood/Tree_Dead", -10.0, 0.3, 0, 1.0], ["oakwood/Tree_Dead", -14.0, 0.7, 0, 1.0]],
}
## The rings of named forts stand round the place itself; others' rings stand out past the houses.
const RING_AT_MIDDLE := ["Teamhair", "Brú na Bóinne", "Ailech", "Ráth Cruachan", "Dún Ailinne", "Ceann Choradh", "Campa na nDíbheirgeach", "Coill na Mac Tíre"]

## What a village's name says it has, word by word (Irish place-name elements). Each: [[key, scale], ...], set
## down round the village's edge; the first word found leads, the next adds a piece or two.
const WORDS := {
	"cill": [["sacred/Ruin_Wall", 1.1], ["sacred/Cross_High", 0.9], ["sacred/Tree_Yew", 1.0], ["graves:6", 1.0], ["sacred/Stone_Ogham", 1.0]], # a church
	"mainistir": [["sacred/Tower", 0.85], ["sacred/Ruin_Arch", 1.1], ["sacred/Ruin_Wall", 1.1], ["graves:8", 1.0], ["sacred/Cross_High", 1.0]], # an abbey
	"rath": [["ringfort", 1.0], ["meadow/Tree_Hawthorn", 1.0]], # a ringfort, with its fairy thorn
	"lios": [["ringfort", 1.0], ["settlement/Fold", 1.0]],
	"dun": [["settlement/Palisade_Gate", 1.0], ["settlement/Watch", 0.9], ["settlement/Banner", 1.0]], # a fort
	"doire": [["oakwood/Tree_Oak", 1.0], ["oakwood/Tree_Oak", 0.9], ["oakwood/Tree_Oak", 1.1], ["oakwood/Logpile", 1.0]], # an oak grove
	"gort": [["meadow/Hay_Rick", 1.0], ["meadow/Stook", 1.0], ["meadow/Stook", 1.0], ["meadow/Scarecrow", 1.0]], # a tilled field
	"mona": [["bog/Turf_Stack", 1.0], ["bog/Turf_Stack", 1.0], ["bog/Turf_Bank", 1.0], ["settlement/Cart", 1.0]], # bog
	"ath": [["lakeland/Path_Stones", 1.0], ["roads/Bridge_Clapper", 1.0]], # a ford
	"cluain": [["meadow/Skep", 1.0], ["meadow/Skep", 1.0], ["meadow/Flower_Buttercup", 1.3], ["meadow/Flower_Cowslip", 1.3]], # a meadow
	"droichid": [["roads/Bridge_Stone_Mossy", 1.0]], # a bridge
	"mhuilinn": [["river/Mill", 1.0]], # a mill
	"abhann": [["river/Dugout", 1.0], ["river/Catch", 1.0], ["river/Raft", 1.0]], # by the river
	"locha": [["lakeland/Boat_Row", 1.0], ["lakeland/Jetty", 1.0]], # by the lake
	"sceiche": [["meadow/Tree_Hawthorn", 1.1], ["sacred/Tree_Rag", 1.0]], # the thorn bush
	"chnoic": [["uplands/Stone_Cairn", 1.0], ["meadow/Knoll", 2.0]], # the hill
	"coille": [["settlement/Woodyard", 1.0], ["oakwood/Logpile", 1.0], ["oakwood/Stump", 1.0]], # the wood
	"fhia": [["settlement/Rack", 1.0], ["settlement/Stores", 1.0]], # the deer: hides drying
	"iarainn": [["settlement/Brazier", 1.0], ["settlement/Stores", 1.0], ["uplands/Rock_Scree", 1.3]], # iron
	"tulach": [["settlement/Cairn_Kerbed", 1.0], ["meadow/Knoll", 2.5]], # a mound
	"baile": [["settlement/Fold", 1.0], ["settlement/Cart", 1.0]], # a homestead
	"mor": [["settlement/Banner", 1.0]], # big: a banner
	"rua": [["autumn/Fern_Bracken", 1.3]], # red: bracken
	"bhui": [["uplands/Heath_Gorse", 1.3]], # yellow: gorse
	"glas": [["oakwood/Cover_Moss", 1.4]], # green: moss
}

static func _plain(s: String) -> String:
	var out := s.to_lower()
	for pair in [["á", "a"], ["é", "e"], ["í", "i"], ["ó", "o"], ["ú", "u"]]:
		out = out.replace(pair[0], pair[1])
	return out

func _find_sites(locations: Array) -> void:
	sites.clear()
	for l in locations:
		if not l is Dictionary:
			continue
		var title := String(l.get("title", ""))
		if title == "" or title.contains("(") or float(l.get("r", 0.0)) > 1500.0 and not SPECIAL.has(title):
			continue # an inn or a farm (named after its village), or a whole country
		var words := []
		for w in _plain(title).split(" ", false):
			if WORDS.has(w) and not words.has(w):
				words.append(w)
		if not SPECIAL.has(title) and words.is_empty():
			continue
		sites.append({"c": Vector2(float(l.get("x", 0.0)), float(l.get("y", 0.0))), "r": float(l.get("r", 50.0)), "title": title,
			"words": words, "seed": absi(hash(title))})

## Whether a place named for a fort (a ráth, a lios, a dún) stands within `reach` of `p`: its folk live in round
## houses, as a ringfort's did.
func fort_near(p: Vector2, reach: float) -> bool:
	for s in sites:
		if (s["c"] as Vector2).distance_to(p) < reach and ((s["words"] as Array).has("rath") or (s["words"] as Array).has("lios") or (s["words"] as Array).has("dun")):
			return true
	return false

## The sites whose pieces might reach into `area`.
func sites_near(area: Rect2) -> Array:
	var out := []
	for i in sites.size():
		var s: Dictionary = sites[i]
		var reach := maxf(float(s["r"]) * 2.4, 90.0)
		if Rect2(s["c"] - Vector2(reach, reach), Vector2(reach, reach) * 2.0).intersects(area):
			out.append(i)
	return out

## A site's pieces: [[path, Vector2, yaw, scale]]. `free` (Callable(Vector2, radius) -> bool) says whether a spot is
## clear of buildings, roads and water (Callable(Vector2, radius, may be wet) -> bool); a piece whose spot is not is nudged round, then left out.
func layout(i: int, free: Callable) -> Array:
	if _layouts.has(i):
		return _layouts[i]
	var s: Dictionary = sites[i]
	var c: Vector2 = s["c"]
	var r: float = s["r"]
	var rng := RandomNumberGenerator.new()
	rng.seed = int(s["seed"])
	var out := []
	var items: Array = SPECIAL.get(s["title"], [])
	var spin := rng.randf()
	for it in items:
		var key := String(it[0])
		if key.begins_with("ring:"):
			var parts := key.split(":")
			var rad := float(parts[3])
			if not s["title"] in RING_AT_MIDDLE:
				rad += r * 1.3 # round a town, past its houses
			# Enough pieces to close the ring (about 4 units each), at least as many as asked for.
			var n := maxi(int(parts[1]), int(ceil(TAU * rad / 3.7)))
			var gap := rng.randi() % n # a gap in the bank: the way in
			for k in n:
				if k == gap:
					continue
				var a := TAU * (k + 0.5) / n
				var q := c + Vector2(cos(a), sin(a)) * rad
				_put(out, parts[2], q, -(a + PI / 2.0), float(it[4]), rng.randi(), free, 0.0)
			continue
		var d := float(it[1])
		var dist := -d if d < 0.0 else d * r
		var ang := TAU * (float(it[2]) + spin)
		var q := c + Vector2(cos(ang), sin(ang)) * dist
		if key.begins_with("graves:"):
			_graves(out, q, int(key.get_slice(":", 1)), rng, free)
			continue
		_put(out, key, q, TAU * float(it[3]) + rng.randf_range(-0.2, 0.2), float(it[4]), rng.randi(), free, 6.0 if dist > 0.0 else 0.0)
	# The name's words: the leading word's pieces round the edge, a piece of each other word's.
	var words: Array = s["words"]
	for wi in words.size():
		var list: Array = WORDS[words[wi]]
		var take := list.size() if wi == 0 else 1
		for k in take:
			var it: Array = list[(k + int(s["seed"]) * (wi + 1)) % list.size()] if wi > 0 else list[k]
			var ang := TAU * (spin + 0.13 * k + 0.37 * wi + rng.randf_range(-0.04, 0.04))
			var dist := r * rng.randf_range(1.15, 1.6) + 8.0
			var q := c + Vector2(cos(ang), sin(ang)) * dist
			var key := String(it[0])
			if key == "ringfort":
				ringfort(out, c + Vector2(cos(ang), sin(ang)) * (r * 1.6 + 30.0), rng, free)
			elif key.begins_with("graves:"):
				_graves(out, q, int(key.get_slice(":", 1)), rng, free)
			else:
				_put(out, key, q, rng.randf() * TAU, float(it[1]), rng.randi(), free, 10.0)
	_layouts[i] = out
	return out

func _put(out: Array, key: String, q: Vector2, yaw: float, sc: float, roll: int, free: Callable, nudge: float) -> void:
	var path := piece(key, roll)
	if path == "":
		return
	var rad := 1.0 + 0.3 * float(tall.get(path, 1.0))
	if key.ends_with("Rampart") or key.contains("Palisade") or key.contains("Wall_"):
		rad = 1.2
	var wet_ok := false
	for w in ["Crannog", "Jetty", "Boat", "Ford", "Bridge", "Mooring", "Quay", "Wreck", "Pond", "Shells", "Shore", "Path_Stones", "Mill", "Dugout", "Raft", "Catch"]:
		if key.contains(w):
			wet_ok = true
	var spot := q
	if not free.call(spot, rad, wet_ok):
		spot = Vector2.INF
		if nudge > 0.0:
			for k in 8:
				var a := TAU * k / 8.0
				var t := q + Vector2(cos(a), sin(a)) * nudge
				if free.call(t, rad, wet_ok):
					spot = t
					break
	if spot != Vector2.INF:
		out.append([path, spot, yaw, sc])

## A ringfort: a ring of earthen bank, a gap for the way in, and a hawthorn inside.
func ringfort(out: Array, c: Vector2, rng: RandomNumberGenerator, free: Callable) -> void:
	var rad := rng.randf_range(11.0, 15.0)
	var n := int(TAU * rad / 3.8)
	var gap := rng.randi() % n
	for k in n:
		if k == gap:
			continue
		var a := TAU * (k + 0.5) / n
		_put(out, "settlement/Rampart", c + Vector2(cos(a), sin(a)) * rad, -(a + PI / 2.0), 1.0, rng.randi(), free, 0.0)
	_put(out, "meadow/Tree_Hawthorn", c + Vector2(rng.randf_range(-3, 3), rng.randf_range(-3, 3)), rng.randf() * TAU, 1.0, rng.randi(), free, 3.0)

## A graveyard: rows of grave slabs and a cross or two, round `c`.
func _graves(out: Array, c: Vector2, n: int, rng: RandomNumberGenerator, free: Callable) -> void:
	var yaw := rng.randf() * TAU
	var along := Vector2(cos(yaw), sin(yaw))
	var across := Vector2(-along.y, along.x)
	for k in n:
		var q := c + along * (k % 4 - 1.5) * 1.6 + across * (k / 4 - 1.0) * 2.2
		_put(out, "sacred/Grave", q, -yaw + PI / 2.0, 1.0, rng.randi(), free, 0.0)
	_put(out, "sacred/Cross_High", c + across * -3.5, -yaw, 0.8, rng.randi(), free, 2.0)
