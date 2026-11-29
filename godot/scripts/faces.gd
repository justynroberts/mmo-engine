extends Node
## Faces for the unit frames: a small picture of someone's head, taken from their own model as the world draws it
## (their class's look and what they wear; a beast's own shape). A copy of the node is stood in a little studio of
## its own (a SubViewport with its own world, light and camera), looked at from a little to one side, and the frame
## kept as a texture by `key`. One is taken at a time, over a few frames; until it is ready there is none (the frame
## shows its letter). Nothing here knows what the world is: main.gd says who, and hud.gd draws what comes back.

const SIDE := 128              # the picture, in pixels (the frame draws it at about 52)
const KEEP := 96               # pictures kept; the oldest go first
const SETTLE_FRAMES := 3       # frames a copy stands before its picture is taken (a first frame can be empty)

var _studio: SubViewport
var _cam: Camera3D
var _stage: Node3D
var _made := {}                # key -> ImageTexture
var _order: Array[String] = [] # keys, oldest first
var _waiting: Array = []       # [key, the copy] still to take
var _now: Array = []           # [key, the copy, frames stood] being taken

func _ready() -> void:
	_studio = SubViewport.new()
	_studio.size = Vector2i(SIDE, SIDE)
	_studio.own_world_3d = true
	_studio.transparent_bg = true
	_studio.msaa_3d = Viewport.MSAA_4X
	_studio.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_studio)
	_stage = Node3D.new()
	_studio.add_child(_stage)
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	var env := Environment.new()
	env.background_mode = Environment.BG_CLEAR_COLOR
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.86, 0.82, 0.76)
	env.ambient_light_energy = 0.75
	_cam.environment = env
	_studio.add_child(_cam)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-32.0, 150.0, 0.0) # from in front, over the left shoulder
	sun.light_energy = 1.15
	sun.shadow_enabled = false
	_studio.add_child(sun)

## The face kept under `key`, or null while there is none: then `node` (as it stands in the world) is copied and
## its picture taken, ready a few frames on.
func of(key: String, node: Node3D) -> Texture2D:
	if _made.has(key):
		return _made[key]
	if node == null or not is_instance_valid(node):
		return null
	for w in _waiting:
		if w[0] == key:
			return null
	if not _now.is_empty() and _now[0] == key:
		return null
	if _waiting.size() >= 8:
		return null # a crowd of new faces: they are asked for again next frame
	var copy := node.duplicate(DUPLICATE_USE_INSTANTIATION) as Node3D
	if copy == null:
		return null
	_waiting.append([key, copy])
	return null

func _process(_delta: float) -> void:
	if _now.is_empty():
		if _waiting.is_empty():
			return
		_now = [_waiting[0][0], _waiting[0][1], 0]
		_waiting.remove_at(0)
		_stand(_now[1])
		return
	_now[2] = int(_now[2]) + 1
	if int(_now[2]) < SETTLE_FRAMES:
		return
	var img := _studio.get_texture().get_image()
	if img != null and not img.is_empty():
		_made[_now[0]] = ImageTexture.create_from_image(img)
		_order.append(_now[0])
		if _order.size() > KEEP:
			_made.erase(_order[0])
			_order.remove_at(0)
	(_now[1] as Node).queue_free()
	_now = []
	_studio.render_target_update_mode = SubViewport.UPDATE_DISABLED

## Stand the copy on the stage, facing the camera's side, and frame its head: the top of something upright (a
## person), the front end of something long (a beast on four legs).
func _stand(copy: Node3D) -> void:
	_stage.add_child(copy)
	copy.transform = Transform3D(Basis.IDENTITY.scaled(copy.scale), Vector3.ZERO)
	var box := AABB()
	var first := true
	for n in _all(copy):
		# Names, bubbles and lights are the world's, not the face's.
		if n is Label3D or n is Light3D or n is GPUParticles3D or n is CPUParticles3D or n is AudioStreamPlayer3D:
			(n as Node3D).visible = false
		elif n is MeshInstance3D and (n as MeshInstance3D).is_visible_in_tree():
			var m := n as MeshInstance3D
			var b: AABB = m.global_transform * m.get_aabb()
			box = b if first else box.merge(b)
			first = false
	if first:
		box = AABB(Vector3(-0.5, 0.0, -0.5), Vector3(1.0, 1.8, 1.0))
	var h := maxf(box.size.y, 0.2)
	var long := box.size.z > h * 1.25
	var top := box.position.y + h
	var focus := Vector3(box.get_center().x, top - h * (0.34 if long else 0.25), box.end.z - box.size.z * 0.22 if long else box.get_center().z)
	_cam.size = h * (0.95 if long else 0.52) # (these folk are a third head)
	# The models face +Z: looked at from in front, a little to their left and a little above.
	var from := focus + Vector3(0.55, 0.18, 1.0).normalized() * (maxf(box.size.z, box.size.x) + h + 2.0)
	_cam.near = 0.05
	_cam.far = from.distance_to(focus) * 2.0 + 10.0
	_cam.look_at_from_position(from, focus, Vector3.UP)
	_studio.render_target_update_mode = SubViewport.UPDATE_ALWAYS

func _all(n: Node) -> Array:
	var out := [n]
	for c in n.get_children():
		out.append_array(_all(c))
	return out
