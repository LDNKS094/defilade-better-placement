# Check cold line previews and the shared index against native desert terrain.
const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	get_tree().paused = true
	c.build_mode = true
	var rocks
	for tool in [Tool.WIRE, Tool.TRENCH, Tool.TANKTRAP, Tool.HESCO]:
		c.tool = tool
		b.tick(0.31)
		b._cursor = Vector2(320, 4)
		b._asked.fill(0)
		var start := Time.get_ticks_usec()
		b._move_region(b._sample_disc(b._disc()))
		b._publish_move()
		var elapsed := Time.get_ticks_usec() - start
		var index = b._sampling._batch._line_rocks
		if b._tool != tool or b._detail == null or b._detail._recent.is_empty():
			return "Missing highland boundary " + Tool.find_key(tool)
		if index == null or index._tiles.is_empty() or (rocks != null and rocks != index):
			return "Missing shared rock index"
		rocks = index
		print("PROBE highland ", Tool.find_key(tool), " us ", elapsed)
	# Include a radius beyond the common candidate envelope.
	for radius in [0.6, 0.95, 1.5, 2.5]:
		for y in range(-700, 700, 5):
			for x in range(-700, 700, 5):
				var expected := Terraces.rock_near(Vector3(x, 0, y), radius)
				if rocks.near(Vector2(x, y), radius + Terraces.FOOT) != expected:
					return "Rock mismatch at %s radius %s" % [Vector2(x, y), radius]
	get_tree().paused = false
	return ""
