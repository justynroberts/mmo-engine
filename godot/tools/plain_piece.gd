## Makes plainer copies of the kit's heaviest pieces: a piece's own mesh simplified (the importer's LOD
## generator) to about `--keep` of its triangles, saved beside it under plain/ as a .res that theme.gd `_mesh`
## takes instead of the original. Run in a window (the renderer holds the mesh data):
##   godot --path godot --script res://tools/plain_piece.gd -- --pieces "res://a.gltf;..." --keep 0.15 [--only MI_RoundTiles]
## Made so far: the brick corners at 0.3, the log stack, doors and ornamental fence at 0.25-0.35, the round-tile
## roofs at 0.35 with --only MI_RoundTiles (their wood trim, simplified, poked through the tiles in slivers).
extends SceneTree

func _init() -> void:
	var args := {}
	var argv := OS.get_cmdline_user_args()
	for i in argv.size():
		if argv[i].begins_with("--") and i + 1 < argv.size():
			args[argv[i].substr(2)] = argv[i + 1]
	var keep := float(args.get("keep", "0.15"))
	var only := String(args.get("only", "")) # simplify only the surfaces of this material (the rest kept whole)
	for path in String(args.get("pieces", "")).split(";", false):
		var scene := load(path) as PackedScene
		var inst := scene.instantiate()
		var mis := inst.find_children("*", "MeshInstance3D", true, false)
		if mis.size() != 1:
			print("PLAIN skip %s: %d meshes" % [path, mis.size()])
			inst.free()
			continue
		var src: Mesh = (mis[0] as MeshInstance3D).mesh
		var out := ArrayMesh.new()
		var before := 0
		var after := 0
		for s in src.get_surface_count():
			var arrays := src.surface_get_arrays(s)
			var im := ImporterMesh.new()
			im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, src.surface_get_material(s))
			im.generate_lods(25.0, 60.0, [])
			var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			var want := int(idx.size() * keep) if only == "" or (src.surface_get_material(s) != null and src.surface_get_material(s).resource_name == only) else idx.size()
			var best := idx
			for l in im.get_surface_lod_count(0):
				var li := im.get_surface_lod_indices(0, l)
				if absi(li.size() - want) < absi(best.size() - want):
					best = li
			before += idx.size() / 3
			after += best.size() / 3
			arrays[Mesh.ARRAY_INDEX] = best
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			out.surface_set_material(s, src.surface_get_material(s))
		var dir := path.get_base_dir() + "/plain"
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
		var to := "%s/%s.res" % [dir, path.get_file().get_basename()]
		ResourceSaver.save(out, to, ResourceSaver.FLAG_COMPRESS)
		print("PLAIN %s: %d -> %d triangles, %s" % [path.get_file(), before, after, to])
		inst.free()
	quit()
