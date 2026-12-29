# Compare the preview with live placement rules, including future vanilla fixes.
const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	var ts = Terraces.cur
	var ramp = ts.ramps[0]
	var p = ramp.head + ramp.n_out * ramp.run_perp * 0.5
	c.build_mode = true
	for tool in [Tool.HMG, Tool.BUNKER_FORT]:
		c.tool = tool
		b.tick(0.31)
		b._cursor = p
		b._asked.fill(0)
		b._move_region(b._sample_disc(b._disc()))
		b._publish_move()
		var checked := 0
		var accepted := 0
		for k in b._sampling._pending:
			var pos = b._sampling._point(b, k)
			var w = Vector3(pos.x, 0, pos.y)
			var cell = c.trench.cell_of(w)
			if not Terraces.on_ramp(c.trench.centre_of(cell) if tool == Tool.HMG else w):
				continue
			var ok: bool
			if tool == Tool.HMG:
				var site = c.trench.nest_lip(w, c.team)
				ok = c._can_place(cell) and c._open_nest_ok(cell) if site.is_empty() else site.ok
			else:
				ok = c._area_error(w) in ["", "NOT ENOUGH SUPPLY"]
			if b._asked[k] != (2 if ok else 1):
				return "Ramp preview disagrees with placement for " + Tool.find_key(tool)
			checked += 1
			accepted += int(ok)
		if not checked:
			return "Missing ramp samples"
		print("PROBE ", Tool.find_key(tool), " accepted ", accepted, "/", checked)
	var levels = b._mat.get_shader_parameter("bp_levels")
	if levels == null or levels.get_image().get_data() != ts._r:
		return "Range shader lost the terrain level raster"
	if b._mat.shader.code.contains("floor(world.y / storey"):
		return "Range shader still accepts every horizontal storey"
	var image = b._mat.get_shader_parameter("bp_heights").get_image()
	var pixel = Vector2i(((p - ts._lo) / TerraceSet.CELL).floor())
	var centre = ts._lo + (Vector2(pixel) + Vector2.ONE * 0.5) * TerraceSet.CELL
	if absf(image.get_pixelv(pixel).r - ts.y_at(centre)) > 0.01:
		return "Ramp texture height mismatch"
	return ""
