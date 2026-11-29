extends SceneTree
## A picture of the first screen (the join form), with a note under it: for checking its layout.
##   godot --path godot --script res://tools/shot_join.gd -- OUT.png ["a note"]

const Join := preload("res://scripts/join.gd")

func _init() -> void:
	var u := OS.get_cmdline_user_args()
	root.size = Vector2i(1280, 720)
	var j = Join.new()
	root.add_child(j)
	for i in 30:
		await process_frame
	j.name_in.text = "Elvis"
	j.pass_in.text = "correct horse battery"
	if u.size() > 1:
		j.note.text = u[1]
	for i in 10:
		await process_frame
	root.get_texture().get_image().save_png(u[0])
	quit(0)
