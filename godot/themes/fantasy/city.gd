extends RefCounted
## The capital's great buildings and open places, drawn from the world file's boxes (worldgen `city_districts`):
## the cathedral, the halls, the monument in the square, the fountain, wells, the gallows, the park, gardens, the
## cathedral close, the districts' own squares and the fallen-in plots of the Liberties. The stone is shaped here
## (boxes, prisms and cones in a few materials, each kind one MultiMesh); what stands about comes from the Hibernia
## pack. Houses, walls, towers and the keep are the theme's own (theme.gd _build_house, _keep).

var th # the theme

var _mats := {}
var _box: BoxMesh
var _prism: PrismMesh

func _mat(name: String) -> StandardMaterial3D:
	if _mats.has(name):
		return _mats[name]
	var m := StandardMaterial3D.new()
	m.roughness = 1.0
	match name:
		"stone", "stone_dark", "stone_pale":
			# The village kit's own brick, laid on by the world's axes so it runs unbroken over every block.
			var tex = load(th.VILLAGE + "T_UnevenBrick_BaseColor.png")
			if tex:
				m.albedo_texture = tex
				m.uv1_triplanar = true
				m.uv1_world_triplanar = true
				m.uv1_scale = Vector3.ONE * 0.22
			m.albedo_color = {"stone": Color(0.86, 0.84, 0.8), "stone_dark": Color(0.6, 0.6, 0.62), "stone_pale": Color(1.05, 1.02, 0.96)}[name]
		"slate":
			m.albedo_color = Color("46505e")
			m.roughness = 0.85
		"lead":
			m.albedo_color = Color("6f7a80")
			m.roughness = 0.6
			m.metallic = 0.3
		"wood":
			m.albedo_color = Color("4a3a2c")
		"rope":
			m.albedo_color = Color("9a875f")
		"gold":
			m.albedo_color = Color("d9b24a")
			m.metallic = 0.8
			m.roughness = 0.35
		"dark":
			m.albedo_color = Color("17131a")
		"water":
			m.albedo_color = Color(0.2, 0.42, 0.55, 0.9)
			m.roughness = 0.08
			m.metallic = 0.2
		_:
			if name.begins_with("glass"):
				# Stained glass: dark by day, lit from inside (a little always, so the colours read).
				var c: Color = [Color("b3312e"), Color("2f5fb0"), Color("d0a52e"), Color("2f8a5a"), Color("7a3fa0")][int(name.trim_prefix("glass")) % 5]
				m.albedo_color = c.darkened(0.45)
				m.emission_enabled = true
				m.emission = c
				m.emission_energy_multiplier = 0.55
				m.roughness = 0.3
	_mats[name] = m
	return m

## What is being built: boxes by material, and the few prisms and cones.
class Mass:
	var boxes := {}  # material -> [Transform3D] of a unit box
	var solids := [] # [mesh, material name, Transform3D]
	func box(mat: String, c: Vector3, size: Vector3, turn := 0.0) -> void:
		if not boxes.has(mat):
			boxes[mat] = []
		boxes[mat].append(Transform3D(Basis(Vector3.UP, turn) * Basis.from_scale(size), c))

func _flush(m: Mass, node: Node3D) -> void:
	if _box == null:
		_box = BoxMesh.new()
		_box.size = Vector3.ONE
	for mat in m.boxes:
		var mmi: MultiMeshInstance3D = th._multi_of(_box, m.boxes[mat])
		mmi.material_override = _mat(mat)
		node.add_child(mmi)
	for s in m.solids:
		var mi := MeshInstance3D.new()
		mi.mesh = s[0]
		mi.material_override = _mat(s[1])
		mi.transform = s[2]
		th._snowable(mi)
		node.add_child(mi)

## A gable roof over (x0..x1, z0..z1) from `base` up `rise`, its ridge along x (or z).
func _gable(m: Mass, mat: String, x0: float, z0: float, x1: float, z1: float, base: float, rise: float, ridge_x: bool) -> void:
	var p := PrismMesh.new()
	p.size = Vector3((z1 - z0) if ridge_x else (x1 - x0), rise, (x1 - x0) if ridge_x else (z1 - z0))
	m.solids.append([p, mat, Transform3D(Basis(Vector3.UP, PI / 2.0 if ridge_x else 0.0), Vector3((x0 + x1) / 2.0, base + rise / 2.0, (z0 + z1) / 2.0))])

## A spire or cap of `sides` on a round or square base.
func _cone(m: Mass, mat: String, c: Vector3, radius: float, rise: float, sides := 4) -> void:
	var cm := CylinderMesh.new()
	cm.top_radius = 0.0
	cm.bottom_radius = radius
	cm.height = rise
	cm.radial_segments = sides
	cm.rings = 1
	m.solids.append([cm, mat, Transform3D(Basis(Vector3.UP, PI / 4.0 if sides == 4 else 0.0), c + Vector3(0, rise / 2.0, 0))])

func _drum(m: Mass, mat: String, c: Vector3, radius: float, tall: float, sides := 8, top := -1.0) -> void:
	var cm := CylinderMesh.new()
	cm.top_radius = radius if top < 0.0 else top
	cm.bottom_radius = radius
	cm.height = tall
	cm.radial_segments = sides
	cm.rings = 1
	m.solids.append([cm, mat, Transform3D(Basis(Vector3.UP, PI / sides), c + Vector3(0, tall / 2.0, 0))])

## One of the Hibernia pack's pieces stood on the ground at `p`.
func _piece(batch: Dictionary, key: String, roll: int, p: Vector2, scale := 1.0, turn := 0.0, sink := 0.08) -> bool:
	var path: String = th.regions.piece(key, roll)
	if path == "":
		return false
	th._batch(batch, path, [Transform3D(Basis(Vector3.UP, turn).scaled(Vector3.ONE * scale), Vector3(p.x, th.height(p.x, p.y) - sink, p.y))], 0.0)
	return true

func _rect(o: Dictionary) -> Rect2:
	var b: Array = o["b"]
	return Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1]))

## Draw `o` if it is one of the capital's own kinds. `lights` takes [where, kind] like the theme's own.
func build(o: Dictionary, node: Node3D, batch: Dictionary, lights: Array) -> bool:
	var t := String(o.get("t", ""))
	match t:
		"cathedral": _cathedral(o, node, lights)
		"hall": _hall(o, node, batch, lights)
		"monument": _monument(o, node, batch, lights)
		"fountain": _fountain(o, node, batch, lights)
		"well": _well(o, node, batch)
		"gallows": _gallows(o, node, batch)
		"park": _park(o, node, batch, lights)
		"garden": _garden(o, batch)
		"close": _close(o, node, batch, lights)
		"plaza": _plaza(o, node, batch, lights)
		"ruin": _ruin(o, batch)
		_:
			return t.begins_with("district_")
	return true

## The cathedral: a long nave under a steep slate roof, buttressed, a window of coloured glass in every bay, a
## rose window in the east gable, and at the west end a tower with pinnacles and a lead spire seen from every
## quarter of the city.
func _cathedral(o: Dictionary, node: Node3D, lights: Array) -> void:
	var r := _rect(o)
	var y := float(o.get("y", 0.0))
	var m := Mass.new()
	var x0 := r.position.x
	var x1 := r.end.x
	var z0 := r.position.y
	var z1 := r.end.y
	var zc := (z0 + z1) / 2.0
	var wide := z1 - z0
	var tw := minf(wide, 18.0) # the tower, square, at the west end
	var wall := 15.0
	# Nave and tower.
	m.box("stone_pale", Vector3((x0 + tw + x1) / 2.0, y + wall / 2.0, zc), Vector3(x1 - x0 - tw, wall, wide))
	_gable(m, "slate", x0 + tw - 0.5, z0 - 0.7, x1 + 0.4, z1 + 0.7, y + wall, wide * 0.62, true)
	var th_top := 34.0
	m.box("stone_pale", Vector3(x0 + tw / 2.0, y + th_top / 2.0, zc), Vector3(tw, th_top, tw))
	for k in 3: # string courses round the tower
		m.box("stone", Vector3(x0 + tw / 2.0, y + 12.0 + 9.0 * k, zc), Vector3(tw + 0.7, 0.6, tw + 0.7))
	m.box("stone", Vector3(x0 + tw / 2.0, y + th_top + 0.5, zc), Vector3(tw + 1.0, 1.0, tw + 1.0))
	_cone(m, "lead", Vector3(x0 + tw / 2.0, y + th_top + 1.0, zc), tw * 0.46, 30.0, 8)
	_drum(m, "stone_pale", Vector3(x0 + tw / 2.0, y + th_top + 1.0, zc), tw * 0.47, 1.4, 8)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var pc := Vector3(x0 + tw / 2.0 + sx * (tw / 2.0 - 1.1), y + th_top + 1.0, zc + sz * (tw / 2.0 - 1.1))
			m.box("stone_pale", pc + Vector3(0, 1.5, 0), Vector3(1.8, 3.0, 1.8))
			_cone(m, "lead", pc + Vector3(0, 3.0, 0), 1.3, 5.0, 4)
	m.box("gold", Vector3(x0 + tw / 2.0, y + th_top + 31.6, zc), Vector3(0.2, 2.2, 0.2))
	m.box("gold", Vector3(x0 + tw / 2.0, y + th_top + 32.0, zc), Vector3(0.2, 0.2, 1.3))
	# The west door and the belfry's openings.
	m.box("dark", Vector3(x0 - 0.05, y + 3.2, zc), Vector3(0.5, 6.4, 4.4))
	m.box("stone", Vector3(x0 - 0.3, y + 6.9, zc), Vector3(0.9, 1.0, 5.6))
	for side in [[Vector3(-1, 0, 0), 0.0], [Vector3(1, 0, 0), 0.0], [Vector3(0, 0, -1), PI / 2.0], [Vector3(0, 0, 1), PI / 2.0]]:
		var out: Vector3 = side[0]
		for off in [-2.6, 2.6]:
			var along: Vector3 = Vector3(out.z, 0, out.x) * float(off)
			m.box("dark", Vector3(x0 + tw / 2.0, y + 27.5, zc) + out * (tw / 2.0) + along, Vector3(0.5, 6.0, 2.0), float(side[1]))
		m.box("glass%d" % (int(o.get("v", 0)) & 3), Vector3(x0 + tw / 2.0, y + 16.5, zc) + out * (tw / 2.0), Vector3(0.4, 7.0, 2.6), float(side[1]))
	# Bays: a buttress and a window each side.
	var bays := maxi(3, int((x1 - x0 - tw) / 8.0))
	var bay := (x1 - x0 - tw) / bays
	for i in bays + 1:
		var bx := x0 + tw + bay * i
		for sz in [-1.0, 1.0]:
			var zz: float = zc + float(sz) * (wide / 2.0 + 0.9)
			m.box("stone", Vector3(bx, y + 5.5, zz), Vector3(1.4, 11.0, 2.2))
			m.box("stone", Vector3(bx, y + 12.2, zc + sz * (wide / 2.0 + 0.45)), Vector3(1.2, 2.6, 1.2))
			_cone(m, "lead", Vector3(bx, y + 13.5, zc + sz * (wide / 2.0 + 0.45)), 0.9, 2.6, 4)
			if i < bays:
				var g := "glass%d" % ((i * 2 + (0 if sz < 0.0 else 1) + absi(int(o.get("v", 0)))) % 5)
				var wc := Vector3(bx + bay / 2.0, y + 7.6, zc + sz * (wide / 2.0))
				for lx in [-0.75, 0.75]: # two lights under a pointed head
					m.box(g, wc + Vector3(lx, 0, 0), Vector3(1.1, 7.0, 0.3))
					_cone(m, g, wc + Vector3(lx, 3.5, 0), 0.78, 1.5, 4)
				m.box("stone_pale", wc + Vector3(0, 0.4, sz * 0.12), Vector3(0.28, 7.8, 0.4))
				m.box("stone", wc + Vector3(0, -3.8, sz * 0.12), Vector3(3.4, 0.5, 0.7))
				# The aisle's lean-to below, and the clerestory's small round light above it.
				var cl := CylinderMesh.new()
				cl.top_radius = 0.9
				cl.bottom_radius = 0.9
				cl.height = 0.3
				cl.radial_segments = 10
				m.solids.append([cl, g, Transform3D(Basis(Vector3(1, 0, 0), PI / 2.0), Vector3(wc.x, y + 13.2, wc.z))])
	# The east end: three lancets and a rose.
	for k in [-1, 0, 1]:
		m.box("glass%d" % ((k + 4) % 5), Vector3(x1, y + 8.0 + (1.2 if k == 0 else 0.0), zc + k * 3.6), Vector3(0.35, 8.0 + (2.4 if k == 0 else 0.0), 2.2))
	var rose := CylinderMesh.new()
	rose.top_radius = 3.0
	rose.bottom_radius = 3.0
	rose.height = 0.4
	rose.radial_segments = 16
	m.solids.append([rose, "glass1", Transform3D(Basis(Vector3(0, 0, 1), PI / 2.0), Vector3(x1 + 0.1, y + wall + wide * 0.2, zc))])
	m.box("stone", Vector3((x0 + tw + x1) / 2.0, y + wall + 0.3, zc), Vector3(x1 - x0 - tw + 0.9, 0.6, wide + 1.2))
	_flush(m, node)
	# Lit from inside: a soft light at each end, and one up in the belfry.
	lights.append([Vector3(x1 + 3.0, y + 8.0, zc), "lantern"])
	lights.append([Vector3(x0 - 3.0, y + 5.0, zc), "lantern"])

## A hall: the guildhall, the market hall, the garrison's: a tall stone house of the kit with a clock turret.
func _hall(o: Dictionary, node: Node3D, batch: Dictionary, lights: Array) -> void:
	var r := _rect(o)
	var y := float(o.get("y", 0.0))
	var town: Dictionary = th.towns.at(r.get_center()).duplicate()
	var style: Dictionary = (town["style"] as Dictionary).duplicate()
	style["floors"] = [3, 3]
	style["pitch"] = 1.3
	town["style"] = style
	if not town.has("pals"):
		town["pals"] = [town["pal"]]
	node.add_child(th._build_house(o["b"], y, int(o.get("v", 0)), batch, town, true))
	node.add_child(th._house_windows(o["b"], y))
	var m := Mass.new()
	var c := r.get_center()
	var top: float = 3.12 * th.VS * 3.0 + minf(r.size.x, r.size.y) * 0.5
	m.box("stone", Vector3(c.x, y + top / 2.0 + 1.0, c.y), Vector3(3.4, top + 2.0, 3.4))
	m.box("stone_pale", Vector3(c.x, y + top + 3.2, c.y), Vector3(4.2, 2.6, 4.2))
	for side in [Vector3(1, 0, 0), Vector3(-1, 0, 0), Vector3(0, 0, 1), Vector3(0, 0, -1)]:
		var face := CylinderMesh.new()
		face.top_radius = 1.0
		face.bottom_radius = 1.0
		face.height = 0.15
		face.radial_segments = 12
		m.solids.append([face, "gold", Transform3D(Basis(Vector3(side.z, 0, side.x), PI / 2.0), Vector3(c.x, y + top + 3.2, c.y) + side * 2.12)])
	_cone(m, "slate", Vector3(c.x, y + top + 4.5, c.y), 3.4, 6.0, 4)
	_flush(m, node)
	var south := Vector3(c.x, 0.0, r.end.y + 0.6)
	south.y = th.height(south.x, south.z) + 2.6
	node.add_child(th._lantern(south))
	lights.append([south, "lantern"])

## The square's monument: a high cross, twice a man's height twice over, on an eight-sided stepped plinth.
func _monument(o: Dictionary, node: Node3D, batch: Dictionary, lights: Array) -> void:
	var c := _rect(o).get_center()
	var y := float(o.get("y", 0.0))
	var m := Mass.new()
	for k in 3:
		_drum(m, "stone", Vector3(c.x, y + 0.55 * k, c.y), 4.2 - 0.9 * k, 0.55, 8)
	m.box("stone_pale", Vector3(c.x, y + 2.55, c.y), Vector3(2.2, 1.8, 2.2))
	_flush(m, node)
	var path: String = th.regions.piece("sacred/Cross_High", int(o.get("v", 0)))
	if path != "":
		th._batch(batch, path, [Transform3D(Basis.from_scale(Vector3.ONE * 2.3), Vector3(c.x, y + 3.4, c.y))], 0.0)
	for a in 4:
		var p := c + Vector2(cos(PI / 4.0 + a * PI / 2.0), sin(PI / 4.0 + a * PI / 2.0)) * 6.5
		var at := Vector3(p.x, th.height(p.x, p.y), p.y)
		node.add_child(th._brazier(at))
		lights.append([at + Vector3(0, 2.0, 0), "torch"])

## A fountain: a wide eight-sided basin, a pillar, an upper bowl and a gilt finial.
func _fountain(o: Dictionary, node: Node3D, _batch: Dictionary, lights: Array) -> void:
	var c := _rect(o).get_center()
	var y := float(o.get("y", 0.0))
	var m := Mass.new()
	_drum(m, "stone", Vector3(c.x, y, c.y), 4.4, 0.35, 8)
	_drum(m, "stone_pale", Vector3(c.x, y + 0.35, c.y), 3.8, 0.9, 8)
	_drum(m, "water", Vector3(c.x, y + 1.05, c.y), 3.35, 0.25, 8)
	_drum(m, "stone_pale", Vector3(c.x, y + 1.0, c.y), 0.55, 2.6, 8)
	_drum(m, "stone_pale", Vector3(c.x, y + 3.2, c.y), 0.7, 0.5, 8, 1.7)
	_drum(m, "water", Vector3(c.x, y + 3.62, c.y), 1.5, 0.12, 8)
	_drum(m, "stone_pale", Vector3(c.x, y + 3.6, c.y), 0.3, 1.2, 8)
	_cone(m, "gold", Vector3(c.x, y + 4.8, c.y), 0.35, 0.9, 8)
	_flush(m, node)
	lights.append([Vector3(c.x, y + 3.0, c.y), "lantern"])

func _well(o: Dictionary, node: Node3D, batch: Dictionary) -> void:
	var c := _rect(o).get_center()
	if not _piece(batch, "settlement/Well_Holy", int(o.get("v", 0)), c, 1.3):
		var m := Mass.new()
		_drum(m, "stone", Vector3(c.x, float(o.get("y", 0.0)), c.y), 1.6, 1.1, 8)
		_flush(m, node)

## The gallows in the Liberties' yard: a platform, two posts and a beam, a rope left hanging.
func _gallows(o: Dictionary, node: Node3D, _batch: Dictionary) -> void:
	var c := _rect(o).get_center()
	var y := float(o.get("y", 0.0))
	var m := Mass.new()
	m.box("wood", Vector3(c.x, y + 0.7, c.y), Vector3(4.6, 0.25, 4.6))
	for sx in [-2.0, 2.0]:
		for sz in [-2.0, 2.0]:
			m.box("wood", Vector3(c.x + sx, y + 0.35, c.y + sz), Vector3(0.3, 0.7, 0.3))
	for sx in [-1.9, 1.9]:
		m.box("wood", Vector3(c.x + sx, y + 3.3, c.y), Vector3(0.32, 5.2, 0.32))
	m.box("wood", Vector3(c.x, y + 5.8, c.y), Vector3(4.6, 0.32, 0.32))
	m.box("rope", Vector3(c.x + 0.4, y + 4.9, c.y), Vector3(0.08, 1.6, 0.08))
	m.box("rope", Vector3(c.x + 0.4, y + 3.95, c.y), Vector3(0.5, 0.08, 0.08))
	for k in 3:
		m.box("wood", Vector3(c.x - 2.9 - 0.5 * k, y + 0.12 + 0.22 * (2 - k), c.y + 1.0), Vector3(0.5, 0.24 + 0.44 * (2 - k), 1.6))
	_flush(m, node)

## The park: big trees in clumps, shrubs and beds of flowers, a pond in the middle and lanterns by it.
func _park(o: Dictionary, node: Node3D, batch: Dictionary, lights: Array) -> void:
	var r := _rect(o)
	var rng := RandomNumberGenerator.new()
	rng.seed = absi(int(o.get("v", 0)))
	var c := r.get_center()
	_piece(batch, "lakeland/Pond", rng.randi(), c, 2.4, rng.randf() * TAU, 0.02)
	var trees := ["autumn/Tree_Beech", "oakwood/Tree_Oak", "oakwood/Tree_Elm", "lakeland/Tree_Birch", "lakeland/Tree_Willow", "oakwood/Tree_Rowan"]
	var placed: Array = []
	for i in int(r.get_area() / 55.0):
		var p := Vector2(rng.randf_range(r.position.x + 3.0, r.end.x - 3.0), rng.randf_range(r.position.y + 3.0, r.end.y - 3.0))
		# Keep the pond and the two walks across clear.
		if p.distance_to(c) < 9.0 or absf(p.x - c.x) < 2.2 or absf(p.y - c.y) < 2.2:
			continue
		var clear := true
		for q in placed:
			if (q as Vector2).distance_to(p) < 5.0:
				clear = false
		if not clear:
			continue
		placed.append(p)
		_piece(batch, trees[rng.randi() % trees.size()], rng.randi(), p, rng.randf_range(0.85, 1.25), rng.randf() * TAU, 0.15)
	var beds := ["meadow/Flower_Poppy", "meadow/Flower_Daisy", "meadow/Flower_Cowslip", "meadow/Flower_Knapweed", "meadow/Flower_Buttercup", "oakwood/Flower_Foxglove", "oakwood/Flower_Bluebell"]
	for i in int(r.get_area() / 30.0):
		var p := Vector2(rng.randf_range(r.position.x + 1.5, r.end.x - 1.5), rng.randf_range(r.position.y + 1.5, r.end.y - 1.5))
		if p.distance_to(c) < 6.5:
			continue
		if i % 4 == 0:
			_piece(batch, ["meadow/Bush_Round", "meadow/Bush_Dogrose", "oakwood/Bush_Holly"][rng.randi() % 3], rng.randi(), p, rng.randf_range(0.9, 1.3), rng.randf() * TAU)
		else:
			_piece(batch, beds[(i / 5) % beds.size()], rng.randi(), p, rng.randf_range(1.1, 1.6), rng.randf() * TAU, 0.02)
	for d in [Vector2(8.5, 0), Vector2(-8.5, 0), Vector2(0, 8.5), Vector2(0, -8.5)]:
		var p: Vector2 = c + d
		if _piece(batch, "settlement/Lantern", rng.randi(), p, 1.2):
			lights.append([Vector3(p.x, th.height(p.x, p.y) + 2.6, p.y), "lantern"])

## A town garden: a tree, a shrub or two and flowers.
func _garden(o: Dictionary, batch: Dictionary) -> void:
	var r := _rect(o)
	var rng := RandomNumberGenerator.new()
	rng.seed = absi(int(o.get("v", 0)))
	var c := r.get_center()
	var small := minf(r.size.x, r.size.y) < 9.0
	if not small or rng.randf() < 0.6:
		_piece(batch, ["lakeland/Tree_Birch", "oakwood/Tree_Rowan", "oakwood/Tree_Holly", "autumn/Tree_Beech", "oakwood/Tree_Hazel"][rng.randi() % 5], rng.randi(), c + Vector2(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0)), rng.randf_range(0.7, 1.0) * (0.8 if small else 1.0), rng.randf() * TAU, 0.12)
	var beds := ["meadow/Flower_Poppy", "meadow/Flower_Daisy", "meadow/Flower_Cowslip", "oakwood/Flower_Foxglove", "meadow/Bush_Dogrose", "meadow/Bush_Round"]
	for i in clampi(int(r.get_area() / 22.0), 2, 9):
		var p := Vector2(rng.randf_range(r.position.x + 1.0, r.end.x - 1.0), rng.randf_range(r.position.y + 1.0, r.end.y - 1.0))
		if p.distance_to(c) < 1.6:
			continue
		var key: String = beds[rng.randi() % beds.size()]
		_piece(batch, key, rng.randi(), p, rng.randf_range(0.8, 1.2) if key.contains("Bush") else rng.randf_range(1.1, 1.5), rng.randf() * TAU, 0.03)

## The cathedral close: yews, graves in rows on the north side, a high cross, lanterns on the walk to the west door.
func _close(o: Dictionary, _node: Node3D, batch: Dictionary, lights: Array) -> void:
	var r := _rect(o)
	var rng := RandomNumberGenerator.new()
	rng.seed = absi(int(o.get("v", 0)))
	var c := r.get_center()
	# The cathedral stands in the middle (worldgen: 80 by 30 at 600 across); keep clear of it.
	var keep := Rect2(c.x - r.size.x * 0.3, c.y - r.size.y * 0.2, r.size.x * 0.6, r.size.y * 0.4).grow(3.0)
	var gx := r.position.x + 6.0
	while gx < r.end.x - 6.0:
		for row in 2:
			var p := Vector2(gx + rng.randf_range(-0.4, 0.4), r.position.y + 5.0 + row * 4.5)
			if not keep.has_point(p) and rng.randf() < 0.8:
				_piece(batch, "sacred/Grave", rng.randi(), p, 1.25, rng.randf_range(-0.15, 0.15))
		gx += 3.6
	for corner in [r.position + Vector2(5, 5), Vector2(r.end.x - 5, r.position.y + 5), Vector2(r.position.x + 5, r.end.y - 5), r.end - Vector2(5, 5)]:
		_piece(batch, "sacred/Tree_Yew", rng.randi(), corner, 1.25, rng.randf() * TAU, 0.15)
	for k in 5:
		var p := Vector2(lerpf(r.position.x + 14.0, r.end.x - 14.0, k / 4.0), r.end.y - 6.0)
		_piece(batch, "sacred/Tree_Yew" if k % 2 == 0 else "meadow/Bush_Round", rng.randi(), p, 1.0, rng.randf() * TAU, 0.12)
	_piece(batch, "sacred/Cross_High", rng.randi(), Vector2(r.position.x + 10.0, r.end.y - 14.0), 1.3)
	for k in 2:
		var p := Vector2(r.position.x + 5.0, c.y + (k * 2 - 1) * 5.0)
		if _piece(batch, "settlement/Lantern", rng.randi(), p, 1.2):
			lights.append([Vector3(p.x, th.height(p.x, p.y) + 2.6, p.y), "lantern"])

## A district's own square: the craftsmen's market under awnings round its hall, the merchants' fountain square
## with lanterns and tubs of flowers, the Liberties' yard with its fires, heaps and carts.
func _plaza(o: Dictionary, node: Node3D, batch: Dictionary, lights: Array) -> void:
	var r := _rect(o)
	var rng := RandomNumberGenerator.new()
	rng.seed = absi(int(o.get("v", 0)))
	var c := r.get_center()
	var kind: String = th.towns.district_at(c)
	var ring := func(n: int, inset: float) -> Array:
		var out := []
		for i in n:
			var f := float(i) / n * 4.0
			var side := int(f)
			var u := f - side
			var q := Vector2.ZERO
			match side:
				0: q = Vector2(lerpf(r.position.x + inset, r.end.x - inset, u), r.position.y + inset)
				1: q = Vector2(r.end.x - inset, lerpf(r.position.y + inset, r.end.y - inset, u))
				2: q = Vector2(lerpf(r.end.x - inset, r.position.x + inset, u), r.end.y - inset)
				_: q = Vector2(r.position.x + inset, lerpf(r.end.y - inset, r.position.y + inset, u))
			out.append([q, side])
		return out
	match kind:
		"slum":
			for it in ring.call(9, 4.0):
				var p: Vector2 = it[0]
				var roll := rng.randi() % 5
				if roll == 0:
					var at := Vector3(p.x, th.height(p.x, p.y), p.y)
					node.add_child(th._brazier(at))
					lights.append([at + Vector3(0, 2.0, 0), "torch"])
				else:
					_piece(batch, ["settlement/Stores", "settlement/Cart", "settlement/Camp", "settlement/Woodyard"][roll - 1], rng.randi(), p, 1.1, rng.randf() * TAU)
		"merchant":
			for it in ring.call(8, 3.0):
				var p: Vector2 = it[0]
				if int(it[1]) % 2 == 0 or rng.randf() < 0.5:
					if _piece(batch, "settlement/Lantern", rng.randi(), p, 1.25):
						lights.append([Vector3(p.x, th.height(p.x, p.y) + 2.6, p.y), "lantern"])
				else:
					_piece(batch, "meadow/Bush_Dogrose", rng.randi(), p, 1.1, rng.randf() * TAU)
		_:
			# A market: tents and carts of goods round the edge, facing in.
			for it in ring.call(int((r.size.x + r.size.y) / 7.0), 5.0):
				var p: Vector2 = it[0]
				var turn := [PI, PI / 2.0, 0.0, -PI / 2.0][int(it[1])] as float
				var roll := rng.randi() % 6
				_piece(batch, ["settlement/Tent", "settlement/Tent", "settlement/Stores", "settlement/Cart", "settlement/Rack", "settlement/Stores"][roll], rng.randi(), p, 1.15, turn + rng.randf_range(-0.2, 0.2))
			for corner in [r.position + Vector2(2.5, 2.5), Vector2(r.end.x - 2.5, r.position.y + 2.5), Vector2(r.position.x + 2.5, r.end.y - 2.5), r.end - Vector2(2.5, 2.5)]:
				if _piece(batch, "settlement/Torch_Post", rng.randi(), corner, 1.2):
					lights.append([Vector3(corner.x, th.height(corner.x, corner.y) + 2.8, corner.y), "torch"])

## A plot in the Liberties where the house has come down: its ruin, or a heap and what has been left there.
func _ruin(o: Dictionary, batch: Dictionary) -> void:
	var r := _rect(o)
	var v := absi(int(o.get("v", 0)))
	var c := r.get_center()
	if v % 3 != 0 and minf(r.size.x, r.size.y) >= 6.5:
		_piece(batch, "settlement/House_Ruin", v, c, minf(r.size.x, r.size.y) / 8.0, float(v % 4) * PI / 2.0)
	else:
		_piece(batch, ["settlement/Stores", "settlement/Woodyard", "settlement/Camp"][v % 3], v, c, 1.0, float(v % 7))

## The great keep's donjon: an inner tower rising out of the keep's roof, a turret at each of its corners under
## slate, banners down its faces and a great standard over all. Called by the theme for the capital's castle.
func donjon(o: Dictionary, node: Node3D, top: float) -> void:
	var r := _rect(o)
	var y := float(o.get("y", 0.0)) - node.position.y
	var c := r.get_center()
	var m := Mass.new()
	var w := r.size.x * 0.46
	var d := r.size.y * 0.5
	var rise := 16.0
	m.box("stone_dark", Vector3(c.x, y + top + rise / 2.0, c.y), Vector3(w, rise, d))
	for k in 2:
		m.box("stone", Vector3(c.x, y + top + 5.0 + 6.0 * k, c.y), Vector3(w + 0.6, 0.5, d + 0.6))
	th._battlements(node, c.x - w / 2.0, c.y - d / 2.0, c.x + w / 2.0, c.y + d / 2.0, y + top + rise)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var tc := Vector3(c.x + sx * w / 2.0, y + top, c.y + sz * d / 2.0)
			_drum(m, "stone_dark", tc, 2.6, rise + 5.0, 8)
			_drum(m, "stone", tc + Vector3(0, rise + 5.0, 0), 3.0, 0.8, 8)
			_cone(m, "slate", tc + Vector3(0, rise + 5.8, 0), 3.2, 6.5, 8)
		for k in [-1, 0, 1]: # arrow loops and a hanging banner on the long faces
			m.box("dark", Vector3(c.x + k * w * 0.28, y + top + 9.0, c.y + sx * d / 2.0), Vector3(0.5, 2.6, 0.4))
		m.box("glass%d" % (0 if sx < 0.0 else 1), Vector3(c.x, y + top + 6.5, c.y + sx * (d / 2.0 + 0.12)), Vector3(2.2, 7.0, 0.1))
	m.box("wood", Vector3(c.x, y + top + rise + 5.0, c.y), Vector3(0.25, 10.0, 0.25))
	m.box("glass2", Vector3(c.x + 2.3, y + top + rise + 8.6, c.y), Vector3(4.4, 2.4, 0.06))
	_flush(m, node)
