extends SceneTree
## Renders pieces side by side to compare kits: godot --path . --script res://tools/lineup.gd -- --out FILE.png
## --pieces "res://a.gltf;res://b.gltf;..." [--gap 9]. Each piece stands on a grid, labelled by its order.

func _init() -> void:
	var u := OS.get_cmdline_user_args()
	var opt := {}
	for i in u.size():
		if u[i].begins_with("--") and i + 1 < u.size():
			opt[u[i].trim_prefix("--")] = u[i + 1]
	var paths: PackedStringArray = String(opt.get("pieces", "")).split(";", false)
	var gap := float(opt.get("gap", "9"))
	var cols := ceili(sqrt(paths.size() * 2.0))
	var root := Node3D.new()
	get_root().add_child(root)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.55, 0.62, 0.55)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.6, 0.6, 0.6)
	root.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	root.add_child(sun)
	for i in paths.size():
		var scene = load(paths[i])
		if scene == null:
			print("LINEUP missing ", paths[i])
			continue
		var n: Node3D
		if scene is Mesh: # a mesh of its own (tools/plain_piece.gd's plain/*.res)
			n = MeshInstance3D.new()
			(n as MeshInstance3D).mesh = scene
		else:
			n = scene.instantiate()
		n.position = Vector3((i % cols) * gap, 0, (i / cols) * gap)
		root.add_child(n)
		print("LINEUP %d %s" % [i, paths[i].get_file()])
	var cam := Camera3D.new()
	var mid := Vector3((cols - 1) * gap / 2.0, 0, (ceili(paths.size() / float(cols)) - 1) * gap / 2.0)
	var span := cols * gap
	root.add_child(cam)
	cam.look_at_from_position(mid + Vector3(0, span * 0.45, span * 0.7), mid)
	await process_frame
	for k in 8:
		await process_frame
	var img := get_root().get_texture().get_image()
	img.save_png(String(opt.get("out", "user://lineup.png")))
	quit()
