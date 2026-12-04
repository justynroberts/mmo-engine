extends RefCounted
## How places feel. A place of the game file may have a mood (/play/info locations: fair, wild, dread, blessed), and
## the light, the haze and the colour of the picture change as we walk into one: lovely country brighter and richer,
## the deep wild greener and mistier, country to fear grey, dim and choked with fog, with ash on the air and its
## trees dead; holy ground gold. Nothing here is known to the server.
const CELL := 512.0
const LOOKS := {
	"fair": {"sat": 1.15, "fog": 0.5, "fog_col": Color("d3e6f2"), "sun": Color("fff1cc"), "sun_e": 1.12, "amb": 1.12, "mote": Color(1.0, 0.95, 0.55, 0.9), "rise": 0.25},
	"wild": {"sat": 1.04, "fog": 1.7, "fog_col": Color("93aa92"), "sun": Color("e6efd2"), "sun_e": 0.86, "amb": 0.9, "mote": Color(0.8, 0.95, 0.7, 0.5), "rise": 0.1},
	"dread": {"sat": 0.5, "sky": 0.55, "fog": 4.0, "fog_col": Color("59625a"), "sun": Color("aeb8a8"), "sun_e": 0.45, "amb": 0.62, "mote": Color(0.16, 0.15, 0.15, 0.9), "rise": -0.5},
	"blessed": {"sat": 1.12, "fog": 1.5, "fog_col": Color("f3e3b2"), "sun": Color("ffe4a0"), "sun_e": 1.15, "amb": 1.22, "mote": Color(1.0, 0.86, 0.45, 1.0), "rise": 0.5},
}
var places := []    # [Vector2 centre, radius, mood]
var _cells := {}    # Vector2i -> indices of the places that reach it
var weight := {}    # mood -> 0 .. 1, eased: how far into such a place we stand
var _want := {}
var _since := 9.0
var _base_sat := -1.0
var _motes: CPUParticles3D

func setup(locations: Array) -> void:
	places.clear()
	_cells.clear()
	for l in locations:
		if not l is Dictionary or not LOOKS.has(String(l.get("mood", ""))):
			continue
		var c := Vector2(float(l.get("x", 0.0)), float(l.get("y", 0.0)))
		var r := float(l.get("r", 0.0))
		var reach := r * 1.2 + 8.0
		for i in range(floori((c.x - reach) / CELL), floori((c.x + reach) / CELL) + 1):
			for j in range(floori((c.y - reach) / CELL), floori((c.y + reach) / CELL) + 1):
				if not _cells.has(Vector2i(i, j)):
					_cells[Vector2i(i, j)] = []
				_cells[Vector2i(i, j)].append(places.size())
		places.append([c, r, String(l["mood"])])
	_since = 9.0

## How far into each mood `p` stands: whole inside three quarters of a place, gone a little past its edge.
func weights_at(p: Vector2) -> Dictionary:
	var out := {}
	for k in _cells.get(Vector2i(floori(p.x / CELL), floori(p.y / CELL)), []):
		var pl: Array = places[k]
		var r: float = pl[1]
		var w := 1.0 - smoothstep(r * 0.75, r * 1.2 + 8.0, p.distance_to(pl[0]))
		if w > float(out.get(pl[2], 0.0)):
			out[pl[2]] = w
	return out

## The mood that holds at `p` ("" for none): for what is built there (dead trees in country to fear).
func at(p: Vector2) -> String:
	var best := ""
	var most := 0.5
	var ws := weights_at(p)
	for m in ws:
		if ws[m] > most:
			most = ws[m]
			best = m
	return best

## After the weather and the air have set the frame's light: lean it toward the moods we stand in.
func frame(host: Node3D, e: Environment, sun: DirectionalLight3D, dt: float, here: Vector2, ground: float, day: float, snap: bool) -> void:
	if _base_sat < 0.0:
		_base_sat = e.adjustment_saturation
	_since += dt
	if _since > 0.3:
		_since = 0.0
		_want = weights_at(here)
	var top := ""
	var most := 0.0
	var sat := _base_sat
	for m in LOOKS:
		var to := float(_want.get(m, 0.0))
		var w: float = to if snap else move_toward(float(weight.get(m, 0.0)), to, dt / 4.0)
		weight[m] = w
		if w <= 0.0:
			continue
		var look: Dictionary = LOOKS[m]
		if w > most:
			most = w
			top = m
		sat = lerpf(sat, _base_sat * float(look["sat"]), w)
		e.fog_density *= lerpf(1.0, float(look["fog"]), w)
		e.volumetric_fog_density *= lerpf(1.0, float(look["fog"]), w)
		e.fog_light_color = e.fog_light_color.lerp((look["fog_col"] as Color) * (0.12 + 0.88 * day), 0.75 * w)
		e.volumetric_fog_albedo = e.volumetric_fog_albedo.lerp((look["fog_col"] as Color) * (0.2 + 0.8 * day), 0.6 * w)
		sun.light_color = sun.light_color.lerp(look["sun"], 0.7 * w)
		sun.light_energy *= lerpf(1.0, float(look["sun_e"]), w)
		e.ambient_light_energy *= lerpf(1.0, float(look["amb"]), w)
		if look.has("sky"): # the sky itself closes over
			e.fog_sky_affect = maxf(e.fog_sky_affect, float(look["sky"]) * w)
	e.adjustment_saturation = sat
	# Something on the air: pollen and gold motes rising, ash coming down.
	if _motes == null:
		_motes = CPUParticles3D.new()
		_motes.amount = 90
		_motes.lifetime = 7.0
		_motes.preprocess = 7.0
		_motes.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
		_motes.emission_box_extents = Vector3(22.0, 5.0, 22.0)
		_motes.spread = 180.0
		_motes.initial_velocity_min = 0.1
		_motes.initial_velocity_max = 0.5
		_motes.scale_amount_min = 0.5
		_motes.scale_amount_max = 1.3
		var quad := QuadMesh.new()
		quad.size = Vector2(0.09, 0.09)
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.vertex_color_use_as_albedo = true
		quad.material = mat
		_motes.mesh = quad
		_motes.emitting = false
		host.add_child(_motes)
	_motes.emitting = most > 0.25
	if top != "":
		var look: Dictionary = LOOKS[top]
		var col: Color = look["mote"]
		col.a *= clampf(most, 0.0, 1.0) * (0.35 + 0.65 * day if top != "blessed" else 1.0)
		_motes.color = col
		_motes.gravity = Vector3(0.6, float(look["rise"]), 0.2)
		_motes.global_position = Vector3(here.x, ground + 4.0, here.y)
