extends RefCounted
## A world, as data (WORLD.md): the heightfield, the water and the objects, read from the server's world file.
## Themes draw from this; nothing here decides how anything looks.
##
## With no world file (a server started without --world), the world is the server's plain walls on flat ground:
## each becomes a solid object of type "block", which a theme draws as something neutral.

const CELL := 128.0 # objects are indexed by this cell, which is also the size of a theme's streaming chunk

var size := 1024.0
var objects: Array = []          # every object, as in the file
var rivers: Array = []           # [{half_width, pts: [[x, y, level], ...]}]
var lakes: Array = []            # [{b, level}]
var roads: Array = []            # [{half_width, pts: [[x, y], ...]}]
var has_sea := false             # land with a coast: open sea round it at sea_level
var farms := false               # the file lays out its own fields (objects of type "field"); a theme draws those
var sea_level := 0.0
var _road_segs := {}             # cell key -> [[ax, ay, bx, by, half_width], ...] of the road segments reaching into it
var has_heights := false
var height_top := 0.0            # the highest ground in the heights
var _hx0 := 0.0
var _hy0 := 0.0
var _hcell := 1.0
var _hw := 0
var _hh := 0
var _heights := PackedFloat32Array()
var _cells := {}                 # cell key -> indices of objects whose position (or footprint centre) is in it
var _streamed := {}              # ids of walls added by add_boxes
var _points := {}                # cell key -> point objects (trees, rocks) streamed in by tile
var _point_tiles := {}           # tile key -> true, for the tiles whose points are in

## Point objects arrive by tile (/play/world/tiles); a tile is exactly 2 x 2 cells.
const TILE := 256.0

static func from_file(text: String) -> RefCounted:
	var d = JSON.parse_string(text)
	if not d is Dictionary or int(d.get("format", 0)) != 1:
		return null
	var w = load("res://scripts/world_data.gd").new()
	w.size = float(d.get("size", 1024))
	w.objects = d.get("objects", [])
	var water: Dictionary = d.get("water", {})
	w.rivers = water.get("rivers", [])
	w.lakes = water.get("lakes", [])
	if water.get("sea") is Dictionary:
		w.has_sea = true
		w.sea_level = float(water["sea"].get("level", 0.0))
	w.roads = d.get("roads", [])
	w.farms = bool(d.get("farms", false))
	w._index_roads()
	var h: Dictionary = d.get("heights", {})
	if h.has("u16le"):
		w._hx0 = float(h["x0"])
		w._hy0 = float(h["y0"])
		w._hcell = float(h["cell"])
		w._hw = int(h["w"])
		w._hh = int(h["h"])
		var raw := Marshalls.base64_to_raw(String(h["u16le"]))
		var lo := float(h["lo"])
		var span := float(h["hi"]) - lo
		w.height_top = float(h["hi"])
		w._heights.resize(w._hw * w._hh)
		for i in w._hw * w._hh:
			w._heights[i] = lo + span * float(raw.decode_u16(i * 2)) / 65535.0
		w.has_heights = true
	w._index()
	return w

## The server's walls with nothing else: solid blocks on flat ground.
static func from_boxes(world_size: float, boxes: Array) -> RefCounted:
	var w = load("res://scripts/world_data.gd").new()
	w.size = world_size
	for b in boxes:
		w.objects.append({"t": "block", "b": b, "solid": true, "y": 0.0, "v": absi(int(b[0]) * 73856093 ^ int(b[1]) * 19349663)})
	w._index()
	return w

## Walls streamed in by tile ([id, x0, y0, x1, y1, class] each), for a world with no file: each new one becomes a
## block. Returns the keys of the cells that gained one, for a theme to redraw.
func add_boxes(list: Array) -> Array:
	var touched := {}
	for e in list:
		if _streamed.has(e[0]):
			continue
		_streamed[e[0]] = true
		var b := [e[1], e[2], e[3], e[4]]
		var o := {"t": "block", "b": b, "solid": true, "y": 0.0, "v": absi(int(b[0]) * 73856093 ^ int(b[1]) * 19349663)}
		objects.append(o)
		var at := centre(o)
		var k := key(int(floor(at.x / CELL)), int(floor(at.y / CELL)))
		if not _cells.has(k):
			_cells[k] = []
		_cells[k].append(objects.size() - 1)
		touched[k] = true
	return touched.keys()

func _index() -> void:
	_cells.clear()
	_pads.clear()
	for i in objects.size():
		var o: Dictionary = objects[i]
		if has_heights and PADDED.has(o.get("t", "")):
			var pb: Array = o["b"]
			_pad([float(pb[0]), float(pb[1]), float(pb[2]), float(pb[3]), float(o.get("y", 0.0)), 14.0 if o["t"] == "city" else 8.0], 0, PAD_REACH)
		var at := centre(o)
		var k := key(int(floor(at.x / CELL)), int(floor(at.y / CELL)))
		if not _cells.has(k):
			_cells[k] = []
		_cells[k].append(i)
	if has_heights:
		_index_lakes()

## The heights have a sample every few tens of units on a big world: too few to hold the level ground under a
## house or the bowl of a pond, which then hang over a slope. So the ground is finished here, as worldgen meant
## it: level under each building and easing out to the land round it, a bowl under each small lake, and round
## every lake a shore no lower than its water (a bank where the land falls away). Kept by 32-unit bucket.
const PADDED := {"house": true, "keep": true, "tower": true, "castle": true, "wall": true, "city": true}
const PAD_BUCKET := 32.0
const PAD_REACH := 22.0   # how far a building's level ground can ease out (more the more the land differs)
const LAKE_REACH := 30.0  # how far a lake's bank can run
const POND := 80.0        # a lake narrower than this is a pond: the heights cannot hold its bowl
var _pads := {}           # bucket -> [[x0, y0, x1, y1, base, least reach], ...] buildings
var _shores := {}         # bucket -> [[x0, y0, x1, y1, base, pond], ...] lakes

func _pad(p: Array, lake: int, reach: float, hollow := false) -> void:
	var into := _shores if lake else _pads
	for cx in range(int(floor((p[0] - reach) / PAD_BUCKET)), int(floor((p[2] + reach) / PAD_BUCKET)) + 1):
		for cy in range(int(floor((p[1] - reach) / PAD_BUCKET)), int(floor((p[3] + reach) / PAD_BUCKET)) + 1):
			# A big lake's middle is the heights' own: only its shore is looked at.
			if hollow and cx * PAD_BUCKET > p[0] + 32.0 and (cx + 1) * PAD_BUCKET < p[2] - 32.0 and cy * PAD_BUCKET > p[1] + 32.0 and (cy + 1) * PAD_BUCKET < p[3] - 32.0:
				continue
			var k := key(cx, cy)
			if not into.has(k):
				into[k] = []
			into[k].append(p)

func _index_lakes() -> void:
	_shores.clear()
	var boxes := []
	for l in lakes:
		var b: Array = l["b"]
		boxes.append([float(b[0]), float(b[1]), float(b[2]), float(b[3]), float(l["level"]) + 0.45, false])
	# A pond stands alone: a narrow box against another is a strip of a bigger lake.
	var by := {}
	for p in boxes:
		for c in _cells_over(Rect2(p[0], p[1], p[2] - p[0], p[3] - p[1]).grow(2.0)):
			if not by.has(c):
				by[c] = []
			by[c].append(p)
	for p in boxes:
		if minf(p[2] - p[0], p[3] - p[1]) >= POND:
			continue
		var alone := true
		for c in _cells_over(Rect2(p[0], p[1], p[2] - p[0], p[3] - p[1]).grow(2.0)):
			for o in by[c]:
				if not is_same(o, p) and o[0] < p[2] + 2.0 and o[2] > p[0] - 2.0 and o[1] < p[3] + 2.0 and o[3] > p[1] - 2.0:
					alone = false
		p[5] = alone
	for p in boxes:
		_pad(p, 1, LAKE_REACH, not p[5])

## The ground as the heights give it, between samples.
func raw_height(x: float, y: float) -> float:
	var fx := clampf((x - _hx0) / _hcell, 0.0, float(_hw - 1))
	var fy := clampf((y - _hy0) / _hcell, 0.0, float(_hh - 1))
	var i := mini(int(fx), _hw - 2)
	var j := mini(int(fy), _hh - 2)
	var tx := fx - i
	var ty := fy - j
	var a := _heights[j * _hw + i]
	var b := _heights[j * _hw + i + 1]
	var c := _heights[(j + 1) * _hw + i]
	var d := _heights[(j + 1) * _hw + i + 1]
	return lerpf(lerpf(a, b, tx), lerpf(c, d, tx), ty)

## Level ground under the buildings near (each weighing in by how near it is).
func _levelled(list: Array, x: float, y: float, h: float) -> float:
	var best := 0.0
	var sum := 0.0
	var total := 0.0
	for p in list:
		var dx := maxf(maxf(p[0] - x, x - p[2]), 0.0)
		var dy := maxf(maxf(p[1] - y, y - p[3]), 0.0)
		if dx == 0.0 and dy == 0.0 and p[5] < 14.0:
			return p[4] # under a building the ground is its floor (the city's own ground gives way to its houses')
		var reach := clampf(absf(h - p[4]) * 2.5, p[5], PAD_REACH)
		var d := sqrt(dx * dx + dy * dy)
		if d >= reach:
			continue
		var w := 1.0 - smoothstep(0.0, reach, d)
		best = maxf(best, w)
		sum += w * w * p[4]
		total += w * w
	return lerpf(h, sum / total, best) if total > 0.0 else h

func _in_lake(list: Array, x: float, y: float, but: Array) -> bool:
	for o in list:
		if not is_same(o, but) and x > o[0] - 1.5 and x < o[2] + 1.5 and y > o[1] - 1.5 and y < o[3] + 1.5:
			return true
	return false

## The shores of the lakes near: a pond's whole bowl, and for any lake ground at its box's edge no lower than the
## water, sloping down into it on the inside and away as a bank on the outside.
func _shored(list: Array, x: float, y: float, h: float) -> float:
	for p in list:
		var base: float = p[4]
		var dx := maxf(p[0] - x, x - p[2])
		var dy := maxf(p[1] - y, y - p[3])
		if dx > LAKE_REACH or dy > LAKE_REACH:
			continue
		if p[5]:
			# A pond: a box rounded well in at the corners, its shore wandering a little.
			var hx: float = (p[2] - p[0]) / 2.0
			var hy: float = (p[3] - p[1]) / 2.0
			var short := minf(hx, hy)
			var r := short * 0.8
			var qx := absf(x - (p[0] + p[2]) / 2.0) - (hx - r)
			var qy := absf(y - (p[1] + p[3]) / 2.0) - (hy - r)
			var ins := r - Vector2(maxf(qx, 0.0), maxf(qy, 0.0)).length() - minf(maxf(qx, qy), 0.0)
			ins -= minf(short * 0.2, 5.0) * (0.5 + 0.5 * sin(x * 0.23 + y * 0.11) * sin(y * 0.19 - x * 0.07))
			if ins > 0.0:
				return maxf(base - 3.0, base + 0.05 - 0.5 * ins)
			if -ins < LAKE_REACH:
				# (The water is drawn over the whole box: the bank falls away only outside it.)
				var out := Vector2(maxf(dx, 0.0), maxf(dy, 0.0)).length()
				h = clampf(h, base + 0.05 - maxf(0.0, out - 2.0) * 0.4, base + 0.05 - ins * 0.9)
			continue
		if dx <= 0.0 and dy <= 0.0:
			# Inside a big lake: near an edge that is shore (not the join with the next strip), a beach at least,
			# its waterline wandering a few units in from the box.
			var ins := INF
			if -dx < 14.0 and not _in_lake(list, (p[0] - 3.0) if x - p[0] < p[2] - x else (p[2] + 3.0), y, p):
				ins = -dx
			if -dy < 14.0 and not _in_lake(list, x, (p[1] - 3.0) if y - p[1] < p[3] - y else (p[3] + 3.0), p):
				ins = minf(ins, -dy)
			if ins < 14.0:
				var wander := 3.0 + 2.5 * sin(x * 0.045 + y * 0.06) + 1.5 * sin(x * 0.17 - y * 0.13)
				h = maxf(h, base + 0.05 - (ins - wander) * 0.5)
		elif not _in_lake(list, x, y, p):
			var d := Vector2(maxf(dx, 0.0), maxf(dy, 0.0)).length()
			h = maxf(h, base + 0.05 - maxf(0.0, d - 2.0) * 0.4)
	return h

## Each road segment goes in every cell it (with its width and a little more) reaches.
func _index_roads() -> void:
	_road_segs.clear()
	for r in roads:
		var hw := float(r.get("half_width", 3.0))
		var pts: Array = r.get("pts", [])
		for k in pts.size() - 1:
			var ax := float(pts[k][0])
			var ay := float(pts[k][1])
			var bx := float(pts[k + 1][0])
			var by := float(pts[k + 1][1])
			var pad := hw + 2.0
			for i in range(floori((minf(ax, bx) - pad) / CELL), floori((maxf(ax, bx) + pad) / CELL) + 1):
				for j in range(floori((minf(ay, by) - pad) / CELL), floori((maxf(ay, by) + pad) / CELL) + 1):
					var kk := key(i, j)
					if not _road_segs.has(kk):
						_road_segs[kk] = []
					_road_segs[kk].append([ax, ay, bx, by, hw])

## The road segments reaching into a cell.
func road_segments(cx: int, cy: int) -> Array:
	return _road_segs.get(key(cx, cy), [])

static func key(cx: int, cy: int) -> int:
	return cx * 100003 + cy

static func centre(o: Dictionary) -> Vector2:
	if o.has("p"):
		return Vector2(float(o["p"][0]), float(o["p"][1]))
	var b: Array = o.get("b", [0, 0, 0, 0])
	return Vector2((float(b[0]) + float(b[2])) / 2.0, (float(b[1]) + float(b[3])) / 2.0)

## Objects whose position (or footprint centre) is in this cell.
func in_cell(cx: int, cy: int) -> Array:
	var out := []
	for i in _cells.get(key(cx, cy), []):
		out.append(objects[i])
	out.append_array(_points.get(key(cx, cy), []))
	return out

## A tile's point objects, as /play/world/tiles sends them (replacing any it had). Returns the cells to redraw.
func set_points(tx: int, ty: int, list: Array) -> Array:
	var cells := _tile_cells(tx, ty)
	for k in cells:
		_points.erase(k)
	for o in list:
		var at := centre(o)
		var k := key(int(floor(at.x / CELL)), int(floor(at.y / CELL)))
		if not _points.has(k):
			_points[k] = []
		_points[k].append(o)
	_point_tiles[key(tx, ty)] = true
	return cells

## Let go of a tile's point objects. Returns the cells to redraw.
func drop_points(tx: int, ty: int) -> Array:
	var cells := _tile_cells(tx, ty)
	for k in cells:
		_points.erase(k)
	_point_tiles.erase(key(tx, ty))
	return cells

## How far apart the heights are kept, in world units.
func height_cell() -> float:
	return _hcell

func has_points(tx: int, ty: int) -> bool:
	return _point_tiles.has(key(tx, ty))

## Whether a cell's point objects are all here: always, for a world read whole; once its tile is in, when streamed.
func points_in(cx: int, cy: int) -> bool:
	if _point_tiles.is_empty() and _points.is_empty():
		return true
	return has_points(int(floor(cx * CELL / TILE)), int(floor(cy * CELL / TILE)))

## How many point objects are in.
func point_count() -> int:
	var n := 0
	for l in _points.values():
		n += l.size()
	return n

static func _tile_cells(tx: int, ty: int) -> Array:
	return [key(tx * 2, ty * 2), key(tx * 2 + 1, ty * 2), key(tx * 2, ty * 2 + 1), key(tx * 2 + 1, ty * 2 + 1)]

func cells_in_use() -> Array:
	var all := _cells.duplicate()
	all.merge(_points)
	return all.keys()

## Ground height: the heights between samples, finished under buildings and round lakes; 0 where there are none.
func height(x: float, y: float) -> float:
	if not has_heights:
		return 0.0
	var h := raw_height(x, y)
	var k := key(int(floor(x / PAD_BUCKET)), int(floor(y / PAD_BUCKET)))
	var list = _pads.get(k)
	if list != null:
		h = _levelled(list, x, y, h)
	list = _shores.get(k)
	if list != null:
		h = _shored(list, x, y, h)
	return h

## The area the heights cover (the world plus whatever margin the generator gave it).
func extent() -> Rect2:
	if not has_heights:
		return Rect2(0, 0, size, size)
	return Rect2(_hx0, _hy0, _hcell * (_hw - 1), _hcell * (_hh - 1))

## True on or right beside water, where scenery would look wrong.
func wet(x: float, y: float) -> bool:
	var p := Vector2(x, y)
	for s in water_near(x, y).rivers:
		if Geometry2D.get_closest_point_to_segment(p, s[0], s[1]).distance_to(p) < float(s[2]):
			return true
	return false

## The rivers' segments ([a, b, reach]) and lakes ({b, level}) touching each CELL, made the first time anyone asks:
## a big world has thousands of river points and lakes, too many to run through for every spot looked at.
var _water_cells := {}
var _water_indexed := false
const _NO_WATER := {"rivers": [], "lakes": []}

func water_near(x: float, y: float) -> Dictionary:
	if not _water_indexed:
		_water_indexed = true
		for r in rivers:
			var pts: Array = r["pts"]
			var reach := float(r.get("half_width", 5.0)) + 3.0
			for k in pts.size() - 1:
				var a := Vector2(pts[k][0], pts[k][1])
				var b := Vector2(pts[k + 1][0], pts[k + 1][1])
				for c in _cells_over(Rect2(a, Vector2.ZERO).expand(b).grow(reach)):
					_water_at(c).rivers.append([a, b, reach])
		for l in lakes:
			var b: Array = l["b"]
			for c in _cells_over(Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1])).grow(2.0)):
				_water_at(c).lakes.append(l)
	return _water_cells.get(key(int(floor(x / CELL)), int(floor(y / CELL))), _NO_WATER)

func _water_at(k: int) -> Dictionary:
	if not _water_cells.has(k):
		_water_cells[k] = {"rivers": [], "lakes": []}
	return _water_cells[k]

func _cells_over(r: Rect2) -> Array:
	var out := []
	for cx in range(int(floor(r.position.x / CELL)), int(floor(r.end.x / CELL)) + 1):
		for cy in range(int(floor(r.position.y / CELL)), int(floor(r.end.y / CELL)) + 1):
			out.append(key(cx, cy))
	return out
