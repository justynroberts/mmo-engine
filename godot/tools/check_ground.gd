extends SceneTree
## Does anything hang in the air? godot --headless --path . --script res://tools/check_ground.gd -- --world FILE
## For every building, how far the ground under its footprint is from its floor; for every lake, how far the ground
## at the edge of its water (the box the surface is drawn over) lies below the water. Prints the worst of each.

func _initialize() -> void:
	var u := OS.get_cmdline_user_args()
	var world = load("res://scripts/world_data.gd").from_file(FileAccess.get_file_as_string(u[u.find("--world") + 1]))
	var worst := {}
	var count := {}
	var over := {}
	for o in world.objects:
		var t := String(o.get("t", ""))
		if not t in ["house", "keep", "tower", "castle", "wall"]:
			continue
		var b: Array = o["b"]
		var gap := 0.0
		for i in 4:
			for j in 4:
				gap = maxf(gap, absf(world.height(lerpf(b[0], b[2], i / 3.0), lerpf(b[1], b[3], j / 3.0)) - float(o.get("y", 0.0))))
		count[t] = int(count.get(t, 0)) + 1
		if gap > 0.25:
			over[t] = int(over.get(t, 0)) + 1
		if gap > float(worst.get(t, [0.0])[0]):
			worst[t] = [gap, b]
	for t in count:
		print("GROUND %s: %d, %d more than 0.25 off their floor, worst %.2f at %s" % [t, count[t], over.get(t, 0), worst.get(t, [0.0, []])[0], worst.get(t, [0.0, []])[1]])
	var hung := 0
	var deepest := [0.0, []]
	for l in world.lakes:
		var b: Array = l["b"]
		var low := 0.0
		var joined := []
		for o in world.water_near((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0).lakes:
			joined.append(o)
		for k in 33:
			var f := k / 32.0
			for p in [Vector2(lerpf(b[0], b[2], f), b[1] - 0.5), Vector2(lerpf(b[0], b[2], f), b[3] + 0.5), Vector2(b[0] - 0.5, lerpf(b[1], b[3], f)), Vector2(b[2] + 0.5, lerpf(b[1], b[3], f))]:
				var open := false
				for o in world.lakes if false else world.water_near(p.x, p.y).lakes:
					var ob: Array = o["b"]
					if not is_same(o, l) and p.x > ob[0] - 1.5 and p.x < ob[2] + 1.5 and p.y > ob[1] - 1.5 and p.y < ob[3] + 1.5:
						open = true
				if not open:
					low = maxf(low, float(l["level"]) - world.height(p.x, p.y))
		if low > 0.05:
			hung += 1
		if low > deepest[0]:
			deepest = [low, b]
	print("GROUND lakes: %d, %d with water above the ground at their edge, worst %.2f at %s" % [world.lakes.size(), hung, deepest[0], deepest[1]])
	quit()
