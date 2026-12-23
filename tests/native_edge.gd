# Compare against an unextended BuildMask on open ground.
const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	var native = BuildMask.new()
	native.game = g
	native._alloc()
	c.build_mode = true
	for tool in [Tool.FOB, Tool.MINE, Tool.TANKPIT]:
		c.tool = tool
		b.tick(0.016)
		if b._mat.shader != native._mat.shader:
			return "Native shader replaced"
		var initial = b._discs[0]
		var radius = BuildMask.PTR_R if tool == Tool.FOB else 54.0
		if initial.z != radius or b._inner_pass:
			return "Extra sampling margin"
		b._asked.fill(2)
		var view = Vector3(320.25, -0.75, radius)
		b._follow(view)
		b._publish_move()
		native._discs.clear()
		native._cells.clear()
		native._add_region(view)
		native._refresh_cand()
		if b._discs.size() != 1 or b._img.get_data() != native._cand:
			return "Native circle mismatch or old pixels retained"
		b.tick(0.04)
		if b._discs[0] != view:
			return "Moved before native interval"
		b.tick(0.07)
		if b._discs.size() != 1 or b._discs[0] == view:
			return "Cursor did not resume"
		print("PROBE native edge ", tool, " cells ", native._cand.count(255))
	native.free()
	return ""
