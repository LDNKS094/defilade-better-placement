const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	var scheduler = b._scheduler
	c.build_mode = true
	c.tool = Tool.MINE
	b.tick(0.016)
	var slot = Vector2i(Tool.FACTORY, c.team)
	var seen := false
	for frame in 360:
		await wait_frames(1)
		if not c.build_mode or b._tool != Tool.MINE:
			return "foreground tool changed " + str(b._tool)
		if scheduler._warmed.has(slot) and not b._walking:
			print("PROBE mine active, factory warm at frame ", frame)
			seen = true
			break
	if not seen:
		return "factory did not warm during construction"
	var original = b._discs[0]
	var before = b._px.duplicate()
	var at = b._cursor

	var fac = Facility.new()
	g.supply.add_child(fac)
	fac.game = g
	fac.net = g.supply
	fac.kind = Facility.Kind.BARRACKS
	fac.built = true
	fac.hp = 100
	fac.team = c.team
	fac.global_position = Vector3(-360 if at.x > 0 else 360, 0, 0)
	var old = scheduler._warmed[slot]
	g.supply.facilities.append(fac)
	for frame in 360:
		await wait_frames(1)
		if scheduler._warmed.has(slot) and scheduler._warmed[slot] != old:
			print("PROBE factory rewritten at frame ", frame, " tool ", b._tool)
			# Opening camera motion moves the pointer in world space.
			b._move_region(original)
			if b._tool != Tool.MINE or b._px != before:
				return "background leaked to foreground"
			g.supply.facilities.erase(fac)
			fac.free()
			return ""
	return "no background invalidation"
